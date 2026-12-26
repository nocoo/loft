import Darwin
import Foundation

public final class DarwinProcessScanner: ProcessSnapshotProvider, @unchecked Sendable {
    private let timebase = MachTimebase.system
    private let lock = NSLock()
    private var prevSamples: [ProcessIdentity: (ticks: UInt64, monoNs: UInt64)] = [:]

    public init() {}

    public func scanCaddyListeningPorts() -> Set<Int> {
        let (pids, _) = listAllPIDs()
        var scratch = ScanScratch()
        var out = SocketScanOutput()
        var ports = Set<Int>()
        for pid in pids where pid > 0 {
            guard let bsd = readBSDInfo(pid: pid) else { continue }
            let exe = resolveExecutable(pid: pid, argScratch: &scratch.argBytes).path
            let comm = Self.extractCString(from: bsd.pbi_comm)
            guard CaddyProcessMatcher.isCaddy(executablePath: exe, comm: comm) else { continue }
            scanSocketsForSinglePID(pid, into: &out, fdScratch: &scratch.fdInfos)
            if let sockets = out.socketsByPID[pid] {
                ports.formUnion(sockets.map(\.port))
            }
        }
        return ports
    }

    public func scan(
        includeDetailsForNonListeners: Set<Int32> = [],
        boundaryHints: ProcessBoundaryHints = ProcessBoundaryHints()
    ) -> ProcessScanResult {
        autoreleasepool {
            let monoNs = DispatchTime.now().uptimeNanoseconds
            let (pids, truncatedList) = listAllPIDs()
            let bsdSnapshot = readBSDTable(pids: pids)
            var scratch = ScanScratch()
            let socketScan = scanListeningSockets(for: Array(bsdSnapshot.table.keys), fdScratch: &scratch.fdInfos)
            let seeds = Set(socketScan.socketsByPID.keys)
                .union(includeDetailsForNonListeners)
                .union(boundaryHints.managedRootPIDs)
                .union(boundaryHints.launchdJobPIDs)
            let cohort = expandTargetCohort(
                seeds: seeds,
                bsdTable: bsdSnapshot.table,
                boundaryHints: boundaryHints,
                argScratch: &scratch.argBytes
            )

            let built = buildRawProcesses(
                bsdTable: bsdSnapshot.table,
                socketsByPID: socketScan.socketsByPID,
                cohort: cohort,
                monoNs: monoNs,
                argScratch: &scratch.argBytes
            )
            pruneSamples(keeping: built.identities)
            let coverage = ScanCoverage(
                globalProcessListTruncated: truncatedList,
                inaccessiblePIDCount: bsdSnapshot.inaccessibleCount,
                uninspectedSocketPIDCount: socketScan.uninspectedPIDs.count,
                truncatedFDCount: socketScan.truncatedCount,
                uninspectedSocketPIDs: socketScan.uninspectedPIDs
            )
            return ProcessScanResult(processes: built.processes, coverage: coverage, capturedAtMonoNs: monoNs)
        }
    }

    public struct ParsedProcargs2: Sendable, Equatable {
        public let execPath: String?
        public let arguments: [String]

        public init(execPath: String?, arguments: [String]) {
            self.execPath = execPath
            self.arguments = arguments
        }
    }

    public static func parseKernProcargs2(_ data: Data) -> [String] {
        parseKernProcargs2Details(data).arguments
    }

    public static func parseKernProcargs2Details(_ data: Data) -> ParsedProcargs2 {
        data.withUnsafeBytes { parseKernProcargs2Details(bytes: $0) }
    }

    static func parseKernProcargs2Details(bytes: UnsafeRawBufferPointer) -> ParsedProcargs2 {
        guard bytes.count >= MemoryLayout<Int32>.size else {
            return ParsedProcargs2(execPath: nil, arguments: [])
        }
        let argc = bytes.loadUnaligned(as: Int32.self)
        guard argc > 0 else {
            return ParsedProcargs2(execPath: nil, arguments: [])
        }

        let execStart = MemoryLayout<Int32>.size
        var idx = execStart
        while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
        guard idx < bytes.count else {
            return ParsedProcargs2(execPath: nil, arguments: [])
        }
        let execSlice = UnsafeRawBufferPointer(rebasing: bytes[execStart..<idx])
        let decodedExec = String(bytes: execSlice, encoding: .utf8)
        let execPath = (decodedExec?.isEmpty == false) ? decodedExec : nil
        while idx < bytes.count && bytes[idx] == 0 { idx += 1 }

        var args: [String] = []
        args.reserveCapacity(min(Int(argc), 64))
        while args.count < Int(argc) && idx < bytes.count {
            let start = idx
            while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
            guard idx < bytes.count else {
                return ParsedProcargs2(execPath: execPath, arguments: [])
            }
            let slice = UnsafeRawBufferPointer(rebasing: bytes[start..<idx])
            guard let text = String(bytes: slice, encoding: .utf8) else {
                return ParsedProcargs2(execPath: execPath, arguments: [])
            }
            args.append(text)
            idx += 1
        }
        let validArgs = args.count == Int(argc) ? args : []
        return ParsedProcargs2(execPath: execPath, arguments: validArgs)
    }

    public static func computeCPUPercent(
        previousTicks: UInt64?,
        currentTicks: UInt64,
        previousMonoNs: UInt64?,
        currentMonoNs: UInt64,
        timebase: MachTimebase = .system,
        maxGapNs: UInt64 = 30_000_000_000
    ) -> Double? {
        guard let prevTicks = previousTicks, let prevMono = previousMonoNs else { return nil }
        guard currentMonoNs > prevMono, currentTicks >= prevTicks else { return nil }
        let wallDelta = currentMonoNs - prevMono
        guard wallDelta <= maxGapNs else { return nil }
        let cpuDeltaNs = timebase.ticksToNs(currentTicks - prevTicks)
        return (Double(cpuDeltaNs) / Double(wallDelta)) * 100.0
    }

    public static func mergeSockets(_ endpoints: [SocketEndpoint]) -> [ListeningSocket] {
        let grouped = Dictionary(grouping: endpoints, by: \.port)
        return grouped.keys.sorted().map { port in
            let items = grouped[port] ?? []
            return ListeningSocket(
                port: port,
                addresses: Array(Set(items.map(\.address))).sorted(),
                isIPv4: items.contains { $0.isIPv4 },
                isIPv6: items.contains { $0.isIPv6 }
            )
        }
    }

    public func inspectLiveIdentity(pid: Int32) -> LiveProcessIdentity? {
        guard let bsd = readBSDInfo(pid: pid) else { return nil }
        let startUs = Int64(bsd.pbi_start_tvsec) * 1_000_000 + Int64(bsd.pbi_start_tvusec)
        var argScratch = [UInt8](repeating: 0, count: 8192)
        let resolved = resolveExecutable(pid: pid, argScratch: &argScratch)
        var out = SocketScanOutput()
        var fdScratch = [proc_fdinfo](repeating: proc_fdinfo(), count: 128)
        scanSocketsForSinglePID(pid, into: &out, fdScratch: &fdScratch)
        guard let verified = readBSDInfo(pid: pid) else { return nil }
        let verifiedStart = Int64(verified.pbi_start_tvsec) * 1_000_000 + Int64(verified.pbi_start_tvusec)
        guard verifiedStart == startUs, verified.pbi_uid == bsd.pbi_uid else { return nil }
        let ports = Set((out.socketsByPID[pid] ?? []).map(\.port))
        return LiveProcessIdentity(
            pid: pid,
            startTimeEpochUs: startUs,
            uid: bsd.pbi_uid,
            executablePath: resolved.path,
            executableVnode: resolved.vnode,
            listeningPorts: ports
        )
    }

    static func extractCString<T>(from tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            var len = 0
            while len < raw.count && raw[len] != 0 { len += 1 }
            guard len > 0 else { return "" }
            return String(bytes: UnsafeRawBufferPointer(rebasing: raw[0..<len]), encoding: .utf8) ?? ""
        }
    }
}

private extension DarwinProcessScanner {
    struct ScanScratch {
        var fdInfos = [proc_fdinfo](repeating: proc_fdinfo(), count: 128)
        var argBytes = [UInt8](repeating: 0, count: 8192)
    }

    struct TargetCohort {
        var detailedPIDs: Set<Int32>
        var pathOnlyPIDs: Set<Int32> = []
        var prefetchedExecutables: [Int32: ResolvedExecutable] = [:]
    }

    func buildRawProcesses(
        bsdTable: [Int32: proc_bsdinfo],
        socketsByPID: [Int32: [ListeningSocket]],
        cohort: TargetCohort,
        monoNs: UInt64,
        argScratch: inout [UInt8]
    ) -> (processes: [RawProcessInfo], identities: Set<ProcessIdentity>) {
        var results: [RawProcessInfo] = []
        results.reserveCapacity(bsdTable.count)
        var identities = Set<ProcessIdentity>()
        identities.reserveCapacity(cohort.detailedPIDs.count)
        for (pid, bsd) in bsdTable {
            let startUs = Int64(bsd.pbi_start_tvsec) * 1_000_000 + Int64(bsd.pbi_start_tvusec)
            let comm = Self.extractCString(from: bsd.pbi_comm)
            let isDetailed = cohort.detailedPIDs.contains(pid)
            let resolved: ResolvedExecutable
            if let prefetched = cohort.prefetchedExecutables[pid] {
                resolved = prefetched
            } else if isDetailed || cohort.pathOnlyPIDs.contains(pid)
                || comm.caseInsensitiveCompare("caddy") == .orderedSame {
                resolved = resolveExecutable(pid: pid, argScratch: &argScratch)
            } else {
                resolved = ResolvedExecutable(path: nil, vnode: nil)
            }
            var proc = RawProcessInfo(
                pid: pid,
                ppid: Int32(bsd.pbi_ppid),
                pgid: Int32(bsd.pbi_pgid),
                uid: bsd.pbi_uid,
                comm: comm,
                startTimeEpochUs: startUs,
                executablePath: resolved.path,
                executableVnode: resolved.vnode,
                listeningSockets: socketsByPID[pid] ?? []
            )
            if isDetailed {
                enrichProcessDetails(&proc, originalStartUs: startUs, monoNs: monoNs, argScratch: &argScratch)
                identities.insert(proc.identity)
            }
            results.append(proc)
        }
        return (results, identities)
    }

    private func readBSDTable(pids: [Int32]) -> (table: [Int32: proc_bsdinfo], inaccessibleCount: Int) {
        var bsdTable: [Int32: proc_bsdinfo] = [:]
        bsdTable.reserveCapacity(pids.count)
        var inaccessibleCount = 0
        for pid in pids where pid > 0 {
            if let info = readBSDInfo(pid: pid) {
                bsdTable[pid] = info
            } else if errno == EPERM {
                inaccessibleCount += 1
            }
        }
        return (bsdTable, inaccessibleCount)
    }

    private func listAllPIDs() -> (pids: [Int32], truncated: Bool) {
        let initialCount = Int(proc_listallpids(nil, 0))
        var capacity = max(Int(Double(max(initialCount, 64)) * 1.25) + 64, 256)
        for _ in 0..<3 {
            var buffer = [Int32](repeating: 0, count: capacity)
            let byteCap = Int32(capacity * MemoryLayout<Int32>.stride)
            let returnedCount = Int(proc_listallpids(&buffer, byteCap))
            guard returnedCount > 0 else { return ([], false) }
            if returnedCount < capacity {
                return (Array(buffer.prefix(returnedCount)), false)
            }
            capacity *= 2
        }
        var finalBuffer = [Int32](repeating: 0, count: capacity)
        let finalBytes = Int32(capacity * MemoryLayout<Int32>.stride)
        let count = max(0, Int(proc_listallpids(&finalBuffer, finalBytes)))
        return (Array(finalBuffer.prefix(count)), count >= capacity)
    }

    private func readBSDInfo(pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let res = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected)
        return res == expected ? info : nil
    }

    private enum PidPathLookup {
        case path(String)
        case permissionDenied
        case unavailable
    }

    private func resolveExecutable(pid: Int32, argScratch: inout [UInt8]) -> ResolvedExecutable {
        switch readExecutablePathLookup(pid: pid) {
        case let .path(path):
            return ResolvedExecutable(path: path, vnode: nil)
        case .permissionDenied:
            return ResolvedExecutable(path: nil, vnode: nil)
        case .unavailable:
            return readUnlinkedExecutable(pid: pid, argScratch: &argScratch)
        }
    }

    private func readExecutablePathLookup(pid: Int32) -> PidPathLookup {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            guard let base = buffer.baseAddress else { return .unavailable }
            errno = 0
            let len = proc_pidpath(pid, base, UInt32(buffer.count))
            guard len > 0 else { return errno == EPERM ? .permissionDenied : .unavailable }
            let slice = UnsafeBufferPointer(start: base, count: min(Int(len), buffer.count))
            guard let decoded = String(bytes: slice, encoding: .utf8), !decoded.isEmpty else { return .unavailable }
            return .path(decoded)
        }
    }

    private func expandTargetCohort(
        seeds: Set<Int32>,
        bsdTable: [Int32: proc_bsdinfo],
        boundaryHints: ProcessBoundaryHints,
        argScratch: inout [UInt8]
    ) -> TargetCohort {
        var cohort = TargetCohort(detailedPIDs: seeds)
        for seed in seeds {
            walkAncestors(
                from: seed,
                bsdTable: bsdTable,
                boundaryHints: boundaryHints,
                cohort: &cohort,
                argScratch: &argScratch
            )
        }
        expandDescendants(bsdTable: bsdTable, selfPID: boundaryHints.selfPID, detailed: &cohort.detailedPIDs)
        return cohort
    }

    private func walkAncestors(
        from seed: Int32,
        bsdTable: [Int32: proc_bsdinfo],
        boundaryHints: ProcessBoundaryHints,
        cohort: inout TargetCohort,
        argScratch: inout [UInt8]
    ) {
        var cur = seed
        var steps = 0
        var crossedLauncher = false
        while steps < ProcessTreeLimits.maxAncestorDepth, let bsd = bsdTable[cur] {
            if cur != seed, !crossedLauncher {
                let resolved = cachedExecutable(
                    pid: cur,
                    cache: &cohort.prefetchedExecutables,
                    argScratch: &argScratch
                )
                if isLauncherBoundary(
                    pid: cur,
                    bsd: bsd,
                    executable: resolved,
                    selfPID: boundaryHints.selfPID,
                    launchers: boundaryHints.launcherNames
                ) {
                    crossedLauncher = true
                }
            }
            if crossedLauncher { cohort.pathOnlyPIDs.insert(cur) } else { cohort.detailedPIDs.insert(cur) }
            let ppid = Int32(bsd.pbi_ppid)
            if ppid <= 1 || ppid == cur || ppid == boundaryHints.selfPID { break }
            cur = ppid
            steps += 1
        }
    }

    private func cachedExecutable(
        pid: Int32,
        cache: inout [Int32: ResolvedExecutable],
        argScratch: inout [UInt8]
    ) -> ResolvedExecutable {
        if let cached = cache[pid] { return cached }
        let fetched = resolveExecutable(pid: pid, argScratch: &argScratch)
        cache[pid] = fetched
        return fetched
    }

    private func expandDescendants(
        bsdTable: [Int32: proc_bsdinfo],
        selfPID: Int32,
        detailed: inout Set<Int32>
    ) {
        var children: [Int32: [Int32]] = [:]
        children.reserveCapacity(bsdTable.count / 2)
        for (pid, bsd) in bsdTable {
            children[Int32(bsd.pbi_ppid), default: []].append(pid)
        }
        var queue = Array(detailed)
        while let cur = queue.popLast() {
            for child in children[cur] ?? [] where child != selfPID && !detailed.contains(child) {
                detailed.insert(child)
                queue.append(child)
            }
        }
    }

    private func isLauncherBoundary(
        pid: Int32,
        bsd: proc_bsdinfo,
        executable: ResolvedExecutable,
        selfPID: Int32,
        launchers: Set<String>
    ) -> Bool {
        if pid == selfPID { return true }
        let rawComm = Self.extractCString(from: bsd.pbi_comm)
        let commBase = rawComm.hasPrefix("-") ? String(rawComm.dropFirst()) : rawComm
        let candidatePaths = [executable.path, executable.vnode?.regionPath].compactMap { $0 }
        var basenames = candidatePaths.map { PathString.lastComponent($0).lowercased() }.filter { !$0.isEmpty }
        if !commBase.isEmpty { basenames.append(commBase.lowercased()) }
        if basenames.contains(where: { $0 == "loftapp" || launchers.contains($0) }) { return true }
        return candidatePaths.contains { PathString.matchesAppBundleName($0, in: launchers) }
    }

    private func enrichProcessDetails(
        _ proc: inout RawProcessInfo,
        originalStartUs: Int64,
        monoNs: UInt64,
        argScratch: inout [UInt8]
    ) {
        proc.arguments = readArguments(pid: proc.pid, scratch: &argScratch)
        proc.cwd = readWorkingDirectory(pid: proc.pid)

        var rusage = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &rusage) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rPtr in
                proc_pid_rusage(proc.pid, RUSAGE_INFO_V4, rPtr)
            }
        }
        if rc == 0 {
            proc.footprintBytes = rusage.ri_phys_footprint
            let totalTicks = rusage.ri_user_time &+ rusage.ri_system_time
            proc.cpuTimeNs = timebase.ticksToNs(totalTicks)
            proc.cpuPercent = updateCPUSample(identity: proc.identity, ticks: totalTicks, monoNs: monoNs)
        }

        guard let verified = readBSDInfo(pid: proc.pid) else {
            proc.isUnverified = true
            return
        }
        let verifiedStart = Int64(verified.pbi_start_tvsec) * 1_000_000 + Int64(verified.pbi_start_tvusec)
        if verifiedStart != originalStartUs {
            proc.isUnverified = true
        }
    }

    private func updateCPUSample(identity: ProcessIdentity, ticks: UInt64, monoNs: UInt64) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        let prev = prevSamples[identity]
        prevSamples[identity] = (ticks, monoNs)
        return Self.computeCPUPercent(
            previousTicks: prev?.ticks,
            currentTicks: ticks,
            previousMonoNs: prev?.monoNs,
            currentMonoNs: monoNs,
            timebase: timebase
        )
    }

    private func pruneSamples(keeping active: Set<ProcessIdentity>) {
        lock.lock()
        defer { lock.unlock() }
        prevSamples = prevSamples.filter { active.contains($0.key) }
    }
}

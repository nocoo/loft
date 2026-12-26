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
            let comm = Self.extractCString(from: bsd.pbi_comm)
            guard comm.caseInsensitiveCompare("caddy") == .orderedSame else { continue }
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
                boundaryHints: boundaryHints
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

    public static func parseKernProcargs2(_ data: Data) -> [String] {
        data.withUnsafeBytes { parseKernProcargs2(bytes: $0) }
    }

    static func parseKernProcargs2(bytes: UnsafeRawBufferPointer) -> [String] {
        guard bytes.count >= MemoryLayout<Int32>.size else { return [] }
        let argc = bytes.loadUnaligned(as: Int32.self)
        guard argc > 0 else { return [] }

        var idx = MemoryLayout<Int32>.size
        while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
        while idx < bytes.count && bytes[idx] == 0 { idx += 1 }

        var args: [String] = []
        args.reserveCapacity(min(Int(argc), 64))
        while args.count < Int(argc) && idx < bytes.count {
            let start = idx
            while idx < bytes.count && bytes[idx] != 0 { idx += 1 }
            let slice = UnsafeRawBufferPointer(rebasing: bytes[start..<idx])
            guard let text = String(bytes: slice, encoding: .utf8) else { break }
            args.append(text)
            idx += 1
        }
        return args.count == Int(argc) ? args : []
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
        let exe = readExecutablePath(pid: pid)
        var out = SocketScanOutput()
        var fdScratch = [proc_fdinfo](repeating: proc_fdinfo(), count: 128)
        scanSocketsForSinglePID(pid, into: &out, fdScratch: &fdScratch)
        let ports = Set((out.socketsByPID[pid] ?? []).map(\.port))
        return LiveProcessIdentity(
            pid: pid,
            startTimeEpochUs: startUs,
            uid: bsd.pbi_uid,
            executablePath: exe,
            listeningPorts: ports
        )
    }

    private static func extractCString<T>(from tuple: T) -> String {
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
        let detailedPIDs: Set<Int32>
        let pathOnlyPIDs: Set<Int32>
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
            let needsPath = isDetailed
                || cohort.pathOnlyPIDs.contains(pid)
                || comm.caseInsensitiveCompare("caddy") == .orderedSame
            var proc = RawProcessInfo(
                pid: pid,
                ppid: Int32(bsd.pbi_ppid),
                pgid: Int32(bsd.pbi_pgid),
                uid: bsd.pbi_uid,
                comm: comm,
                startTimeEpochUs: startUs,
                executablePath: needsPath ? readExecutablePath(pid: pid) : nil,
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

    private func readExecutablePath(pid: Int32) -> String? {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            guard let base = buffer.baseAddress else { return nil }
            let len = proc_pidpath(pid, base, UInt32(buffer.count))
            guard len > 0 else { return nil }
            let slice = UnsafeBufferPointer(start: base, count: min(Int(len), buffer.count))
            return String(bytes: slice, encoding: .utf8)
        }
    }

    private func readArguments(pid: Int32, scratch: inout [UInt8]) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var actualSize = scratch.count
        var rc = scratch.withUnsafeMutableBytes { ptr in
            sysctl(&mib, 3, ptr.baseAddress, &actualSize, nil, 0)
        }
        if rc != 0 && errno == ENOMEM {
            var needed = 0
            guard sysctl(&mib, 3, nil, &needed, nil, 0) == 0, needed > 0 else { return [] }
            scratch = [UInt8](repeating: 0, count: needed + 256)
            actualSize = scratch.count
            rc = scratch.withUnsafeMutableBytes { ptr in
                sysctl(&mib, 3, ptr.baseAddress, &actualSize, nil, 0)
            }
        }
        guard rc == 0, actualSize > 0, actualSize <= scratch.count else { return [] }
        return scratch.withUnsafeBytes { raw in
            Self.parseKernProcargs2(bytes: UnsafeRawBufferPointer(rebasing: raw[0..<actualSize]))
        }
    }

    private func readWorkingDirectory(pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let expected = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let res = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, expected)
        guard res == expected else { return nil }
        return Self.extractCString(from: info.pvi_cdir.vip_path)
    }

    private struct SocketScanOutput {
        var socketsByPID: [Int32: [ListeningSocket]] = [:]
        var uninspectedPIDs: Set<Int32> = []
        var truncatedCount = 0
    }

    private func scanListeningSockets(for pids: [Int32], fdScratch: inout [proc_fdinfo]) -> SocketScanOutput {
        var out = SocketScanOutput()
        for pid in pids {
            scanSocketsForSinglePID(pid, into: &out, fdScratch: &fdScratch)
        }
        return out
    }

    private func scanSocketsForSinglePID(
        _ pid: Int32,
        into out: inout SocketScanOutput,
        fdScratch: inout [proc_fdinfo]
    ) {
        let fdStride = MemoryLayout<proc_fdinfo>.stride
        let sockSize = Int32(MemoryLayout<socket_fdinfo>.stride)
        var actualBytes: Int32 = -1
        for attempt in 0..<3 {
            let capBytes = Int32(fdScratch.count * fdStride)
            actualBytes = fdScratch.withUnsafeMutableBytes { buf in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf.baseAddress, capBytes)
            }
            if actualBytes < 0 {
                if errno == EPERM { out.uninspectedPIDs.insert(pid) }
                return
            }
            if actualBytes < capBytes { break }
            if attempt == 2 {
                out.truncatedCount += 1
                break
            }
            let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            let nextCount = max(fdScratch.count * 2, (Int(max(needed, 0)) / fdStride) + 32)
            fdScratch = [proc_fdinfo](repeating: proc_fdinfo(), count: min(nextCount, 16_384))
        }
        guard actualBytes > 0 else { return }

        let validCount = Int(actualBytes) / fdStride
        var endpoints: [SocketEndpoint] = []
        for idx in 0..<validCount where fdScratch[idx].proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var sock = socket_fdinfo()
            let res = proc_pidfdinfo(pid, fdScratch[idx].proc_fd, PROC_PIDFDSOCKETINFO, &sock, sockSize)
            if res == sockSize, let ep = extractListeningTCPEndpoint(from: sock) {
                endpoints.append(ep)
            }
        }
        if !endpoints.isEmpty {
            out.socketsByPID[pid] = Self.mergeSockets(endpoints)
        }
    }

    private func extractListeningTCPEndpoint(from sock: socket_fdinfo) -> SocketEndpoint? {
        guard sock.psi.soi_kind == Int32(SOCKINFO_TCP) else { return nil }
        let tcp = sock.psi.soi_proto.pri_tcp
        guard tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { return nil }
        let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
        guard port > 0 else { return nil }

        let vflag = tcp.tcpsi_ini.insi_vflag
        if (vflag & UInt8(INI_IPV6)) != 0 {
            var addr6 = tcp.tcpsi_ini.insi_laddr.ina_6
            let str = withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(INET6_ADDRSTRLEN)) { buf -> String in
                guard let base = buf.baseAddress,
                      inet_ntop(AF_INET6, &addr6, base, socklen_t(buf.count)) != nil else { return "" }
                return String(cString: base)
            }
            return SocketEndpoint(port: port, address: str == "::" ? "*" : str, isIPv4: false, isIPv6: true)
        }
        var addr4 = tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4
        let str = withUnsafeTemporaryAllocation(of: CChar.self, capacity: Int(INET_ADDRSTRLEN)) { buf -> String in
            guard let base = buf.baseAddress,
                  inet_ntop(AF_INET, &addr4, base, socklen_t(buf.count)) != nil else { return "" }
            return String(cString: base)
        }
        return SocketEndpoint(port: port, address: str == "0.0.0.0" ? "*" : str, isIPv4: true, isIPv6: false)
    }

    private func expandTargetCohort(
        seeds: Set<Int32>,
        bsdTable: [Int32: proc_bsdinfo],
        boundaryHints: ProcessBoundaryHints
    ) -> TargetCohort {
        var children: [Int32: [Int32]] = [:]
        children.reserveCapacity(bsdTable.count / 2)
        for (pid, bsd) in bsdTable {
            children[Int32(bsd.pbi_ppid), default: []].append(pid)
        }
        let launchers = boundaryHints.launcherNames
        var detailed = seeds
        var pathOnly = Set<Int32>()

        for seed in seeds {
            var cur = seed
            var steps = 0
            var crossedLauncher = false
            while steps < 16, let bsd = bsdTable[cur] {
                let commLower = Self.extractCString(from: bsd.pbi_comm).lowercased()
                let trimmed = commLower.hasPrefix("-") ? String(commLower.dropFirst()) : commLower
                let isBoundary = (cur != seed) && (
                    cur == boundaryHints.selfPID
                        || launchers.contains(trimmed)
                )
                if isBoundary { crossedLauncher = true }
                if crossedLauncher {
                    pathOnly.insert(cur)
                } else {
                    detailed.insert(cur)
                }
                let ppid = Int32(bsd.pbi_ppid)
                if ppid <= 1 || ppid == cur || ppid == boundaryHints.selfPID { break }
                cur = ppid
                steps += 1
            }
        }

        var queue = Array(detailed)
        while let cur = queue.popLast() {
            for child in children[cur] ?? [] where !detailed.contains(child) {
                if child == boundaryHints.selfPID { continue }
                detailed.insert(child)
                queue.append(child)
            }
        }
        return TargetCohort(detailedPIDs: detailed, pathOnlyPIDs: pathOnly)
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

import Darwin
import Foundation

public struct MachTimebase: Sendable, Equatable {
    public let numer: UInt32
    public let denom: UInt32

    public init(numer: UInt32, denom: UInt32) {
        self.numer = numer
        self.denom = max(denom, 1)
    }

    public static let system: MachTimebase = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return MachTimebase(numer: info.numer, denom: info.denom)
    }()

    public func ticksToNs(_ ticks: UInt64) -> UInt64 {
        let (quot, rem) = ticks.quotientAndRemainder(dividingBy: UInt64(denom))
        return quot &* UInt64(numer) &+ (rem &* UInt64(numer)) / UInt64(denom)
    }
}

public protocol ProcessSnapshotProvider: Sendable {
    func scan(
        includeDetailsForNonListeners: Set<Int32>,
        boundaryHints: ProcessBoundaryHints
    ) -> ProcessScanResult
}

public struct ProcessBoundaryHints: Sendable {
    public let selfPID: Int32
    public let managedRootPIDs: Set<Int32>
    public let launchdJobPIDs: Set<Int32>
    public let launcherNames: Set<String>

    public init(
        selfPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        managedRootPIDs: Set<Int32> = [],
        launchdJobPIDs: Set<Int32> = [],
        launcherNames: Set<String> = []
    ) {
        self.selfPID = selfPID
        self.managedRootPIDs = managedRootPIDs
        self.launchdJobPIDs = launchdJobPIDs
        self.launcherNames = launcherNames
    }
}

public struct ProcessScanResult: Sendable {
    public let processes: [RawProcessInfo]
    public let coverage: ScanCoverage
    public let capturedAtMonoNs: UInt64

    public init(processes: [RawProcessInfo], coverage: ScanCoverage, capturedAtMonoNs: UInt64) {
        self.processes = processes
        self.coverage = coverage
        self.capturedAtMonoNs = capturedAtMonoNs
    }
}

public struct SocketEndpoint: Sendable, Equatable {
    public let port: Int
    public let address: String
    public let isIPv4: Bool
    public let isIPv6: Bool

    public init(port: Int, address: String, isIPv4: Bool, isIPv6: Bool) {
        self.port = port
        self.address = address
        self.isIPv4 = isIPv4
        self.isIPv6 = isIPv6
    }
}

public final class DarwinProcessScanner: ProcessSnapshotProvider, @unchecked Sendable {
    private let timebase = MachTimebase.system
    private let lock = NSLock()
    private var prevSamples: [ProcessIdentity: (ticks: UInt64, monoNs: UInt64)] = [:]

    public init() {}

    public func scan(
        includeDetailsForNonListeners: Set<Int32> = [],
        boundaryHints: ProcessBoundaryHints = ProcessBoundaryHints()
    ) -> ProcessScanResult {
        autoreleasepool {
            let monoNs = DispatchTime.now().uptimeNanoseconds
            let (pids, truncatedList) = listAllPIDs()
            let bsdSnapshot = readBSDTable(pids: pids)
            let socketScan = scanListeningSockets(for: Array(bsdSnapshot.table.keys))
            let seeds = Set(socketScan.socketsByPID.keys)
                .union(includeDetailsForNonListeners)
                .union(boundaryHints.managedRootPIDs)
                .union(boundaryHints.launchdJobPIDs)
            let targetPIDs = expandTargetCohort(
                seeds: seeds,
                bsdTable: bsdSnapshot.table,
                boundaryHints: boundaryHints
            )

            let built = buildRawProcesses(
                bsdTable: bsdSnapshot.table,
                socketsByPID: socketScan.socketsByPID,
                targetPIDs: targetPIDs,
                monoNs: monoNs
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
        guard data.count >= MemoryLayout<Int32>.size else { return [] }
        let argc = data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0 else { return [] }

        var idx = MemoryLayout<Int32>.size
        while idx < data.count && data[idx] != 0 { idx += 1 }
        while idx < data.count && data[idx] == 0 { idx += 1 }

        var args: [String] = []
        args.reserveCapacity(min(Int(argc), 64))
        while args.count < Int(argc) && idx < data.count {
            let start = idx
            while idx < data.count && data[idx] != 0 { idx += 1 }
            guard let text = String(data: data[start..<idx], encoding: .utf8) else { break }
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
        scanSocketsForSinglePID(pid, into: &out)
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
            let bytes = Array(raw.prefix { $0 != 0 })
            return String(bytes: bytes, encoding: .utf8) ?? ""
        }
    }

    private static func extractCString(fromArray chars: [CChar]) -> String {
        let bytes = chars.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(bytes: bytes, encoding: .utf8) ?? ""
    }
}

private extension DarwinProcessScanner {
    func buildRawProcesses(
        bsdTable: [Int32: proc_bsdinfo],
        socketsByPID: [Int32: [ListeningSocket]],
        targetPIDs: Set<Int32>,
        monoNs: UInt64
    ) -> (processes: [RawProcessInfo], identities: Set<ProcessIdentity>) {
        var results: [RawProcessInfo] = []
        results.reserveCapacity(bsdTable.count)
        var identities = Set<ProcessIdentity>()
        for (pid, bsd) in bsdTable {
            let startUs = Int64(bsd.pbi_start_tvsec) * 1_000_000 + Int64(bsd.pbi_start_tvusec)
            let comm = Self.extractCString(from: bsd.pbi_comm)
            let needsPath = targetPIDs.contains(pid) || comm.caseInsensitiveCompare("caddy") == .orderedSame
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
            if targetPIDs.contains(pid) {
                enrichProcessDetails(&proc, originalStartUs: startUs, monoNs: monoNs)
            }
            identities.insert(proc.identity)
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

    private func readArguments(pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        var buffer = Data(count: size + 256)
        var actualSize = buffer.count
        let rc = buffer.withUnsafeMutableBytes { ptr in
            sysctl(&mib, 3, ptr.baseAddress, &actualSize, nil, 0)
        }
        guard rc == 0, actualSize > 0, actualSize <= buffer.count else { return [] }
        return Self.parseKernProcargs2(buffer.prefix(actualSize))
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

    private func scanListeningSockets(for pids: [Int32]) -> SocketScanOutput {
        var out = SocketScanOutput()
        for pid in pids {
            scanSocketsForSinglePID(pid, into: &out)
        }
        return out
    }

    private func scanSocketsForSinglePID(_ pid: Int32, into out: inout SocketScanOutput) {
        let fdStride = MemoryLayout<proc_fdinfo>.stride
        let sockSize = Int32(MemoryLayout<socket_fdinfo>.stride)
        let neededBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        if neededBytes < 0 {
            if errno == EPERM { out.uninspectedPIDs.insert(pid) }
            return
        }
        guard neededBytes > 0 else { return }

        let allocBytes = Int(neededBytes) + fdStride * 16
        var fdInfos = [proc_fdinfo](repeating: proc_fdinfo(), count: allocBytes / fdStride)
        let actualBytes = fdInfos.withUnsafeMutableBytes { buf in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buf.baseAddress, Int32(allocBytes))
        }
        guard actualBytes >= 0 else {
            out.uninspectedPIDs.insert(pid)
            return
        }
        if Int(actualBytes) >= allocBytes { out.truncatedCount += 1 }

        let validCount = Int(actualBytes) / fdStride
        var endpoints: [SocketEndpoint] = []
        for idx in 0..<validCount where fdInfos[idx].proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var sock = socket_fdinfo()
            let res = proc_pidfdinfo(pid, fdInfos[idx].proc_fd, PROC_PIDFDSOCKETINFO, &sock, sockSize)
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
            var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            inet_ntop(AF_INET6, &addr6, &buf, socklen_t(buf.count))
            let str = Self.extractCString(fromArray: buf)
            return SocketEndpoint(port: port, address: str == "::" ? "*" : str, isIPv4: false, isIPv6: true)
        }
        var addr4 = tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &addr4, &buf, socklen_t(buf.count))
        let str = Self.extractCString(fromArray: buf)
        return SocketEndpoint(port: port, address: str == "0.0.0.0" ? "*" : str, isIPv4: true, isIPv6: false)
    }

    private func expandTargetCohort(
        seeds: Set<Int32>,
        bsdTable: [Int32: proc_bsdinfo],
        boundaryHints: ProcessBoundaryHints
    ) -> Set<Int32> {
        var children: [Int32: [Int32]] = [:]
        for (pid, bsd) in bsdTable {
            children[Int32(bsd.pbi_ppid), default: []].append(pid)
        }
        var cohort = seeds
        for seed in seeds {
            var cur = seed
            var steps = 0
            while steps < 32, let bsd = bsdTable[cur] {
                cohort.insert(cur)
                let ppid = Int32(bsd.pbi_ppid)
                if ppid <= 1 || ppid == cur || ppid == boundaryHints.selfPID { break }
                cur = ppid
                steps += 1
            }
        }
        var queue = Array(cohort)
        while let cur = queue.popLast() {
            for child in children[cur] ?? [] where !cohort.contains(child) {
                cohort.insert(child)
                queue.append(child)
            }
        }
        return cohort
    }

    private func enrichProcessDetails(
        _ proc: inout RawProcessInfo,
        originalStartUs: Int64,
        monoNs: UInt64
    ) {
        proc.arguments = readArguments(pid: proc.pid)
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

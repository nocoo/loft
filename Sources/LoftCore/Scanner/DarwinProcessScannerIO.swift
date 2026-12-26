import Darwin
import Foundation

extension DarwinProcessScanner {
    struct SocketScanOutput {
        var socketsByPID: [Int32: [ListeningSocket]] = [:]
        var uninspectedPIDs: Set<Int32> = []
        var truncatedCount = 0
    }

    private static let maxReusableFDCount = 16_384
    private static let maxTemporaryFDCount = 262_144

    func readArguments(pid: Int32, scratch: inout [UInt8]) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var actualSize = scratch.count
        let rc = scratch.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &actualSize, nil, 0) }
        if rc == 0, actualSize > 0, actualSize < scratch.count {
            let parsed = scratch.withUnsafeBytes {
                Self.parseKernProcargs2(bytes: UnsafeRawBufferPointer(rebasing: $0[0..<actualSize]))
            }
            if !parsed.isEmpty { return parsed }
        }
        let nearLimit = rc == 0 && actualSize >= max(0, scratch.count - 16)
        guard (rc != 0 && errno == ENOMEM) || nearLimit else { return [] }
        return readArgumentsExact(mib: &mib, scratch: &scratch)
    }

    private func readArgumentsExact(mib: inout [Int32], scratch: inout [UInt8]) -> [String] {
        var needed = 0
        guard sysctl(&mib, 3, nil, &needed, nil, 0) == 0, needed > 0 else { return [] }
        let targetCap = min(max(needed + 1024, scratch.count * 2), 1_048_576)
        if targetCap <= 65_536 {
            scratch = [UInt8](repeating: 0, count: targetCap)
            return readAndParseArgs(mib: &mib, buffer: &scratch)
        }
        var large = [UInt8](repeating: 0, count: targetCap)
        return readAndParseArgs(mib: &mib, buffer: &large)
    }

    private func readAndParseArgs(mib: inout [Int32], buffer: inout [UInt8]) -> [String] {
        var actualSize = buffer.count
        let rc = buffer.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &actualSize, nil, 0) }
        guard rc == 0, actualSize > 0, actualSize <= buffer.count else { return [] }
        return buffer.withUnsafeBytes {
            Self.parseKernProcargs2(bytes: UnsafeRawBufferPointer(rebasing: $0[0..<actualSize]))
        }
    }

    func readWorkingDirectory(pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let expected = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let res = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, expected)
        guard res == expected else { return nil }
        return Self.extractCString(from: info.pvi_cdir.vip_path)
    }

    func scanListeningSockets(for pids: [Int32], fdScratch: inout [proc_fdinfo]) -> SocketScanOutput {
        var out = SocketScanOutput()
        for pid in pids {
            scanSocketsForSinglePID(pid, into: &out, fdScratch: &fdScratch)
        }
        return out
    }

    func scanSocketsForSinglePID(
        _ pid: Int32,
        into out: inout SocketScanOutput,
        fdScratch: inout [proc_fdinfo]
    ) {
        let fdStride = MemoryLayout<proc_fdinfo>.stride
        for attempt in 0..<3 {
            let capBytes = Int32(fdScratch.count * fdStride)
            let actualBytes = fdScratch.withUnsafeMutableBytes {
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, capBytes)
            }
            if actualBytes < 0 {
                if errno == EPERM { out.uninspectedPIDs.insert(pid) }
                return
            }
            if actualBytes < capBytes {
                collectListeningSockets(pid: pid, fds: fdScratch, validCount: Int(actualBytes) / fdStride, into: &out)
                return
            }
            let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            let nextCount = max(fdScratch.count * 2, (Int(max(needed, 0)) / fdStride) + 64)
            if nextCount > Self.maxReusableFDCount || attempt == 2 {
                scanLargeFDBuffer(pid: pid, targetCount: min(nextCount, Self.maxTemporaryFDCount), into: &out)
                return
            }
            fdScratch = [proc_fdinfo](repeating: proc_fdinfo(), count: nextCount)
        }
    }

    private func scanLargeFDBuffer(pid: Int32, targetCount: Int, into out: inout SocketScanOutput) {
        let fdStride = MemoryLayout<proc_fdinfo>.stride
        var temp = [proc_fdinfo](repeating: proc_fdinfo(), count: max(targetCount, Self.maxReusableFDCount))
        let capBytes = Int32(temp.count * fdStride)
        let actualBytes = temp.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, capBytes)
        }
        if actualBytes < 0 {
            if errno == EPERM { out.uninspectedPIDs.insert(pid) }
            return
        }
        if actualBytes >= capBytes {
            out.truncatedCount += 1
        }
        collectListeningSockets(pid: pid, fds: temp, validCount: Int(actualBytes) / fdStride, into: &out)
    }

    private func collectListeningSockets(
        pid: Int32,
        fds: [proc_fdinfo],
        validCount: Int,
        into out: inout SocketScanOutput
    ) {
        guard validCount > 0 else { return }
        let sockSize = Int32(MemoryLayout<socket_fdinfo>.stride)
        var endpoints: [SocketEndpoint] = []
        for idx in 0..<validCount where fds[idx].proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var sock = socket_fdinfo()
            let res = proc_pidfdinfo(pid, fds[idx].proc_fd, PROC_PIDFDSOCKETINFO, &sock, sockSize)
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
}

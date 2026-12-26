import Darwin
import Foundation

extension DarwinProcessScanner {
    struct ResolvedExecutable {
        let path: String?
        let vnode: ExecutableVnodeIdentity?
    }

    struct SocketScanOutput {
        var socketsByPID: [Int32: [ListeningSocket]] = [:]
        var uninspectedPIDs: Set<Int32> = []
        var truncatedCount = 0
    }

    private static let maxReusableFDCount = 16_384
    private static let maxTemporaryFDCount = 262_144

    func readArguments(pid: Int32, scratch: inout [UInt8]) -> [String] {
        readProcargs2Details(pid: pid, scratch: &scratch).arguments
    }

    func readProcargs2Details(pid: Int32, scratch: inout [UInt8]) -> ParsedProcargs2 {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var actualSize = scratch.count
        let rc = scratch.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &actualSize, nil, 0) }
        let nearLimit = rc == 0 && actualSize >= max(0, scratch.count - 16)
        if rc == 0, actualSize > 0, actualSize < scratch.count {
            let parsed = scratch.withUnsafeBytes {
                Self.parseKernProcargs2Details(bytes: UnsafeRawBufferPointer(rebasing: $0[0..<actualSize]))
            }
            if Self.shouldAcceptInitialProcargs2(
                parsed: parsed,
                actualSize: actualSize,
                bufferCapacity: scratch.count
            ) {
                return parsed
            }
        }
        guard (rc != 0 && errno == ENOMEM) || nearLimit else {
            return ParsedProcargs2(execPath: nil, arguments: [])
        }
        return readProcargs2Exact(mib: &mib, scratch: &scratch)
    }

    static func shouldAcceptInitialProcargs2(
        parsed: ParsedProcargs2,
        actualSize: Int,
        bufferCapacity: Int
    ) -> Bool {
        if !parsed.arguments.isEmpty { return true }
        let nearLimit = actualSize >= max(0, bufferCapacity - 16)
        return !nearLimit && parsed.execPath != nil
    }

    private func readProcargs2Exact(mib: inout [Int32], scratch: inout [UInt8]) -> ParsedProcargs2 {
        var needed = 0
        guard sysctl(&mib, 3, nil, &needed, nil, 0) == 0, needed > 0 else {
            return ParsedProcargs2(execPath: nil, arguments: [])
        }
        let targetCap = min(max(needed + 1024, scratch.count * 2), 1_048_576)
        if targetCap <= 65_536 {
            scratch = [UInt8](repeating: 0, count: targetCap)
            return readAndParseProcargs2(mib: &mib, buffer: &scratch)
        }
        var large = [UInt8](repeating: 0, count: targetCap)
        return readAndParseProcargs2(mib: &mib, buffer: &large)
    }

    private func readAndParseProcargs2(mib: inout [Int32], buffer: inout [UInt8]) -> ParsedProcargs2 {
        var actualSize = buffer.count
        let rc = buffer.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &actualSize, nil, 0) }
        guard rc == 0, actualSize > 0, actualSize <= buffer.count else {
            return ParsedProcargs2(execPath: nil, arguments: [])
        }
        return buffer.withUnsafeBytes {
            Self.parseKernProcargs2Details(bytes: UnsafeRawBufferPointer(rebasing: $0[0..<actualSize]))
        }
    }

    func readExecutableRegionVnode(pid: Int32) -> ExecutableVnodeIdentity? {
        var info = proc_regionwithpathinfo()
        let expected = Int32(MemoryLayout<proc_regionwithpathinfo>.stride)
        let rc = proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, 0, &info, expected)
        guard rc == expected else { return nil }
        let viType = info.prp_vip.vip_vi.vi_type
        let prot = info.prp_prinfo.pri_protection
        let st = info.prp_vip.vip_vi.vi_stat
        guard viType == UInt32(VREG.rawValue), (prot & UInt32(VM_PROT_EXECUTE)) != 0, st.vst_ino != 0 else {
            return nil
        }
        let rawPath = Self.extractCString(from: info.prp_vip.vip_path)
        return ExecutableVnodeIdentity(
            device: st.vst_dev,
            inode: st.vst_ino,
            ownerUID: st.vst_uid,
            linkCount: UInt32(st.vst_nlink),
            regionPath: rawPath.isEmpty ? nil : rawPath
        )
    }

    func readUnlinkedExecutable(pid: Int32, argScratch: inout [UInt8]) -> ResolvedExecutable {
        guard let vnode = readExecutableRegionVnode(pid: pid), vnode.isUnlinked else {
            return ResolvedExecutable(path: nil, vnode: nil)
        }
        if let direct = Self.resolveUnlinkedExecutablePath(vnode: vnode, execPath: nil) {
            return ResolvedExecutable(path: direct, vnode: vnode)
        }
        let execPath = readProcargs2Details(pid: pid, scratch: &argScratch).execPath
        guard let rechecked = readExecutableRegionVnode(pid: pid),
              rechecked.isUnlinked,
              rechecked.device == vnode.device,
              rechecked.inode == vnode.inode,
              rechecked.ownerUID == vnode.ownerUID else {
            return ResolvedExecutable(path: nil, vnode: nil)
        }
        let resolved = Self.resolveUnlinkedExecutablePath(vnode: rechecked, execPath: execPath)
        return ResolvedExecutable(path: resolved, vnode: rechecked)
    }

    static func resolveUnlinkedExecutablePath(
        vnode: ExecutableVnodeIdentity,
        execPath: String?
    ) -> String? {
        guard vnode.isUnlinked, vnode.inode != 0 else { return nil }
        guard let region = vnode.regionPath,
              let normalizedRegion = PathString.normalizeAbsolutePOSIXPath(region),
              normalizedRegion != "/" else {
            return nil
        }
        if PathString.hasDirectoryComponent(normalizedRegion) {
            return normalizedRegion
        }
        guard let execPath,
              let normalizedExec = PathString.normalizeAbsolutePOSIXPath(execPath),
              PathString.hasDirectoryComponent(normalizedExec) else {
            return nil
        }
        let regionBase = PathString.lastComponent(normalizedRegion).lowercased()
        let execBase = PathString.lastComponent(normalizedExec).lowercased()
        guard !regionBase.isEmpty, regionBase == execBase else { return nil }
        return normalizedExec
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

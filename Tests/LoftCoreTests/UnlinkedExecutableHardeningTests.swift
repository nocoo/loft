import Darwin
import Foundation
import XCTest
@testable import LoftCore

private final class UnlinkedTestSignaler: ProcessSignaling, ProcessIdentityChecking, @unchecked Sendable {
    var sentSignals: [(Int32, Int32)] = []
    var currentLiveByPID: [Int32: LiveProcessIdentity] = [:]
    var removeOnSignal = true

    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        sentSignals.append((signal, pid))
        if removeOnSignal { currentLiveByPID.removeValue(forKey: pid) }
        return 0
    }

    func liveIdentity(pid: Int32) -> LiveProcessIdentity? { currentLiveByPID[pid] }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }
}

private final class UnlinkedTestClock: ClockProviding, @unchecked Sendable {
    private var nowNsValue: UInt64 = 1_000_000_000
    private let currentDate = Date(timeIntervalSince1970: 1_750_000_000)

    func nowUptimeNs() -> UInt64 { nowNsValue }
    func nowDate() -> Date { currentDate }
    func sleep(nanoseconds: UInt64) async throws { nowNsValue += nanoseconds }
}

final class UnlinkedExecutableHardeningTests: XCTestCase {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = URL(fileURLWithPath: "/private/tmp/loft-ul-\(prefix)-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeVnode(
        device: UInt32 = 16,
        inode: UInt64 = 98,
        uid: UInt32 = 501,
        links: UInt32 = 0,
        region: String? = "/workerd"
    ) -> ExecutableVnodeIdentity {
        ExecutableVnodeIdentity(device: device, inode: inode, ownerUID: uid, linkCount: links, regionPath: region)
    }

    private func makeRawProc(
        pid: Int32,
        comm: String,
        exe: String?,
        vnode: ExecutableVnodeIdentity?,
        port: Int
    ) -> RawProcessInfo {
        RawProcessInfo(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: 501,
            comm: comm,
            startTimeEpochUs: Int64(pid),
            executablePath: exe,
            executableVnode: vnode,
            listeningSockets: [ListeningSocket(port: port, addresses: ["127.0.0.1"])]
        )
    }

    private func makeNode(
        pid: Int32 = 70986,
        exe: String?,
        vnode: ExecutableVnodeIdentity? = nil,
        uid: UInt32 = 501,
        role: NodeBoundaryRole = .normal
    ) -> (ServiceGroup, ProcessTree) {
        let node = ProcessNode(
            pid: pid,
            ppid: 44570,
            pgid: 44570,
            uid: uid,
            startTimeEpochUs: Int64(pid) * 100,
            name: "workerd",
            executablePath: exe,
            executableVnode: vnode,
            commandLine: exe ?? "workerd",
            cwd: "/Users/tester/workspace/his.fm",
            footprintBytes: 2048,
            cpuPercent: 0.5,
            listeningSockets: [ListeningSocket(port: 54331, addresses: ["127.0.0.1"])],
            role: role,
            isLeaf: true
        )
        let tree = ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 2048,
            totalCPUPercent: 0.5,
            listeningSockets: node.listeningSockets,
            origin: OriginInfo(kind: .terminal, label: "Terminal")
        )
        let group = ServiceGroup(projectKey: "hisfm", section: .dev, title: "his-fm", isOwnProject: true, trees: [tree])
        return (group, tree)
    }

    private func makeTerminator(paths: ConfigPaths, sig: UnlinkedTestSignaler, uid: UInt32 = 501) -> SafeTerminator {
        SafeTerminator(
            paths: paths,
            signaler: sig,
            identityChecker: sig,
            clock: UnlinkedTestClock(),
            currentUID: uid,
            selfPID: 99999
        )
    }

    private func buildProcargs2(argc: Int32, execPath: String, args: [String], terminateLast: Bool = true) -> Data {
        var data = Data()
        var count = argc
        data.append(Data(bytes: &count, count: MemoryLayout<Int32>.size))
        data.append(Data(execPath.utf8))
        data.append(contentsOf: [0, 0])
        for (idx, arg) in args.enumerated() {
            data.append(Data(arg.utf8))
            if idx < args.count - 1 || terminateLast { data.append(0) }
        }
        return data
    }

    func testLexicalPathNormalizationAndCaseInsensitiveRedlines() {
        let norm = PathString.normalizeAbsolutePOSIXPath
        XCTAssertEqual(norm("/Users/dev/../../../System/Library/x"), "/System/Library/x")
        XCTAssertEqual(norm("//bin/sh"), "/bin/sh")
        XCTAssertEqual(norm("/usr//bin/./python3"), "/usr/bin/python3")
        XCTAssertEqual(norm("//workerd"), "/workerd")
        XCTAssertEqual(norm("/.."), "/")
        XCTAssertNil(norm("./relative"))

        let sysPaths = [
            "//bin/sh",
            "/usr//bin/python3",
            "/Users/dev/../../../System/Library/x",
            "/../../usr/bin/env",
            "/system/library/x",
            "/USR/BIN/python3"
        ]
        for path in sysPaths {
            XCTAssertTrue(SafeTerminator.isSystemBinaryPath(path), "Expected protected system path: \(path)")
        }
        XCTAssertFalse(SafeTerminator.isSystemBinaryPath("/Users/dev/bin/workerd"))

        for appPath in [
            "/Applications/Demo.app//Contents/MacOS/Demo",
            "/Applications/Demo.app/Contents//MacOS/Demo",
            "/Applications/Demo.APP/Contents/MacOS/Demo"
        ] {
            XCTAssertTrue(PathString.isAppBundleExecutable(appPath))
        }
        let pyFramework = "/Library/Frameworks/Python.framework/Python.app/Contents/MacOS/Python"
        XCTAssertFalse(PathString.isAppBundleExecutable(pyFramework))
        XCTAssertTrue(PathString.matchesAppBundleName("/Applications/Orca.APP//Contents/MacOS/Orca", in: ["orca"]))
    }

    func testParseKernProcargs2DetailsAndNearLimitRetryGate() {
        let valid = buildProcargs2(argc: 2, execPath: "/Users/dev/app/bin/workerd", args: ["workerd", "serve"])
        let parsed = DarwinProcessScanner.parseKernProcargs2Details(valid)
        XCTAssertEqual(parsed, .init(execPath: "/Users/dev/app/bin/workerd", arguments: ["workerd", "serve"]))

        let emptyExec = buildProcargs2(argc: 1, execPath: "", args: ["serve"])
        let parsedEmpty = DarwinProcessScanner.parseKernProcargs2Details(emptyExec)
        XCTAssertEqual(parsedEmpty, .init(execPath: nil, arguments: ["serve"]))

        let trunc = buildProcargs2(argc: 2, execPath: "/Users/dev/bin/w", args: ["w", "cut"], terminateLast: false)
        let parsedTrunc = DarwinProcessScanner.parseKernProcargs2Details(trunc)
        XCTAssertEqual(parsedTrunc, .init(execPath: "/Users/dev/bin/w", arguments: []))
        let accept = DarwinProcessScanner.shouldAcceptInitialProcargs2
        XCTAssertFalse(accept(parsedTrunc, 8184, 8192))
        XCTAssertTrue(accept(parsedTrunc, 128, 8192))
        XCTAssertTrue(accept(parsed, 8184, 8192))

        var badUTF8 = Data()
        var one: Int32 = 1
        badUTF8.append(Data(bytes: &one, count: 4))
        badUTF8.append(Data("/Users/dev/bin/a\0\0".utf8))
        badUTF8.append(contentsOf: [0xFF, 0xFE, 0x00])
        let parsedBad = DarwinProcessScanner.parseKernProcargs2Details(badUTF8)
        XCTAssertEqual(parsedBad, .init(execPath: "/Users/dev/bin/a", arguments: []))
        XCTAssertEqual(DarwinProcessScanner.parseKernProcargs2Details(Data([1])), .init(execPath: nil, arguments: []))
    }

    func testResolveUnlinkedExecutablePathPrecedenceAndStrictGuards() {
        let resolve = DarwinProcessScanner.resolveUnlinkedExecutablePath
        XCTAssertNil(resolve(makeVnode(inode: 10, links: 1, region: "/Users/a/b"), "/Users/a/b"))
        XCTAssertNil(resolve(makeVnode(inode: 0, region: "/Users/a/b"), "/Users/a/b"))
        XCTAssertEqual(resolve(makeVnode(inode: 11, region: "/private/tmp//a/w"), "/tmp/a/w"), "/private/tmp/a/w")

        let collapsed = makeVnode(inode: 12, region: "/workerd")
        let fullExec = "/Users/dev/his.fm/node_modules/@cloudflare/workerd/bin/workerd"
        XCTAssertEqual(resolve(collapsed, fullExec), fullExec)
        XCTAssertEqual(resolve(collapsed, "/Users/dev/bin/WORKERD"), "/Users/dev/bin/WORKERD")

        for rejected in [nil, "", "./workerd", "bin/workerd", "/workerd", "//workerd", "/Users/dev/bin/other"] {
            XCTAssertNil(resolve(collapsed, rejected))
        }
        XCTAssertNil(resolve(makeVnode(inode: 12, region: nil), fullExec))
    }

    func testProcessTreeBuilderProtectsUnlinkedAppsLaunchersAndSelfViaRegionPath() {
        let orcaVnode = makeVnode(inode: 99, region: "/private/var/folders/x/ShipIt/Orca.APP//Contents/MacOS/orca-x")
        let procs = [
            makeRawProc(pid: 18927, comm: "alias", exe: "/private/tmp/moved-bin", vnode: orcaVnode, port: 9901),
            makeRawProc(
                pid: 18928,
                comm: "helper",
                exe: "/Applications/Demo.app//Contents/MacOS/DemoHelper",
                vnode: makeVnode(inode: 100, region: "/DemoHelper"),
                port: 9902
            ),
            makeRawProc(
                pid: 18929,
                comm: "my-alias",
                exe: "/Users/dev/.local/bin/my-alias",
                vnode: makeVnode(inode: 101, region: "/herdr-core"),
                port: 9903
            ),
            makeRawProc(
                pid: 18930,
                comm: "alias",
                exe: "/Users/dev/bin/alias",
                vnode: makeVnode(inode: 102, region: "/LoftApp"),
                port: 9904
            )
        ]
        var cfg = LoftConfig.default
        cfg.ownership.launchers.append(contentsOf: ["Orca", "herdr-core"])
        let builder = ProcessTreeBuilder(config: cfg, currentUID: 501, selfPID: 99999)
        let trees = builder.build(
            processes: procs,
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:]),
            services: [],
            pidStates: [:],
            caddyRoutes: []
        ).flatMap(\.trees)
        XCTAssertEqual(trees.first { $0.root.pid == 18927 }?.root.role, .launcherHost)
        XCTAssertEqual(trees.first { $0.root.pid == 18928 }?.root.role, .nonLauncherAppBundle)
        XCTAssertEqual(trees.first { $0.root.pid == 18929 }?.root.role, .launcherHost)
        XCTAssertNil(trees.first { $0.root.pid == 18930 })
    }

    func testSafeTerminatorValidationAndRedlinesForUnlinkedExecutables() throws {
        let dir = try makeTempDir("val")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let term = SafeTerminator(paths: paths, currentUID: 501, selfPID: 99999)
        let validVnode = makeVnode(inode: 98, region: "/workerd")
        let validExe = "/Users/nocoo/workspace/his.fm/node_modules/@cloudflare/workerd/bin/workerd"
        let (okGroup, okTree) = makeNode(exe: validExe, vnode: validVnode)
        let plan = try term.buildPlan(group: okGroup, trees: [okTree], scope: .tree, targetLabel: "p", config: .default)
        XCTAssertEqual(plan.orderedNodes.first?.executableVnode, validVnode)

        let rejected: [(String?, ExecutableVnodeIdentity?)] = [
            (nil, validVnode),
            ("relative/workerd", validVnode),
            (validExe, makeVnode(inode: 2, links: 1, region: "/workerd")),
            (validExe, makeVnode(inode: 0, region: "/workerd")),
            (validExe, makeVnode(inode: 2, uid: 0, region: "/workerd")),
            (validExe, makeVnode(inode: 2, region: "/usr//bin/workerd")),
            (validExe, makeVnode(inode: 2, region: "/Applications/Demo.APP/Contents/MacOS/Demo")),
            ("/Users/dev/../../../System/Library/x", validVnode),
            ("//bin/sh", validVnode)
        ]
        for (idx, item) in rejected.enumerated() {
            let (grp, tree) = makeNode(exe: item.0, vnode: item.1)
            XCTAssertThrowsError(
                try term.buildPlan(group: grp, trees: [tree], scope: .tree, targetLabel: "x", config: .default),
                "Expected rejection for case \(idx)"
            ) { err in
                XCTAssertEqual((err as? LoftError)?.exitCode, 3)
            }
        }
    }
}

extension UnlinkedExecutableHardeningTests {
    func testSafeTerminatorUnlinkedStopAndForceToken() async throws {
        let dir = try makeTempDir("stop")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let vnode = makeVnode(inode: 98, region: "/workerd")
        let exe = "/Users/nocoo/workspace/his.fm/node_modules/@cloudflare/workerd/bin/workerd"
        let (group, tree) = makeNode(pid: 70986, exe: exe, vnode: vnode)
        let live = LiveProcessIdentity(
            pid: 70986,
            startTimeEpochUs: 7_098_600,
            uid: 501,
            executablePath: exe,
            executableVnode: vnode
        )

        let sig1 = UnlinkedTestSignaler()
        sig1.currentLiveByPID[70986] = live
        let stopped = try await makeTerminator(paths: paths, sig: sig1).stop(
            group: group,
            trees: [tree],
            targetLabel: "hisfm",
            config: .default
        )
        XCTAssertEqual(stopped, .stopped(signaledPIDs: [70986]))

        let sig2 = UnlinkedTestSignaler()
        sig2.removeOnSignal = false
        sig2.currentLiveByPID[70986] = live
        let term2 = makeTerminator(paths: paths, sig: sig2)
        let res = try await term2.stop(
            group: group,
            trees: [tree],
            targetLabel: "hisfm",
            config: .default,
            timeoutOverrideSec: 1
        )
        guard case let .gracefulTimeout(token, surviving) = res else { return XCTFail("Expected gracefulTimeout") }
        XCTAssertEqual(surviving, [70986])
        XCTAssertEqual(token.survivingInstances.first?.executableVnode, vnode)

        sig2.removeOnSignal = true
        let killed = try await term2.redeemForceToken(tokenId: token.tokenId, expectedTargetLabel: "hisfm")
        XCTAssertEqual(killed, .killed(killedPIDs: [70986], alreadyExitedPIDs: []))
    }

    func testSafeTerminatorRejectsVnodeMismatches() async throws {
        let dir = try makeTempDir("toctou")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let exe = "/Users/nocoo/workspace/his.fm/workerd"
        let (grp, tree) = makeNode(pid: 801, exe: exe, vnode: makeVnode(device: 16, inode: 100))

        let badSpecs: [(String?, ExecutableVnodeIdentity?)] = [
            (exe, nil),
            (exe, makeVnode(device: 16, inode: 200)),
            (exe, makeVnode(device: 17, inode: 100)),
            (exe, makeVnode(device: 16, inode: 100, links: 1)),
            ("/Users/nocoo/other/workerd", makeVnode(device: 16, inode: 100))
        ]
        for (liveExe, liveVnode) in badSpecs {
            let sig = UnlinkedTestSignaler()
            sig.currentLiveByPID[801] = LiveProcessIdentity(
                pid: 801,
                startTimeEpochUs: 80_100,
                uid: 501,
                executablePath: liveExe,
                executableVnode: liveVnode
            )
            do {
                _ = try await makeTerminator(paths: paths, sig: sig).stop(
                    group: grp,
                    trees: [tree],
                    targetLabel: "m",
                    config: .default
                )
                XCTFail("Expected indeterminate error")
            } catch let err as LoftError {
                XCTAssertEqual(err.code, .indeterminate)
                XCTAssertTrue(sig.sentSignals.isEmpty)
            }
        }
    }

    func testSafeTerminatorUpgradesMidStopUnlinkToken() async throws {
        let dir = try makeTempDir("midtok")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let exe = "/Users/nocoo/workspace/his.fm/workerd"
        let (grp, tree) = makeNode(pid: 802, exe: exe, vnode: nil)
        let vnodeMid = makeVnode(inode: 333)
        let sigMid = UnlinkedTestSignaler()
        sigMid.removeOnSignal = false
        sigMid.currentLiveByPID[802] = LiveProcessIdentity(
            pid: 802,
            startTimeEpochUs: 80_200,
            uid: 501,
            executablePath: exe,
            executableVnode: vnodeMid
        )
        let res = try await makeTerminator(paths: paths, sig: sigMid).stop(
            group: grp,
            trees: [tree],
            targetLabel: "mid",
            config: .default,
            timeoutOverrideSec: 1
        )
        guard case let .gracefulTimeout(midTok, _) = res else { return XCTFail("Expected timeout") }
        XCTAssertEqual(midTok.survivingInstances.first?.executableVnode, vnodeMid)
    }

    private func makeLocked(
        pid: Int32,
        uid: UInt32 = 501,
        exe: String,
        vnode: ExecutableVnodeIdentity? = nil
    ) -> LockedTargetNode {
        LockedTargetNode(
            pid: pid,
            startTimeEpochUs: 1,
            uid: uid,
            executablePath: exe,
            executableVnode: vnode,
            listeningPorts: [],
            name: "x"
        )
    }

    func testRedeemForceTokenRejectsTamperedTokensAndRoot() async throws {
        let dir = try makeTempDir("tok")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let sig = UnlinkedTestSignaler()
        let tampered: [LockedTargetNode] = [
            makeLocked(pid: 1, exe: "/opt/bin/x"),
            makeLocked(pid: 500, uid: 0, exe: "/opt/bin/x"),
            makeLocked(pid: 501, exe: "/Applications/Demo.APP/Contents/MacOS/Demo"),
            makeLocked(pid: 502, exe: "/opt/bin/x", vnode: makeVnode(inode: 5, links: 1)),
            makeLocked(pid: 503, exe: "/usr/bin/python3", vnode: makeVnode(inode: 5, region: "/python3"))
        ]
        let term = makeTerminator(paths: paths, sig: sig)
        for target in tampered {
            let tok = ForceCloseToken(
                savedTargetLabel: "t",
                scope: .tree,
                survivingInstances: [target],
                expiresAtEpochSec: 1_750_000_120
            )
            let url = paths.tokensDir.appendingPathComponent("\(tok.tokenId).json")
            try AtomicFileWriter.write(JSONEncoder().encode(tok), to: url, permissions: 0o600)
            do {
                _ = try await term.redeemForceToken(tokenId: tok.tokenId, expectedTargetLabel: "t")
                XCTFail("Expected targetProtected for pid \(target.pid)")
            } catch let err as LoftError {
                XCTAssertEqual(err.code, .targetProtected)
            }
        }
        do {
            _ = try await makeTerminator(paths: paths, sig: sig, uid: 0).redeemForceToken(tokenId: "any")
            XCTFail("Expected root rejection")
        } catch let err as LoftError {
            XCTAssertEqual(err.code, .targetProtected)
        }
    }

    func testDarwinScannerResolvesRealUnlinkedBinaryWithReadyHandshake() throws {
        let dir = try makeTempDir("real")
        defer { try? FileManager.default.removeItem(at: dir) }
        let nestedDir = dir.appendingPathComponent("pkg/bin")
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let srcURL = nestedDir.appendingPathComponent("s.c")
        let binURL = nestedDir.appendingPathComponent("loft-unlinked-sleep")
        let cCode = "#include <unistd.h>\nint main(){ write(1,\"R\",1); for(;;) sleep(1); }\n"
        try cCode.write(to: srcURL, atomically: true, encoding: .utf8)
        let cc = Process()
        cc.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
        cc.arguments = [srcURL.path, "-o", binURL.path]
        try cc.run()
        cc.waitUntilExit()
        XCTAssertEqual(cc.terminationStatus, 0)

        let pipe = Pipe()
        let proc = Process()
        proc.executableURL = binURL
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        let childPID = proc.processIdentifier
        defer {
            _ = Darwin.kill(childPID, SIGKILL)
            proc.waitUntilExit()
        }
        XCTAssertEqual(try pipe.fileHandleForReading.read(upToCount: 1), Data("R".utf8))

        let scanner = DarwinProcessScanner()
        let before = scanner.inspectLiveIdentity(pid: childPID)
        XCTAssertEqual(before?.executablePath, binURL.path)
        XCTAssertNil(before?.executableVnode)

        try FileManager.default.removeItem(at: dir.appendingPathComponent("pkg"))

        let after = try XCTUnwrap(scanner.inspectLiveIdentity(pid: childPID))
        XCTAssertEqual(after.executablePath, binURL.path)
        XCTAssertEqual(after.executableVnode?.isUnlinked, true)
        XCTAssertEqual(after.executableVnode?.ownerUID, getuid())
        XCTAssertGreaterThan(after.executableVnode?.inode ?? 0, 0)

        let scanRes = scanner.scan(includeDetailsForNonListeners: [childPID])
        let scanned = try XCTUnwrap(scanRes.processes.first { $0.pid == childPID })
        XCTAssertEqual(scanned.executablePath, binURL.path)
        XCTAssertEqual(scanned.executableVnode?.isUnlinked, true)
        XCTAssertEqual(scanned.executableVnode?.inode, after.executableVnode?.inode)
    }
}

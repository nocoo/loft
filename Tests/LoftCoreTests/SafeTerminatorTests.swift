import Darwin
import Foundation
import XCTest
@testable import LoftCore

private final class StubSignaler: ProcessSignaling, @unchecked Sendable {
    var sentSignals: [(Int32, Int32)] = []
    var errnoByPID: [Int32: Int32] = [:]
    var onSignal: (@Sendable (Int32, Int32) -> Void)?

    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        sentSignals.append((signal, pid))
        onSignal?(signal, pid)
        return errnoByPID[pid] ?? 0
    }
}

private final class StubIdentityChecker: ProcessIdentityChecking, @unchecked Sendable {
    var liveByPID: [Int32: LiveProcessIdentity] = [:]
    var portOwners: [Int: Set<Int32>] = [:]

    func liveIdentity(pid: Int32) -> LiveProcessIdentity? {
        liveByPID[pid]
    }

    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] {
        portOwners.filter { ports.contains($0.key) }
    }
}

private final class ManualClock: ClockProviding, @unchecked Sendable {
    var nowNs: UInt64 = 1_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_000_000)

    func nowUptimeNs() -> UInt64 { nowNs }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws {
        nowNs += nanoseconds
    }
}

final class SafeTerminatorTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var paths = ConfigPaths(
        configDir: URL(fileURLWithPath: "/tmp"),
        logDir: URL(fileURLWithPath: "/tmp/logs"),
        globalLaunchdLockDir: URL(fileURLWithPath: "/tmp/gl"),
        userLaunchAgentsDir: URL(fileURLWithPath: "/tmp/la"),
        isCustomProfile: true
    )

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-st-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        paths = try ConfigPaths.resolve(cliConfigDir: tmpDir.path, environment: [:], homeDirectory: "/Users/tester")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func makeNode(
        pid: Int32,
        role: NodeBoundaryRole = .normal,
        exe: String = "/opt/bin/bun",
        uid: UInt32 = 501,
        children: [ProcessNode] = []
    ) -> ProcessNode {
        ProcessNode(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: uid,
            startTimeEpochUs: Int64(pid) * 100,
            name: URL(fileURLWithPath: exe).lastPathComponent,
            executablePath: exe,
            commandLine: exe,
            cwd: "/ws/app",
            footprintBytes: 1_000_000,
            cpuPercent: 1.0,
            listeningSockets: pid == 100 ? [ListeningSocket(port: 7070, addresses: ["127.0.0.1"])] : [],
            role: role,
            isLeaf: children.isEmpty,
            children: children
        )
    }

    private func makeTreeAndGroup(
        root: ProcessNode,
        section: ServiceSection = .dev,
        launchdUnknown: Bool = false
    ) -> (ServiceGroup, ProcessTree) {
        var all: [ProcessNode] = []
        func walk(_ node: ProcessNode) {
            all.append(node)
            node.children.forEach(walk)
        }
        walk(root)
        let tree = ProcessTree(
            root: root,
            allNodes: all,
            totalFootprintBytes: 1_000_000,
            totalCPUPercent: 1.0,
            listeningSockets: root.listeningSockets,
            origin: OriginInfo(kind: .terminal, label: "Terminal"),
            launchdStateUnknown: launchdUnknown
        )
        let group = ServiceGroup(projectKey: "app", section: section, title: "app", isOwnProject: true, trees: [tree])
        return (group, tree)
    }

    private struct RedlineCase {
        let group: ServiceGroup
        let tree: ProcessTree
        let config: TerminationConfig
    }

    func testProtectionRedlinesRejectForbiddenTargets() {
        let term = SafeTerminator(paths: paths, currentUID: 501, selfPID: 999)
        var unprot = TerminationConfig.default
        unprot.protectAppsAndSystem = false
        let pairs: [(ServiceGroup, ProcessTree)] = [
            makeTreeAndGroup(root: makeNode(pid: 100, uid: 0)),
            makeTreeAndGroup(root: makeNode(pid: 1)),
            makeTreeAndGroup(root: makeNode(pid: 999)),
            makeTreeAndGroup(root: makeNode(pid: 100, role: .launcherHost)),
            makeTreeAndGroup(root: makeNode(pid: 100, role: .nonLauncherAppBundle)),
            makeTreeAndGroup(root: makeNode(pid: 100, role: .nonGuiLaunchdJobRoot)),
            makeTreeAndGroup(root: makeNode(pid: 100, exe: "/System/Library/x")),
            makeTreeAndGroup(root: makeNode(pid: 100), launchdUnknown: true)
        ]
        for (idx, pair) in pairs.enumerated() {
            let cfg = (idx == 3 || idx == 4) ? unprot : TerminationConfig.default
            XCTAssertThrowsError(
                try term.buildPlan(group: pair.0, trees: [pair.1], scope: .tree, targetLabel: "x", config: cfg)
            ) { err in
                XCTAssertEqual((err as? LoftError)?.exitCode, 3, "Failed case \(idx)")
            }
        }
        let rootTerm = SafeTerminator(paths: paths, currentUID: 0, selfPID: 999)
        let valid = makeTreeAndGroup(root: makeNode(pid: 100))
        XCTAssertThrowsError(
            try rootTerm.buildPlan(group: valid.0, trees: [valid.1], scope: .tree, targetLabel: "x", config: .default)
        ) { err in
            XCTAssertEqual((err as? LoftError)?.exitCode, 3)
        }
    }

    func testSinglePidContractEnforcesDevVerifiedLeafOnly() {
        let leaf = makeNode(pid: 102)
        let mid = makeNode(pid: 101, children: [leaf])
        let root = makeNode(pid: 100, children: [mid])
        let devPair = makeTreeAndGroup(root: root, section: .dev)
        let svcPair = makeTreeAndGroup(root: root, section: .services)
        let term = SafeTerminator(paths: paths, currentUID: 501, selfPID: 999)

        let plan = try? term.buildPlan(
            group: devPair.0,
            trees: [devPair.1],
            scope: .singlePid(102),
            targetLabel: "port:7070",
            config: .default
        )
        XCTAssertEqual(plan?.orderedNodes.map(\.pid), [102])

        for badScope in [CloseScope.singlePid(100), CloseScope.singlePid(101)] {
            XCTAssertThrowsError(
                try term.buildPlan(
                    group: devPair.0,
                    trees: [devPair.1],
                    scope: badScope,
                    targetLabel: "port:7070",
                    config: .default
                )
            ) { err in
                XCTAssertEqual((err as? LoftError)?.exitCode, 3)
            }
        }
        XCTAssertThrowsError(
            try term.buildPlan(
                group: svcPair.0,
                trees: [svcPair.1],
                scope: .singlePid(102),
                targetLabel: "id:app",
                config: .default
            )
        ) { err in
            XCTAssertEqual((err as? LoftError)?.exitCode, 3)
        }
    }

    func testGracefulStopTOCTOUAndPortReassignment() async throws {
        let leaf = makeNode(pid: 101)
        let root = makeNode(pid: 100, children: [leaf])
        let (group, tree) = makeTreeAndGroup(root: root)
        let signaler = StubSignaler()
        let checker = StubIdentityChecker()
        checker.liveByPID[100] = LiveProcessIdentity(
            pid: 100,
            startTimeEpochUs: 10000,
            uid: 501,
            executablePath: "/opt/bin/bun"
        )
        checker.liveByPID[101] = LiveProcessIdentity(
            pid: 101,
            startTimeEpochUs: 99999,
            uid: 501,
            executablePath: "/opt/bin/bun"
        )
        signaler.onSignal = { _, pid in
            if pid == 100 { checker.liveByPID.removeValue(forKey: 100) }
        }
        let term = SafeTerminator(
            paths: paths,
            signaler: signaler,
            identityChecker: checker,
            clock: ManualClock(),
            currentUID: 501,
            selfPID: 999
        )
        let outcome = try await term.stop(
            group: group,
            trees: [tree],
            targetLabel: "port:7070",
            config: .default,
            dryRun: false
        )
        XCTAssertEqual(outcome, .stopped(signaledPIDs: [100]))

        checker.liveByPID[100] = LiveProcessIdentity(
            pid: 100,
            startTimeEpochUs: 10000,
            uid: 501,
            executablePath: "/opt/bin/bun"
        )
        checker.portOwners[7070] = [555]
        let reassigned = try await term.stop(group: group, trees: [tree], targetLabel: "port:7070", config: .default)
        XCTAssertEqual(reassigned, .portReassigned(port: 7070, ownerPIDs: [555]))
    }

    func testTimeoutPersistsTokenAndSingleUseRedemption() async throws {
        let leaf = makeNode(pid: 101)
        let root = makeNode(pid: 100, children: [leaf])
        let (group, tree) = makeTreeAndGroup(root: root)
        let signaler = StubSignaler()
        let checker = StubIdentityChecker()
        let clock = ManualClock()
        checker.liveByPID[100] = LiveProcessIdentity(
            pid: 100,
            startTimeEpochUs: 10000,
            uid: 501,
            executablePath: "/opt/bin/bun"
        )
        checker.liveByPID[101] = LiveProcessIdentity(
            pid: 101,
            startTimeEpochUs: 10100,
            uid: 501,
            executablePath: "/opt/bin/bun"
        )

        let term = SafeTerminator(
            paths: paths,
            signaler: signaler,
            identityChecker: checker,
            clock: clock,
            currentUID: 501,
            selfPID: 999
        )
        let outcome = try await term.stop(
            group: group,
            trees: [tree],
            targetLabel: "port:7070",
            config: .default,
            timeoutOverrideSec: 1
        )
        guard case let .gracefulTimeout(token, surviving) = outcome else {
            return XCTFail("Expected gracefulTimeout")
        }
        XCTAssertEqual(surviving, [101, 100])

        signaler.onSignal = { sig, pid in
            if sig == SIGKILL { checker.liveByPID.removeValue(forKey: pid) }
        }
        let redeemed = try await term.redeemForceToken(tokenId: token.tokenId, expectedTargetLabel: "port:7070")
        XCTAssertEqual(redeemed, .killed(killedPIDs: [101, 100], alreadyExitedPIDs: []))

        do {
            _ = try await term.redeemForceToken(tokenId: token.tokenId, expectedTargetLabel: nil)
            XCTFail("Expected replay failure")
        } catch let err as LoftError {
            XCTAssertEqual(err.code, .invalidArgs)
        }
    }

    func testTokenExpiryWrongTargetMissingAndSystemSignalAdapter() async throws {
        let adapter = SystemProcessSignalAdapter()
        XCTAssertEqual(adapter.sendSignal(0, to: ProcessInfo.processInfo.processIdentifier), 0)
        XCTAssertEqual(adapter.liveIdentity(pid: ProcessInfo.processInfo.processIdentifier)?.uid, getuid())
        _ = adapter.activePortOwners(ports: [1])

        let clock = ManualClock()
        let checker = StubIdentityChecker()
        checker.liveByPID[200] = LiveProcessIdentity(
            pid: 200,
            startTimeEpochUs: 20000,
            uid: 501,
            executablePath: "/opt/bin/bun"
        )
        let term = SafeTerminator(
            paths: paths,
            signaler: StubSignaler(),
            identityChecker: checker,
            clock: clock,
            currentUID: 501,
            selfPID: 999,
            tokenTTLSeconds: 5
        )
        let (group, tree) = makeTreeAndGroup(root: makeNode(pid: 200))
        let outcome = try await term.stop(
            group: group,
            trees: [tree],
            targetLabel: "port:7070",
            config: .default,
            timeoutOverrideSec: 1
        )
        guard case let .gracefulTimeout(token, _) = outcome else { return XCTFail("Expected timeout") }

        do {
            _ = try await term.redeemForceToken(tokenId: token.tokenId, expectedTargetLabel: "port:9999")
            XCTFail("Expected label mismatch")
        } catch let err as LoftError { XCTAssertEqual(err.code, .invalidArgs) }

        clock.date = clock.date.addingTimeInterval(30)
        do {
            _ = try await term.redeemForceToken(tokenId: token.tokenId)
            XCTFail("Expected expired token")
        } catch let err as LoftError { XCTAssertEqual(err.code, .invalidArgs) }

        do {
            _ = try await term.redeemForceToken(tokenId: "nonexistent")
            XCTFail("Expected missing token")
        } catch let err as LoftError { XCTAssertEqual(err.code, .notFound) }
    }
}

import Darwin
import Foundation
import XCTest
@testable import LoftCore

private final class R3Launchctl: LaunchctlExecuting, @unchecked Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        if arguments == ["list"] {
            return .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n", stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class R3Resolver: ShellPathResolving, @unchecked Sendable {
    func effectivePath(override: String?) -> String { "/opt/bin:/usr/bin" }
    func resolveExecutable(_ command: String, path: String, cwd: String?) -> String? { "/opt/bin/bun" }
}

private final class R3Spawner: ProcessSpawning, @unchecked Sendable {
    var pids: [Int32] = [9101, 9102]
    func spawn(request: SpawnRequest) throws -> Int32 {
        pids.isEmpty ? 9199 : pids.removeFirst()
    }
}

private final class R3Clock: ClockProviding, @unchecked Sendable {
    var ns: UInt64 = 1_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_060_000)
    func nowUptimeNs() -> UInt64 { ns }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { ns += nanoseconds }
}

private final class R3SignalMock: ProcessSignaling, ProcessIdentityChecking, @unchecked Sendable {
    var alive = true
    var pidStateCapture: (() -> RuntimeLaunchState?)?
    var observedStateOnSignal: RuntimeLaunchState?
    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        observedStateOnSignal = pidStateCapture?()
        alive = false
        return 0
    }
    func liveIdentity(pid: Int32) -> LiveProcessIdentity? {
        alive ? LiveProcessIdentity(pid: pid, startTimeEpochUs: 100, uid: 501, executablePath: "/opt/bin/bun") : nil
    }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }
}

final class Round3RegressionTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var paths = ConfigPaths(
        configDir: URL(fileURLWithPath: "/tmp/c"),
        logDir: URL(fileURLWithPath: "/tmp/l"),
        globalLaunchdLockDir: URL(fileURLWithPath: "/tmp/g"),
        userLaunchAgentsDir: URL(fileURLWithPath: "/tmp/la"),
        isCustomProfile: true
    )

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-r3-\(UUID().uuidString.prefix(6))")
        paths = ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
        try FileManager.default.createDirectory(at: paths.userLaunchAgentsDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testCommandTokenizerLosslessRoundTripForEdgeCases() {
        let samples: [[String]] = [
            ["bun", "run", "dev"],
            ["node", "-e", "a b", "a\\b", "", "\\d+", "a'b", "c\"d", ""]
        ]
        for argv in samples {
            let formatted = CommandTokenizer.format(argv)
            let parsed = CommandTokenizer.parse(formatted)
            XCTAssertEqual(parsed, argv, "Failed round-trip for \(argv) -> \(formatted)")
        }
        XCTAssertEqual(CommandTokenizer.parse("a\\\\b \"\" '' \\d+"), ["a\\b", "", "", "d+"])
    }

    func testStoppingStatePreservesIdentityDuplicateGuardAndFailureRestore() async throws {
        let liveProc = Process()
        liveProc.executableURL = URL(fileURLWithPath: "/bin/sleep")
        liveProc.arguments = ["10"]
        try liveProc.run()
        defer { if liveProc.isRunning { liveProc.terminate(); liveProc.waitUntilExit() } }
        let spawner = R3Spawner()
        spawner.pids = [liveProc.processIdentifier]
        let runner = ManagedProcessRunner(paths: paths, spawner: spawner, pathResolver: R3Resolver())
        let svc = ServiceDefinition(id: "st1", name: "ST1", mode: .loft, cwd: tmpDir.path, command: ["sleep", "10"])
        let state = try runner.start(service: svc, config: .default, owner: "cli")
        let lease = try XCTUnwrap(try runner.markStopping(serviceId: "st1"))

        let rawProc = RawProcessInfo(
            pid: liveProc.processIdentifier,
            ppid: 1,
            pgid: liveProc.processIdentifier,
            uid: getuid(),
            comm: "sleep",
            startTimeEpochUs: state.startTimeEpochUs ?? 0,
            executablePath: "/bin/sleep",
            arguments: ["sleep", "10"],
            cwd: tmpDir.path
        )
        let groups = ProcessTreeBuilder(config: .default).build(
            processes: [rawProc],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:]),
            services: [svc],
            pidStates: ["st1": try XCTUnwrap(try runner.readPidState(serviceId: "st1"))],
            caddyRoutes: []
        )
        XCTAssertEqual(groups.first?.section, .services)
        XCTAssertEqual(groups.first?.trees.first?.root.role, .managedServiceRoot)
        XCTAssertThrowsError(try runner.start(service: svc, config: .default, owner: "cli"))
        runner.finalizeStopping(lease: lease, stopped: false)
        XCTAssertEqual(try runner.readPidState(serviceId: "st1")?.state, .running)
    }

    func testStaleStopLeaseCannotDeleteOrMutateNewGeneration() throws {
        let sig = R3SignalMock()
        let spawner = R3Spawner()
        spawner.pids = [9101, 9102]
        let runner = ManagedProcessRunner(
            paths: paths,
            spawner: spawner,
            pathResolver: R3Resolver(),
            identityChecker: sig
        )
        let svc = ServiceDefinition(id: "gen", name: "GEN", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        _ = try runner.start(service: svc, config: .default, owner: "cli")
        let staleLease = try XCTUnwrap(try runner.markStopping(serviceId: "gen"))
        sig.alive = false
        _ = try runner.clearPidStateIfGenerationMatches(serviceId: "gen", generation: 1)
        sig.alive = true
        _ = try runner.start(service: svc, config: .default, owner: "cli")
        _ = try runner.markStopping(serviceId: "gen")

        runner.finalizeStopping(lease: staleLease, stopped: true)
        XCTAssertEqual(try runner.readPidState(serviceId: "gen")?.generation, 2)
        XCTAssertEqual(try runner.readPidState(serviceId: "gen")?.state, .stopping)

        runner.finalizeStopping(lease: staleLease, stopped: false)
        XCTAssertEqual(try runner.readPidState(serviceId: "gen")?.state, .stopping)
    }

    func testPromoteOwnershipConflictAndConditionalArtifactCleanup() throws {
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: R3Launchctl(),
            pathResolver: R3Resolver(),
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "own1", name: "OWN1", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        try store.create(svc)
        let plistURL = paths.userLaunchAgentsDir.appendingPathComponent("com.loft.own1.plist")
        let foreignTx = TransitionSnapshot(
            operationId: "other-op",
            direction: .promote,
            serviceId: "own1",
            targetLabel: "com.loft.own1",
            targetPlistPath: plistURL.path,
            originConfigDir: paths.configDir.path,
            previousService: svc,
            wasLoaded: false,
            wasRunning: false
        )
        try mgr.writeTransitionAndOwnerMarker(transition: foreignTx, plistData: Data("p".utf8))
        mgr.clearTransitionArtifacts(serviceId: "own1", label: "com.loft.own1", operationId: "stale-op")
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.transitionURL(for: "own1").path))
        let markerPath = paths.launchdOwnerMarkerURL(forLabel: "com.loft.own1").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerPath))

        let spec = PromoteCommitSpec(
            service: svc,
            label: "com.loft.own1",
            plistURL: plistURL,
            plistData: Data("p".utf8),
            keepAlive: false,
            runAtLoad: false,
            noStart: false,
            transition: TransitionSnapshot(
                operationId: "stale-op",
                direction: .promote,
                serviceId: "own1",
                targetLabel: "com.loft.own1",
                targetPlistPath: plistURL.path,
                originConfigDir: paths.configDir.path,
                previousService: svc,
                wasLoaded: false,
                wasRunning: false
            )
        )
        XCTAssertThrowsError(try mgr.commitPromoteTransaction(spec: spec, serviceStore: store))
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))
    }

    func testPromoteRejectsMismatchedTransitionOriginConfigDir() throws {
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: R3Launchctl(),
            pathResolver: R3Resolver(),
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "org1", name: "ORG1", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        try store.create(svc)
        let plistURL = paths.userLaunchAgentsDir.appendingPathComponent("com.loft.org1.plist")
        let mismatchedTx = TransitionSnapshot(
            operationId: "same-op",
            direction: .promote,
            serviceId: "org1",
            targetLabel: "com.loft.org1",
            targetPlistPath: plistURL.path,
            originConfigDir: "/tmp/other-profile",
            previousService: svc,
            wasLoaded: false,
            wasRunning: false
        )
        try mgr.persistTransitionSnapshot(mismatchedTx)
        let marker = LaunchdOwnerMarker(
            operationId: "same-op",
            serviceId: "org1",
            targetLabel: "com.loft.org1",
            originConfigDir: paths.configDir.path,
            targetPlistPath: plistURL.path
        )
        try AtomicFileWriter.write(
            try JSONEncoder().encode(marker),
            to: paths.launchdOwnerMarkerURL(forLabel: "com.loft.org1"),
            permissions: 0o600
        )
        let spec = PromoteCommitSpec(
            service: svc,
            label: "com.loft.org1",
            plistURL: plistURL,
            plistData: Data("p".utf8),
            keepAlive: false,
            runAtLoad: false,
            noStart: false,
            transition: mismatchedTx
        )
        XCTAssertThrowsError(try mgr.commitPromoteTransaction(spec: spec, serviceStore: store)) { err in
            XCTAssertEqual((err as? LoftError)?.code, .indeterminate)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: plistURL.path))
    }

    func testPromoteMarksStoppingBeforeTerminate() async throws {
        let sig = R3SignalMock()
        let spawner = R3Spawner()
        spawner.pids = [9101]
        let runner = ManagedProcessRunner(
            paths: paths,
            spawner: spawner,
            pathResolver: R3Resolver(),
            identityChecker: sig
        )
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: R3Launchctl(),
            pathResolver: R3Resolver(),
            terminator: SafeTerminator(paths: paths, signaler: sig, identityChecker: sig, clock: R3Clock()),
            runner: runner,
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "pm1", name: "PM1", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        try store.create(svc)
        sig.alive = true
        _ = try runner.start(service: svc, config: .default, owner: "app")
        sig.pidStateCapture = { try? runner.readPidState(serviceId: "pm1")?.state }
        let report = ServiceStateReport(service: svc, state: .runningManaged, matchedTrees: [makeSampleTree()])
        let availSnap = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        let req = PromoteRequest(
            service: svc,
            options: PromoteOptions(),
            config: .default,
            stateReport: report,
            launchdSnapshot: availSnap
        )
        _ = try await mgr.promote(request: req, serviceStore: store)
        XCTAssertEqual(sig.observedStateOnSignal, .stopping)
    }

    private func makeSampleTree() -> ProcessTree {
        let node = ProcessNode(
            pid: 9101,
            ppid: 1,
            pgid: 9101,
            uid: 501,
            startTimeEpochUs: 100,
            name: "bun",
            executablePath: "/opt/bin/bun",
            arguments: ["bun"],
            commandLine: "bun",
            cwd: tmpDir.path,
            footprintBytes: 10,
            cpuPercent: 0,
            listeningSockets: [],
            role: .managedServiceRoot,
            isLeaf: true
        )
        return ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 10,
            totalCPUPercent: 0,
            listeningSockets: [],
            origin: OriginInfo(kind: .app, label: "pm1")
        )
    }
}

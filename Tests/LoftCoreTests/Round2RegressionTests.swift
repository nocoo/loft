import Darwin
import Foundation
import XCTest
@testable import LoftCore

private final class R2Launchctl: LaunchctlExecuting, @unchecked Sendable {
    var calls: [[String]] = []
    var failCommands: Set<String> = []
    var listStdout = "PID\tStatus\tLabel\n"

    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        calls.append(arguments)
        if let first = arguments.first, failCommands.contains(first) {
            return .success(CommandOutput(exitCode: 1, stdout: "", stderr: "fail"))
        }
        if arguments == ["list"] {
            return .success(CommandOutput(exitCode: 0, stdout: listStdout, stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class R2Resolver: ShellPathResolving, @unchecked Sendable {
    func effectivePath(override: String?) -> String { "/opt/bin:/usr/bin" }
    func resolveExecutable(_ command: String, path: String, cwd: String?) -> String? { "/opt/bin/bun" }
}

private final class R2Spawner: ProcessSpawning, @unchecked Sendable {
    var pids: [Int32] = [9101, 9102]
    func spawn(request: SpawnRequest) throws -> Int32 {
        pids.isEmpty ? 9199 : pids.removeFirst()
    }
}

private final class R2StdoutBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    func append(_ chunk: String) {
        lock.lock()
        text += chunk
        lock.unlock()
    }
    func value() -> String {
        lock.lock()
        let copy = text
        lock.unlock()
        return copy
    }
}

private final class R2Clock: ClockProviding, @unchecked Sendable {
    var ns: UInt64 = 1_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_060_000)
    func nowUptimeNs() -> UInt64 { ns }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { ns += nanoseconds }
}

final class Round2RegressionTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var paths = ConfigPaths(
        configDir: URL(fileURLWithPath: "/tmp/c"),
        logDir: URL(fileURLWithPath: "/tmp/l"),
        globalLaunchdLockDir: URL(fileURLWithPath: "/tmp/g"),
        userLaunchAgentsDir: URL(fileURLWithPath: "/tmp/la"),
        isCustomProfile: true
    )

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-r2-\(UUID().uuidString.prefix(6))")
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

    func testUnavailableLaunchdSnapshotRefusesLifecycleActions() async throws {
        let exec = R2Launchctl()
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: exec,
            pathResolver: R2Resolver(),
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let unavail = LaunchdSnapshot(availability: .unavailable, jobsByPID: [:], jobsByLabel: [:])
        let svc = ServiceDefinition(
            id: "d1",
            name: "D1",
            mode: .launchd,
            cwd: tmpDir.path,
            command: ["bun"],
            launchd: LaunchdConfig(label: "com.loft.d1", plistPath: "/tmp/x.plist", ownedByLoft: true)
        )
        let store = ServiceStore(paths: paths)
        XCTAssertThrowsError(try mgr.start(service: svc, snapshot: unavail))
        XCTAssertThrowsError(try mgr.stop(service: svc, snapshot: unavail))
        XCTAssertThrowsError(try mgr.restart(service: svc, snapshot: unavail))
        XCTAssertThrowsError(
            try mgr.demote(service: svc, deletePlist: false, launchdSnapshot: unavail, serviceStore: store)
        )

        var modeASvc = svc
        modeASvc.mode = .loft
        do {
            _ = try await mgr.promote(
                request: PromoteRequest(
                    service: modeASvc,
                    options: PromoteOptions(),
                    config: .default,
                    stateReport: ServiceStateReport(service: modeASvc, state: .stopped),
                    launchdSnapshot: unavail
                ),
                serviceStore: store
            )
            XCTFail("Expected unavailable rejection")
        } catch let err as LoftError {
            XCTAssertEqual(err.code, .runtimeError)
        }
    }

    func testPromoteBootstrapFailureDoesNotBootoutForeign() async throws {
        let exec = R2Launchctl()
        exec.failCommands.insert("bootstrap")
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: exec,
            pathResolver: R2Resolver(),
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "p1", name: "P1", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        try store.create(svc)
        let avail = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        do {
            _ = try await mgr.promote(
                request: PromoteRequest(
                    service: svc,
                    options: PromoteOptions(),
                    config: .default,
                    stateReport: ServiceStateReport(service: svc, state: .stopped),
                    launchdSnapshot: avail
                ),
                serviceStore: store
            )
            XCTFail("Expected bootstrap failure")
        } catch {}
        XCTAssertFalse(exec.calls.contains(["bootout", "gui/501/com.loft.service.p1"]))
    }

    func testDemoteReconcileChecksMarkerBeforeBootoutAndRejectsExistingMarker() throws {
        let exec = R2Launchctl()
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: exec,
            pathResolver: R2Resolver(),
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "p1", name: "P1", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        try store.create(svc)
        let demotePlist = paths.userLaunchAgentsDir.appendingPathComponent("com.loft.service.p1.plist")
        let demoteData = Data("plist-p1".utf8)
        try demoteData.write(to: demotePlist)
        exec.failCommands = ["bootout"]
        exec.listStdout = "PID\tStatus\tLabel\n400\t0\tcom.loft.service.p1\n"
        var ldSvc = svc
        ldSvc.mode = .launchd
        ldSvc.launchd = LaunchdConfig(
            label: "com.loft.service.p1",
            plistPath: demotePlist.path,
            ownedByLoft: true
        )
        let demTx = TransitionSnapshot(
            operationId: "op-dem",
            direction: .demote,
            serviceId: "p1",
            targetLabel: "com.loft.service.p1",
            targetPlistPath: demotePlist.path,
            originConfigDir: paths.configDir.path,
            previousService: ldSvc,
            phase: .registryUpdated,
            wasLoaded: true,
            wasRunning: true
        )
        try mgr.writeTransitionAndOwnerMarker(transition: demTx, plistData: demoteData)
        let avail = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        XCTAssertThrowsError(
            try mgr.demote(service: ldSvc, deletePlist: false, launchdSnapshot: avail, serviceStore: store)
        )
        XCTAssertThrowsError(try mgr.reconcilePendingTransition(serviceId: "p1", serviceStore: store))

        exec.calls.removeAll()
        exec.failCommands.removeAll()
        try Data("tampered".utf8).write(to: demotePlist)
        let partial = try mgr.reconcilePendingTransition(serviceId: "p1", serviceStore: store)
        if case .partialRecovery = partial {} else { XCTFail("Expected partialRecovery on plist mismatch") }
        XCTAssertFalse(exec.calls.contains { $0.first == "bootout" })
    }

    func testMonotonicGenerationAndMarkStoppingWithReaper() throws {
        let spawner = R2Spawner()
        let runner = ManagedProcessRunner(paths: paths, spawner: spawner, pathResolver: R2Resolver())
        let svc = ServiceDefinition(id: "g1", name: "G1", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        let st1 = try runner.start(service: svc, config: .default, owner: "app")
        XCTAssertEqual(st1.generation, 1)
        try runner.markStopping(serviceId: "g1")
        let cleared1 = try runner.clearPidStateOutcomeIfGenerationMatches(serviceId: "g1", generation: 1)
        XCTAssertTrue(cleared1.cleared)
        XCTAssertTrue(cleared1.wasStopping)

        let st2 = try runner.start(service: svc, config: .default, owner: "app")
        XCTAssertEqual(st2.generation, 2)
    }

    func testLogFollowerSplitMultibyteUTF8AndInitialPartialLineInFollow() async throws {
        let logFile = tmpDir.appendingPathComponent("utf8.log")
        let chinese = "中"
        let utf8Bytes = Array(chinese.utf8)
        XCTAssertEqual(utf8Bytes.count, 3)

        try Data([utf8Bytes[0], utf8Bytes[1]]).write(to: logFile)
        var follower = LogFollower(url: logFile, initialOffset: 0)
        XCTAssertEqual(follower.pollNewLines(at: logFile), [])

        let fh = try FileHandle(forWritingTo: logFile)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data([utf8Bytes[2], 0x0A]))
        try fh.close()
        XCTAssertEqual(follower.pollNewLines(at: logFile), ["中"])

        let box = R2StdoutBuffer()
        let clock = R2Clock()
        let inspector = LaunchdInspector(executor: R2Launchctl(), launchAgentsDir: paths.userLaunchAgentsDir)
        let scanner = ScanCoordinator(processScanner: DarwinProcessScanner(), launchdInspector: inspector, clock: clock)
        let ctx = CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: scanner,
            launchdInspector: inspector,
            terminator: SafeTerminator(paths: paths, clock: clock),
            runner: ManagedProcessRunner(paths: paths, clock: clock),
            launchAgentManager: LaunchAgentManager(paths: paths),
            caddyClient: CaddyClient(),
            socketClient: ControlSocketClient(paths: paths, clock: clock),
            pathResolver: R2Resolver(),
            clock: clock
        ) { box.append($0) }
        let u1Def = ServiceDefinition(id: "u1", name: "U1", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        try ctx.serviceStore.create(u1Def)
        let svcLog = paths.modeALogURL(for: "u1")
        try FileManager.default.createDirectory(
            at: svcLog.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("first\npartial".utf8).write(to: svcLog)
        _ = try await CLIApplication.runLogs(
            id: "u1",
            lines: 10,
            follow: true,
            json: false,
            context: ctx,
            followIterations: 0
        )
        XCTAssertEqual(box.value(), "first\n")
    }

    @MainActor
    func testViewModelForcedRefreshWaitsInsteadOfDroppingWhenAlreadyRefreshing() async {
        let exec = R2Launchctl()
        let inspector = LaunchdInspector(executor: exec, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let clock = R2Clock()
        let scanner = ScanCoordinator(processScanner: DarwinProcessScanner(), launchdInspector: inspector, clock: clock)
        let ctx = CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: scanner,
            launchdInspector: inspector,
            terminator: SafeTerminator(paths: paths, clock: clock),
            runner: ManagedProcessRunner(paths: paths, clock: clock),
            launchAgentManager: LaunchAgentManager(paths: paths),
            caddyClient: CaddyClient(),
            socketClient: ControlSocketClient(paths: paths, clock: clock),
            pathResolver: R2Resolver(),
            clock: clock
        )
        let vm = LoftViewModel(context: ctx)
        async let first: Void = vm.refreshNow(forceLaunchd: false)
        async let forced: Void = vm.refreshNow(forceLaunchd: true)
        _ = await (first, forced)
        XCTAssertGreaterThanOrEqual(vm.latestGeneration, 1)
    }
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
        let spawner = R2Spawner()
        spawner.pids = [liveProc.processIdentifier]
        let runner = ManagedProcessRunner(paths: paths, spawner: spawner, pathResolver: R2Resolver())
        let svc = ServiceDefinition(id: "st1", name: "ST1", mode: .loft, cwd: tmpDir.path, command: ["sleep", "10"])
        let state = try runner.start(service: svc, config: .default, owner: "cli")
        try runner.markStopping(serviceId: "st1")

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
        runner.finalizeStopping(serviceId: "st1", stopped: false)
        XCTAssertEqual(try runner.readPidState(serviceId: "st1")?.state, .running)
    }

    func testPromoteMarksStoppingBeforeTerminate() async throws {
        let sig = R2SignalMock()
        let spawner = R2Spawner()
        spawner.pids = [9101]
        let runner = ManagedProcessRunner(
            paths: paths,
            spawner: spawner,
            pathResolver: R2Resolver(),
            identityChecker: sig
        )
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: R2Launchctl(),
            pathResolver: R2Resolver(),
            terminator: SafeTerminator(paths: paths, signaler: sig, identityChecker: sig, clock: R2Clock()),
            runner: runner,
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "pm1", name: "PM1", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        try store.create(svc)
        sig.alive = false
        _ = try runner.start(service: svc, config: .default, owner: "app")
        sig.alive = true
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

private final class R2SignalMock: ProcessSignaling, ProcessIdentityChecking, @unchecked Sendable {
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

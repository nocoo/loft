import Foundation
import XCTest
@testable import LoftCore

private final class RegLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    var calls: [[String]] = []
    var listStdout = "PID\tStatus\tLabel\n"

    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        calls.append(arguments)
        if arguments == ["list"] {
            return .success(CommandOutput(exitCode: 0, stdout: listStdout, stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class RegSpawner: ProcessSpawning, @unchecked Sendable {
    var shouldFail = false
    func spawn(request: SpawnRequest) throws -> Int32 {
        if shouldFail { throw LoftError(code: .runtimeError, message: "spawn failed") }
        return 7401
    }
}

private final class RegResolver: ShellPathResolving, @unchecked Sendable {
    func effectivePath(override: String?) -> String { "/opt/homebrew/bin:/usr/bin" }
    func resolveExecutable(_ command: String, path: String, cwd: String?) -> String? { "/opt/homebrew/bin/bun" }
}

private final class RegScanner: ProcessSnapshotProvider, @unchecked Sendable {
    var processes: [RawProcessInfo] = []
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: processes, coverage: ScanCoverage(), capturedAtMonoNs: 100)
    }
}

private final class RegSlowCaddy: CaddyTransport, @unchecked Sendable {
    var delayNs: UInt64 = 0
    func get(url: URL, timeoutSec: TimeInterval) async throws -> Data {
        if delayNs > 0 { try await Task.sleep(nanoseconds: delayNs) }
        return Data(#"{"s0":{"listen":[":443"],"tls_connection_policies":[{}],"routes":[]}}"#.utf8)
    }
}

private final class RegClock: ClockProviding, @unchecked Sendable {
    var ns: UInt64 = 1_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_000_000)
    func nowUptimeNs() -> UInt64 { ns }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { ns += nanoseconds }
}

final class ReviewRegressionTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var paths = ConfigPaths(
        configDir: URL(fileURLWithPath: "/tmp/c"),
        logDir: URL(fileURLWithPath: "/tmp/l"),
        globalLaunchdLockDir: URL(fileURLWithPath: "/tmp/g"),
        userLaunchAgentsDir: URL(fileURLWithPath: "/tmp/la"),
        isCustomProfile: true
    )

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-reg-\(UUID().uuidString.prefix(6))")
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

    func testUnloadedPlistTriggersBootstrapOnStartRestartAndSkipsBootoutOnDemote() throws {
        let exec = RegLaunchctl()
        let plistURL = paths.userLaunchAgentsDir.appendingPathComponent("com.loft.demo.plist")
        let plistXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
            <key>Label</key><string>com.loft.demo</string>
            <key>ProgramArguments</key><array><string>/opt/homebrew/bin/bun</string></array>
        </dict></plist>
        """
        try Data(plistXML.utf8).write(to: plistURL)
        let inspector = LaunchdInspector(executor: exec, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let snap = inspector.refresh(queryPrintForRunning: false)
        XCTAssertNotNil(snap.jobsByLabel["com.loft.demo"])
        XCTAssertFalse(snap.isLoaded(label: "com.loft.demo"))

        let mgr = LaunchAgentManager(
            paths: paths,
            executor: exec,
            pathResolver: RegResolver(),
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let launchdCfg = LaunchdConfig(label: "com.loft.demo", plistPath: plistURL.path, ownedByLoft: true)
        let svc = ServiceDefinition(
            id: "demo",
            name: "Demo",
            mode: .launchd,
            cwd: tmpDir.path,
            command: ["bun"],
            launchd: launchdCfg
        )
        try mgr.start(service: svc, snapshot: snap)
        XCTAssertTrue(exec.calls.contains(["bootstrap", "gui/501", plistURL.path]))
        exec.calls.removeAll()
        try mgr.restart(service: svc, snapshot: snap)
        XCTAssertTrue(exec.calls.contains(["bootstrap", "gui/501", plistURL.path]))

        let store = ServiceStore(paths: paths)
        try store.create(svc)
        exec.calls.removeAll()
        _ = try mgr.demote(service: svc, deletePlist: false, launchdSnapshot: snap, serviceStore: store)
        XCTAssertFalse(exec.calls.contains(["bootout", "gui/501/com.loft.demo"]))
    }

    func testPromoteReconcileForwardCommits() throws {
        let exec = RegLaunchctl()
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: exec,
            pathResolver: RegResolver(),
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "app1", name: "App1", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        try store.create(svc)

        let plistURL = paths.userLaunchAgentsDir.appendingPathComponent("com.loft.app1.plist")
        let plistData = Data("<plist/>".utf8)
        try plistData.write(to: plistURL)
        var target = svc
        target.mode = .launchd
        target.launchd = LaunchdConfig(label: "com.loft.app1", plistPath: plistURL.path, ownedByLoft: true)
        let tx = TransitionSnapshot(
            operationId: "op-1",
            direction: .promote,
            serviceId: "app1",
            targetLabel: "com.loft.app1",
            targetPlistPath: plistURL.path,
            originConfigDir: paths.configDir.path,
            previousService: svc,
            targetService: target,
            phase: .bootstrapped,
            wasLoaded: false,
            wasRunning: false,
            plistWritten: true,
            bootstrapAttempted: true
        )
        try mgr.writeTransitionAndOwnerMarker(transition: tx, plistData: plistData)
        exec.listStdout = "PID\tStatus\tLabel\n888\t0\tcom.loft.app1\n"

        let res = try mgr.reconcilePendingTransition(serviceId: "app1", serviceStore: store)
        guard case .recovered = res else { return XCTFail("Expected forward-commit recovery") }
        XCTAssertEqual(try store.service(id: "app1")?.mode, .launchd)
    }

    func testPromoteReconcileDetectsMarkerConflict() throws {
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: RegLaunchctl(),
            pathResolver: RegResolver(),
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "app1", name: "App1", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        let plistURL = paths.userLaunchAgentsDir.appendingPathComponent("com.loft.app1.plist")
        let tx = TransitionSnapshot(
            operationId: "op-1",
            direction: .promote,
            serviceId: "app1",
            targetLabel: "com.loft.app1",
            targetPlistPath: plistURL.path,
            originConfigDir: paths.configDir.path,
            previousService: svc,
            wasLoaded: false,
            wasRunning: false
        )
        let foreignMarker = LaunchdOwnerMarker(
            operationId: "other-op",
            serviceId: "app1",
            targetLabel: "com.loft.app1",
            originConfigDir: "/other",
            targetPlistPath: plistURL.path
        )
        try AtomicFileWriter.write(
            try JSONEncoder().encode(tx),
            to: paths.transitionURL(for: "app1"),
            permissions: 0o600
        )
        try AtomicFileWriter.write(
            try JSONEncoder().encode(foreignMarker),
            to: paths.launchdOwnerMarkerURL(forLabel: "com.loft.app1"),
            permissions: 0o600
        )
        XCTAssertThrowsError(try mgr.reconcileOrThrow(serviceId: "app1", serviceStore: store))
    }

    func testAlertEvaluatorHandlesBackgroundCadenceAndExportsIdleHistory() {
        let eval = AlertEvaluator()
        var cfg = AlertRuleConfig.default
        cfg.agentIdleWarnMinutes = 1
        cfg.cpuSustainedSec = 10

        let node = ProcessNode(
            pid: 310,
            ppid: 1,
            pgid: 310,
            uid: 501,
            startTimeEpochUs: 50,
            name: "claude",
            executablePath: "/opt/bin/claude",
            arguments: ["claude"],
            commandLine: "claude",
            cwd: "/tmp/proj",
            footprintBytes: 1000,
            cpuPercent: 0.2,
            listeningSockets: [],
            role: .normal,
            isLeaf: true
        )
        let tree = ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 1000,
            totalCPUPercent: 0.2,
            listeningSockets: [],
            origin: OriginInfo(kind: .codingAgent, label: "Claude Code")
        )
        let group = ServiceGroup(projectKey: "p", section: .dev, title: "p", isOwnProject: true, trees: [tree])
        let caddy = CaddyStatus()
        _ = eval.evaluateOnline(groups: [group], caddyStatus: caddy, config: cfg, nowNs: 0, expectedIntervalSec: 2)
        var alerts: [AlertItem] = []
        for tick in 1...9 {
            alerts = eval.evaluateOnline(
                groups: [group],
                caddyStatus: caddy,
                config: cfg,
                nowNs: UInt64(tick) * 8_000_000_000,
                expectedIntervalSec: 8
            )
        }
        XCTAssertTrue(alerts.contains { $0.type == .agentIdle && $0.status == .active })
        let hist = eval.historySnapshot(nowNs: 72_000_000_000, nowDate: Date(), lastAlerts: alerts)
        XCTAssertEqual(hist.idleHistories.first?.idleSeconds, 72)
        XCTAssertEqual(hist.idleHistories.first?.continuousSampleCount, 10)
    }

    func testScanCoordinatorBackgroundRefreshNonBlockingAndWaitQueue() async {
        let exec = RegLaunchctl()
        let inspector = LaunchdInspector(executor: exec, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let slowCaddy = RegSlowCaddy()
        slowCaddy.delayNs = 200_000_000
        let coord = ScanCoordinator(
            processScanner: RegScanner(),
            launchdInspector: inspector,
            caddyClient: CaddyClient(transport: slowCaddy),
            clock: RegClock()
        )
        let bgOpts = ScanRunOptions(isOnlineDaemon: true, waitIfInFlight: false, awaitExternalRefresh: false)
        let snap = await coord.runOnce(config: .default, services: [], pidStates: [:], options: bgOpts)
        XCTAssertNotNil(snap)
        XCTAssertFalse(snap?.caddyStatus.reachable ?? true)

        let waitOpts = ScanRunOptions(forceRefreshCaddy: true, isOnlineDaemon: false, waitIfInFlight: true)
        async let r1 = coord.runOnce(config: .default, services: [], pidStates: [:], options: waitOpts)
        async let r2 = coord.runOnce(config: .default, services: [], pidStates: [:], options: waitOpts)
        let results = await [r1, r2]
        XCTAssertNotNil(results[0])
        XCTAssertNotNil(results[1])
    }

    func testManagedRunnerClearsStartingOnSpawnErrorAndBipartiteAmbiguity() throws {
        let spawner = RegSpawner()
        spawner.shouldFail = true
        let runner = ManagedProcessRunner(paths: paths, spawner: spawner, pathResolver: RegResolver())
        let svc1 = ServiceDefinition(id: "s1", name: "S1", mode: .loft, cwd: tmpDir.path, command: ["bun", "run"])
        XCTAssertThrowsError(try runner.start(service: svc1, config: .default))
        XCTAssertNil(try runner.readPidState(serviceId: "s1"))
        spawner.shouldFail = false
        let started = try runner.start(service: svc1, config: .default, owner: "app")
        XCTAssertEqual(started.owner, "app")

        let node = RawProcessInfo(
            pid: 910,
            ppid: 1,
            pgid: 910,
            uid: 501,
            comm: "bun",
            startTimeEpochUs: 100,
            executablePath: "/opt/bin/bun",
            arguments: ["bun", "run"],
            cwd: tmpDir.path,
            footprintBytes: 1000,
            cpuPercent: 0.1,
            listeningSockets: [ListeningSocket(port: 7024, addresses: ["127.0.0.1"])]
        )
        let svc2 = ServiceDefinition(id: "s2", name: "S2", mode: .loft, cwd: tmpDir.path, command: ["bun", "run"])
        let snap = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        let groups = ProcessTreeBuilder(config: .default, currentUID: 501, selfPID: 9999).build(
            processes: [node],
            launchdSnapshot: snap,
            services: [svc1, svc2],
            pidStates: [:],
            caddyRoutes: []
        )
        let ambig = groups.filter { $0.serviceState == .ambiguous }.compactMap { $0.serviceDefinition?.id }
        XCTAssertEqual(Set(ambig), Set(["s1", "s2"]))
    }

    @MainActor
    func testViewModelActionErrorPersistsAcrossRefresh() async throws {
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "dup", name: "Dup", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        try store.create(svc)
        XCTAssertThrowsError(try store.create(svc))

        let vm = makeTestViewModel(store: store)
        let okDup = await vm.createService(svc)
        XCTAssertFalse(okDup)
        XCTAssertNotNil(vm.actionError)
        await vm.refreshNow()
        XCTAssertNotNil(vm.actionError)
        XCTAssertNotNil(vm.lastError)
        vm.dismissActionError()
        XCTAssertNil(vm.actionError)
    }

    @MainActor
    func testViewModelMultiTreeSaveRequiresSelection() async throws {
        let store = ServiceStore(paths: paths)
        let vm = makeTestViewModel(store: store)
        let t1 = makeSimpleTree(pid: 10, script: "a.ts", port: 3001)
        let t2 = makeSimpleTree(pid: 11, script: "b.ts", port: 3002)
        let multiGroup = ServiceGroup(
            projectKey: "repo:\(tmpDir.path)",
            section: .dev,
            title: "Demo",
            isOwnProject: true,
            trees: [t1, t2],
            listeningSockets: t1.listeningSockets + t2.listeningSockets
        )

        let okFail = await vm.saveGroupAsService(multiGroup, id: "multi-fail")
        XCTAssertFalse(okFail)
        let okPicked = await vm.saveGroupAsService(multiGroup, id: "picked-t2", treeID: t2.id)
        XCTAssertTrue(okPicked)
        let saved = try store.service(id: "picked-t2")
        XCTAssertEqual(saved?.expectedPorts, [3002])
        XCTAssertEqual(saved?.command, ["bun", "b.ts"])
    }
}

private extension ReviewRegressionTests {
    @MainActor
    func makeTestViewModel(store: ServiceStore) -> LoftViewModel {
        let inspector = LaunchdInspector(executor: RegLaunchctl(), launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let coord = ScanCoordinator(processScanner: RegScanner(), launchdInspector: inspector)
        let ctx = CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: store,
            scanCoordinator: coord,
            launchdInspector: inspector,
            terminator: SafeTerminator(paths: paths),
            runner: ManagedProcessRunner(paths: paths),
            launchAgentManager: LaunchAgentManager(paths: paths),
            caddyClient: CaddyClient(),
            socketClient: ControlSocketClient(paths: paths),
            pathResolver: RegResolver(),
            clock: RegClock()
        )
        return LoftViewModel(context: ctx)
    }

    func makeSimpleTree(pid: Int32, script: String, port: Int) -> ProcessTree {
        let node = ProcessNode(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: 501,
            startTimeEpochUs: Int64(pid),
            name: "bun",
            executablePath: "/opt/bin/bun",
            arguments: ["bun", script],
            commandLine: "bun \(script)",
            cwd: tmpDir.path,
            footprintBytes: 1,
            cpuPercent: 0,
            listeningSockets: [ListeningSocket(port: port, addresses: ["127.0.0.1"])],
            role: .normal,
            isLeaf: true
        )
        return ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 1,
            totalCPUPercent: 0,
            listeningSockets: node.listeningSockets,
            origin: OriginInfo(kind: .terminal, label: "Term")
        )
    }
}

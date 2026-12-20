import Darwin
import Foundation
import XCTest
@testable import LoftCore

private final class StubVMLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        if arguments == ["list"] {
            return .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n", stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class StubVMClock: ClockProviding, @unchecked Sendable {
    var nowNs: UInt64 = 2_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_300_000)
    func nowUptimeNs() -> UInt64 { nowNs }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { nowNs += nanoseconds }
}

private final class StubVMScanner: ProcessSnapshotProvider, @unchecked Sendable {
    var processes: [RawProcessInfo] = []
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: processes, coverage: ScanCoverage(), capturedAtMonoNs: 300)
    }
}

private final class StubVMSocket: SocketRPCClient, @unchecked Sendable {
    var history = DaemonHistorySnapshot(capturedAt: Date(), alerts: [], idleHistories: [], monitoringSeconds: 20_000)
    func ping() async -> Bool { true }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        if request.method == "history.snapshot" {
            let data = try CLIJSON.makeEncoder(pretty: false).encode(history)
            let json = String(data: data, encoding: .utf8)
            return ControlResponse(requestId: request.requestId, ok: true, status: .completed, payload: json)
        }
        return ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

private final class StubVMSignaler: ProcessSignaling, @unchecked Sendable {
    var clearOnSignal = true
    weak var identity: StubVMIdentity?
    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        if clearOnSignal { identity?.live.removeValue(forKey: pid) }
        return 0
    }
}

private final class StubVMIdentity: ProcessIdentityChecking, @unchecked Sendable {
    var live: [Int32: LiveProcessIdentity] = [:]
    func liveIdentity(pid: Int32) -> LiveProcessIdentity? { live[pid] }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }
}

@MainActor
private struct VMTestHarness {
    let vm: LoftViewModel
    let scanner: StubVMScanner
    let clock: StubVMClock
    let socket: StubVMSocket
    let signaler: StubVMSignaler
    let identity: StubVMIdentity
}

final class ViewModelCoverageCompletionTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-vmcov-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func makePaths() -> ConfigPaths {
        let paths = ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
        try? FileManager.default.createDirectory(at: paths.userLaunchAgentsDir, withIntermediateDirectories: true)
        return paths
    }

    @MainActor
    private func makeHarness() -> VMTestHarness {
        let paths = makePaths()
        let scanner = StubVMScanner()
        let clock = StubVMClock()
        let socket = StubVMSocket()
        let signaler = StubVMSignaler()
        let identity = StubVMIdentity()
        signaler.identity = identity
        let launchctl = StubVMLaunchctl()
        let inspector = LaunchdInspector(executor: launchctl, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let resolver = ShellPathResolver(
            fileExists: { $0 == "/usr/bin/true" || $0 == "/opt/homebrew/bin/bun" },
            isExecutable: { $0 == "/usr/bin/true" || $0 == "/opt/homebrew/bin/bun" }
        )
        let term = SafeTerminator(paths: paths, signaler: signaler, identityChecker: identity, clock: clock)
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: launchctl,
            pathResolver: resolver,
            terminator: term,
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let ctx = CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: ScanCoordinator(processScanner: scanner, launchdInspector: inspector, clock: clock),
            launchdInspector: inspector,
            terminator: term,
            runner: ManagedProcessRunner(paths: paths, pathResolver: resolver, identityChecker: identity, clock: clock),
            launchAgentManager: mgr,
            caddyClient: CaddyClient(),
            socketClient: socket,
            pathResolver: resolver,
            clock: clock
        )
        return VMTestHarness(
            vm: LoftViewModel(context: ctx),
            scanner: scanner,
            clock: clock,
            socket: socket,
            signaler: signaler,
            identity: identity
        )
    }

    func testPortValidatorAndSaveServiceDraftFallbacks() throws {
        XCTAssertEqual(try ServiceFormValidator.parsePorts("").get(), [])
        XCTAssertEqual(try ServiceFormValidator.parsePorts("3000, 3001, 3000").get(), [3000, 3001])
        if case .success = ServiceFormValidator.parsePorts("3000,") { XCTFail("Expected trailing comma failure") }
        if case .success = ServiceFormValidator.parsePorts("70000") { XCTFail("Expected out-of-range failure") }

        let root = ProcessNode(
            pid: 801,
            ppid: 1,
            pgid: 801,
            uid: 501,
            startTimeEpochUs: 100,
            name: "worker",
            executablePath: nil,
            arguments: [],
            commandLine: "worker",
            cwd: nil,
            footprintBytes: 100,
            cpuPercent: nil,
            listeningSockets: [ListeningSocket(port: 8080, addresses: ["127.0.0.1"])],
            role: .normal,
            isLeaf: true,
            children: []
        )
        let tree = ProcessTree(
            root: root,
            allNodes: [root],
            totalFootprintBytes: 100,
            totalCPUPercent: nil,
            listeningSockets: root.listeningSockets,
            origin: OriginInfo(kind: .terminal, label: "Terminal")
        )
        let group = ServiceGroup(projectKey: "g", section: .dev, title: "!!!", isOwnProject: true, trees: [tree])
        let draft = SaveServiceDraft.from(group: group, tree: tree)
        XCTAssertEqual(draft.id, "svc-801")
        XCTAssertEqual(draft.command, ["worker"])
        XCTAssertEqual(draft.expectedPorts, [8080])
    }

    @MainActor
    func testTelemetryStatesTieBreakersSearchAndAlertRules() {
        let harness = makeHarness()
        let vm = harness.vm
        vm.scanError = "boom"
        XCTAssertEqual(vm.telemetryReadiness, .failed)
        XCTAssertEqual(vm.healthLabel, "Scan Failed")
        XCTAssertEqual(vm.lastError, "boom")

        vm.scanError = nil
        _ = vm.applySnapshot(makeTieBreakerSnapshot())
        XCTAssertTrue(vm.hasWarningAlert)
        XCTAssertEqual(vm.allAlerts.count, 1)
        XCTAssertTrue(vm.hasActiveMemoryAlert)
        XCTAssertFalse(vm.hasActiveCriticalMemoryAlert)
        XCTAssertEqual(vm.telemetryCPUCoverage, .partial(sampled: 1, total: 2))
        XCTAssertEqual(vm.healthScore, 89)

        for sort in [SortOption.memoryDesc, .cpuDesc, .portAsc, .nameAsc, .uptimeDesc] {
            vm.sortOrder = sort
            XCTAssertEqual(vm.filteredGroups(in: .dev).count, 2)
        }
        for query in ["api.dev.hexly.ai", "901", "api.js"] {
            vm.searchText = query
            XCTAssertEqual(vm.filteredGroups(in: .dev).count, query == "api.dev.hexly.ai" ? 1 : 2)
        }
        vm.searchText = ""
        vm.toggleExpanded(groupKey: "a")
        vm.toggleExpanded(groupKey: "a")
        XCTAssertFalse(vm.expandedGroupKeys.contains("a"))

        let low = AlertItem(
            type: .highMemory,
            severity: .warning,
            status: .active,
            targetKey: "a",
            title: "W",
            message: "W"
        )
        XCTAssertFalse(vm.shouldNotify(alert: low, now: harness.clock.date))
        var cfg = vm.config
        cfg.alerts.desktopNotifications = false
        vm.updateConfig(cfg)
        let crit = AlertItem(
            type: .highMemory,
            severity: .critical,
            status: .active,
            targetKey: "b",
            title: "C",
            message: "C"
        )
        XCTAssertFalse(vm.shouldNotify(alert: crit, now: harness.clock.date))
    }

    @MainActor
    func testFeaturedAlertPrioritizationAndFocusRouting() {
        let harness = makeHarness()
        let vm = harness.vm
        _ = vm.applySnapshot(makeTieBreakerSnapshot())
        if let featured = vm.featuredAlert {
            XCTAssertEqual(featured.severity, .warning)
            XCTAssertTrue(vm.focusAlert(featured))
            XCTAssertEqual(vm.searchText, "Same")
            XCTAssertTrue(vm.expandedGroupKeys.contains("a"))
        } else {
            XCTFail("Expected featured alert")
        }
        let caddyAlert = AlertItem(
            type: .caddyUnreachable,
            severity: .warning,
            status: .active,
            targetKey: "caddy",
            title: "Caddy",
            message: "Down"
        )
        XCTAssertFalse(vm.focusAlert(caddyAlert))
        let orphanAlert = AlertItem(
            type: .highMemory,
            severity: .critical,
            status: .active,
            targetKey: "unknown-key",
            title: "Mem",
            message: "High"
        )
        XCTAssertFalse(vm.focusAlert(orphanAlert))
    }

    @MainActor
    func testCreateSaveRemoveAndLaunchdStop() async {
        let harness = makeHarness()
        let vm = harness.vm
        let svc1 = ServiceDefinition(
            id: "created1",
            name: "Created1",
            mode: .launchd,
            cwd: tmpDir.path,
            command: ["/usr/bin/true"]
        )
        let created = await vm.createService(svc1)
        XCTAssertTrue(created)
        let dup = ServiceDefinition(
            id: "created1",
            name: "Dup",
            mode: .loft,
            cwd: tmpDir.path,
            command: ["/usr/bin/true"]
        )
        let createdDup = await vm.createService(dup)
        XCTAssertFalse(createdDup)
        vm.dismissActionError()
        XCTAssertNil(vm.actionError)

        if let launchdGroup = vm.snapshot?.groups.first(where: { $0.serviceDefinition?.id == "created1" }) {
            await vm.stopGroup(launchdGroup)
        }
        await vm.removeService(id: "created1", unload: true, deletePlist: true)

        let emptyGroup = ServiceGroup(projectKey: "e", section: .dev, title: "Empty", isOwnProject: true)
        let savedEmpty = await vm.saveGroupAsService(emptyGroup, id: "nope")
        XCTAssertFalse(savedEmpty)
    }

    @MainActor
    func testCleanPreviewExecuteAndExpiryBranches() async {
        let harness = makeHarness()
        seedIdleFixture(into: harness, cwd: tmpDir.path)
        let vm = harness.vm
        await vm.previewCleanIdleAgents()
        XCTAssertNotNil(vm.cleanPreviewResult)
        await vm.cleanIdleAgents(dryRun: false)
        XCTAssertNotNil(vm.cleanStatusNotice)

        await vm.cleanIdleAgents(dryRun: false)
        XCTAssertEqual(vm.cleanStatusNotice, "Clean preview expired; preview again.")
        vm.dismissForceToken(forGroupKey: "none")
    }
}

private func makeTieTree() -> ProcessTree {
    let sockets = [ListeningSocket(port: 4000, addresses: ["127.0.0.1"])]
    let node = ProcessNode(
        pid: 901,
        ppid: 1,
        pgid: 901,
        uid: 501,
        startTimeEpochUs: 50,
        name: "node",
        executablePath: "/opt/bin/node",
        arguments: ["node", "api.js"],
        commandLine: "node api.js",
        cwd: "/tmp/a",
        footprintBytes: 1_000,
        cpuPercent: 5.0,
        listeningSockets: sockets,
        role: .normal,
        isLeaf: true,
        children: []
    )
    return ProcessTree(
        root: node,
        allNodes: [node],
        totalFootprintBytes: 1_000,
        totalCPUPercent: 5.0,
        listeningSockets: sockets,
        origin: OriginInfo(kind: .terminal, label: "Terminal")
    )
}

private func makeTieBreakerSnapshot() -> ScanSnapshot {
    let tree = makeTieTree()
    let route = CaddyRoute(
        host: "api.dev.hexly.ai",
        upstreamDial: "127.0.0.1:4000",
        upstreamPort: 4000,
        serverName: "srv0",
        routeProtocol: .https,
        scope: .local
    )
    let g1 = ServiceGroup(
        projectKey: "a",
        section: .dev,
        title: "Same",
        isOwnProject: true,
        trees: [tree],
        totalFootprintBytes: 1_000,
        totalCPUPercent: 5.0,
        listeningSockets: tree.listeningSockets,
        caddyRoutes: [route]
    )
    let g2 = ServiceGroup(
        projectKey: "b",
        section: .dev,
        title: "same",
        isOwnProject: true,
        trees: [tree],
        totalFootprintBytes: 1_000,
        totalCPUPercent: nil,
        listeningSockets: tree.listeningSockets
    )
    let warn = AlertItem(
        type: .highMemory,
        severity: .warning,
        status: .active,
        targetKey: "a",
        title: "Mem",
        message: "Warn",
        groupID: g1.id
    )
    return ScanSnapshot(
        generation: 1,
        coverage: ScanCoverage(),
        groups: [g2, g1],
        alerts: [warn],
        caddyStatus: CaddyStatus(),
        launchdAvailability: .available
    )
}

@MainActor
private func seedIdleFixture(into harness: VMTestHarness, cwd: String) {
    let startUs: Int64 = 1_699_900_000_000_000
    harness.scanner.processes = [
        RawProcessInfo(
            pid: 950,
            ppid: 1,
            pgid: 950,
            uid: 501,
            comm: "claude",
            startTimeEpochUs: startUs - 50,
            executablePath: "/opt/bin/claude",
            arguments: ["claude"],
            cwd: cwd
        ),
        RawProcessInfo(
            pid: 951,
            ppid: 950,
            pgid: 951,
            uid: 501,
            comm: "bun",
            startTimeEpochUs: startUs,
            executablePath: "/opt/homebrew/bin/bun",
            arguments: ["bun", "dev"],
            cwd: cwd,
            listeningSockets: [ListeningSocket(port: 7951, addresses: ["127.0.0.1"])]
        )
    ]
    harness.identity.live[951] = LiveProcessIdentity(
        pid: 951,
        startTimeEpochUs: startUs,
        uid: 501,
        executablePath: "/opt/homebrew/bin/bun",
        listeningPorts: [7951]
    )
    let hist = TreeIdleHistory(
        treeID: "951:\(startUs)",
        rootPID: 951,
        rootStartTimeEpochUs: startUs,
        idleSeconds: 20_000,
        continuousSampleCount: 4
    )
    harness.socket.history = DaemonHistorySnapshot(
        capturedAt: harness.clock.date,
        alerts: [],
        idleHistories: [hist],
        monitoringSeconds: 25_000
    )
}

import Foundation
import XCTest
@testable import LoftCore

private final class StubSortClock: ClockProviding, @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_700_500_000)
    func nowUptimeNs() -> UInt64 { 1_000_000 }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws {}
}

private final class StubSortScanner: ProcessSnapshotProvider, @unchecked Sendable {
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: [], coverage: ScanCoverage(), capturedAtMonoNs: 1)
    }
}

private final class StubSortLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class StubSortSocket: SocketRPCClient, @unchecked Sendable {
    func ping() async -> Bool { false }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

final class SystemFilterAndPrioritySortTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-sfs-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testSystemProcessDetectionPreservesDevAndThirdPartyDaemons() {
        let finder = makeTree(
            pid: 10,
            exe: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
            label: "com.apple.Finder"
        )
        let ssh = makeTree(pid: 12, exe: "/usr/bin/ssh-agent", label: "com.openssh.ssh-agent")
        let mDNS = makeTree(pid: 15, uid: 65, exe: "/usr/sbin/mDNSResponder")
        let nginx = makeTree(pid: 11, uid: 0, exe: "/opt/homebrew/opt/nginx/bin/nginx", port: 80)
        let ruby = makeTree(pid: 16, exe: "/usr/bin/ruby", port: 4567, origin: .terminal)
        let zed = makeTree(pid: 13, exe: "/Applications/Zed.app/Contents/MacOS/zed", port: 44438)
        let route = CaddyRoute(
            host: "app.dev.hexly.ai",
            upstreamDial: "127.0.0.1:8080",
            upstreamPort: 8080,
            serverName: "s",
            routeProtocol: .https,
            scope: .local
        )
        let caddyGroup = ServiceGroup(
            projectKey: "pid:17",
            section: .otherPorts,
            title: "httpd",
            isOwnProject: false,
            trees: [makeTree(pid: 17, exe: "/usr/sbin/httpd", port: 8080)],
            caddyRoutes: [route]
        )

        XCTAssertTrue(makeSimpleGroup(key: "sys:finder", section: .background, tree: finder).isSystemProcess)
        XCTAssertTrue(makeSimpleGroup(key: "sys:ssh", section: .background, tree: ssh).isSystemProcess)
        XCTAssertTrue(makeSimpleGroup(key: "sys:mdns", section: .otherPorts, tree: mDNS).isSystemProcess)
        XCTAssertFalse(makeSimpleGroup(key: "brew:nginx", section: .otherPorts, tree: nginx).isSystemProcess)
        XCTAssertFalse(makeSimpleGroup(key: "term:ruby", section: .otherPorts, tree: ruby).isSystemProcess)
        XCTAssertFalse(caddyGroup.isSystemProcess)
        XCTAssertFalse(makeSimpleGroup(key: "app:zed", section: .otherPorts, tree: zed).isSystemProcess)
    }

    func testBundleTitleCleaningAndTerminalSystemBinaryClassification() {
        let rawZed = RawProcessInfo(
            pid: 50,
            ppid: 1,
            pgid: 50,
            uid: 501,
            comm: "zed",
            startTimeEpochUs: 100,
            executablePath: "/Applications/Zed.app/Contents/MacOS/zed",
            cwd: "/Applications/Zed.app/Contents/MacOS",
            listeningSockets: [ListeningSocket(port: 44438, addresses: ["127.0.0.1"])]
        )
        let term = RawProcessInfo(
            pid: 60,
            ppid: 1,
            pgid: 60,
            uid: 501,
            comm: "Terminal",
            startTimeEpochUs: 90,
            executablePath: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"
        )
        let ruby = RawProcessInfo(
            pid: 61,
            ppid: 60,
            pgid: 61,
            uid: 501,
            comm: "ruby",
            startTimeEpochUs: 110,
            executablePath: "/usr/bin/ruby",
            cwd: "/tmp/ad-hoc-ruby",
            listeningSockets: [ListeningSocket(port: 4567, addresses: ["127.0.0.1"])]
        )
        let job = LaunchdJobInfo(label: "application.dev.zed.Zed.1114192.215644705", pid: 50, isApplicationGUI: true)
        let groups = ProcessTreeBuilder(config: .default, currentUID: 501, selfPID: 99999).build(
            processes: [rawZed, term, ruby],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [50: job], jobsByLabel: [:]),
            services: [],
            pidStates: [:],
            caddyRoutes: []
        )
        XCTAssertEqual(groups.first { $0.trees.first?.root.pid == 50 }?.title, "Zed")
        let rubyGroup = groups.first { $0.trees.first?.root.pid == 61 }
        XCTAssertEqual(rubyGroup?.section, .dev)
        XCTAssertEqual(rubyGroup?.isSystemProcess, false)
        XCTAssertEqual(BuildContext.cleanLaunchdDisplayName("application.bar.metrix.203272092.203272101"), "metrix")
        XCTAssertEqual(BuildContext.cleanLaunchdDisplayName("com.nocoo.raven"), "com.nocoo.raven")
    }

    @MainActor
    func testDefaultSystemFilteringExactSortOrdersAndUnifiedToggle() {
        let vm = makeViewModel()
        XCTAssertFalse(vm.showSystemProcesses)
        XCTAssertEqual(vm.sortOrder, .importance)

        let snap = makePrioritySnapshot()
        _ = vm.applySnapshot(snap)

        let display = vm.popoverDisplayData()
        XCTAssertEqual(display.hiddenSystemCount, 1)
        XCTAssertEqual(vm.filteredGroups(in: .background).map(\.projectKey), ["sys:alert"])
        XCTAssertEqual(display.groups.map(\.projectKey), ["sys:alert", "service:svc", "dev:raven", "other:zed"])

        vm.setShowSystemProcesses(true)
        XCTAssertTrue(vm.config.scan.includeSystemPorts)
        XCTAssertEqual(vm.filteredGroups(in: .background).count, 2)
        vm.setShowSystemProcesses(false)
        XCTAssertFalse(vm.config.scan.includeSystemPorts)

        assertSortDirections(vm: vm)
        assertUptimeAndAlerts(vm: vm, snap: snap)
    }

    @MainActor
    private func assertSortDirections(vm: LoftViewModel) {
        vm.applySortOption(.memoryDesc)
        let memDesc = vm.popoverDisplayData().groups.map(\.projectKey)
        XCTAssertEqual(memDesc, ["other:zed", "dev:raven", "service:svc", "sys:alert"])
        vm.toggleSort(by: .memoryDesc)
        XCTAssertEqual(vm.popoverDisplayData().groups.map(\.projectKey), memDesc.reversed())

        vm.applySortOption(.cpuDesc)
        let cpuDesc = vm.popoverDisplayData().groups.map(\.projectKey)
        XCTAssertEqual(cpuDesc, ["dev:raven", "service:svc", "other:zed", "sys:alert"])
        vm.toggleSort(by: .cpuDesc)
        XCTAssertEqual(vm.popoverDisplayData().groups.map(\.projectKey), cpuDesc.reversed())

        vm.applySortOption(.nameAsc)
        XCTAssertEqual(vm.popoverDisplayData().groups.map(\.title), ["Alerted", "CoreSvc", "Raven", "Zed"])
        vm.toggleSort(by: .nameAsc)
        XCTAssertEqual(vm.popoverDisplayData().groups.map(\.title), ["Zed", "Raven", "CoreSvc", "Alerted"])

        vm.applySortOption(.portAsc)
        let portAsc = vm.popoverDisplayData().groups.map(\.projectKey)
        XCTAssertEqual(portAsc, ["service:svc", "dev:raven", "other:zed", "sys:alert"])
        vm.toggleSort(by: .portAsc)
        let portDesc = vm.popoverDisplayData().groups.map(\.projectKey)
        XCTAssertEqual(portDesc, ["other:zed", "dev:raven", "service:svc", "sys:alert"])

        vm.applySortOption(.uptimeDesc)
        XCTAssertEqual(vm.popoverDisplayData().groups.map(\.projectKey).first, "service:svc")
        vm.toggleSort(by: .uptimeDesc)
        XCTAssertEqual(vm.popoverDisplayData().groups.map(\.projectKey).first, "other:zed")
    }

    @MainActor
    private func assertUptimeAndAlerts(vm: LoftViewModel, snap: ScanSnapshot) {
        let byKey = Dictionary(uniqueKeysWithValues: snap.groups.map { ($0.projectKey, $0) })
        if let zed = byKey["other:zed"] { XCTAssertEqual(vm.formattedUptime(for: zed), "30s") }
        if let raven = byKey["dev:raven"] { XCTAssertEqual(vm.formattedUptime(for: raven), "1h 6m") }
        if let svc = byKey["service:svc"] { XCTAssertEqual(vm.formattedUptime(for: svc), "1d 3h") }
        if let alerted = byKey["sys:alert"] {
            XCTAssertEqual(vm.activeAlertSeverity(for: alerted), .critical)
        }
        vm.showActionNotice("Done", autoDismissAfterSec: 0)
        XCTAssertEqual(vm.actionNotice, "Done")
        vm.dismissActionNotice()
        XCTAssertNil(vm.actionNotice)
    }

    @MainActor
    func testRunningItemsRankAboveStoppedServicesAndSortByResourcePressure() {
        let vm = makeViewModel()
        let stoppedSvc = makeManagedGroup(id: "stopped", state: .stopped, memMB: 0, cpu: 0)
        let hotCPUSvc = makeManagedGroup(id: "hotcpu", state: .runningManaged, memMB: 80, cpu: 45.0, port: 7001)
        let heavyMemSvc = makeManagedGroup(id: "heavymem", state: .runningManaged, memMB: 1500, cpu: 1.0, port: 7002)
        let idleSvc = makeManagedGroup(id: "idle", state: .runningManaged, memMB: 200, cpu: 0.2, port: 7003)
        let devTree = makeTree(pid: 104, exe: "/opt/bin/bun", port: 7024)
        let devGroup = makeMetricGroup(
            key: "dev:running",
            section: .dev,
            title: "RunningDev",
            tree: devTree,
            metrics: (120 * 1024 * 1024, 2.0)
        )
        let snap = ScanSnapshot(
            generation: 2,
            coverage: ScanCoverage(),
            groups: [stoppedSvc, idleSvc, devGroup, hotCPUSvc, heavyMemSvc],
            alerts: [],
            caddyStatus: CaddyStatus(),
            launchdAvailability: .available
        )
        _ = vm.applySnapshot(snap)
        XCTAssertEqual(
            vm.popoverDisplayData().groups.map(\.projectKey),
            ["service:heavymem", "service:hotcpu", "service:idle", "dev:running", "service:stopped"]
        )
        XCTAssertEqual(LoftViewModel.resourcePressureScore(for: nil), 0)
    }
}

private extension SystemFilterAndPrioritySortTests {
    @MainActor
    func makeViewModel(clock: StubSortClock = StubSortClock()) -> LoftViewModel {
        let paths = ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
        let launchctl = StubSortLaunchctl()
        let inspector = LaunchdInspector(executor: launchctl, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let resolver = ShellPathResolver()
        let term = SafeTerminator(paths: paths, clock: clock)
        let coord = ScanCoordinator(processScanner: StubSortScanner(), launchdInspector: inspector, clock: clock)
        let ctx = CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: coord,
            launchdInspector: inspector,
            terminator: term,
            runner: ManagedProcessRunner(paths: paths, pathResolver: resolver, clock: clock),
            launchAgentManager: LaunchAgentManager(
                paths: paths,
                executor: launchctl,
                pathResolver: resolver,
                terminator: term,
                uid: 501,
                allowCustomProfileLaunchd: true
            ),
            caddyClient: CaddyClient(),
            socketClient: StubSortSocket(),
            pathResolver: resolver,
            clock: clock
        )
        return LoftViewModel(context: ctx)
    }

    func makeTree(
        pid: Int32,
        uid: UInt32 = 501,
        exe: String?,
        label: String? = nil,
        startUs: Int64 = 1_700_490_000_000_000,
        port: Int? = nil,
        origin: OriginKind = .unknown
    ) -> ProcessTree {
        let sockets = port.map { [ListeningSocket(port: $0, addresses: ["127.0.0.1"])] } ?? []
        let node = ProcessNode(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: uid,
            startTimeEpochUs: startUs,
            name: "proc-\(pid)",
            executablePath: exe,
            arguments: [],
            commandLine: exe ?? "proc",
            cwd: nil,
            footprintBytes: 1_000,
            cpuPercent: 1.0,
            listeningSockets: sockets,
            role: .normal,
            isLeaf: true,
            children: []
        )
        return ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 1_000,
            totalCPUPercent: 1.0,
            listeningSockets: sockets,
            origin: OriginInfo(kind: origin, label: origin.rawValue),
            launchdLabel: label
        )
    }

    func makeSimpleGroup(key: String, section: ServiceSection, tree: ProcessTree) -> ServiceGroup {
        ServiceGroup(projectKey: key, section: section, title: key, isOwnProject: false, trees: [tree])
    }

    func makeManagedGroup(
        id: String,
        state: ServiceRuntimeState,
        memMB: UInt64,
        cpu: Double,
        port: Int? = nil
    ) -> ServiceGroup {
        let def = ServiceDefinition(id: id, name: id, mode: .loft, cwd: "/tmp", command: ["bun"])
        let tree = port.map { makeTree(pid: Int32($0), exe: "/opt/bin/bun", port: $0) }
        return ServiceGroup(
            projectKey: "service:\(id)",
            section: .services,
            title: id,
            isOwnProject: true,
            serviceDefinition: def,
            serviceState: state,
            trees: tree.map { [$0] } ?? [],
            totalFootprintBytes: memMB * 1024 * 1024,
            totalCPUPercent: tree == nil ? nil : cpu,
            listeningSockets: tree?.listeningSockets ?? []
        )
    }

    func makeMetricGroup(
        key: String,
        section: ServiceSection,
        title: String,
        tree: ProcessTree,
        metrics: (mem: UInt64, cpu: Double)
    ) -> ServiceGroup {
        ServiceGroup(
            projectKey: key,
            section: section,
            title: title,
            isOwnProject: section == .dev || section == .services,
            trees: [tree],
            totalFootprintBytes: metrics.mem,
            totalCPUPercent: metrics.cpu,
            listeningSockets: tree.listeningSockets
        )
    }

    func makePrioritySnapshot() -> ScanSnapshot {
        let finder = makeTree(
            pid: 1,
            exe: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder",
            label: "com.apple.Finder"
        )
        let alerted = makeTree(pid: 2, exe: "/usr/libexec/demo", label: "com.apple.demo")
        let zed = makeTree(
            pid: 3,
            exe: "/Applications/Zed.app/Contents/MacOS/zed",
            startUs: 1_700_499_970_000_000,
            port: 9000
        )
        let raven = makeTree(pid: 4, exe: "/opt/bin/bun", startUs: 1_700_496_000_000_000, port: 7024)
        let svcTree = makeTree(pid: 5, exe: "/opt/bin/bun", startUs: 1_700_400_000_000_000, port: 3000)
        let svcDef = ServiceDefinition(id: "svc", name: "CoreSvc", mode: .loft, cwd: "/tmp", command: ["bun"])
        let svcGroup = ServiceGroup(
            projectKey: "service:svc",
            section: .services,
            title: "CoreSvc",
            isOwnProject: true,
            serviceDefinition: svcDef,
            serviceState: .runningManaged,
            trees: [svcTree],
            totalFootprintBytes: 40,
            totalCPUPercent: 5.0,
            listeningSockets: svcTree.listeningSockets
        )
        let groups = [
            makeMetricGroup(key: "sys:finder", section: .background, title: "Finder", tree: finder, metrics: (500, 2)),
            makeMetricGroup(key: "other:zed", section: .otherPorts, title: "Zed", tree: zed, metrics: (900, 1)),
            makeMetricGroup(key: "dev:raven", section: .dev, title: "Raven", tree: raven, metrics: (50, 20)),
            svcGroup,
            makeMetricGroup(key: "sys:alert", section: .background, title: "Alerted", tree: alerted, metrics: (10, 0.5))
        ]
        return ScanSnapshot(
            generation: 1,
            coverage: ScanCoverage(),
            groups: groups,
            alerts: makePriorityAlerts(),
            caddyStatus: CaddyStatus(),
            launchdAvailability: .available
        )
    }

    func makePriorityAlerts() -> [AlertItem] {
        [
            AlertItem(
                type: .highMemory,
                severity: .critical,
                status: .active,
                targetKey: "sys:alert",
                title: "M",
                message: "C"
            ),
            AlertItem(
                type: .agentIdle,
                severity: .info,
                status: .active,
                targetKey: "other:zed",
                title: "I",
                message: "I"
            )
        ]
    }
}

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

    @MainActor
    private func makeViewModel(clock: StubSortClock = StubSortClock()) -> LoftViewModel {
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

    private func makeTree(
        pid: Int32,
        uid: UInt32 = 501,
        exe: String?,
        label: String? = nil,
        startUs: Int64 = 1_700_490_000_000_000,
        port: Int? = nil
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
            origin: OriginInfo(kind: .unknown, label: "Unknown"),
            launchdLabel: label
        )
    }

    func testSystemProcessDetection() {
        let finderExe = "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
        let appleBg = ServiceGroup(
            projectKey: "launchd:com.apple.Finder",
            section: .background,
            title: "Finder",
            isOwnProject: false,
            trees: [makeTree(pid: 10, exe: finderExe, label: "com.apple.Finder")]
        )
        let rootDaemon = ServiceGroup(
            projectKey: "pid:11",
            section: .otherPorts,
            title: "rootd",
            isOwnProject: false,
            trees: [makeTree(pid: 11, uid: 0, exe: "/opt/custom/daemon")]
        )
        let usrBin = ServiceGroup(
            projectKey: "pid:12",
            section: .background,
            title: "ssh-agent",
            isOwnProject: false,
            trees: [makeTree(pid: 12, exe: "/usr/bin/ssh-agent", label: "com.openssh.ssh-agent")]
        )
        let thirdPartyApp = ServiceGroup(
            projectKey: "app:/Applications/Zed.app",
            section: .otherPorts,
            title: "Zed",
            isOwnProject: false,
            trees: [makeTree(pid: 13, exe: "/Applications/Zed.app/Contents/MacOS/zed", port: 44438)]
        )
        let ownDev = ServiceGroup(
            projectKey: "repo:/ws/raven",
            section: .dev,
            title: "raven",
            isOwnProject: true,
            trees: [makeTree(pid: 14, exe: "/usr/bin/python3", port: 7024)]
        )
        let emptyStopped = ServiceGroup(projectKey: "service:s1", section: .services, title: "S1", isOwnProject: true)

        XCTAssertTrue(appleBg.isSystemProcess)
        XCTAssertTrue(rootDaemon.isSystemProcess)
        XCTAssertTrue(usrBin.isSystemProcess)
        XCTAssertFalse(thirdPartyApp.isSystemProcess)
        XCTAssertFalse(ownDev.isSystemProcess)
        XCTAssertFalse(emptyStopped.isSystemProcess)
    }

    func testBundleTitleCleaning() {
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
        let job = LaunchdJobInfo(label: "application.dev.zed.Zed.1114192.215644705", pid: 50, isApplicationGUI: true)
        let groups = ProcessTreeBuilder(config: .default, currentUID: 501, selfPID: 99999).build(
            processes: [rawZed],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [50: job], jobsByLabel: [:]),
            services: [],
            pidStates: [:],
            caddyRoutes: []
        )
        XCTAssertEqual(groups.first?.title, "Zed")
        XCTAssertEqual(BuildContext.cleanLaunchdDisplayName("application.bar.metrix.203272092.203272101"), "metrix")
        XCTAssertEqual(BuildContext.cleanLaunchdDisplayName("com.nocoo.raven"), "com.nocoo.raven")
    }

    private func makeGroup(
        key: String,
        section: ServiceSection,
        title: String,
        tree: ProcessTree,
        mem: UInt64
    ) -> ServiceGroup {
        ServiceGroup(
            projectKey: key,
            section: section,
            title: title,
            isOwnProject: section == .dev || section == .services,
            trees: [tree],
            totalFootprintBytes: mem,
            totalCPUPercent: Double(mem) / 100.0,
            listeningSockets: tree.listeningSockets
        )
    }

    private func makePrioritySnapshot() -> ScanSnapshot {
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
            totalCPUPercent: 1,
            listeningSockets: svcTree.listeningSockets
        )
        let groups = [
            makeGroup(key: "sys:finder", section: .background, title: "Finder", tree: finder, mem: 500),
            makeGroup(key: "other:zed", section: .otherPorts, title: "Zed", tree: zed, mem: 900),
            makeGroup(key: "dev:raven", section: .dev, title: "Raven", tree: raven, mem: 50),
            svcGroup,
            makeGroup(key: "sys:alerted", section: .background, title: "Alerted", tree: alerted, mem: 10)
        ]
        let alert = AlertItem(
            type: .highMemory,
            severity: .critical,
            status: .active,
            targetKey: "sys:alerted",
            title: "Mem",
            message: "Critical"
        )
        return ScanSnapshot(
            generation: 1,
            coverage: ScanCoverage(),
            groups: groups,
            alerts: [alert],
            caddyStatus: CaddyStatus(),
            launchdAvailability: .available
        )
    }

    @MainActor
    func testDefaultSystemFilteringPrioritySortAndToggleDirections() {
        let clock = StubSortClock()
        let vm = makeViewModel(clock: clock)
        XCTAssertFalse(vm.showSystemProcesses)
        XCTAssertEqual(vm.sortOrder, .importance)

        let snap = makePrioritySnapshot()
        _ = vm.applySnapshot(snap)

        let display = vm.popoverDisplayData()
        XCTAssertEqual(display.hiddenSystemCount, 1)
        XCTAssertEqual(vm.hiddenSystemProcessCount, 1)
        XCTAssertEqual(vm.visibleGroupCount, 4)
        XCTAssertEqual(display.groups.map(\.projectKey), ["sys:alerted", "service:svc", "dev:raven", "other:zed"])

        vm.showSystemProcesses = true
        XCTAssertEqual(vm.popoverDisplayData().hiddenSystemCount, 0)
        XCTAssertEqual(vm.popoverDisplayData().groups.count, 5)

        for option in [SortOption.importance, .memoryDesc, .cpuDesc, .portAsc, .nameAsc, .uptimeDesc] {
            vm.applySortOption(option)
            _ = vm.popoverDisplayData()
            vm.toggleSort(by: option)
            _ = vm.popoverDisplayData()
        }

        let byKey = Dictionary(uniqueKeysWithValues: snap.groups.map { ($0.projectKey, $0) })
        if let zed = byKey["other:zed"] { XCTAssertEqual(vm.formattedUptime(for: zed), "30s") }
        if let raven = byKey["dev:raven"] { XCTAssertEqual(vm.formattedUptime(for: raven), "1h 6m") }
        if let svc = byKey["service:svc"] { XCTAssertEqual(vm.formattedUptime(for: svc), "1d 3h") }
        let noTree = ServiceGroup(projectKey: "none", section: .services, title: "None", isOwnProject: true)
        XCTAssertEqual(vm.formattedUptime(for: noTree), "—")
        vm.actionNotice = "Done"
        vm.dismissActionNotice()
        XCTAssertNil(vm.actionNotice)
    }
}

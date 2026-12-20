import Foundation
import XCTest
@testable import LoftCore

private final class VMStubScanner: ProcessSnapshotProvider, @unchecked Sendable {
    var processes: [RawProcessInfo] = []
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: processes, coverage: ScanCoverage(), capturedAtMonoNs: 500)
    }
}

private final class VMStubLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        if arguments == ["list"] {
            return .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n", stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class VMStubSocket: SocketRPCClient, @unchecked Sendable {
    func ping() async -> Bool { true }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

private final class VMStubSignaler: ProcessSignaling, @unchecked Sendable {
    var onSignal: (@Sendable (Int32, Int32) -> Void)?
    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        onSignal?(signal, pid)
        return 0
    }
}

private final class VMStubIdentity: ProcessIdentityChecking, @unchecked Sendable {
    var live: [Int32: LiveProcessIdentity] = [:]
    func liveIdentity(pid: Int32) -> LiveProcessIdentity? { live[pid] }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }
}

private final class VMStubClock: ClockProviding, @unchecked Sendable {
    var nowNs: UInt64 = 1_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_100_000)
    func nowUptimeNs() -> UInt64 { nowNs }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { nowNs += nanoseconds }
}

final class LoftViewModelTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-vm-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    @MainActor
    private func makeDefaultPaths() -> ConfigPaths {
        ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
    }

    @MainActor
    private func makeViewModel(
        scanner: VMStubScanner = VMStubScanner(),
        signaler: VMStubSignaler = VMStubSignaler(),
        identity: VMStubIdentity = VMStubIdentity(),
        clock: VMStubClock = VMStubClock()
    ) -> LoftViewModel {
        let paths = makeDefaultPaths()
        let launchctl = VMStubLaunchctl()
        let inspector = LaunchdInspector(executor: launchctl, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let caddy = CaddyClient()
        let coord = ScanCoordinator(
            processScanner: scanner,
            launchdInspector: inspector,
            caddyClient: caddy,
            clock: clock
        )
        let resolver = ShellPathResolver(
            fileExists: { $0 == "/opt/homebrew/bin/bun" },
            isExecutable: { $0 == "/opt/homebrew/bin/bun" }
        )
        let term = SafeTerminator(
            paths: paths,
            signaler: signaler,
            identityChecker: identity,
            clock: clock,
            currentUID: 501,
            selfPID: 99999
        )
        let ctx = CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: coord,
            launchdInspector: inspector,
            terminator: term,
            runner: ManagedProcessRunner(paths: paths, pathResolver: resolver, identityChecker: identity, clock: clock),
            launchAgentManager: LaunchAgentManager(
                paths: paths,
                executor: launchctl,
                pathResolver: resolver,
                terminator: term,
                uid: 501,
                allowCustomProfileLaunchd: true
            ),
            caddyClient: caddy,
            socketClient: VMStubSocket(),
            pathResolver: resolver,
            clock: clock
        )
        return LoftViewModel(context: ctx)
    }

    private func makeSampleSnapshot(gen: Int, withAlert: Bool = false) -> ScanSnapshot {
        let grp = ServiceGroup(
            projectKey: "kiwy",
            section: .dev,
            title: "Kiwy",
            isOwnProject: true,
            totalFootprintBytes: 2_000_000_000,
            listeningSockets: [ListeningSocket(port: 7070, addresses: ["127.0.0.1"])]
        )
        let alert = AlertItem(
            type: .highMemory,
            severity: .critical,
            status: .active,
            targetKey: "kiwy",
            title: "High Mem",
            message: "Over 12G"
        )
        return ScanSnapshot(
            generation: gen,
            coverage: ScanCoverage(),
            groups: withAlert ? [grp] : [],
            alerts: withAlert ? [alert] : [],
            caddyStatus: CaddyStatus(),
            launchdAvailability: .available
        )
    }

    @MainActor
    func testPollingCadenceStaleGenerationAndAlertCooldown() {
        let clock = VMStubClock()
        let vm = makeViewModel(clock: clock)
        XCTAssertEqual(vm.activePollingIntervalSec, 8)
        vm.isPopoverVisible = true
        XCTAssertEqual(vm.activePollingIntervalSec, 2)
        vm.isPopoverVisible = false
        vm.isMainWindowVisible = true
        XCTAssertEqual(vm.activePollingIntervalSec, 2)
        vm.isMainWindowVisible = false
        XCTAssertEqual(vm.activePollingIntervalSec, 8)

        let s2 = makeSampleSnapshot(gen: 2, withAlert: true)
        let s1 = makeSampleSnapshot(gen: 1, withAlert: false)
        XCTAssertTrue(vm.applySnapshot(s2))
        XCTAssertFalse(vm.applySnapshot(s1))
        XCTAssertEqual(vm.latestGeneration, 2)
        XCTAssertTrue(vm.menuBarTitle.contains("1 ·"))
        XCTAssertTrue(vm.hasCriticalAlert)

        var cfg = vm.config
        cfg.ui.menuBarFormat = .count
        vm.updateConfig(cfg)
        XCTAssertEqual(vm.menuBarTitle, " 1")
        cfg.ui.menuBarFormat = .iconOnly
        vm.updateConfig(cfg)
        XCTAssertEqual(vm.menuBarTitle, "")

        if let alert = s2.alerts.first {
            XCTAssertFalse(vm.shouldNotify(alert: alert, now: clock.date))
            clock.date = clock.date.addingTimeInterval(31 * 60)
            XCTAssertTrue(vm.shouldNotify(alert: alert, now: clock.date))
        }
    }

    @MainActor
    func testSearchFilterAndStopForceTokenRedemptionIntent() async {
        let scanner = VMStubScanner()
        let signaler = VMStubSignaler()
        let identity = VMStubIdentity()
        let clock = VMStubClock()

        let proc = RawProcessInfo(
            pid: 510,
            ppid: 1,
            pgid: 510,
            uid: 501,
            comm: "bun",
            startTimeEpochUs: 400,
            executablePath: "/opt/homebrew/bin/bun",
            arguments: ["bun", "run", "dev"],
            cwd: tmpDir.path,
            footprintBytes: 500_000_000,
            cpuPercent: 1.0,
            listeningSockets: [ListeningSocket(port: 7070, addresses: ["127.0.0.1"])]
        )
        scanner.processes = [proc]
        identity.live[510] = LiveProcessIdentity(
            pid: 510,
            startTimeEpochUs: 400,
            uid: 501,
            executablePath: "/opt/homebrew/bin/bun"
        )

        let vm = makeViewModel(scanner: scanner, signaler: signaler, identity: identity, clock: clock)
        var cfg = vm.config
        cfg.ownership.projectRoots = ["/tmp"]
        vm.updateConfig(cfg)
        await vm.refreshNow()

        vm.searchText = "7070"
        XCTAssertEqual(vm.filteredGroups(in: .dev).count, 1)
        vm.searchText = "nonexistent-port"
        XCTAssertEqual(vm.filteredGroups(in: .dev).count, 0)
        vm.searchText = ""

        guard let group = vm.filteredGroups(in: .dev).first else { return XCTFail("Missing dev group") }
        vm.toggleExpanded(groupKey: group.projectKey)
        XCTAssertTrue(vm.expandedGroupKeys.contains(group.projectKey))

        await vm.saveGroupAsService(group, id: "demo")
        XCTAssertEqual(vm.services.first?.id, "demo")

        await vm.stopGroup(group)
        XCTAssertNotNil(vm.pendingForceTokens[group.projectKey])

        signaler.onSignal = { sig, pid in
            if sig == SIGKILL { identity.live.removeValue(forKey: pid) }
        }
        await vm.redeemForceToken(forGroupKey: group.projectKey)
        XCTAssertNil(vm.pendingForceTokens[group.projectKey])
    }

    @MainActor
    func testSortVariantsReloadAndServiceActionIntents() async throws {
        let scanner = VMStubScanner()
        scanner.processes = [
            RawProcessInfo(
                pid: 601,
                ppid: 1,
                pgid: 601,
                uid: 501,
                comm: "bun",
                startTimeEpochUs: 200,
                executablePath: "/opt/homebrew/bin/bun",
                arguments: ["bun", "run", "a"],
                cwd: tmpDir.path,
                footprintBytes: 200,
                cpuPercent: 5.0,
                listeningSockets: [ListeningSocket(port: 7090, addresses: ["127.0.0.1"])]
            )
        ]
        let vm = makeViewModel(scanner: scanner)
        var cfg = vm.config
        cfg.ownership.projectRoots = ["/tmp"]
        vm.updateConfig(cfg)
        await vm.refreshNow()

        for sort in [SortOption.cpuDesc, .portAsc, .nameAsc, .uptimeDesc, .memoryDesc] {
            vm.sortOrder = sort
            XCTAssertEqual(vm.filteredGroups(in: .dev).count, 1)
        }
        vm.reloadConfiguration()

        if let group = vm.filteredGroups(in: .dev).first {
            await vm.saveGroupAsService(group, id: "app1")
        }
        await vm.cleanIdleAgents(dryRun: true)
        await vm.startService(id: "app1")
        await vm.restartService(id: "app1", takeover: true)
        if case let .success(xml) = await vm.previewPromotePlist(id: "app1", noStart: true) {
            XCTAssertTrue(xml.contains("<false/>"))
        } else {
            XCTFail("Expected plist dry-run preview")
        }
        if case .success = await vm.previewPromotePlist(id: "missing-app") {
            XCTFail("Expected missing service preview failure")
        }
        await vm.promoteService(id: "app1", takeover: false, noStart: true)
        XCTAssertNotNil(vm.actionError)
        await vm.promoteService(id: "app1", takeover: true, noStart: true)
        XCTAssertNil(vm.actionError)
        await vm.demoteService(id: "app1", deletePlist: true)
        XCTAssertNotNil(vm.services.first)
    }

    @MainActor
    func testTelemetryRingBufferHealthScoreAndPopoverFilters() async {
        let vm = makeViewModel()
        XCTAssertNil(vm.healthScore)
        XCTAssertEqual(vm.healthLabel, "Scanning…")
        XCTAssertEqual(vm.telemetryReadiness, .loading)
        XCTAssertNil(vm.telemetryCPUPercent)

        for gen in 1...20 {
            XCTAssertTrue(vm.applySnapshot(makeTelemetrySnapshot(gen: gen)))
        }

        XCTAssertEqual(vm.telemetryReadiness, .ready)
        XCTAssertEqual(vm.memoryHistoryBytes.count, 16)
        XCTAssertEqual(vm.cpuHistoryPercent.count, 16)
        XCTAssertEqual(vm.totalActiveCPUPercent, 20.0)
        XCTAssertEqual(vm.telemetryTreeCount, 0)
        XCTAssertEqual(vm.totalListeningPortCount, 1)
        XCTAssertEqual(vm.peakFootprintBytes, 20_000_000)
        XCTAssertEqual(vm.topCPUGroup?.title, "DevOne")
        XCTAssertEqual(vm.healthScore, 75)
        XCTAssertEqual(vm.healthLabel, "Attention")
        XCTAssertEqual(vm.managedTotalCount, 0)
        XCTAssertEqual(vm.managedRunningCount, 0)

        for filter in PopoverFilter.allCases {
            vm.selectedPopoverFilter = filter
            XCTAssertFalse(filter.label.isEmpty)
            XCTAssertGreaterThanOrEqual(vm.groupCount(for: filter), 0)
            _ = vm.filteredAllGroups
        }
        vm.selectedPopoverFilter = .all
        XCTAssertEqual(vm.filteredAllGroups.count, 2)
        vm.selectedPopoverFilter = .dev
        XCTAssertEqual(vm.filteredAllGroups.count, 1)

        await vm.previewCleanIdleAgents()
        vm.dismissCleanPreview()
    }

    private func makeTelemetrySnapshot(gen: Int) -> ScanSnapshot {
        let alert = AlertItem(
            type: .sustainedHighCPU,
            severity: gen == 20 ? .critical : .warning,
            status: .active,
            targetKey: "dev1",
            title: "CPU",
            message: "High"
        )
        let grp = ServiceGroup(
            projectKey: "dev1",
            section: .dev,
            title: "DevOne",
            isOwnProject: true,
            totalFootprintBytes: UInt64(gen) * 1_000_000,
            totalCPUPercent: Double(gen),
            listeningSockets: [ListeningSocket(port: 3000, addresses: ["127.0.0.1"])]
        )
        let bg = ServiceGroup(
            projectKey: "bg1",
            section: .background,
            title: "BgJob",
            isOwnProject: false,
            totalFootprintBytes: 500_000
        )
        return ScanSnapshot(
            generation: gen,
            coverage: ScanCoverage(),
            groups: [grp, bg],
            alerts: gen >= 19 ? [alert] : [],
            caddyStatus: CaddyStatus(),
            launchdAvailability: .available
        )
    }
}

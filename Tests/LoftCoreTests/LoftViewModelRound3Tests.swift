import Foundation
import XCTest
@testable import LoftCore

private final class R3StubScanner: ProcessSnapshotProvider, @unchecked Sendable {
    var processes: [RawProcessInfo] = []
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: processes, coverage: ScanCoverage(), capturedAtMonoNs: 500)
    }
}

private final class R3StubLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        if arguments == ["list"] {
            return .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n", stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class R3StubSocket: SocketRPCClient, @unchecked Sendable {
    func ping() async -> Bool { true }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

private final class R3StubSignaler: ProcessSignaling, @unchecked Sendable {
    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 { 0 }
}

private final class R3StubIdentity: ProcessIdentityChecking, @unchecked Sendable {
    func liveIdentity(pid: Int32) -> LiveProcessIdentity? { nil }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }
}

private final class R3StubClock: ClockProviding, @unchecked Sendable {
    var nowNs: UInt64 = 1_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_100_000)
    func nowUptimeNs() -> UInt64 { nowNs }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { nowNs += nanoseconds }
}

final class LoftViewModelRound3Tests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUp() {
        super.setUp()
        tmpDir = URL(fileURLWithPath: "/tmp/loft-vmr3-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmpDir)
        super.tearDown()
    }

    private func makePaths() -> ConfigPaths {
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
        scanner: R3StubScanner = R3StubScanner(),
        clock: R3StubClock = R3StubClock()
    ) -> LoftViewModel {
        let paths = makePaths()
        let launchctl = R3StubLaunchctl()
        let inspector = LaunchdInspector(executor: launchctl, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let caddy = CaddyClient()
        let resolver = ShellPathResolver(fileExists: { $0 == "/bin/sleep" }, isExecutable: { $0 == "/bin/sleep" })
        let term = SafeTerminator(
            paths: paths,
            signaler: R3StubSignaler(),
            identityChecker: R3StubIdentity(),
            clock: clock,
            currentUID: 501,
            selfPID: 99999
        )
        let runner = ManagedProcessRunner(
            paths: paths,
            pathResolver: resolver,
            identityChecker: R3StubIdentity(),
            clock: clock
        )
        let ctx = CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: ScanCoordinator(
                processScanner: scanner,
                launchdInspector: inspector,
                caddyClient: caddy,
                clock: clock
            ),
            launchdInspector: inspector,
            terminator: term,
            runner: runner,
            launchAgentManager: LaunchAgentManager(
                paths: paths,
                executor: launchctl,
                pathResolver: resolver,
                terminator: term,
                uid: 501,
                allowCustomProfileLaunchd: true
            ),
            caddyClient: caddy,
            socketClient: R3StubSocket(),
            pathResolver: resolver,
            clock: clock
        )
        return LoftViewModel(context: ctx)
    }

    @MainActor
    func testRound3ValidationLaunchdAndConfigSort() async throws {
        XCTAssertEqual(try? ServiceFormValidator.parsePorts("").get(), [])
        XCTAssertEqual(try? ServiceFormValidator.parsePorts("3000, 3000, 8080").get(), [3000, 8080])
        if case .success = ServiceFormValidator.parsePorts("3000, abc") { XCTFail("Expected invalid port") }
        if case .success = ServiceFormValidator.parsePorts("70000") { XCTFail("Expected out-of-range port") }
        if case .success = ServiceFormValidator.parsePorts("3000,") { XCTFail("Expected empty token error") }

        let vm = makeViewModel()
        vm.sortOrder = .cpuDesc
        var updatedCfg = vm.config
        updatedCfg.alerts.memoryWarnMB = 2048
        XCTAssertNil(vm.saveConfig(updatedCfg))
        XCTAssertEqual(vm.sortOrder, .cpuDesc)

        let modeB = ServiceDefinition(
            id: "launch-demo",
            name: "Launch Demo",
            mode: .launchd,
            cwd: tmpDir.path,
            command: ["/bin/sleep", "10"]
        )
        let submitRes = await vm.submitService(modeB)
        if case let .failure(err) = submitRes { XCTFail("Expected launchd submit success, got \(err)") }
        let savedModeB = vm.services.first { $0.id == "launch-demo" }
        XCTAssertEqual(savedModeB?.mode, .launchd)
        XCTAssertNotNil(savedModeB?.launchd.plistPath)
        await vm.removeService(id: "launch-demo", unload: false, deletePlist: true)
        XCTAssertNil(vm.services.first { $0.id == "launch-demo" })
    }

    @MainActor
    func testRound3PartialCPUScopedAlertAndCleanExpiry() async {
        let clock = R3StubClock()
        let vm = makeViewModel(clock: clock)
        let devSampled = ServiceGroup(
            projectKey: "devA",
            section: .dev,
            title: "Dev A",
            isOwnProject: true,
            totalFootprintBytes: 200_000,
            totalCPUPercent: 12.5
        )
        let devMissing = ServiceGroup(
            projectKey: "devB",
            section: .dev,
            title: "Dev B",
            isOwnProject: true,
            totalFootprintBytes: 300_000,
            totalCPUPercent: nil
        )
        let bgMemAlert = AlertItem(
            type: .highMemory,
            severity: .critical,
            status: .active,
            targetKey: "bgJob",
            title: "Bg",
            message: "High",
            groupID: "background::bgJob"
        )
        XCTAssertTrue(vm.applySnapshot(ScanSnapshot(
            generation: 1,
            coverage: ScanCoverage(),
            groups: [devSampled, devMissing],
            alerts: [bgMemAlert],
            caddyStatus: CaddyStatus(),
            launchdAvailability: .available
        )))
        XCTAssertEqual(vm.telemetryCPUCoverage, .partial(sampled: 1, total: 2))
        XCTAssertEqual(vm.telemetryCPUPercent, 12.5)
        XCTAssertEqual(vm.cpuHistoryPercent.count, 0)
        XCTAssertFalse(vm.hasActiveMemoryAlert)
        XCTAssertFalse(vm.hasActiveCriticalMemoryAlert)
    }

    @MainActor
    func testRound3CleanPreviewExpiry() async {
        let clock = R3StubClock()
        let vm = makeViewModel(clock: clock)
        let staleItem = CleanItemOutcome(
            projectKey: "devA",
            rootPID: 999,
            ageSeconds: 20_000,
            idleSeconds: 18_000,
            ports: [],
            status: "dryRun"
        )
        let staleData = CleanResultData(
            dryRun: true,
            byUptime: false,
            totalCandidates: 1,
            stoppedCount: 0,
            timeoutCount: 0,
            reassignedCount: 0,
            skippedCount: 0,
            failedCount: 0,
            items: [staleItem]
        )
        let now = clock.nowDate()
        vm.cleanPreviewState = CleanPreviewState(
            result: staleData,
            createdAt: now.addingTimeInterval(-120),
            expiresAt: now.addingTimeInterval(-10)
        )
        await vm.cleanIdleAgents(dryRun: false)
        XCTAssertNil(vm.cleanPreviewState)
        XCTAssertEqual(vm.cleanStatusNotice, "Clean preview expired; preview again.")
    }

    private func makeTree(pid: Int32, startUs: Int64) -> ProcessTree {
        let node = ProcessNode(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: 501,
            startTimeEpochUs: startUs,
            name: "sleep",
            executablePath: "/bin/sleep",
            commandLine: "/bin/sleep 10",
            cwd: tmpDir.path,
            footprintBytes: 100_000,
            cpuPercent: 1.0,
            listeningSockets: [],
            role: .normal,
            isLeaf: true
        )
        return ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 100_000,
            totalCPUPercent: 1.0,
            listeningSockets: [],
            origin: OriginInfo(kind: .unknown, label: "CLI")
        )
    }

    private func makeSharedGroup(
        section: ServiceSection,
        title: String,
        isOwn: Bool,
        tree: ProcessTree,
        bytes: UInt64
    ) -> ServiceGroup {
        ServiceGroup(
            projectKey: "repo:/workspace/shared",
            section: section,
            title: title,
            isOwnProject: isOwn,
            trees: [tree],
            totalFootprintBytes: bytes
        )
    }

    @MainActor
    func testRound3DuplicateKeyDifferentSectionsAndLargeMemory() {
        let clock = R3StubClock()
        let vm = makeViewModel(clock: clock)
        var bigCfg = vm.config
        bigCfg.alerts.memoryWarnMB = 49_152
        bigCfg.alerts.memoryCriticalMB = 65_536
        XCTAssertNil(vm.saveConfig(bigCfg))
        let bounds = AlertRuleConfig.memoryStepperBounds(warnMB: 49_152, criticalMB: 65_536)
        XCTAssertEqual(bounds.warn, 256...49_152)
        XCTAssertEqual(bounds.critical, 49_152...65_536)

        let devTree = makeTree(pid: 901, startUs: 100)
        let bgTree = makeTree(pid: 902, startUs: 200)
        let locked = LockedTargetNode(
            pid: 901,
            startTimeEpochUs: 100,
            uid: 501,
            executablePath: "/bin/sleep",
            listeningPorts: [],
            name: "sleep"
        )
        let token = ForceCloseToken(
            savedTargetLabel: "repo:/workspace/shared",
            scope: .tree,
            survivingInstances: [locked],
            expiresAtEpochSec: clock.nowDate().timeIntervalSince1970 + 30
        )
        vm.setForceToken(token, forKey: "repo:/workspace/shared")
        let devGroup = makeSharedGroup(section: .dev, title: "Shared", isOwn: true, tree: devTree, bytes: 100_000)
        let bgGroup = makeSharedGroup(
            section: .background,
            title: "Shared Bg",
            isOwn: false,
            tree: bgTree,
            bytes: 200_000
        )
        let snap = ScanSnapshot(
            generation: 1,
            coverage: ScanCoverage(),
            groups: [devGroup, bgGroup],
            alerts: [],
            caddyStatus: CaddyStatus(),
            launchdAvailability: .available
        )
        XCTAssertTrue(vm.applySnapshot(snap))
        XCTAssertNotNil(vm.pendingForceTokens["repo:/workspace/shared"])
    }

    @MainActor
    func testRound3AmbiguousStopAndRemoveAbortsAndKeepsRegistration() async {
        let scanner = R3StubScanner()
        scanner.processes = [
            RawProcessInfo(
                pid: 801,
                ppid: 1,
                pgid: 801,
                uid: 501,
                comm: "sleep",
                startTimeEpochUs: 100,
                executablePath: "/bin/sleep",
                arguments: ["/bin/sleep", "10"],
                cwd: tmpDir.path,
                footprintBytes: 1000,
                listeningSockets: [ListeningSocket(port: 8101, addresses: ["127.0.0.1"])]
            ),
            RawProcessInfo(
                pid: 802,
                ppid: 1,
                pgid: 802,
                uid: 501,
                comm: "sleep",
                startTimeEpochUs: 200,
                executablePath: "/bin/sleep",
                arguments: ["/bin/sleep", "10"],
                cwd: tmpDir.path,
                footprintBytes: 1000,
                listeningSockets: [ListeningSocket(port: 8102, addresses: ["127.0.0.1"])]
            )
        ]
        let vm = makeViewModel(scanner: scanner)
        let svc = ServiceDefinition(
            id: "ambig",
            name: "Ambig",
            mode: .loft,
            cwd: tmpDir.path,
            command: ["/bin/sleep", "10"]
        )
        let res = await vm.submitService(svc)
        if case let .failure(err) = res { XCTFail("Unexpected create error \(err)") }
        await vm.removeService(id: "ambig", unload: true, deletePlist: false)
        XCTAssertTrue(vm.actionError?.localizedCaseInsensitiveContains("ambiguous") == true)
        XCTAssertNotNil(vm.services.first { $0.id == "ambig" })
    }
}

import Foundation
import XCTest
@testable import LoftCore

private final class StubDiscoveryClock: ClockProviding, @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_700_600_000)
    func nowUptimeNs() -> UInt64 { 1_000_000 }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws {}
}

private final class StubDiscoveryScanner: ProcessSnapshotProvider, @unchecked Sendable {
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: [], coverage: ScanCoverage(), capturedAtMonoNs: 1)
    }
}

private final class StubDiscoveryLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class StubDiscoverySocket: SocketRPCClient, @unchecked Sendable {
    func ping() async -> Bool { false }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

final class WorkspaceDiscoveryTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-disc-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testScannerFiltersRanksDeduplicatesAndSkipsRegisteredOrIgnored() throws {
        let root = tmpDir.appendingPathComponent("personal")
        try seedSampleWorkspace(at: root)
        let existing = [
            ServiceDefinition(
                id: "registered-app",
                name: "registered-app",
                mode: .loft,
                cwd: root.appendingPathComponent("registered-app").path,
                command: ["bun", "run", "dev"]
            ),
            ServiceDefinition(id: "beta", name: "Existing Beta", mode: .loft, cwd: "/tmp/other-beta", command: ["bun"])
        ]
        let caddyRoutes = [
            CaddyRoute(
                host: "alpha.dev.hexly.ai",
                upstreamDial: "127.0.0.1:7071",
                upstreamPort: 7071,
                serverName: "srv0",
                routeProtocol: .https,
                scope: .local
            )
        ]

        let report = WorkspaceDiscoveryScanner.scan(
            directories: ["~/personal", root.path],
            registeredServices: existing,
            ignoredDirectories: [root.appendingPathComponent("ignored-app").path],
            caddyRoutes: caddyRoutes,
            homeDirectory: tmpDir.path,
            now: Date(timeIntervalSince1970: 1_700_600_000)
        )

        XCTAssertEqual(report.scannedDirectories.count, 1)
        XCTAssertEqual(report.skippedRegisteredCount, 1)
        XCTAssertEqual(report.skippedIgnoredCount, 1)
        XCTAssertEqual(report.inspectedProjectCount, 4)
        XCTAssertEqual(report.candidates.map(\.suggestedName), ["alpha", "gamma", "beta"])
        XCTAssertEqual(report.candidates[0].matchedCaddyURL, "https://alpha.dev.hexly.ai")
        XCTAssertEqual(report.candidates[0].confidenceRank, 0)
        XCTAssertEqual(report.candidates[1].confidenceRank, 1)
        XCTAssertEqual(report.candidates[2].confidenceRank, 2)
        XCTAssertEqual(report.candidates[2].suggestedID, "beta-2")
        XCTAssertEqual(
            WorkspaceDiscoveryScanner.expandDirectoryPath("~", homeDirectory: tmpDir.path),
            ServiceMatcher.canonicalPath(tmpDir.path)
        )
    }

    func testAutoScanThrottleDailyInterval() {
        let now = Date(timeIntervalSince1970: 1_700_600_000)
        XCTAssertTrue(WorkspaceDiscoveryScanner.isAutoScanDue(lastAutoScanEpochSec: nil, now: now))
        XCTAssertFalse(
            WorkspaceDiscoveryScanner.isAutoScanDue(
                lastAutoScanEpochSec: Int64(now.timeIntervalSince1970) - 3_600,
                now: now
            )
        )
        XCTAssertTrue(
            WorkspaceDiscoveryScanner.isAutoScanDue(
                lastAutoScanEpochSec: Int64(now.timeIntervalSince1970) - 86_400,
                now: now
            )
        )
    }

    @MainActor
    func testViewModelDailyThrottleIgnoreAndBatchRegistration() async throws {
        let clock = StubDiscoveryClock()
        let (vm, _) = makeHarness(clock: clock)
        let root = tmpDir.appendingPathComponent("ws")
        try createProject(
            at: root.appendingPathComponent("larky"),
            pkg: #"{"name":"larky","scripts":{"start":"bun run server.ts"}}"#
        )
        try createProject(
            at: root.appendingPathComponent("skipme"),
            pkg: #"{"name":"skipme","scripts":{"dev":"vite"}}"#
        )

        var cfg = vm.config
        cfg.discovery.scanDirectories = [root.path]
        XCTAssertNil(vm.saveConfig(cfg))

        let firstAuto = await vm.runWorkspaceDiscovery(isAutomatic: true)
        XCTAssertEqual(firstAuto?.candidates.count, 2)
        XCTAssertNotNil(vm.config.discovery.lastAutoScanEpochSec)

        // Second auto-scan within 24h must be skipped.
        let secondAuto = await vm.runWorkspaceDiscovery(isAutomatic: true)
        XCTAssertNil(secondAuto)

        // Manual scan always runs regardless of daily stamp.
        let manual = await vm.runWorkspaceDiscovery(isAutomatic: false)
        XCTAssertEqual(manual?.candidates.count, 2)

        // Advance clock by 24h -> auto-scan runs again.
        clock.date = clock.date.addingTimeInterval(86_400)
        let nextDayAuto = await vm.runWorkspaceDiscovery(isAutomatic: true)
        XCTAssertEqual(nextDayAuto?.candidates.count, 2)

        // Ignore one candidate, then clear ignored.
        vm.ignoreDiscoveredCandidate(path: root.appendingPathComponent("skipme").path)
        XCTAssertEqual(vm.discoveredCandidates.map(\.suggestedName), ["larky"])
        XCTAssertEqual(vm.config.discovery.ignoredDirectories.count, 1)

        vm.dismissDiscoveryPrompt()
        XCTAssertTrue(vm.discoveryPromptDismissed)

        // Register remaining candidate + empty command failure case.
        let larky = try XCTUnwrap(vm.discoveredCandidates.first)
        let invalidDraft = DiscoveredRegistrationDraft(candidate: larky, id: "bad", name: "Bad", command: [])
        let validDraft = DiscoveredRegistrationDraft(candidate: larky, expectedPorts: [7071])
        let emptyRes = await vm.registerDiscoveredCandidates([])
        XCTAssertTrue(emptyRes.registered.isEmpty)

        let res = await vm.registerDiscoveredCandidates([invalidDraft, validDraft])
        XCTAssertEqual(res.registered.map(\.id), ["larky"])
        XCTAssertEqual(res.failures.count, 1)
        XCTAssertTrue(vm.discoveredCandidates.isEmpty)

        vm.clearIgnoredDiscoveryDirectories()
        XCTAssertTrue(vm.config.discovery.ignoredDirectories.isEmpty)
    }

    @MainActor
    func testCLIDiscoverAndConfigKeys() async throws {
        let clock = StubDiscoveryClock()
        let (_, ctx) = makeHarness(clock: clock)
        let root = tmpDir.appendingPathComponent("cliws")
        try createProject(
            at: root.appendingPathComponent("web"),
            pkg: #"{"name":"web","scripts":{"dev":"next dev -p 3000"}}"#
        )

        let jsonRes = await CLIApplication.execute(arguments: ["discover", root.path, "--json"]) { _ in ctx }
        XCTAssertEqual(jsonRes.exitCode, 0)
        XCTAssertTrue(jsonRes.stdout.contains("\"suggestedName\" : \"web\""))

        let textRes = await CLIApplication.execute(arguments: ["discover", root.path]) { _ in ctx }
        XCTAssertEqual(textRes.exitCode, 0)
        XCTAssertTrue(textRes.stdout.contains("web (id:web) :3000"))

        let emptyDir = tmpDir.appendingPathComponent("emptyws")
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        let emptyRes = await CLIApplication.execute(arguments: ["discover", emptyDir.path]) { _ in ctx }
        XCTAssertEqual(emptyRes.exitCode, 0)
        XCTAssertTrue(emptyRes.stdout.contains("No unregistered service candidates"))

        _ = try ctx.configStore.setValue(key: "discovery.enabled", rawValue: "false")
        XCTAssertEqual(try ctx.configStore.getValue(key: "discovery.enabled"), "false")
        _ = try ctx.configStore.setValue(key: "discovery.scanDirectories", rawValue: #"["~/workspace/personal"]"#)
        XCTAssertTrue((try ctx.configStore.getValue(key: "discovery.scanDirectories")).contains("personal"))
        _ = try ctx.configStore.setValue(key: "discovery.ignoredDirectories", rawValue: #"["/tmp/a"]"#)
        XCTAssertTrue((try ctx.configStore.getValue(key: "discovery.ignoredDirectories")).contains("a"))

        // Legacy LoftConfig JSON without `discovery` decodes with defaults.
        let legacyData = Data(#"{"schemaVersion":1}"#.utf8)
        let decoded = try JSONDecoder().decode(LoftConfig.self, from: legacyData)
        XCTAssertEqual(decoded.discovery, .default)
    }
}

private extension WorkspaceDiscoveryTests {
    func seedSampleWorkspace(at root: URL) throws {
        try createProject(
            at: root.appendingPathComponent("alpha"),
            pkg: #"{"name":"alpha","scripts":{"dev":"next dev -p 7071"}}"#
        )
        try createProject(
            at: root.appendingPathComponent("beta"),
            pkg: #"{"name":"beta","scripts":{"start":"bun run src/index.ts"}}"#
        )
        try createProject(
            at: root.appendingPathComponent("gamma"),
            pkg: #"{"name":"gamma","scripts":{"dev":"vite --port 4000"}}"#
        )
        try createProject(
            at: root.appendingPathComponent("purelib"),
            pkg: #"{"name":"purelib","scripts":{"test":"bun test"}}"#
        )
        try createProject(
            at: root.appendingPathComponent("registered-app"),
            pkg: #"{"name":"registered-app","scripts":{"dev":"vite"}}"#
        )
        try createProject(
            at: root.appendingPathComponent("ignored-app"),
            pkg: #"{"name":"ignored-app","scripts":{"dev":"vite"}}"#
        )
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".hidden"),
            withIntermediateDirectories: true
        )
    }

    func createProject(at url: URL, pkg: String) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data(pkg.utf8).write(to: url.appendingPathComponent("package.json"))
    }

    @MainActor
    func makeHarness(clock: StubDiscoveryClock) -> (LoftViewModel, CLIRuntimeContext) {
        let paths = ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
        let launchctl = StubDiscoveryLaunchctl()
        let inspector = LaunchdInspector(executor: launchctl, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let resolver = ShellPathResolver()
        let term = SafeTerminator(paths: paths, clock: clock)
        let coord = ScanCoordinator(processScanner: StubDiscoveryScanner(), launchdInspector: inspector, clock: clock)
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
            socketClient: StubDiscoverySocket(),
            pathResolver: resolver,
            clock: clock
        )
        return (LoftViewModel(context: ctx), ctx)
    }
}

import Foundation
import XCTest
@testable import LoftCore

private final class SvcMockScanner: ProcessSnapshotProvider, @unchecked Sendable {
    var processes: [RawProcessInfo] = []
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: processes, coverage: ScanCoverage(), capturedAtMonoNs: 500)
    }
}

private final class SvcMockLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    var calls: [[String]] = []
    var runningLabel: String?
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        calls.append(arguments)
        if arguments == ["list"] {
            let row = runningLabel.map { "777\t0\t\($0)\n" } ?? ""
            return .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n\(row)", stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class SvcMockSocket: SocketRPCClient, @unchecked Sendable {
    var online = true
    var methods: [String] = []
    func ping() async -> Bool { online }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        methods.append(request.method)
        return ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

private final class SvcMockSignaler: ProcessSignaling, @unchecked Sendable {
    var onSignal: (@Sendable (Int32, Int32) -> Void)?
    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        onSignal?(signal, pid)
        return 0
    }
}

private final class SvcMockIdentity: ProcessIdentityChecking, @unchecked Sendable {
    var live: [Int32: LiveProcessIdentity] = [:]
    func liveIdentity(pid: Int32) -> LiveProcessIdentity? { live[pid] }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }
}

private final class SvcMockSpawner: ProcessSpawning, @unchecked Sendable {
    func spawn(request: SpawnRequest) throws -> Int32 { 6200 }
}

private final class SvcMockResolver: ShellPathResolving, @unchecked Sendable {
    func effectivePath(override: String?) -> String { "/opt/homebrew/bin:/usr/bin" }
    func resolveExecutable(_ command: String, path: String, cwd: String?) -> String? { "/opt/homebrew/bin/bun" }
}

private final class SvcMockCaddy: CaddyTransport, @unchecked Sendable {
    func get(url: URL, timeoutSec: TimeInterval) async throws -> Data {
        Data(#"{"s0":{"listen":[":443"],"tls_connection_policies":[{}],"routes":[]}}"#.utf8)
    }
}

final class CLIServiceExecutionTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var scanner = SvcMockScanner()
    private var launchctl = SvcMockLaunchctl()
    private var socket = SvcMockSocket()
    private var signaler = SvcMockSignaler()
    private var identity = SvcMockIdentity()

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-clisvc-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        scanner = SvcMockScanner()
        launchctl = SvcMockLaunchctl()
        socket = SvcMockSocket()
        signaler = SvcMockSignaler()
        identity = SvcMockIdentity()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func makePaths() -> ConfigPaths {
        let la = tmpDir.appendingPathComponent("la")
        try? FileManager.default.createDirectory(at: la, withIntermediateDirectories: true)
        return ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: la,
            isCustomProfile: true
        )
    }

    private func makeCtx(paths: ConfigPaths) -> CLIRuntimeContext {
        let inspector = LaunchdInspector(executor: launchctl, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let caddy = CaddyClient(transport: SvcMockCaddy())
        let coord = ScanCoordinator(processScanner: scanner, launchdInspector: inspector, caddyClient: caddy)
        let res = SvcMockResolver()
        let term = SafeTerminator(
            paths: paths,
            signaler: signaler,
            identityChecker: identity,
            currentUID: 501,
            selfPID: 99999
        )
        let runner = ManagedProcessRunner(
            paths: paths,
            spawner: SvcMockSpawner(),
            pathResolver: res,
            identityChecker: identity
        )
        let lam = LaunchAgentManager(
            paths: paths,
            executor: launchctl,
            pathResolver: res,
            terminator: term,
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        return CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: coord,
            launchdInspector: inspector,
            terminator: term,
            runner: runner,
            launchAgentManager: lam,
            caddyClient: caddy,
            socketClient: socket,
            pathResolver: res,
            clock: SystemClock()
        )
    }

    private func runCLI(_ args: [String], paths: ConfigPaths) async -> CLIExecutionResult {
        let ctx = makeCtx(paths: paths)
        return await CLIApplication.execute(arguments: args) { _ in ctx }
    }

    private func assertCLI(_ args: [String], paths: ConfigPaths, expectedCode: Int32 = 0) async {
        let res = await runCLI(args, paths: paths)
        XCTAssertEqual(res.exitCode, expectedCode, "Args \(args) failed: \(res.stderr) \(res.stdout)")
    }

    func testHumanFormattersCaddyConfigAndLiveContext() async throws {
        let paths = makePaths()
        _ = CLIRuntimeContext.live(paths: paths)
        let idRef = identity
        signaler.onSignal = { _, pid in idRef.live.removeValue(forKey: pid) }

        scanner.processes = [RawProcessInfo(
            pid: 401,
            ppid: 1,
            pgid: 401,
            uid: 501,
            comm: "bun",
            startTimeEpochUs: 100,
            executablePath: "/opt/homebrew/bin/bun",
            arguments: ["bun", "run", "dev"],
            cwd: tmpDir.path,
            footprintBytes: 2_000_000_000,
            cpuPercent: 0.5,
            listeningSockets: [ListeningSocket(port: 7070, addresses: ["127.0.0.1"])]
        )]
        identity.live[401] = LiveProcessIdentity(
            pid: 401,
            startTimeEpochUs: 100,
            uid: 501,
            executablePath: "/opt/homebrew/bin/bun"
        )

        let rootRes = await runCLI(["config", "set", "ownership.projectRoots", "[\"/tmp\"]"], paths: paths)
        XCTAssertEqual(rootRes.exitCode, 0)
        XCTAssertTrue(socket.methods.contains("config.reload"))

        for args in [
            ["ls", "--all", "--flat", "--sort", "port"],
            ["ls", "--mine", "--dev", "--sort", "cpu"],
            ["ls", "--managed", "--sort", "age"],
            ["inspect", "port:7070"],
            ["alerts"],
            ["caddy", "status"],
            ["caddy", "routes", "--port", "7070"],
            ["config", "path"],
            ["config", "show"],
            ["config", "reset", "--yes"],
            ["stop", "port:7070", "--dry-run"],
            ["stop", "port:7070"],
            ["--version"],
            ["--skill", "--json"]
        ] {
            let res = await runCLI(args, paths: paths)
            XCTAssertEqual(res.exitCode, 0, "Failed args: \(args) stderr: \(res.stderr)")
        }
    }

    func testSaveRestartPromoteDemoteRemoveAndLogsTail() async throws {
        let paths = makePaths()
        let idRef = identity
        signaler.onSignal = { _, pid in idRef.live.removeValue(forKey: pid) }
        scanner.processes = [RawProcessInfo(
            pid: 501,
            ppid: 1,
            pgid: 501,
            uid: 501,
            comm: "bun",
            startTimeEpochUs: 200,
            executablePath: "/opt/homebrew/bin/bun",
            arguments: ["bun", "run", "start"],
            cwd: tmpDir.path,
            footprintBytes: 1_000_000,
            cpuPercent: 0.2,
            listeningSockets: [ListeningSocket(port: 7024, addresses: ["127.0.0.1"])]
        )]
        identity.live[501] = LiveProcessIdentity(
            pid: 501,
            startTimeEpochUs: 200,
            uid: 501,
            executablePath: "/opt/homebrew/bin/bun"
        )
        identity.live[6200] = LiveProcessIdentity(
            pid: 6200,
            startTimeEpochUs: 300,
            uid: 501,
            executablePath: "/opt/homebrew/bin/bun"
        )

        await assertCLI(["save", "port:7024", "--id", "raven"], paths: paths)
        await assertCLI(["restart", "raven", "--json"], paths: paths, expectedCode: 2)
        await assertCLI(["restart", "raven", "--takeover"], paths: paths)

        scanner.processes = []
        await assertCLI(["promote", "raven", "--dry-run"], paths: paths)
        await assertCLI(["promote", "raven"], paths: paths)
        launchctl.runningLabel = "com.loft.service.raven"
        await assertCLI(["stop", "id:raven", "--dry-run"], paths: paths)
        await assertCLI(["stop", "id:raven"], paths: paths)
        await assertCLI(["demote", "raven"], paths: paths)

        let logURL = paths.modeALogURL(for: "raven")
        let logDir = logURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        try Data("ok-line\n".utf8).write(to: logURL)
        let logRes = await runCLI(["logs", "raven", "-n", "10"], paths: paths)
        XCTAssertTrue(logRes.stdout.contains("ok-line"))
        await assertCLI(["rm", "raven", "--yes"], paths: paths)
        let addLaunchd = ["add", "--id", "ld", "--cwd", tmpDir.path, "--mode", "launchd", "--", "bun", "run"]
        await assertCLI(addLaunchd, paths: paths)
    }

    func testAdditionalRouterParsersAndBadInputs() throws {
        XCTAssertNoThrow(try CLIRouter.parse(arguments: ["--config-dir", "/tmp/c", "ps", "--alerts", "--no-caddy"]))
        XCTAssertNoThrow(try CLIRouter.parse(arguments: ["stop", "7070", "--single-pid", "123", "--dry-run"]))
        XCTAssertNoThrow(try CLIRouter.parse(arguments: ["rm", "raven", "--unload", "--delete-plist", "--yes"]))
        let promArgs = ["promote", "raven", "--label", "com.x", "--takeover", "--no-start"]
        XCTAssertNoThrow(try CLIRouter.parse(arguments: promArgs))
        XCTAssertNoThrow(try CLIRouter.parse(arguments: ["demote", "raven", "--delete-plist"]))
        XCTAssertNoThrow(try CLIRouter.parse(arguments: ["caddy", "status"]))
        XCTAssertNoThrow(try CLIRouter.parse(arguments: ["config", "show"]))
        XCTAssertNoThrow(try CLIRouter.parse(arguments: ["config", "path"]))

        XCTAssertThrowsError(try CLIRouter.parse(arguments: ["--config-dir"]))
        XCTAssertThrowsError(try CLIRouter.parse(arguments: ["unknowncmd"]))
        XCTAssertThrowsError(try CLIRouter.parse(arguments: ["ls", "--sort", "bogus"]))
        XCTAssertThrowsError(try CLIRouter.parse(arguments: ["caddy"]))
        XCTAssertThrowsError(try CLIRouter.parse(arguments: ["config", "set", "onlykey"]))
        XCTAssertThrowsError(try CLIRouter.parseDurationSeconds("0h"))
    }
}

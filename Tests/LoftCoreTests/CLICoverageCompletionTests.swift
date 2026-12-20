import Darwin
import Foundation
import XCTest
@testable import LoftCore

private final class StubCLILaunchctl: LaunchctlExecuting, @unchecked Sendable {
    var listStdout = "PID\tStatus\tLabel\n"
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        if arguments == ["list"] {
            return .success(CommandOutput(exitCode: 0, stdout: listStdout, stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class StubCLIClock: ClockProviding, @unchecked Sendable {
    var ns: UInt64 = 5_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_200_000)
    func nowUptimeNs() -> UInt64 { ns }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { ns += nanoseconds }
}

private final class StubCLIScanner: ProcessSnapshotProvider, @unchecked Sendable {
    var processes: [RawProcessInfo] = []
    var coverage = ScanCoverage()
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: processes, coverage: coverage, capturedAtMonoNs: 200)
    }
}

private final class StubCLISocket: SocketRPCClient, @unchecked Sendable {
    var online = false
    var history: DaemonHistorySnapshot?
    func ping() async -> Bool { online }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        if request.method == "history.snapshot", let history {
            let data = try CLIJSON.makeEncoder(pretty: false).encode(history)
            let json = String(data: data, encoding: .utf8)
            return ControlResponse(requestId: request.requestId, ok: true, status: .completed, payload: json)
        }
        return ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

private final class StubCLICaddy: CaddyTransport, @unchecked Sendable {
    var payload = Data("{}".utf8)
    func get(url: URL, timeoutSec: TimeInterval) async throws -> Data { payload }
}

private final class StubCLISignaler: ProcessSignaling, @unchecked Sendable {
    var clearOnKill = true
    weak var identity: StubCLIIdentity?
    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        if clearOnKill && (signal == SIGTERM || signal == SIGKILL) {
            identity?.live.removeValue(forKey: pid)
        }
        return 0
    }
}

private final class StubCLIIdentity: ProcessIdentityChecking, @unchecked Sendable {
    var live: [Int32: LiveProcessIdentity] = [:]
    var owners: [Int: Set<Int32>] = [:]
    func liveIdentity(pid: Int32) -> LiveProcessIdentity? { live[pid] }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { owners }
}

final class CLICoverageCompletionTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var paths = ConfigPaths(
        configDir: URL(fileURLWithPath: "/tmp/c"),
        logDir: URL(fileURLWithPath: "/tmp/l"),
        globalLaunchdLockDir: URL(fileURLWithPath: "/tmp/g"),
        userLaunchAgentsDir: URL(fileURLWithPath: "/tmp/la"),
        isCustomProfile: true
    )

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-clicov-\(UUID().uuidString.prefix(6))")
        paths = ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
        try FileManager.default.createDirectory(at: paths.userLaunchAgentsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.runtimeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.logDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func makeContext(
        scanner: StubCLIScanner = StubCLIScanner(),
        socket: StubCLISocket = StubCLISocket(),
        caddy: StubCLICaddy = StubCLICaddy(),
        signaler: StubCLISignaler = StubCLISignaler(),
        identity: StubCLIIdentity = StubCLIIdentity()
    ) -> CLIRuntimeContext {
        signaler.identity = identity
        let clock = StubCLIClock()
        let launchctl = StubCLILaunchctl()
        let inspector = LaunchdInspector(executor: launchctl, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let caddyClient = CaddyClient(transport: caddy)
        let resolver = ShellPathResolver(
            fileExists: { $0 == "/usr/bin/true" || $0 == "/opt/homebrew/bin/bun" },
            isExecutable: { $0 == "/usr/bin/true" || $0 == "/opt/homebrew/bin/bun" }
        )
        let term = SafeTerminator(
            paths: paths,
            signaler: signaler,
            identityChecker: identity,
            clock: clock,
            currentUID: 501,
            selfPID: 99999
        )
        return CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: ScanCoordinator(
                processScanner: scanner,
                launchdInspector: inspector,
                caddyClient: caddyClient,
                clock: clock
            ),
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
            caddyClient: caddyClient,
            socketClient: socket,
            pathResolver: resolver,
            clock: clock
        )
    }

    private func assertExit(
        _ args: [String],
        expected: Int32 = 0,
        ctx: CLIRuntimeContext,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let res = await CLIApplication.execute(arguments: args) { _ in ctx }
        XCTAssertEqual(res.exitCode, expected, "args=\(args) err=\(res.stderr)", file: file, line: line)
    }

    private func assertStandaloneExit(
        _ args: [String],
        expected: Int32 = 0,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let res = await CLIApplication.run(arguments: args)
        XCTAssertEqual(res.exitCode, expected, file: file, line: line)
    }

    func testStandaloneEntrypoints() async {
        await assertStandaloneExit(["--version"])
        await assertStandaloneExit(["--version", "--json"])
        await assertStandaloneExit(["--help"])
        await assertStandaloneExit(["--skill", "--json"])
        await assertStandaloneExit(["schema", "--target", "unknown"], expected: 2)
        await assertStandaloneExit(["schema", "--target", "unknown", "--json"], expected: 2)
        await assertStandaloneExit(["--config-dir", paths.configDir.path, "config", "path"])
        _ = CLIEmptyData()
    }

    func testListSortFilterVariants() async {

        let scanner = StubCLIScanner()
        scanner.processes = [
            RawProcessInfo(
                pid: 701,
                ppid: 1,
                pgid: 701,
                uid: 501,
                comm: "bun",
                startTimeEpochUs: 100,
                executablePath: "/opt/homebrew/bin/bun",
                arguments: ["bun", "dev"],
                cwd: tmpDir.path,
                footprintBytes: 8_000_000_000,
                cpuPercent: 12.0,
                listeningSockets: [ListeningSocket(port: 7101, addresses: ["127.0.0.1"])]
            ),
            RawProcessInfo(
                pid: 702,
                ppid: 1,
                pgid: 702,
                uid: 501,
                comm: "node",
                startTimeEpochUs: 200,
                executablePath: "/opt/homebrew/bin/node",
                arguments: ["node", "worker.js"],
                cwd: tmpDir.appendingPathComponent("sub").path,
                footprintBytes: 50_000_000,
                cpuPercent: nil,
                listeningSockets: [ListeningSocket(port: 7102, addresses: ["127.0.0.1"])]
            )
        ]
        let ctx = makeContext(scanner: scanner)
        let addRich = [
            "add", "--id", "idle-svc", "--name", "Idle", "--url", "https://idle.dev.hexly.ai",
            "--label", "com.loft.idle", "--cwd", tmpDir.path, "--", "/usr/bin/true"
        ]
        await assertExit(addRich, ctx: ctx)
        for flag in ["--mine", "--dev", "--managed", "--background", "--all", "--alerts", "--flat"] {
            await assertExit(["ls", flag], ctx: ctx)
        }
        for sort in ["mem", "cpu", "port", "age"] {
            await assertExit(["ls", "--all", "--sort", sort, "--sample", "1", "--no-caddy"], ctx: ctx)
        }
    }

    func testInspectAlertsAndCaddyBranches() async {
        let scanner = StubCLIScanner()
        scanner.coverage = ScanCoverage(globalProcessListTruncated: true)
        scanner.processes = [
            RawProcessInfo(
                pid: 710,
                ppid: 1,
                pgid: 710,
                uid: 501,
                comm: "caddy",
                startTimeEpochUs: 100,
                executablePath: "/opt/homebrew/bin/caddy",
                listeningSockets: [ListeningSocket(port: 443, addresses: ["127.0.0.1"])]
            ),
            RawProcessInfo(
                pid: 711,
                ppid: 1,
                pgid: 711,
                uid: 501,
                comm: "bun",
                startTimeEpochUs: 110,
                executablePath: "/opt/homebrew/bin/bun",
                arguments: ["bun", "dev"],
                cwd: tmpDir.path,
                listeningSockets: [ListeningSocket(port: 7111, addresses: ["127.0.0.1"])]
            )
        ]
        let socket = StubCLISocket()
        socket.online = true
        socket.history = DaemonHistorySnapshot(capturedAt: Date(), alerts: [], idleHistories: [], monitoringSeconds: 50)
        let caddy = StubCLICaddy()
        let caddyJSON = """
        {"srv0":{"listen":[":443"],"routes":[{"match":[{"host":["a.dev.hexly.ai"]}],
        "handle":[{"handler":"reverse_proxy","upstreams":[{"dial":"127.0.0.1:7111"}]}]}]}}
        """
        caddy.payload = Data(caddyJSON.utf8)
        let ctx = makeContext(scanner: scanner, socket: socket, caddy: caddy)

        await assertExit(["inspect", "port:7111"], ctx: ctx)
        await assertExit(["alerts"], ctx: ctx)
        socket.online = false
        await assertExit(["alerts", "--json"], ctx: ctx)
        await assertExit(["caddy", "status"], ctx: ctx)
        await assertExit(["caddy", "status", "--json"], ctx: ctx)
        await assertExit(["caddy", "routes", "--port", "7111"], ctx: ctx)
        await assertExit(["caddy", "routes", "--json"], ctx: ctx)
    }

    func testConfigAndDoctorHumanBranches() async throws {
        let scanner = StubCLIScanner()
        scanner.coverage = ScanCoverage(globalProcessListTruncated: true)
        let socket = StubCLISocket()
        let ctx = makeContext(scanner: scanner, socket: socket)

        for cmd in [
            ["config", "path"],
            ["config", "path", "--json"],
            ["config", "show"],
            ["config", "set", "scan.foregroundIntervalSec", "3"],
            ["config", "get", "scan.foregroundIntervalSec", "--json"],
            ["config", "reset"],
            ["config", "reset", "--json"]
        ] {
            await assertExit(cmd, ctx: ctx)
        }
        socket.online = true
        await assertExit(["config", "set", "scan.foregroundIntervalSec", "4"], ctx: ctx)

        try Data("{}".utf8).write(to: paths.runtimeDir.appendingPathComponent("transition-stale.json"))
        let docText = await CLIApplication.execute(arguments: ["doctor"]) { _ in ctx }
        XCTAssertEqual(docText.exitCode, 0)
        XCTAssertTrue(docText.stdout.contains("healthy=false"))
    }

    func testServiceLifecycleHumanModesAndLaunchdBranches() async {
        let scanner = StubCLIScanner()
        let identity = StubCLIIdentity()
        let signaler = StubCLISignaler()
        scanner.processes = [
            RawProcessInfo(
                pid: 720,
                ppid: 1,
                pgid: 720,
                uid: 501,
                comm: "bun",
                startTimeEpochUs: 300,
                executablePath: "/opt/homebrew/bin/bun",
                arguments: ["bun", "server.ts"],
                cwd: tmpDir.path,
                listeningSockets: [ListeningSocket(port: 7200, addresses: ["127.0.0.1"])]
            )
        ]
        identity.live[720] = LiveProcessIdentity(
            pid: 720,
            startTimeEpochUs: 300,
            uid: 501,
            executablePath: "/opt/homebrew/bin/bun",
            listeningPorts: [7200]
        )
        let ctx = makeContext(scanner: scanner, signaler: signaler, identity: identity)

        await assertExit(["save", "port:7200", "--id", "svc1"], ctx: ctx)
        await assertExit(["start", "svc1"], ctx: ctx)
        await assertExit(["restart", "svc1"], expected: 2, ctx: ctx)
        await assertExit(["promote", "svc1", "--dry-run"], ctx: ctx)
        await assertExit(["promote", "svc1", "--takeover", "--no-start"], ctx: ctx)
        scanner.processes = []
        await assertExit(["start", "svc1"], ctx: ctx)
        await assertExit(["restart", "svc1"], ctx: ctx)
        await assertExit(["stop", "id:svc1", "--dry-run"], ctx: ctx)
        await assertExit(["stop", "id:svc1"], ctx: ctx)
        await assertExit(["logs", "svc1"], ctx: ctx)
        await assertExit(["demote", "svc1"], ctx: ctx)

        let addCmd = ["add", "--id", "svc2", "--mode", "launchd", "--cwd", tmpDir.path, "--", "/usr/bin/true"]
        await assertExit(addCmd, ctx: ctx)
        await assertExit(["rm", "svc2", "--unload", "--delete-plist", "--yes"], ctx: ctx)
    }

    func testTimeoutStopTextAndSurvivingForceKillBranches() async throws {
        let scanner = StubCLIScanner()
        let identity = StubCLIIdentity()
        let signaler = StubCLISignaler()
        signaler.clearOnKill = false
        scanner.processes = [
            RawProcessInfo(
                pid: 730,
                ppid: 1,
                pgid: 730,
                uid: 501,
                comm: "bun",
                startTimeEpochUs: 400,
                executablePath: "/opt/homebrew/bin/bun",
                arguments: ["bun", "server.ts"],
                cwd: tmpDir.path,
                listeningSockets: [ListeningSocket(port: 7300, addresses: ["127.0.0.1"])]
            )
        ]
        identity.live[730] = LiveProcessIdentity(
            pid: 730,
            startTimeEpochUs: 400,
            uid: 501,
            executablePath: "/opt/homebrew/bin/bun",
            listeningPorts: [7300]
        )
        let ctx = makeContext(scanner: scanner, signaler: signaler, identity: identity)

        let stopArgs = ["stop", "port:7300", "--timeout", "1", "--json"]
        let stopJSON = await CLIApplication.execute(arguments: stopArgs) { _ in ctx }
        XCTAssertEqual(stopJSON.exitCode, 4)
        await assertExit(["stop", "port:7300", "--timeout", "1"], expected: 4, ctx: ctx)

        if let obj = try JSONSerialization.jsonObject(with: Data(stopJSON.stdout.utf8)) as? [String: Any],
           let token = (obj["data"] as? [String: Any])?["forceToken"] as? String {
            await assertExit(["kill", "--force-token", token, "--yes"], expected: 1, ctx: ctx)
            signaler.clearOnKill = true
            let stopJSON2 = await CLIApplication.execute(arguments: stopArgs) { _ in ctx }
            if let obj2 = try JSONSerialization.jsonObject(with: Data(stopJSON2.stdout.utf8)) as? [String: Any],
               let tok2 = (obj2["data"] as? [String: Any])?["forceToken"] as? String {
                await assertExit(["kill", "--force-token", tok2, "--yes"], ctx: ctx)
            }
        }
    }
}

extension CLICoverageCompletionTests {
    func testLiveContextCodableAndLogFollowBranches() async throws {
        XCTAssertEqual(LoftCoreInfo.formattedBanner(), "loft \(LoftCoreInfo.version)")
        let liveCtx = CLIRuntimeContext.live(paths: paths)
        XCTAssertEqual(liveCtx.processOwner, "cli")

        let raw = RawProcessInfo(
            pid: 12,
            ppid: 1,
            pgid: 12,
            uid: 501,
            comm: "node",
            startTimeEpochUs: 99,
            listeningSockets: [ListeningSocket(port: 8080, addresses: ["127.0.0.1"])]
        )
        let encoded = try JSONEncoder().encode(raw)
        let decoded = try JSONDecoder().decode(RawProcessInfo.self, from: encoded)
        XCTAssertEqual(decoded, raw)
        let covData = try JSONEncoder().encode(ScanCoverage(inaccessiblePIDCount: 2))
        XCTAssertFalse(try JSONDecoder().decode(ScanCoverage.self, from: covData).isComplete)

        let logFile = paths.modeALogURL(for: "fsvc")
        try Data([0x68, 0x69, 0x0D, 0x0A, 0xFF, 0x41, 0x0A, 0x74, 0x61, 0x69, 0x6C]).write(to: logFile)
        var follower = LogFollower(url: logFile, initialOffset: 0)
        XCTAssertEqual(follower.pollNewLines(at: logFile).count, 2)
        try Data("new\n".utf8).write(to: logFile)
        XCTAssertFalse(follower.pollNewLines(at: logFile).isEmpty)

        let ctx = makeContext()
        await assertExit(["add", "--id", "fsvc", "--cwd", tmpDir.path, "--json", "--", "/usr/bin/true"], ctx: ctx)
        let r1 = try await CLIApplication.runLogs(
            id: "fsvc",
            lines: 10,
            follow: true,
            json: true,
            context: ctx,
            followIterations: 1
        )
        XCTAssertEqual(r1.exitCode, 0)
        let r2 = try await CLIApplication.runLogs(
            id: "fsvc",
            lines: 10,
            follow: true,
            json: false,
            context: ctx,
            followIterations: 1
        )
        XCTAssertEqual(r2.exitCode, 0)
    }
}

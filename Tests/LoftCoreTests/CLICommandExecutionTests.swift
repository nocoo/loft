import Foundation
import XCTest
@testable import LoftCore

private final class CLIMockProcessProvider: ProcessSnapshotProvider, @unchecked Sendable {
    var processes: [RawProcessInfo] = []
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: processes, coverage: ScanCoverage(), capturedAtMonoNs: 500)
    }
}

private final class CLIMockLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    var calls: [[String]] = []
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        calls.append(arguments)
        if arguments == ["list"] {
            return .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n", stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class CLIMockSocket: SocketRPCClient, @unchecked Sendable {
    var online = false
    var sentMethods: [String] = []

    func ping() async -> Bool { online }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        sentMethods.append(request.method)
        return ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

private final class CLIMockSignaler: ProcessSignaling, @unchecked Sendable {
    var sent: [(Int32, Int32)] = []
    var onSignal: (@Sendable (Int32, Int32) -> Void)?
    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        sent.append((signal, pid))
        onSignal?(signal, pid)
        return 0
    }
}

private final class CLIMockIdentity: ProcessIdentityChecking, @unchecked Sendable {
    var live: [Int32: LiveProcessIdentity] = [:]
    func liveIdentity(pid: Int32) -> LiveProcessIdentity? { live[pid] }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }
}

private final class CLIMockSpawner: ProcessSpawning, @unchecked Sendable {
    func spawn(request: SpawnRequest) throws -> Int32 { 6100 }
}

private final class CLIMockPathResolver: ShellPathResolving, @unchecked Sendable {
    func effectivePath(override: String?) -> String { "/opt/homebrew/bin:/usr/bin" }
    func resolveExecutable(_ command: String, path: String, cwd: String?) -> String? { "/opt/homebrew/bin/bun" }
}

private final class CLIMockClock: ClockProviding, @unchecked Sendable {
    var nowNs: UInt64 = 1_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_050_000)
    func nowUptimeNs() -> UInt64 { nowNs }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { nowNs += nanoseconds }
}

final class CLICommandExecutionTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var scanner = CLIMockProcessProvider()
    private var launchctl = CLIMockLaunchctl()
    private var socket = CLIMockSocket()
    private var signaler = CLIMockSignaler()
    private var identity = CLIMockIdentity()
    private var clock = CLIMockClock()

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-cli-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        scanner = CLIMockProcessProvider()
        launchctl = CLIMockLaunchctl()
        socket = CLIMockSocket()
        signaler = CLIMockSignaler()
        identity = CLIMockIdentity()
        clock = CLIMockClock()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func makeTestPaths() -> ConfigPaths {
        ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
    }

    private func makeContext(stdoutCapture: (@Sendable (String) -> Void)? = nil) -> CLIRuntimeContext {
        let paths = makeTestPaths()
        let inspector = LaunchdInspector(executor: launchctl, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let caddy = CaddyClient()
        let coordinator = ScanCoordinator(
            processScanner: scanner,
            launchdInspector: inspector,
            caddyClient: caddy,
            clock: clock
        )
        let resolver = CLIMockPathResolver()
        let term = SafeTerminator(
            paths: paths,
            signaler: signaler,
            identityChecker: identity,
            clock: clock,
            currentUID: 501,
            selfPID: 99999
        )
        let runner = ManagedProcessRunner(
            paths: paths,
            spawner: CLIMockSpawner(),
            pathResolver: resolver,
            identityChecker: identity,
            clock: clock
        )
        let lam = LaunchAgentManager(
            paths: paths,
            executor: launchctl,
            pathResolver: resolver,
            terminator: term,
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        return CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: coordinator,
            launchdInspector: inspector,
            terminator: term,
            runner: runner,
            launchAgentManager: lam,
            caddyClient: caddy,
            socketClient: socket,
            pathResolver: resolver,
            clock: clock,
            stdoutHandler: stdoutCapture ?? { _ in }
        )
    }

    private func runCLI(
        _ args: [String],
        stdoutCapture: (@Sendable (String) -> Void)? = nil
    ) async -> CLIExecutionResult {
        let ctx = makeContext(stdoutCapture: stdoutCapture)
        return await CLIApplication.execute(arguments: args) { _ in ctx }
    }

    func testStandaloneCommandsConfigAndDoctor() async {
        let help = await runCLI(["--help"])
        XCTAssertEqual(help.exitCode, 0)
        XCTAssertTrue(help.stdout.contains("loft --skill"))

        let skill = await runCLI(["--skill"])
        XCTAssertEqual(skill.exitCode, 0)
        XCTAssertTrue(skill.stdout.contains("Decision Tree"))

        let schema = await runCLI(["schema", "--target", "config"])
        XCTAssertEqual(schema.exitCode, 0)
        XCTAssertTrue(schema.stdout.contains("LoftConfig"))

        let setRes = await runCLI(["config", "set", "alerts.memoryWarnMB", "2048", "--json"])
        XCTAssertEqual(setRes.exitCode, 0)
        let getRes = await runCLI(["config", "get", "alerts.memoryWarnMB"])
        XCTAssertEqual(getRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "2048")

        let doc = await runCLI(["doctor", "--json"])
        XCTAssertEqual(doc.exitCode, 0)
        XCTAssertTrue(doc.stdout.contains("socketPathValid"))
    }

    func testListInspectAlertsAndCleanOfflineVsByUptime() async {
        let agent = RawProcessInfo(
            pid: 300,
            ppid: 1,
            pgid: 300,
            uid: 501,
            comm: "Antigravity",
            startTimeEpochUs: 100,
            executablePath: "/Applications/Antigravity.app/Contents/MacOS/Antigravity"
        )
        let dev = RawProcessInfo(
            pid: 301,
            ppid: 300,
            pgid: 300,
            uid: 501,
            comm: "bun",
            startTimeEpochUs: (Int64(clock.date.timeIntervalSince1970) - 20_000) * 1_000_000,
            executablePath: "/opt/homebrew/bin/bun",
            arguments: ["bun", "run", "dev"],
            cwd: tmpDir.path,
            footprintBytes: 1_000_000,
            cpuPercent: 0.1,
            listeningSockets: [ListeningSocket(port: 7070, addresses: ["127.0.0.1"])]
        )
        scanner.processes = [agent, dev]
        identity.live[301] = LiveProcessIdentity(
            pid: 301,
            startTimeEpochUs: dev.startTimeEpochUs,
            uid: 501,
            executablePath: "/opt/homebrew/bin/bun"
        )

        _ = await runCLI(["config", "set", "ownership.projectRoots", "[\"/tmp\"]"])
        let lsRes = await runCLI(["ls", "--all", "--json"])
        XCTAssertEqual(lsRes.exitCode, 0)
        XCTAssertTrue(lsRes.stdout.contains("7070"))

        let insp = await runCLI(["inspect", "port:7070", "--json"])
        XCTAssertEqual(insp.exitCode, 0)
        XCTAssertTrue(insp.stdout.contains("Antigravity"))

        let cleanOffline = await runCLI(["clean", "--agent-idle", "4h", "--json"])
        XCTAssertEqual(cleanOffline.exitCode, 2)
        XCTAssertTrue(cleanOffline.stdout.contains("INSUFFICIENT_HISTORY"))

        let cleanDry = await runCLI(["clean", "--agent-idle", "4h", "--by-uptime", "--dry-run", "--json"])
        XCTAssertEqual(cleanDry.exitCode, 0)
        XCTAssertTrue(cleanDry.stdout.contains("301"))
    }

    private func seedRavenRunningScanner() {
        scanner.processes = [RawProcessInfo(
            pid: 6100,
            ppid: 1,
            pgid: 6100,
            uid: 501,
            comm: "bun",
            startTimeEpochUs: 900,
            executablePath: "/opt/homebrew/bin/bun",
            arguments: ["/opt/homebrew/bin/bun", "run", "start"],
            cwd: tmpDir.path,
            footprintBytes: 2048,
            cpuPercent: 0.2,
            listeningSockets: [ListeningSocket(port: 7024, addresses: ["127.0.0.1"])]
        )]
    }

    func testServiceLifecycleStopTimeoutKillAndLogsNDJSON() async throws {
        let addRes = await runCLI([
            "add", "--id", "raven", "--cwd", tmpDir.path, "--port", "7024", "--json", "--", "bun", "run", "start"
        ])
        XCTAssertEqual(addRes.exitCode, 0)

        identity.live[6100] = LiveProcessIdentity(
            pid: 6100,
            startTimeEpochUs: 900,
            uid: 501,
            executablePath: "/opt/homebrew/bin/bun"
        )
        let startRes = await runCLI(["start", "raven", "--json"])
        XCTAssertEqual(startRes.exitCode, 0)

        seedRavenRunningScanner()
        let stopTimeout = await runCLI(["stop", "port:7024", "--timeout", "1", "--json"])
        XCTAssertEqual(stopTimeout.exitCode, 4)
        XCTAssertTrue(stopTimeout.stdout.contains("forceToken"))

        let data = Data(stopTimeout.stdout.utf8)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let token = ((obj?["data"] as? [String: Any])?["forceToken"] as? String) ?? ""
        let idBox = identity
        signaler.onSignal = { sig, pid in if sig == SIGKILL { idBox.live.removeValue(forKey: pid) } }
        let killRes = await runCLI(["kill", "--force-token", token, "--yes", "--json"])
        XCTAssertEqual(killRes.exitCode, 0)

        let ctx = makeContext()
        let logURL = ctx.paths.modeALogURL(for: "raven")
        let logDir = logURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        try Data("hello\n".utf8).write(to: logURL)
        final class OutputBox: @unchecked Sendable { var items: [String] = [] }
        let box = OutputBox()
        let logRes = try await CLIApplication.runLogs(
            id: "raven",
            lines: 10,
            follow: true,
            json: true,
            context: makeContext { box.items.append($0) },
            followIterations: 1
        )
        XCTAssertEqual(logRes.exitCode, 0)
        XCTAssertTrue(box.items.contains { $0.contains("\"event\":\"line\"") && $0.contains("hello") })
        XCTAssertTrue(box.items.contains { $0.contains("\"event\":\"end\"") })
    }
}

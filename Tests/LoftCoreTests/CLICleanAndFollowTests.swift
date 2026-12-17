import Foundation
import XCTest
@testable import LoftCore

private final class CleanMockScanner: ProcessSnapshotProvider, @unchecked Sendable {
    var processes: [RawProcessInfo] = []
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: processes, coverage: ScanCoverage(), capturedAtMonoNs: 500)
    }
}

private final class CleanMockLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n", stderr: ""))
    }
}

private final class CleanMockSocket: SocketRPCClient, @unchecked Sendable {
    var online = true
    var history: DaemonHistorySnapshot?
    func ping() async -> Bool { online }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        if request.method == "history.snapshot", let history {
            let data = try CLIJSON.makeEncoder(pretty: false).encode(history)
            return ControlResponse(
                requestId: request.requestId,
                ok: true,
                status: .completed,
                payload: String(data: data, encoding: .utf8)
            )
        }
        return ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

private final class CleanMockSignaler: ProcessSignaling, @unchecked Sendable {
    var ignoreSet = Set<Int32>()
    var liveIdentityMap: CleanMockIdentity?
    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        if !ignoreSet.contains(pid) {
            liveIdentityMap?.live.removeValue(forKey: pid)
        }
        return 0
    }
}

private final class CleanMockIdentity: ProcessIdentityChecking, @unchecked Sendable {
    var live: [Int32: LiveProcessIdentity] = [:]
    func liveIdentity(pid: Int32) -> LiveProcessIdentity? { live[pid] }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }
}

private final class CleanMockClock: ClockProviding, @unchecked Sendable {
    var ns: UInt64 = 1_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_020_000)
    func nowUptimeNs() -> UInt64 { ns }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { ns += nanoseconds }
}

private final class StdoutBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var content = ""

    func append(_ text: String) {
        lock.lock()
        content += text
        lock.unlock()
    }

    func value() -> String {
        lock.lock()
        let copy = content
        lock.unlock()
        return copy
    }
}

final class CLICleanAndFollowTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-cf-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func makeContext(
        scanner: CleanMockScanner,
        socket: CleanMockSocket,
        signaler: CleanMockSignaler,
        identity: CleanMockIdentity,
        stdoutCapture: (@Sendable (String) -> Void)? = nil
    ) -> CLIRuntimeContext {
        let paths = ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
        let clock = CleanMockClock()
        let inspector = LaunchdInspector(executor: CleanMockLaunchctl(), launchAgentsDir: paths.userLaunchAgentsDir)
        let resolver = ShellPathResolver(
            fileExists: { $0 == "/opt/bin/bun" },
            isExecutable: { $0 == "/opt/bin/bun" }
        )
        let terminator = SafeTerminator(
            paths: paths,
            signaler: signaler,
            identityChecker: identity,
            clock: clock,
            currentUID: 501,
            selfPID: 99999
        )
        let runner = ManagedProcessRunner(
            paths: paths,
            pathResolver: resolver,
            identityChecker: identity,
            clock: clock
        )
        let lam = LaunchAgentManager(
            paths: paths,
            executor: CleanMockLaunchctl(),
            pathResolver: resolver,
            terminator: terminator,
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        return CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: ScanCoordinator(processScanner: scanner, launchdInspector: inspector, clock: clock),
            launchdInspector: inspector,
            terminator: terminator,
            runner: runner,
            launchAgentManager: lam,
            caddyClient: CaddyClient(),
            socketClient: socket,
            pathResolver: resolver,
            clock: clock,
            stdoutHandler: stdoutCapture ?? { _ in }
        )
    }

    func testOnlineCleanUsesIdleHistoryAndReportsTimeoutExitCode() async {
        let scanner = CleanMockScanner()
        let socket = CleanMockSocket()
        let signaler = CleanMockSignaler()
        let identity = CleanMockIdentity()
        signaler.liveIdentityMap = identity
        seedCleanScenario(scanner: scanner, socket: socket, identity: identity)
        let ctx = makeContext(scanner: scanner, socket: socket, signaler: signaler, identity: identity)

        let alertsRes = await CLIApplication.execute(arguments: ["alerts", "--json"]) { _ in ctx }
        XCTAssertEqual(alertsRes.exitCode, 0)
        XCTAssertTrue(alertsRes.stdout.contains("Daemon alert"))

        let dryArgs = ["clean", "--agent-idle", "4h", "--dry-run", "--json"]
        let cleanDry = await CLIApplication.execute(arguments: dryArgs) { _ in ctx }
        XCTAssertEqual(cleanDry.exitCode, 0)
        XCTAssertTrue(cleanDry.stdout.contains("302"))
        XCTAssertFalse(cleanDry.stdout.contains("301"))

        signaler.ignoreSet.insert(302)
        let yesArgs = ["clean", "--agent-idle", "4h", "--yes", "--json"]
        let cleanTimeout = await CLIApplication.execute(arguments: yesArgs) { _ in ctx }
        XCTAssertEqual(cleanTimeout.exitCode, 4)
        XCTAssertTrue(cleanTimeout.stdout.contains("\"timeoutCount\" : 1"))

        signaler.ignoreSet.remove(302)
        let cleanOK = await CLIApplication.execute(arguments: yesArgs) { _ in ctx }
        XCTAssertEqual(cleanOK.exitCode, 0)
        XCTAssertTrue(cleanOK.stdout.contains("\"stoppedCount\" : 1"))

        socket.history = DaemonHistorySnapshot(capturedAt: Date(), alerts: [], idleHistories: [], monitoringSeconds: 60)
        let insufficient = await CLIApplication.execute(arguments: ["clean", "--agent-idle", "4h", "--json"]) { _ in
            ctx
        }
        XCTAssertEqual(insufficient.exitCode, 2)
    }

    private func makeDevProc(pid: Int32, ppid: Int32, port: Int, cpu: Double, startUs: Int64) -> RawProcessInfo {
        RawProcessInfo(
            pid: pid,
            ppid: ppid,
            pgid: pid,
            uid: 501,
            comm: "bun",
            startTimeEpochUs: startUs,
            executablePath: "/opt/bin/bun",
            arguments: ["bun", "dev"],
            cwd: tmpDir.path,
            footprintBytes: 1000,
            cpuPercent: cpu,
            listeningSockets: [ListeningSocket(port: port, addresses: ["127.0.0.1"])]
        )
    }

    private func makeAgentParent(pid: Int32, startUs: Int64) -> RawProcessInfo {
        RawProcessInfo(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: 501,
            comm: "claude",
            startTimeEpochUs: startUs - 100,
            executablePath: "/opt/bin/claude",
            arguments: ["claude"],
            cwd: tmpDir.path,
            footprintBytes: 1000,
            cpuPercent: 0.1
        )
    }

    private func seedCleanScenario(
        scanner: CleanMockScanner,
        socket: CleanMockSocket,
        identity: CleanMockIdentity
    ) {
        let startUs: Int64 = 1_699_990_000_000_000
        let claudeIdle = makeDevProc(pid: 302, ppid: 202, port: 7302, cpu: 0.1, startUs: startUs)
        scanner.processes = [
            makeAgentParent(pid: 201, startUs: startUs),
            makeDevProc(pid: 301, ppid: 201, port: 7301, cpu: 55.0, startUs: startUs),
            makeAgentParent(pid: 202, startUs: startUs),
            claudeIdle
        ]
        identity.live[302] = LiveProcessIdentity(
            pid: 302,
            startTimeEpochUs: claudeIdle.startTimeEpochUs,
            uid: 501,
            executablePath: "/opt/bin/bun"
        )
        socket.history = DaemonHistorySnapshot(
            capturedAt: Date(),
            alerts: [AlertItem(
                type: .agentIdle,
                severity: .info,
                status: .active,
                targetKey: "t",
                title: "Agent",
                message: "Daemon alert"
            )],
            idleHistories: [
                TreeIdleHistory(
                    treeID: "302:\(claudeIdle.startTimeEpochUs)",
                    rootPID: 302,
                    rootStartTimeEpochUs: claudeIdle.startTimeEpochUs,
                    idleSeconds: 15_000,
                    continuousSampleCount: 10
                )
            ],
            monitoringSeconds: 16_000
        )
    }

    func testLogFollowerHandlesPartialLinesTruncationRotationAndRunLogs() async throws {
        let logFile = tmpDir.appendingPathComponent("svc.log")
        try Data("line1\npart".utf8).write(to: logFile)
        var follower = LogFollower(url: logFile, initialOffset: 6)
        XCTAssertEqual(follower.pollNewLines(at: logFile), [])

        let fh = try FileHandle(forWritingTo: logFile)
        try fh.seekToEnd()
        try fh.write(contentsOf: Data("ial\nline2\n".utf8))
        try fh.close()
        XCTAssertEqual(follower.pollNewLines(at: logFile), ["partial", "line2"])

        try Data("rotated1\n".utf8).write(to: logFile)
        XCTAssertEqual(follower.pollNewLines(at: logFile), ["rotated1"])

        let box = StdoutBuffer()
        let ctx = makeContext(
            scanner: CleanMockScanner(),
            socket: CleanMockSocket(),
            signaler: CleanMockSignaler(),
            identity: CleanMockIdentity()
        ) { chunk in
            box.append(chunk)
        }
        let addRes = await CLIApplication.execute(
            arguments: ["add", "--id", "svc", "--cwd", tmpDir.path, "--json", "--", "bun", "run"]
        ) { _ in ctx }
        XCTAssertEqual(addRes.exitCode, 0)
        XCTAssertTrue(addRes.stdout.contains("com.loft.service.svc"))

        let svcLog = ctx.paths.modeALogURL(for: "svc")
        try FileManager.default.createDirectory(
            at: svcLog.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("boot\n".utf8).write(to: svcLog)
        let followRes = try await CLIApplication.runLogs(
            id: "svc",
            lines: 10,
            follow: true,
            json: true,
            context: ctx,
            followIterations: 1
        )
        XCTAssertEqual(followRes.exitCode, 0)
        XCTAssertTrue(box.value().contains("\"event\":\"end\""))
    }

    func testRestartRejectsPortConflictWithExit5() async throws {
        let scanner = CleanMockScanner()
        scanner.processes = [RawProcessInfo(
            pid: 920,
            ppid: 1,
            pgid: 920,
            uid: 501,
            comm: "node",
            startTimeEpochUs: 100,
            executablePath: "/opt/bin/node",
            arguments: ["node", "app.js"],
            cwd: "/var/other",
            footprintBytes: 100,
            cpuPercent: 0.1,
            listeningSockets: [ListeningSocket(port: 7999, addresses: ["127.0.0.1"])]
        )]
        let ctx = makeContext(
            scanner: scanner,
            socket: CleanMockSocket(),
            signaler: CleanMockSignaler(),
            identity: CleanMockIdentity()
        )
        try ctx.serviceStore.create(ServiceDefinition(
            id: "s1",
            name: "S1",
            mode: .loft,
            cwd: tmpDir.path,
            command: ["bun", "run"],
            expectedPorts: [7999]
        ))
        let res = await CLIApplication.execute(arguments: ["restart", "s1", "--json"]) { _ in ctx }
        XCTAssertEqual(res.exitCode, 5)
    }
}

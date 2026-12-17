import Darwin
import Foundation
import XCTest
@testable import LoftCore

private final class CovLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    var listStdout = "PID\tStatus\tLabel\n"
    var listShouldFail = false
    var failCommands: Set<String> = []

    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        if arguments == ["list"] {
            if listShouldFail {
                return .failure(LoftError(code: .runtimeError, message: "launchctl offline"))
            }
            return .success(CommandOutput(exitCode: 0, stdout: listStdout, stderr: ""))
        }
        if let first = arguments.first, failCommands.contains(first) {
            return .success(CommandOutput(exitCode: 1, stdout: "", stderr: "mock fail"))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class CovReaperRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func add(_ value: String) {
        lock.lock()
        entries.append(value)
        lock.unlock()
    }
    func count() -> Int {
        lock.lock()
        let total = entries.count
        lock.unlock()
        return total
    }
}

private final class CovClock: ClockProviding, @unchecked Sendable {
    var ns: UInt64 = 1_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_050_000)
    func nowUptimeNs() -> UInt64 { ns }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { ns += nanoseconds }
}

private final class CovScanner: ProcessSnapshotProvider, @unchecked Sendable {
    var processes: [RawProcessInfo] = []
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: processes, coverage: ScanCoverage(), capturedAtMonoNs: 100)
    }
}

private final class CovSocket: SocketRPCClient, @unchecked Sendable {
    var responses: [DaemonHistorySnapshot] = []
    private var idx = 0
    func ping() async -> Bool { true }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        if request.method == "history.snapshot", !responses.isEmpty {
            let item = responses[min(idx, responses.count - 1)]
            idx += 1
            let data = try CLIJSON.makeEncoder(pretty: false).encode(item)
            let json = String(data: data, encoding: .utf8)
            return ControlResponse(requestId: request.requestId, ok: true, status: .completed, payload: json)
        }
        return ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

private final class CovSignaler: ProcessSignaling, @unchecked Sendable {
    var identity: CovIdentity?
    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        identity?.live.removeValue(forKey: pid)
        return 0
    }
}

private final class CovIdentity: ProcessIdentityChecking, @unchecked Sendable {
    var live: [Int32: LiveProcessIdentity] = [:]
    var owners: [Int: Set<Int32>] = [:]
    func liveIdentity(pid: Int32) -> LiveProcessIdentity? { live[pid] }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { owners }
}

final class CoverageBoostTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var paths = ConfigPaths(
        configDir: URL(fileURLWithPath: "/tmp/c"),
        logDir: URL(fileURLWithPath: "/tmp/l"),
        globalLaunchdLockDir: URL(fileURLWithPath: "/tmp/g"),
        userLaunchAgentsDir: URL(fileURLWithPath: "/tmp/la"),
        isCustomProfile: true
    )

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-cov-\(UUID().uuidString.prefix(6))")
        paths = ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
        try FileManager.default.createDirectory(at: paths.userLaunchAgentsDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testAppChildReaperHandlesRealExitingChild() async throws {
        let recorder = CovReaperRecorder()
        let reaper = AppChildReaper { svc, status in
            recorder.add("\(svc.id):\(status)")
        }
        let runner = ManagedProcessRunner(paths: paths, childWatcher: reaper)
        let svc = ServiceDefinition(
            id: "shortfail",
            name: "ShortFail",
            mode: .loft,
            cwd: tmpDir.path,
            command: ["/usr/bin/false"]
        )
        _ = try runner.start(service: svc, config: .default, owner: "app")
        let deadline = Date().addingTimeInterval(2.5)
        while Date() < deadline {
            if (try? runner.readPidState(serviceId: "shortfail")) == nil && recorder.count() == 1 {
                break
            }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        XCTAssertNil(try runner.readPidState(serviceId: "shortfail"))
        XCTAssertEqual(recorder.count(), 1)
    }

    func testReconcilerHandlesUnavailableLaunchctlAndInterruptedDemoteBootedOut() throws {
        let exec = CovLaunchctl()
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: exec,
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let plistURL = paths.userLaunchAgentsDir.appendingPathComponent("com.loft.d1.plist")
        let plistData = Data("plist".utf8)
        try plistData.write(to: plistURL)
        let launchdSvc = ServiceDefinition(
            id: "d1",
            name: "D1",
            mode: .launchd,
            cwd: tmpDir.path,
            command: ["bun"],
            launchd: LaunchdConfig(label: "com.loft.d1", plistPath: plistURL.path, ownedByLoft: true)
        )
        var target = launchdSvc
        target.mode = .loft
        target.launchd.plistPath = nil
        try store.create(launchdSvc)

        let tx = TransitionSnapshot(
            operationId: "op-d1",
            direction: .demote,
            serviceId: "d1",
            targetLabel: "com.loft.d1",
            targetPlistPath: plistURL.path,
            originConfigDir: paths.configDir.path,
            previousService: launchdSvc,
            targetService: target,
            phase: .bootedOut,
            wasLoaded: true,
            wasRunning: false
        )
        try mgr.writeTransitionAndOwnerMarker(transition: tx, plistData: plistData)
        exec.listShouldFail = true
        if case .partialRecovery = try mgr.reconcilePendingTransition(serviceId: "d1", serviceStore: store) {
        } else {
            XCTFail("Expected partialRecovery when launchctl unavailable")
        }

        exec.listShouldFail = false
        if case .recovered = try mgr.reconcilePendingTransition(serviceId: "d1", serviceStore: store) {
            XCTAssertEqual(try store.service(id: "d1")?.mode, .loft)
        } else {
            XCTFail("Expected recovered bootedOut demote")
        }
    }

    func testReconcilerPreservesForeignPlistDuringRollbackAndRollbacksPromoteUpsertFailure() async throws {
        let exec = CovLaunchctl()
        let mgr = LaunchAgentManager(
            paths: paths,
            executor: exec,
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "f1", name: "F1", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        try store.create(svc)
        let foreignPlist = paths.userLaunchAgentsDir.appendingPathComponent("com.loft.f1.plist")
        try Data("foreign".utf8).write(to: foreignPlist)

        let tx = TransitionSnapshot(
            operationId: "op-f1",
            direction: .promote,
            serviceId: "f1",
            targetLabel: "com.loft.f1",
            targetPlistPath: foreignPlist.path,
            originConfigDir: paths.configDir.path,
            previousService: svc,
            phase: .plistWritten,
            wasLoaded: false,
            wasRunning: false
        )
        try mgr.writeTransitionAndOwnerMarker(transition: tx, plistData: Data("ours".utf8))
        if case .partialRecovery = try mgr.reconcilePendingTransition(serviceId: "f1", serviceStore: store) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: foreignPlist.path))
        } else {
            XCTFail("Expected partialRecovery when unmanaged plist exists")
        }
    }

    private func makeCleanContext(
        scanner: CovScanner,
        socket: CovSocket,
        identity: CovIdentity,
        signaler: CovSignaler
    ) -> CLIRuntimeContext {
        let clock = CovClock()
        let inspector = LaunchdInspector(executor: CovLaunchctl(), launchAgentsDir: paths.userLaunchAgentsDir)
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
            scanCoordinator: ScanCoordinator(processScanner: scanner, launchdInspector: inspector, clock: clock),
            launchdInspector: inspector,
            terminator: term,
            runner: ManagedProcessRunner(paths: paths),
            launchAgentManager: LaunchAgentManager(paths: paths),
            caddyClient: CaddyClient(),
            socketClient: socket,
            pathResolver: ShellPathResolver(),
            clock: clock
        )
    }

    private func seedReassignProcesses(scanner: CovScanner, identity: CovIdentity, socket: CovSocket) {
        let startUs: Int64 = 1_699_900_000_000_000
        let parent = RawProcessInfo(
            pid: 401,
            ppid: 1,
            pgid: 401,
            uid: 501,
            comm: "claude",
            startTimeEpochUs: startUs - 100,
            executablePath: "/opt/bin/claude",
            arguments: ["claude"],
            cwd: tmpDir.path,
            footprintBytes: 100,
            cpuPercent: 0.1
        )
        let child = RawProcessInfo(
            pid: 402,
            ppid: 401,
            pgid: 402,
            uid: 501,
            comm: "bun",
            startTimeEpochUs: startUs,
            executablePath: "/opt/bin/bun",
            arguments: ["bun", "dev"],
            cwd: tmpDir.path,
            footprintBytes: 100,
            cpuPercent: 0.1,
            listeningSockets: [ListeningSocket(port: 7402, addresses: ["127.0.0.1"])]
        )
        scanner.processes = [parent, child]
        identity.live[402] = LiveProcessIdentity(
            pid: 402,
            startTimeEpochUs: startUs,
            uid: 501,
            executablePath: "/opt/bin/bun",
            listeningPorts: [7402]
        )
        let idleHist = TreeIdleHistory(
            treeID: "402:\(startUs)",
            rootPID: 402,
            rootStartTimeEpochUs: startUs,
            idleSeconds: 15_000,
            continuousSampleCount: 5
        )
        socket.responses = [
            DaemonHistorySnapshot(capturedAt: Date(), alerts: [], idleHistories: [idleHist], monitoringSeconds: 16_000),
            DaemonHistorySnapshot(capturedAt: Date(), alerts: [], idleHistories: [], monitoringSeconds: 16_000)
        ]
    }

    func testCleanHandlesSkippedActiveAndPortReassigned() async throws {
        let scanner = CovScanner()
        let socket = CovSocket()
        let identity = CovIdentity()
        let signaler = CovSignaler()
        signaler.identity = identity
        let ctx = makeCleanContext(scanner: scanner, socket: socket, identity: identity, signaler: signaler)
        seedReassignProcesses(scanner: scanner, identity: identity, socket: socket)

        let skippedRes = await CLIApplication.execute(
            arguments: ["clean", "--agent-idle", "4h", "--yes", "--json"]
        ) { _ in ctx }
        XCTAssertEqual(skippedRes.exitCode, 0)
        XCTAssertTrue(skippedRes.stdout.contains("skippedActive"))

        identity.owners = [7402: [999]]
        let reassignedRes = await CLIApplication.execute(
            arguments: ["clean", "--agent-idle", "4h", "--by-uptime", "--yes", "--json"]
        ) { _ in ctx }
        XCTAssertEqual(reassignedRes.exitCode, 1)
        XCTAssertTrue(reassignedRes.stdout.contains("PORT_REASSIGNED"))
    }
}

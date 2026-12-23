import Foundation
import XCTest
@testable import LoftCore

private final class StubLaunchctlExecutor: LaunchctlExecuting, @unchecked Sendable {
    var responses: [[String]: Result<CommandOutput, LoftError>] = [:]
    var recordedArgs: [[String]] = []

    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        recordedArgs.append(arguments)
        if let hit = responses[arguments] {
            return hit
        }
        return .success(CommandOutput(exitCode: 1, stdout: "", stderr: "missing stub"))
    }
}

private final class StubProcessProvider: ProcessSnapshotProvider, @unchecked Sendable {
    var result = ProcessScanResult(processes: [], coverage: ScanCoverage(), capturedAtMonoNs: 100)

    func scan(
        includeDetailsForNonListeners: Set<Int32>,
        boundaryHints: ProcessBoundaryHints
    ) -> ProcessScanResult {
        result
    }
}

private final class StubClock: ClockProviding, @unchecked Sendable {
    var uptimeNs: UInt64 = 1_000_000_000
    var date = Date(timeIntervalSince1970: 1_700_000_000)

    func nowUptimeNs() -> UInt64 { uptimeNs }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws {}
}

private final class StubCaddy: CaddyTransport, @unchecked Sendable {
    var callCount = 0
    var payload = "{}"

    func get(url: URL, timeoutSec: TimeInterval) async throws -> Data {
        callCount += 1
        return Data(payload.utf8)
    }
}

final class ScanCoordinatorTests: XCTestCase {
    func testLaunchdInspectorRefreshAndUnavailableFallback() throws {
        let dir = URL(fileURLWithPath: "/tmp/loft-la-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>Label</key><string>ai.hexly.demo</string>
            <key>ProgramArguments</key><array><string>/usr/bin/bun</string><string>run</string></array>
            <key>WorkingDirectory</key><string>/ws/demo</string>
            <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
            <key>RunAtLoad</key><true/>
        </dict></plist>
        """
        try Data(plist.utf8).write(to: dir.appendingPathComponent("ai.hexly.demo.plist"))

        let exec = StubLaunchctlExecutor()
        exec.responses[["list"]] = .success(CommandOutput(
            exitCode: 0,
            stdout: "PID\tStatus\tLabel\n4321\t0\tai.hexly.demo\n"
                + "555\t0\tapplication.com.apple.Safari\n666\t0\tcom.apple.Finder\n",
            stderr: ""
        ))
        exec.responses[["print", "gui/501/ai.hexly.demo"]] = .success(CommandOutput(
            exitCode: 0,
            stdout: "\tproperties = keepalive | runatload\n",
            stderr: ""
        ))

        let inspector = LaunchdInspector(executor: exec, launchAgentsDir: dir, uid: 501)
        let snap = inspector.refresh(queryPrintForRunning: true)
        XCTAssertEqual(snap.availability, .available)
        XCTAssertEqual(snap.jobsByPID[4321]?.label, "ai.hexly.demo")
        XCTAssertEqual(snap.jobsByPID[4321]?.hasKeepAlive, true)
        XCTAssertEqual(snap.jobsByPID[555]?.isApplicationGUI, true)
        XCTAssertEqual(snap.jobsByPID[666]?.label, "com.apple.Finder")
        XCTAssertFalse(exec.recordedArgs.contains(["print", "gui/501/application.com.apple.Safari"]))
        XCTAssertFalse(exec.recordedArgs.contains(["print", "gui/501/com.apple.Finder"]))

        exec.responses[["list"]] = .failure(LoftError(code: .runtimeError, message: "launchctl fail"))
        let fallback = inspector.refresh(queryPrintForRunning: false)
        XCTAssertEqual(fallback.availability, .unavailable)
        XCTAssertEqual(fallback.jobsByLabel["ai.hexly.demo"]?.workingDirectory, "/ws/demo")
    }

    func testScanCoordinatorCachingCaddyDiscoveryAndColdEval() async {
        let exec = StubLaunchctlExecutor()
        exec.responses[["list"]] = .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n", stderr: ""))
        let inspector = LaunchdInspector(executor: exec, launchAgentsDir: URL(fileURLWithPath: "/tmp/no-la"), uid: 501)
        let scanner = StubProcessProvider()
        let caddyTransport = StubCaddy()
        let clock = StubClock()

        let caddyProc = RawProcessInfo(
            pid: 90,
            ppid: 1,
            pgid: 90,
            uid: 501,
            comm: "caddy",
            startTimeEpochUs: 100,
            executablePath: "/opt/homebrew/bin/caddy",
            arguments: ["caddy", "run"],
            cwd: "/etc/caddy",
            footprintBytes: 20_000_000,
            cpuPercent: 0.2,
            listeningSockets: [
                ListeningSocket(port: 443, addresses: ["0.0.0.0"], isIPv4: true, isIPv6: false),
                ListeningSocket(port: 2019, addresses: ["127.0.0.1"], isIPv4: true, isIPv6: false)
            ]
        )
        scanner.result = ProcessScanResult(processes: [caddyProc], coverage: ScanCoverage(), capturedAtMonoNs: 200)
        let coordinator = ScanCoordinator(
            processScanner: scanner,
            launchdInspector: inspector,
            caddyClient: CaddyClient(transport: caddyTransport),
            clock: clock
        )

        var config = LoftConfig.default
        config.caddy.routeRefreshSec = 10
        let first = await coordinator.runOnce(config: config, services: [], pidStates: [:])
        XCTAssertEqual(first?.generation, 1)
        XCTAssertTrue(first?.caddyStatus.listening443 == true)
        XCTAssertEqual(caddyTransport.callCount, 1)

        clock.uptimeNs = 3_000_000_000
        let second = await coordinator.runOnce(
            config: config,
            services: [],
            pidStates: [:],
            options: ScanRunOptions(isOnlineDaemon: false)
        )
        XCTAssertEqual(second?.generation, 2)
        XCTAssertEqual(caddyTransport.callCount, 1)

        clock.uptimeNs = 20_000_000_000
        let third = await coordinator.runOnce(config: config, services: [], pidStates: [:])
        XCTAssertEqual(third?.generation, 3)
        XCTAssertEqual(caddyTransport.callCount, 2)
    }

    func testCaddyDisabledAndInvalidURLBranches() async {
        let client = CaddyClient(transport: StubCaddy())
        var disabledCfg = CaddyConfig.default
        disabledCfg.enabled = false
        let disabledStatus = await client.fetchStatus(config: disabledCfg, caddyListeningPorts: [443])
        XCTAssertFalse(disabledStatus.enabled)
        XCTAssertFalse(disabledStatus.reachable)

        var badCfg = CaddyConfig.default
        badCfg.adminURL = ""
        let badStatus = await client.fetchStatus(config: badCfg, caddyListeningPorts: [])
        XCTAssertTrue(badStatus.enabled)
        XCTAssertFalse(badStatus.reachable)
    }
}

import Foundation
import XCTest
@testable import LoftCore

private final class HardeningLaunchctlStub: LaunchctlExecuting, @unchecked Sendable {
    private let lock = NSLock()
    var responses: [[String]: Result<CommandOutput, LoftError>] = [:]
    var recordedArgs: [[String]] = []

    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        lock.lock()
        recordedArgs.append(arguments)
        let res = responses[arguments]
        lock.unlock()
        return res ?? .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class HardeningProcessStub: ProcessSnapshotProvider, @unchecked Sendable {
    var processes: [RawProcessInfo] = []

    func scan(
        includeDetailsForNonListeners: Set<Int32>,
        boundaryHints: ProcessBoundaryHints
    ) -> ProcessScanResult {
        ProcessScanResult(processes: processes, coverage: ScanCoverage(), capturedAtMonoNs: 100)
    }
}

private final class HardeningClock: ClockProviding, @unchecked Sendable {
    var nowNs: UInt64 = 100_000_000_000
    var date = Date(timeIntervalSince1970: 1_750_000_000)

    func nowUptimeNs() -> UInt64 { nowNs }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { nowNs += nanoseconds }
}

private final class SequencedCaddyTransport: CaddyTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var callIndex = 0
    private var gate: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?
    var payloads: [String] = []

    func get(url: URL, timeoutSec: TimeInterval) async throws -> Data {
        let idx = lock.withLock { () -> Int in
            defer { callIndex += 1 }
            return callIndex
        }
        if idx == 1 {
            await withCheckedContinuation { cont in
                lock.withLock {
                    gate = cont
                    started?.resume()
                    started = nil
                }
            }
        }
        let body = lock.withLock { idx < payloads.count ? payloads[idx] : "{}" }
        return Data(body.utf8)
    }

    func waitForSecondCall() async {
        await withCheckedContinuation { cont in
            lock.withLock {
                if gate != nil { cont.resume() } else { started = cont }
            }
        }
    }

    func releaseBlockedCall() {
        let cont: CheckedContinuation<Void, Never>? = lock.withLock {
            defer { gate = nil }
            return gate
        }
        cont?.resume()
    }
}

final class LaunchdCoordinatorHardeningTests: XCTestCase {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/loft-\(prefix)-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func renderPlist(label: String, cwd: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
            <key>Label</key><string>\(label)</string>
            <key>WorkingDirectory</key><string>\(cwd)</string>
        </dict></plist>
        """.utf8)
    }

    private func overwriteInPlace(_ url: URL, data: Data) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: data)
        try handle.close()
    }

    private func caddyPayload(host: String, port: Int) -> String {
        #"{"srv0":{"listen":[":443"],"routes":[{"match":[{"host":["\#(host)"]}],"#
            + #""handle":[{"handler":"reverse_proxy","upstreams":[{"dial":"127.0.0.1:\#(port)"}]}]}]}}"#
    }

    func testUnloadedSystemLaunchdLabelsPreserveLoadedStateAndConflicts() throws {
        let dir = try makeTempDir("sysld")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let laDir = paths.userLaunchAgentsDir
        try FileManager.default.createDirectory(at: laDir, withIntermediateDirectories: true)

        let exec = HardeningLaunchctlStub()
        exec.responses[["list"]] = .success(CommandOutput(
            exitCode: 0,
            stdout: "PID\tStatus\tLabel\n-\t0\tcom.apple.syshelper\n444\t0\tcom.apple.running\n",
            stderr: ""
        ))
        let snap = LaunchdInspector(executor: exec, launchAgentsDir: laDir, uid: 501)
            .refresh(queryPrintForRunning: false)

        XCTAssertTrue(snap.isLoaded(label: "com.apple.syshelper"))
        XCTAssertTrue(snap.hasKnownLabel("com.apple.syshelper"))
        XCTAssertNil(snap.jobsByLabel["com.apple.syshelper"])
        XCTAssertEqual(snap.jobsByPID[444]?.label, "com.apple.running")

        let manager = LaunchAgentManager(paths: paths, executor: exec, uid: 501, allowCustomProfileLaunchd: true)
        let svc = ServiceDefinition(
            id: "syshelper",
            name: "syshelper",
            mode: .launchd,
            cwd: dir.path,
            command: ["/bin/sleep", "1"],
            launchd: LaunchdConfig(label: "com.apple.syshelper", plistPath: "\(laDir.path)/sys.plist")
        )
        try manager.stop(service: svc, snapshot: snap)
        XCTAssertTrue(exec.recordedArgs.contains(["bootout", "gui/501/com.apple.syshelper"]))
        exec.recordedArgs.removeAll()
        try manager.start(service: svc, snapshot: snap)
        XCTAssertTrue(exec.recordedArgs.contains(["kickstart", "gui/501/com.apple.syshelper"]))
        XCTAssertFalse(exec.recordedArgs.contains { $0.first == "bootstrap" })

        let plistURL = laDir.appendingPathComponent("com.apple.syshelper.plist")
        XCTAssertThrowsError(
            try manager.validatePromoteCollisions(label: "com.apple.syshelper", plistURL: plistURL, snapshot: snap)
        ) { err in
            XCTAssertEqual((err as? LoftError)?.code, .labelConflict)
        }
    }

    func testLaunchdPerFilePlistCacheInPlaceSymlinkAndConcurrentPrint() throws {
        let dir = try makeTempDir("plist")
        defer { try? FileManager.default.removeItem(at: dir) }
        let laDir = dir.appendingPathComponent("LaunchAgents")
        let targetDir = dir.appendingPathComponent("targets")
        try FileManager.default.createDirectory(at: laDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let inPlaceURL = laDir.appendingPathComponent("com.test.inplace.plist")
        try renderPlist(label: "com.test.inplace", cwd: "/tmp/v1").write(to: inPlaceURL)
        let symTarget = targetDir.appendingPathComponent("sym.plist")
        try renderPlist(label: "com.test.sym", cwd: "/tmp/sym-v1").write(to: symTarget)
        try FileManager.default.createSymbolicLink(
            at: laDir.appendingPathComponent("com.test.sym.plist"),
            withDestinationURL: symTarget
        )
        let corruptURL = laDir.appendingPathComponent("com.test.corrupt.plist")
        try Data("not-a-plist".utf8).write(to: corruptURL)

        let exec = HardeningLaunchctlStub()
        exec.responses[["list"]] = .success(
            CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n801\t0\tcom.test.p1\n802\t0\tcom.test.p2\n")
        )
        exec.responses[["print", "gui/501/com.test.p1"]] = .success(
            CommandOutput(exitCode: 0, stdout: "\tproperties = keepalive\n")
        )
        exec.responses[["print", "gui/501/com.test.p2"]] = .success(
            CommandOutput(exitCode: 0, stdout: "\tproperties = runatload\n")
        )

        let inspector = LaunchdInspector(executor: exec, launchAgentsDir: laDir, uid: 501)
        let first = inspector.refresh(queryPrintForRunning: true)
        XCTAssertEqual(first.jobsByLabel["com.test.inplace"]?.workingDirectory, "/tmp/v1")
        XCTAssertEqual(first.jobsByPID[801]?.hasKeepAlive, true)
        XCTAssertEqual(first.jobsByPID[802]?.hasRunAtLoad, true)

        try overwriteInPlace(inPlaceURL, data: renderPlist(label: "com.test.inplace", cwd: "/tmp/v2-longer"))
        try overwriteInPlace(symTarget, data: renderPlist(label: "com.test.sym", cwd: "/tmp/sym-v2-longer"))
        try overwriteInPlace(corruptURL, data: renderPlist(label: "com.test.corrupt", cwd: "/tmp/repaired"))

        let second = inspector.refresh(queryPrintForRunning: true)
        XCTAssertEqual(second.jobsByLabel["com.test.inplace"]?.workingDirectory, "/tmp/v2-longer")
        XCTAssertEqual(second.jobsByLabel["com.test.sym"]?.workingDirectory, "/tmp/sym-v2-longer")
        XCTAssertEqual(second.jobsByLabel["com.test.corrupt"]?.workingDirectory, "/tmp/repaired")
        XCTAssertEqual(exec.recordedArgs.filter { $0.first == "print" }.count, 2)
    }

    func testScanCoordinatorSystemToggleAndCaddyMatcher() async {
        XCTAssertTrue(CaddyProcessMatcher.isCaddy(executablePath: "/opt/homebrew/bin/caddy", comm: "wrapper"))
        XCTAssertFalse(CaddyProcessMatcher.isCaddy(executablePath: "/opt/bin/other", comm: "caddy"))
        XCTAssertTrue(CaddyProcessMatcher.isCaddy(executablePath: nil, comm: "Caddy"))

        let exec = HardeningLaunchctlStub()
        exec.responses[["list"]] = .success(
            CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n301\t0\tcom.apple.idle-daemon\n")
        )
        let inspector = LaunchdInspector(executor: exec, launchAgentsDir: URL(fileURLWithPath: "/tmp/no-la"), uid: 501)
        let scanner = HardeningProcessStub()
        scanner.processes = [
            RawProcessInfo(
                pid: 301,
                ppid: 1,
                pgid: 301,
                uid: 501,
                comm: "idle-daemon",
                startTimeEpochUs: 100,
                executablePath: "/usr/libexec/idle-daemon"
            ),
            RawProcessInfo(
                pid: 302,
                ppid: 1,
                pgid: 302,
                uid: 501,
                comm: "wrapper",
                startTimeEpochUs: 100,
                executablePath: "/opt/homebrew/bin/caddy",
                listeningSockets: [ListeningSocket(port: 443, addresses: ["*"])]
            )
        ]
        XCTAssertEqual(scanner.scanCaddyListeningPorts(), [443])

        let coord = ScanCoordinator(processScanner: scanner, launchdInspector: inspector, clock: HardeningClock())
        let hidden = await coord.runOnce(
            config: .default,
            services: [],
            pidStates: [:],
            options: ScanRunOptions(includeSystemLaunchd: false)
        )
        XCTAssertFalse(hidden?.groups.contains { $0.projectKey == "launchd:com.apple.idle-daemon" } ?? true)
        let shown = await coord.runOnce(
            config: .default,
            services: [],
            pidStates: [:],
            options: ScanRunOptions(includeSystemLaunchd: true)
        )
        XCTAssertTrue(shown?.groups.contains { $0.projectKey == "launchd:com.apple.idle-daemon" } ?? false)
    }

    func testStaleBackgroundCaddyRefreshCannotOverwriteForcedRefresh() async {
        let exec = HardeningLaunchctlStub()
        exec.responses[["list"]] = .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n"))
        let inspector = LaunchdInspector(executor: exec, launchAgentsDir: URL(fileURLWithPath: "/tmp/no-la"), uid: 501)
        let transport = SequencedCaddyTransport()
        transport.payloads = [
            caddyPayload(host: "v1.dev.hexly.ai", port: 7001),
            caddyPayload(host: "stale-bg.dev.hexly.ai", port: 7002),
            caddyPayload(host: "fresh-forced.dev.hexly.ai", port: 7003)
        ]
        let clock = HardeningClock()
        let coord = ScanCoordinator(
            processScanner: HardeningProcessStub(),
            launchdInspector: inspector,
            caddyClient: CaddyClient(transport: transport),
            clock: clock
        )

        let initSnap = await coord.runOnce(config: .default, services: [], pidStates: [:])
        XCTAssertEqual(initSnap?.caddyStatus.routes.first?.host, "v1.dev.hexly.ai")

        clock.nowNs += 60_000_000_000
        _ = await coord.runOnce(
            config: .default,
            services: [],
            pidStates: [:],
            options: ScanRunOptions(awaitExternalRefresh: false)
        )
        await transport.waitForSecondCall()

        let forced = await coord.runOnce(
            config: .default,
            services: [],
            pidStates: [:],
            options: ScanRunOptions(forceRefreshCaddy: true, waitIfInFlight: true, awaitExternalRefresh: true)
        )
        XCTAssertEqual(forced?.caddyStatus.routes.first?.host, "fresh-forced.dev.hexly.ai")

        transport.releaseBlockedCall()
        try? await Task.sleep(nanoseconds: 50_000_000)
        let finalSnap = await coord.runOncePaired(
            config: .default,
            services: [],
            pidStates: [:],
            options: ScanRunOptions(awaitExternalRefresh: false)
        )
        XCTAssertEqual(finalSnap?.snapshot.caddyStatus.routes.first?.host, "fresh-forced.dev.hexly.ai")
        XCTAssertEqual(finalSnap?.launchdSnapshot.availability, .available)
    }

    func testLiveLaunchdVerificationUnderLockCatchesConcurrentBootstrapAndBootout() throws {
        let dir = try makeTempDir("ldrace")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let laDir = paths.userLaunchAgentsDir
        try FileManager.default.createDirectory(at: laDir, withIntermediateDirectories: true)
        let plistPath = laDir.appendingPathComponent("com.test.race.plist").path
        try renderPlist(label: "com.test.race", cwd: dir.path).write(to: URL(fileURLWithPath: plistPath))

        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(
            id: "race",
            name: "race",
            mode: .launchd,
            cwd: dir.path,
            command: ["/bin/sleep", "1"],
            launchd: LaunchdConfig(label: "com.test.race", plistPath: plistPath, ownedByLoft: true)
        )
        try store.create(svc)

        let exec = HardeningLaunchctlStub()
        let manager = LaunchAgentManager(paths: paths, executor: exec, uid: 501, allowCustomProfileLaunchd: true)
        let staleUnloaded = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        let liveLoadedJob = LaunchdJobInfo(label: "com.test.race", pid: 901, isLoaded: true, plistPath: plistPath)
        let liveLoaded = LaunchdSnapshot(
            availability: .available,
            jobsByPID: [901: liveLoadedJob],
            jobsByLabel: ["com.test.race": liveLoadedJob]
        )

        // Concurrent bootstrap happened after scan: stop & demote must still bootout
        try manager.stop(service: svc, snapshot: staleUnloaded) { liveLoaded }
        XCTAssertTrue(exec.recordedArgs.contains(["bootout", "gui/501/com.test.race"]))

        exec.recordedArgs.removeAll()
        _ = try manager.demote(
            service: svc,
            deletePlist: false,
            launchdSnapshot: staleUnloaded,
            serviceStore: store
        ) { liveLoaded }
        XCTAssertTrue(exec.recordedArgs.contains(["bootout", "gui/501/com.test.race"]))

        // Concurrent bootout happened after scan: start must bootstrap instead of skipping
        exec.recordedArgs.removeAll()
        try manager.start(service: svc, snapshot: liveLoaded) { staleUnloaded }
        XCTAssertTrue(exec.recordedArgs.contains(["bootstrap", "gui/501", plistPath]))
    }
}

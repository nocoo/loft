import Darwin
import Foundation
import XCTest
@testable import LoftCore

private final class MockLaunchctlExec: LaunchctlExecuting, @unchecked Sendable {
    var calls: [[String]] = []
    var failCommands: Set<String> = []
    var runningAfterBootstrap = true

    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        calls.append(arguments)
        if let first = arguments.first, failCommands.contains(first) {
            return .success(CommandOutput(exitCode: 1, stdout: "", stderr: "mock error"))
        }
        if arguments == ["list"] {
            let pidCol = runningAfterBootstrap ? "777" : "-"
            let row = "\(pidCol)\t0\tcom.loft.demo\n"
            return .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n\(row)", stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class MockPathResolver: ShellPathResolving, @unchecked Sendable {
    func effectivePath(override: String?) -> String { "/opt/homebrew/bin:/usr/bin" }
    func resolveExecutable(_ command: String, path: String, cwd: String?) -> String? { "/opt/homebrew/bin/bun" }
}

final class LaunchAgentTransitionTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var paths = ConfigPaths(
        configDir: URL(fileURLWithPath: "/tmp"),
        logDir: URL(fileURLWithPath: "/tmp/logs"),
        globalLaunchdLockDir: URL(fileURLWithPath: "/tmp/gl"),
        userLaunchAgentsDir: URL(fileURLWithPath: "/tmp/la"),
        isCustomProfile: true
    )

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-la-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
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

    func testLaunchctlLifecycleStartStopRestartAndErrors() throws {
        let exec = MockLaunchctlExec()
        let manager = LaunchAgentManager(
            paths: paths,
            executor: exec,
            pathResolver: MockPathResolver(),
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let launchdCfg = LaunchdConfig(label: "com.loft.demo", plistPath: "/tmp/d.plist", runAtLoad: false)
        let svc = ServiceDefinition(
            id: "demo",
            name: "Demo",
            mode: .launchd,
            cwd: tmpDir.path,
            command: ["bun", "run", "start"],
            launchd: launchdCfg
        )
        let unloaded = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        try manager.start(service: svc, snapshot: unloaded)
        XCTAssertTrue(exec.calls.contains(["bootstrap", "gui/501", "/tmp/d.plist"]))
        XCTAssertTrue(exec.calls.contains(["kickstart", "gui/501/com.loft.demo"]))

        let job = LaunchdJobInfo(label: "com.loft.demo", pid: 777, isLoaded: true, plistPath: "/tmp/d.plist")
        let loaded = LaunchdSnapshot(
            availability: .available,
            jobsByPID: [777: job],
            jobsByLabel: ["com.loft.demo": job]
        )
        try manager.restart(service: svc, snapshot: loaded)
        XCTAssertTrue(exec.calls.contains(["kickstart", "-k", "gui/501/com.loft.demo"]))
        try manager.stop(service: svc, snapshot: loaded)
        XCTAssertTrue(exec.calls.contains(["bootout", "gui/501/com.loft.demo"]))

        exec.failCommands.insert("kickstart")
        XCTAssertThrowsError(try manager.restart(service: svc, snapshot: loaded))
    }

    private func makeManager(exec: MockLaunchctlExec = MockLaunchctlExec()) -> LaunchAgentManager {
        LaunchAgentManager(
            paths: paths,
            executor: exec,
            pathResolver: MockPathResolver(),
            uid: 501,
            allowCustomProfileLaunchd: true
        )
    }

    func testPromoteValidationsNoStartAndCollision() async throws {
        let manager = makeManager()
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(
            id: "demo",
            name: "Demo",
            mode: .loft,
            cwd: tmpDir.path,
            command: ["bun", "run", "start"],
            launchd: LaunchdConfig(label: "com.loft.demo", keepAlive: true, runAtLoad: false)
        )
        let stopped = ServiceStateReport(service: svc, state: .stopped)
        let empty = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        let noStartReq = PromoteRequest(
            service: svc,
            options: PromoteOptions(noStart: true),
            config: .default,
            stateReport: stopped,
            launchdSnapshot: empty
        )
        do {
            _ = try await manager.promote(request: noStartReq, serviceStore: store)
            XCTFail("Expected keepAlive + noStart rejection")
        } catch let err as LoftError { XCTAssertEqual(err.exitCode, 2) }

        let conflictSnap = LaunchdSnapshot(
            availability: .available,
            jobsByPID: [:],
            jobsByLabel: ["com.loft.demo": LaunchdJobInfo(label: "com.loft.demo")]
        )
        let conflictReq = PromoteRequest(
            service: svc,
            options: PromoteOptions(noStart: false),
            config: .default,
            stateReport: stopped,
            launchdSnapshot: conflictSnap
        )
        do {
            _ = try await manager.promote(request: conflictReq, serviceStore: store)
            XCTFail("Expected label conflict")
        } catch let err as LoftError { XCTAssertEqual(err.code, .labelConflict) }
    }

    func testPromoteExternalTakeoverAndDemoteExternal() async throws {
        let manager = makeManager()
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "demo", name: "Demo", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        let extReq = PromoteRequest(
            service: svc,
            options: PromoteOptions(takeover: false),
            config: .default,
            stateReport: ServiceStateReport(service: svc, state: .runningExternal),
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        )
        do {
            _ = try await manager.promote(request: extReq, serviceStore: store)
            XCTFail("Expected takeover requirement")
        } catch let err as LoftError { XCTAssertEqual(err.exitCode, 2) }

        let plistURL = paths.userLaunchAgentsDir.appendingPathComponent("com.ext.demo.plist")
        try Data("plist".utf8).write(to: plistURL)
        let extSvc = ServiceDefinition(
            id: "ext",
            name: "Ext",
            mode: .launchd,
            cwd: tmpDir.path,
            command: ["bun"],
            launchd: LaunchdConfig(label: "com.ext.demo", plistPath: plistURL.path, ownedByLoft: false)
        )
        let job = LaunchdJobInfo(label: "com.ext.demo", pid: 901, isLoaded: true, plistPath: plistURL.path)
        let snap = LaunchdSnapshot(availability: .available, jobsByPID: [901: job], jobsByLabel: ["com.ext.demo": job])
        let out = try manager.demote(service: extSvc, deletePlist: true, launchdSnapshot: snap, serviceStore: store)
        XCTAssertFalse(out.deletedPlist)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistURL.path))
    }

    func testReconcileInterruptedDemote() throws {
        let manager = makeManager()
        let store = ServiceStore(paths: paths)
        let ownPlist = paths.userLaunchAgentsDir.appendingPathComponent("com.loft.own.plist")
        try Data("own".utf8).write(to: ownPlist)
        var ownSvc = ServiceDefinition(id: "own", name: "Own", mode: .loft, cwd: tmpDir.path, command: ["bun"])
        try store.upsert(ownSvc)
        ownSvc.mode = .launchd
        ownSvc.launchd = LaunchdConfig(label: "com.loft.own", plistPath: ownPlist.path, ownedByLoft: true)
        let tx = TransitionSnapshot(
            operationId: "op-demote",
            direction: .demote,
            serviceId: "own",
            targetLabel: "com.loft.own",
            targetPlistPath: ownPlist.path,
            originConfigDir: paths.configDir.path,
            previousService: ownSvc,
            wasLoaded: true,
            wasRunning: false
        )
        try AtomicFileWriter.write(try JSONEncoder().encode(tx), to: paths.transitionURL(for: "own"))
        if case .recovered = try manager.reconcilePendingTransition(serviceId: "own", serviceStore: store) {
            XCTAssertFalse(FileManager.default.fileExists(atPath: ownPlist.path))
        } else {
            XCTFail("Expected recovered")
        }
    }

    func testLogRotationSparseAndLaunchdServiceMatcherStates() throws {
        let logURL = paths.modeALogURL(for: "big")
        let logDir = logURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        XCTAssertEqual(Darwin.truncate(logURL.path, 11_000_000), 0)
        let runner = ManagedProcessRunner(paths: paths)
        try runner.rotateStoppedLogIfNeeded(at: logURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: logURL.appendingPathExtension("1").path))

        let def = ServiceDefinition(
            id: "ld",
            name: "LD",
            mode: .launchd,
            cwd: tmpDir.path,
            command: ["bun"],
            expectedPorts: [8088],
            launchd: LaunchdConfig(label: "com.ld", plistPath: "/tmp/a.plist")
        )
        let mismatchJob = LaunchdJobInfo(label: "com.ld", pid: 10, isLoaded: true, plistPath: "/tmp/b.plist")
        let mismatchSnap = LaunchdSnapshot(
            availability: .available,
            jobsByPID: [10: mismatchJob],
            jobsByLabel: ["com.ld": mismatchJob]
        )
        let report = ServiceMatcher.evaluateState(
            service: def,
            groups: [],
            pidState: nil,
            launchdSnapshot: mismatchSnap,
            resolvedExecutable: nil
        )
        XCTAssertEqual(report.state, .ambiguous)

        _ = SystemShellExecutor().runLoginShellPath(shell: "/bin/sh", timeoutSec: 1.0)
        let emptyFallback = ShellPathResolver(
            executor: ShellPathResolverStubNil(),
            environment: ["PATH": "/bin"],
            homeDirectory: "/Users/t"
        ).effectivePath(override: nil)
        XCTAssertTrue(emptyFallback.contains("/opt/homebrew/bin"))
    }

    func testPosixSpawnerTrueAndBoundedLogTailTruncation() throws {
        let outLog = tmpDir.appendingPathComponent("spawn.log")
        let req = SpawnRequest(
            executablePath: "/usr/bin/true",
            arguments: ["/usr/bin/true"],
            cwd: tmpDir.path,
            environment: ["PATH": "/usr/bin:/bin"],
            logPath: outLog.path
        )
        let pid = try PosixProcessSpawner().spawn(request: req)
        XCTAssertGreaterThan(pid, 0)
        var status: Int32 = 0
        _ = waitpid(pid, &status, 0)

        let payload = (1...20).map { "entry-\($0)-padding-text-for-byte-cap" }.joined(separator: "\n") + "\n"
        try Data(payload.utf8).write(to: outLog)
        let tail = try ManagedProcessRunner.readLogTail(logURL: outLog, maxLines: 50, maxBytes: 120)
        XCTAssertTrue(tail.truncatedByBytes)
        XCTAssertFalse(tail.lines.isEmpty)
    }

    private func makeLaunchdNodeAndTree(
        role: NodeBoundaryRole,
        origin: OriginInfo,
        label: String? = nil
    ) -> ProcessTree {
        let node = ProcessNode(
            pid: 55,
            ppid: 1,
            pgid: 55,
            uid: 501,
            startTimeEpochUs: 100,
            name: "bun",
            executablePath: "/opt/homebrew/bin/bun",
            arguments: ["bun"],
            commandLine: "bun",
            cwd: tmpDir.path,
            footprintBytes: 100,
            cpuPercent: 0.1,
            listeningSockets: [ListeningSocket(port: 9010, addresses: ["127.0.0.1"])],
            role: role,
            isLeaf: true
        )
        return ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 100,
            totalCPUPercent: 0.1,
            listeningSockets: node.listeningSockets,
            origin: origin,
            launchdLabel: label
        )
    }

    func testLaunchdServiceMatcherRunningAndConflict() {
        let def = ServiceDefinition(
            id: "ld2",
            name: "LD2",
            mode: .launchd,
            cwd: tmpDir.path,
            command: ["bun"],
            expectedPorts: [9010],
            launchd: LaunchdConfig(label: "com.ld2")
        )
        let tree = makeLaunchdNodeAndTree(
            role: .nonGuiLaunchdJobRoot,
            origin: OriginInfo(kind: .launchd, label: "com.ld2"),
            label: "com.ld2"
        )
        let grp = ServiceGroup(projectKey: "c", section: .background, title: "L", isOwnProject: true, trees: [tree])
        let job = LaunchdJobInfo(label: "com.ld2", pid: 55, isLoaded: true)
        let runSnap = LaunchdSnapshot(availability: .available, jobsByPID: [55: job], jobsByLabel: ["com.ld2": job])
        XCTAssertEqual(
            ServiceMatcher.evaluateState(
                service: def,
                groups: [grp],
                pidState: nil,
                launchdSnapshot: runSnap,
                resolvedExecutable: nil
            ).state,
            .runningManaged
        )
        let emptySnap = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        let devTree = makeLaunchdNodeAndTree(role: .normal, origin: OriginInfo(kind: .terminal, label: "Terminal"))
        let conflictGrp = ServiceGroup(projectKey: "x", section: .dev, title: "x", isOwnProject: true, trees: [devTree])
        XCTAssertEqual(
            ServiceMatcher.evaluateState(
                service: def,
                groups: [conflictGrp],
                pidState: nil,
                launchdSnapshot: emptySnap,
                resolvedExecutable: nil
            ).state,
            .portConflict
        )
        XCTAssertEqual(LaunchdInspector.parseLaunchctlList("55\t0\tcom.ld2\n")[55]?.label, "com.ld2")
        XCTAssertNil(LaunchdInspector.parsePlistData(Data("bad".utf8), path: "/tmp/x.plist"))
    }
}

private struct ShellPathResolverStubNil: ShellExecuting {
    func runLoginShellPath(shell: String, timeoutSec: TimeInterval) -> String? { nil }
}

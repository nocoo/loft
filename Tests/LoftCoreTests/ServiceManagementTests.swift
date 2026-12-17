import Foundation
import XCTest
@testable import LoftCore

private final class StubShellExecutor: ShellExecuting, @unchecked Sendable {
    var result: String? = "/usr/local/bin:/opt/homebrew/bin"
    var callCount = 0

    func runLoginShellPath(shell: String, timeoutSec: TimeInterval) -> String? {
        callCount += 1
        return result
    }
}

private final class StubSpawner: ProcessSpawning, @unchecked Sendable {
    var nextPID: Int32 = 8801
    var lastRequest: SpawnRequest?

    func spawn(request: SpawnRequest) throws -> Int32 {
        lastRequest = request
        return nextPID
    }
}

private final class StubIdentity: ProcessIdentityChecking, @unchecked Sendable {
    var liveByPID: [Int32: LiveProcessIdentity] = [:]
    func liveIdentity(pid: Int32) -> LiveProcessIdentity? { liveByPID[pid] }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }
}

private final class StubLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    var calls: [[String]] = []
    var listStdout = "PID\tStatus\tLabel\n"

    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        calls.append(arguments)
        if arguments == ["list"] {
            return .success(CommandOutput(exitCode: 0, stdout: listStdout, stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

final class ServiceManagementTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var paths = ConfigPaths(
        configDir: URL(fileURLWithPath: "/tmp"),
        logDir: URL(fileURLWithPath: "/tmp/logs"),
        globalLaunchdLockDir: URL(fileURLWithPath: "/tmp/gl"),
        userLaunchAgentsDir: URL(fileURLWithPath: "/tmp/la"),
        isCustomProfile: true
    )

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-sm-\(UUID().uuidString.prefix(6))")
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

    func testShellPathResolverCachingOverrideAndLookup() {
        let shell = StubShellExecutor()
        let resolver = ShellPathResolver(
            executor: shell,
            environment: ["SHELL": "/bin/zsh", "PATH": "/usr/bin"],
            homeDirectory: "/Users/tester",
            fileExists: { $0 == "/opt/homebrew/bin/bun" || $0 == "/ws/app/scripts/run.sh" },
            isExecutable: { $0 == "/opt/homebrew/bin/bun" || $0 == "/ws/app/scripts/run.sh" }
        )
        XCTAssertEqual(resolver.effectivePath(override: "/custom/bin:/custom/bin"), "/custom/bin")
        let first = resolver.effectivePath(override: nil)
        let second = resolver.effectivePath(override: nil)
        XCTAssertEqual(first, second)
        XCTAssertEqual(shell.callCount, 1)
        XCTAssertEqual(resolver.resolveExecutable("bun", path: first, cwd: "/ws/app"), "/opt/homebrew/bin/bun")
        let rel = resolver.resolveExecutable("./scripts/run.sh", path: first, cwd: "/ws/app")
        XCTAssertEqual(rel, "/ws/app/scripts/run.sh")
        XCTAssertNil(resolver.resolveExecutable("missing-tool", path: first, cwd: "/ws/app"))
    }

    private func makeTree(pid: Int32, name: String, cwd: String) -> ProcessTree {
        let args = name == "bun" ? ["bun", "run", "start"] : ["node", "other.js"]
        let node = ProcessNode(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: 501,
            startTimeEpochUs: Int64(pid) * 10,
            name: name,
            executablePath: "/opt/bin/\(name)",
            arguments: args,
            commandLine: args.joined(separator: " "),
            cwd: cwd,
            footprintBytes: 1000,
            cpuPercent: 0.1,
            listeningSockets: [ListeningSocket(port: 7024, addresses: ["127.0.0.1"])],
            role: .normal,
            isLeaf: true
        )
        return ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 1000,
            totalCPUPercent: 0.1,
            listeningSockets: node.listeningSockets,
            origin: OriginInfo(kind: .terminal, label: "Terminal")
        )
    }

    private func makeRavenDef() -> ServiceDefinition {
        ServiceDefinition(
            id: "raven",
            name: "Raven",
            mode: .loft,
            cwd: "/tmp",
            command: ["bun", "run", "start"],
            expectedPorts: [7024]
        )
    }

    private func makePidState(_ state: RuntimeLaunchState, pid: Int32?) -> RuntimePidState {
        RuntimePidState(
            serviceId: "raven",
            state: state,
            operationId: "op",
            pid: pid,
            pgid: pid,
            executablePath: "/opt/bin/bun",
            startTimeEpochUs: pid.map { Int64($0) * 10 },
            owner: "cli",
            logPath: "/tmp/r.log",
            generation: 1,
            startedAtEpochSec: 1
        )
    }

    func testServiceMatcherExternalManagedAndAmbiguous() {
        let def = makeRavenDef()
        let tree = makeTree(pid: 510, name: "bun", cwd: "/tmp")
        let snap = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        let devGroup = ServiceGroup(projectKey: "r", section: .dev, title: "r", isOwnProject: true, trees: [tree])

        let ext = ServiceMatcher.evaluateState(
            service: def,
            groups: [devGroup],
            pidState: nil,
            launchdSnapshot: snap,
            resolvedExecutable: "/opt/bin/bun"
        )
        XCTAssertEqual(ext.state, .runningExternal)

        let managed = ServiceMatcher.evaluateState(
            service: def,
            groups: [devGroup],
            pidState: makePidState(.running, pid: 510),
            launchdSnapshot: snap,
            resolvedExecutable: "/opt/bin/bun"
        )
        XCTAssertEqual(managed.state, .runningManaged)

        let dup = ServiceGroup(projectKey: "r2", section: .dev, title: "r2", isOwnProject: true, trees: [tree, tree])
        let ambig = ServiceMatcher.evaluateState(
            service: def,
            groups: [dup],
            pidState: nil,
            launchdSnapshot: snap,
            resolvedExecutable: "/opt/bin/bun"
        )
        XCTAssertEqual(ambig.state, .ambiguous)
    }

    func testServiceMatcherConflictStoppedAndStartingRecovery() {
        let def = makeRavenDef()
        let snap = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        let conflictTree = makeTree(pid: 600, name: "node", cwd: "/var")
        let conflictGroup = ServiceGroup(
            projectKey: "x",
            section: .otherPorts,
            title: "x",
            isOwnProject: false,
            trees: [conflictTree]
        )
        let conflict = ServiceMatcher.evaluateState(
            service: def,
            groups: [conflictGroup],
            pidState: nil,
            launchdSnapshot: snap,
            resolvedExecutable: "/opt/bin/bun"
        )
        XCTAssertEqual(conflict.state, .portConflict)
        let stopped = ServiceMatcher.evaluateState(
            service: def,
            groups: [],
            pidState: nil,
            launchdSnapshot: snap,
            resolvedExecutable: "/opt/bin/bun"
        )
        XCTAssertEqual(stopped.state, .stopped)
        let recovered = ServiceMatcher.evaluateState(
            service: def,
            groups: [],
            pidState: makePidState(.starting, pid: nil),
            launchdSnapshot: snap,
            resolvedExecutable: "/opt/bin/bun"
        )
        XCTAssertEqual(recovered.state, .ambiguous)
    }

    func testManagedProcessRunnerStartAndLogTail() throws {
        let spawner = StubSpawner()
        let identity = StubIdentity()
        identity.liveByPID[8801] = LiveProcessIdentity(
            pid: 8801,
            startTimeEpochUs: 4444,
            uid: 501,
            executablePath: "/opt/homebrew/bin/bun"
        )
        let resolver = ShellPathResolver(
            executor: StubShellExecutor(),
            fileExists: { $0 == "/opt/homebrew/bin/bun" },
            isExecutable: { $0 == "/opt/homebrew/bin/bun" }
        )
        let runner = ManagedProcessRunner(
            paths: paths,
            spawner: spawner,
            pathResolver: resolver,
            identityChecker: identity
        )
        let svc = ServiceDefinition(
            id: "raven",
            name: "Raven",
            mode: .loft,
            cwd: tmpDir.path,
            command: ["bun", "run", "start"]
        )
        let state = try runner.start(service: svc, config: .default, owner: "cli")
        XCTAssertEqual(state.state, .running)
        XCTAssertEqual(state.pid, 8801)
        XCTAssertThrowsError(try runner.start(service: svc, config: .default))
        XCTAssertFalse(try runner.clearPidStateIfGenerationMatches(serviceId: "raven", generation: 99))
        XCTAssertTrue(try runner.clearPidStateIfGenerationMatches(serviceId: "raven", generation: 1))

        let logURL = paths.modeALogURL(for: "raven")
        let logDir = logURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        try Data("line1\nline2\nline3\n".utf8).write(to: logURL)
        let tail = try ManagedProcessRunner.readLogTail(logURL: logURL, maxLines: 2, maxBytes: 1024)
        XCTAssertEqual(tail.lines, ["line2", "line3"])
    }

    func testLaunchAgentProfileGuardAndPromoteDryRun() async throws {
        let guarded = LaunchAgentManager(paths: paths, allowCustomProfileLaunchd: false)
        XCTAssertThrowsError(try guarded.ensureLaunchdMutationAllowed()) { err in
            XCTAssertEqual((err as? LoftError)?.exitCode, 2)
        }
        let resolver = ShellPathResolver(
            executor: StubShellExecutor(),
            fileExists: { $0 == "/opt/homebrew/bin/bun" },
            isExecutable: { $0 == "/opt/homebrew/bin/bun" }
        )
        let manager = LaunchAgentManager(
            paths: paths,
            executor: StubLaunchctl(),
            pathResolver: resolver,
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(
            id: "raven",
            name: "Raven",
            mode: .loft,
            cwd: tmpDir.path,
            command: ["bun", "run", "start"]
        )
        try store.upsert(svc)
        let snap = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        let dry = try await manager.promote(
            request: PromoteRequest(
                service: svc,
                options: PromoteOptions(dryRun: true),
                config: .default,
                stateReport: ServiceStateReport(service: svc, state: .stopped),
                launchdSnapshot: snap
            ),
            serviceStore: store
        )
        guard case let .dryRun(label, _, xml) = dry else { return XCTFail("Expected dryRun") }
        XCTAssertEqual(label, "com.loft.service.raven")
        XCTAssertTrue(xml.contains("<key>Label</key>"))
    }

    func testLaunchAgentPromoteCommitDemoteAndReconcile() async throws {
        let launchctl = StubLaunchctl()
        let resolver = ShellPathResolver(
            executor: StubShellExecutor(),
            fileExists: { $0 == "/opt/homebrew/bin/bun" },
            isExecutable: { $0 == "/opt/homebrew/bin/bun" }
        )
        let manager = LaunchAgentManager(
            paths: paths,
            executor: launchctl,
            pathResolver: resolver,
            uid: 501,
            allowCustomProfileLaunchd: true
        )
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(
            id: "raven",
            name: "Raven",
            mode: .loft,
            cwd: tmpDir.path,
            command: ["bun", "run", "start"]
        )
        try store.upsert(svc)
        let snap = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])

        let res = try await manager.promote(
            request: PromoteRequest(
                service: svc,
                options: PromoteOptions(noStart: false),
                config: .default,
                stateReport: ServiceStateReport(service: svc, state: .stopped),
                launchdSnapshot: snap
            ),
            serviceStore: store
        )
        guard case let .promoted(promotedSvc, _, plistPath, started) = res else {
            return XCTFail("Expected promoted")
        }
        XCTAssertTrue(started)
        XCTAssertEqual(promotedSvc.mode, .launchd)
        XCTAssertTrue(FileManager.default.fileExists(atPath: plistPath))

        let demoted = try manager.demote(
            service: promotedSvc,
            deletePlist: false,
            launchdSnapshot: snap,
            serviceStore: store
        )
        XCTAssertEqual(demoted.service.mode, .loft)
        XCTAssertNotNil(demoted.archivedPlistPath)
        XCTAssertFalse(launchctl.calls.contains(["bootout", "gui/501/com.loft.service.raven"]))
        XCTAssertEqual(try manager.reconcilePendingTransition(serviceId: "raven", serviceStore: store), .clean)
    }
}

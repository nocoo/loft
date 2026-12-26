import Foundation
import XCTest
@testable import LoftCore

private final class R3LaunchctlStub: LaunchctlExecuting, @unchecked Sendable {
    private let lock = NSLock()
    var recordedArgs: [[String]] = []
    var handler: (@Sendable ([String], Int) -> Result<CommandOutput, LoftError>)?

    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        let count: Int = lock.withLock {
            recordedArgs.append(arguments)
            return recordedArgs.count
        }
        return handler?(arguments, count) ?? .success(CommandOutput(exitCode: 0, stdout: ""))
    }
}

private final class R3ProcessStub: ProcessSnapshotProvider, @unchecked Sendable {
    var processes: [RawProcessInfo] = []

    func scan(
        includeDetailsForNonListeners: Set<Int32>,
        boundaryHints: ProcessBoundaryHints
    ) -> ProcessScanResult {
        ProcessScanResult(processes: processes, coverage: ScanCoverage(), capturedAtMonoNs: 100)
    }
}

private final class R3Clock: ClockProviding, @unchecked Sendable {
    var nowNs: UInt64 = 10_000_000_000
    var date = Date(timeIntervalSince1970: 1_750_000_000)

    func nowUptimeNs() -> UInt64 { nowNs }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { nowNs += nanoseconds }
}

private final class R3SequencedSignaler: ProcessSignaling, ProcessIdentityChecking, @unchecked Sendable {
    var sentSignals: [(Int32, Int32)] = []
    var identitySequence: [LiveProcessIdentity?] = []
    private var pollIndex = 0

    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        sentSignals.append((signal, pid))
        return 0
    }

    func liveIdentity(pid: Int32) -> LiveProcessIdentity? {
        guard !identitySequence.isEmpty else { return nil }
        let idx = min(pollIndex, identitySequence.count - 1)
        pollIndex += 1
        return identitySequence[idx]
    }

    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }
}

private final class R3CreationResults: @unchecked Sendable {
    private let lock = NSLock()
    var createdFlags: [Bool] = []

    func append(_ flag: Bool) {
        lock.withLock { createdFlags.append(flag) }
    }
}

final class Round3HardeningTests: XCTestCase {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/loft-\(prefix)-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeContext(
        paths: ConfigPaths,
        scanner: R3ProcessStub = R3ProcessStub(),
        exec: R3LaunchctlStub = R3LaunchctlStub()
    ) -> CLIRuntimeContext {
        let clock = R3Clock()
        let inspector = LaunchdInspector(executor: exec, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let coord = ScanCoordinator(processScanner: scanner, launchdInspector: inspector, clock: clock)
        return CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: coord,
            launchdInspector: inspector,
            terminator: SafeTerminator(paths: paths, clock: clock),
            runner: ManagedProcessRunner(paths: paths),
            launchAgentManager: LaunchAgentManager(
                paths: paths,
                executor: exec,
                uid: 501,
                allowCustomProfileLaunchd: true
            ),
            caddyClient: CaddyClient(),
            socketClient: ControlSocketClient(paths: paths),
            pathResolver: ShellPathResolver(),
            clock: clock
        )
    }

    func testPromoteRollsBackWithBootoutWhenPersistAfterBootstrapFails() throws {
        let dir = try makeTempDir("prom-rb")
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paths.runtimeDir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        try FileManager.default.createDirectory(at: paths.userLaunchAgentsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.runtimeDir, withIntermediateDirectories: true)
        let store = ServiceStore(paths: paths)
        let svc = ServiceDefinition(id: "demo", name: "demo", mode: .loft, cwd: dir.path, command: ["/bin/sleep", "1"])
        try store.create(svc)

        let label = "com.test.rb"
        let plistURL = paths.userLaunchAgentsDir.appendingPathComponent("\(label).plist")
        let plistData = Data("<plist/>".utf8)
        let transition = TransitionSnapshot(
            operationId: "op-1",
            direction: .promote,
            serviceId: svc.id,
            targetLabel: label,
            targetPlistPath: plistURL.path,
            originConfigDir: paths.configDir.path,
            previousService: svc,
            phase: .prepared,
            wasLoaded: false,
            wasRunning: false
        )

        let exec = R3LaunchctlStub()
        let runtimePath = paths.runtimeDir.path
        exec.handler = { args, _ in
            if args.first == "bootstrap" {
                try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: runtimePath)
            }
            return .success(CommandOutput(exitCode: 0, stdout: ""))
        }

        let manager = LaunchAgentManager(paths: paths, executor: exec, uid: 501, allowCustomProfileLaunchd: true)
        try manager.writeTransitionAndOwnerMarker(transition: transition, plistData: plistData)
        let spec = PromoteCommitSpec(
            service: svc,
            label: label,
            plistURL: plistURL,
            plistData: plistData,
            keepAlive: true,
            runAtLoad: true,
            noStart: false,
            transition: transition
        )
        XCTAssertThrowsError(try manager.commitPromoteTransaction(spec: spec, serviceStore: store))
        XCTAssertTrue(exec.recordedArgs.contains(["bootstrap", "gui/501", plistURL.path]))
        XCTAssertTrue(exec.recordedArgs.contains(["bootout", "gui/501/\(label)"]))
    }

    func testCLIStartModeBReverifiesUnderLockAfterConcurrentBootout() async throws {
        let dir = try makeTempDir("cli-st")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        try FileManager.default.createDirectory(at: paths.userLaunchAgentsDir, withIntermediateDirectories: true)
        let label = "com.test.modeb"
        let plistURL = paths.userLaunchAgentsDir.appendingPathComponent("\(label).plist")
        try Data("<plist/>".utf8).write(to: plistURL)

        let svc = ServiceDefinition(
            id: "modeb",
            name: "modeb",
            mode: .launchd,
            cwd: dir.path,
            command: ["/bin/sleep", "1"],
            launchd: LaunchdConfig(label: label, plistPath: plistURL.path, runAtLoad: true)
        )
        try ServiceStore(paths: paths).create(svc)

        let listCounter = R3CreationResults()
        let exec = R3LaunchctlStub()
        exec.handler = { args, _ in
            guard args == ["list"] else { return .success(CommandOutput(exitCode: 0, stdout: "")) }
            let firstCall = listCounter.createdFlags.isEmpty
            listCounter.append(true)
            let out = firstCall ? "PID\tStatus\tLabel\n901\t0\t\(label)\n" : "PID\tStatus\tLabel\n"
            return .success(CommandOutput(exitCode: 0, stdout: out))
        }

        let scanner = R3ProcessStub()
        scanner.processes = [
            RawProcessInfo(
                pid: 901,
                ppid: 1,
                pgid: 901,
                uid: 501,
                comm: "sleep",
                startTimeEpochUs: 901,
                executablePath: "/bin/sleep"
            )
        ]
        let ctx = makeContext(paths: paths, scanner: scanner, exec: exec)
        let res = await CLIApplication.execute(arguments: ["start", "modeb", "--json"]) { _ in ctx }
        XCTAssertEqual(res.exitCode, 0)
        XCTAssertTrue(exec.recordedArgs.contains(["bootstrap", "gui/501", plistURL.path]))
        XCTAssertTrue(res.stdout.contains("\"started\""))
    }

    private func makeTerminatorPair(pid: Int32, cwd: String) -> (ServiceGroup, ProcessTree) {
        let node = ProcessNode(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: 501,
            startTimeEpochUs: Int64(pid),
            name: "bun",
            executablePath: "/opt/bin/bun",
            commandLine: "/opt/bin/bun",
            cwd: cwd,
            footprintBytes: 1024,
            cpuPercent: 0.1,
            listeningSockets: [],
            role: .normal,
            isLeaf: true
        )
        let tree = ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 1024,
            totalCPUPercent: 0.1,
            listeningSockets: [],
            origin: OriginInfo(kind: .terminal, label: "Terminal")
        )
        let group = ServiceGroup(projectKey: "g", section: .dev, title: "g", isOwnProject: true, trees: [tree])
        return (group, tree)
    }

    func testSafeTerminatorPostSignalUnverifiedPollThrowsIndeterminate() async throws {
        let dir = try makeTempDir("poll-ind")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let (group, tree) = makeTerminatorPair(pid: 777, cwd: dir.path)
        let sig = R3SequencedSignaler()
        sig.identitySequence = [
            LiveProcessIdentity(pid: 777, startTimeEpochUs: 777, uid: 501, executablePath: "/opt/bin/bun"),
            LiveProcessIdentity(pid: 777, startTimeEpochUs: 777, uid: 501, executablePath: nil)
        ]
        let term = SafeTerminator(
            paths: paths,
            signaler: sig,
            identityChecker: sig,
            clock: R3Clock(),
            currentUID: 501,
            selfPID: 99999
        )
        do {
            _ = try await term.stop(
                group: group,
                trees: [tree],
                scope: .tree,
                targetLabel: "g",
                config: .default,
                timeoutOverrideSec: 1
            )
            XCTFail("Expected indeterminate error when post-signal executable identity becomes unverified")
        } catch let err as LoftError {
            XCTAssertEqual(err.code, .indeterminate)
            XCTAssertEqual(sig.sentSignals.count, 1)
        }
    }

    @MainActor
    func testExclusiveIconCreationAndInFlightClaimProtectsConcurrentSubmitter() throws {
        let dir = try makeTempDir("icon-race")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let identity = HexlyProjectIdentity(
            id: "demo",
            owner: "nocoo",
            repo: "demo",
            title: "Demo",
            smallIconURL: "https://hexly.ai/demo-s.png",
            largeIconURL: "https://hexly.ai/demo-l.png"
        )
        let payload = HexlyIconPayload(
            identity: identity,
            imageData: Data([0x89, 0x50, 0x4E, 0x47]),
            fileExtension: "png",
            sha256Prefix: "cafebabe1234"
        )
        let client = HexlyIconClient()
        let results = R3CreationResults()
        let iconsDir = paths.iconsDir
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            if case let .success(saved) = client.persistIconPayload(payload, targetSlug: "demo", iconsDir: iconsDir) {
                results.append(saved.createdNewFile)
            }
        }
        XCTAssertEqual(results.createdFlags.filter { $0 }.count, 1)
        XCTAssertEqual(results.createdFlags.filter { !$0 }.count, 3)

        let iconPath = iconsDir.appendingPathComponent("demo-cafebabe1234.png").path
        let ctx = makeContext(paths: paths)
        let vm = LoftViewModel(context: ctx)

        vm.beginManagedIconSubmission(atPath: iconPath)
        vm.beginManagedIconSubmission(atPath: iconPath)
        vm.endManagedIconSubmission(atPath: iconPath, cleanupIfCreated: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: iconPath))

        let svc = ServiceDefinition(
            id: "demo",
            name: "demo",
            mode: .loft,
            cwd: dir.path,
            command: ["bun", "run", "dev"],
            logoPath: iconPath
        )
        try ctx.serviceStore.create(svc)
        vm.endManagedIconSubmission(atPath: iconPath, cleanupIfCreated: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: iconPath))
    }
}

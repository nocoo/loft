import Foundation
import XCTest
@testable import LoftCore

private final class CacheTestProcessStub: ProcessSnapshotProvider, @unchecked Sendable {
    func scan(
        includeDetailsForNonListeners: Set<Int32>,
        boundaryHints: ProcessBoundaryHints
    ) -> ProcessScanResult {
        ProcessScanResult(processes: [], coverage: ScanCoverage(), capturedAtMonoNs: 100)
    }
}

private final class CacheTestLaunchctlStub: LaunchctlExecuting, @unchecked Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n"))
    }
}

private final class CacheTestClock: ClockProviding, @unchecked Sendable {
    var nowNs: UInt64 = 10_000_000_000
    var date = Date(timeIntervalSince1970: 1_750_000_000)

    func nowUptimeNs() -> UInt64 { nowNs }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { nowNs += nanoseconds }
}

final class CachingDiscoveryIconHardeningTests: XCTestCase {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/loft-\(prefix)-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeContext(dir: URL) throws -> CLIRuntimeContext {
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let clock = CacheTestClock()
        let inspector = LaunchdInspector(executor: CacheTestLaunchctlStub(), launchAgentsDir: paths.userLaunchAgentsDir)
        let coord = ScanCoordinator(
            processScanner: CacheTestProcessStub(),
            launchdInspector: inspector,
            clock: clock
        )
        return CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: coord,
            launchdInspector: inspector,
            terminator: SafeTerminator(paths: paths, clock: clock),
            runner: ManagedProcessRunner(paths: paths),
            launchAgentManager: LaunchAgentManager(paths: paths, executor: CacheTestLaunchctlStub()),
            caddyClient: CaddyClient(),
            socketClient: ControlSocketClient(paths: paths),
            pathResolver: ShellPathResolver(),
            clock: clock
        )
    }

    @MainActor
    func testCleanupUnreferencedManagedIconNeverDeletesExternalOrReferencedFiles() throws {
        let dir = try makeTempDir("icon")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ctx = try makeContext(dir: dir)
        try FileManager.default.createDirectory(at: ctx.paths.iconsDir, withIntermediateDirectories: true)

        let userPNG = dir.appendingPathComponent("user-logo.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: userPNG)
        let managedReferenced = ctx.paths.iconsDir.appendingPathComponent("used.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: managedReferenced)
        let managedOrphan = ctx.paths.iconsDir.appendingPathComponent("orphan.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: managedOrphan)
        let managedConcurrent = ctx.paths.iconsDir.appendingPathComponent("concurrent.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: managedConcurrent)

        let svc = ServiceDefinition(
            id: "used",
            name: "used",
            mode: .loft,
            cwd: dir.path,
            command: ["bun", "run", "dev"],
            logoPath: managedReferenced.path
        )
        try ctx.serviceStore.create(svc)
        let vm = LoftViewModel(context: ctx)

        // Concurrent registration written to disk after vm initialized
        let concurrentSvc = ServiceDefinition(
            id: "concurrent",
            name: "concurrent",
            mode: .loft,
            cwd: dir.path,
            command: ["bun", "run", "dev"],
            logoPath: managedConcurrent.path
        )
        try ctx.serviceStore.create(concurrentSvc)

        vm.cleanupUnreferencedManagedIcon(atPath: userPNG.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: userPNG.path))

        vm.cleanupUnreferencedManagedIcon(atPath: managedReferenced.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: managedReferenced.path))

        vm.cleanupUnreferencedManagedIcon(atPath: managedConcurrent.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: managedConcurrent.path))

        vm.cleanupUnreferencedManagedIcon(atPath: managedOrphan.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: managedOrphan.path))
    }

    func testRepeatedIconPersistReportsCreatedNewFileFalse() throws {
        let dir = try makeTempDir("icon-dup")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ctx = try makeContext(dir: dir)
        try FileManager.default.createDirectory(at: ctx.paths.iconsDir, withIntermediateDirectories: true)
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
            sha256Prefix: "deadbeef0123"
        )
        let first = try ctx.hexlyIconClient.persistIconPayload(
            payload,
            targetSlug: "demo",
            iconsDir: ctx.paths.iconsDir
        ).get()
        let second = try ctx.hexlyIconClient.persistIconPayload(
            payload,
            targetSlug: "demo",
            iconsDir: ctx.paths.iconsDir
        ).get()
        XCTAssertTrue(first.createdNewFile)
        XCTAssertFalse(second.createdNewFile)
    }

    @MainActor
    func testCorruptServicesJSONOnInitRecoversAfterRepairWithoutStaleEmptyCache() async throws {
        let dir = try makeTempDir("svc-cache")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ctx = try makeContext(dir: dir)
        try FileManager.default.createDirectory(at: ctx.paths.configDir, withIntermediateDirectories: true)
        try Data("{corrupt-json".utf8).write(to: ctx.paths.servicesFile)

        let vm = LoftViewModel(context: ctx)
        XCTAssertNotNil(vm.scanError)
        XCTAssertTrue(vm.services.isEmpty)

        // Still failing on ordinary refresh (not silently cached as empty)
        await vm.refreshNow()
        XCTAssertNotNil(vm.scanError)

        // Repair services.json; ordinary refresh must recover immediately
        let svc = ServiceDefinition(
            id: "recovered",
            name: "recovered",
            mode: .loft,
            cwd: dir.path,
            command: ["bun", "run", "start"]
        )
        try ctx.serviceStore.save(ServiceRegistry(services: [svc]))
        await vm.refreshNow()
        XCTAssertNil(vm.scanError)
        XCTAssertEqual(vm.services.map(\.id), ["recovered"])
    }

    func testWorkspaceDiscoveryFollowsDirectorySymlinksDeduplicatesAndIgnoresBrokenLinks() throws {
        let dir = try makeTempDir("symdisc")
        defer { try? FileManager.default.removeItem(at: dir) }
        let realRoot = dir.appendingPathComponent("real-repos/alpha")
        let scanRoot = dir.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: realRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scanRoot, withIntermediateDirectories: true)
        try Data(#"{"name":"alpha","scripts":{"dev":"bun run index.ts --port 7111"}}"#.utf8)
            .write(to: realRoot.appendingPathComponent("package.json"))

        try FileManager.default.createSymbolicLink(
            at: scanRoot.appendingPathComponent("alpha-link-1"),
            withDestinationURL: realRoot
        )
        try FileManager.default.createSymbolicLink(
            at: scanRoot.appendingPathComponent("alpha-link-2"),
            withDestinationURL: realRoot
        )
        try FileManager.default.createSymbolicLink(
            at: scanRoot.appendingPathComponent("broken-link"),
            withDestinationURL: dir.appendingPathComponent("does-not-exist")
        )

        let report = WorkspaceDiscoveryScanner.scan(
            directories: [scanRoot.path],
            registeredServices: [],
            ignoredDirectories: [],
            caddyRoutes: [],
            projectRoots: [dir.path],
            homeDirectory: dir.path
        )
        XCTAssertEqual(report.candidates.count, 1)
        XCTAssertEqual(report.candidates.first?.suggestedName, "alpha")
    }

    func testIndexedExternalMatchAndSinglePassProjectInspector() throws {
        let dir = try makeTempDir("match")
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = dir.appendingPathComponent("demo")
        try FileManager.default.createDirectory(
            at: repo.appendingPathComponent(".git"),
            withIntermediateDirectories: true
        )
        try Data("ref: refs/heads/main\n".utf8)
            .write(to: repo.appendingPathComponent(".git/HEAD"))
        try Data(#"{"name":"demo-app","scripts":{"dev":"bun run dev --port 7222"}}"#.utf8)
            .write(to: repo.appendingPathComponent("package.json"))

        let preview = ProjectRegistrationInspector.inspect(
            directory: repo.path,
            caddyRoutes: [],
            projectRoots: [dir.path],
            homeDirectory: dir.path
        )
        XCTAssertEqual(preview.suggestedName, "demo-app")
        XCTAssertEqual(preview.suggestedPorts, [7222])

        let svc = ServiceDefinition(
            id: "demo",
            name: "demo",
            mode: .loft,
            cwd: repo.path,
            command: ["bun", "run", "dev"],
            expectedPorts: [7222]
        )
        let raw = RawProcessInfo(
            pid: 505,
            ppid: 1,
            pgid: 505,
            uid: 501,
            comm: "bun",
            startTimeEpochUs: 505,
            executablePath: "/opt/bin/bun",
            arguments: ["/opt/bin/bun", "run", "dev"],
            cwd: repo.path,
            listeningSockets: [ListeningSocket(port: 7222, addresses: ["127.0.0.1"])]
        )
        let groups = ProcessTreeBuilder(config: .default, currentUID: 501, selfPID: 99999).build(
            processes: [raw],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:]),
            services: [svc],
            pidStates: [:],
            caddyRoutes: []
        )
        let matched = try XCTUnwrap(groups.first { $0.serviceDefinition?.id == "demo" })
        XCTAssertEqual(matched.serviceState, .runningExternal)
    }
}

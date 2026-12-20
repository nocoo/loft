import Foundation
import XCTest
@testable import LoftCore

private final class StubHexlyTransport: HexlyHTTPTransport, @unchecked Sendable {
    var responses: [String: (Data, Int)] = [:]
    var errorToThrow: Error?

    func fetch(url: URL, timeoutSec: TimeInterval) async throws -> (Data, Int) {
        if let err = errorToThrow { throw err }
        if let hit = responses[url.absoluteString] { return hit }
        return (Data(), 404)
    }
}

private final class StubRegClock: ClockProviding, @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_700_600_000)
    func nowUptimeNs() -> UInt64 { 1_000 }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws {}
}

private final class StubRegScanner: ProcessSnapshotProvider, @unchecked Sendable {
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: [], coverage: ScanCoverage(), capturedAtMonoNs: 1)
    }
}

private final class StubRegLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class StubRegSocket: SocketRPCClient, @unchecked Sendable {
    func ping() async -> Bool { false }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

final class HexlyRegistrationTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-hreg-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func makeWebPBytes() -> Data {
        Data([0x52, 0x49, 0x46, 0x46, 0x10, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x20])
    }

    private func makePNGBytes() -> Data {
        Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    func testGitHubRepoSlugParsingAndGitRemoteParser() throws {
        XCTAssertEqual(GitHubRepoSlug.parse("nocoo/raven"), GitHubRepoSlug(owner: "nocoo", repo: "raven"))
        XCTAssertEqual(GitHubRepoSlug.parse("https://github.com/Nocoo/Hexly.AI.git")?.fullName, "nocoo/hexly.ai")
        XCTAssertEqual(GitHubRepoSlug.parse("git@github.com:nocoo/loft.git")?.fullName, "nocoo/loft")
        XCTAssertEqual(GitHubRepoSlug.parse("ssh://git@github.com/nocoo/quill.git")?.fullName, "nocoo/quill")
        XCTAssertNil(GitHubRepoSlug.parse(""))
        XCTAssertNil(GitHubRepoSlug.parse("https://gitlab.com/a/b"))
        XCTAssertNil(GitHubRepoSlug.parse("only-one-part"))
        XCTAssertNil(GitHubRepoSlug.parse("-bad/repo"))

        let repoDir = tmpDir.appendingPathComponent("demo-repo")
        let gitDir = repoDir.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        let cfg = """
        [core]
            repositoryformatversion = 0
        [remote "origin"]
            url = git@github.com:nocoo/demo-repo.git
        """
        try cfg.write(to: gitDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        XCTAssertEqual(GitRemoteParser.parseGitHubOrigin(at: repoDir.path)?.fullName, "nocoo/demo-repo")

        let wtDir = tmpDir.appendingPathComponent("wt-repo")
        try FileManager.default.createDirectory(at: wtDir, withIntermediateDirectories: true)
        try "gitdir: \(gitDir.path)\n".write(
            to: wtDir.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertEqual(GitRemoteParser.parseGitHubOrigin(at: wtDir.path)?.fullName, "nocoo/demo-repo")
        XCTAssertNil(GitRemoteParser.parseGitHubOrigin(at: tmpDir.appendingPathComponent("missing").path))
    }

    func testHexlyIconClientFetchCacheAndGuards() async throws {
        let transport = StubHexlyTransport()
        let iconURL = "https://h.no.mt/projects/raven/icons/v1.0.0/rounded-64.webp"
        let json = """
        {
          "id": "raven",
          "owner": "nocoo",
          "repo": "raven",
          "title": "Raven",
          "website": "https://raven.dev",
          "icons": { "small": "\(iconURL)", "large": "\(iconURL)" }
        }
        """
        transport.responses["https://hexly.ai/api/projects/nocoo/raven"] = (Data(json.utf8), 200)
        transport.responses[iconURL] = (makeWebPBytes(), 200)

        let client = HexlyIconClient(transport: transport)
        let iconsDir = tmpDir.appendingPathComponent("icons")
        let fetched = await client.fetchAndCacheIcon(
            owner: "nocoo",
            repo: "raven",
            targetSlug: "raven",
            iconsDir: iconsDir
        )
        guard case let .success(res) = fetched else {
            return XCTFail("Expected success fetching hexly icon")
        }
        XCTAssertEqual(res.identity.title, "Raven")
        XCTAssertTrue(res.localIconPath.hasSuffix("raven.webp"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: res.localIconPath))

        let notFound = await client.fetchIdentity(owner: "nocoo", repo: "unknown")
        if case let .failure(err) = notFound {
            XCTAssertEqual(err.code, .notFound)
        } else {
            XCTFail("Expected 404 notFound")
        }

        let badSlug = await client.fetchIdentity(owner: "-bad", repo: "x")
        if case let .failure(err) = badSlug {
            XCTAssertEqual(err.code, .invalidArgs)
        } else {
            XCTFail("Expected error")
        }

        let evilJSON = "{\"id\":\"x\",\"owner\":\"nocoo\",\"repo\":\"evil\",\"title\":\"E\","
            + "\"icons\":{\"small\":\"https://evil.example/a.png\",\"large\":\"\"}}"
        transport.responses["https://hexly.ai/api/projects/nocoo/evil"] = (Data(evilJSON.utf8), 200)
        let untrusted = await client.fetchAndCacheIcon(
            owner: "nocoo",
            repo: "evil",
            targetSlug: "e",
            iconsDir: iconsDir
        )
        if case .success = untrusted { XCTFail("Expected untrusted host rejection") }
    }

    func testImageMagicByteDetection() {
        XCTAssertEqual(HexlyIconClient.detectImageExtension(makeWebPBytes()), "webp")
        XCTAssertEqual(HexlyIconClient.detectImageExtension(makePNGBytes()), "png")
        XCTAssertEqual(HexlyIconClient.detectImageExtension(Data([0xFF, 0xD8, 0xFF, 0xE0])), "jpg")
        XCTAssertEqual(HexlyIconClient.detectImageExtension(Data([0x69, 0x63, 0x6E, 0x73])), "icns")
        XCTAssertNil(HexlyIconClient.detectImageExtension(Data("plain text".utf8)))
    }

    func testProjectRegistrationInspectorDetectsScriptsPortsAndRemotes() throws {
        let proj = tmpDir.appendingPathComponent("my-web-app")
        let gitDir = proj.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "[remote \"origin\"]\n\turl = https://github.com/nocoo/my-web-app.git\n"
            .write(to: gitDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        let pkg = """
        { "name": "My Web App", "scripts": { "dev": "vite --port 5173", "start": "bun server.ts" } }
        """
        try pkg.write(to: proj.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try Data().write(to: proj.appendingPathComponent("bun.lock"))
        try "PORT=7024\n".write(to: proj.appendingPathComponent(".env.local"), atomically: true, encoding: .utf8)

        let route = CaddyRoute(
            host: "my-web-app.dev.hexly.ai",
            upstreamDial: "127.0.0.1:8088",
            upstreamPort: 8088,
            serverName: "srv0",
            routeProtocol: .https,
            scope: .local
        )
        let preview = ProjectRegistrationInspector.inspect(
            directory: proj.path,
            caddyRoutes: [route],
            projectRoots: [tmpDir.path]
        )
        XCTAssertEqual(preview.suggestedID, "my-web-app")
        XCTAssertEqual(preview.suggestedName, "My Web App")
        XCTAssertEqual(preview.suggestedCommand, ["bun", "run", "start"])
        XCTAssertEqual(preview.suggestedPorts, [7024, 8088])
        XCTAssertEqual(preview.scriptOptions.map(\.name), ["start", "dev"])
        XCTAssertEqual(preview.scriptOptions.last?.detectedPort, 5173)
        XCTAssertEqual(preview.githubRepo?.fullName, "nocoo/my-web-app")

        let goProj = tmpDir.appendingPathComponent("go-svc")
        try FileManager.default.createDirectory(at: goProj, withIntermediateDirectories: true)
        try "module go-svc\n".write(to: goProj.appendingPathComponent("go.mod"), atomically: true, encoding: .utf8)
        let goCmd = ProjectRegistrationInspector.inspect(directory: goProj.path).suggestedCommand
        XCTAssertEqual(goCmd, ["go", "run", "."])
    }

    @MainActor
    private func makeRegistrationVM(transport: StubHexlyTransport) -> LoftViewModel {
        let paths = ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
        let clock = StubRegClock()
        let launchctl = StubRegLaunchctl()
        let inspector = LaunchdInspector(executor: launchctl, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let resolver = ShellPathResolver()
        let term = SafeTerminator(paths: paths, clock: clock)
        let coord = ScanCoordinator(processScanner: StubRegScanner(), launchdInspector: inspector, clock: clock)
        let ctx = CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: coord,
            launchdInspector: inspector,
            terminator: term,
            runner: ManagedProcessRunner(paths: paths, pathResolver: resolver, clock: clock),
            launchAgentManager: LaunchAgentManager(
                paths: paths,
                executor: launchctl,
                pathResolver: resolver,
                terminator: term,
                uid: 501,
                allowCustomProfileLaunchd: true
            ),
            caddyClient: CaddyClient(),
            hexlyIconClient: HexlyIconClient(transport: transport),
            socketClient: StubRegSocket(),
            pathResolver: resolver,
            clock: clock
        )
        return LoftViewModel(context: ctx)
    }

    private func makeRavenGroup(projPath: String) -> ServiceGroup {
        let node = ProcessNode(
            pid: 700,
            ppid: 1,
            pgid: 700,
            uid: 501,
            startTimeEpochUs: 100,
            name: "bun",
            executablePath: "/opt/bin/bun",
            arguments: ["bun", "run", "start"],
            commandLine: "bun run start",
            cwd: projPath,
            footprintBytes: 1_000,
            cpuPercent: 0,
            listeningSockets: [ListeningSocket(port: 7024, addresses: ["127.0.0.1"])],
            role: .normal,
            isLeaf: true,
            children: []
        )
        let tree = ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 1_000,
            totalCPUPercent: 0,
            listeningSockets: node.listeningSockets,
            origin: OriginInfo(kind: .terminal, label: "Terminal")
        )
        return ServiceGroup(
            projectKey: "repo:\(projPath)",
            section: .dev,
            title: "raven",
            isOwnProject: true,
            project: ProjectInfo(rootPath: projPath, displayName: "raven", isOwnProject: true),
            trees: [tree],
            listeningSockets: node.listeningSockets
        )
    }

    @MainActor
    func testViewModelQuickRegisterAndSyncHexlyIcon() async throws {
        let proj = tmpDir.appendingPathComponent("raven")
        let gitDir = proj.appendingPathComponent(".git")
        try FileManager.default.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try "[remote \"origin\"]\n\turl = git@github.com:nocoo/raven.git\n"
            .write(to: gitDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)

        let transport = StubHexlyTransport()
        let iconURL = "https://h.no.mt/projects/raven/icons/v1.0.0/rounded-64.webp"
        let json = "{\"id\":\"raven\",\"owner\":\"nocoo\",\"repo\":\"raven\","
            + "\"title\":\"Raven Proxy\",\"icons\":{\"small\":\"\(iconURL)\",\"large\":\"\(iconURL)\"}}"
        transport.responses["https://hexly.ai/api/projects/nocoo/raven"] = (Data(json.utf8), 200)
        transport.responses[iconURL] = (makeWebPBytes(), 200)

        let vm = makeRegistrationVM(transport: transport)
        let group = makeRavenGroup(projPath: proj.path)

        let reg = await vm.quickRegisterGroup(group)
        guard case let .success(svc) = reg else { return XCTFail("Expected quick register success") }
        XCTAssertEqual(svc.id, "raven")
        XCTAssertEqual(svc.name, "Raven Proxy")
        XCTAssertTrue(svc.logoPath?.hasSuffix("raven.webp") == true)
        XCTAssertNotNil(vm.actionNotice)

        let synced = await vm.syncHexlyIcon(forServiceID: "raven")
        guard case .success = synced else { return XCTFail("Expected sync icon success") }
        let inspected = vm.inspectProjectDirectory(proj.path)
        XCTAssertEqual(inspected.githubRepo?.fullName, "nocoo/raven")
        let directFetch = await vm.fetchHexlyIcon(ownerRepo: "nocoo/raven", targetSlug: "raven")
        guard case .success = directFetch else { return XCTFail("Expected direct fetch success") }
        let badFetch = await vm.fetchHexlyIcon(ownerRepo: "invalid", targetSlug: "x")
        if case .success = badFetch { XCTFail("Expected invalid owner/repo failure") }
    }
}

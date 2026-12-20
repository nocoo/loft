import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import LoftCore

private final class StubHexlyTransport: HexlyHTTPTransport, @unchecked Sendable {
    var responses: [String: (Data, Int)] = [:]
    var errorToThrow: Error?
    var onFetch: (@Sendable (URL) -> Void)?
    private let lock = NSLock()
    private var count = 0

    var fetchCount: Int { lock.withLock { count } }

    func fetch(url: URL, timeoutSec: TimeInterval, maxBytes: Int) async throws -> (Data, Int) {
        lock.withLock { count += 1 }
        onFetch?(url)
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

    func testGitHubRepoSlugParsingAndLinkedWorktreeCommondir() throws {
        XCTAssertEqual(GitHubRepoSlug.parse("nocoo/raven"), GitHubRepoSlug(owner: "nocoo", repo: "raven"))
        XCTAssertEqual(GitHubRepoSlug.parse("https://github.com/Nocoo/Hexly.AI.git")?.fullName, "nocoo/hexly.ai")
        XCTAssertEqual(GitHubRepoSlug.parse("git@github.com:nocoo/loft.git")?.fullName, "nocoo/loft")
        XCTAssertEqual(GitHubRepoSlug.parse("ssh://git@github.com/nocoo/quill.git")?.fullName, "nocoo/quill")
        XCTAssertNil(GitHubRepoSlug.parse(""))
        XCTAssertNil(GitHubRepoSlug.parse("https://gitlab.com/a/b"))
        XCTAssertNil(GitHubRepoSlug.parse("only-one-part"))
        XCTAssertNil(GitHubRepoSlug.parse("-bad/repo"))

        let mainRepo = tmpDir.appendingPathComponent("main-repo")
        let mainGitDir = mainRepo.appendingPathComponent(".git")
        let wtMetaDir = mainGitDir.appendingPathComponent("worktrees/feat-x")
        try FileManager.default.createDirectory(at: wtMetaDir, withIntermediateDirectories: true)
        let cfg = "[core]\n\trepositoryformatversion = 0\n[remote \"origin\"]\n\turl = git@github.com:nocoo/demo.git\n"
        try cfg.write(to: mainGitDir.appendingPathComponent("config"), atomically: true, encoding: .utf8)
        try "../..\n".write(to: wtMetaDir.appendingPathComponent("commondir"), atomically: true, encoding: .utf8)

        let linkedWT = tmpDir.appendingPathComponent("wt-feat-x")
        try FileManager.default.createDirectory(at: linkedWT, withIntermediateDirectories: true)
        try "gitdir: \(wtMetaDir.path)\n".write(
            to: linkedWT.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertEqual(GitRemoteParser.parseGitHubOrigin(at: mainRepo.path)?.fullName, "nocoo/demo")
        XCTAssertEqual(GitRemoteParser.parseGitHubOrigin(at: linkedWT.path)?.fullName, "nocoo/demo")
        XCTAssertNil(GitRemoteParser.parseGitHubOrigin(at: tmpDir.appendingPathComponent("missing").path))
    }

    func testHexlyIconClientMemoryPreviewAndContentHashing() async throws {
        let transport = StubHexlyTransport()
        let iconURL = "https://h.no.mt/projects/raven/icons/v1.0.0/rounded-64.png"
        let json = "{\"id\":\"raven\",\"owner\":\"nocoo\",\"repo\":\"raven\",\"title\":\"Raven\","
            + "\"icons\":{\"small\":\"\(iconURL)\",\"large\":\"\(iconURL)\"}}"
        let pngA = makeRealPNGBytes(red: 40)
        let pngB = makeRealPNGBytes(red: 220)
        transport.responses["https://hexly.ai/api/projects/nocoo/raven"] = (Data(json.utf8), 200)
        transport.responses[iconURL] = (pngA, 200)

        let client = HexlyIconClient(transport: transport)
        let iconsDir = tmpDir.appendingPathComponent("icons")

        let previewRes = await client.fetchIconPayload(owner: "nocoo", repo: "raven")
        guard case let .success(payloadA) = previewRes else { return XCTFail("Expected preview success") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: iconsDir.path))

        guard case let .success(savedA) = client.persistIconPayload(payloadA, targetSlug: "raven", iconsDir: iconsDir)
        else { return XCTFail("Expected persist success") }
        XCTAssertTrue(savedA.localIconPath.contains("raven-"))

        transport.responses[iconURL] = (pngB, 200)
        guard case let .success(savedB) = await client.fetchAndCacheIcon(
            owner: "nocoo",
            repo: "raven",
            targetSlug: "raven",
            iconsDir: iconsDir
        ) else { return XCTFail("Expected second icon cache success") }
        XCTAssertNotEqual(savedA.localIconPath, savedB.localIconPath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: savedA.localIconPath)), pngA)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: savedB.localIconPath)), pngB)
    }

    func testHexlyImageValidationAndRedirectGuard() async throws {
        let pngA = makeRealPNGBytes(red: 40)
        let corruptHeaderOnly = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(HexlyIconClient.detectImageExtension(corruptHeaderOnly), "png")
        XCTAssertNil(HexlyIconClient.validateDecodableImageExtension(corruptHeaderOnly))
        XCTAssertNotNil(HexlyIconClient.validateDecodableImageExtension(pngA))
        let webpHdr = Data([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50])
        XCTAssertEqual(HexlyIconClient.detectImageExtension(webpHdr), "webp")
        XCTAssertEqual(HexlyIconClient.detectImageExtension(Data([0xFF, 0xD8, 0xFF, 0xE0])), "jpg")
        XCTAssertEqual(HexlyIconClient.detectImageExtension(Data([0x69, 0x63, 0x6E, 0x73])), "icns")
        XCTAssertNil(HexlyIconClient.detectImageExtension(Data("text".utf8)))

        XCTAssertTrue(HexlyRedirectGuard.isAllowedURL(try XCTUnwrap(URL(string: "https://h.no.mt/a.webp"))))
        XCTAssertFalse(HexlyRedirectGuard.isAllowedURL(try XCTUnwrap(URL(string: "https://evil.example/a.webp"))))
        XCTAssertFalse(HexlyRedirectGuard.isAllowedURL(try XCTUnwrap(URL(string: "http://hexly.ai/a.webp"))))

        let transport = StubHexlyTransport()
        let iconURL = "https://h.no.mt/projects/raven/icons/corrupt.png"
        let json = "{\"id\":\"r\",\"owner\":\"nocoo\",\"repo\":\"r\",\"title\":\"R\","
            + "\"icons\":{\"small\":\"\(iconURL)\",\"large\":\"\(iconURL)\"}}"
        transport.responses["https://hexly.ai/api/projects/nocoo/r"] = (Data(json.utf8), 200)
        transport.responses[iconURL] = (corruptHeaderOnly, 200)
        let client = HexlyIconClient(transport: transport)
        if case .success = await client.fetchIconPayload(owner: "nocoo", repo: "r") {
            XCTFail("Expected corrupt image rejection")
        }
    }

    func testInspectorMonorepoSubdirTrustedScriptsAndSingleSourcePorts() throws {
        let repo = tmpDir.appendingPathComponent("mono")
        let subApp = repo.appendingPathComponent("apps/web")
        try FileManager.default.createDirectory(
            at: repo.appendingPathComponent(".git"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: subApp, withIntermediateDirectories: true)
        try "[remote \"origin\"]\n\turl = https://github.com/nocoo/mono.git\n"
            .write(to: repo.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)
        let rootPkg = "{ \"name\": \"root-monorepo\", \"scripts\": { \"build\": \"turbo build\" } }"
        try rootPkg.write(to: repo.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        let subPkg = "{ \"name\": \"web-client\", "
            + "\"scripts\": { \"build\": \"vite build\", \"dev\": \"vite --port 5173\" } }"
        try subPkg.write(to: subApp.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try Data().write(to: subApp.appendingPathComponent("bun.lock"))
        try "PORT=7024\n".write(to: subApp.appendingPathComponent(".env.local"), atomically: true, encoding: .utf8)

        let preview = ProjectRegistrationInspector.inspect(directory: subApp.path, projectRoots: [tmpDir.path])
        XCTAssertEqual(preview.rootPath, ServiceMatcher.canonicalPath(subApp.path))
        XCTAssertEqual(preview.gitRootPath, ServiceMatcher.canonicalPath(repo.path))
        XCTAssertEqual(preview.suggestedID, "web")
        XCTAssertEqual(preview.suggestedName, "web-client")
        XCTAssertEqual(preview.suggestedCommand, ["bun", "run", "dev"])
        XCTAssertEqual(preview.suggestedPorts, [5173])
        XCTAssertEqual(preview.fallbackPorts, [7024])
        XCTAssertEqual(preview.githubRepo?.fullName, "nocoo/mono")

        let buildOnlyDir = tmpDir.appendingPathComponent("build-only")
        try FileManager.default.createDirectory(at: buildOnlyDir, withIntermediateDirectories: true)
        try "{ \"scripts\": { \"build\": \"tsc\", \"clean\": \"rm -rf dist\" } }"
            .write(to: buildOnlyDir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        let buildOnlyPreview = ProjectRegistrationInspector.inspect(directory: buildOnlyDir.path)
        XCTAssertEqual(buildOnlyPreview.suggestedCommand, ["npm", "run", "start"])

        let slug = ProjectRegistrationInspector.sanitizeSlug(String(repeating: "a", count: 72))
        XCTAssertEqual(slug.count, 64)
        XCTAssertTrue(ServiceStore.isValidServiceID(slug))
    }

    fileprivate struct RavenFixture {
        let vm: LoftViewModel
        let transport: StubHexlyTransport
        let repo: URL
        let apiDir: URL
        let iconURL: String
    }

    @MainActor
    func testQuickRegisterPreservesSubdirCWDAndRejectsMultiTree() async throws {
        let fx = try makeRavenFixture()

        let group = makeMonorepoGroup(repoPath: fx.repo.path, apiPath: fx.apiDir.path)
        let reg1 = await fx.vm.quickRegisterGroup(group)
        guard case let .success(svc1) = reg1 else { return XCTFail("Expected quick register success") }
        XCTAssertEqual(fx.transport.fetchCount, 0)
        XCTAssertEqual(svc1.cwd, ServiceMatcher.canonicalPath(fx.apiDir.path))
        XCTAssertEqual(svc1.url, "https://api.dev.hexly.ai")

        let multiGroup = ServiceGroup(
            projectKey: "repo:\(fx.repo.path)",
            section: .dev,
            title: "raven",
            isOwnProject: true,
            trees: [
                makeTree(pid: 700, cwd: fx.apiDir.path, port: 8080),
                makeTree(pid: 701, cwd: fx.repo.path, port: 3000)
            ]
        )
        if case let .failure(err) = await fx.vm.quickRegisterGroup(multiGroup) {
            XCTAssertEqual(err.code, .ambiguousTarget)
        } else {
            XCTFail("Expected ambiguousTarget")
        }

        var cfg = fx.vm.config
        cfg.ui.autoFetchHexlyIcons = true
        XCTAssertNil(fx.vm.saveConfig(cfg))
        let reg2 = await fx.vm.quickRegisterGroup(group)
        guard case let .success(svc2) = reg2 else { return XCTFail("Expected second register success") }
        XCTAssertEqual(svc2.id, "raven-2")
        XCTAssertEqual(svc2.name, "Raven Proxy")
        XCTAssertTrue(svc2.logoPath?.contains("raven-2-") == true)
        XCTAssertFalse(fx.iconURL.isEmpty)
    }

    @MainActor
    func testAtomicSyncIconPreservesConcurrentEditsAndRespectsDeletes() async throws {
        let fx = try makeRavenFixture()
        let svcA = ServiceDefinition(id: "raven", name: "Raven", mode: .loft, cwd: fx.apiDir.path, command: ["bun"])
        let svcB = ServiceDefinition(id: "raven-2", name: "R2", mode: .loft, cwd: fx.apiDir.path, command: ["bun"])
        try fx.vm.context.serviceStore.create(svcA)
        try fx.vm.context.serviceStore.create(svcB)
        fx.vm.reloadConfiguration()

        let store = fx.vm.context.serviceStore
        let iconURL = fx.iconURL
        fx.transport.onFetch = { url in
            if url.absoluteString == iconURL { try? store.remove(id: "raven") }
        }
        if case let .failure(err) = await fx.vm.syncHexlyIcon(forServiceID: "raven") {
            XCTAssertEqual(err.code, .notFound)
        } else {
            XCTFail("Expected notFound when service deleted during sync")
        }
        XCTAssertNil(try store.service(id: "raven"))

        fx.transport.onFetch = { url in
            if url.absoluteString == iconURL {
                _ = try? store.mutate { reg in
                    if let idx = reg.services.firstIndex(where: { $0.id == "raven-2" }) {
                        reg.services[idx].command = ["bun", "run", "prod"]
                    }
                }
            }
        }
        guard case let .success(synced) = await fx.vm.syncHexlyIcon(forServiceID: "raven-2") else {
            return XCTFail("Expected sync success preserving concurrent edit")
        }
        XCTAssertEqual(synced.command, ["bun", "run", "prod"])

        let maxID = String(repeating: "x", count: 64)
        try fx.vm.context.serviceStore.create(
            ServiceDefinition(id: maxID, name: "Max", mode: .loft, cwd: fx.apiDir.path, command: ["bun"])
        )
        fx.vm.reloadConfiguration()
        let nextID = fx.vm.nextAvailableServiceID(base: maxID)
        XCTAssertLessThanOrEqual(nextID.count, 64)
        XCTAssertTrue(ServiceStore.isValidServiceID(nextID))
        XCTAssertNotEqual(nextID, maxID)
    }
}

private extension HexlyRegistrationTests {
    func makeRealPNGBytes(width: Int = 8, height: Int = 8, red: UInt8 = 40) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for idx in stride(from: 0, to: pixels.count, by: 4) {
            pixels[idx] = red
            pixels[idx + 1] = 120
            pixels[idx + 2] = 200
            pixels[idx + 3] = 255
        }
        let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        guard let cgImg = ctx?.makeImage() else { return Data() }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(dest, cgImg, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    @MainActor
    func makeRavenFixture() throws -> RavenFixture {
        let repo = tmpDir.appendingPathComponent("raven")
        let apiDir = repo.appendingPathComponent("apps/api")
        try FileManager.default.createDirectory(
            at: repo.appendingPathComponent(".git"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: apiDir, withIntermediateDirectories: true)
        try "[remote \"origin\"]\n\turl = git@github.com:nocoo/raven.git\n"
            .write(to: repo.appendingPathComponent(".git/config"), atomically: true, encoding: .utf8)

        let transport = StubHexlyTransport()
        let iconURL = "https://h.no.mt/projects/raven/icons/v1.0.0/rounded-64.png"
        let json = "{\"id\":\"raven\",\"owner\":\"nocoo\",\"repo\":\"raven\","
            + "\"title\":\"Raven Proxy\",\"icons\":{\"small\":\"\(iconURL)\",\"large\":\"\(iconURL)\"}}"
        transport.responses["https://hexly.ai/api/projects/nocoo/raven"] = (Data(json.utf8), 200)
        transport.responses[iconURL] = (makeRealPNGBytes(), 200)
        return RavenFixture(
            vm: makeRegistrationVM(transport: transport),
            transport: transport,
            repo: repo,
            apiDir: apiDir,
            iconURL: iconURL
        )
    }

    @MainActor
    func makeRegistrationVM(transport: StubHexlyTransport) -> LoftViewModel {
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

    func makeTree(pid: Int32, cwd: String, port: Int) -> ProcessTree {
        let node = ProcessNode(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: 501,
            startTimeEpochUs: 100,
            name: "bun",
            executablePath: "/opt/bin/bun",
            arguments: ["bun", "run", "start"],
            commandLine: "bun run start",
            cwd: cwd,
            footprintBytes: 1_000,
            cpuPercent: 0,
            listeningSockets: [ListeningSocket(port: port, addresses: ["127.0.0.1"])],
            role: .normal,
            isLeaf: true,
            children: []
        )
        return ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 1_000,
            totalCPUPercent: 0,
            listeningSockets: node.listeningSockets,
            origin: OriginInfo(kind: .terminal, label: "Terminal")
        )
    }

    func makeMonorepoGroup(repoPath: String, apiPath: String) -> ServiceGroup {
        let apiTree = makeTree(pid: 700, cwd: apiPath, port: 8080)
        let webRoute = CaddyRoute(
            host: "web.dev.hexly.ai",
            upstreamDial: "127.0.0.1:3000",
            upstreamPort: 3000,
            serverName: "s",
            routeProtocol: .https,
            scope: .local
        )
        let apiRoute = CaddyRoute(
            host: "api.dev.hexly.ai",
            upstreamDial: "127.0.0.1:8080",
            upstreamPort: 8080,
            serverName: "s",
            routeProtocol: .https,
            scope: .local
        )
        return ServiceGroup(
            projectKey: "repo:\(repoPath)",
            section: .dev,
            title: "raven",
            isOwnProject: true,
            project: ProjectInfo(rootPath: repoPath, displayName: "raven", isOwnProject: true),
            trees: [apiTree],
            listeningSockets: apiTree.listeningSockets,
            caddyRoutes: [webRoute, apiRoute]
        )
    }
}

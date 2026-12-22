import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import LoftCore

private final class StubCatalogClock: ClockProviding, @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_700_700_000)
    func nowUptimeNs() -> UInt64 { 1_000_000 }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws {}
}

private final class StubCatalogScanner: ProcessSnapshotProvider, @unchecked Sendable {
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: [], coverage: ScanCoverage(), capturedAtMonoNs: 1)
    }
}

private final class StubCatalogLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class StubCatalogSocket: SocketRPCClient, @unchecked Sendable {
    func ping() async -> Bool { false }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

private final class StubCatalogTransport: HexlyHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var responses: [String: (Data, Int)] = [:]
    var requestedURLs: [String] = []

    func fetch(url: URL, timeoutSec: TimeInterval, maxBytes: Int) async throws -> (Data, Int) {
        lock.withLock {
            requestedURLs.append(url.absoluteString)
            return responses[url.absoluteString] ?? (Data(), 404)
        }
    }
}

final class HexlyMetadataEnrichmentTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-hm-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    @MainActor
    func testURLSubdomainLookupEnrichesMetadataLogoAndPersistsCache() async throws {
        let transport = StubCatalogTransport()
        seedSignoffResponses(into: transport)
        let (vm, ctx) = makeVM(transport: transport, clock: StubCatalogClock())
        let group = makeCaddyGroup(host: "signoff.dev.hexly.ai", port: 7042, title: "signoff")

        await vm.enrichHexlyMetadata(for: [group])
        let meta = try XCTUnwrap(vm.hexlyMetadata(for: group))
        XCTAssertEqual(meta.identity.emoji, "✍️")
        XCTAssertEqual(meta.identity.preferredDescription, "开发者与 Git 活动分析")
        XCTAssertEqual(meta.identity.category, "tools")
        XCTAssertNotNil(meta.localIconPath)
        if case .customFile(let path, _) = vm.resolvedLogo(for: group) {
            XCTAssertEqual(path, meta.localIconPath)
        } else {
            XCTFail("Expected resolvedLogo to use cached hexly icon")
        }

        let countBefore = transport.requestedURLs.count
        let reloaded = LoftViewModel(context: ctx)
        let cachedMeta = try XCTUnwrap(reloaded.hexlyMetadata(for: group))
        XCTAssertEqual(cachedMeta.identity.id, "signoff-now")
        await reloaded.enrichHexlyMetadata(for: [group])
        XCTAssertEqual(transport.requestedURLs.count, countBefore)

        let unknownGroup = makeCaddyGroup(host: "ghost.dev.hexly.ai", port: 7999, title: "ghost")
        await reloaded.enrichHexlyMetadata(for: [unknownGroup])
        let afterFailCount = transport.requestedURLs.count
        await reloaded.enrichHexlyMetadata(for: [unknownGroup])
        XCTAssertEqual(transport.requestedURLs.count, afterFailCount)
    }

    func testSubdomainSlugHelpersAndDescriptionFallback() {
        XCTAssertEqual(
            HexlyMetadataLookup.slugsFromHost("signoff.dev.hexly.ai").map(\.fullName).prefix(2),
            ["nocoo/signoff", "nocoo/signoff.now"]
        )
        let idOnly = HexlyProjectIdentity(
            id: "x",
            owner: "nocoo",
            repo: "x",
            title: "x",
            smallIconURL: "",
            largeIconURL: "",
            descriptionZh: " ",
            descriptionEn: "English only"
        )
        XCTAssertEqual(idOnly.preferredDescription, "English only")
    }
}

private extension HexlyMetadataEnrichmentTests {
    func seedSignoffResponses(into transport: StubCatalogTransport) {
        let iconURL = "https://h.no.mt/signoff.png"
        let apiURL = "https://hexly.ai/api/projects/nocoo/signoff.now"
        let json = """
        {
          "id": "signoff-now",
          "owner": "nocoo",
          "repo": "signoff.now",
          "title": "signoff.now",
          "description": { "en": "Developer analytics", "zh": "开发者与 Git 活动分析" },
          "emoji": "✍️",
          "category": "tools",
          "website": "https://signoff.hexly.ai",
          "icons": { "small": "\(iconURL)", "large": "\(iconURL)" }
        }
        """
        transport.responses[apiURL] = (Data(json.utf8), 200)
        transport.responses[iconURL] = (makePNG(), 200)
    }

    func makeCaddyGroup(host: String, port: Int, title: String) -> ServiceGroup {
        let route = CaddyRoute(
            host: host,
            upstreamDial: "127.0.0.1:\(port)",
            upstreamPort: port,
            serverName: "srv0",
            routeProtocol: .https,
            scope: .local
        )
        return ServiceGroup(
            projectKey: "host:\(host)",
            section: .otherPorts,
            title: title,
            isOwnProject: false,
            trees: [],
            caddyRoutes: [route]
        )
    }

    func makePNG() -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        var px = [UInt8](repeating: 255, count: 4 * 4 * 4)
        let ctx = CGContext(
            data: &px,
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 16,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        guard let img = ctx?.makeImage() else { return Data() }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(dst, img, nil)
        CGImageDestinationFinalize(dst)
        return out as Data
    }

    @MainActor
    func makeVM(transport: StubCatalogTransport, clock: StubCatalogClock) -> (LoftViewModel, CLIRuntimeContext) {
        let paths = ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
        let launchctl = StubCatalogLaunchctl()
        let inspector = LaunchdInspector(executor: launchctl, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let resolver = ShellPathResolver()
        let term = SafeTerminator(paths: paths, clock: clock)
        let coord = ScanCoordinator(processScanner: StubCatalogScanner(), launchdInspector: inspector, clock: clock)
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
            socketClient: StubCatalogSocket(),
            pathResolver: resolver,
            clock: clock
        )
        return (LoftViewModel(context: ctx), ctx)
    }
}

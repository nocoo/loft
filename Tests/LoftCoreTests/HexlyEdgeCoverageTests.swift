import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import LoftCore

private final class StubEdgeTransport: HexlyHTTPTransport, @unchecked Sendable {
    var responses: [String: (Data, Int)] = [:]
    var errorToThrow: Error?

    func fetch(url: URL, timeoutSec: TimeInterval, maxBytes: Int) async throws -> (Data, Int) {
        if let err = errorToThrow { throw err }
        return responses[url.absoluteString] ?? (Data(), 404)
    }
}

private final class StubEdgeClock: ClockProviding, @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_700_700_000)
    func nowUptimeNs() -> UInt64 { 1_000 }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws {}
}

private final class StubEdgeScanner: ProcessSnapshotProvider, @unchecked Sendable {
    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        ProcessScanResult(processes: [], coverage: ScanCoverage(), capturedAtMonoNs: 1)
    }
}

private final class StubEdgeLaunchctl: LaunchctlExecuting, @unchecked Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }
}

private final class StubEdgeSocket: SocketRPCClient, @unchecked Sendable {
    func ping() async -> Bool { false }
    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }
}

final class HexlyEdgeCoverageTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-hedge-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testHexlyClientErrorBranchesAndRedirectDelegate() async throws {
        let transport = StubEdgeTransport()
        let client = HexlyIconClient(transport: transport)
        let iconsDir = tmpDir.appendingPathComponent("icons")

        if case let .failure(err) = await client.fetchIdentity(owner: "-bad", repo: "x") {
            XCTAssertEqual(err.code, .invalidArgs)
        } else { XCTFail("Expected invalidArgs") }

        if case let .failure(err) = await client.fetchIdentity(owner: "nocoo", repo: "missing") {
            XCTAssertEqual(err.code, .notFound)
        } else { XCTFail("Expected 404 notFound") }

        transport.responses["https://hexly.ai/api/projects/nocoo/err500"] = (Data(), 500)
        if case .success = await client.fetchIdentity(owner: "nocoo", repo: "err500") {
            XCTFail("Expected HTTP 500 failure")
        }

        let bigMeta = Data(repeating: 0x20, count: HexlyIconClient.maxMetadataBytes + 1)
        transport.responses["https://hexly.ai/api/projects/nocoo/bigmeta"] = (bigMeta, 200)
        if case .success = await client.fetchIdentity(owner: "nocoo", repo: "bigmeta") {
            XCTFail("Expected oversized metadata rejection")
        }

        let badIconJSON = "{\"id\":\"b\",\"owner\":\"nocoo\",\"repo\":\"b\",\"title\":\"B\","
            + "\"icons\":{\"small\":\"https://evil.example/a.png\",\"large\":\"\"}}"
        transport.responses["https://hexly.ai/api/projects/nocoo/b"] = (Data(badIconJSON.utf8), 200)
        if case .success = await client.fetchIconPayload(owner: "nocoo", repo: "b") {
            XCTFail("Expected untrusted icon URL failure")
        }

        let iconURL = "https://h.no.mt/i.png"
        let okJSON = "{\"id\":\"ok\",\"owner\":\"nocoo\",\"repo\":\"ok\",\"title\":\"OK\","
            + "\"icons\":{\"small\":\"\",\"large\":\"\(iconURL)\"}}"
        transport.responses["https://hexly.ai/api/projects/nocoo/ok"] = (Data(okJSON.utf8), 200)
        transport.responses[iconURL] = (Data(), 503)
        if case .success = await client.fetchIconPayload(owner: "nocoo", repo: "ok") {
            XCTFail("Expected 503 icon error")
        }
        transport.responses[iconURL] = (Data(), 200)
        if case .success = await client.fetchIconPayload(owner: "nocoo", repo: "ok") {
            XCTFail("Expected empty icon error")
        }
        transport.errorToThrow = LoftError(code: .runtimeError, message: "boom")
        let failedFetch = await client.fetchAndCacheIcon(
            owner: "nocoo",
            repo: "ok",
            targetSlug: "ok",
            iconsDir: iconsDir
        )
        if case .success = failedFetch {
            XCTFail("Expected transport error")
        }
        _ = URLSessionHexlyTransport()
    }

    func testRedirectDelegateAndLegacyUIConfigDecode() async throws {
        let guardDelegate = HexlyRedirectGuard()
        let srcURL = try XCTUnwrap(URL(string: "https://hexly.ai/a"))
        let dummyResp = HTTPURLResponse(url: srcURL, statusCode: 302, httpVersion: nil, headerFields: nil)
        let dummyTask = URLSession.shared.dataTask(with: srcURL)
        let okReq = URLRequest(url: try XCTUnwrap(URL(string: "https://h.no.mt/icon.webp")))
        let badReq = URLRequest(url: try XCTUnwrap(URL(string: "https://evil.example/icon.webp")))
        if let resp = dummyResp {
            let allowed = await guardDelegate.urlSession(
                .shared,
                task: dummyTask,
                willPerformHTTPRedirection: resp,
                newRequest: okReq
            )
            let blocked = await guardDelegate.urlSession(
                .shared,
                task: dummyTask,
                willPerformHTTPRedirection: resp,
                newRequest: badReq
            )
            XCTAssertNotNil(allowed)
            XCTAssertNil(blocked)
        }
        let legacyJSON = "{\"menuBarFormat\":\"count\",\"launchAtLogin\":false,"
            + "\"defaultSort\":\"memoryDesc\",\"logBufferLines\":1000,\"logBufferMaxBytes\":1048576}"
        let decodedUI = try JSONDecoder().decode(UIConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decodedUI.autoFetchHexlyIcons)
        XCTAssertEqual(decodedUI.defaultSort, .memoryDesc)
    }

    func testInspectorRuntimesEnvAndCaddyFallbacks() throws {
        let runners: [(marker: String, cmd: [String])] = [
            ("pnpm-lock.yaml", ["pnpm", "run", "start"]),
            ("yarn.lock", ["yarn", "start"]),
            ("Package.swift", ["swift", "run"]),
            ("go.mod", ["go", "run", "."]),
            ("Cargo.toml", ["cargo", "run"]),
            ("pyproject.toml", ["uv", "run", "python", "-m", "app"])
        ]
        for (idx, item) in runners.enumerated() {
            let dir = tmpDir.appendingPathComponent("rt-\(idx)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if item.marker.hasSuffix("yaml") || item.marker.hasSuffix("lock") {
                try "{ \"scripts\": { \"start\": \"srv\" } }"
                    .write(to: dir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
            }
            try Data().write(to: dir.appendingPathComponent(item.marker))
            let preview = ProjectRegistrationInspector.inspect(directory: dir.path)
            XCTAssertEqual(preview.suggestedCommand, item.cmd)
        }

        let caddyProj = tmpDir.appendingPathComponent("caddy-app")
        try FileManager.default.createDirectory(at: caddyProj, withIntermediateDirectories: true)
        let route = CaddyRoute(
            host: "caddyapp.dev.hexly.ai",
            upstreamDial: "127.0.0.1:4321",
            upstreamPort: 4321,
            serverName: "s",
            routeProtocol: .https,
            scope: .local
        )
        let caddyPreview = ProjectRegistrationInspector.inspect(directory: caddyProj.path, caddyRoutes: [route])
        XCTAssertEqual(caddyPreview.suggestedPorts, [4321])
        XCTAssertEqual(caddyPreview.suggestedCommand, ["bun", "run", "start"])
        XCTAssertEqual(ProjectRegistrationInspector.extractPortFromText("srv -p 9090"), 9090)
        XCTAssertEqual(ProjectRegistrationInspector.sanitizeSlug("!!!"), "service")
    }

    @MainActor
    func testViewModelPreviewPersistAndErrorPaths() async throws {
        let transport = StubEdgeTransport()
        let iconURL = "https://h.no.mt/p.png"
        let json = "{\"id\":\"p\",\"owner\":\"nocoo\",\"repo\":\"p\",\"title\":\"P\","
            + "\"icons\":{\"small\":\"\(iconURL)\",\"large\":\"\(iconURL)\"}}"
        transport.responses["https://hexly.ai/api/projects/nocoo/p"] = (Data(json.utf8), 200)
        transport.responses[iconURL] = (makePNG(), 200)
        let vm = makeVM(transport: transport)

        if case .success = await vm.fetchHexlyIconPreview(ownerRepo: "bad") { XCTFail("Expected invalidArgs") }
        guard case let .success(payload) = await vm.fetchHexlyIconPreview(ownerRepo: "nocoo/p") else {
            return XCTFail("Expected preview payload")
        }
        guard case let .success(saved) = vm.persistHexlyIcon(payload, targetSlug: "p") else {
            return XCTFail("Expected persist success")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.localIconPath))

        if case .success = await vm.fetchHexlyIcon(ownerRepo: "bad", targetSlug: "x") { XCTFail("Expected invalid") }
        guard case .success = await vm.fetchHexlyIcon(ownerRepo: "nocoo/p", targetSlug: "p") else {
            return XCTFail("Expected fetchHexlyIcon success")
        }
        let emptyGroup = ServiceGroup(projectKey: "e", section: .dev, title: "Empty", isOwnProject: true)
        if case .success = await vm.quickRegisterGroup(emptyGroup) { XCTFail("Expected notFound") }
        if case .success = await vm.syncHexlyIcon(forServiceID: "nope") { XCTFail("Expected missing service") }

        let noGitDir = tmpDir.appendingPathComponent("nogit")
        try FileManager.default.createDirectory(at: noGitDir, withIntermediateDirectories: true)
        let svc = ServiceDefinition(id: "nogit", name: "NoGit", mode: .loft, cwd: noGitDir.path, command: ["bun"])
        try vm.context.serviceStore.create(svc)
        vm.reloadConfiguration()
        if case .success = await vm.syncHexlyIcon(forServiceID: "nogit") { XCTFail("Expected no remote error") }
        guard case .success = await vm.syncHexlyIcon(forServiceID: "nogit", explicitOwnerRepo: "nocoo/p") else {
            return XCTFail("Expected explicit repo sync success")
        }
        XCTAssertEqual(vm.inspectProjectDirectory(noGitDir.path).suggestedID, "nogit")
        let keyVal = try vm.context.configStore.getValue(key: "ui.autoFetchHexlyIcons")
        XCTAssertEqual(keyVal, "false")
        let updated = try vm.context.configStore.setValue(key: "ui.autoFetchHexlyIcons", rawValue: "true")
        XCTAssertTrue(updated.ui.autoFetchHexlyIcons)
    }

    @MainActor
    func testUpdateServiceAndLifecycleActionLabels() async throws {
        let transport = StubEdgeTransport()
        let vm = makeVM(transport: transport)
        let dir = tmpDir.appendingPathComponent("edit-svc")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let svc = ServiceDefinition(id: "edit-me", name: "edit-me", mode: .loft, cwd: dir.path, command: ["bun"])
        try vm.context.serviceStore.create(svc)
        vm.reloadConfiguration()

        XCTAssertEqual(ServiceLifecycleAction.starting.progressLabel, "Starting…")
        XCTAssertEqual(ServiceLifecycleAction.restarting.progressLabel, "Restarting…")
        XCTAssertEqual(ServiceLifecycleAction.stopping.progressLabel, "Stopping…")
        XCTAssertNil(vm.lifecycleTransition(forServiceID: "edit-me"))

        var edited = svc
        edited.name = "edit-renamed"
        edited.expectedPorts = [7099]
        edited.autoStartWithLoft = true
        guard case let .success(savedEdit) = await vm.updateService(edited) else {
            return XCTFail("Expected updateService success")
        }
        XCTAssertEqual(savedEdit.name, "edit-renamed")
        XCTAssertEqual(savedEdit.expectedPorts, [7099])
        XCTAssertTrue(savedEdit.autoStartWithLoft)
        let missing = ServiceDefinition(id: "ghost", name: "g", mode: .loft, cwd: dir.path, command: ["bun"])
        if case .success = await vm.updateService(missing) { XCTFail("Expected notFound for missing service") }
    }

    func testConfigCodableEquatableCoverage() throws {
        let enc = JSONEncoder()
        let dec = JSONDecoder()
        let cfg = LoftConfig(
            scan: ScanConfig(backgroundIntervalSec: 10, foregroundIntervalSec: 3, includeSystemPorts: true),
            ownership: OwnershipConfig(projectRoots: ["~/code"], ownLaunchdPrefixes: ["com.me."]),
            caddy: CaddyConfig(enabled: false, adminURL: "http://127.0.0.1:2020", routeRefreshSec: 15),
            alerts: AlertRuleConfig(memoryWarnMB: 2048, memoryCriticalMB: 4096, cpuWarnPercent: 75),
            termination: TerminationConfig(gracefulTimeoutSec: 5, onQuitManagedPolicy: .detach),
            ui: UIConfig(menuBarFormat: .count, launchAtLogin: true, defaultSort: .memoryDesc),
            discovery: DiscoveryConfig(enabled: false, scanDirectories: ["~/p"], ignoredDirectories: ["/tmp/x"])
        )
        let roundCfg = try dec.decode(LoftConfig.self, from: try enc.encode(cfg))
        XCTAssertEqual(roundCfg, cfg)
        XCTAssertNotEqual(roundCfg, LoftConfig.default)
        XCTAssertEqual(roundCfg.scan, cfg.scan)
        XCTAssertEqual(roundCfg.ownership, cfg.ownership)
        XCTAssertEqual(roundCfg.caddy, cfg.caddy)
        XCTAssertEqual(roundCfg.alerts, cfg.alerts)
        XCTAssertEqual(roundCfg.termination, cfg.termination)
        XCTAssertEqual(roundCfg.ui, cfg.ui)
        XCTAssertEqual(roundCfg.discovery, cfg.discovery)
    }

    func testProcessModelCodableEquatableCoverage() throws {
        let enc = JSONEncoder()
        let dec = JSONDecoder()
        let sock = ListeningSocket(port: 8080, addresses: ["127.0.0.1"])
        let node = ProcessNode(
            pid: 42,
            ppid: 1,
            pgid: 42,
            uid: 501,
            startTimeEpochUs: 100,
            name: "bun",
            executablePath: "/opt/homebrew/bin/bun",
            arguments: ["run", "dev"],
            commandLine: "bun run dev",
            cwd: "/tmp/app",
            footprintBytes: 1024,
            cpuPercent: 12.5,
            listeningSockets: [sock],
            role: .normal,
            isLeaf: true,
            children: []
        )
        let tree = ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 1024,
            totalCPUPercent: 12.5,
            listeningSockets: [sock],
            origin: OriginInfo(kind: .terminal, label: "zsh")
        )
        let roundTree = try dec.decode(ProcessTree.self, from: try enc.encode(tree))
        XCTAssertEqual(roundTree, tree)
        XCTAssertEqual(roundTree.root, node)
        XCTAssertEqual(roundTree.listeningSockets, [sock])
        XCTAssertFalse(node.id.isEmpty)
        let raw = RawProcessInfo(pid: 9, ppid: 1, pgid: 9, uid: 501, comm: "demo", startTimeEpochUs: 1)
        XCTAssertEqual(raw.commandLine, "demo")
    }

    @MainActor
    func testDecoderFallbacksAndEmptyViewModelTelemetryCoverage() throws {
        let empty = Data("{}".utf8)
        XCTAssertEqual(try JSONDecoder().decode(UIConfig.self, from: empty), .default)
        XCTAssertEqual(try JSONDecoder().decode(DiscoveryConfig.self, from: empty), .default)
        XCTAssertEqual(try JSONDecoder().decode(ScanCoverage.self, from: empty), ScanCoverage())

        let vm = makeVM(transport: StubEdgeTransport())
        XCTAssertFalse(vm.hasCriticalAlert)
        XCTAssertFalse(vm.hasWarningAlert)
        XCTAssertTrue(vm.allAlerts.isEmpty)
        XCTAssertNil(vm.healthScore)
        XCTAssertEqual(vm.healthLabel, "Scanning…")
        XCTAssertEqual(vm.peakFootprintBytes, 0)
        XCTAssertEqual(vm.totalActiveCPUPercent, 0)
        XCTAssertEqual(vm.groupCount(for: .dev), 0)
        XCTAssertNil(vm.topCPUGroup)
        XCTAssertFalse(vm.context.paths.iconFileURL(for: "app", ext: "png").path.isEmpty)
        XCTAssertEqual(try vm.context.configStore.getValue(key: "scan.showNonListeningManaged"), "true")
        XCTAssertEqual(try vm.context.configStore.getValue(key: "ownership.loginPathOverride"), "null")
        XCTAssertTrue((try vm.context.configStore.getValue(key: "ownership.codingAgents")).contains("Claude"))
        XCTAssertTrue((try vm.context.configStore.getValue(key: "ownership.launchers")).contains("zsh"))
    }
}

private extension HexlyEdgeCoverageTests {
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
    func makeVM(transport: StubEdgeTransport) -> LoftViewModel {
        let paths = ConfigPaths(
            configDir: tmpDir.appendingPathComponent("cfg"),
            logDir: tmpDir.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmpDir.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmpDir.appendingPathComponent("la"),
            isCustomProfile: true
        )
        let clock = StubEdgeClock()
        let launchctl = StubEdgeLaunchctl()
        let inspector = LaunchdInspector(executor: launchctl, launchAgentsDir: paths.userLaunchAgentsDir, uid: 501)
        let resolver = ShellPathResolver()
        let term = SafeTerminator(paths: paths, clock: clock)
        let coord = ScanCoordinator(processScanner: StubEdgeScanner(), launchdInspector: inspector, clock: clock)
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
            socketClient: StubEdgeSocket(),
            pathResolver: resolver,
            clock: clock
        )
        return LoftViewModel(context: ctx)
    }
}

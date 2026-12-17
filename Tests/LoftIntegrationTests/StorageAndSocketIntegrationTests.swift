import Darwin
import Foundation
import XCTest
@testable import LoftCore

final class StorageAndSocketIntegrationTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-it-ss-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testRealSocketAndModeARunnerSpawnAndLogTail() async throws {
        let paths = try ConfigPaths.resolve(cliConfigDir: tmpDir.path, environment: [:], homeDirectory: "/Users/tester")
        let server = ControlSocketServer(paths: paths) { req in
            ControlResponse(requestId: req.requestId, ok: true, status: .completed, payload: "ok:\(req.method)")
        }
        try await server.start()
        defer { server.stop() }

        let client = ControlSocketClient(paths: paths)
        let pingOk = await client.ping()
        XCTAssertTrue(pingOk)
        let resp = try await client.send(request: ControlRequest(method: "status"), isMutation: false)
        XCTAssertEqual(resp.payload, "ok:status")

        let runner = ManagedProcessRunner(paths: paths)
        let svc = ServiceDefinition(
            id: "sleeper",
            name: "Sleeper",
            mode: .loft,
            cwd: tmpDir.path,
            command: ["/bin/sh", "-c", "echo boot-ok; sleep 30"]
        )
        let state = try runner.start(service: svc, config: .default, owner: "cli")
        guard let pid = state.pid else { return XCTFail("Missing child pid") }
        defer {
            _ = Darwin.kill(pid, SIGKILL)
            var status: Int32 = 0
            _ = waitpid(pid, &status, 0)
        }

        let deadline = Date().addingTimeInterval(3)
        var lines: [String] = []
        while Date() < deadline {
            lines = (try? ManagedProcessRunner.readLogTail(logURL: paths.modeALogURL(for: "sleeper")).lines) ?? []
            if lines.contains("boot-ok") { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(lines.contains("boot-ok"))
        XCTAssertEqual(Darwin.kill(pid, SIGTERM), 0)
    }
}

import Darwin
import Foundation
import XCTest
@testable import LoftCore

final class ScannerAndTerminatorIntegrationTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-it-st-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func spawnPythonTCPListener(portFile: URL, ignoreTerm: Bool) throws -> (pid: Int32, port: Int) {
        let script = """
        import os, signal, socket, time
        if \(ignoreTerm ? "True" : "False"):
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.bind(('127.0.0.1', 0))
        srv.listen(4)
        with open('\(portFile.path)', 'w') as f:
            f.write(str(srv.getsockname()[1]))
            f.flush()
        while True:
            time.sleep(0.2)
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", script]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let text = try? String(contentsOf: portFile, encoding: .utf8),
               let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 {
                return (proc.processIdentifier, port)
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        proc.terminate()
        throw LoftError(code: .runtimeError, message: "Timed out waiting for Python test listener")
    }

    func testRealScanAndGracefulStopThenForceTokenKill() async throws {
        let paths = try ConfigPaths.resolve(cliConfigDir: tmpDir.path, environment: [:], homeDirectory: "/Users/tester")
        let portFile1 = tmpDir.appendingPathComponent("port1.txt")
        let target1 = try spawnPythonTCPListener(portFile: portFile1, ignoreTerm: false)
        defer { _ = Darwin.kill(target1.pid, SIGKILL) }

        let scanner = DarwinProcessScanner()
        let coordinator = ScanCoordinator(
            processScanner: scanner,
            launchdInspector: LaunchdInspector(launchAgentsDir: tmpDir),
            caddyClient: CaddyClient()
        )
        let snap1 = await coordinator.runOnce(config: .default, services: [], pidStates: [:])
        let tree1 = try XCTUnwrap(snap1?.groups.flatMap(\.trees).first { $0.root.pid == target1.pid })
        XCTAssertTrue(tree1.listeningSockets.contains { $0.port == target1.port })

        let terminator = SafeTerminator(paths: paths)
        let grp1 = ServiceGroup(projectKey: "p1", section: .dev, title: "p1", isOwnProject: true, trees: [tree1])
        let res1 = try await terminator.stop(
            group: grp1,
            trees: [tree1],
            targetLabel: "port:\(target1.port)",
            config: .default
        )
        XCTAssertEqual(res1, .stopped(signaledPIDs: [target1.pid]))
        var st: Int32 = 0
        _ = waitpid(target1.pid, &st, 0)

        let portFile2 = tmpDir.appendingPathComponent("port2.txt")
        let target2 = try spawnPythonTCPListener(portFile: portFile2, ignoreTerm: true)
        defer { _ = Darwin.kill(target2.pid, SIGKILL) }
        let snap2 = await coordinator.runOnce(config: .default, services: [], pidStates: [:])
        let tree2 = try XCTUnwrap(snap2?.groups.flatMap(\.trees).first { $0.root.pid == target2.pid })
        let grp2 = ServiceGroup(projectKey: "p2", section: .dev, title: "p2", isOwnProject: true, trees: [tree2])
        let res2 = try await terminator.stop(
            group: grp2,
            trees: [tree2],
            targetLabel: "port:\(target2.port)",
            config: .default,
            timeoutOverrideSec: 1
        )
        guard case let .gracefulTimeout(token, surviving) = res2 else {
            return XCTFail("Expected gracefulTimeout, got \(res2)")
        }
        XCTAssertEqual(surviving, [target2.pid])
        let killed = try await terminator.redeemForceToken(
            tokenId: token.tokenId,
            expectedTargetLabel: "port:\(target2.port)"
        )
        XCTAssertEqual(killed, .killed(killedPIDs: [target2.pid], alreadyExitedPIDs: []))
        _ = waitpid(target2.pid, &st, 0)
    }
}

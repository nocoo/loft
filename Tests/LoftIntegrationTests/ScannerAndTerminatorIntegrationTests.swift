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

extension ScannerAndTerminatorIntegrationTests {
    private func compileTCPListenerBinary(at outputURL: URL) throws {
        let srcURL = outputURL.deletingLastPathComponent().appendingPathComponent("listener.c")
        let source = """
        #include <arpa/inet.h>
        #include <netinet/in.h>
        #include <signal.h>
        #include <stdio.h>
        #include <stdlib.h>
        #include <string.h>
        #include <sys/socket.h>
        #include <unistd.h>
        int main(int argc, char **argv) {
            if (argc < 3) return 2;
            if (strcmp(argv[2], "ignore") == 0) signal(SIGTERM, SIG_IGN);
            int fd = socket(AF_INET, SOCK_STREAM, 0);
            struct sockaddr_in addr;
            memset(&addr, 0, sizeof(addr));
            addr.sin_family = AF_INET;
            addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
            addr.sin_port = 0;
            if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) return 3;
            if (listen(fd, 4) != 0) return 4;
            socklen_t len = sizeof(addr);
            if (getsockname(fd, (struct sockaddr *)&addr, &len) != 0) return 5;
            FILE *f = fopen(argv[1], "w");
            if (!f) return 6;
            fprintf(f, "%d\\n", ntohs(addr.sin_port));
            fclose(f);
            for (;;) sleep(1);
        }
        """
        try source.write(to: srcURL, atomically: true, encoding: .utf8)
        let cc = Process()
        cc.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
        cc.arguments = [srcURL.path, "-o", outputURL.path]
        cc.standardOutput = FileHandle.nullDevice
        cc.standardError = FileHandle.nullDevice
        try cc.run()
        cc.waitUntilExit()
        guard cc.terminationStatus == 0 else {
            throw LoftError(code: .runtimeError, message: "Failed to compile C listener test binary")
        }
    }

    private func spawnUnlinkedBinaryListener(
        binURL: URL,
        portFile: URL,
        ignoreTerm: Bool
    ) throws -> (pid: Int32, port: Int) {
        let proc = Process()
        proc.executableURL = binURL
        proc.arguments = [portFile.path, ignoreTerm ? "ignore" : "term"]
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
        throw LoftError(code: .runtimeError, message: "Timed out waiting for compiled test listener")
    }

    func testUnlinkedBinaryGracefulStop() async throws {
        let rootDir = URL(fileURLWithPath: "/private/tmp/loft-it-u1-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: rootDir.path, environment: [:], homeDirectory: "/tmp")
        let pkgDir = rootDir.appendingPathComponent("pkg1")
        let binDir = pkgDir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let binURL = binDir.appendingPathComponent("workerd-sim")
        try compileTCPListenerBinary(at: binURL)

        let portFile = rootDir.appendingPathComponent("uport1.txt")
        let target = try spawnUnlinkedBinaryListener(binURL: binURL, portFile: portFile, ignoreTerm: false)
        var reaped = false
        defer {
            if !reaped {
                _ = Darwin.kill(target.pid, SIGKILL)
                var status: Int32 = 0
                _ = waitpid(target.pid, &status, 0)
            }
        }
        try FileManager.default.removeItem(at: pkgDir)

        let coordinator = ScanCoordinator(
            processScanner: DarwinProcessScanner(),
            launchdInspector: LaunchdInspector(launchAgentsDir: rootDir),
            caddyClient: CaddyClient()
        )
        let snap = await coordinator.runOnce(config: .default, services: [], pidStates: [:])
        let tree = try XCTUnwrap(snap?.groups.flatMap(\.trees).first { $0.root.pid == target.pid })
        XCTAssertEqual(tree.root.executablePath, binURL.path)
        XCTAssertEqual(tree.root.executableVnode?.isUnlinked, true)

        let grp = ServiceGroup(projectKey: "u1", section: .dev, title: "u1", isOwnProject: true, trees: [tree])
        let res = try await SafeTerminator(paths: paths).stop(
            group: grp,
            trees: [tree],
            targetLabel: "port:\(target.port)",
            config: .default
        )
        XCTAssertEqual(res, .stopped(signaledPIDs: [target.pid]))
        var st: Int32 = 0
        _ = waitpid(target.pid, &st, 0)
        reaped = true
    }

    func testUnlinkedBinaryForceTokenKill() async throws {
        let rootDir = URL(fileURLWithPath: "/private/tmp/loft-it-u2-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: rootDir.path, environment: [:], homeDirectory: "/tmp")
        let pkgDir = rootDir.appendingPathComponent("pkg2")
        let binDir = pkgDir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let binURL = binDir.appendingPathComponent("workerd-sim")
        try compileTCPListenerBinary(at: binURL)

        let portFile = rootDir.appendingPathComponent("uport2.txt")
        let target = try spawnUnlinkedBinaryListener(binURL: binURL, portFile: portFile, ignoreTerm: true)
        var reaped = false
        defer {
            if !reaped {
                _ = Darwin.kill(target.pid, SIGKILL)
                var status: Int32 = 0
                _ = waitpid(target.pid, &status, 0)
            }
        }
        try FileManager.default.removeItem(at: pkgDir)

        let coordinator = ScanCoordinator(
            processScanner: DarwinProcessScanner(),
            launchdInspector: LaunchdInspector(launchAgentsDir: rootDir),
            caddyClient: CaddyClient()
        )
        let snap = await coordinator.runOnce(config: .default, services: [], pidStates: [:])
        let tree = try XCTUnwrap(snap?.groups.flatMap(\.trees).first { $0.root.pid == target.pid })
        XCTAssertEqual(tree.root.executableVnode?.isUnlinked, true)

        let terminator = SafeTerminator(paths: paths)
        let grp = ServiceGroup(projectKey: "u2", section: .dev, title: "u2", isOwnProject: true, trees: [tree])
        let res = try await terminator.stop(
            group: grp,
            trees: [tree],
            targetLabel: "port:\(target.port)",
            config: .default,
            timeoutOverrideSec: 1
        )
        guard case let .gracefulTimeout(token, surviving) = res else {
            return XCTFail("Expected gracefulTimeout, got \(res)")
        }
        XCTAssertEqual(surviving, [target.pid])
        let killed = try await terminator.redeemForceToken(
            tokenId: token.tokenId,
            expectedTargetLabel: "port:\(target.port)"
        )
        XCTAssertEqual(killed, .killed(killedPIDs: [target.pid], alreadyExitedPIDs: []))
        var st: Int32 = 0
        _ = waitpid(target.pid, &st, 0)
        reaped = true
    }

    func testMidStopUnlinkWithIntactParentDir() async throws {
        let rootDir = URL(fileURLWithPath: "/private/tmp/loft-it-u3-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: rootDir.path, environment: [:], homeDirectory: "/tmp")

        let midBin = rootDir.appendingPathComponent("mid-unlink-sim")
        try compileTCPListenerBinary(at: midBin)
        let midTarget = try spawnUnlinkedBinaryListener(
            binURL: midBin,
            portFile: rootDir.appendingPathComponent("mid.txt"),
            ignoreTerm: false
        )
        var midReaped = false
        defer {
            if !midReaped {
                _ = Darwin.kill(midTarget.pid, SIGKILL)
                var status: Int32 = 0
                _ = waitpid(midTarget.pid, &status, 0)
            }
        }
        let coordinator = ScanCoordinator(
            processScanner: DarwinProcessScanner(),
            launchdInspector: LaunchdInspector(launchAgentsDir: rootDir),
            caddyClient: CaddyClient()
        )
        let midSnap = await coordinator.runOnce(config: .default, services: [], pidStates: [:])
        let midTree = try XCTUnwrap(midSnap?.groups.flatMap(\.trees).first { $0.root.pid == midTarget.pid })
        XCTAssertNil(midTree.root.executableVnode)
        try FileManager.default.removeItem(at: midBin)
        let midGrp = ServiceGroup(projectKey: "m", section: .dev, title: "m", isOwnProject: true, trees: [midTree])
        let midRes = try await SafeTerminator(paths: paths).stop(
            group: midGrp,
            trees: [midTree],
            targetLabel: "port:\(midTarget.port)",
            config: .default
        )
        XCTAssertEqual(midRes, .stopped(signaledPIDs: [midTarget.pid]))
        var st: Int32 = 0
        _ = waitpid(midTarget.pid, &st, 0)
        midReaped = true
    }

    func testUnlinkedAppBundleRemainsProtected() async throws {
        let rootDir = URL(fileURLWithPath: "/private/tmp/loft-it-u4-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: rootDir.path, environment: [:], homeDirectory: "/tmp")

        let appDir = rootDir.appendingPathComponent("FakeApp.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        let appBin = appDir.appendingPathComponent("FakeApp")
        try compileTCPListenerBinary(at: appBin)
        let appTarget = try spawnUnlinkedBinaryListener(
            binURL: appBin,
            portFile: rootDir.appendingPathComponent("app.txt"),
            ignoreTerm: false
        )
        defer {
            _ = Darwin.kill(appTarget.pid, SIGKILL)
            var status: Int32 = 0
            _ = waitpid(appTarget.pid, &status, 0)
        }
        try FileManager.default.removeItem(at: rootDir.appendingPathComponent("FakeApp.app"))
        let coordinator = ScanCoordinator(
            processScanner: DarwinProcessScanner(),
            launchdInspector: LaunchdInspector(launchAgentsDir: rootDir),
            caddyClient: CaddyClient()
        )
        let appSnap = await coordinator.runOnce(config: .default, services: [], pidStates: [:])
        let appTree = try XCTUnwrap(appSnap?.groups.flatMap(\.trees).first { $0.root.pid == appTarget.pid })
        XCTAssertEqual(appTree.root.role, .nonLauncherAppBundle)
        let appGrp = ServiceGroup(
            projectKey: "a",
            section: .otherPorts,
            title: "a",
            isOwnProject: false,
            trees: [appTree]
        )
        do {
            _ = try await SafeTerminator(paths: paths).stop(
                group: appGrp,
                trees: [appTree],
                targetLabel: "port:\(appTarget.port)",
                config: .default
            )
            XCTFail("Expected unlinked .app bundle to remain protected")
        } catch let err as LoftError {
            XCTAssertEqual(err.code, .targetProtected)
        }
    }
}

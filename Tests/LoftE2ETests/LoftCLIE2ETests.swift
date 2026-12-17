import Darwin
import Foundation
import XCTest

final class LoftCLIE2ETests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-e2e-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    private func resolveLoftBinary() throws -> URL {
        if let envPath = ProcessInfo.processInfo.environment["LOFT_BIN"],
           FileManager.default.isExecutableFile(atPath: envPath) {
            return URL(fileURLWithPath: envPath)
        }
        let cwd = FileManager.default.currentDirectoryPath
        for rel in [".build/release/loft", ".build/debug/loft", ".build/out/Products/Release/loft",
                    ".build/out/Products/Debug/loft"] {
            let candidate = URL(fileURLWithPath: cwd).appendingPathComponent(rel)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        throw XCTSkip("loft binary not found; set LOFT_BIN or run swift build")
    }

    private struct E2EResult {
        let code: Int32
        let out: String
        let err: String
    }

    private final class PipeBox: @unchecked Sendable {
        var data = Data()
    }

    private func runLoft(_ args: [String], configDir: String? = nil) throws -> E2EResult {
        let bin = try resolveLoftBinary()
        let proc = Process()
        proc.executableURL = bin
        var fullArgs = args
        if let configDir {
            fullArgs.insert(contentsOf: ["--config-dir", configDir], at: 0)
        }
        proc.arguments = fullArgs
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        proc.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exited.signal() }
        try proc.run()

        let outBox = PipeBox()
        let errBox = PipeBox()
        let drained = DispatchGroup()
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }

        if exited.wait(timeout: .now() + 20.0) == .timedOut {
            proc.terminate()
            XCTFail("Timed out waiting for loft \(fullArgs.joined(separator: " "))")
        }
        XCTAssertEqual(drained.wait(timeout: .now() + 2.0), .success)
        let out = String(data: outBox.data, encoding: .utf8) ?? ""
        let err = String(data: errBox.data, encoding: .utf8) ?? ""
        return E2EResult(code: proc.terminationStatus, out: out, err: err)
    }

    private func spawnDetachedListener(portFile: URL, ignoreTerm: Bool) throws -> (pid: Int32, port: Int) {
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
        _ = try runLoft([
            "add", "--id", "tmp-holder", "--cwd", tmpDir.path, "--json",
            "--", "/usr/bin/python3", "-c", script
        ], configDir: tmpDir.path)
        let start = try runLoft(["start", "tmp-holder", "--json"], configDir: tmpDir.path)
        let startObj = try JSONSerialization.jsonObject(with: Data(start.out.utf8)) as? [String: Any]
        let childPID = Int32(((startObj?["data"] as? [String: Any])?["pid"] as? Int) ?? 0)
        _ = try runLoft(["rm", "tmp-holder", "--yes", "--json"], configDir: tmpDir.path)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let raw = try? String(contentsOf: portFile, encoding: .utf8),
               let port = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0, childPID > 0 {
                return (childPID, port)
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        if childPID > 0 { _ = Darwin.kill(childPID, SIGKILL) }
        throw NSError(domain: "LoftE2E", code: 1, userInfo: [NSLocalizedDescriptionKey: "Listener timeout"])
    }

    func testStandaloneAndIntrospectionCommandsE2E() throws {
        XCTAssertEqual(try runLoft(["--version"]).code, 0)
        XCTAssertTrue(try runLoft(["--help"]).out.contains("loft --skill"))
        XCTAssertTrue(try runLoft(["--skill"]).out.contains("Decision Tree"))
        for target in ["config", "services", "output"] {
            XCTAssertEqual(try runLoft(["schema", "--target", target]).code, 0)
        }

        let cfgSet = try runLoft(["config", "set", "alerts.memoryWarnMB", "2048", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(cfgSet.code, 0)
        let cfgGet = try runLoft(["config", "get", "alerts.memoryWarnMB"], configDir: tmpDir.path)
        XCTAssertEqual(cfgGet.out.trimmingCharacters(in: .whitespacesAndNewlines), "2048")
        XCTAssertEqual(try runLoft(["ls", "--json"], configDir: tmpDir.path).code, 0)
        let doc = try runLoft(["doctor", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(doc.code, 0)
        XCTAssertTrue(doc.out.contains("\"healthy\""))
    }

    func testExitCodes1To3AndModeAJourneyE2E() throws {
        XCTAssertEqual(try runLoft(["inspect", "id:missing", "--json"], configDir: tmpDir.path).code, 1)
        XCTAssertEqual(try runLoft(["kill", "--yes"], configDir: tmpDir.path).code, 2)
        XCTAssertEqual(try runLoft(["clean", "--agent-idle", "4h", "--json"], configDir: tmpDir.path).code, 2)

        let longDir = "/tmp/loft-too-long-" + String(repeating: "x", count: 100)
        let badDoc = try runLoft(["doctor", "--json"], configDir: longDir)
        XCTAssertTrue(badDoc.out.contains("\"socketPathValid\" : false"))

        let add = try runLoft([
            "add", "--id", "sleeper", "--cwd", tmpDir.path, "--json",
            "--", "/usr/bin/python3", "-c", "import time; print('ready', flush=True); time.sleep(30)"
        ], configDir: tmpDir.path)
        XCTAssertEqual(add.code, 0)
        XCTAssertEqual(try runLoft([
            "add", "--id", "sleeper", "--cwd", tmpDir.path, "--json", "--", "/usr/bin/python3"
        ], configDir: tmpDir.path).code, 2)

        let start = try runLoft(["start", "sleeper", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(start.code, 0)
        let startObj = try JSONSerialization.jsonObject(with: Data(start.out.utf8)) as? [String: Any]
        let childPID = Int32(((startObj?["data"] as? [String: Any])?["pid"] as? Int) ?? 0)
        XCTAssertGreaterThan(childPID, 0)
        defer { if childPID > 0 { _ = Darwin.kill(childPID, SIGKILL) } }

        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(try runLoft(["logs", "sleeper", "-n", "10", "--json"], configDir: tmpDir.path).code, 0)
        XCTAssertEqual(try runLoft(["stop", "id:sleeper", "--json"], configDir: tmpDir.path).code, 0)
        XCTAssertEqual(try runLoft(["rm", "sleeper", "--yes", "--json"], configDir: tmpDir.path).code, 0)

        _ = try runLoft(["add", "--id", "sys", "--cwd", tmpDir.path, "--", "/bin/sleep", "30"], configDir: tmpDir.path)
        let stSys = try runLoft(["start", "sys", "--json"], configDir: tmpDir.path)
        let sysObj = try JSONSerialization.jsonObject(with: Data(stSys.out.utf8)) as? [String: Any]
        let sysPID = Int32(((sysObj?["data"] as? [String: Any])?["pid"] as? Int) ?? 0)
        defer { if sysPID > 0 { _ = Darwin.kill(sysPID, SIGKILL) } }
        let stopProtected = try runLoft(["stop", "id:sys", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(stopProtected.code, 3)
        XCTAssertTrue(stopProtected.out.contains("TARGET_PROTECTED"))
        _ = try runLoft(["rm", "sys", "--yes", "--json"], configDir: tmpDir.path)
    }

    func testExitCodes4And5SavePromoteDryRunAndForceKillE2E() throws {
        let portFile = tmpDir.appendingPathComponent("p1.txt")
        let holder = try spawnDetachedListener(portFile: portFile, ignoreTerm: true)
        defer { _ = Darwin.kill(holder.pid, SIGKILL) }

        XCTAssertEqual(try runLoft(["inspect", "port:\(holder.port)", "--json"], configDir: tmpDir.path).code, 0)
        XCTAssertEqual(
            try runLoft(["save", "port:\(holder.port)", "--id", "savedsvc", "--json"], configDir: tmpDir.path).code,
            0
        )
        let dryProm = try runLoft(["promote", "savedsvc", "--dry-run", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(dryProm.code, 0)
        XCTAssertTrue(dryProm.out.contains("com.loft.service.savedsvc"))

        XCTAssertEqual(try runLoft([
            "add", "--id", "conflict", "--cwd", tmpDir.path, "--port", "\(holder.port)", "--json",
            "--", "/usr/bin/python3", "-c", "import time; time.sleep(5)"
        ], configDir: tmpDir.path).code, 0)
        XCTAssertEqual(try runLoft(["start", "conflict", "--json"], configDir: tmpDir.path).code, 5)
        XCTAssertEqual(try runLoft(["restart", "conflict", "--json"], configDir: tmpDir.path).code, 5)

        let timeoutStop = try runLoft(
            ["stop", "port:\(holder.port)", "--timeout", "1", "--json"],
            configDir: tmpDir.path
        )
        XCTAssertEqual(timeoutStop.code, 4)
        let stopObj = try JSONSerialization.jsonObject(with: Data(timeoutStop.out.utf8)) as? [String: Any]
        let token = ((stopObj?["data"] as? [String: Any])?["forceToken"] as? String) ?? ""
        XCTAssertFalse(token.isEmpty)
        XCTAssertEqual(
            try runLoft(["kill", "--force-token", token, "--yes", "--json"], configDir: tmpDir.path).code,
            0
        )
    }
}

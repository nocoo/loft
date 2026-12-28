import Darwin
import Foundation
import XCTest

private enum LoftE2EHarness {
    struct E2EResult {
        let code: Int32
        let out: String
        let err: String
    }

    private final class PipeBox: @unchecked Sendable {
        var data = Data()
    }

    static func makeTmpDir() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/loft-e2e-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func resolveLoftBinary() throws -> URL {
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

    static func runLoft(_ args: [String], configDir: String? = nil) throws -> E2EResult {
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

    static func resolveUserPythonPath() throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-c", "import os, sys; print(os.path.realpath(sys.executable))"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        try proc.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let path = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard proc.terminationStatus == 0, !path.isEmpty, FileManager.default.isExecutableFile(atPath: path) else {
            throw NSError(domain: "LoftE2E", code: 2, userInfo: [NSLocalizedDescriptionKey: "python3 unavailable"])
        }
        return path
    }

    static func waitForLogOutput(service: String, needle: String, configDir: String, timeout: TimeInterval = 5) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let res = try runLoft(["logs", service, "-n", "10", "--json"], configDir: configDir)
            if res.code == 0, res.out.contains(needle) { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        XCTFail("Timed out waiting for '\(needle)' in logs for '\(service)'")
    }

    static func spawnDetachedListener(portFile: URL, ignoreTerm: Bool) throws -> (pid: Int32, port: Int) {
        let pythonPath = try resolveUserPythonPath()
        let script = """
        import os, signal, socket, time
        if os.fork() > 0:
            os._exit(0)
        os.setsid()
        if \(ignoreTerm ? "True" : "False"):
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.bind(('127.0.0.1', 0))
        srv.listen(4)
        with open('\(portFile.path)', 'w') as fh:
            fh.write(f'{os.getpid()}:{srv.getsockname()[1]}')
            fh.flush()
        while True:
            time.sleep(0.2)
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pythonPath)
        proc.arguments = ["-c", script]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.standardInput = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let raw = try? String(contentsOf: portFile, encoding: .utf8) {
                let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
                if parts.count == 2, let pid = Int32(parts[0]), let port = Int(parts[1]), pid > 0, port > 0 {
                    return (pid, port)
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw NSError(domain: "LoftE2E", code: 1, userInfo: [NSLocalizedDescriptionKey: "Listener timeout"])
    }
}

final class LoftCLIStandaloneE2ETests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = try LoftE2EHarness.makeTmpDir()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testStandaloneAndIntrospectionCommandsE2E() throws {
        XCTAssertEqual(try LoftE2EHarness.runLoft(["--version"]).code, 0)
        XCTAssertTrue(try LoftE2EHarness.runLoft(["--help"]).out.contains("loft --skill"))
        XCTAssertTrue(try LoftE2EHarness.runLoft(["--skill"]).out.contains("Decision Tree"))
        for target in ["config", "services", "output"] {
            XCTAssertEqual(try LoftE2EHarness.runLoft(["schema", "--target", target]).code, 0)
        }

        let cfgSet = try LoftE2EHarness.runLoft(
            ["config", "set", "alerts.memoryWarnMB", "2048", "--json"],
            configDir: tmpDir.path
        )
        XCTAssertEqual(cfgSet.code, 0)
        let cfgGet = try LoftE2EHarness.runLoft(["config", "get", "alerts.memoryWarnMB"], configDir: tmpDir.path)
        XCTAssertEqual(cfgGet.out.trimmingCharacters(in: .whitespacesAndNewlines), "2048")
        XCTAssertEqual(try LoftE2EHarness.runLoft(["ls", "--json"], configDir: tmpDir.path).code, 0)
        let doc = try LoftE2EHarness.runLoft(["doctor", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(doc.code, 0)
        XCTAssertTrue(doc.out.contains("\"healthy\""))
    }
}

final class LoftCLIModeAJourneyE2ETests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = try LoftE2EHarness.makeTmpDir()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testExitCodes1To3AndModeAJourneyE2E() throws {
        XCTAssertEqual(try LoftE2EHarness.runLoft(["inspect", "id:missing", "--json"], configDir: tmpDir.path).code, 1)
        XCTAssertEqual(try LoftE2EHarness.runLoft(["kill", "--yes"], configDir: tmpDir.path).code, 2)
        XCTAssertEqual(
            try LoftE2EHarness.runLoft(["clean", "--agent-idle", "4h", "--json"], configDir: tmpDir.path).code,
            2
        )

        let longDir = "/tmp/loft-too-long-" + String(repeating: "x", count: 100)
        let badDoc = try LoftE2EHarness.runLoft(["doctor", "--json"], configDir: longDir)
        XCTAssertTrue(badDoc.out.contains("\"socketPathValid\" : false"))

        let pythonPath = try LoftE2EHarness.resolveUserPythonPath()
        let add = try LoftE2EHarness.runLoft([
            "add", "--id", "sleeper", "--cwd", tmpDir.path, "--json",
            "--", pythonPath, "-c", "import time; print('ready', flush=True); time.sleep(30)"
        ], configDir: tmpDir.path)
        XCTAssertEqual(add.code, 0)
        XCTAssertEqual(try LoftE2EHarness.runLoft([
            "add", "--id", "sleeper", "--cwd", tmpDir.path, "--json", "--", pythonPath
        ], configDir: tmpDir.path).code, 2)

        let start = try LoftE2EHarness.runLoft(["start", "sleeper", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(start.code, 0)
        let startObj = try JSONSerialization.jsonObject(with: Data(start.out.utf8)) as? [String: Any]
        let childPID = Int32(((startObj?["data"] as? [String: Any])?["pid"] as? Int) ?? 0)
        XCTAssertGreaterThan(childPID, 0)
        defer { if childPID > 0 { _ = Darwin.kill(childPID, SIGKILL) } }

        try LoftE2EHarness.waitForLogOutput(service: "sleeper", needle: "ready", configDir: tmpDir.path)
        XCTAssertEqual(try LoftE2EHarness.runLoft(["stop", "id:sleeper", "--json"], configDir: tmpDir.path).code, 0)
        XCTAssertEqual(
            try LoftE2EHarness.runLoft(["rm", "sleeper", "--yes", "--json"], configDir: tmpDir.path).code,
            0
        )

        _ = try LoftE2EHarness.runLoft(
            ["add", "--id", "sys", "--cwd", tmpDir.path, "--", "/bin/sleep", "30"],
            configDir: tmpDir.path
        )
        let stSys = try LoftE2EHarness.runLoft(["start", "sys", "--json"], configDir: tmpDir.path)
        let sysObj = try JSONSerialization.jsonObject(with: Data(stSys.out.utf8)) as? [String: Any]
        let sysPID = Int32(((sysObj?["data"] as? [String: Any])?["pid"] as? Int) ?? 0)
        defer { if sysPID > 0 { _ = Darwin.kill(sysPID, SIGKILL) } }
        let stopProtected = try LoftE2EHarness.runLoft(["stop", "id:sys", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(stopProtected.code, 3)
        XCTAssertTrue(stopProtected.out.contains("TARGET_PROTECTED"))
        _ = try LoftE2EHarness.runLoft(["rm", "sys", "--yes", "--json"], configDir: tmpDir.path)
    }
}

final class LoftCLISavePromoteAndKillE2ETests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = try LoftE2EHarness.makeTmpDir()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testExitCodes4And5SavePromoteDryRunAndForceKillE2E() throws {
        let portFile = tmpDir.appendingPathComponent("p1.txt")
        let holder = try LoftE2EHarness.spawnDetachedListener(portFile: portFile, ignoreTerm: true)
        defer { _ = Darwin.kill(holder.pid, SIGKILL) }

        XCTAssertEqual(
            try LoftE2EHarness.runLoft(["inspect", "port:\(holder.port)", "--json"], configDir: tmpDir.path).code,
            0
        )
        XCTAssertEqual(
            try LoftE2EHarness.runLoft(
                ["save", "port:\(holder.port)", "--id", "savedsvc", "--json"],
                configDir: tmpDir.path
            ).code,
            0
        )
        let dryProm = try LoftE2EHarness.runLoft(
            ["promote", "savedsvc", "--dry-run", "--json"],
            configDir: tmpDir.path
        )
        XCTAssertEqual(dryProm.code, 0)
        XCTAssertTrue(dryProm.out.contains("com.loft.service.savedsvc"))

        let pythonPath = try LoftE2EHarness.resolveUserPythonPath()
        XCTAssertEqual(try LoftE2EHarness.runLoft([
            "add", "--id", "conflict", "--cwd", tmpDir.path, "--port", "\(holder.port)", "--json",
            "--", pythonPath, "-c", "import time; time.sleep(5)"
        ], configDir: tmpDir.path).code, 0)
        XCTAssertEqual(try LoftE2EHarness.runLoft(["start", "conflict", "--json"], configDir: tmpDir.path).code, 5)
        XCTAssertEqual(try LoftE2EHarness.runLoft(["restart", "conflict", "--json"], configDir: tmpDir.path).code, 5)

        let timeoutStop = try LoftE2EHarness.runLoft(
            ["stop", "port:\(holder.port)", "--timeout", "1", "--json"],
            configDir: tmpDir.path
        )
        XCTAssertEqual(timeoutStop.code, 4)
        let stopObj = try JSONSerialization.jsonObject(with: Data(timeoutStop.out.utf8)) as? [String: Any]
        let token = ((stopObj?["data"] as? [String: Any])?["forceToken"] as? String) ?? ""
        XCTAssertFalse(token.isEmpty)
        let forceKill = try LoftE2EHarness.runLoft(
            ["kill", "--force-token", token, "--yes", "--json"],
            configDir: tmpDir.path
        )
        XCTAssertEqual(forceKill.code, 0)
    }
}

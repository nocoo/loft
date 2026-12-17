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
        _ = drained.wait(timeout: .now() + 2.0)
        let out = String(data: outBox.data, encoding: .utf8) ?? ""
        let err = String(data: errBox.data, encoding: .utf8) ?? ""
        return E2EResult(code: proc.terminationStatus, out: out, err: err)
    }

    func testStandaloneAndIntrospectionCommandsE2E() throws {
        let ver = try runLoft(["--version"])
        XCTAssertEqual(ver.code, 0)
        XCTAssertTrue(ver.out.contains("loft "))

        let help = try runLoft(["--help"])
        XCTAssertEqual(help.code, 0)
        XCTAssertTrue(help.out.contains("loft --skill"))

        let skill = try runLoft(["--skill"])
        XCTAssertEqual(skill.code, 0)
        XCTAssertTrue(skill.out.contains("Decision Tree"))

        let schema = try runLoft(["schema", "--target", "config"])
        XCTAssertEqual(schema.code, 0)
        XCTAssertTrue(schema.out.contains("LoftConfig"))

        let cfgSet = try runLoft(["config", "set", "alerts.memoryWarnMB", "2048", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(cfgSet.code, 0)
        let cfgGet = try runLoft(["config", "get", "alerts.memoryWarnMB"], configDir: tmpDir.path)
        XCTAssertEqual(cfgGet.out.trimmingCharacters(in: .whitespacesAndNewlines), "2048")

        let ls = try runLoft(["ls", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(ls.code, 0)
        let doc = try runLoft(["doctor", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(doc.code, 0)
        XCTAssertTrue(doc.out.contains("\"healthy\""))
    }

    func testServiceLifecycleKillGuardAndLongSocketPathE2E() throws {
        let missingTokenKill = try runLoft(["kill", "--yes"], configDir: tmpDir.path)
        XCTAssertEqual(missingTokenKill.code, 2)

        let longDir = "/tmp/loft-too-long-" + String(repeating: "x", count: 100)
        let badPath = try runLoft(["config", "path"], configDir: longDir)
        XCTAssertEqual(badPath.code, 0)
        let badDoc = try runLoft(["doctor", "--json"], configDir: longDir)
        XCTAssertEqual(badDoc.code, 0)
        XCTAssertTrue(badDoc.out.contains("\"socketPathValid\" : false"))

        let add = try runLoft(
            [
                "add", "--id", "sleeper", "--cwd", tmpDir.path, "--json",
                "--", "/usr/bin/python3", "-c", "import time; time.sleep(30)"
            ],
            configDir: tmpDir.path
        )
        XCTAssertEqual(add.code, 0)

        let start = try runLoft(["start", "sleeper", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(start.code, 0)
        let startObj = try JSONSerialization.jsonObject(with: Data(start.out.utf8)) as? [String: Any]
        let childPID = Int32(((startObj?["data"] as? [String: Any])?["pid"] as? Int) ?? 0)
        XCTAssertGreaterThan(childPID, 0)
        defer { if childPID > 0 { _ = Darwin.kill(childPID, SIGKILL) } }

        let lsManaged = try runLoft(["ls", "--managed", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(lsManaged.code, 0)
        XCTAssertTrue(lsManaged.out.contains("sleeper"))

        let stop = try runLoft(["stop", "id:sleeper", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(stop.code, 0)

        let rm = try runLoft(["rm", "sleeper", "--yes", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(rm.code, 0)

        let addProtected = try runLoft(
            ["add", "--id", "sys-sleep", "--cwd", tmpDir.path, "--json", "--", "/bin/sleep", "30"],
            configDir: tmpDir.path
        )
        XCTAssertEqual(addProtected.code, 0)
        let startProtected = try runLoft(["start", "sys-sleep", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(startProtected.code, 0)
        let startProtectedObj = try JSONSerialization.jsonObject(with: Data(startProtected.out.utf8)) as? [String: Any]
        let protectedPID = Int32(((startProtectedObj?["data"] as? [String: Any])?["pid"] as? Int) ?? 0)
        XCTAssertGreaterThan(protectedPID, 0)
        defer { if protectedPID > 0 { _ = Darwin.kill(protectedPID, SIGKILL) } }

        let stopProtected = try runLoft(["stop", "id:sys-sleep", "--json"], configDir: tmpDir.path)
        XCTAssertEqual(stopProtected.code, 3)
        XCTAssertTrue(stopProtected.out.contains("TARGET_PROTECTED"))
        _ = try runLoft(["rm", "sys-sleep", "--yes", "--json"], configDir: tmpDir.path)
    }
}

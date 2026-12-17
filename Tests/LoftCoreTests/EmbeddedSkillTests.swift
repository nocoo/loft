import Foundation
import XCTest
@testable import LoftCore

final class EmbeddedSkillTests: XCTestCase {
    func testEmbeddedSkillMarkdownContainsCoreProtocol() {
        let md = EmbeddedSkill.markdown
        XCTAssertFalse(md.isEmpty)
        XCTAssertTrue(md.contains("loft ls --json"))
        XCTAssertTrue(md.contains("loft stop port:7070 --json"))
        XCTAssertTrue(md.contains("loft kill --force-token <token>"))
        XCTAssertTrue(md.contains("TARGET_PROTECTED"))
        XCTAssertTrue(md.contains("GRACEFUL_TIMEOUT"))
        XCTAssertTrue(md.contains("PORT_CONFLICT"))
    }

    func testJSONSchemasAreValidAndCoverCommandPayloads() throws {
        for target in ["config", "services", "output"] {
            let raw = try XCTUnwrap(EmbeddedSkill.jsonSchema(for: target))
            let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            XCTAssertEqual(obj?["type"] as? String, "object")
        }
        XCTAssertNil(EmbeddedSkill.jsonSchema(for: "unknown"))

        let outputRaw = try XCTUnwrap(EmbeddedSkill.jsonSchema(for: "output"))
        let outputSchema = try JSONSerialization.jsonObject(with: Data(outputRaw.utf8)) as? [String: Any]
        let defs = outputSchema?["$defs"] as? [String: Any]
        for key in ["ListData", "InspectData", "CleanData", "DoctorReport", "CaddyStatus", "LogTailResult"] {
            XCTAssertNotNil(defs?[key], "Missing $defs.\(key) in output schema")
        }
    }

    func testRealCommandJSONOutputsMatchDeclaredSchemaContracts() async throws {
        let tmp = URL(fileURLWithPath: "/tmp/loft-sc-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let paths = ConfigPaths(
            configDir: tmp.appendingPathComponent("cfg"),
            logDir: tmp.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmp.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmp.appendingPathComponent("la"),
            isCustomProfile: true
        )
        let ctx = CLIRuntimeContext.live(paths: paths)
        for args in [
            ["ls", "--no-caddy", "--json"],
            ["alerts", "--json"],
            ["caddy", "status", "--json"],
            ["doctor", "--json"],
            ["clean", "--agent-idle", "4h", "--by-uptime", "--dry-run", "--json"]
        ] {
            let res = await CLIApplication.execute(arguments: args) { _ in ctx }
            XCTAssertEqual(res.exitCode, 0, "Command \(args) failed: \(res.stderr)")
            let root = try JSONSerialization.jsonObject(with: Data(res.stdout.utf8)) as? [String: Any]
            XCTAssertEqual(root?["ok"] as? Bool, true)
            XCTAssertNotNil(root?["command"] as? String)
            XCTAssertNotNil(root?["generatedAt"] as? String)
            XCTAssertNotNil(root?["data"])
        }
    }
}

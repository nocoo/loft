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
        for key in ["ListData", "InspectData", "CleanData", "DoctorReport", "CaddyStatus", "ServiceDefinition"] {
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
        let rawOutput = try XCTUnwrap(EmbeddedSkill.jsonSchema(for: "output"))
        let schemaObj = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(rawOutput.utf8)) as? [String: Any]
        )
        let defs = try XCTUnwrap(schemaObj["$defs"] as? [String: Any])

        try await assertMatches(args: ["ls", "--no-caddy", "--json"], defName: "ListData", defs: defs, ctx: ctx)
        try await assertMatches(args: ["caddy", "status", "--json"], defName: "CaddyStatus", defs: defs, ctx: ctx)
        try await assertMatches(args: ["doctor", "--json"], defName: "DoctorReport", defs: defs, ctx: ctx)
        try await assertMatches(
            args: ["clean", "--agent-idle", "4h", "--by-uptime", "--dry-run", "--json"],
            defName: "CleanData",
            defs: defs,
            ctx: ctx
        )
        try await assertMatches(
            args: ["add", "--id", "s1", "--cwd", tmp.path, "--json", "--", "/usr/bin/true"],
            defName: "ServiceDefinition",
            defs: defs,
            ctx: ctx
        )
        try await assertMatches(args: ["logs", "s1", "--json"], defName: "LogTailResult", defs: defs, ctx: ctx)
        try await assertMatches(args: ["rm", "s1", "--yes", "--json"], defName: "RemoveResult", defs: defs, ctx: ctx)
    }

    private func assertMatches(
        args: [String],
        defName: String,
        defs: [String: Any],
        ctx: CLIRuntimeContext
    ) async throws {
        let res = await CLIApplication.execute(arguments: args) { _ in ctx }
        XCTAssertEqual(res.exitCode, 0, "Command \(args) failed: \(res.stderr)")
        let env = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(res.stdout.utf8)) as? [String: Any]
        )
        XCTAssertEqual(env["ok"] as? Bool, true)
        XCTAssertNotNil(env["command"] as? String)
        XCTAssertNotNil(env["generatedAt"] as? String)
        let data = try XCTUnwrap(env["data"])
        try validateObject(data, againstDef: defName, defs: defs)
    }

    private func validateObject(_ value: Any, againstDef name: String, defs: [String: Any]) throws {
        let schema = try XCTUnwrap(defs[name] as? [String: Any])
        let dict = try XCTUnwrap(value as? [String: Any], "Expected object for \(name)")
        for req in schema["required"] as? [String] ?? [] {
            XCTAssertNotNil(dict[req], "Missing required key '\(req)' in \(name)")
        }
        let props = schema["properties"] as? [String: Any] ?? [:]
        for (key, propRaw) in props {
            guard let prop = propRaw as? [String: Any], let val = dict[key] else { continue }
            if let ref = prop["$ref"] as? String, ref.hasPrefix("#/$defs/") {
                try validateObject(val, againstDef: String(ref.dropFirst("#/$defs/".count)), defs: defs)
            } else if prop["type"] as? String == "array" {
                XCTAssertTrue(val is [Any], "Expected array for \(name).\(key)")
            } else if prop["type"] as? String == "boolean" {
                XCTAssertTrue(val is Bool, "Expected boolean for \(name).\(key)")
            } else if prop["type"] as? String == "string" {
                XCTAssertTrue(val is String, "Expected string for \(name).\(key)")
            } else if prop["type"] as? String == "integer" {
                XCTAssertTrue(val is NSNumber, "Expected integer for \(name).\(key)")
            }
        }
    }
}

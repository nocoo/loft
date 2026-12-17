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

    func testJSONSchemasAreValidJSON() throws {
        for target in ["config", "services", "output"] {
            let raw = try XCTUnwrap(EmbeddedSkill.jsonSchema(for: target))
            let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            XCTAssertEqual(obj?["type"] as? String, "object")
        }
        XCTAssertNil(EmbeddedSkill.jsonSchema(for: "unknown"))
    }
}

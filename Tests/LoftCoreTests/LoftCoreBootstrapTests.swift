import XCTest
@testable import LoftCore

final class LoftCoreBootstrapTests: XCTestCase {
    func testVersionExists() {
        XCTAssertEqual(LoftCoreInfo.version, "0.1.0")
        XCTAssertEqual(LoftCoreInfo.formattedBanner(), "loft 0.1.0")
    }
}

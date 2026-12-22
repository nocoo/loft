import XCTest
@testable import LoftCore

final class LoftCoreBootstrapTests: XCTestCase {
    func testVersionExists() {
        XCTAssertEqual(LoftCoreInfo.version, "0.2.1")
        XCTAssertEqual(LoftCoreInfo.formattedBanner(), "loft 0.2.1")
    }
}

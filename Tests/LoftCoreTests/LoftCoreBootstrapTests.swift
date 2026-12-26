import XCTest
@testable import LoftCore

final class LoftCoreBootstrapTests: XCTestCase {
    func testVersionExists() {
        XCTAssertEqual(LoftCoreInfo.version, "0.3.1")
        XCTAssertEqual(LoftCoreInfo.formattedBanner(), "loft 0.3.1")
    }
}

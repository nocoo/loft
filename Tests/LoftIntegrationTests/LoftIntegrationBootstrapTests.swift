import XCTest
@testable import LoftCore

final class LoftIntegrationBootstrapTests: XCTestCase {
    func testCoreVersionAccessible() {
        XCTAssertFalse(LoftCoreInfo.version.isEmpty)
    }
}

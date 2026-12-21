import XCTest
@testable import Murmur

final class NibBridgeTests: XCTestCase {
    func testMenuTitlesMatchIgnoringCaseAndEllipsis() {
        XCTAssertEqual(NibBridge.menuKey("Settings…"), "settings")
        XCTAssertEqual(NibBridge.menuKey("Live Transcript"), NibBridge.menuKey("Live transcript"))
        XCTAssertEqual(NibBridge.menuKey("Murmur Library"), "murmur library")
    }
}

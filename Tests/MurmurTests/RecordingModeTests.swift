import XCTest
@testable import Murmur

final class RecordingModeTests: XCTestCase {
    private func decode(_ json: String) throws -> Recording {
        try JSONDecoder().decode(Recording.self, from: Data(json.utf8))
    }

    func testOldCallRecordingIsCallMode() throws {
        XCTAssertEqual(try decode(#"{"title":"A","hasSystemAudio":true}"#).mode, .call)
    }

    func testOldMicOnlyRecordingIsRoomMode() throws {
        XCTAssertEqual(try decode(#"{"title":"B","hasSystemAudio":false}"#).mode, .room)
    }

    func testModeRoundTrips() throws {
        var rec = Recording(title: "C")
        rec.mode = .room
        let data = try JSONEncoder().encode(rec)
        XCTAssertEqual(try JSONDecoder().decode(Recording.self, from: data).mode, .room)
    }
}

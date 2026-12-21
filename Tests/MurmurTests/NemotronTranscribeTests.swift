import XCTest
@testable import Murmur

final class NemotronTranscribeTests: XCTestCase {
    func testWordsBecomeSpeakerTurns() {
        let json = #"""
        {"text":"Hallo Jan. Hoi, alles goed?","duration":4.0,"words":[
          {"word":"Hallo","start":0.1,"end":0.4,"speaker":1},
          {"word":"Jan.","start":0.5,"end":0.9,"speaker":1},
          {"word":"Hoi,","start":1.2,"end":1.5,"speaker":2},
          {"word":"alles","start":1.6,"end":1.9,"speaker":2},
          {"word":"goed?","start":2.0,"end":2.3,"speaker":2}]}
        """#
        let segs = NemotronTranscribe.segments(fromVerboseJSON: Data(json.utf8))
        XCTAssertEqual(segs.count, 2)
        XCTAssertEqual(segs[0].speaker, "Speaker 1")
        XCTAssertEqual(segs[0].text, "Hallo Jan.")
        XCTAssertEqual(segs[1].speaker, "Speaker 2")
        XCTAssertEqual(segs[1].text, "Hoi, alles goed?")
        XCTAssertEqual(segs[1].start, 1.2, accuracy: 0.001)
        XCTAssertEqual(segs[1].end, 2.3, accuracy: 0.001)
    }

    func testLongPauseStartsNewTurn() {
        let json = #"{"words":[{"word":"een","start":0,"end":0.3,"speaker":"1"},{"word":"twee","start":5,"end":5.3,"speaker":"1"}]}"#
        XCTAssertEqual(NemotronTranscribe.segments(fromVerboseJSON: Data(json.utf8)).count, 2)
    }

    func testSpeakerNames() {
        XCTAssertEqual(NemotronTranscribe.speakerName(2), "Speaker 2")
        XCTAssertEqual(NemotronTranscribe.speakerName("speaker_3"), "Speaker 3")
        XCTAssertEqual(NemotronTranscribe.speakerName("spk:0"), "Speaker 1")
        XCTAssertNil(NemotronTranscribe.speakerName(nil))
    }

    func testTextOnlyFallsBackToParser() {
        let json = #"{"text":"<spk:0> hallo <spk:1> hoi","duration":2.0}"#
        let segs = NemotronTranscribe.segments(fromVerboseJSON: Data(json.utf8))
        XCTAssertEqual(segs.map(\.speaker), ["Speaker 1", "Speaker 2"])
    }

    func testRecommendedSizeIsAQuant() {
        XCTAssertTrue(NemotronTranscribe.Quant.allCases.contains(NemotronTranscribe.Quant.recommended))
    }
}

import XCTest
@testable import Murmur

final class TranscriptParserTests: XCTestCase {
    func testNemotronSpeakerTags() {
        let out = "<spk:0> Good morning, shall we start? <spk:1> Yes, let's go through the budget. <spk:0> Okay."
        let segs = TranscriptParser.parse(out, offset: 0, duration: 30)
        XCTAssertEqual(segs.map(\.speaker), ["Speaker 1", "Speaker 2", "Speaker 1"])
        XCTAssertEqual(segs[1].text, "Yes, let's go through the budget.")
    }

    func testInlineSpeakerLabelsAreSplit() {
        let out = "[00:01] Speaker 1: Hello there. Speaker 2: Hi, how are you? [00:09] Speaker 1: Fine."
        let segs = TranscriptParser.parse(out, offset: 0, duration: 20)
        XCTAssertEqual(segs.map(\.speaker), ["Speaker 1", "Speaker 2", "Speaker 1"])
        XCTAssertEqual(segs[2].start, 9, accuracy: 0.01)
    }

    func testLineFormatWithZeroBasedLabels() {
        let out = "SPEAKER_00: one two\nSPEAKER_01: three four"
        let segs = TranscriptParser.parse(out, offset: 10, duration: 20)
        XCTAssertEqual(segs.map(\.speaker), ["Speaker 1", "Speaker 2"])
        XCTAssertGreaterThanOrEqual(segs[0].start, 10)
    }

    func testAlignmentUsesReferenceTimes() {
        let ref = (0..<30).map { i in
            TranscriptSegment(speaker: "Others", start: Double(i) * 2, end: Double(i) * 2 + 2, text: "word\(i) filler\(i)")
        }
        let segs = [
            TranscriptSegment(speaker: "Speaker 1", start: 0, end: 1, text: "word3 filler3 word4"),
            TranscriptSegment(speaker: "Speaker 2", start: 1, end: 2, text: "word20 filler20 word21"),
        ]
        let aligned = TranscriptAligner.align(segs, to: ref)
        XCTAssertEqual(aligned[0].start, 6, accuracy: 0.01)
        XCTAssertEqual(aligned[1].start, 40, accuracy: 0.01)
    }

    func testStripReasoning() {
        XCTAssertEqual(LlamaClient.stripReasoning("<think>hmm</think>## Notes"), "## Notes")
    }
}

final class ModelLabelTests: XCTestCase {
    func testShortName() {
        XCTAssertEqual(ModelLabel.short("ggml-org/LFM3-Omni-2B-GGUF:Q8_0"), "LFM3-Omni-2B Q8_0")
        XCTAssertEqual(ModelLabel.short("gemma"), "gemma")
    }
}

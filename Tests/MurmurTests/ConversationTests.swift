import XCTest
@testable import Murmur

final class ConversationTests: XCTestCase {
    private let you = LiveTranscriber.youLabel, others = LiveTranscriber.othersLabel

    /// A word every 0.4 s from `start`.
    private func say(_ text: String, _ speaker: String, from start: Double) -> [SpeakerSmoothing.Word] {
        text.split(separator: " ").enumerated().map { i, w in
            SpeakerSmoothing.Word(text: String(w), start: start + Double(i) * 0.4, end: start + Double(i) * 0.4 + 0.3, speaker: speaker)
        }
    }

    private func live(_ tracks: [(String, [SpeakerSmoothing.Word])]) -> [LiveTranscriber.Line] {
        var c = LiveConversation()
        for (source, word) in tracks.flatMap({ t in t.1.map { (t.0, $0) } }).sorted(by: { $0.1.start < $1.1.start }) { c.add(word, from: source) }
        return c.lines
    }

    private let mine = "Ik stuur morgen de planning rond.", theirs = "Wij hebben gisteren het budget besproken."

    func testTalkingAtOnceStaysTwoSentences() {
        let segs = Conversation.segments(Conversation.utterances(say(mine, you, from: 0.2)) + Conversation.utterances(say(theirs, others, from: 0)))
        XCTAssertEqual(segs.map(\.text), [theirs, mine])
    }

    func testTalkingAtOnceStaysTwoLinesLive() {
        XCTAssertEqual(live([(you, say(mine, you, from: 0.2)), (others, say(theirs, others, from: 0))]).map(\.text), [theirs, mine])
    }

    func testUnfinishedSentencesStayTwoLinesLive() {
        let lines = live([(you, say("ik denk dat we", you, from: 0.2)), (others, say("maar als je nu", others, from: 0))])
        XCTAssertEqual(lines.map(\.text), ["maar als je nu", "ik denk dat we"])
    }

    func testEchoIsDropped() {
        let echo = say("Wij hebben gisterem het budged besproken.", you, from: 0.3)
        let own = say(mine, you, from: 6)
        let call = say(theirs, others, from: 0)
        XCTAssertEqual(Conversation.withoutEcho(Conversation.utterances(echo + own), call: call).map(\.text), [mine])
        XCTAssertEqual(live([(you, echo + own), (others, call)]).map(\.speaker), [others, you])
    }

    func testLiveEchoIsDroppedWhenTheCallComesLater() {
        var c = LiveConversation()
        for w in say(theirs, you, from: 0.3) { c.add(w, from: you) }
        XCTAssertEqual(c.lines.count, 1)
        for w in say(theirs, "Speaker 1", from: 0) { c.add(w, from: others) }
        XCTAssertEqual(c.lines.map(\.speaker), ["Speaker 1"])
    }

    func testFlickeringSpeakersInOneTrackBecomeOneLine() {
        var words = say("Dit is een gewone zin van een persoon.", "Speaker 1", from: 0)
        for i in stride(from: 1, to: words.count, by: 2) { words[i].speaker = "Speaker 2" }
        XCTAssertEqual(Conversation.segments(Conversation.utterances(words)).count, 1)
        XCTAssertEqual(live([(you, words)]).count, 1)
    }

    func testFlickerInPairsBecomesOneLine() {
        var words = say("Dit is ook een zin met veel woorden erin.", "Speaker 1", from: 0)
        for i in words.indices where i % 4 >= 2 { words[i].speaker = "Speaker 2" }
        XCTAssertEqual(Conversation.segments(Conversation.utterances(words)).map(\.speaker), ["Speaker 1"])
        XCTAssertEqual(live([(you, words)]).count, 1)
    }

    func testOrderAndLongMeetingLive() {
        var tracks: [SpeakerSmoothing.Word] = []
        for i in 0..<30 { tracks += say("Dit is zin nummer \(i) hier.", i % 2 == 0 ? "Speaker 1" : "Speaker 2", from: Double(i) * 4) }
        let lines = live([(you, tracks)])
        XCTAssertEqual(lines.count, 30)
        XCTAssertEqual(Set(lines.map(\.id)).count, 30)
        XCTAssertEqual(lines.last?.text, "Dit is zin nummer 29 hier.")
    }

    func testLatePunctuationJoinsItsSentence() {
        var c = LiveConversation()
        for w in say("Dat klopt.", you, from: 0) + [SpeakerSmoothing.Word(text: "\"", start: 0.9, end: 0.9, speaker: "Speaker 2")] { c.add(w, from: you) }
        XCTAssertEqual(c.lines.count, 1)
    }
}

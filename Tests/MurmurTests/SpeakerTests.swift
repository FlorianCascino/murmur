import XCTest
@testable import Murmur

final class SpeakerSmoothingTests: XCTestCase {
    private func words(_ list: [(String, String)], gapBefore: [Int: Double] = [:]) -> [SpeakerSmoothing.Word] {
        var t = 0.0
        return list.enumerated().map { i, w in
            t += gapBefore[i] ?? 0.05
            defer { t += 0.25 }
            return SpeakerSmoothing.Word(text: w.0, start: t, end: t + 0.25, speaker: w.1)
        }
    }

    func testLastWordOfSentenceStaysWithSpeaker() {
        let w = words([("Dat", "A"), ("doen", "A"), ("we", "A"), ("wel", "A"), ("vaak.", "B"), ("Of", "A"), ("is", "A"), ("dat", "A"), ("zo?", "A")])
        XCTAssertEqual(Set(SpeakerSmoothing.smooth(w).map(\.speaker)), ["A"])
    }

    func testFirstWordOfNextSpeaker() {
        let w = words([("Klaar.", "A"), ("Ik", "A"), ("denk", "B"), ("van", "B"), ("niet.", "B")])
        XCTAssertEqual(SpeakerSmoothing.smooth(w).map(\.speaker), ["A", "B", "B", "B", "B"])
    }

    func testShortAnswerStays() {
        let w = words([("Gaan", "A"), ("we", "A"), ("dat", "A"), ("doen?", "A"), ("Ja.", "B"), ("Mooi", "A"), ("dan", "A"), ("verder.", "A")])
        XCTAssertEqual(SpeakerSmoothing.smooth(w).map(\.speaker), w.map(\.speaker))
    }

    func testAnswerAfterPauseWithoutPunctuationStays() {
        let w = words([("gaan", "A"), ("we", "A"), ("dat", "A"), ("doen", "A"), ("ja", "B")], gapBefore: [4: 1.5])
        XCTAssertEqual(SpeakerSmoothing.smooth(w).last?.speaker, "B")
    }

    func testRealTakeoverStays() {
        let w = words([("maar", "A"), ("als", "A"), ("we", "A"), ("nee", "B"), ("dat", "B"), ("wil", "B"), ("ik.", "B")])
        XCTAssertEqual(SpeakerSmoothing.smooth(w).map(\.speaker), w.map(\.speaker))
    }

    func testNearestTurnIsMeasuredFromItsEdge() {
        // The long turn ends right before the word; its middle is far away.
        let turns = [(speaker: "A", start: 0.0, end: 30.0), (speaker: "B", start: 31.0, end: 32.0)]
        XCTAssertEqual(SpeakerSmoothing.speaker(from: 30.1, to: 30.4, in: turns), "A")
        XCTAssertEqual(SpeakerSmoothing.speaker(from: 30.9, to: 31.4, in: turns), "B")
    }
}

final class SpeakerNamesTests: XCTestCase {
    private func seg(_ speaker: String, _ start: Double, _ end: Double, _ text: String = "tekst") -> TranscriptSegment {
        TranscriptSegment(speaker: speaker, start: start, end: end, text: text)
    }

    private func recording() -> Recording {
        var r = Recording(title: "Test")
        r.segments = [seg("Speaker 1", 0, 10), seg("Speaker 2", 10, 20), seg("Speaker 1", 20, 30)]
        return r
    }

    func testNamesSurviveAccuratePassWithOtherNumbering() {
        var r = recording()
        r.rename("Speaker 1", to: "Anna")
        r.setAccurate([seg("Speaker 2", 0, 9.5), seg("Speaker 1", 10, 20), seg("Speaker 2", 20, 28), seg("Speaker 3", 40, 45)])
        XCTAssertEqual(r.accurateSegments?.map(\.speaker), ["Speaker 1", "Speaker 2", "Speaker 1", "Speaker 3"])
        XCTAssertEqual(r.displayName("Speaker 1"), "Anna")
        XCTAssertEqual(r.segments.count, 3)
        XCTAssertEqual(r.preferredVersion, .accurate)
    }

    func testNewVoiceDoesNotInheritAName() {
        var r = recording()
        r.rename("Speaker 2", to: "Bas")
        r.setAccurate([seg("Speaker 1", 0, 10), seg("Speaker 2", 50, 60)])
        XCTAssertEqual(r.accurateSegments?.map(\.speaker), ["Speaker 1", "Speaker 3"])
    }

    func testOthersIsNotOnePersonWhenThereAreMore() {
        let ref = [seg("You", 0, 5), seg("Others", 5, 30)]
        let new = [seg("You", 0, 5), seg("Speaker 1", 5, 20), seg("Speaker 2", 20, 30)]
        XCTAssertEqual(SpeakerMatcher.relabel(new, to: ref).map(\.speaker), ["You", "Speaker 1", "Speaker 2"])
        XCTAssertEqual(SpeakerMatcher.relabel(Array(new.prefix(2)), to: ref).map(\.speaker), ["You", "Others"])
    }

    func testSameNameIsOnePerson() {
        var r = recording()
        r.rename("Speaker 1", to: "Anna")
        r.rename("Speaker 2", to: "Anna")
        XCTAssertEqual(r.speakers, ["Speaker 1"])
        r.rename("Speaker 1", to: "Anne")
        XCTAssertEqual(r.displayName("Speaker 2"), "Anne")
    }

    func testSummaryFollowsNames() {
        var r = recording()
        r.summary = "{S2} stuurt het verslag naar {S1}."
        r.summarySpeakers = ["Speaker 1", "Speaker 2"]
        XCTAssertEqual(r.summaryText, "Speaker 2 stuurt het verslag naar Speaker 1.")
        r.rename("Speaker 2", to: "Bas")
        XCTAssertEqual(r.summaryText, "Bas stuurt het verslag naar Speaker 1.")
        r.setEditedSummary("Bas stuurt het verslag vrijdag naar Speaker 1.")
        XCTAssertEqual(r.summary, "{S2} stuurt het verslag vrijdag naar {S1}.")
        r.rename("Speaker 2", to: "Sebastiaan")
        XCTAssertEqual(r.summaryText, "Sebastiaan stuurt het verslag vrijdag naar Speaker 1.")
    }

    func testOlderSummaryWithPlainLabels() {
        var r = recording()
        r.summary = "Speaker 2 belt; Spreker 1 niet. Speaker 20 bestaat niet."
        r.rename("Speaker 2", to: "Bas")
        r.rename("Speaker 1", to: "Anna")
        XCTAssertEqual(r.summaryText, "Bas belt; Anna niet. Speaker 20 bestaat niet.")
    }

    func testDroppedBracesAreRestored() {
        XCTAssertEqual(SummaryNames.normalize("S1 belt {S2}, S9 niet", count: 2, transcript: "[00:01] {S1}: hallo"), "{S1} belt {S2}, S9 niet")
        XCTAssertEqual(SummaryNames.normalize("S1 is af", count: 2, transcript: "[00:01] {S1}: poort S1"), "S1 is af")
    }

    func testMarkedTranscript() {
        XCTAssertEqual(recording().markedTranscript(["Speaker 1", "Speaker 2"]).components(separatedBy: "\n")[1], "[00:10] {S2}: tekst")
    }

    func testNamesAreStoredAndOldFilesStillLoad() throws {
        var r = recording()
        r.rename("Speaker 1", to: "Anna")
        r.queuedForAccurate = Date()
        let back = try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back.speakerNames, ["Speaker 1": "Anna"])
        XCTAssertNotNil(back.queuedForAccurate)
        let old = try JSONDecoder().decode(Recording.self, from: Data(#"{"title":"Oud"}"#.utf8))
        XCTAssertEqual(old.speakerNames, [:])
        XCTAssertNil(old.queuedForAccurate)
    }

    func testLiveNamesCarryOver() {
        var r = recording()
        r.takeNames(["Speaker 2": "Anna"], from: [
            LiveTranscriber.Line(speaker: "Speaker 2", start: 0, text: "a"), LiveTranscriber.Line(speaker: "Speaker 1", start: 10, text: "b"),
            LiveTranscriber.Line(speaker: "Speaker 2", start: 20, text: "c")])
        XCTAssertEqual(r.speakerNames, ["Speaker 1": "Anna"])
    }
}

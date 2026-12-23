import Foundation

/// Puts the words of one or two audio tracks into readable turns. The microphone and the call's
/// audio are recognized separately; when both hear speech at the same time (people talking at
/// once, or the call coming out of the speakers into the microphone), their words alternate.
/// So tracks are put in order per sentence, never per word.
enum Conversation {
    typealias Word = SpeakerSmoothing.Word

    /// A sentence, or the part of one up to a pause or another speaker.
    struct Utterance {
        var words: [Word]
        var speaker: String { words[0].speaker }
        var start: TimeInterval { words[0].start }
        var end: TimeInterval { max(words[0].start, words[words.count - 1].end) }
        var text: String { Conversation.join(words.map(\.text)) }
    }

    /// Splits one track (words in order) into sentences.
    static func utterances(_ words: [Word]) -> [Utterance] {
        var out: [Utterance] = []
        for w in SpeakerSmoothing.smooth(words) {
            if let last = out.last?.words.last, last.speaker == w.speaker,
               !SpeakerSmoothing.endsSentence(last.text) || isPunctuation(w.text),
               w.start - last.end <= SpeakerSmoothing.pause {
                out[out.count - 1].words.append(w)
            } else {
                out.append(Utterance(words: [w]))
            }
        }
        return out
    }

    /// The transcript: sentences of all tracks by time, joined while the same person goes on
    /// without a long pause, up to about 60 words.
    static func segments(_ utterances: [Utterance]) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        var count = 0
        for u in inOrder(utterances) {
            if var last = out.last, last.speaker == u.speaker, u.start - last.end < 1.5,
               !(count > 60 && SpeakerSmoothing.endsSentence(last.text)) {
                last.text = join([last.text, u.text])
                last.end = max(last.end, u.end)
                out[out.count - 1] = last
                count += u.words.count
            } else {
                out.append(TranscriptSegment(speaker: u.speaker, start: u.start, end: u.end, text: u.text))
                count = u.words.count
            }
        }
        return out
    }

    static func inOrder(_ utterances: [Utterance]) -> [Utterance] {
        utterances.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    }

    static func isPunctuation(_ text: String) -> Bool { !text.contains { $0.isLetter || $0.isNumber } }

    static func join(_ parts: [String]) -> String {
        parts.reduce(into: "") { out, part in
            let glue = out.isEmpty || (part.first.map { ",.;:!?)…".contains($0) } ?? true)
            out += (glue ? "" : " ") + part
        }
    }

    // MARK: Echo

    /// Without headphones the microphone also hears the call. Drops microphone sentences of which
    /// most words are heard on the call at about the same time. The echo is recognized less
    /// well, so nearly equal words count too.
    static func withoutEcho(_ mic: [Utterance], call: [Word]) -> [Utterance] {
        let heard = call.map { (time: $0.start, text: norm($0.text)) }.filter { !$0.text.isEmpty }.sorted { $0.time < $1.time }
        guard !heard.isEmpty else { return mic }
        let window: TimeInterval = 2
        return mic.filter { u in
            let words = u.words.map { (time: $0.start, text: norm($0.text)) }.filter { !$0.text.isEmpty }
            guard !words.isEmpty else { return true }
            let echoed = words.filter { w in
                // First call word inside the window, by binary search.
                var low = 0, high = heard.count
                while low < high {
                    let mid = (low + high) / 2
                    if heard[mid].time < w.time - window { low = mid + 1 } else { high = mid }
                }
                while low < heard.count, heard[low].time <= w.time + window {
                    if similar(heard[low].text, w.text) { return true }
                    low += 1
                }
                return false
            }.count
            return Double(echoed) / Double(words.count) < 0.6
        }
    }

    private static func norm(_ s: String) -> [Character] { s.lowercased().filter { $0.isLetter || $0.isNumber }.map { $0 } }

    /// Equal, or for words of four letters and more: at most a third of the letters differ.
    private static func similar(_ a: [Character], _ b: [Character]) -> Bool {
        if a == b { return true }
        let longest = max(a.count, b.count), allowed = longest / 3
        guard min(a.count, b.count) >= 4, abs(a.count - b.count) <= allowed else { return false }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let next = min(row[j] + 1, row[j - 1] + 1, diagonal + (a[i - 1] == b[j - 1] ? 0 : 1))
                diagonal = row[j]
                row[j] = next
            }
        }
        return row[b.count] <= allowed
    }
}

/// Builds the live transcript from words as they come in, with the same rules. The last
/// seconds stay open for changes: a sentence can still get its right speaker, or turn out to
/// be an echo of the call.
struct LiveConversation {
    typealias Line = LiveTranscriber.Line
    typealias Word = SpeakerSmoothing.Word

    static let settleAfter: TimeInterval = 20

    private var settled: [Line] = []
    private var recent: [(source: String, utterance: Conversation.Utterance)] = []
    private var open: [String: [Word]] = [:]
    /// The call's latest words, to recognize echo in the microphone.
    private var call: [Word] = []
    private var newest: TimeInterval = 0

    mutating func add(_ word: Word, from source: String) {
        newest = max(newest, word.start)
        if source == LiveTranscriber.othersLabel {
            call.append(word)
            if call.count > 400 { call.removeFirst(200) }
        }
        if Conversation.isPunctuation(word.text), open[source, default: []].isEmpty {
            // A full stop that comes after its sentence was closed.
            if let i = recent.lastIndex(where: { $0.source == source }) {
                var late = word
                late.speaker = recent[i].utterance.speaker
                recent[i].utterance.words.append(late)
            }
            return
        }
        if let last = open[source]?.last, word.start - last.end > SpeakerSmoothing.pause { close(source) }
        open[source, default: []].append(word)
        if SpeakerSmoothing.endsSentence(word.text) || open[source]!.count >= 60 { close(source) }
    }

    private mutating func close(_ source: String) {
        guard let words = open[source], !words.isEmpty else { return }
        open[source] = []
        recent += Conversation.utterances(words).map { (source, $0) }
        recent = Self.inOrder(recent.filter { !isEcho($0) })
        while let first = recent.first, first.utterance.end < newest - Self.settleAfter {
            Self.append(first.utterance, to: &settled)
            recent.removeFirst()
        }
    }

    private func isEcho(_ item: (source: String, utterance: Conversation.Utterance)) -> Bool {
        item.source == LiveTranscriber.youLabel && Conversation.withoutEcho([item.utterance], call: call).isEmpty
    }

    private static func inOrder(_ items: [(source: String, utterance: Conversation.Utterance)]) -> [(source: String, utterance: Conversation.Utterance)] {
        items.enumerated().sorted { ($0.element.utterance.start, $0.offset) < ($1.element.utterance.start, $1.offset) }.map(\.element)
    }

    private static func append(_ u: Conversation.Utterance, to lines: inout [Line]) {
        if let last = lines.last, last.speaker == u.speaker {
            lines[lines.count - 1].text = Conversation.join([last.text, u.text])
        } else {
            // The first word's id, so a line keeps its identity while it grows.
            lines.append(Line(id: u.words[0].id, speaker: u.speaker, start: max(0, u.start), text: u.text))
        }
    }

    var lines: [Line] {
        var out = settled
        let unfinished = open.sorted { $0.key < $1.key }.flatMap { source, words in
            Conversation.utterances(words).map { (source: source, utterance: $0) }
        }
        for item in Self.inOrder(recent + unfinished) { Self.append(item.utterance, to: &out) }
        return out
    }
}

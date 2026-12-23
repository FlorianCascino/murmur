import Foundation

/// Repairs small mistakes of the voice separation with the text itself: people rarely take over
/// for the last word of someone else's sentence, but diarizers are often a few tenths of a
/// second off, which puts that word on the wrong side of a speaker change.
enum SpeakerSmoothing {
    struct Word {
        var id = UUID()
        var text: String
        var start: TimeInterval
        var end: TimeInterval
        var speaker: String
    }

    /// A pause this long ends a sentence, also without punctuation.
    static let pause: TimeInterval = 0.8

    /// Within each sentence, one or two stray words at either end go to the speaker of the rest,
    /// and so does a single stray word in the middle. Short sentences of their own ("Ja.") stay.
    static func smooth(_ words: [Word]) -> [Word] {
        var out = words
        var first = 0
        for i in words.indices {
            let isLast = i == words.count - 1
            guard isLast || endsSentence(words[i].text) || words[i + 1].start - words[i].end > pause else { continue }
            smoothSentence(&out, first...i)
            first = i + 1
        }
        return out
    }

    static func endsSentence(_ word: String) -> Bool {
        let t = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’»)] "))
        return t.last.map { ".?!…".contains($0) } ?? false
    }

    private static func smoothSentence(_ words: inout [Word], _ range: ClosedRange<Int>) {
        guard range.count >= 3 else { return }
        while true {
            var runs: [ClosedRange<Int>] = []
            for i in range {
                if let last = runs.last, words[last.lowerBound].speaker == words[i].speaker {
                    runs[runs.count - 1] = last.lowerBound...i
                } else {
                    runs.append(i...i)
                }
            }
            guard runs.count > 1 else { return }
            // Three or more changes of speaker inside one sentence is flicker, not conversation:
            // the voice with the most words gets the sentence.
            if runs.count >= 4 {
                var counts: [String: Int] = [:]
                for i in range { counts[words[i].speaker, default: 0] += 1 }
                let most = counts.values.max()
                let speaker = words[range].first { counts[$0.speaker] == most }?.speaker ?? words[range.lowerBound].speaker
                for i in range { words[i].speaker = speaker }
                return
            }
            func stray(_ run: ClosedRange<Int>, beside other: ClosedRange<Int>) -> Bool {
                run.count <= 2 && run.count * 2 <= other.count
            }
            let n = runs.count
            var change: (run: ClosedRange<Int>, speaker: String)?
            if stray(runs[n - 1], beside: runs[n - 2]) {
                change = (runs[n - 1], words[runs[n - 2].lowerBound].speaker)
            } else if stray(runs[0], beside: runs[1]) {
                change = (runs[0], words[runs[1].lowerBound].speaker)
            } else if n > 2 {
                for k in 1..<(n - 1) where runs[k].count == 1 {
                    let before = words[runs[k - 1].lowerBound].speaker
                    if before == words[runs[k + 1].lowerBound].speaker { change = (runs[k], before); break }
                }
            }
            // Every change removes at least one run, so this ends.
            guard let change else { return }
            for i in change.run { words[i].speaker = change.speaker }
        }
    }

    /// Who speaks during a word: the voice that overlaps it most, else the nearest turn in time.
    static func speaker(from start: Double, to end: Double,
                        in turns: [(speaker: String, start: Double, end: Double)]) -> String? {
        var talk: [String: Double] = [:]
        for t in turns {
            let overlap = min(t.end, end) - max(t.start, start)
            if overlap > 0 { talk[t.speaker, default: 0] += overlap }
        }
        if let best = talk.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }) { return best.key }
        func gap(_ t: (speaker: String, start: Double, end: Double)) -> Double { max(t.start - end, start - t.end, 0) }
        return turns.min { gap($0) < gap($1) }?.speaker
    }
}

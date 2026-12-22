import Foundation

/// Keeps voices the same person across transcripts. Every pass numbers its voices from scratch;
/// the voices of a new transcript get the labels of the ones that talk at the same moments in
/// the earlier transcript, so names and colors stay with the person.
enum SpeakerMatcher {
    /// New label -> earlier label, for the voices that were found back.
    /// - named: earlier labels that got a name by hand.
    static func match(_ new: [TranscriptSegment], to reference: [TranscriptSegment], named: Set<String> = []) -> [String: String] {
        let you = LiveTranscriber.youLabel, others = LiveTranscriber.othersLabel
        let newLabels = Set(new.map(\.speaker)), refLabels = Set(reference.map(\.speaker))
        var result: [String: String] = [:]
        if newLabels.contains(you), refLabels.contains(you) { result[you] = you }

        // "Others" is everyone on the call: only one voice can take that label, and only if it is alone.
        let skipOthers = newLabels.subtracting([you]).count > 1 && !named.contains(others)

        var overlap: [String: [String: Double]] = [:], total: [String: Double] = [:]
        for s in new {
            total[s.speaker, default: 0] += max(0, s.end - s.start)
            for r in reference {
                let o = min(s.end, r.end) - max(s.start, r.start)
                if o > 0 { overlap[s.speaker, default: [:]][r.speaker, default: 0] += o }
            }
        }
        var pairs: [(new: String, ref: String, seconds: Double)] = []
        for (n, row) in overlap {
            for (r, seconds) in row where seconds >= 0.3 * (total[n] ?? 0) && !(skipOthers && r == others) {
                pairs.append((n, r, seconds))
            }
        }
        pairs.sort { ($0.seconds, $1.new, $1.ref) > ($1.seconds, $0.new, $0.ref) }
        var used = Set(result.values)
        for p in pairs where result[p.new] == nil && !used.contains(p.ref) {
            result[p.new] = p.ref
            used.insert(p.ref)
        }
        return result
    }

    /// The new transcript with the earlier labels. Voices that are really new get a free number.
    /// - reserved: labels in use elsewhere in the recording.
    static func relabel(_ new: [TranscriptSegment], to reference: [TranscriptSegment],
                        named: Set<String> = [], reserved: Set<String> = []) -> [TranscriptSegment] {
        guard !reference.isEmpty else { return new }
        var map = match(new, to: reference, named: named)
        var taken = Set(reference.map(\.speaker)).union(reserved).union(map.values)
        for s in new where map[s.speaker] == nil {
            var label = s.speaker
            var n = 1
            while taken.contains(label) { label = "Speaker \(n)"; n += 1 }
            map[s.speaker] = label
            taken.insert(label)
        }
        return new.map { var s = $0; s.speaker = map[s.speaker] ?? s.speaker; return s }
    }
}

/// Summaries are stored with a marker for each speaker ({S1}, {S2}…) instead of a name, so
/// naming someone afterwards also changes the summary.
enum SummaryNames {
    static func marker(_ index: Int) -> String { "{S\(index + 1)}" }

    /// Fills in the names.
    /// - speakers: the label behind each marker; empty for summaries from before markers existed.
    static func fill(_ text: String, speakers: [String], names: [String: String]) -> String {
        var out = replace(#"(?:(?:Speaker|Spreker)\s+)?[\{\[]\s*S(\d+)\s*[\}\]]"#, in: text) { groups in
            guard let n = Int(groups[1]), speakers.indices.contains(n - 1) else { return nil }
            return names[speakers[n - 1]] ?? speakers[n - 1]
        }
        // Older summaries, and models that write the label anyway.
        if names.keys.contains(where: { $0.hasPrefix("Speaker ") }) {
            out = replace(#"\b(?:Speaker|Spreker) (\d+)\b"#, in: out) { names["Speaker \($0[1])"] }
        }
        return out
    }

    /// Small models sometimes drop the braces: puts them back, unless the meeting itself is about "S1".
    static func normalize(_ text: String, count: Int, transcript: String) -> String {
        guard transcript.range(of: #"(?<!\{)\bS\d+\b"#, options: .regularExpression) == nil else { return text }
        return replace(#"(?<![\{\[\w])S(\d+)\b(?![\}\]])"#, in: text) { groups in
            guard let n = Int(groups[1]), (1...max(1, count)).contains(n) else { return nil }
            return marker(n - 1)
        }
    }

    /// Turns names in a summary edited by hand back into markers.
    static func unfill(_ text: String, speakers: [String], names: [String: String]) -> String {
        var markers: [String: String] = [:]
        for (i, label) in speakers.enumerated() {
            let name = names[label] ?? label
            // "You" and "Others" are ordinary words as well.
            if names[label] == nil, !label.hasPrefix("Speaker ") { continue }
            if markers[name] == nil { markers[name] = marker(i) }
        }
        guard !markers.isEmpty else { return text }
        let any = markers.keys.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        return replace(#"(?<![\p{L}\p{N}])(\#(any))(?![\p{L}\p{N}])"#, in: text) { markers[$0[1]] }
    }

    /// Replaces each match by what `with` returns for its groups; nil leaves it as it is.
    private static func replace(_ pattern: String, in text: String, with: ([String]) -> String?) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var out = "", last = 0
        for m in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let groups = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            guard let new = with(groups) else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + new
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }
}

extension Recording {
    /// The name to show for a voice.
    func displayName(_ label: String) -> String { speakerNames[label] ?? label }

    /// Every voice label in the recording, in order of appearance.
    var speakerLabels: [String] {
        var seen = Set<String>(), out: [String] = []
        for s in segments + (accurateSegments ?? []) where seen.insert(s.speaker).inserted { out.append(s.speaker) }
        return out
    }

    /// Two voices with the same name are one person: maps each label to the first one with its name.
    var mainLabels: [String: String] {
        var byName: [String: String] = [:], out: [String: String] = [:]
        for label in speakerLabels {
            let main = byName[displayName(label)] ?? label
            byName[displayName(label)] = main
            out[label] = main
        }
        return out
    }

    /// The people in the transcript in use, one label each.
    var speakers: [String] {
        let main = mainLabels
        var seen = Set<String>(), out: [String] = []
        for s in activeSegments {
            let label = main[s.speaker] ?? s.speaker
            if seen.insert(label).inserted { out.append(label) }
        }
        return out
    }

    /// Names a voice, and every voice that has the same name now. An empty name goes back to the label.
    mutating func rename(_ label: String, to newName: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = displayName(label)
        let same = Set(speakerLabels.filter { displayName($0) == current }).union([label])
        for l in same { speakerNames[l] = name.isEmpty || name == l ? nil : name }
    }

    /// The summary with names filled in.
    var summaryText: String {
        SummaryNames.fill(summary, speakers: summarySpeakers ?? [], names: speakerNames)
    }

    /// Stores a summary edited by hand.
    mutating func setEditedSummary(_ text: String) {
        guard text != summaryText else { return }
        let labels = summarySpeakers ?? speakerLabels
        summary = SummaryNames.unfill(text, speakers: labels, names: speakerNames)
        summarySpeakers = labels
    }

    /// The transcript for the summary model, with a marker for each speaker.
    func markedTranscript(_ labels: [String]) -> String {
        let main = mainLabels
        let markers = Dictionary(labels.enumerated().map { ($0.element, SummaryNames.marker($0.offset)) }, uniquingKeysWith: { a, _ in a })
        return activeSegments.map { s in
            let label = main[s.speaker] ?? s.speaker
            return "[\(Self.clock(s.start))] \(markers[label] ?? displayName(label)): \(s.text)"
        }.joined(separator: "\n")
    }
}

extension Recording {
    /// A new standard transcript, with the voices of the earlier one found back.
    mutating func setStandard(_ new: [TranscriptSegment]) {
        segments = SpeakerMatcher.relabel(new, to: segments.isEmpty ? (accurateSegments ?? []) : segments,
                                          named: Set(speakerNames.keys), reserved: Set(speakerLabels))
        preferredVersion = .standard
    }

    /// A new accurate transcript beside the standard one, with the same people under the same labels.
    mutating func setAccurate(_ new: [TranscriptSegment]) {
        // Voices only the earlier accurate pass found are matched as well.
        let known = Set(segments.map(\.speaker))
        let extra = (accurateSegments ?? []).filter { !known.contains($0.speaker) }
        accurateSegments = SpeakerMatcher.relabel(new, to: segments + extra,
                                                  named: Set(speakerNames.keys), reserved: Set(speakerLabels))
        preferredVersion = .accurate
    }

    /// Names given in the live view go to the same voices in the saved transcript.
    mutating func takeNames(_ names: [String: String], from lines: [LiveTranscriber.Line]) {
        guard !names.isEmpty, !lines.isEmpty else { return }
        let live = lines.indices.map { i in
            TranscriptSegment(speaker: lines[i].speaker, start: lines[i].start,
                              end: i + 1 < lines.count ? max(lines[i].start, lines[i + 1].start) : lines[i].start + 5, text: "")
        }
        for (label, liveLabel) in SpeakerMatcher.match(segments, to: live, named: Set(names.keys)) {
            if let name = names[liveLabel] { speakerNames[label] = name }
        }
    }
}

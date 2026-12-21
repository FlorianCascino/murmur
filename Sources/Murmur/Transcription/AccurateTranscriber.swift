import FluidAudio
import Foundation

/// The optional after-meeting pass: sends the meeting audio to an audio model on your
/// llama.cpp server (for example NVIDIA Nemotron 3.5 Transcribe, Qwen3-ASR or VibeVoice-ASR)
/// through its OpenAI-compatible /v1/audio/transcriptions endpoint, and asks for a
/// speaker-labelled transcript.
struct AccurateTranscriber {
    var client: LlamaClient
    var model: String?
    /// Long meetings are sent in parts of at most this many minutes.
    var maxMinutesPerRequest: Int
    /// Extra context for the model: names, jargon (from the recording's notes).
    var context: String
    /// Nemotron 3.5 Transcribe run by Murmur, or a model on the llama.cpp server.
    var engine: AccurateEngine = .llamaServer
    /// Language code for the built-in Nemotron ("auto" or empty = let the model decide).
    var language: String?

    static let sampleRate = 16_000

    /// NVIDIA Nemotron 3.5 Transcribe was trained on fixed prompts; with its own diarization
    /// prompt it marks turns with <spk:0>…<spk:3>. Other formats confuse it.
    static func isNemotronTranscribe(_ model: String?) -> Bool {
        let m = (model ?? "").lowercased()
        return m.contains("nemotron") && m.contains("transcribe")
    }

    static func prompt(context: String, model: String?) -> String {
        if isNemotronTranscribe(model) {
            return "Transcribe this audio with punctuation and capitalization. Include all spoken words and verbal fillers. Write numbers in their standard written form. Put speaker tags <spk:0> <spk:1> <spk:2> <spk:3> on the transcription."
        }
        var p = """
        Transcribe this meeting recording word for word, in the language spoken.
        Start a new line every time the speaker changes, in exactly this format:
        [mm:ss] Speaker N: what they said
        Number the speakers in the order they first speak (Speaker 1, Speaker 2, …) and always give the same voice the same number.
        Output only the transcript.
        """
        let c = context.trimmingCharacters(in: .whitespacesAndNewlines)
        if !c.isEmpty { p += "\nNames and terms that may come up: \(c)" }
        return p
    }

    /// - Parameters:
    ///   - tracks: audio files with the second at which each starts in the meeting; they are mixed to one track.
    ///   - micSpeech: when the microphone owner spoke, to name their voice "You".
    ///   - reference: the standard transcript, whose word times place the model's turns in time.
    func transcribe(tracks: [(url: URL, offset: TimeInterval)], micSpeech: [ClosedRange<TimeInterval>],
                    reference: [TranscriptSegment],
                    progress: @escaping @Sendable (String) -> Void) async throws -> Result {
        progress("Preparing audio for \(model ?? "the audio model")…")
        let mixed = try Self.mix(tracks)
        guard !mixed.isEmpty else { return Result(segments: [], raw: "") }
        var raw = ""

        if engine == .nemotron {
            return try await transcribeWithNemotron(mixed, micSpeech: micSpeech, progress: progress)
        }

        let partLength = max(1, maxMinutesPerRequest) * 60 * Self.sampleRate
        let partCount = (mixed.count + partLength - 1) / partLength
        var all: [TranscriptSegment] = []
        for part in 0..<partCount {
            try Task.checkCancellation()
            let startIndex = part * partLength
            let slice = Array(mixed[startIndex..<min(mixed.count, startIndex + partLength)])
            let offset = Double(startIndex) / Double(Self.sampleRate)
            let duration = Double(slice.count) / Double(Self.sampleRate)
            progress(partCount == 1
                     ? "Transcribing with \(model ?? "the audio model") (this can take a while)…"
                     : "Transcribing part \(part + 1) of \(partCount) with \(model ?? "the audio model")…")
            let wav = Self.wavData(slice)
            let text = try await client.transcribe(wav: wav, model: model, prompt: Self.prompt(context: context, model: model))
            raw += (raw.isEmpty ? "" : "\n\n--- part \(part + 1) ---\n\n") + text
            all += TranscriptParser.parse(text, offset: offset, duration: duration)
        }
        all = TranscriptAligner.align(all, to: reference)
        return Result(segments: Self.nameYou(all, micSpeech: micSpeech), raw: raw)
    }

    /// Built-in Nemotron 3.5 Transcribe: word times and speakers come from the model itself, so
    /// no alignment to the standard transcript is needed. It takes up to an hour per request.
    private func transcribeWithNemotron(_ mixed: [Float], micSpeech: [ClosedRange<TimeInterval>],
                                        progress: @escaping @Sendable (String) -> Void) async throws -> Result {
        let engine = NemotronTranscribe.shared
        try await engine.start(progress: progress)
        let partLength = 55 * 60 * Self.sampleRate
        let partCount = (mixed.count + partLength - 1) / partLength
        var all: [TranscriptSegment] = []
        var raw = ""
        for part in 0..<partCount {
            try Task.checkCancellation()
            let startIndex = part * partLength
            let slice = Array(mixed[startIndex..<min(mixed.count, startIndex + partLength)])
            let offset = Double(startIndex) / Double(Self.sampleRate)
            progress(partCount == 1
                     ? "Transcribing with Nemotron 3.5 Transcribe (this can take a while)…"
                     : "Transcribing part \(part + 1) of \(partCount) with Nemotron 3.5 Transcribe…")
            let out = try await engine.transcribe(wav: Self.wavData(slice), language: language)
            raw += (raw.isEmpty ? "" : "\n\n--- part \(part + 1) ---\n\n") + out.raw
            all += out.segments.map { var s = $0; s.start += offset; s.end += offset; return s }
        }
        return Result(segments: Self.nameYou(all, micSpeech: micSpeech), raw: raw)
    }

    struct Result {
        var segments: [TranscriptSegment]
        /// The model's own output, kept so it can be inspected.
        var raw: String
    }

    // MARK: - Audio

    static func mix(_ tracks: [(url: URL, offset: TimeInterval)]) throws -> [Float] {
        let converter = AudioConverter()
        var out: [Float] = []
        for track in tracks {
            let samples = try converter.resampleAudioFile(track.url)
            let shift = max(0, Int(track.offset * Double(sampleRate)))
            if out.count < shift + samples.count { out += [Float](repeating: 0, count: shift + samples.count - out.count) }
            for i in 0..<samples.count { out[shift + i] += samples[i] }
        }
        if tracks.count > 1 { for i in out.indices { out[i] = max(-1, min(1, out[i])) } }
        return out
    }

    /// 16 kHz mono 16-bit PCM WAV.
    static func wavData(_ samples: [Float]) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        let dataBytes = UInt32(samples.count * 2)
        d.append("RIFF".data(using: .ascii)!); u32(36 + dataBytes)
        d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append("data".data(using: .ascii)!); u32(dataBytes)
        var pcm = [Int16](repeating: 0, count: samples.count)
        for i in samples.indices { pcm[i] = Int16(max(-1, min(1, samples[i])) * 32767) }
        pcm.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }

    // MARK: - Naming

    /// The speaker who talks while the microphone owner talks is "You".
    static func nameYou(_ segments: [TranscriptSegment], micSpeech: [ClosedRange<TimeInterval>]) -> [TranscriptSegment] {
        guard !micSpeech.isEmpty else { return segments }
        var overlap: [String: Double] = [:], total: [String: Double] = [:]
        for s in segments {
            let len = max(0.1, s.end - s.start)
            total[s.speaker, default: 0] += len
            for r in micSpeech where r.upperBound > s.start && r.lowerBound < s.end {
                overlap[s.speaker, default: 0] += min(r.upperBound, s.end) - max(r.lowerBound, s.start)
            }
        }
        guard let best = overlap.max(by: { $0.value / total[$0.key]! < $1.value / total[$1.key]! }),
              best.value / total[best.key]! > 0.35 else { return segments }
        return segments.map { var s = $0; if s.speaker == best.key { s.speaker = LiveTranscriber.youLabel }; return s }
    }
}

/// Reads the transcripts that audio models write: "[mm:ss] Speaker N: text" lines,
/// NVIDIA-style "<spk:0>" tags, JSON lists (VibeVoice), or plain text.
enum TranscriptParser {
    static func parse(_ text: String, offset: TimeInterval, duration: TimeInterval) -> [TranscriptSegment] {
        let cleaned = LlamaClient.stripReasoning(text)
        var items: [(time: TimeInterval?, end: TimeInterval?, speaker: String?, text: String)] = []

        if let json = parseJSON(cleaned) {
            items = json
        } else if cleaned.contains("<spk:") {
            // "<spk:0> words <spk:1> words" (optionally with times before the tags)
            let pieces = cleaned.components(separatedBy: "<spk:")
            let lead = pieces[0].trimmingCharacters(in: .whitespacesAndNewlines)
            if !lead.isEmpty { items.append((nil, nil, "Speaker 1", lead)) }
            for p in pieces.dropFirst() {
                guard let close = p.firstIndex(of: ">") else { continue }
                let n = Int(p[..<close].trimmingCharacters(in: .whitespaces)) ?? 0
                var body = String(p[p.index(after: close)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                var time: TimeInterval?
                if let (t, rest) = leadingTime(body) { time = t; body = rest }
                items.append((time, nil, "Speaker \(n + 1)", body))
            }
        } else {
            // Put every speaker label on its own line, also when a model runs turns together
            // ("… right. Speaker 2: Yes, …").
            let marker = #"(?<![\]\)\d])\s+(?=(\[?\(?\d{1,2}:\d{2}(:\d{2})?\]?\)?\s*)?(\*\*)?(Speaker|SPEAKER|Spreker|spk)[ _]?\d+(\*\*)?\s*[:\-–])"#
            let zeroBased = cleaned.range(of: #"(Speaker|SPEAKER|Spreker|spk)[ _]?0+\b"#, options: .regularExpression) != nil
            let split = cleaned.replacingOccurrences(of: marker, with: "\n", options: .regularExpression)
            var pendingTime: TimeInterval?
            for raw in split.components(separatedBy: .newlines) {
                var line = raw.trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty else { continue }
                if let (t, rest) = leadingTime(line), rest.trimmingCharacters(in: .whitespaces).isEmpty {
                    pendingTime = t   // a time on its own line belongs to the next turn
                    continue
                }
                line = line.replacingOccurrences(of: "**", with: "")
                if line.hasPrefix("- ") { line.removeFirst(2) }
                var time: TimeInterval? = pendingTime
                pendingTime = nil
                if let (t, rest) = leadingTime(line) { time = t; line = rest }
                var speaker: String?
                if let r = line.range(of: #"^\[?(Speaker|SPEAKER|Spreker|spk)[ _]?(\d+)\]?\s*[:\-–]\s*"#, options: .regularExpression) {
                    let digits = line[r].filter(\.isNumber)
                    let n = Int(digits) ?? 1
                    speaker = "Speaker \(zeroBased ? n + 1 : n)"
                    line = String(line[r.upperBound...])
                } else if time == nil, let last = items.last {
                    // continuation of the previous turn
                    items[items.count - 1].text = last.text + " " + line
                    continue
                }
                if time == nil, let (t, rest) = leadingTime(line) { time = t; line = rest }
                let body = line.trimmingCharacters(in: .whitespaces)
                if !body.isEmpty { items.append((time, nil, speaker, body)) }
            }
        }
        items = items.filter { !$0.text.isEmpty }
        guard !items.isEmpty else { return [] }

        // Fill missing times in proportion to text length.
        let totalChars = max(1, items.reduce(0) { $0 + $1.text.count })
        var cursor: TimeInterval = 0
        var result: [TranscriptSegment] = []
        for (i, it) in items.enumerated() {
            let start = it.time ?? cursor
            let estEnd = start + duration * Double(it.text.count) / Double(totalChars)
            let next = items.dropFirst(i + 1).first(where: { $0.time != nil })?.time
            let end = it.end ?? min(next ?? estEnd, max(start, estEnd))
            cursor = max(cursor, end)
            result.append(TranscriptSegment(speaker: it.speaker ?? result.last?.speaker ?? "Speaker 1",
                                            start: start + offset, end: max(start, end) + offset, text: it.text))
        }
        return result
    }

    /// "[01:23]", "01:23", "(1:02:03)", "[12.5s]" at the start of a line.
    static func leadingTime(_ s: String) -> (TimeInterval, String)? {
        guard let r = s.range(of: #"^[\[\(]?\s*(\d{1,2}:)?\d{1,2}:\d{2}(\.\d+)?\s*([-–]\s*(\d{1,2}:)?\d{1,2}:\d{2}(\.\d+)?)?\s*[\]\)]?\s*[-–:]?\s*"#,
                            options: .regularExpression) else {
            if let r = s.range(of: #"^[\[\(]\s*\d+(\.\d+)?\s*s?\s*[\]\)]\s*"#, options: .regularExpression) {
                let n = Double(s[r].filter { $0.isNumber || $0 == "." }) ?? 0
                return (n, String(s[r.upperBound...]))
            }
            return nil
        }
        let stamp = s[r].trimmingCharacters(in: CharacterSet(charactersIn: "[]()-–: ").union(.whitespaces))
        let first = stamp.components(separatedBy: CharacterSet(charactersIn: "-–")).first ?? stamp
        let parts = first.trimmingCharacters(in: .whitespaces).split(separator: ":").compactMap { Double($0) }
        let secs = parts.reduce(0) { $0 * 60 + $1 }
        return (secs, String(s[r.upperBound...]))
    }

    private static func parseJSON(_ text: String) -> [(TimeInterval?, TimeInterval?, String?, String)]? {
        guard let a = text.firstIndex(of: "["), let b = text.lastIndex(of: "]"), a < b,
              let data = String(text[a...b]).data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], !arr.isEmpty else { return nil }
        func num(_ v: Any?) -> TimeInterval? {
            if let d = v as? Double { return d }
            if let s = v as? String { return Double(s) ?? leadingTime(s)?.0 }
            return nil
        }
        func pick(_ o: [String: Any], _ keys: [String]) -> Any? {
            for k in keys { if let v = o[k] { return v } }
            return nil
        }
        return arr.compactMap { o in
            guard let t = pick(o, ["Content", "content", "text", "Text"]) as? String else { return nil }
            let spk = pick(o, ["Speaker ID", "speaker", "Speaker", "speaker_id"])
            var name: String?
            if let n = spk as? Int { name = "Speaker \(n + 1)" } else if let s = spk as? String {
                name = Int(s).map { "Speaker \($0 + 1)" } ?? s
            }
            return (num(pick(o, ["Start time", "start", "Start"])), num(pick(o, ["End time", "end", "End"])), name, t)
        }
    }
}

/// Places the audio model's turns in time by finding their opening words in the standard
/// transcript (which has real word times). Turns that can't be found keep estimated times.
enum TranscriptAligner {
    private struct RefWord { let w: String; let t: TimeInterval }

    static func norm(_ s: Substring) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    static func align(_ segments: [TranscriptSegment], to reference: [TranscriptSegment]) -> [TranscriptSegment] {
        var ref: [RefWord] = []
        for seg in reference {
            let words = seg.text.split(whereSeparator: \.isWhitespace).map(norm).filter { !$0.isEmpty }
            guard !words.isEmpty else { continue }
            let step = max(0, seg.end - seg.start) / Double(words.count)
            for (i, w) in words.enumerated() { ref.append(RefWord(w: w, t: seg.start + step * Double(i))) }
        }
        guard ref.count > 20, !segments.isEmpty else { return segments }

        var out = segments
        var cursor = 0
        for i in out.indices {
            let probe = out[i].text.split(whereSeparator: \.isWhitespace).map(norm).filter { !$0.isEmpty }.prefix(4)
            guard probe.count >= 2 else { continue }
            let window = min(ref.count, cursor + 600)
            var best: (idx: Int, score: Int)?
            if cursor < window {
                for j in cursor..<window {
                    var score = 0
                    for (k, w) in probe.enumerated() where j + k < ref.count && ref[j + k].w == w { score += 1 }
                    if score >= min(3, probe.count), best == nil || score > best!.score { best = (j, score) }
                    if score == probe.count { break }
                }
            }
            if let best {
                out[i].start = ref[best.idx].t
                cursor = best.idx + 1
            }
        }
        // Keep times increasing and give each turn an end at the next turn's start.
        for i in out.indices {
            if i > 0, out[i].start < out[i - 1].start { out[i].start = out[i - 1].start }
        }
        for i in out.indices {
            let next = i + 1 < out.count ? out[i + 1].start : max(out[i].end, out[i].start)
            out[i].end = max(out[i].start, next)
        }
        return out
    }
}

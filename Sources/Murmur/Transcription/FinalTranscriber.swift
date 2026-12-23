import FluidAudio
import Foundation

/// After recording: transcribes each audio track in full (more accurate than the
/// live preview), works out who spoke when, and builds the saved transcript.
enum FinalTranscriber {
    typealias Word = SpeakerSmoothing.Word

    struct SpeakerTurn {
        var speaker: String
        var start: Float
        var end: Float
    }

    struct Output {
        var segments: [TranscriptSegment]
        /// When you were talking (from the microphone track), used to find "You" in the accurate pass.
        var micSpeech: [ClosedRange<TimeInterval>]
    }

    /// For a recording made in Murmur (mic track + system-audio track).
    static func transcribeRecording(
        mic: URL?, micOffset: TimeInterval,
        system: URL?, systemOffset: TimeInterval,
        engine: SpeakerEngine,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> Output {
        progress("Loading the speech model…")
        let models = try await SpeechModels.shared.asr()

        var systemWords: [Word] = []
        if let system {
            progress("Transcribing the other participants…")
            systemWords = try await words(in: system, models: models, offset: systemOffset, speaker: "Others")
            if !systemWords.isEmpty {
                progress("Working out who said what…")
                systemWords = try await assignSpeakers(systemWords, file: system, offset: systemOffset, engine: engine, singleKeepsLabel: true)
            }
        }

        var micWords: [Word] = []
        var spokenMic: [Conversation.Utterance] = []
        if let mic {
            progress("Transcribing your microphone…")
            micWords = try await words(in: mic, models: models, offset: micOffset, speaker: LiveTranscriber.youLabel)
            if systemWords.isEmpty, !micWords.isEmpty {
                // In-room meeting: everyone is on the microphone, so separate the voices there.
                progress("Working out who said what…")
                micWords = try await assignSpeakers(micWords, file: mic, offset: micOffset, engine: engine, singleKeepsLabel: false)
            }
            spokenMic = Conversation.withoutEcho(Conversation.utterances(micWords), call: systemWords)
        }

        let micSpeech = systemWords.isEmpty ? [] : spokenMic.flatMap(\.words).map { $0.start...max($0.start, $0.end) }
        return Output(segments: Conversation.segments(spokenMic + Conversation.utterances(systemWords)), micSpeech: micSpeech)
    }

    /// For an imported audio file: one track, speakers separated by voice.
    static func transcribeFile(_ url: URL, engine: SpeakerEngine, progress: @escaping @Sendable (String) -> Void) async throws -> [TranscriptSegment] {
        progress("Loading the speech model…")
        let models = try await SpeechModels.shared.asr()
        progress("Transcribing…")
        var w = try await words(in: url, models: models, offset: 0, speaker: "Speaker 1")
        if !w.isEmpty {
            progress("Working out who said what…")
            w = try await assignSpeakers(w, file: url, offset: 0, engine: engine, singleKeepsLabel: false)
        }
        return Conversation.segments(Conversation.utterances(w))
    }

    // MARK: - Steps

    private static func words(in url: URL, models: AsrModels, offset: TimeInterval, speaker: String) async throws -> [Word] {
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        let result = try await manager.transcribe(url, decoderState: &state)
        guard let timings = result.tokenTimings, !timings.isEmpty else {
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? [] : [Word(text: text, start: offset, end: offset + result.duration, speaker: speaker)]
        }
        return buildWordTimings(from: timings).map {
            Word(text: $0.word, start: $0.startTime + offset, end: $0.endTime + offset, speaker: speaker)
        }
    }

    /// Who spoke when, as turns named "Speaker 1", "Speaker 2"… in order of first appearance.
    static func speakerTurns(file: URL, engine: SpeakerEngine) async throws -> [SpeakerTurn] {
        var raw: [(id: String, start: Float, end: Float)] = []
        switch engine {
        case .standard:
            let diarizer = try await SpeechModels.shared.offlineDiarizer()
            raw = try await diarizer.process(file).segments.map { ($0.speakerId, $0.startTimeSeconds, $0.endTimeSeconds) }
        case .nemotron:
            do {
                let samples = try AudioConverter().resampleAudioFile(file)
                raw = try await SpeechModels.shared.nemotronSegments(samples).map { ("\($0.speakerIndex)", $0.startSeconds, $0.endSeconds) }
            } catch {
                // Model not downloadable or failed to load: fall back rather than fail the recording.
                let diarizer = try await SpeechModels.shared.offlineDiarizer()
                raw = try await diarizer.process(file).segments.map { ($0.speakerId, $0.startTimeSeconds, $0.endTimeSeconds) }
            }
        }
        raw.sort { $0.start < $1.start }
        var names: [String: String] = [:]
        for r in raw where names[r.id] == nil { names[r.id] = "Speaker \(names.count + 1)" }
        return raw.map { SpeakerTurn(speaker: names[$0.id]!, start: $0.start, end: $0.end) }
    }

    private static func assignSpeakers(_ words: [Word], file: URL, offset: TimeInterval,
                                       engine: SpeakerEngine, singleKeepsLabel: Bool) async throws -> [Word] {
        let turns = try await speakerTurns(file: file, engine: engine)
        guard !turns.isEmpty else { return words }
        // A single voice on the call track stays "Others"; numbers only help with two or more.
        let single = singleKeepsLabel && Set(turns.map(\.speaker)).count == 1

        if single { return words }

        let spans = turns.map { (speaker: $0.speaker, start: Double($0.start), end: Double($0.end)) }
        return SpeakerSmoothing.smooth(words.map { word in
            var w = word
            w.speaker = SpeakerSmoothing.speaker(from: w.start - offset, to: w.end - offset, in: spans) ?? w.speaker
            return w
        })
    }
}

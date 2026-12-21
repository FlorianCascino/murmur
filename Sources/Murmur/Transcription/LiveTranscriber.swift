import AVFoundation
import FluidAudio
import Foundation

/// Which on-device model writes the live preview.
enum LiveSpeechEngine: String, CaseIterable, Identifiable {
    /// NVIDIA Nemotron Unified ASR 0.6B, streaming: 25 European languages, ~2 s behind, word timings.
    case nemotron
    /// NVIDIA Parakeet TDT v3 through a sliding window: 25 European languages, ~10 s behind.
    case parakeet
    var id: String { rawValue }
    var title: String {
        switch self {
        case .nemotron: return "Nemotron Unified ASR 0.6B (fast, ~2 s)"
        case .parakeet: return "Parakeet TDT v3 (steadier, ~10 s)"
        }
    }
}

/// Shows words a few seconds after they are spoken, while recording.
/// One streaming recognizer per source: your microphone and the system audio.
/// With live speaker separation on, a streaming diarizer per source tells the voices
/// apart, so the call's audio shows as Speaker 1, Speaker 2, …
/// The live text is a preview; the saved transcript comes from `FinalTranscriber`.
@MainActor
final class LiveTranscriber {
    struct Line: Identifiable, Equatable {
        let id = UUID()
        var speaker: String
        var start: TimeInterval
        var text: String
    }

    private(set) var lines: [Line] = []
    /// Words not yet settled, per source.
    private(set) var volatile: [String: String] = [:]
    var onChange: (() -> Void)?

    nonisolated static let youLabel = "You"
    nonisolated static let othersLabel = "Others"
    nonisolated static let roomLabel = "In the room"

    private typealias Feed = (stream: AsyncStream<AVAudioPCMBuffer>, cont: AsyncStream<AVAudioPCMBuffer>.Continuation)
    /// Buffers go through a stream so they reach the recognizer in order.
    private let feeds: [String: Feed] = {
        var d: [String: Feed] = [:]
        for label in [LiveTranscriber.youLabel, LiveTranscriber.othersLabel] {
            let (s, c) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self, bufferingPolicy: .bufferingNewest(500))
            d[label] = (stream: s, cont: c)
        }
        return d
    }()
    private let slots: [String: DiarizerSlot] = [LiveTranscriber.youLabel: DiarizerSlot(), LiveTranscriber.othersLabel: DiarizerSlot()]
    private var listeners: [Task<Void, Never>] = []
    private var startDate = Date()
    private var engine: LiveSpeechEngine = .nemotron

    // Nemotron path
    private var unified: [String: StreamingUnifiedAsrManager] = [:]
    private var pending: [String: [WordTiming]] = [:]
    // Parakeet path
    private var sliding: [String: SlidingWindowAsrManager] = [:]
    private var lastConfirmed: [String: String] = [:]
    private var wordTimes: [String: [(time: Double, word: String)]] = [:]
    private var assignedUntil: [String: Double] = [:]

    private var lastSpeaker: [String: String] = [:]
    private var prefixes: [String: String] = [:]

    /// Call: your mic is "You", the call's audio "Others". Room: everyone is on the mic.
    let mode: RecordingMode
    init(mode: RecordingMode = .call) { self.mode = mode }

    /// The sources that are listened to in this mode.
    private var labels: [String] { mode == .room ? [Self.youLabel] : [Self.youLabel, Self.othersLabel] }

    /// What a source is called when its voices are not told apart.
    private func plainName(_ label: String) -> String {
        mode == .room && label == Self.youLabel ? Self.roomLabel : label
    }

    /// The name shown for a source's unsettled words.
    func currentName(for label: String) -> String { lastSpeaker[label] ?? plainName(label) }

    func start(startDate: Date) async throws {
        self.startDate = startDate
        lines = []; volatile = [:]; pending = [:]; lastConfirmed = [:]; wordTimes = [:]; assignedUntil = [:]; lastSpeaker = [:]
        engine = Prefs.liveEngine

        // Speaker separation loads beside the recognizer and joins in when ready.
        prefixes = [:]
        if Prefs.liveSpeakerSeparation {
            switch mode {
            case .call: prefixes[Self.othersLabel] = "Speaker"
            case .room: prefixes[Self.youLabel] = "Speaker"
            }
        }
        let diarizerEngine = Prefs.liveDiarizer
        for label in prefixes.keys {
            guard let slot = slots[label] else { continue }
            Task.detached { if let d = try? await LiveDiarizer.make(diarizerEngine) { slot.attach(d) } }
        }

        switch engine {
        case .nemotron: try await startUnified()
        case .parakeet: try await startSliding()
        }
    }

    private func startUnified() async throws {
        let language = NemotronUnifiedLanguage(rawValue: Prefs.liveLanguage) ?? .auto
        for label in labels {
            let manager = StreamingUnifiedAsrManager(config: UnifiedConfig(family: .nemotronMultilingual(language)))
            try await manager.loadModels()
            unified[label] = manager
            guard let stream = feeds[label]?.stream, let slot = slots[label] else { continue }
            listeners.append(Task.detached { [weak self] in
                for await buffer in stream {
                    slot.add(buffer)
                    var words: [WordTiming] = []
                    do {
                        try await manager.appendAudio(buffer)
                        try await manager.processBufferedAudio()
                        words = await manager.consumeWordTimings()
                    } catch { continue }
                    await self?.receive(words, from: label)
                }
            })
        }
    }

    private func startSliding() async throws {
        let models = try await SpeechModels.shared.asr()
        for (label, source) in [(Self.youLabel, AudioSource.microphone), (Self.othersLabel, AudioSource.system)] where labels.contains(label) {
            let manager = SlidingWindowAsrManager(config: .streaming)
            try await manager.loadModels(models)
            let updates = await manager.transcriptionUpdates
            try await manager.startStreaming(source: source)
            sliding[label] = manager
            listeners.append(Task { [weak self] in
                for await update in updates { self?.handle(update, from: label) }
            })
            if let stream = feeds[label]?.stream, let slot = slots[label] {
                listeners.append(Task.detached {
                    for await buffer in stream {
                        slot.add(buffer)
                        await manager.streamAudio(buffer)
                    }
                })
            }
        }
    }

    nonisolated func feed(_ buffer: AVAudioPCMBuffer, from label: String) {
        feeds[label]?.cont.yield(buffer)
    }

    func stop() async {
        feeds.values.forEach { $0.cont.finish() }
        for manager in sliding.values {
            _ = try? await manager.finish()
            await manager.cleanup()
        }
        for (label, manager) in unified {
            _ = try? await manager.finish()
            receive(await manager.consumeWordTimings(), from: label, isFinal: true)
            await manager.cleanup()
        }
        listeners.forEach { $0.cancel() }
        listeners = []
        sliding = [:]
        unified = [:]
        slots.values.forEach { $0.detach() }
    }

    // MARK: Nemotron path: words with times

    private func receive(_ words: [WordTiming], from label: String, isFinal: Bool = false) {
        pending[label, default: []].append(contentsOf: words.filter { !$0.word.trimmingCharacters(in: .whitespaces).isEmpty })
        guard var queue = pending[label], !queue.isEmpty else { return }
        let slot = slots[label]
        let separated = prefixes[label] != nil && slot?.isReady == true
        let covered = slot?.coveredSeconds ?? 0
        let fed = slot?.fedSeconds ?? 0
        var changed = false
        while let w = queue.first {
            // Wait until the diarizer has heard past this word (but never more than 6 s).
            if separated, !isFinal, w.endTime + 0.3 > covered, fed - w.endTime < 6 { break }
            queue.removeFirst()
            let speaker: String
            if separated, let prefix = prefixes[label], let n = slot?.speaker(from: w.startTime, to: w.endTime) {
                speaker = "\(prefix) \(n + 1)"
            } else if separated {
                speaker = lastSpeaker[label] ?? plainName(label)
            } else {
                speaker = plainName(label)
            }
            lastSpeaker[label] = speaker
            append(w.word.trimmingCharacters(in: .whitespaces), speaker: speaker, at: w.startTime)
            changed = true
        }
        pending[label] = queue
        let waiting = queue.map(\.word).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if volatile[label] != waiting { volatile[label] = waiting; changed = true }
        if changed { onChange?() }
    }

    // MARK: Parakeet path: confirmed text, times from the token timings

    private func handle(_ update: SlidingWindowTranscriptionUpdate, from label: String) {
        recordWordTimes(update, label: label)
        let confirmed = update.confirmedTranscript
        let previous = lastConfirmed[label] ?? ""
        if confirmed.count > previous.count {
            let delta = confirmed.hasPrefix(previous)
                ? String(confirmed.dropFirst(previous.count))
                : String(confirmed.suffix(confirmed.count - previous.count))   // earlier words were re-spelled
            appendTimedText(delta.trimmingCharacters(in: .whitespacesAndNewlines), label: label)
            lastConfirmed[label] = confirmed
        }
        volatile[label] = update.volatileTranscript
        onChange?()
    }

    /// Keeps each word's time; a later window re-decodes from its first word on.
    private func recordWordTimes(_ update: SlidingWindowTranscriptionUpdate, label: String) {
        let words = buildWordTimings(from: update.tokenTimings).filter { !$0.word.isEmpty }
        guard let first = words.first?.startTime else { return }
        var list = (wordTimes[label] ?? []).filter { $0.time < first - 0.01 } + words.map { ($0.startTime, $0.word) }
        if list.count > 3000 { list.removeFirst(list.count - 3000) }
        wordTimes[label] = list
    }

    private func appendTimedText(_ text: String, label: String) {
        let words = text.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return }
        let slot = slots[label]
        let separated = prefixes[label] != nil && slot?.isReady == true
        let pool = (wordTimes[label] ?? []).filter { $0.time > (assignedUntil[label] ?? -1) }
        let times: [Double] = words.indices.map { i in
            pool.isEmpty ? max(0, Date().timeIntervalSince(startDate) - 3) : pool[min(pool.count - 1, i * pool.count / words.count)].time
        }
        if let last = times.last, !pool.isEmpty { assignedUntil[label] = last }
        for (word, t) in zip(words, times) {
            var speaker = plainName(label)
            if separated, let prefix = prefixes[label] {
                speaker = slot?.speaker(from: t, to: t + 0.4).map { "\(prefix) \($0 + 1)" } ?? lastSpeaker[label] ?? plainName(label)
            }
            lastSpeaker[label] = speaker
            append(word, speaker: speaker, at: t)
        }
    }

    // MARK: Lines

    private func append(_ text: String, speaker: String, at time: TimeInterval) {
        guard !text.isEmpty else { return }
        let glue = text.first.map { ",.;:!?)".contains($0) } ?? false
        if var last = lines.last, last.speaker == speaker {
            last.text += (glue ? "" : " ") + text
            lines[lines.count - 1] = last
        } else {
            lines.append(Line(speaker: speaker, start: max(0, time), text: text))
        }
    }

    var plainText: String {
        lines.map { "[\(Recording.clock($0.start))] \($0.speaker): \($0.text)" }.joined(separator: "\n")
    }
}

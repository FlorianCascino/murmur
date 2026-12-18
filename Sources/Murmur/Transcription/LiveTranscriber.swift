import AVFoundation
import FluidAudio
import Foundation

/// Shows words a few seconds after they are spoken, while recording.
/// One streaming recognizer per source: your microphone and the system audio.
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
    private(set) var volatile: [String: String] = [:]
    var onChange: (() -> Void)?

    private var managers: [String: SlidingWindowAsrManager] = [:]
    /// Buffers go through a stream so they reach the recognizer in order.
    private typealias Feed = (stream: AsyncStream<AVAudioPCMBuffer>, cont: AsyncStream<AVAudioPCMBuffer>.Continuation)
    private let feeds: [String: Feed] = {
        var d: [String: Feed] = [:]
        for label in ["You", "Others"] {
            let (s, c) = AsyncStream.makeStream(of: AVAudioPCMBuffer.self, bufferingPolicy: .bufferingNewest(500))
            d[label] = (stream: s, cont: c)
        }
        return d
    }()
    private var listeners: [Task<Void, Never>] = []
    private var lastConfirmed: [String: String] = [:]
    private var startDate = Date()

    nonisolated static let youLabel = "You"
    nonisolated static let othersLabel = "Others"

    func start(startDate: Date) async throws {
        self.startDate = startDate
        lines = []
        volatile = [:]
        lastConfirmed = [:]
        let models = try await SpeechModels.shared.asr()
        for (label, source) in [(Self.youLabel, AudioSource.microphone), (Self.othersLabel, AudioSource.system)] {
            let manager = SlidingWindowAsrManager(config: .streaming)
            try await manager.loadModels(models)
            let updates = await manager.transcriptionUpdates
            try await manager.startStreaming(source: source)
            managers[label] = manager
            listeners.append(Task { [weak self] in
                for await update in updates {
                    self?.handle(update, from: label)
                }
            })
            if let stream = feeds[label]?.stream {
                listeners.append(Task.detached {
                    for await buffer in stream {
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
        for manager in managers.values {
            _ = try? await manager.finish()
            await manager.cleanup()
        }
        listeners.forEach { $0.cancel() }
        listeners = []
        managers = [:]
    }

    private func handle(_ update: SlidingWindowTranscriptionUpdate, from label: String) {
        let confirmed = update.confirmedTranscript
        let previous = lastConfirmed[label] ?? ""
        if confirmed.count > previous.count {
            let delta: String
            if confirmed.hasPrefix(previous) {
                delta = String(confirmed.dropFirst(previous.count))
            } else {
                // The recognizer re-spelled earlier words; only take what is new.
                delta = String(confirmed.suffix(confirmed.count - previous.count))
            }
            append(delta.trimmingCharacters(in: .whitespacesAndNewlines), speaker: label)
            lastConfirmed[label] = confirmed
        }
        volatile[label] = update.volatileTranscript
        onChange?()
    }

    private func append(_ text: String, speaker: String) {
        guard !text.isEmpty else { return }
        let now = Date().timeIntervalSince(startDate)
        if var last = lines.last, last.speaker == speaker {
            last.text += " " + text
            lines[lines.count - 1] = last
        } else {
            lines.append(Line(speaker: speaker, start: max(0, now - 3), text: text))
        }
    }

    var plainText: String {
        lines.map { "[\(Recording.clock($0.start))] \($0.speaker): \($0.text)" }.joined(separator: "\n")
    }
}

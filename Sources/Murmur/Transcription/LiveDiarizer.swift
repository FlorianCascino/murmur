import AVFoundation
import FluidAudio
import Foundation

/// Which streaming diarizer tells voices apart while recording.
enum LiveDiarizerEngine: String, CaseIterable, Identifiable {
    /// NVIDIA Nemotron 3 Diarization, streaming: up to 8 speakers, about 1 s behind.
    case nemotron
    /// NVIDIA Sortformer v2, streaming: up to 4 speakers, about 1 s behind.
    case sortformer
    var id: String { rawValue }
    var title: String {
        switch self {
        case .nemotron: return "Nemotron 3 Diarization (up to 8 voices)"
        case .sortformer: return "Sortformer (up to 4 voices, lighter)"
        }
    }
}

/// "Who is speaking now" while recording, for one audio source, on the Neural Engine.
/// The models download from Hugging Face the first time.
final class LiveDiarizer: @unchecked Sendable {
    private enum Backend {
        case nemotron(Nemotron3Diarizer)
        case sortformer(SortformerDiarizer)
    }

    private let backend: Backend
    private let converter = AudioConverter()
    private let lock = NSLock()
    /// Nemotron: the loudest voice per 10 ms frame (-1 = nobody).
    private var frames: [Int8] = []
    /// Sortformer: speech turns.
    private var spans: [UUID: (speaker: Int, start: Double, end: Double)] = [:]
    private var tentative: [(speaker: Int, start: Double, end: Double)] = []
    private var covered: Double = 0

    private init(_ backend: Backend) { self.backend = backend }

    static func make(_ engine: LiveDiarizerEngine) async throws -> LiveDiarizer {
        switch engine {
        case .nemotron:
            let config = Nemotron3Config.fast
            let models = try await Nemotron3Models.loadFromHuggingFace(config: config)
            return LiveDiarizer(.nemotron(Nemotron3Diarizer(config: config, models: models)))
        case .sortformer:
            let d = SortformerDiarizer(config: .default)
            let models = try await SortformerModels.loadFromHuggingFace(config: .default)
            d.initialize(models: models)
            return LiveDiarizer(.sortformer(d))
        }
    }

    /// Seconds of audio this diarizer has decided on.
    var coveredSeconds: Double { lock.withLock { covered } }

    /// Called from one feeding task at a time.
    func add(_ buffer: AVAudioPCMBuffer) {
        guard let mono = try? converter.resampleBuffer(buffer), !mono.isEmpty else { return }
        switch backend {
        case .nemotron(let d):
            d.appendAudio(mono)
            guard let results = try? d.processBufferedAudio(), !results.isEmpty else { return }
            var newFrames: [Int8] = []
            for r in results {
                for f in 0..<r.frameCount {
                    var best = -1
                    var bestP: Float = 0.5
                    for s in 0..<r.numSpeakers where r.probabilities[f * r.numSpeakers + s] > bestP {
                        best = s; bestP = r.probabilities[f * r.numSpeakers + s]
                    }
                    newFrames.append(Int8(best))
                }
            }
            lock.withLock {
                frames.append(contentsOf: newFrames)
                covered = Double(frames.count) * 0.01
            }
        case .sortformer(let d):
            let update = try? d.process(samples: mono, sourceSampleRate: 16_000)
            lock.withLock {
                guard let update else { return }
                for s in update.finalizedSegments {
                    spans[s.id] = (s.speakerIndex, Double(s.startTime), Double(s.endTime))
                }
                tentative = update.tentativeSegments.map { ($0.speakerIndex, Double($0.startTime), Double($0.endTime)) }
                covered = max(covered, Double(update.chunkResult.tentativeStartFrame) * 0.08)
            }
        }
    }

    /// The voice heard most between two moments (seconds since this diarizer started).
    func speaker(from start: Double, to end: Double) -> Int? {
        lock.withLock {
            var talk: [Int: Double] = [:]
            if frames.isEmpty {
                for s in Array(spans.values) + tentative {
                    let overlap = min(s.end, end) - max(s.start, start)
                    if overlap > 0 { talk[s.speaker, default: 0] += overlap }
                }
            } else {
                let a = max(0, Int(start * 100)), b = min(frames.count, Int(end * 100))
                if a < b { for i in a..<b where frames[i] >= 0 { talk[Int(frames[i]), default: 0] += 0.01 } }
            }
            return talk.max { $0.value < $1.value }?.key
        }
    }

    func stop() {
        if case .sortformer(let d) = backend { d.cleanup() }
    }
}

/// Holds a source's diarizer once it has loaded, and keeps its clock in line with the
/// recognizer's: audio that went by before it was ready counts as an offset.
final class DiarizerSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var diarizer: LiveDiarizer?
    private var fed: Double = 0
    private var offset: Double = 0

    var isReady: Bool { lock.withLock { diarizer != nil } }
    /// Seconds of audio that went through this source.
    var fedSeconds: Double { lock.withLock { fed } }
    /// Up to where (recognizer time) speakers are known.
    var coveredSeconds: Double {
        let (d, off) = lock.withLock { (diarizer, offset) }
        return (d?.coveredSeconds ?? 0) + off
    }

    func attach(_ d: LiveDiarizer) { lock.withLock { diarizer = d; offset = fed } }

    func detach() {
        let d = lock.withLock { () -> LiveDiarizer? in
            let d = diarizer; diarizer = nil; fed = 0; offset = 0; return d
        }
        d?.stop()
    }

    func add(_ buffer: AVAudioPCMBuffer) {
        let d = lock.withLock { () -> LiveDiarizer? in
            fed += Double(buffer.frameLength) / max(1, buffer.format.sampleRate)
            return diarizer
        }
        d?.add(buffer)
    }

    /// The voice heard during a word, in the recognizer's time.
    func speaker(from start: Double, to end: Double) -> Int? {
        let (d, off) = lock.withLock { (diarizer, offset) }
        guard let d else { return nil }
        return d.speaker(from: start - off - 0.1, to: end - off + 0.1)
            ?? d.speaker(from: start - off - 1.5, to: end - off + 1.5)
    }
}

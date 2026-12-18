import FluidAudio
import Foundation

/// Loads the on-device speech models once (Parakeet for speech-to-text, pyannote
/// for "who spoke when"). They download from Hugging Face on first use.
actor SpeechModels {
    static let shared = SpeechModels()

    private var asrModels: AsrModels?
    private var asrLoading: Task<AsrModels, Error>?
    private var diarizer: OfflineDiarizerManager?

    /// `.v3` is multilingual (25 European languages); `.v2` is English-only.
    func asr(version: AsrModelVersion = .v3) async throws -> AsrModels {
        if let asrModels { return asrModels }
        if let asrLoading { return try await asrLoading.value }
        let task = Task { try await AsrModels.downloadAndLoad(version: version) }
        asrLoading = task
        do {
            let models = try await task.value
            asrModels = models
            asrLoading = nil
            return models
        } catch {
            asrLoading = nil
            throw error
        }
    }

    private var nemotron: Nemotron3Models?

    /// "Who spoke when" with NVIDIA Nemotron 3 Diarization (offline preset).
    func nemotronSegments(_ samples: [Float]) async throws -> [Nemotron3Segment] {
        let config = Nemotron3Config.offline
        if nemotron == nil {
            nemotron = try await Nemotron3Models.loadFromHuggingFace(config: config)
        }
        let diarizer = Nemotron3Diarizer(config: config, models: nemotron!)
        let (probs, frames) = try diarizer.processComplete(samples)
        return Nemotron3Diarizer.segments(probabilities: probs, frameCount: frames)
    }

    /// Frees the speech models between recordings (they reload in a few seconds).
    func unload() {
        asrModels = nil
        diarizer = nil
        nemotron = nil
    }

    func offlineDiarizer() async throws -> OfflineDiarizerManager {
        if let diarizer { return diarizer }
        let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig())
        try await manager.prepareModels()
        diarizer = manager
        return manager
    }

    var isASRLoaded: Bool { asrModels != nil }
}

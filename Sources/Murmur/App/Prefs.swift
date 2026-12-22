import Foundation

/// User settings, stored in UserDefaults.
enum Prefs {
    private static let d = UserDefaults.standard

    /// Changes to stored settings that come with an update; each runs once.
    static func migrate() {
        // The accurate pass became something you choose per meeting (or queue), not a default.
        if !d.bool(forKey: "accuratePassIsOptIn") {
            defaultAccuratePass = false
            d.set(true, forKey: "accuratePassIsOptIn")
        }
    }

    static var serverURL: String {
        get { d.string(forKey: "serverURL") ?? LlamaService.runningServiceURL()?.absoluteString ?? LlamaService.defaultURLs[0] }
        set { d.set(newValue, forKey: "serverURL") }
    }
    static var apiKey: String {
        get { d.string(forKey: "apiKey") ?? "" }
        set { d.set(newValue, forKey: "apiKey") }
    }
    static var model: String {
        get { d.string(forKey: "model") ?? "" }
        set { d.set(newValue, forKey: "model") }
    }
    static var llamaBinary: String {
        get { d.string(forKey: "llamaBinary") ?? LlamaService.detectBinary() ?? "" }
        set { d.set(newValue, forKey: "llamaBinary") }
    }
    static var maxCharsPerRequest: Int {
        get { let v = d.integer(forKey: "maxChars"); return v > 0 ? v : 60_000 }
        set { d.set(newValue, forKey: "maxChars") }
    }
    /// Load the chosen models when a recording starts and unload them when Murmur is done.
    static var manageModels: Bool {
        get { d.object(forKey: "manageModels") as? Bool ?? true }
        set { d.set(newValue, forKey: "manageModels") }
    }
    /// The "Summary" choice for the next recordings: a model id, or `noSummary` when
    /// recordings should only be transcribed. Choosing a model turns summaries back on.
    static let noSummary = "none"
    static var summaryChoice: String {
        get { autoSummarize ? model : noSummary }
        set {
            if newValue == noSummary {
                autoSummarize = false
            } else {
                model = newValue
                autoSummarize = true
            }
        }
    }
    static var autoSummarize: Bool {
        get { d.object(forKey: "autoSummarize") as? Bool ?? true }
        set { d.set(newValue, forKey: "autoSummarize") }
    }
    static var keepAudio: Bool {
        get { d.object(forKey: "keepAudio") as? Bool ?? true }
        set { d.set(newValue, forKey: "keepAudio") }
    }
    static var captureSystemAudio: Bool {
        get { d.object(forKey: "captureSystemAudio") as? Bool ?? true }
        set { d.set(newValue, forKey: "captureSystemAudio") }
    }
    /// Call (you on the mic, others through system audio) or room (shared microphone).
    /// Older versions stored this as two switches; they decide the first default.
    static var recordingMode: RecordingMode {
        get {
            if let m = d.string(forKey: "recordingMode").flatMap(RecordingMode.init(rawValue:)) { return m }
            return sharedMicrophone || !captureSystemAudio ? .room : .call
        }
        set { d.set(newValue.rawValue, forKey: "recordingMode") }
    }
    /// What runs the accurate after-meeting pass.
    static var accurateEngine: AccurateEngine {
        get { d.string(forKey: "accurateEngine").flatMap(AccurateEngine.init(rawValue:)) ?? .nemotron }
        set { d.set(newValue.rawValue, forKey: "accurateEngine") }
    }
    /// Decoder size of Nemotron 3.5 Transcribe (see NemotronTranscribe.Quant); empty = fits this Mac.
    static var nemotronQuant: String {
        get { d.string(forKey: "nemotronQuant") ?? "" }
        set { d.set(newValue, forKey: "nemotronQuant") }
    }
    /// Path to NeMo-Speech.cpp's `nemo-speech`; empty = the usual places.
    static var nemoSpeechBinary: String {
        get { d.string(forKey: "nemoSpeechBinary") ?? "" }
        set { d.set(newValue, forKey: "nemoSpeechBinary") }
    }
    /// Audio model on the llama.cpp server for the accurate after-meeting pass.
    static var transcriptionModel: String {
        get { d.string(forKey: "transcriptionModel") ?? "" }
        set { d.set(newValue, forKey: "transcriptionModel") }
    }
    /// Separate server for the audio model; empty = same server as summaries.
    static var transcriptionServerURL: String {
        get { d.string(forKey: "transcriptionServerURL") ?? "" }
        set { d.set(newValue, forKey: "transcriptionServerURL") }
    }
    static var maxMinutesPerRequest: Int {
        get { let v = d.integer(forKey: "maxMinutes"); return v > 0 ? v : 30 }
        set { d.set(newValue, forKey: "maxMinutes") }
    }
    /// Defaults copied into each new recording.
    static var defaultAccuratePass: Bool {
        get { d.bool(forKey: "defaultAccuratePass") }
        set { d.set(newValue, forKey: "defaultAccuratePass") }
    }
    static var defaultSpeakerEngine: SpeakerEngine {
        get { d.string(forKey: "defaultSpeakerEngine").flatMap(SpeakerEngine.init(rawValue:)) ?? .standard }
        set { d.set(newValue.rawValue, forKey: "defaultSpeakerEngine") }
    }
    static var keepSpeechModelLoaded: Bool {
        get { d.bool(forKey: "keepSpeechModelLoaded") }
        set { d.set(newValue, forKey: "keepSpeechModelLoaded") }
    }
    static var openLibraryAtLaunch: Bool {
        get { d.bool(forKey: "openLibraryAtLaunch") }
        set { d.set(newValue, forKey: "openLibraryAtLaunch") }
    }
    // MARK: Live transcript
    static var liveEngine: LiveSpeechEngine {
        get { d.string(forKey: "liveEngine").flatMap(LiveSpeechEngine.init(rawValue:)) ?? .nemotron }
        set { d.set(newValue.rawValue, forKey: "liveEngine") }
    }
    /// "auto" or a language code (nl, en, de, …) for the Nemotron live model.
    static var liveLanguage: String {
        get { d.string(forKey: "liveLanguage") ?? "auto" }
        set { d.set(newValue, forKey: "liveLanguage") }
    }
    static var liveSpeakerSeparation: Bool {
        get { d.object(forKey: "liveSpeakerSeparation") as? Bool ?? true }
        set { d.set(newValue, forKey: "liveSpeakerSeparation") }
    }
    static var liveDiarizer: LiveDiarizerEngine {
        get { d.string(forKey: "liveDiarizer").flatMap(LiveDiarizerEngine.init(rawValue:)) ?? .nemotron }
        set { d.set(newValue.rawValue, forKey: "liveDiarizer") }
    }
    /// Several people speak into this Mac's microphone (an in-room meeting): separate them too.
    static var sharedMicrophone: Bool {
        get { d.bool(forKey: "sharedMicrophone") }
        set { d.set(newValue, forKey: "sharedMicrophone") }
    }
    static var liveWindowOnTop: Bool {
        get { d.object(forKey: "liveWindowOnTop") as? Bool ?? true }
        set { d.set(newValue, forKey: "liveWindowOnTop") }
    }
    static var liveTextSize: Double {
        get { let v = d.double(forKey: "liveTextSize"); return v > 0 ? v : 17 }
        set { d.set(newValue, forKey: "liveTextSize") }
    }

    // MARK: Search
    /// Embedding model on the llama.cpp server; empty = search by words only.
    static var embeddingModel: String {
        get { d.string(forKey: "embeddingModel") ?? "" }
        set { d.set(newValue, forKey: "embeddingModel") }
    }
    /// Separate server for embeddings; empty = the summary server.
    static var embeddingServerURL: String {
        get { d.string(forKey: "embeddingServerURL") ?? "" }
        set { d.set(newValue, forKey: "embeddingServerURL") }
    }

    /// Where new builds (Murmur-build-N.zip) are dropped.
    static var updatesFolder: String {
        get { d.string(forKey: "updatesFolder") ?? (NSHomeDirectory() + "/Office projects/2612 Transcriber/Updates") }
        set { d.set(newValue, forKey: "updatesFolder") }
    }
    /// Where Murmur installs itself; each update replaces the app here.
    static var installPath: String {
        get {
            if let p = d.string(forKey: "installPath") { return p }
            return FileManager.default.isWritableFile(atPath: "/Applications")
                ? "/Applications/Murmur.app" : NSHomeDirectory() + "/Applications/Murmur.app"
        }
        set { d.set(newValue, forKey: "installPath") }
    }
    static var defaultOptions: ProcessingOptions {
        ProcessingOptions(accuratePass: defaultAccuratePass, speakerEngine: defaultSpeakerEngine)
    }

    static var defaultTemplateID: UUID {
        get { d.string(forKey: "defaultTemplate").flatMap(UUID.init(uuidString:)) ?? SummaryTemplate.meetingID }
        set { d.set(newValue.uuidString, forKey: "defaultTemplate") }
    }
}

/// Engines for the accurate pass.
enum AccurateEngine: String, CaseIterable, Identifiable {
    /// NVIDIA Nemotron 3.5 Transcribe, run by Murmur through NeMo-Speech.cpp.
    case nemotron
    /// Any audio model on the llama.cpp server (Qwen3-ASR, VibeVoice-ASR, …).
    case llamaServer
    var id: String { rawValue }
    var title: String {
        switch self {
        case .nemotron: "Nemotron 3.5 Transcribe (built in)"
        case .llamaServer: "Audio model on the llama.cpp server"
        }
    }
}

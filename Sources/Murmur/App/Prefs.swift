import Foundation

/// User settings, stored in UserDefaults.
enum Prefs {
    private static let d = UserDefaults.standard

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

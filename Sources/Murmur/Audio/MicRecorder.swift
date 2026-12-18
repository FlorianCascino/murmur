import AVFoundation

/// Records the default microphone to a file and hands every buffer to `onBuffer`.
final class MicRecorder {
    private let engine = AVAudioEngine()
    private var file: AVAudioFile?
    private let writeQueue = DispatchQueue(label: "murmur.mic.write")
    var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// Called once with the time the first buffer arrived.
    var onFirstBuffer: ((Date) -> Void)?
    private var sawFirst = false

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start(writingTo url: URL) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw RecorderError.message("No microphone input is available.")
        }
        file = try AVAudioFile(forWriting: url, settings: format.settings,
                               commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        sawFirst = false
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            if !self.sawFirst { self.sawFirst = true; self.onFirstBuffer?(Date()) }
            self.writeQueue.async { try? self.file?.write(from: buffer) }
            self.onBuffer?(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        writeQueue.sync { file = nil }  // closes the file
    }
}

enum RecorderError: LocalizedError {
    case message(String)
    case osStatus(String, OSStatus)

    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        case .osStatus(let what, let code): return "\(what) failed (OSStatus \(code))."
        }
    }
}

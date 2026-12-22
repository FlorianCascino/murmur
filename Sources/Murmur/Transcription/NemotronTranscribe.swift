import AppKit
import Foundation

/// NVIDIA Nemotron 3.5 Transcribe, run by Murmur itself for the accurate after-meeting pass.
///
/// The model is a speech encoder plus a language-model decoder, both as GGUF files. Plain
/// llama.cpp can't load the encoder, so Murmur runs NVIDIA's NeMo-Speech.cpp (`nemo-speech
/// serve`) on its own port only while a recording is being refined, and stops it afterwards so
/// the memory is free again. Murmur can install the runtime and download the two model files.
@Observable @MainActor
final class NemotronTranscribe {
    static let shared = NemotronTranscribe()

    static let repo = "AtomicChat/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B-GGUF"
    static let encoderFile = "NVIDIA-Nemotron-3.5-Transcribe-30B-A4B-Encoder-F16.gguf"
    static let encoderGB = 1.67
    static let port = 9941

    /// Decoder sizes. The encoder (1.7 GB) comes on top.
    enum Quant: String, CaseIterable, Identifiable {
        case q2L = "AD-Q2_0_L"
        case iq4 = "AD-IQ4_NL"
        case iq4L = "AD-IQ4_NL_L"
        case q5XL = "AD-Q5_0_XL"
        case q8 = "Q8_0"
        var id: String { rawValue }
        var file: String { "NVIDIA-Nemotron-3.5-Transcribe-30B-A4B-\(rawValue).gguf" }
        var gigabytes: Double {
            switch self {
            case .q2L: 15.55
            case .iq4: 19.68
            case .iq4L: 22.55
            case .q5XL: 29.26
            case .q8: 35.0
            }
        }
        /// Memory (GB) the Mac should have for this size to run beside the rest of the system.
        var minimumMemoryGB: Int {
            switch self {
            case .q2L: 24
            case .iq4: 32
            case .iq4L: 36
            case .q5XL: 48
            case .q8: 64
            }
        }
        var title: String {
            let quality: String
            switch self {
            case .q2L: quality = "smallest"
            case .iq4: quality = "good"
            case .iq4L: quality = "better"
            case .q5XL: quality = "near original"
            case .q8: quality = "original quality"
            }
            return "\(rawValue) · \(String(format: "%.1f", gigabytes)) GB · \(quality) · for \(minimumMemoryGB) GB Macs"
        }

        /// The largest size that fits this Mac's memory.
        static var recommended: Quant {
            let gb = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
            return allCases.last { gb >= $0.minimumMemoryGB } ?? .q2L
        }
    }

    // MARK: - State shown in Settings

    var runtimePath: String? = NemotronTranscribe.findRuntime()
    var installing = false
    var installLog = ""
    var downloading: String?          // file being downloaded
    var downloadFraction: Double = 0
    var downloadDetail = ""
    var serverRunning = false
    var status = ""

    private var server: Process?
    private var downloadTask: Task<Void, Never>?
    private var downloader: FileDownloader?

    private init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NemotronTranscribe.shared.server?.terminate() }
        }
    }

    // MARK: - Files

    static var modelsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Murmur/Models/Nemotron-3.5-Transcribe", isDirectory: true)
    }

    /// Folders that may hold the model: Murmur's own, and a Hugging Face cache snapshot
    /// (`hf download AtomicChat/NVIDIA-Nemotron-3.5-Transcribe-30B-A4B-GGUF …`).
    static var searchFolders: [URL] {
        var out = [modelsFolder]
        let snapshots = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub/models--\(repo.replacingOccurrences(of: "/", with: "--"))/snapshots")
        if let items = try? FileManager.default.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: nil) {
            out += items
        }
        return out
    }

    /// The decoder of this size, if it is on disk with its encoder in the same folder.
    static func decoderPath(_ quant: Quant) -> URL? {
        let fm = FileManager.default
        for folder in searchFolders {
            let dec = folder.appendingPathComponent(quant.file), enc = folder.appendingPathComponent(encoderFile)
            if fm.fileExists(atPath: dec.path), fm.fileExists(atPath: enc.path) { return dec }
        }
        return nil
    }

    static func hasEncoder() -> Bool {
        searchFolders.contains { FileManager.default.fileExists(atPath: $0.appendingPathComponent(encoderFile).path) }
    }

    /// Sizes already downloaded.
    static var installedQuants: [Quant] { Quant.allCases.filter { decoderPath($0) != nil } }

    var selectedQuant: Quant {
        get { Quant(rawValue: Prefs.nemotronQuant) ?? .recommended }
        set { Prefs.nemotronQuant = newValue.rawValue }
    }

    var isReady: Bool { runtimePath != nil && Self.decoderPath(selectedQuant) != nil }

    /// A short line for menus: what the accurate pass will use.
    var summary: String {
        if runtimePath == nil { return "Nemotron 3.5 Transcribe: install the runtime (Settings › Transcription)" }
        if Self.decoderPath(selectedQuant) == nil { return "Nemotron 3.5 Transcribe: download the model (Settings › Transcription)" }
        return "Nemotron 3.5 Transcribe \(selectedQuant.rawValue)"
    }

    // MARK: - Runtime (NeMo-Speech.cpp)

    static var runtimeCandidates: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            Prefs.nemoSpeechBinary,
            "\(home)/.local/bin/nemo-speech",
            "\(home)/Library/Application Support/NeMoSpeech/bin/nemo-speech",
            "/opt/homebrew/bin/nemo-speech",
            "/usr/local/bin/nemo-speech",
        ].filter { !$0.isEmpty }
    }

    static func findRuntime() -> String? {
        runtimeCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Installs NeMo-Speech.cpp with NVIDIA's own installer (prebuilt Metal build, no admin rights,
    /// into ~/Library/Application Support/NeMoSpeech with a link in ~/.local/bin).
    func installRuntime() async {
        guard !installing else { return }
        installing = true
        installLog = "Downloading NeMo-Speech.cpp (Metal build for Apple Silicon)…\n"
        let script = "curl -fsSL https://github.com/NVIDIA/NeMo-Speech.cpp/raw/main/scripts/install.sh | sh -s -- --backend metal --binary-only --no-modify-path"
        let (code, output) = await Self.run("/bin/sh", ["-c", script]) { [weak self] line in
            Task { @MainActor in self?.installLog += line }
        }
        installLog = output.isEmpty ? installLog : output
        runtimePath = Self.findRuntime()
        if code == 0, let path = runtimePath {
            installLog += "\nInstalled: \(path)"
        } else {
            installLog += "\nThe installer stopped (exit code \(code))."
        }
        installing = false
    }

    // MARK: - Model download

    func download(_ quant: Quant) {
        guard downloadTask == nil else { return }
        selectedQuant = quant
        downloadTask = Task {
            defer { downloadTask = nil; downloading = nil; downloader = nil }
            do {
                try FileManager.default.createDirectory(at: Self.modelsFolder, withIntermediateDirectories: true)
                var files: [(String, Double)] = []
                if !Self.hasEncoder() { files.append((Self.encoderFile, Self.encoderGB)) }
                if Self.decoderPath(quant) == nil && !FileManager.default.fileExists(atPath: Self.modelsFolder.appendingPathComponent(quant.file).path) {
                    files.append((quant.file, quant.gigabytes))
                }
                for (name, _) in files {
                    try Task.checkCancellation()
                    downloading = name
                    downloadFraction = 0
                    let src = URL(string: "https://huggingface.co/\(Self.repo)/resolve/main/\(name)?download=true")!
                    let dest = Self.modelsFolder.appendingPathComponent(name)
                    let d = FileDownloader()
                    downloader = d
                    try await d.download(src, to: dest) { [weak self] done, total in
                        Task { @MainActor in
                            guard let self else { return }
                            self.downloadFraction = total > 0 ? Double(done) / Double(total) : 0
                            self.downloadDetail = String(format: "%.1f of %.1f GB", Double(done) / 1e9, Double(total) / 1e9)
                        }
                    }
                }
                // An encoder found only in the Hugging Face cache must sit next to the decoder.
                let enc = Self.modelsFolder.appendingPathComponent(Self.encoderFile)
                if !FileManager.default.fileExists(atPath: enc.path),
                   let other = Self.searchFolders.map({ $0.appendingPathComponent(Self.encoderFile) })
                       .first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                    try FileManager.default.createSymbolicLink(at: enc, withDestinationURL: other.resolvingSymlinksInPath())
                }
                status = "Model ready: \(quant.rawValue)."
            } catch is CancellationError {
                status = "Download cancelled."
            } catch {
                status = "Download failed: \(error.localizedDescription)"
            }
        }
    }

    func cancelDownload() {
        downloader?.cancel()
        downloadTask?.cancel()
    }

    /// Deletes downloaded sizes other than the selected one (and the encoder if no decoder is left).
    func deleteModel(_ quant: Quant) {
        let fm = FileManager.default
        try? fm.removeItem(at: Self.modelsFolder.appendingPathComponent(quant.file))
        if !Quant.allCases.contains(where: { fm.fileExists(atPath: Self.modelsFolder.appendingPathComponent($0.file).path) }) {
            try? fm.removeItem(at: Self.modelsFolder.appendingPathComponent(Self.encoderFile))
        }
        status = "Deleted \(quant.rawValue)."
    }

    // MARK: - Server

    var baseURL: URL { URL(string: "http://127.0.0.1:\(Self.port)")! }

    /// Starts `nemo-speech serve` with the selected size and waits until the model is loaded.
    func start(progress: (@Sendable (String) -> Void)? = nil) async throws {
        if await isReadyOnPort() { serverRunning = true; return }
        guard let binary = runtimePath ?? Self.findRuntime() else {
            throw LlamaClient.ClientError.server("NeMo-Speech.cpp is not installed. Install it in Settings › Transcription.")
        }
        guard let decoder = Self.decoderPath(selectedQuant) else {
            throw LlamaClient.ClientError.server("Nemotron 3.5 Transcribe \(selectedQuant.rawValue) is not downloaded yet. Download it in Settings › Transcription.")
        }
        progress?("Loading Nemotron 3.5 Transcribe \(selectedQuant.rawValue)…")
        let logURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Murmur/nemo-speech.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["serve", "--asr-model", decoder.path,
                       "--host", "127.0.0.1", "--port", String(Self.port), "--no-ui",
                       "--read-timeout", "3600", "--write-timeout", "3600", "--max-upload-mb", "1024"]
        p.standardOutput = log
        p.standardError = log
        p.terminationHandler = { ended in
            Task { @MainActor in
                guard NemotronTranscribe.shared.server === ended else { return }   // a newer one runs already
                NemotronTranscribe.shared.serverRunning = false
                NemotronTranscribe.shared.server = nil
            }
        }
        try p.run()
        server = p

        // Loading 20–35 GB from disk takes a while the first time.
        let deadline = Date().addingTimeInterval(15 * 60)
        while Date() < deadline {
            try await Task.sleep(for: .seconds(2))
            if !p.isRunning {
                let tail = (try? String(contentsOf: logURL, encoding: .utf8))?.split(separator: "\n").suffix(4).joined(separator: " ") ?? ""
                throw LlamaClient.ClientError.server("NeMo-Speech.cpp stopped while loading the model. \(tail) (log: \(logURL.path))")
            }
            if await isReadyOnPort() { serverRunning = true; return }
        }
        stop()
        throw LlamaClient.ClientError.server("Nemotron 3.5 Transcribe did not finish loading in 15 minutes (log: \(logURL.path)).")
    }

    func stop() {
        server?.terminate()
        server = nil
        serverRunning = false
    }

    private func isReadyOnPort() async -> Bool {
        var r = URLRequest(url: baseURL.appendingPathComponent("ready"))
        r.timeoutInterval = 3
        guard let (data, resp) = try? await URLSession.shared.data(for: r),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return obj?["ready"] as? Bool ?? true
    }

    // MARK: - Transcription

    /// Sends one WAV (at most an hour) and returns speaker turns with real word times.
    func transcribe(wav: Data, language: String?) async throws -> (segments: [TranscriptSegment], raw: String) {
        let boundary = "murmur-\(UUID().uuidString)"
        var r = URLRequest(url: baseURL.appendingPathComponent("v1/audio/transcriptions"))
        r.httpMethod = "POST"
        r.timeoutInterval = 3 * 3600
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("response_format", "verbose_json")
        field("diarization", "true")
        if let language, !language.isEmpty, language != "auto" { field("language", language) }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"meeting.wav\"\r\nContent-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wav)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        r.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(decoding: data, as: UTF8.self)
        guard status < 400 else {
            let message = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
            throw LlamaClient.ClientError.server(message ?? "NeMo-Speech.cpp returned HTTP \(status).")
        }
        return (Self.segments(fromVerboseJSON: data), text)
    }

    /// Turns `words[]` (word, start, end, speaker) into speaker turns. A new turn starts when the
    /// speaker changes, after a pause of 2 s, or after about 40 s of one speaker.
    nonisolated static func segments(fromVerboseJSON data: Data) -> [TranscriptSegment] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let words = obj["words"] as? [[String: Any]] ?? []
        guard !words.isEmpty else {
            let t = (obj["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let d = obj["duration"] as? Double ?? 0
            return t.isEmpty ? [] : TranscriptParser.parse(t, offset: 0, duration: d)
        }
        var spoken: [SpeakerSmoothing.Word] = []
        for w in words {
            guard let word = (w["word"] as? String)?.trimmingCharacters(in: .whitespaces), !word.isEmpty else { continue }
            let start = number(w["start"]) ?? spoken.last?.end ?? 0
            let end = max(start, number(w["end"]) ?? start)
            let speaker = speakerName(w["speaker"]) ?? spoken.last?.speaker ?? "Speaker 1"
            spoken.append(SpeakerSmoothing.Word(text: word, start: start, end: end, speaker: speaker))
        }
        var out: [TranscriptSegment] = []
        for w in SpeakerSmoothing.smooth(spoken) {
            let (word, start, end, speaker) = (w.text, w.start, w.end, w.speaker)
            if var last = out.last, last.speaker == speaker, start - last.end < 2, end - last.start < 40 {
                last.text += (word.first.map { ",.;:!?)".contains($0) } ?? false) ? word : " " + word
                last.end = end
                out[out.count - 1] = last
            } else {
                out.append(TranscriptSegment(speaker: speaker, start: start, end: end, text: word))
            }
        }
        return out
    }

    nonisolated private static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        return nil
    }

    /// 1 / "1" / "speaker_1" are numbered from 1; "spk:0" from 0.
    nonisolated static func speakerName(_ v: Any?) -> String? {
        if let i = v as? Int { return "Speaker \(i)" }
        guard let s = v as? String, !s.isEmpty else { return nil }
        guard let n = Int(s.filter(\.isNumber)) else { return s }
        return "Speaker \(s.lowercased().contains("spk") ? n + 1 : n)"
    }

    // MARK: - Helpers

    nonisolated private static func run(_ launch: String, _ args: [String],
                                         onOutput: @escaping @Sendable (String) -> Void) async -> (Int32, String) {
        await withCheckedContinuation { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: launch)
            p.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
            p.environment = env
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            let collected = OutputBuffer()
            pipe.fileHandleForReading.readabilityHandler = { h in
                let chunk = String(decoding: h.availableData, as: UTF8.self)
                guard !chunk.isEmpty else { return }
                collected.append(chunk)
                onOutput(chunk)
            }
            p.terminationHandler = { proc in
                pipe.fileHandleForReading.readabilityHandler = nil
                let rest = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                collected.append(rest)
                cont.resume(returning: (proc.terminationStatus, collected.text))
            }
            do { try p.run() } catch { cont.resume(returning: (-1, error.localizedDescription)) }
        }
    }
}

private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""
    func append(_ s: String) { lock.lock(); value += s; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return value }
}

/// Downloads one large file with progress, straight to its destination.
final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var session: URLSession?
    private var continuation: CheckedContinuation<Void, Error>?
    private var destination: URL?
    private var onProgress: (@Sendable (Int64, Int64) -> Void)?

    func download(_ url: URL, to dest: URL, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        destination = dest
        onProgress = progress
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 48 * 3600
        let s = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = s
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                continuation = c
                s.downloadTask(with: url).resume()
            }
        } onCancel: { [weak self] in self?.cancel() }
        s.finishTasksAndInvalidate()
    }

    func cancel() { session?.invalidateAndCancel() }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onProgress?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let destination else { return }
        if let http = downloadTask.response as? HTTPURLResponse, http.statusCode >= 400 {
            finish(LlamaClient.ClientError.server("Hugging Face returned HTTP \(http.statusCode) for \(destination.lastPathComponent)."))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
            finish(nil)
        } catch {
            finish(error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish((error as NSError).code == NSURLErrorCancelled ? CancellationError() : error)
        }
    }

    private func finish(_ error: Error?) {
        guard let c = continuation else { return }
        continuation = nil
        if let error { c.resume(throwing: error) } else { c.resume() }
    }
}

import AppKit
import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class AppState {
    var recordings: [Recording] = []
    var selectedID: UUID?
    var templates: [SummaryTemplate] = []
    var folders: [Folder] = []

    // Library browsing
    enum LibraryFilter: Hashable { case all, unfiled, folder(UUID) }
    enum SortOrder: String, CaseIterable, Identifiable {
        case newest = "Newest first", oldest = "Oldest first", title = "Title", longest = "Longest first"
        var id: String { rawValue }
    }
    var filter: LibraryFilter = .all
    var sortOrder: SortOrder = .newest
    var searchText = ""

    // Live recording
    var activeID: UUID?
    var recordingStart: Date?
    var liveLines: [LiveTranscriber.Line] = []
    var liveVolatile: [String: String] = [:]
    var liveStatus = ""
    /// Names given to voices in the live view ("Speaker 2" -> "Anna").
    var liveNames: [String: String] = [:]
    func liveName(_ speaker: String) -> String { liveNames[speaker] ?? speaker }
    /// 0…1 input loudness for the menu bar meter.
    var liveLevel: Float = 0
    /// Per-recording progress text while transcribing or summarizing.
    var progress: [UUID: String] = [:]
    var alert: String?
    /// Files chosen or dropped in the library, waiting for the upload sheet.
    var pendingImports: [URL] = []

    // Summary model
    var availableModels: [LlamaClient.ModelInfo] = []
    var serverStatus = "Not checked"
    /// Models Murmur loaded itself, so it only unloads those.
    private var modelsLoadedByMurmur: Set<String> = []

    private let store = LibraryStore.shared
    private var mic: MicRecorder?
    private var system: SystemAudioRecorder?
    private var live: LiveTranscriber?
    private var summaryTasks: [UUID: Task<Void, Never>] = [:]
    /// The latest summary run per recording; an older one that is still ending must not touch it.
    private var summaryRuns: [UUID: UUID] = [:]

    // Accurate pass queue
    private(set) var queueRunning = false
    private(set) var queueCurrent: UUID?
    private var queueTask: Task<Void, Never>?

    init() {
        Prefs.migrate()
        recordings = store.loadAll()
        templates = store.loadTemplates()
        folders = store.loadFolders()
        // Anything left mid-way by a crash or quit.
        for i in recordings.indices where [.recording, .transcribing, .summarizing, .refining].contains(recordings[i].status) {
            recordings[i].status = recordings[i].segments.isEmpty ? .failed : .ready
            if recordings[i].segments.isEmpty { recordings[i].errorMessage = "Murmur was closed before this recording finished processing. Use Retranscribe." }
            store.save(recordings[i])
        }
        selectedID = recordings.first?.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            SearchIndex.shared.schedule(self, delay: 8)
        }
    }

    var isRecording: Bool { activeID != nil }

    func recording(_ id: UUID?) -> Recording? {
        guard let id else { return nil }
        return recordings.first { $0.id == id }
    }

    func update(_ id: UUID, save: Bool = true, _ change: (inout Recording) -> Void) {
        guard let i = recordings.firstIndex(where: { $0.id == id }) else { return }
        change(&recordings[i])
        if save {
            store.save(recordings[i])
            if recordings[i].status == .ready { SearchIndex.shared.schedule(self) }
        }
    }

    func template(for rec: Recording) -> SummaryTemplate {
        templates.first { $0.id == rec.templateID }
            ?? templates.first { $0.id == Prefs.defaultTemplateID }
            ?? SummaryTemplate.builtIns[0]
    }

    // MARK: - Recording

    func startRecording() async {
        guard !isRecording else { return }
        guard await MicRecorder.requestPermission() else {
            alert = "Murmur needs microphone access. Allow it in System Settings › Privacy & Security › Microphone, then try again."
            return
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM, HH:mm"
        var rec = Recording(title: "Meeting \(formatter.string(from: Date()))")
        rec.templateID = Prefs.defaultTemplateID
        rec.keepAudio = Prefs.keepAudio
        rec.options = Prefs.defaultOptions
        rec.mode = Prefs.recordingMode
        if rec.mode == .room { rec.title = "Room meeting \(formatter.string(from: Date()))" }
        if case .folder(let f) = filter { rec.folderID = f }
        recordings.insert(rec, at: 0)
        store.save(rec)
        selectedID = rec.id
        activeID = rec.id
        let start = Date()
        recordingStart = start
        liveLines = []
        liveVolatile = [:]
        liveNames = [:]
        liveStatus = SpeechModelsStatus.loadingText

        let live = LiveTranscriber(mode: rec.mode)
        live.onChange = { [weak self, weak live] in
            guard let self, let live else { return }
            self.liveLines = live.lines
            self.liveVolatile = Dictionary(live.volatile.map { (live.currentName(for: $0.key), $0.value) },
                                           uniquingKeysWith: { a, b in a + " " + b })
        }
        self.live = live

        let mic = MicRecorder()
        mic.onBuffer = { [weak live, weak self] b in
            live?.feed(b, from: LiveTranscriber.youLabel)
            let level = Self.level(b)
            Task { @MainActor in self?.liveLevel = max(level, (self?.liveLevel ?? 0) * 0.8) }
        }
        mic.onFirstBuffer = { [weak self] date in
            Task { @MainActor in self?.update(rec.id, save: false) { $0.micOffset = date.timeIntervalSince(start); $0.hasMicAudio = true } }
        }
        do {
            try mic.start(writingTo: store.micURL(rec.id))
            self.mic = mic
        } catch {
            alert = "Could not start the microphone: \(error.localizedDescription)"
            activeID = nil
            update(rec.id) { $0.status = .failed; $0.errorMessage = error.localizedDescription }
            return
        }

        if rec.mode == .call {
            let sys = SystemAudioRecorder()
            sys.onBuffer = { [weak live] b in live?.feed(b, from: LiveTranscriber.othersLabel) }
            sys.onFirstBuffer = { [weak self] date in
                Task { @MainActor in self?.update(rec.id, save: false) { $0.systemOffset = date.timeIntervalSince(start); $0.hasSystemAudio = true } }
            }
            do {
                try sys.start(writingTo: store.systemURL(rec.id))
                system = sys
            } catch {
                liveStatus = "Recording your microphone only. System audio: \(error.localizedDescription)"
            }
        }

        // Warm up the model that will be needed first after the meeting.
        if Prefs.manageModels {
            let first = rec.options.accuratePass && Prefs.accurateEngine == .llamaServer && !Prefs.transcriptionModel.isEmpty
                ? Prefs.transcriptionModel : Prefs.model
            Task {
                guard await self.connectToServer() else { return }
                try? await self.ensureLoaded(first, client: first == Prefs.transcriptionModel ? self.transcriptionClient : self.client, progressFor: nil)
            }
        }

        // The speech model may need downloading the first time; recording runs meanwhile.
        Task {
            do {
                try await live.start(startDate: start)
                if self.liveStatus == SpeechModelsStatus.loadingText { self.liveStatus = "" }
            } catch {
                self.liveStatus = "Live preview unavailable (\(error.localizedDescription)). The transcript is still made when you stop."
            }
        }
    }

    nonisolated static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let ch = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in stride(from: 0, to: n, by: 4) { sum += ch[0][i] * ch[0][i] }
        let rms = (sum / Float(max(1, n / 4))).squareRoot()
        return min(1, max(0, (20 * log10(max(rms, 1e-6)) + 55) / 50))
    }

    func stopRecording() async {
        guard let id = activeID, let start = recordingStart else { return }
        mic?.stop(); mic = nil
        system?.stop(); system = nil
        let liveText = live?.lines ?? []
        let names = liveNames
        await live?.stop()
        live = nil
        activeID = nil
        recordingStart = nil
        liveLevel = 0
        update(id) {
            $0.duration = Date().timeIntervalSince(start)
            $0.status = .transcribing
        }
        await transcribe(id, fallback: liveText, liveNames: names)
    }

    // MARK: - Processing

    /// - andSummarize: write the summary afterwards; nil follows Settings.
    func transcribe(_ id: UUID, fallback: [LiveTranscriber.Line] = [], liveNames: [String: String] = [:], andSummarize: Bool? = nil) async {
        let thenSummarize = andSummarize ?? Prefs.autoSummarize
        guard let rec = recording(id) else { return }
        update(id) { $0.status = .transcribing; $0.errorMessage = nil }
        let fm = FileManager.default
        let progressHandler: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.progress[id] = text }
        }
        do {
            if let imported = rec.importedFileName {
                let url = store.importedURL(id, ext: (imported as NSString).pathExtension)
                let segments = try await FinalTranscriber.transcribeFile(url, engine: rec.options.speakerEngine, progress: progressHandler)
                update(id) { $0.setStandard(segments); $0.status = .ready }
            } else {
                let micURL = store.micURL(id), sysURL = store.systemURL(id)
                let out = try await FinalTranscriber.transcribeRecording(
                    mic: fm.fileExists(atPath: micURL.path) ? micURL : nil, micOffset: rec.micOffset,
                    system: fm.fileExists(atPath: sysURL.path) && rec.hasSystemAudio ? sysURL : nil, systemOffset: rec.systemOffset,
                    engine: rec.options.speakerEngine,
                    progress: progressHandler)
                update(id) {
                    $0.setStandard(out.segments)
                    $0.takeNames(liveNames, from: fallback)
                    $0.micSpeechRanges = out.micSpeech.map { [$0.lowerBound, $0.upperBound] }
                    $0.status = .ready
                }
            }
        } catch {
            let backup = fallback.map { TranscriptSegment(speaker: $0.speaker, start: $0.start, end: $0.start, text: $0.text) }
            update(id) {
                // A failed retranscribe keeps the transcript there was.
                if !backup.isEmpty { $0.segments = backup; $0.speakerNames.merge(liveNames) { a, _ in a } }
                $0.status = $0.segments.isEmpty ? .failed : .ready
                $0.errorMessage = "Transcription failed: \(error.localizedDescription)" + (backup.isEmpty ? "" : " Showing the live preview instead.")
            }
        }
        progress[id] = nil

        guard let done = recording(id), !done.segments.isEmpty else { return }
        if done.options.accuratePass {
            await refine(id, thenSummarize: thenSummarize)
            return
        }
        releaseSpeechModelsIfIdle()
        if thenSummarize { summarize(id) }
        else { deleteAudioIfUnwanted(id) }
    }

    /// The accurate after-meeting pass: built-in Nemotron 3.5 Transcribe or an audio model on llama.cpp.
    /// - keepEngine: leave the audio model loaded for the next recording in the queue.
    func refine(_ id: UUID, thenSummarize: Bool = false, keepEngine: Bool = false) async {
        guard let rec = recording(id) else { return }
        let fm = FileManager.default
        var tracks: [(url: URL, offset: TimeInterval)] = []
        if let imported = rec.importedFileName {
            tracks = [(store.importedURL(id, ext: (imported as NSString).pathExtension), 0)]
        } else {
            let micURL = store.micURL(id), sysURL = store.systemURL(id)
            if fm.fileExists(atPath: micURL.path) { tracks.append((micURL, rec.micOffset)) }
            if fm.fileExists(atPath: sysURL.path), rec.hasSystemAudio { tracks.append((sysURL, rec.systemOffset)) }
        }
        guard !tracks.isEmpty else {
            update(id) { $0.errorMessage = "The audio of this recording was deleted, so the accurate pass can't run." }
            return
        }
        update(id) { $0.status = .refining; $0.errorMessage = nil }
        let progressHandler: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.progress[id] = text }
        }
        let engine = Prefs.accurateEngine
        let model: String? = engine == .nemotron ? nil : (Prefs.transcriptionModel.isEmpty ? nil : Prefs.transcriptionModel)
        if engine == .nemotron {
            // Nemotron needs 20–35 GB: unload the summary model Murmur loaded; it is loaded again for the summary.
            if !Prefs.model.isEmpty { await release(Prefs.model, client: client) }
        } else if Prefs.manageModels, let model {
            _ = await connectToServer()
            do { try await ensureLoaded(model, client: transcriptionClient, progressFor: id) } catch {
                update(id) {
                    $0.status = .ready
                    if !Self.isCancellation(error) { $0.errorMessage = "Could not load \(model): \(error.localizedDescription)" }
                }
                progress[id] = nil
                if thenSummarize { summarize(id) }
                return
            }
        }
        let worker = AccurateTranscriber(client: transcriptionClient, model: model,
                                         maxMinutesPerRequest: Prefs.maxMinutesPerRequest, context: rec.notes,
                                         engine: engine, language: Prefs.liveLanguage)
        let modelName = engine == .nemotron ? "Nemotron 3.5 Transcribe \(NemotronTranscribe.shared.selectedQuant.rawValue)" : (model ?? "audio model")
        do {
            let result = try await worker.transcribe(tracks: tracks, micSpeech: rec.micSpeech,
                                                     reference: rec.segments, progress: progressHandler)
            let segments = result.segments
            update(id) {
                $0.accurateRaw = result.raw
                $0.status = .ready
                if !segments.isEmpty {
                    $0.setAccurate(segments)
                    $0.accurateModel = modelName
                    $0.queuedForAccurate = nil
                } else { $0.errorMessage = "The audio model returned an empty transcript; keeping the standard one." }
            }
        } catch {
            update(id) {
                $0.status = .ready
                if !Self.isCancellation(error) { $0.errorMessage = "Accurate pass failed: \(error.localizedDescription) The standard transcript is kept." }
            }
        }
        progress[id] = nil
        releaseSpeechModelsIfIdle()
        if !keepEngine { await releaseAccurateEngine() }
        if thenSummarize { summarize(id) }
        else { deleteAudioIfUnwanted(id) }
    }

    /// Unloads the audio model unless another accurate pass needs it.
    private func releaseAccurateEngine() async {
        guard !queueRunning, !recordings.contains(where: { $0.status == .refining }) else { return }
        NemotronTranscribe.shared.stop()
        let model = Prefs.transcriptionModel
        if !model.isEmpty, model != Prefs.model { await release(model, client: transcriptionClient) }
    }

    /// Recordings made without "keep audio" lose it once nothing needs it any more.
    private func deleteAudioIfUnwanted(_ id: UUID) {
        guard let r = recording(id), !r.keepAudio, r.importedFileName == nil, r.queuedForAccurate == nil else { return }
        store.deleteAudio(id)
    }

    static func isCancellation(_ error: Error) -> Bool {
        Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    // MARK: - Accurate pass queue

    /// Recordings waiting for an accurate pass, first added first. Kept across restarts.
    var accurateQueue: [Recording] {
        recordings.filter { $0.queuedForAccurate != nil }.sorted { $0.queuedForAccurate! < $1.queuedForAccurate! }
    }

    func setQueued(_ id: UUID, _ queued: Bool) {
        update(id) { $0.queuedForAccurate = queued ? ($0.queuedForAccurate ?? Date()) : nil }
    }

    /// Runs the pass now, or behind the others while the queue is running: two at once don't fit in memory.
    func runAccuratePass(_ id: UUID) {
        if queueRunning { setQueued(id, true) } else { Task { await refine(id) } }
    }

    /// Runs the queued passes one after another. The Mac doesn't fall asleep meanwhile, and the
    /// queue waits while you record.
    func runQueue() {
        guard !queueRunning, !accurateQueue.isEmpty else { return }
        queueRunning = true
        queueTask = Task {
            let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                              reason: "Accurate pass queue")
            var tried: Set<UUID> = []   // one that fails stays queued, but is not repeated in this run
            while !Task.isCancelled {
                let waiting = accurateQueue.filter { !tried.contains($0.id) }
                if waiting.isEmpty { break }
                guard !isRecording, let next = waiting.first(where: { [.ready, .failed].contains($0.status) }) else {
                    try? await Task.sleep(for: .seconds(3))
                    continue
                }
                tried.insert(next.id)
                queueCurrent = next.id
                await refine(next.id, keepEngine: true)
                queueCurrent = nil
            }
            queueRunning = false
            queueTask = nil
            await releaseAccurateEngine()
            ProcessInfo.processInfo.endActivity(awake)
        }
    }

    func stopQueue() { queueTask?.cancel() }

    private func releaseSpeechModelsIfIdle() {
        guard !Prefs.keepSpeechModelLoaded, !isRecording,
              !recordings.contains(where: { $0.status == .transcribing }) else { return }
        Task { await SpeechModels.shared.unload() }
    }

    func summarize(_ id: UUID, template: SummaryTemplate? = nil) {
        guard let rec = recording(id), !rec.activeSegments.isEmpty else { return }
        let tpl = template ?? self.template(for: rec)
        summaryTasks[id]?.cancel()
        update(id) { $0.status = .summarizing; $0.templateID = tpl.id; $0.errorMessage = nil }
        progress[id] = "Writing the summary…"
        let summarizer = Summarizer(client: client, model: Prefs.model.isEmpty ? nil : Prefs.model,
                                    maxCharsPerRequest: Prefs.maxCharsPerRequest)
        let summaryModel = Prefs.model
        let speakers = rec.speakers
        let run = UUID()
        summaryRuns[id] = run
        /// Ends without a new summary: back to the one there was, or what was written so far.
        func end(_ message: String?) {
            guard summaryRuns[id] == run else { return }
            update(id) {
                if !rec.summary.isEmpty { $0.summary = rec.summary; $0.summarySpeakers = rec.summarySpeakers }
                else if $0.summary.hasPrefix("_Reading part") { $0.summary = "" }
                $0.status = .ready
                $0.errorMessage = message
            }
        }
        summaryTasks[id] = Task {
            if Prefs.manageModels, !summaryModel.isEmpty {
                _ = await connectToServer()
                do { try await ensureLoaded(summaryModel, client: client, progressFor: id) } catch {
                    end(Self.isCancellation(error) ? nil : "Could not load \(summaryModel): \(error.localizedDescription)")
                    if summaryRuns[id] == run { progress[id] = nil; summaryTasks[id] = nil }
                    return
                }
                progress[id] = "Writing the summary…"
            }
            do {
                let text = try await summarizer.summarize(recording: rec, speakers: speakers, template: tpl) { [weak self] partial in
                    guard let self, self.summaryRuns[id] == run else { return }
                    self.update(id, save: false) { $0.summary = partial; $0.summarySpeakers = speakers }
                }
                guard summaryRuns[id] == run else { return }
                let marked = SummaryNames.normalize(text, count: speakers.count, transcript: rec.markedTranscript(speakers))
                update(id) { $0.summary = marked; $0.summarySpeakers = speakers; $0.summaryModel = Prefs.model; $0.status = .ready }
            } catch {
                end(Self.isCancellation(error) ? nil : "Summary failed: \(error.localizedDescription)")
            }
            guard summaryRuns[id] == run else { return }
            progress[id] = nil
            summaryTasks[id] = nil
            deleteAudioIfUnwanted(id)
            // Unload once nothing else is waiting for the model.
            if summaryTasks.isEmpty, !isRecording,
               !recordings.contains(where: { [.transcribing, .refining].contains($0.status) }) {
                await release(summaryModel, client: client)
            }
        }
    }

    func cancelSummary(_ id: UUID) { summaryTasks[id]?.cancel() }

    /// Choices made when uploading audio files to the library.
    struct ImportOptions {
        var title: String?
        var folderID: UUID?
        var templateID: UUID = Prefs.defaultTemplateID
        var processing: ProcessingOptions = Prefs.defaultOptions
        var summarize: Bool = true
    }

    /// Uploads an audio or video file into the library, then transcribes and summarizes it
    /// like a recording: speakers separated by voice, optional accurate pass, chosen template.
    func importAudio(_ url: URL, options: ImportOptions? = nil) {
        var opts = options ?? ImportOptions()
        if options == nil, case .folder(let f) = filter { opts.folderID = f }
        let name = opts.title?.trimmingCharacters(in: .whitespaces)
        var rec = Recording(title: name?.isEmpty == false ? name! : url.deletingPathExtension().lastPathComponent)
        rec.importedFileName = url.lastPathComponent
        rec.templateID = opts.templateID
        rec.options = opts.processing
        rec.folderID = opts.folderID
        rec.mode = .room
        rec.status = .transcribing
        let dest = store.importedURL(rec.id, ext: url.pathExtension.isEmpty ? "audio" : url.pathExtension)
        do {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            alert = "Could not import \(url.lastPathComponent): \(error.localizedDescription)"
            return
        }
        if let file = try? AVAudioFile(forReading: dest) {
            rec.duration = Double(file.length) / file.fileFormat.sampleRate
        }
        recordings.insert(rec, at: 0)
        store.save(rec)
        selectedID = rec.id
        let id = rec.id
        let readable = rec.duration > 0
        Task {
            // Video and formats Core Audio can't read directly: take the sound track out first.
            if !readable {
                progress[id] = "Reading the audio…"
                do {
                    let m4a = store.importedURL(id, ext: "m4a")
                    let duration = try await Self.extractAudio(from: dest, to: m4a)
                    try? FileManager.default.removeItem(at: dest)
                    update(id) {
                        $0.importedFileName = ($0.importedFileName.map { ($0 as NSString).deletingPathExtension } ?? "imported") + ".m4a"
                        $0.duration = duration
                    }
                } catch {
                    progress[id] = nil
                    update(id) { $0.status = .failed; $0.errorMessage = "Murmur could not read audio from this file: \(error.localizedDescription)" }
                    return
                }
            }
            await transcribe(id, andSummarize: opts.summarize)
        }
    }

    /// Writes the sound of an audio or video file to an .m4a and returns its length in seconds.
    private static func extractAudio(from source: URL, to target: URL) async throws -> TimeInterval {
        let asset = AVURLAsset(url: source)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else {
            throw RecorderError.message("The file has no sound track.")
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw RecorderError.message("This file type is not supported.")
        }
        try? FileManager.default.removeItem(at: target)
        session.outputURL = target
        session.outputFileType = .m4a
        await session.export()
        if let error = session.error { throw error }
        guard session.status == .completed else { throw RecorderError.message("Converting the audio did not finish.") }
        return try await asset.load(.duration).seconds
    }

    // MARK: - Library actions

    func delete(_ id: UUID) {
        summaryTasks[id]?.cancel()
        store.delete(id)
        recordings.removeAll { $0.id == id }
        if selectedID == id { selectedID = recordings.first?.id }
    }

    func deleteAudio(_ id: UUID) {
        store.deleteAudio(id)
        update(id) { $0.keepAudio = false; $0.hasMicAudio = false; $0.hasSystemAudio = false }
    }

    func hasAudio(_ id: UUID) -> Bool { !store.audioFiles(id).isEmpty }

    /// Names a voice in every version of the transcript and in the summary.
    func renameSpeaker(_ id: UUID, label: String, to name: String) {
        update(id) { $0.rename(label, to: name) }
    }

    func revealInFinder(_ id: UUID) {
        NSWorkspace.shared.activateFileViewerSelecting([store.folder(for: id)])
    }

    // MARK: - Folders and browsing

    var visibleRecordings: [Recording] {
        var list = recordings
        switch filter {
        case .all: break
        case .unfiled: list = list.filter { $0.folderID == nil }
        case .folder(let f): list = list.filter { $0.folderID == f }
        }
        let q = searchText.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty {
            list = list.filter { r in
                r.title.localizedCaseInsensitiveContains(q) || r.summaryText.localizedCaseInsensitiveContains(q)
                    || r.notes.localizedCaseInsensitiveContains(q)
                    || r.activeSegments.contains { $0.text.localizedCaseInsensitiveContains(q) }
            }
        }
        switch sortOrder {
        case .newest: list.sort { $0.createdAt > $1.createdAt }
        case .oldest: list.sort { $0.createdAt < $1.createdAt }
        case .title: list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .longest: list.sort { $0.duration > $1.duration }
        }
        return list
    }

    func count(in folder: UUID?) -> Int { recordings.filter { $0.folderID == folder }.count }

    @discardableResult
    func createFolder(named name: String = "New folder") -> Folder {
        let f = Folder(name: name)
        folders.append(f)
        store.saveFolders(folders)
        return f
    }

    func renameFolder(_ id: UUID, to name: String) {
        guard let i = folders.firstIndex(where: { $0.id == id }), !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        folders[i].name = name
        store.saveFolders(folders)
    }

    /// Deleting a folder keeps its recordings; they become unfiled.
    func deleteFolder(_ id: UUID) {
        folders.removeAll { $0.id == id }
        store.saveFolders(folders)
        for r in recordings where r.folderID == id { update(r.id) { $0.folderID = nil } }
        if filter == .folder(id) { filter = .all }
    }

    func move(_ ids: [UUID], to folder: UUID?) {
        for id in ids { update(id) { $0.folderID = folder } }
    }

    func setOptions(_ id: UUID, _ change: (inout ProcessingOptions) -> Void) {
        update(id) { change(&$0.options) }
    }

    // MARK: - Templates

    func saveTemplate(_ t: SummaryTemplate) {
        if let i = templates.firstIndex(where: { $0.id == t.id }) { templates[i] = t } else { templates.append(t) }
        store.saveTemplates(templates)
    }

    func deleteTemplate(_ t: SummaryTemplate) {
        guard !t.isBuiltIn else { return }
        templates.removeAll { $0.id == t.id }
        store.saveTemplates(templates)
    }

    func resetTemplate(_ t: SummaryTemplate) {
        guard let original = SummaryTemplate.builtIns.first(where: { $0.id == t.id }) else { return }
        saveTemplate(original)
    }

    // MARK: - llama.cpp server

    var client: LlamaClient {
        LlamaClient(baseURL: URL(string: Prefs.serverURL) ?? URL(string: "http://127.0.0.1:8080")!,
                    apiKey: Prefs.apiKey)
    }

    var embeddingClient: LlamaClient {
        let custom = Prefs.embeddingServerURL.trimmingCharacters(in: .whitespaces)
        guard !custom.isEmpty, let url = URL(string: custom) else { return client }
        return LlamaClient(baseURL: url, apiKey: Prefs.apiKey)
    }

    /// Checks the embedding model by embedding one sentence.
    func testEmbeddingModel() async -> String {
        let model = Prefs.embeddingModel
        guard !model.isEmpty else { return "Choose an embedding model first." }
        _ = await connectToServer()
        do {
            try await ensureLoaded(model, client: embeddingClient, progressFor: nil)
            let v = try await embeddingClient.embed(["Murmur test sentence"], model: model)
            return "Works: \(v.first?.count ?? 0) numbers per passage."
        } catch {
            return error.localizedDescription
        }
    }

    var transcriptionClient: LlamaClient {
        let custom = Prefs.transcriptionServerURL.trimmingCharacters(in: .whitespaces)
        guard !custom.isEmpty, let url = URL(string: custom) else { return client }
        return LlamaClient(baseURL: url, apiKey: Prefs.apiKey)
    }

    /// Checks that the audio model answers, with one second of silence.
    func testTranscriptionModel() async -> String {
        if Prefs.accurateEngine == .nemotron {
            let engine = NemotronTranscribe.shared
            do {
                try await engine.start()
                let wav = AccurateTranscriber.wavData([Float](repeating: 0, count: AccurateTranscriber.sampleRate))
                _ = try await engine.transcribe(wav: wav, language: Prefs.liveLanguage)
                if !recordings.contains(where: { $0.status == .refining }) { engine.stop() }
                return "OK: Nemotron 3.5 Transcribe \(engine.selectedQuant.rawValue) loaded and accepted audio."
            } catch {
                if !recordings.contains(where: { $0.status == .refining }) { engine.stop() }
                return error.localizedDescription
            }
        }
        let model = Prefs.transcriptionModel.isEmpty ? nil : Prefs.transcriptionModel
        let wav = AccurateTranscriber.wavData([Float](repeating: 0, count: AccurateTranscriber.sampleRate))
        do {
            _ = try await transcriptionClient.transcribe(wav: wav, model: model, prompt: "Transcribe audio to text")
            return "OK: \(model ?? "the server's model") accepted audio."
        } catch {
            return error.localizedDescription
        }
    }

    /// Finds the llama.cpp server: the saved address, the running `llama service`, the usual
    /// ports, and, if "manage models" is on, starts the service. Saves the address that works.
    @discardableResult
    func connectToServer() async -> Bool {
        var candidates = [Prefs.serverURL]
        if let svc = LlamaService.runningServiceURL()?.absoluteString { candidates.append(svc) }
        candidates += LlamaService.defaultURLs
        for c in NSOrderedSet(array: candidates).array as! [String] {
            guard let url = URL(string: c) else { continue }
            if let models = try? await LlamaClient(baseURL: url, apiKey: Prefs.apiKey).listModels() {
                Prefs.serverURL = c
                availableModels = models
                return true
            }
        }
        guard Prefs.manageModels, FileManager.default.isExecutableFile(atPath: Prefs.llamaBinary) else { return false }
        serverStatus = "Starting llama.cpp…"
        if let url = try? await LlamaService.start(binary: Prefs.llamaBinary) { Prefs.serverURL = url.absoluteString }
        else if let svc = LlamaService.runningServiceURL() { Prefs.serverURL = svc.absoluteString }
        for _ in 0..<10 {
            if let models = try? await client.listModels() { availableModels = models; return true }
            try? await Task.sleep(for: .seconds(1))
        }
        return false
    }

    /// Loads a model on the router and waits until it is ready.
    func ensureLoaded(_ model: String, client: LlamaClient, progressFor id: UUID?) async throws {
        guard !model.isEmpty else { return }
        let current = try? await client.listModels()
        if current?.first(where: { $0.id == model })?.status == "loaded" { return }
        if let id { progress[id] = "Loading \(model)…" }
        guard try await client.loadModel(model) else { return }   // single-model server: nothing to load
        modelsLoadedByMurmur.insert(model)
        let deadline = Date().addingTimeInterval(20 * 60)
        while Date() < deadline {
            try await Task.sleep(for: .seconds(2))
            let info = (try? await client.listModels())?.first { $0.id == model }
            if info?.status == "loaded" { break }
            if info?.status == "unloaded", info?.failed == true {
                throw LlamaClient.ClientError.server("llama.cpp could not load \(model). See ~/.config/llama.cpp/service.log.")
            }
        }
        await refreshModels()
    }

    /// Unloads a model if Murmur loaded it.
    func release(_ model: String, client: LlamaClient) async {
        guard Prefs.manageModels, modelsLoadedByMurmur.contains(model) else { return }
        _ = try? await client.unloadModel(model)
        modelsLoadedByMurmur.remove(model)
        await refreshModels()
    }

    func refreshModels() async {
        serverStatus = "Checking…"
        _ = await connectToServer()
        do {
            availableModels = try await client.listModels()
            serverStatus = availableModels.isEmpty ? "Connected to \(Prefs.serverURL), but it lists no models"
                : "Connected to \(Prefs.serverURL) · \(availableModels.count) model(s)"
            if Prefs.model.isEmpty || !availableModels.contains(where: { $0.id == Prefs.model }),
               let first = availableModels.first {
                Prefs.model = first.id
            }
        } catch {
            availableModels = []
            serverStatus = error.localizedDescription
        }
    }

    func startLlamaService() async {
        let binary = Prefs.llamaBinary
        guard FileManager.default.isExecutableFile(atPath: binary) else {
            serverStatus = "llama.cpp was not found at \(binary.isEmpty ? "the usual places" : binary). Set its path below."
            return
        }
        serverStatus = "Starting llama.cpp…"
        do {
            if let url = try await LlamaService.start(binary: binary) {
                Prefs.serverURL = url.absoluteString
            }
            try? await Task.sleep(for: .seconds(1))
            await refreshModels()
        } catch {
            serverStatus = "Could not start llama.cpp: \(error.localizedDescription)"
        }
    }
}

enum SpeechModelsStatus {
    static let loadingText = "Loading the speech model (the first time it downloads from Hugging Face)…"
}

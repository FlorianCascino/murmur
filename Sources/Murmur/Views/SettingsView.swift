import SwiftUI
import FluidAudio

struct SettingsView: View {
    var body: some View {
        TabView {
            ModelSettings().tabItem { Label("Summary model", systemImage: "cpu") }
            TranscriptionSettings().tabItem { Label("Transcription", systemImage: "waveform.badge.magnifyingglass") }
            TemplateSettings().tabItem { Label("Templates", systemImage: "doc.text") }
            RecordingSettings().tabItem { Label("Recording", systemImage: "mic") }
            SearchSettings().tabItem { Label("Search", systemImage: "text.magnifyingglass") }
            UpdateSettings().tabItem { Label("Updates", systemImage: "arrow.down.app") }
        }
        .frame(width: 660, height: 520)
    }
}

struct ModelSettings: View {
    @Environment(AppState.self) private var state
    @State private var serverURL = Prefs.serverURL
    @State private var apiKey = Prefs.apiKey
    @State private var model = Prefs.model
    @State private var binary = Prefs.llamaBinary
    @State private var maxChars = Prefs.maxCharsPerRequest
    @State private var autoSummarize = Prefs.autoSummarize
    @State private var manage = Prefs.manageModels

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    Text(state.serverStatus).foregroundStyle(.secondary).textSelection(.enabled)
                }
                TextField("Server address", text: $serverURL)
                    .onSubmit { Prefs.serverURL = serverURL; Task { await state.refreshModels() } }
                SecureField("API key (only if your server needs one)", text: $apiKey)
                    .onChange(of: apiKey) { Prefs.apiKey = apiKey }
                HStack {
                    Button("Connect") { Prefs.serverURL = serverURL; Task { await state.refreshModels() } }
                    Button("Start llama.cpp service") {
                        Prefs.llamaBinary = binary
                        Task {
                            await state.startLlamaService()
                            serverURL = Prefs.serverURL
                            model = Prefs.model
                        }
                    }
                    .disabled(binary.isEmpty)
                }
            } header: {
                Text("llama.cpp server")
            } footer: {
                Text("Murmur sends transcripts to the llama.cpp server on this Mac (OpenAI-compatible API). Nothing leaves your machine as long as the address is local.")
            }

            Section("Model") {
                if state.availableModels.isEmpty {
                    TextField("Model name (as the server knows it)", text: $model)
                        .onSubmit { Prefs.model = model }
                } else {
                    Picker("Model", selection: $model) {
                        ForEach(state.availableModels) { m in
                            Text(ModelLabel.text(m)).tag(m.id)
                        }
                    }
                    .onChange(of: model) { Prefs.model = model }
                }
                Stepper(value: $maxChars, in: 8_000...400_000, step: 8_000) {
                    LabeledContent("Transcript per request", value: "\(maxChars / 1000)k characters (≈ \(maxChars / 4000)k tokens)")
                }
                .onChange(of: maxChars) { Prefs.maxCharsPerRequest = maxChars }
                Text("Longer recordings are summarized in parts first. Keep this below your model's context size.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Summarize automatically after each recording", isOn: $autoSummarize)
                    .onChange(of: autoSummarize) { Prefs.autoSummarize = autoSummarize }
                Toggle("Load models automatically and unload them when done", isOn: $manage)
                    .onChange(of: manage) { Prefs.manageModels = manage }
                Text("When a recording starts, Murmur starts the llama.cpp service if needed and loads the model it will need first. After the summary it unloads the models it loaded, so the memory is free again. Models you loaded yourself stay loaded.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("llama.cpp program") {
                TextField("Path to the llama command", text: $binary)
                    .onSubmit { Prefs.llamaBinary = binary }
                Text("Used by “Start llama.cpp service” (runs `llama service start`). Found automatically in ~/.llama-app or Homebrew.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { model = Prefs.model }
        .onChange(of: state.availableModels) { model = Prefs.model }
    }
}

struct TemplateSettings: View {
    @Environment(AppState.self) private var state
    @State private var selection: UUID?
    @State private var draft: SummaryTemplate?
    @State private var defaultID = Prefs.defaultTemplateID

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    ForEach(state.templates) { t in
                        HStack {
                            Text(t.name)
                            if t.id == defaultID { Text("default").font(.caption).foregroundStyle(.secondary) }
                        }
                        .tag(t.id)
                    }
                }
                HStack {
                    Button {
                        let t = SummaryTemplate(id: UUID(), name: "New template", instructions: "Write notes with these sections:\n## …")
                        state.saveTemplate(t)
                        selection = t.id
                    } label: { Image(systemName: "plus") }
                    Button {
                        if let d = draft { state.deleteTemplate(d); selection = nil }
                    } label: { Image(systemName: "minus") }
                        .disabled(draft?.isBuiltIn ?? true)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(6)
            }
            .frame(minWidth: 170, maxWidth: 200)

            if let binding = Binding($draft) {
                Form {
                    TextField("Name", text: binding.name)
                    Text("Instructions for the model").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: binding.instructions).font(.body.monospaced()).frame(minHeight: 240)
                    HStack {
                        Button("Save") { state.saveTemplate(binding.wrappedValue) }.keyboardShortcut(.defaultAction)
                        if binding.wrappedValue.isBuiltIn {
                            Button("Reset to original") {
                                state.resetTemplate(binding.wrappedValue)
                                draft = state.templates.first { $0.id == binding.wrappedValue.id }
                            }
                        }
                        Spacer()
                        Button("Use for new recordings") {
                            Prefs.defaultTemplateID = binding.wrappedValue.id
                            defaultID = binding.wrappedValue.id
                        }
                        .disabled(defaultID == binding.wrappedValue.id)
                    }
                }
                .padding()
            } else {
                Text("Choose a template to edit it.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: selection) { draft = state.templates.first { $0.id == selection } }
    }
}

struct RecordingSettings: View {
    @State private var mode = Prefs.recordingMode
    @State private var keepAudio = Prefs.keepAudio
    @State private var keepLoaded = Prefs.keepSpeechModelLoaded
    @State private var openAtLaunch = Prefs.openLibraryAtLaunch
    @State private var liveEngine = Prefs.liveEngine
    @State private var liveLanguage = Prefs.liveLanguage
    @State private var separate = Prefs.liveSpeakerSeparation
    @State private var diarizer = Prefs.liveDiarizer

    var body: some View {
        Form {
            Picker("Recording mode", selection: $mode) {
                ForEach(RecordingMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: mode) { Prefs.recordingMode = mode }
            Text(mode == .call
                 ? "Call: your microphone is You; the Mac's audio (Teams, Zoom…) is recorded as the other participants and split by voice."
                 : "In the room: everyone speaks into this Mac's microphone and the voices are told apart. Call audio is not recorded.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Keep audio files after transcribing", isOn: $keepAudio)
                .onChange(of: keepAudio) { Prefs.keepAudio = keepAudio }
            Text("Off: audio is deleted once the transcript and summary are ready. Transcripts and summaries are always kept.")
                .font(.caption).foregroundStyle(.secondary)
            Section("Live transcript") {
                Picker("Speech model", selection: $liveEngine) {
                    ForEach(LiveSpeechEngine.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: liveEngine) { Prefs.liveEngine = liveEngine }
                if liveEngine == .nemotron {
                    Picker("Language", selection: $liveLanguage) {
                        Text("Detect automatically").tag("auto")
                        ForEach(NemotronUnifiedLanguage.allCases.filter { $0 != .auto }, id: \.rawValue) { lang in
                            Text(Locale.current.localizedString(forLanguageCode: lang.rawValue) ?? lang.rawValue).tag(lang.rawValue)
                        }
                    }
                    .onChange(of: liveLanguage) { Prefs.liveLanguage = liveLanguage }
                }
                Toggle("Tell voices apart while recording", isOn: $separate)
                    .onChange(of: separate) { Prefs.liveSpeakerSeparation = separate }
                if separate {
                    Picker("Speaker model", selection: $diarizer) {
                        ForEach(LiveDiarizerEngine.allCases) { Text($0.title).tag($0) }
                    }
                    .onChange(of: diarizer) { Prefs.liveDiarizer = diarizer }
                }
                Text("These models run on the Neural Engine and download from Hugging Face the first time (a few hundred MB). They load when you press Record. The saved transcript is made again after the meeting with Parakeet and the speaker engine of the recording.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Keep the speech model loaded between recordings (starts faster, uses memory)", isOn: $keepLoaded)
                    .onChange(of: keepLoaded) { Prefs.keepSpeechModelLoaded = keepLoaded }
            }
            Section("App") {
                Toggle("Open the library window when Murmur starts", isOn: $openAtLaunch)
                    .onChange(of: openAtLaunch) { Prefs.openLibraryAtLaunch = openAtLaunch }
                Text("Murmur lives in the menu bar; the library opens from there.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Storage") {
                Button("Open data folder") { NSWorkspace.shared.open(LibraryStore.shared.root) }
            }
        }
        .formStyle(.grouped)
    }
}

/// The optional accurate pass: built-in Nemotron 3.5 Transcribe, or an audio model on llama.cpp.
struct TranscriptionSettings: View {
    @Environment(AppState.self) private var state
    @State private var model = Prefs.transcriptionModel
    @State private var serverURL = Prefs.transcriptionServerURL
    @State private var maxMinutes = Prefs.maxMinutesPerRequest
    @State private var accurate = Prefs.defaultAccuratePass
    @State private var engine = Prefs.defaultSpeakerEngine
    @State private var accurateEngine = Prefs.accurateEngine
    @State private var testResult = ""
    @State private var testing = false

    var body: some View {
        Form {
            Section {
                Toggle("Run the accurate pass on new recordings", isOn: $accurate)
                    .onChange(of: accurate) { Prefs.defaultAccuratePass = accurate }
                Picker("Speaker separation (standard pass)", selection: $engine) {
                    ForEach(SpeakerEngine.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: engine) { Prefs.defaultSpeakerEngine = engine }
            } header: {
                Text("Defaults for new recordings")
            } footer: {
                Text("Each recording can change these under Processing in the library.")
            }

            Section {
                Picker("Accurate pass runs on", selection: $accurateEngine) {
                    ForEach(AccurateEngine.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: accurateEngine) { Prefs.accurateEngine = accurateEngine; testResult = "" }
            } header: {
                Text("Accurate pass")
            } footer: {
                Text("After the meeting, Murmur can transcribe the whole recording again with a large audio model: better words, and speakers with exact times. The standard transcript stays available.")
            }

            if accurateEngine == .nemotron {
                NemotronSettings(testResult: $testResult, testing: $testing)
            } else {
                llamaSection
            }
        }
        .formStyle(.grouped)
        .onChange(of: state.availableModels) { model = Prefs.transcriptionModel }
    }

    private var llamaSection: some View {
        Section {
            if state.availableModels.isEmpty {
                TextField("Audio model name (as the server knows it)", text: $model)
                    .onSubmit { Prefs.transcriptionModel = model }
            } else {
                Picker("Audio model", selection: $model) {
                    Text("Choose…").tag("")
                    ForEach(state.availableModels.filter(\.acceptsAudio) + state.availableModels.filter { !$0.acceptsAudio }) { m in
                        Text(ModelLabel.text(m, markAudio: true)).tag(m.id)
                    }
                    if !model.isEmpty && !state.availableModels.contains(where: { $0.id == model }) {
                        Text(model).tag(model)
                    }
                }
                .onChange(of: model) { Prefs.transcriptionModel = model }
            }
            TextField("Server address (empty = same as Summary model)", text: $serverURL)
                .onSubmit { Prefs.transcriptionServerURL = serverURL }
            Stepper(value: $maxMinutes, in: 5...60, step: 5) {
                LabeledContent("Audio per request", value: "\(maxMinutes) min")
            }
            .onChange(of: maxMinutes) { Prefs.maxMinutesPerRequest = maxMinutes }
            HStack {
                Button(testing ? "Testing…" : "Test connection") {
                    Prefs.transcriptionModel = model
                    Prefs.transcriptionServerURL = serverURL
                    testing = true
                    Task { testResult = await state.testTranscriptionModel(); testing = false }
                }
                .disabled(testing)
                Button("Refresh model list") { Task { await state.refreshModels() } }
            }
            if !testResult.isEmpty {
                Text(testResult).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        } header: {
            Text("Audio model on the llama.cpp server")
        } footer: {
            Text("""
            For audio models that llama.cpp itself can run, such as Qwen3-ASR or VibeVoice-ASR: load the model with its audio projector (mmproj) on your llama.cpp server. Murmur sends the audio to /v1/audio/transcriptions and asks for a transcript with speakers. Longer meetings are sent in parts; speaker numbers can restart between parts. Nemotron 3.5 Transcribe does not run in llama.cpp: choose the built-in option above for it.
            """)
        }
    }
}

/// Install, download and test the built-in Nemotron 3.5 Transcribe.
struct NemotronSettings: View {
    @Environment(AppState.self) private var state
    @State private var nemo = NemotronTranscribe.shared
    @State private var quant = NemotronTranscribe.shared.selectedQuant
    @State private var refresh = 0
    @Binding var testResult: String
    @Binding var testing: Bool

    var body: some View {
        let _ = refresh
        let downloaded = NemotronTranscribe.decoderPath(quant) != nil
        Section {
            LabeledContent("Runtime (NVIDIA NeMo-Speech.cpp)") {
                if let path = nemo.runtimePath {
                    Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green).help(path)
                } else {
                    Button(nemo.installing ? "Installing…" : "Install") { Task { await nemo.installRuntime() } }
                        .disabled(nemo.installing)
                }
            }
            if nemo.installing || (nemo.runtimePath == nil && !nemo.installLog.isEmpty) {
                ScrollView {
                    Text(nemo.installLog).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 90)
            }

            Picker("Model size", selection: $quant) {
                ForEach(NemotronTranscribe.Quant.allCases) { q in
                    Text(q.title + (q == .recommended ? "  (fits this Mac)" : "")
                         + (NemotronTranscribe.decoderPath(q) != nil ? "  ✓" : "")).tag(q)
                }
            }
            .onChange(of: quant) { nemo.selectedQuant = quant; nemo.stop() }

            if let file = nemo.downloading {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: nemo.downloadFraction)
                    HStack {
                        Text("\(file) · \(nemo.downloadDetail)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Cancel") { nemo.cancelDownload() }
                    }
                }
            } else if downloaded {
                LabeledContent("Model files") {
                    HStack {
                        Label("Downloaded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Button("Show in Finder") {
                            if let url = NemotronTranscribe.decoderPath(quant) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        }
                    }
                }
            } else {
                LabeledContent("Model files") {
                    Button(String(format: "Download (%.1f GB)", quant.gigabytes + (NemotronTranscribe.hasEncoder() ? 0 : NemotronTranscribe.encoderGB))) {
                        nemo.download(quant)
                    }
                }
            }
            let others = NemotronTranscribe.installedQuants.filter { $0 != quant }
            if !others.isEmpty, nemo.downloading == nil {
                LabeledContent("Other sizes on disk") {
                    HStack {
                        ForEach(others) { q in
                            Button("Delete \(q.rawValue)") { nemo.deleteModel(q); refresh += 1 }
                        }
                    }
                }
            }
            if !nemo.status.isEmpty {
                Text(nemo.status).font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Button(testing ? "Loading and testing…" : "Test") {
                    testing = true
                    Task { testResult = await state.testTranscriptionModel(); testing = false; refresh += 1 }
                }
                .disabled(testing || !nemo.isReady || nemo.downloading != nil)
                if nemo.serverRunning {
                    Button("Unload") { nemo.stop() }
                    Text("Loaded").font(.caption).foregroundStyle(.secondary)
                }
            }
            if !testResult.isEmpty {
                Text(testResult).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        } header: {
            Text("Nemotron 3.5 Transcribe")
        } footer: {
            Text("""
            NVIDIA's 30B speech model (\(NemotronTranscribe.repo)). It consists of two files: the speech encoder (1.7 GB) and the decoder in the size you pick; both go to ~/Library/Application Support/Murmur/Models. llama.cpp can't run the encoder, so Murmur runs it with NVIDIA's NeMo-Speech.cpp on port \(NemotronTranscribe.port). Murmur starts it only for the accurate pass and unloads it afterwards; your summary model is unloaded meanwhile to free memory. Up to 8 speakers, with word times. Language: as set under Recording › Live transcript (Detect automatically lets the model choose).
            """)
        }
        .onChange(of: nemo.downloading) { refresh += 1 }
    }
}

enum ModelLabel {
    static func text(_ m: LlamaClient.ModelInfo, markAudio: Bool = false) -> String {
        var t = m.id
        if markAudio && m.acceptsAudio { t += "  🎙" }
        if let s = m.status { t += "  (\(s))" }
        return t
    }

    /// "ggml-org/LFM3-Omni-2B-GGUF:Q8_0" -> "LFM3-Omni-2B Q8_0": short enough for the menu bar panel.
    static func short(_ id: String) -> String {
        var name = id.split(separator: "/").last.map(String.init) ?? id
        var quant = ""
        if let colon = name.lastIndex(of: ":") {
            quant = String(name[name.index(after: colon)...])
            name = String(name[..<colon])
        }
        for suffix in ["-GGUF", "-gguf", ".gguf"] where name.hasSuffix(suffix) { name.removeLast(suffix.count) }
        return quant.isEmpty ? name : "\(name) \(quant)"
    }
}

/// New builds: where they come from, where Murmur lives, and cleaning up old copies.
struct UpdateSettings: View {
    @Environment(AppState.self) private var state
    @State private var updater = Updater.shared
    @State private var folder = Prefs.updatesFolder
    @State private var installPath = Prefs.installPath

    var body: some View {
        Form {
            Section {
                LabeledContent("This copy", value: "Build \(Updater.currentBuild)")
                LabeledContent("Running from", value: updater.runningURL.path)
                if let a = updater.available {
                    HStack {
                        Text("Build \(a.build) is ready")
                        Spacer()
                        Button("Install and restart") { updater.install() }
                            .buttonStyle(.borderedProminent)
                            .disabled(updater.isInstalling || state.isRecording)
                    }
                } else if updater.isOutsideInstallLocation {
                    HStack {
                        Text("Murmur is not in its install location yet")
                        Spacer()
                        Button("Move there and restart") { updater.install() }
                            .disabled(updater.isInstalling || state.isRecording)
                    }
                }
                HStack {
                    Text(updater.status).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check now") { updater.check() }
                }
            } footer: {
                Text("Installing replaces the app at the install location, then deletes the zip and older copies of Murmur. Your recordings, templates and settings are kept.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Locations") {
                TextField("Updates folder", text: $folder)
                    .onSubmit { Prefs.updatesFolder = folder; updater.check() }
                TextField("Install location", text: $installPath)
                    .onSubmit { Prefs.installPath = installPath; updater.check() }
            }
            Section("Old copies") {
                if updater.oldCopies.isEmpty {
                    Text("None found.").foregroundStyle(.secondary)
                } else {
                    ForEach(updater.oldCopies, id: \.self) { Text($0.path).font(.callout).lineLimit(1).truncationMode(.middle) }
                    Button("Remove old copies") { updater.removeOldCopies() }
                        .disabled(updater.oldCopies.allSatisfy { $0 == updater.runningURL || $0 == updater.runningURL.deletingLastPathComponent().standardizedFileURL })
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { updater.check() }
    }
}

/// Search across meetings: an embedding model on llama.cpp for search by meaning.
struct SearchSettings: View {
    @Environment(AppState.self) private var state
    @State private var index = SearchIndex.shared
    @State private var model = Prefs.embeddingModel
    @State private var serverURL = Prefs.embeddingServerURL
    @State private var testResult = ""
    @State private var testing = false

    var body: some View {
        Form {
            Section {
                Picker("Embedding model", selection: $model) {
                    Text("None (search by words only)").tag("")
                    ForEach(state.availableModels) { m in Text(ModelLabel.text(m)).tag(m.id) }
                    if !model.isEmpty, !state.availableModels.contains(where: { $0.id == model }) { Text(model).tag(model) }
                }
                .onChange(of: model) { Prefs.embeddingModel = model; testResult = ""; index.schedule(state, delay: 1) }
                TextField("Server (empty = the summary server)", text: $serverURL)
                    .onSubmit { Prefs.embeddingServerURL = serverURL }
                HStack {
                    Button(testing ? "Testing…" : "Test") {
                        Prefs.embeddingServerURL = serverURL
                        testing = true
                        Task { testResult = await state.testEmbeddingModel(); testing = false }
                    }
                    .disabled(testing || model.isEmpty)
                    Text(testResult).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            } header: {
                Text("Search by meaning")
            } footer: {
                Text("Recommended: Qwen3-Embedding-0.6B (GGUF, about 640 MB, multilingual). llama.cpp must run it with --embedding, for example as its own server: llama-server -hf Qwen/Qwen3-Embedding-0.6B-GGUF --embedding --pooling last --port 9932, then enter http://127.0.0.1:9932 above.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Index") {
                LabeledContent("Status", value: index.status.isEmpty ? "Not built yet" : index.status)
                HStack {
                    Button("Update now") { Task { await index.update(state) } }.disabled(index.isIndexing)
                    Button("Rebuild from scratch") { Task { await index.rebuild(state) } }.disabled(index.isIndexing)
                    if index.isIndexing { ProgressView().controlSize(.small) }
                }
                Text("Meetings are added once their transcript is ready, and updated when you edit a summary or rename a speaker. Everything stays on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { if state.availableModels.isEmpty { await state.refreshModels() } }
    }
}

import SwiftUI

struct RecordingDetailView: View {
    @Environment(AppState.self) private var state
    let recordingID: UUID

    var body: some View {
        if let rec = state.recording(recordingID) {
            VStack(spacing: 0) {
                header(rec)
                HSplitView {
                    TranscriptPane(rec: rec).frame(minWidth: 320)
                    SummaryPane(rec: rec)
                        .glassSurface(22)
                        .padding(12)
                        .frame(minWidth: 340)
                }
            }
            .tint(Theme.accent)
        }
    }

    private func header(_ rec: Recording) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Title", text: Binding(get: { rec.title }, set: { v in state.update(rec.id) { $0.title = v } }))
                    .textFieldStyle(.plain)
                    .font(.system(size: 22, weight: .semibold))
                Spacer()
                Menu {
                    Button("Summary + transcript (Markdown)…") { Exporter.save(rec, kind: .both) }
                    Button("Summary only…") { Exporter.save(rec, kind: .summary) }
                    Button("Transcript only…") { Exporter.save(rec, kind: .transcript) }
                    Divider()
                    Button("Copy summary") { Exporter.copy(rec.summary) }
                    Button("Copy transcript") { Exporter.copy(Exporter.markdown(rec, kind: .transcript)) }
                } label: { Label("Export", systemImage: "square.and.arrow.up") }
                    .fixedSize()
                    .glassButton()
                ProcessingMenu(rec: rec)
                Menu {
                    Menu("Move to Folder") {
                        Button("No Folder") { state.move([rec.id], to: nil) }
                        Divider()
                        ForEach(state.folders) { f in Button(f.name) { state.move([rec.id], to: f.id) } }
                    }
                    Button("Retranscribe") { Task { await state.transcribe(rec.id) } }
                        .disabled(!state.hasAudio(rec.id) || rec.status == .transcribing || rec.status == .refining)
                    Button("Show in Finder") { state.revealInFinder(rec.id) }
                    Button("Delete audio, keep transcript") { state.deleteAudio(rec.id) }
                        .disabled(!state.hasAudio(rec.id))
                    Divider()
                    Button("Delete recording", role: .destructive) { state.delete(rec.id) }
                } label: { Image(systemName: "ellipsis") }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .glassButton()
            }
            HStack(spacing: 14) {
                Label { Text(rec.createdAt, format: .dateTime.weekday().day().month().hour().minute()) } icon: { Image(systemName: "calendar") }
                if rec.duration > 0 { Label(Recording.clock(rec.duration), systemImage: "clock") }
                if !rec.speakers.isEmpty { Label("\(rec.speakers.count)", systemImage: "person.2").help("Speakers") }
                if let p = state.progress[rec.id] {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text(p) }
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .glassCapsule(tint: Theme.accent.opacity(0.2))
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            if let err = rec.errorMessage {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
        .padding()
    }
}

struct TranscriptPane: View {
    @Environment(AppState.self) private var state
    let rec: Recording
    @State private var renaming: String?
    @State private var newName = ""
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Transcript").font(.headline)
                if rec.hasAccurate {
                    Picker("Version", selection: Binding(get: { rec.preferredVersion }, set: { v in state.update(rec.id) { $0.preferredVersion = v } })) {
                        Text("Standard").tag(TranscriptVersion.standard)
                        Text("Accurate").tag(TranscriptVersion.accurate)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .help(rec.accurateModel.map { "Accurate transcript by \($0)" } ?? "")
                }
                Spacer()
                TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 160)
            }
            .padding([.horizontal, .top])
            if rec.speakers.count > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        GlassGroup(spacing: 6) {
                            HStack(spacing: 6) {
                                ForEach(rec.speakers, id: \.self) { sp in
                                    Button { renaming = sp; newName = sp } label: { SpeakerChip(name: sp, compact: true) }
                                        .buttonStyle(.plain)
                                        .help("Rename \(sp)")
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                }
            }
            Divider()
            if rec.activeSegments.isEmpty {
                ContentUnavailableView(rec.status == .transcribing ? "Transcribing…" : "No transcript",
                                       systemImage: "text.alignleft",
                                       description: Text(state.progress[rec.id] ?? ""))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        let list = filtered
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, seg in
                            SegmentRow(speaker: seg.speaker, time: seg.start, text: seg.text,
                                       continued: i > 0 && list[i - 1].speaker == seg.speaker)
                        }
                    }
                    .padding(20)
                }
            }
        }
        .sheet(item: Binding(get: { renaming.map { IdentifiedString(value: $0) } }, set: { renaming = $0?.value })) { item in
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename “\(item.value)”").font(.headline)
                TextField("Name", text: $newName).textFieldStyle(.roundedBorder).frame(width: 260)
                    .onSubmit { commitRename(item.value) }
                HStack {
                    Spacer()
                    Button("Cancel") { renaming = nil }
                    Button("Rename") { commitRename(item.value) }.keyboardShortcut(.defaultAction)
                }
            }
            .padding()
        }
    }

    private var filtered: [TranscriptSegment] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return rec.activeSegments }
        return rec.activeSegments.filter { $0.text.localizedCaseInsensitiveContains(q) || $0.speaker.localizedCaseInsensitiveContains(q) }
    }

    private func commitRename(_ old: String) {
        state.renameSpeaker(rec.id, from: old, to: newName)
        renaming = nil
    }
}

struct IdentifiedString: Identifiable { var value: String; var id: String { value } }

struct SummaryPane: View {
    @Environment(AppState.self) private var state
    let rec: Recording
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Summary").font(.headline)
                Spacer()
                Picker("Template", selection: Binding(
                    get: { state.template(for: rec).id },
                    set: { id in state.update(rec.id) { $0.templateID = id } })) {
                    ForEach(state.templates) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .frame(maxWidth: 150)
                if rec.status == .summarizing {
                    Button("Stop") { state.cancelSummary(rec.id) }
                } else {
                    Button(rec.summary.isEmpty ? "Summarize" : "Regenerate") { state.summarize(rec.id) }
                        .glassButton(prominent: rec.summary.isEmpty)
                        .disabled(rec.activeSegments.isEmpty || rec.status == .transcribing || rec.status == .refining)
                }
                Button(editing ? "Done" : "Edit") {
                    if editing { state.update(rec.id) { $0.summary = draft } } else { draft = rec.summary }
                    editing.toggle()
                }
                .disabled(rec.status == .summarizing)
            }
            .padding([.horizontal, .top])

            TextField("Notes for the summary (who's in the meeting, what it's about)…",
                      text: Binding(get: { rec.notes }, set: { v in state.update(rec.id) { $0.notes = v } }), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
                .font(.callout)
                .padding(.horizontal)
                .padding(.vertical, 8)
            Divider()

            if editing {
                TextEditor(text: $draft).font(.body.monospaced()).padding(8)
            } else if rec.summary.isEmpty {
                ContentUnavailableView {
                    Label(rec.status == .summarizing ? "Waiting for the model…" : "No summary yet", systemImage: "sparkles")
                } description: {
                    Text(rec.status == .summarizing
                         ? "Large models can take a little while to load the first time."
                         : "Summaries are written by your local llama.cpp model (\(Prefs.model.isEmpty ? "none chosen; see Settings" : Prefs.model)).")
                }
            } else {
                ScrollView {
                    MarkdownView(markdown: rec.summary)
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let m = rec.summaryModel, rec.status != .summarizing {
                        Text("Written by \(m)").font(.caption).foregroundStyle(.tertiary).padding([.horizontal, .bottom])
                    }
                }
            }
        }
    }
}

/// Per-recording processing settings: the accurate pass and the speaker engine.
struct ProcessingMenu: View {
    @Environment(AppState.self) private var state
    let rec: Recording

    var body: some View {
        Menu {
            Toggle("Accurate pass with audio model", isOn: Binding(
                get: { rec.options.accuratePass },
                set: { v in state.setOptions(rec.id) { $0.accuratePass = v } }))
            Text(Prefs.accurateEngine == .nemotron ? NemotronTranscribe.shared.summary
                 : Prefs.transcriptionModel.isEmpty ? "No audio model chosen (Settings › Transcription)" : "Model: \(Prefs.transcriptionModel)")
            Button(rec.hasAccurate ? "Run accurate pass again" : "Run accurate pass now") {
                Task { await state.refine(rec.id) }
            }
            .disabled(!state.hasAudio(rec.id) || [.transcribing, .refining, .recording].contains(rec.status))
            if let raw = rec.accurateRaw, !raw.isEmpty {
                Button("Copy the audio model's raw output") { Exporter.copy(raw) }
            }
            Divider()
            Picker("Speaker separation", selection: Binding(
                get: { rec.options.speakerEngine },
                set: { v in state.setOptions(rec.id) { $0.speakerEngine = v } })) {
                ForEach(SpeakerEngine.allCases) { Text($0.title).tag($0) }
            }
            Button("Retranscribe with these settings") { Task { await state.transcribe(rec.id) } }
                .disabled(!state.hasAudio(rec.id) || [.transcribing, .refining, .recording].contains(rec.status))
        } label: {
            Label("Processing", systemImage: "slider.horizontal.3")
        }
        .fixedSize()
        .glassButton()
        .help("Transcription settings for this recording")
    }
}

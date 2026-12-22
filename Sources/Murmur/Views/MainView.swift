import SwiftUI
import UniformTypeIdentifiers

/// The library window: folders | recordings | the selected recording.
struct MainView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var state = state
        NavigationSplitView {
            FolderSidebar()
                .navigationSplitViewColumnWidth(min: 170, ideal: 200)
        } content: {
            RecordingListView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 290)
        } detail: {
            if let id = state.selectedID, id == state.activeID {
                LiveRecordingView()
            } else if let rec = state.recording(state.selectedID) {
                RecordingDetailView(recordingID: rec.id)
                    .id(rec.id)
            } else {
                ContentUnavailableView {
                    Label("No recording selected", systemImage: "waveform")
                } description: {
                    Text("Record from the menu bar, or upload an audio file to transcribe and summarize it.")
                } actions: {
                    HStack {
                        Button("Record") { Task { await state.startRecording() } }
                            .buttonStyle(.borderedProminent)
                        Button("Upload Audio…") { UploadPicker.choose(into: state) }
                    }
                }
            }
        }
        .onAppear {
            NibBridge.shared.openWindow = openWindow
            NibBridge.shared.openSettings = openSettings
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, UTType(filenameExtension: url.pathExtension)?.conforms(to: .audiovisualContent) == true else { return }
                    Task { @MainActor in state.pendingImports.append(url) }
                }
            }
            return true
        }
        .sheet(isPresented: Binding(get: { !state.pendingImports.isEmpty }, set: { if !$0 { state.pendingImports = [] } })) {
            ImportSheet(urls: state.pendingImports)
                .environment(state)
        }
        .alert("Murmur", isPresented: Binding(get: { state.alert != nil }, set: { if !$0 { state.alert = nil } })) {
            Button("OK") { state.alert = nil }
        } message: {
            Text(state.alert ?? "")
        }
    }
}

struct FolderSidebar: View {
    @Environment(AppState.self) private var state
    @State private var renamingID: UUID?
    @State private var renameText = ""

    var body: some View {
        @Bindable var state = state
        List(selection: Binding<AppState.LibraryFilter?>(get: { state.filter }, set: { state.filter = $0 ?? .all })) {
            Section("Library") {
                row("All recordings", "tray.full", state.recordings.count).tag(AppState.LibraryFilter.all)
                    .dropDestination(for: String.self) { ids, _ in move(ids, to: nil) }
                row("Unfiled", "tray", state.count(in: nil)).tag(AppState.LibraryFilter.unfiled)
                    .dropDestination(for: String.self) { ids, _ in move(ids, to: nil) }
            }
            Section("Folders") {
                ForEach(state.folders) { folder in
                    Group {
                        if renamingID == folder.id {
                            TextField("Name", text: $renameText)
                                .onSubmit { state.renameFolder(folder.id, to: renameText); renamingID = nil }
                        } else {
                            row(folder.name, "folder", state.count(in: folder.id))
                        }
                    }
                    .tag(AppState.LibraryFilter.folder(folder.id))
                    .dropDestination(for: String.self) { ids, _ in move(ids, to: folder.id) }
                    .contextMenu {
                        Button("Rename") { renameText = folder.name; renamingID = folder.id }
                        Button("Delete Folder (keeps recordings)", role: .destructive) { state.deleteFolder(folder.id) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            Button {
                let f = state.createFolder()
                state.filter = .folder(f.id)
                renameText = f.name
                renamingID = f.id
            } label: {
                Label("New Folder", systemImage: "folder.badge.plus").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
    }

    private func row(_ title: String, _ icon: String, _ count: Int) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            Text("\(count)").foregroundStyle(.secondary).font(.caption.monospacedDigit())
        }
    }

    private func move(_ ids: [String], to folder: UUID?) -> Bool {
        state.move(ids.compactMap(UUID.init(uuidString:)), to: folder)
        return true
    }
}

struct RecordingListView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var state = state
        List(selection: $state.selectedID) {
            ForEach(state.visibleRecordings) { rec in
                RecordingRow(rec: rec, isLive: rec.id == state.activeID)
                    .tag(rec.id)
                    .draggable(rec.id.uuidString)
                    .contextMenu {
                        Menu("Move to Folder") {
                            Button("No Folder") { state.move([rec.id], to: nil) }
                            Divider()
                            ForEach(state.folders) { f in Button(f.name) { state.move([rec.id], to: f.id) } }
                        }
                        QueueButton(rec: rec)
                        Button("Show in Finder") { state.revealInFinder(rec.id) }
                        Button("Delete Audio Only") { state.deleteAudio(rec.id) }
                            .disabled(rec.id == state.activeID)
                        Divider()
                        Button("Delete", role: .destructive) { state.delete(rec.id) }
                            .disabled(rec.id == state.activeID)
                    }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { QueueBar() }
        .searchable(text: $state.searchText, placement: .sidebar, prompt: "Search titles, transcripts, summaries")
        .navigationTitle(title)
        .toolbar {
            ToolbarItemGroup {
                Button { SearchWindow.open(openWindow) } label: { Label("Search all meetings", systemImage: "text.magnifyingglass") }
                    .help("Search or ask across every meeting (⇧⌘F)")
                Menu {
                    Picker("Sort", selection: $state.sortOrder) {
                        ForEach(AppState.SortOrder.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
                Button { UploadPicker.choose(into: state) } label: { Label("Upload Audio", systemImage: "waveform.badge.plus") }
                    .help("Upload audio or video files to transcribe and summarize (⌘U)")
                    .keyboardShortcut("u", modifiers: .command)
                Button {
                    Task { state.isRecording ? await state.stopRecording() : await state.startRecording() }
                } label: {
                    Label(state.isRecording ? "Stop" : "Record", systemImage: state.isRecording ? "stop.circle.fill" : "record.circle")
                }
                .tint(state.isRecording ? .red : nil)
            }
        }
        .overlay {
            if state.visibleRecordings.isEmpty {
                ContentUnavailableView(state.searchText.isEmpty ? "Nothing here yet" : "No matches",
                                       systemImage: state.searchText.isEmpty ? "tray" : "magnifyingglass")
            }
        }
    }

    private var title: String {
        switch state.filter {
        case .all: return "All recordings"
        case .unfiled: return "Unfiled"
        case .folder(let id): return state.folders.first { $0.id == id }?.name ?? "Folder"
        }
    }
}

struct RecordingRow: View {
    let rec: Recording
    let isLive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(rec.title).lineLimit(1)
                if rec.hasAccurate { Image(systemName: "checkmark.seal").font(.caption2).foregroundStyle(.secondary).help("Accurate transcript") }
            }
            HStack(spacing: 6) {
                if isLive {
                    Label("Recording", systemImage: "circle.fill").foregroundStyle(.red)
                } else {
                    Text(rec.createdAt, format: .dateTime.day().month().hour().minute())
                    if rec.duration > 0 { Text("· \(Recording.clock(rec.duration))") }
                    switch rec.status {
                    case .transcribing: ProgressView().controlSize(.mini); Text("Transcribing")
                    case .refining: ProgressView().controlSize(.mini); Text("Accurate pass")
                    case .summarizing: ProgressView().controlSize(.mini); Text("Summarizing")
                    case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    default: if rec.queuedForAccurate != nil { Label("Queued", systemImage: "clock") }
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 2)
    }
}

/// The file picker for uploading audio. An open panel rather than .fileImporter, so it
/// works the same from the toolbar, the empty library and the menu bar.
enum UploadPicker {
    @MainActor
    static func choose(into state: AppState) {
        let panel = NSOpenPanel()
        panel.title = "Upload audio"
        panel.message = "Choose audio or video files to transcribe and summarize."
        panel.prompt = "Upload"
        panel.allowedContentTypes = UTType.murmurImportable
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        state.pendingImports = panel.urls
    }
}

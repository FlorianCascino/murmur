import SwiftUI

/// The menu bar panel: one big record button, live status while recording,
/// progress of recordings being processed, and a way into the library.
struct MenuBarView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var accurate = Prefs.defaultAccuratePass
    @State private var mode = Prefs.recordingMode
    @State private var summaryModel = Prefs.summaryChoice
    @State private var audioModel = Prefs.transcriptionModel
    @State private var templateID = Prefs.defaultTemplateID

    /// One spacing scale for the whole panel.
    private enum S { static let gap: CGFloat = 12; static let inset: CGFloat = 12; static let row: CGFloat = 26 }

    var body: some View {
        VStack(alignment: .leading, spacing: S.gap) {
            header

            if state.isRecording { liveLines } else { idleOptions }

            let busy = state.recordings.filter { [.transcribing, .refining, .summarizing].contains($0.status) }
            if !busy.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(busy) { rec in
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.mini)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(rec.title).font(.callout).lineLimit(1)
                                Text(state.progress[rec.id] ?? rec.status.rawValue.capitalized)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
                .padding(S.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassSurface(12)
            }

            let recent = state.recordings.filter { $0.status == .ready || $0.status == .failed }.prefix(3)
            if !recent.isEmpty, !state.isRecording {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Recent").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.bottom, 4)
                    ForEach(Array(recent)) { rec in
                        PanelRow { open(rec.id) } label: {
                            Text(rec.title).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(Recording.clock(rec.duration)).font(Theme.numeral).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if !state.accurateQueue.isEmpty, !state.isRecording {
                PanelRow { state.queueRunning ? state.stopQueue() : state.runQueue() } label: {
                    Image(systemName: state.queueRunning ? "stop.circle" : "clock").foregroundStyle(Theme.accent)
                    Text(state.queueRunning ? "Stop the accurate pass queue" : "Run accurate pass queue (\(state.accurateQueue.count))")
                    Spacer(minLength: 0)
                }
                .help("Runs the waiting accurate passes one after another; for when you don't need your Mac")
            }

            if Updater.shared.available != nil || Updater.shared.isOutsideInstallLocation, !state.isRecording {
                PanelRow { Updater.shared.install() } label: {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accent)
                    Text(Updater.shared.isInstalling ? Updater.shared.status
                         : Updater.shared.available.map { "Install build \($0.build)" } ?? "Move Murmur to Applications")
                    Spacer(minLength: 0)
                }
                .disabled(Updater.shared.isInstalling)
                .help("Replaces this version and removes old copies")
            }

            Divider().opacity(0.5)

            HStack(spacing: 6) {
                PanelRow { open(nil) } label: {
                    Image(systemName: "square.stack").frame(width: 16)
                    Text("Library")
                }
                .fixedSize()
                Spacer()
                IconButton(systemImage: "waveform.badge.plus", help: "Upload an audio file to transcribe and summarize") {
                    UploadPicker.choose(into: state)
                    if !state.pendingImports.isEmpty { open(nil) }
                }
                IconButton(systemImage: "captions.bubble", help: "Live transcript window (⇧⌘L)") { LiveWindow.open(openWindow) }
                IconButton(systemImage: "text.magnifyingglass", help: "Search all meetings (⇧⌘F)") { SearchWindow.open(openWindow) }
                IconButton(systemImage: "gearshape", help: "Settings") { MurmurWindows.openSettings(openSettings) }
                IconButton(systemImage: "power", help: "Quit Murmur") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .clipped()
        .tint(Theme.accent)
        .task {
            Updater.shared.check()
            if state.availableModels.isEmpty { await state.refreshModels() }
            summaryModel = Prefs.summaryChoice; audioModel = Prefs.transcriptionModel; templateID = Prefs.defaultTemplateID
            mode = Prefs.recordingMode; accurate = Prefs.defaultAccuratePass
        }
    }

    /// The orb and what it is doing.
    private var header: some View {
        HStack(spacing: 12) {
            RecordOrb(isRecording: state.isRecording, level: state.liveLevel, size: 52) {
                Task { state.isRecording ? await state.stopRecording() : await state.startRecording() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            VStack(alignment: .leading, spacing: 1) {
                if state.isRecording, let start = state.recordingStart {
                    Text(timerInterval: start...Date.distantFuture, countsDown: false).font(Theme.timer)
                    Text("Recording, click to stop").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Murmur").font(.headline)
                    Text(mode == .room ? "Click to record a meeting in the room" : "Click to record a call")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if state.isRecording, let id = state.activeID {
                IconButton(systemImage: "captions.bubble", help: "Open the live transcript (⇧⌘L)") { LiveWindow.open(openWindow) }
                IconButton(systemImage: "arrow.up.forward.app", help: "Show this recording in the library") { open(id) }
            }
        }
    }

    private var idleOptions: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(RecordingMode.allCases) { m in
                        OptionChip(title: m.title, systemImage: m.systemImage,
                                   isOn: Binding(get: { mode == m }, set: { if $0 { mode = m } }))
                            .help(m.detail)
                            .accessibilityAddTraits(mode == m ? .isSelected : [])
                    }
                }
                Text(mode.detail).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
                    .padding(.horizontal, 6)
            }
            .padding(6)
            .onChange(of: mode) { Prefs.recordingMode = mode }

            Divider().padding(.horizontal, S.inset)

            VStack(spacing: 2) {
                SettingRow("Accurate pass") {
                    Toggle("", isOn: $accurate)
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        .onChange(of: accurate) { Prefs.defaultAccuratePass = accurate }
                        .help("After the meeting, re-transcribe with your audio model for better text and speakers")
                }
                SettingRow("Template") {
                    CompactMenu(selection: $templateID,
                                options: state.templates.map { ($0.id, $0.name) },
                                title: state.templates.first { $0.id == templateID }?.name ?? "Choose…")
                        .onChange(of: templateID) { Prefs.defaultTemplateID = templateID }
                }
                if state.availableModels.isEmpty {
                    SettingRow("Models") {
                        Button("Connect to llama.cpp") { Task { await state.refreshModels() } }
                            .buttonStyle(.link)
                    }
                } else {
                    SettingRow("Summary") {
                        CompactMenu(selection: $summaryModel,
                                    options: [(Prefs.noSummary, "No summary")] + state.availableModels.map { ($0.id, ModelLabel.text($0)) },
                                    title: summaryModel == Prefs.noSummary ? "No summary"
                                        : summaryModel.isEmpty ? "Choose…" : ModelLabel.short(summaryModel),
                                    loaded: state.availableModels.first { $0.id == summaryModel }?.status == "loaded")
                            .onChange(of: summaryModel) { Prefs.summaryChoice = summaryModel }
                            .help("No summary: recordings are only transcribed. You can still write a summary later from the library.")
                    }
                    if accurate && Prefs.accurateEngine == .nemotron {
                        SettingRow("Audio") {
                            Text(NemotronTranscribe.shared.isReady ? "Nemotron 3.5 \(NemotronTranscribe.shared.selectedQuant.rawValue)" : "Nemotron: set up in Settings")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                .help(NemotronTranscribe.shared.summary)
                        }
                    } else if accurate {
                        SettingRow("Audio") {
                            CompactMenu(selection: $audioModel,
                                        options: [("", "Choose…")] + state.availableModels.filter(\.acceptsAudio).map { ($0.id, ModelLabel.text($0)) },
                                        title: audioModel.isEmpty ? "Choose…" : ModelLabel.short(audioModel),
                                        loaded: state.availableModels.first { $0.id == audioModel }?.status == "loaded")
                                .onChange(of: audioModel) { Prefs.transcriptionModel = audioModel }
                        }
                    }
                }
            }
            .padding(.horizontal, S.inset).padding(.vertical, 6)
        }
        .glassSurface(14)
    }

    private var liveLines: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.liveStatus.isEmpty {
                Text(state.liveStatus).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
            ForEach(state.liveLines.suffix(3)) { line in
                VStack(alignment: .leading, spacing: 3) {
                    SpeakerChip(name: line.speaker, compact: true)
                    Text(line.text).font(Theme.readingSmall).lineLimit(2)
                }
            }
            if state.liveLines.isEmpty {
                Text("Words appear here a few seconds after someone speaks.")
                    .font(Theme.readingSmall).foregroundStyle(.secondary)
            }
        }
        .padding(S.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(14)
    }

    private func open(_ id: UUID?) {
        if let id { state.selectedID = id }
        LibraryWindow.open(openWindow)
    }
}

/// A label on the left, a compact menu on the right.
struct SettingRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.callout).foregroundStyle(.secondary)
                .fixedSize()
            Spacer(minLength: 8)
            content
                .font(.callout)
                .layoutPriority(1)
        }
        .frame(height: 28)
    }
}

/// A menu whose button never grows past the row: long names are shortened in the middle.
struct CompactMenu<ID: Hashable>: View {
    @Binding var selection: ID
    let options: [(ID, String)]
    let title: String
    var loaded = false

    var body: some View {
        Menu {
            ForEach(options, id: \.0) { option in
                Button { selection = option.0 } label: {
                    if option.0 == selection { Label(option.1, systemImage: "checkmark") } else { Text(option.1) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                if loaded { Circle().fill(.green).frame(width: 6, height: 6).accessibilityLabel("Loaded") }
                Text(title).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.06)))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(maxWidth: 190, alignment: .trailing)
        .help(title)
    }
}

/// A full-width row that highlights on hover, like a menu item.
struct PanelRow<RowLabel: View>: View {
    var action: () -> Void
    @ViewBuilder var label: RowLabel
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) { label }
                .font(.callout)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hover && enabled ? Color.primary.opacity(0.08) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// A small round icon button with one fixed size.
struct IconButton: View {
    let systemImage: String
    let help: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hover ? .primary : .secondary)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
                .background(Circle().fill(hover ? Color.primary.opacity(0.08) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// An on/off option as a glass capsule.
struct OptionChip: View {
    let title: String
    let systemImage: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: systemImage).font(.system(size: 11, weight: .semibold))
                Text(title).font(.callout.weight(.medium))
            }
            .foregroundStyle(isOn ? Color.white : .secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .background(Capsule().fill(isOn ? Theme.accent : Color.primary.opacity(0.06)))
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.15), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

struct LevelMeter: View {
    let level: Float
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<8, id: \.self) { i in
                let on = level * 8 > Float(i)
                RoundedRectangle(cornerRadius: 1)
                    .fill(on ? (i > 5 ? Color.orange : Color.green) : Color.secondary.opacity(0.25))
                    .frame(width: 3, height: CGFloat(6 + i * 2))
            }
        }
        .animation(.easeOut(duration: 0.1), value: level)
    }
}

/// The library is a normal window; while it is closed Murmur lives only in the menu bar.
enum LibraryWindow {
    @MainActor
    static func open(_ openWindow: OpenWindowAction) {
        MurmurWindows.bringToFront { openWindow(id: "main") } match: { $0.contains("main") }
    }
}

/// Opens Murmur's windows on top of whatever else is open.
/// Murmur runs as a menu bar app, so macOS does not bring its windows forward on its own.
enum MurmurWindows {
    @MainActor
    static func openSettings(_ action: OpenSettingsAction) {
        bringToFront { action() } match: { $0.localizedCaseInsensitiveContains("settings") }
    }

    @MainActor
    static func bringToFront(_ open: () -> Void, match: @escaping (String) -> Bool) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        open()
        // The window exists a moment after SwiftUI is asked for it; raise it then, twice to beat the policy switch.
        for delay in [0.05, 0.25] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NSApp.activate(ignoringOtherApps: true)
                for w in NSApp.windows where match(w.identifier?.rawValue ?? "") && w.isVisible {
                    w.makeKeyAndOrderFront(nil)
                    w.orderFrontRegardless()
                }
            }
        }
    }
}

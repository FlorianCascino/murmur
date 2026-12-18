import SwiftUI

/// The menu bar panel: one big record button, live status while recording,
/// progress of recordings being processed, and a way into the library.
struct MenuBarView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @State private var accurate = Prefs.defaultAccuratePass
    @State private var callAudio = Prefs.captureSystemAudio
    @State private var summaryModel = Prefs.model
    @State private var audioModel = Prefs.transcriptionModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Murmur").font(.headline)
                Spacer()
                Circle().fill(state.isRecording ? Color.red : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                Text(state.isRecording ? "Recording" : "Ready").font(.caption).foregroundStyle(.secondary)
            }

            if state.isRecording { recordingSection } else { idleSection }

            let busy = state.recordings.filter { [.transcribing, .refining, .summarizing].contains($0.status) }
            if !busy.isEmpty {
                Divider()
                ForEach(busy) { rec in
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(rec.title).font(.callout).lineLimit(1)
                            Text(state.progress[rec.id] ?? rec.status.rawValue.capitalized).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }

            let recent = state.recordings.filter { $0.status == .ready || $0.status == .failed }.prefix(3)
            if !recent.isEmpty, !state.isRecording {
                Divider()
                Text("Recent").font(.caption).foregroundStyle(.secondary)
                ForEach(Array(recent)) { rec in
                    Button { open(rec.id) } label: {
                        HStack {
                            Text(rec.title).lineLimit(1)
                            Spacer()
                            Text(Recording.clock(rec.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()
            HStack {
                Button { open(nil) } label: { Label("Open Library", systemImage: "rectangle.stack") }
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }.help("Settings")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help("Quit Murmur")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 320)
        .task { if state.availableModels.isEmpty { await state.refreshModels() }; summaryModel = Prefs.model; audioModel = Prefs.transcriptionModel }
    }

    private var idleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                Task { await state.startRecording() }
            } label: {
                HStack {
                    Image(systemName: "record.circle.fill").font(.title2)
                    Text("Start recording").font(.body.weight(.semibold))
                    Spacer()
                    Text("⇧⌘R").font(.caption).foregroundStyle(.white.opacity(0.7))
                }
                .padding(.vertical, 8).padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.gradient))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

            Toggle("Include call audio (Teams, Zoom…)", isOn: $callAudio)
                .onChange(of: callAudio) { Prefs.captureSystemAudio = callAudio }
            Toggle("Accurate pass afterwards", isOn: $accurate)
                .onChange(of: accurate) { Prefs.defaultAccuratePass = accurate }
                .help(Prefs.transcriptionModel.isEmpty ? "Choose the audio model in Settings › Transcription" : "Uses \(Prefs.transcriptionModel) on your llama.cpp server")
            Picker("Template", selection: Binding(get: { Prefs.defaultTemplateID }, set: { Prefs.defaultTemplateID = $0 })) {
                ForEach(state.templates) { Text($0.name).tag($0.id) }
            }
            if state.availableModels.isEmpty {
                Button("Connect to llama.cpp") { Task { await state.refreshModels() } }
                    .font(.caption)
            } else {
                Picker("Summary model", selection: $summaryModel) {
                    ForEach(state.availableModels) { m in Text(ModelLabel.text(m)).tag(m.id) }
                }
                .onChange(of: summaryModel) { Prefs.model = summaryModel }
                if accurate {
                    Picker("Audio model", selection: $audioModel) {
                        Text("Choose…").tag("")
                        ForEach(state.availableModels.filter(\.acceptsAudio)) { m in Text(ModelLabel.text(m)).tag(m.id) }
                    }
                    .onChange(of: audioModel) { Prefs.transcriptionModel = audioModel }
                }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private var recordingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                if let start = state.recordingStart {
                    Text(timerInterval: start...Date.distantFuture, countsDown: false)
                        .font(.system(size: 28, weight: .light).monospacedDigit())
                }
                Spacer()
                LevelMeter(level: state.liveLevel)
            }
            if !state.liveStatus.isEmpty {
                Text(state.liveStatus).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(state.liveLines.suffix(3)) { line in
                    (Text(line.speaker + "  ").foregroundStyle(SpeakerColor.color(for: line.speaker)).bold() + Text(line.text))
                        .font(.caption).lineLimit(2)
                }
                if state.liveLines.isEmpty {
                    Text("Live transcript appears here…").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button {
                    Task { await state.stopRecording() }
                } label: {
                    Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                Button { if let id = state.activeID { open(id) } } label: { Image(systemName: "arrow.up.forward.app") }
                    .controlSize(.large)
                    .help("Show the live transcript in the library")
            }
        }
    }

    private func open(_ id: UUID?) {
        if let id { state.selectedID = id }
        LibraryWindow.open(openWindow)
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
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

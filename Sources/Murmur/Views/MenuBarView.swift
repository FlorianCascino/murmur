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
        VStack(alignment: .leading, spacing: 14) {
            GlassGroup(spacing: 16) {
                header
            }

            if state.isRecording { liveLines } else { idleOptions }

            let busy = state.recordings.filter { [.transcribing, .refining, .summarizing].contains($0.status) }
            if !busy.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(busy) { rec in
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(rec.title).font(.callout).lineLimit(1)
                                Text(state.progress[rec.id] ?? rec.status.rawValue.capitalized)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassSurface(14)
            }

            let recent = state.recordings.filter { $0.status == .ready || $0.status == .failed }.prefix(3)
            if !recent.isEmpty, !state.isRecording {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(recent)) { rec in
                        Button { open(rec.id) } label: {
                            HStack {
                                Text(rec.title).lineLimit(1)
                                Spacer()
                                Text(Recording.clock(rec.duration)).font(Theme.numeral).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if Updater.shared.available != nil || Updater.shared.isOutsideInstallLocation, !state.isRecording {
                Button { Updater.shared.install() } label: {
                    HStack {
                        Image(systemName: "arrow.down.app.fill").foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Updater.shared.available.map { "Install build \($0.build)" } ?? "Move Murmur to Applications").font(.callout.weight(.medium))
                            Text(Updater.shared.isInstalling ? Updater.shared.status : "Replaces this version and removes old copies")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .glassSurface(14)
                .disabled(Updater.shared.isInstalling)
            }

            HStack(spacing: 8) {
                Button { open(nil) } label: { Label("Open library", systemImage: "rectangle.stack") }
                    .glassButton()
                Spacer()
                SettingsLink { Image(systemName: "gearshape") }
                    .glassButton()
                    .help("Settings")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .glassButton()
                    .help("Quit Murmur")
            }
            .controlSize(.regular)
        }
        .padding(16)
        .frame(width: 340)
        .tint(Theme.accent)
        .task { Updater.shared.check(); if state.availableModels.isEmpty { await state.refreshModels() }; summaryModel = Prefs.model; audioModel = Prefs.transcriptionModel }
    }

    /// The orb and what it is doing.
    private var header: some View {
        HStack(spacing: 14) {
            RecordOrb(isRecording: state.isRecording, level: state.liveLevel) {
                Task { state.isRecording ? await state.stopRecording() : await state.startRecording() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            VStack(alignment: .leading, spacing: 2) {
                if state.isRecording, let start = state.recordingStart {
                    Text(timerInterval: start...Date.distantFuture, countsDown: false).font(Theme.timer)
                    Text("Recording · click to stop").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Murmur").font(.title3.weight(.semibold))
                    Text("Click to record a meeting").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if state.isRecording, let id = state.activeID {
                Button { open(id) } label: { Image(systemName: "arrow.up.forward.app") }
                    .glassButton()
                    .help("Show the live transcript in the library")
            }
        }
    }

    private var idleOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    OptionChip(title: "Call audio", systemImage: "speaker.wave.2", isOn: $callAudio)
                        .onChange(of: callAudio) { Prefs.captureSystemAudio = callAudio }
                        .help("Also record what the Mac plays: the other side of Teams or Zoom")
                    OptionChip(title: "Accurate pass", systemImage: "checkmark.seal", isOn: $accurate)
                        .onChange(of: accurate) { Prefs.defaultAccuratePass = accurate }
                        .help("After the meeting, re-transcribe with your audio model for better text and speakers")
                }
            }
            VStack(spacing: 6) {
                Picker("Template", selection: Binding(get: { Prefs.defaultTemplateID }, set: { Prefs.defaultTemplateID = $0 })) {
                    ForEach(state.templates) { Text($0.name).tag($0.id) }
                }
                if state.availableModels.isEmpty {
                    Button("Connect to llama.cpp") { Task { await state.refreshModels() } }
                        .glassButton()
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Picker("Summary", selection: $summaryModel) {
                        ForEach(state.availableModels) { m in Text(ModelLabel.text(m)).tag(m.id) }
                    }
                    .onChange(of: summaryModel) { Prefs.model = summaryModel }
                    if accurate {
                        Picker("Audio", selection: $audioModel) {
                            Text("Choose…").tag("")
                            ForEach(state.availableModels.filter(\.acceptsAudio)) { m in Text(ModelLabel.text(m)).tag(m.id) }
                        }
                        .onChange(of: audioModel) { Prefs.transcriptionModel = audioModel }
                    }
                }
            }
            .controlSize(.small)
            .padding(12)
            .glassSurface(14)
        }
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
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(14)
    }

    private func open(_ id: UUID?) {
        if let id { state.selectedID = id }
        LibraryWindow.open(openWindow)
    }
}

/// An on/off option as a glass capsule.
struct OptionChip: View {
    let title: String
    let systemImage: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            Label(title, systemImage: isOn ? systemImage : "circle.dashed")
                .font(.callout.weight(isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? Theme.accent : .secondary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .glassCapsule(tint: isOn ? Theme.accent.opacity(0.25) : nil, interactive: true)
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
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

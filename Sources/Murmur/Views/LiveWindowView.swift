import AppKit
import SwiftUI

/// A small window to keep beside a call: the live transcript, voices told apart,
/// large enough to read at a glance. It can float above other apps, also over a
/// full-screen Teams or Zoom window.
struct LiveWindowView: View {
    @Environment(AppState.self) private var state
    @State private var onTop = Prefs.liveWindowOnTop
    @State private var textSize = Prefs.liveTextSize
    @State private var follow = true
    @State private var renaming: String?
    @State private var renameText = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
            if state.isRecording { transcript } else { idle }
        }
        .frame(minWidth: 340, minHeight: 300)
        .background(WindowConfigurator(onTop: onTop))
        .tint(Theme.accent)
    }

    private var header: some View {
        HStack(spacing: 10) {
            RecordOrb(isRecording: state.isRecording, level: state.liveLevel, size: 34) {
                Task { state.isRecording ? await state.stopRecording() : await state.startRecording() }
            }
            VStack(alignment: .leading, spacing: 0) {
                if state.isRecording, let start = state.recordingStart {
                    Text(timerInterval: start...Date.distantFuture, countsDown: false)
                        .font(.system(size: 17, weight: .medium, design: .rounded).monospacedDigit())
                    Text(speakerSummary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text("Live transcript").font(.headline)
                    Text("Not recording").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            IconButton(systemImage: "textformat.size.smaller", help: "Smaller text") { setSize(textSize - 1) }
            IconButton(systemImage: "textformat.size.larger", help: "Larger text") { setSize(textSize + 1) }
            IconButton(systemImage: onTop ? "pin.fill" : "pin", help: onTop ? "Stop floating above other windows" : "Float above other windows") {
                onTop.toggle(); Prefs.liveWindowOnTop = onTop
            }
            IconButton(systemImage: "doc.on.doc", help: "Copy the transcript so far") {
                Exporter.copy(state.liveLines.map { "[\(Recording.clock($0.start))] \(state.liveName($0.speaker)): \($0.text)" }.joined(separator: "\n"))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var speakerSummary: String {
        let names = NSOrderedSet(array: state.liveLines.map { state.liveName($0.speaker) }).array as? [String] ?? []
        if names.isEmpty { return state.liveStatus.isEmpty ? "Listening…" : state.liveStatus }
        return names.count == 1 ? "1 voice" : "\(names.count) voices"
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if !state.liveStatus.isEmpty {
                        Text(state.liveStatus).font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(state.liveLines) { line in
                        LiveLine(name: state.liveName(line.speaker), colorKey: line.speaker, time: line.start,
                                 text: line.text, size: textSize) { begin(rename: line.speaker) }
                    }
                    ForEach(state.liveVolatile.sorted(by: { $0.key < $1.key }), id: \.key) { speaker, text in
                        if !text.isEmpty {
                            LiveLine(name: state.liveName(speaker), colorKey: speaker, time: nil, text: text, size: textSize) {}
                                .opacity(0.45)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(16)
            }
            .onChange(of: state.liveLines.last?.text) { if follow { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } } }
            .onChange(of: state.liveVolatile) { if follow { proxy.scrollTo("bottom", anchor: .bottom) } }
            .overlay(alignment: .bottomTrailing) {
                Toggle(isOn: $follow) { Image(systemName: "arrow.down.to.line") }
                    .toggleStyle(.button)
                    .help(follow ? "Following the conversation; click to stop scrolling" : "Follow the conversation")
                    .padding(10)
            }
            .overlay {
                if state.liveLines.isEmpty && state.liveVolatile.values.allSatisfy(\.isEmpty) {
                    Text(state.recording(state.activeID)?.mode == .room
                         ? "Words appear here a second or two after someone speaks. Voices in the room are numbered. Click a name to rename it."
                         : "Words appear here a second or two after someone speaks. Your microphone is You; voices from the call are numbered. Click a name to rename it.")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                        .padding(30)
                }
            }
        }
        .alert("Rename speaker", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") { if let r = renaming { state.liveNames[r] = renameText.isEmpty ? nil : renameText }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("Shown in this live view. The saved transcript is made again when you stop; Murmur carries the names over to it.")
        }
    }

    private var idle: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "waveform").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.accent)
            Text("Start recording to see the conversation here as it happens.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button { Task { await state.startRecording() } } label: { Label("Record", systemImage: "record.circle") }
                .glassButton(prominent: true)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    private func begin(rename speaker: String) {
        renameText = state.liveNames[speaker] ?? ""
        renaming = speaker
    }

    private func setSize(_ v: Double) {
        textSize = min(30, max(12, v))
        Prefs.liveTextSize = textSize
    }
}

private struct LiveLine: View {
    let name: String
    let colorKey: String
    let time: TimeInterval?
    let text: String
    let size: Double
    var rename: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Button(action: rename) {
                    Text(name)
                        .font(.system(size: max(11, size * 0.72), weight: .semibold))
                        .foregroundStyle(SpeakerColor.color(for: colorKey))
                }
                .buttonStyle(.plain)
                .help("Rename")
                if let time { Text(Recording.clock(time)).font(Theme.numeral).foregroundStyle(.tertiary) }
            }
            Text(text)
                .font(.system(size: size, design: .serif))
                .lineSpacing(size * 0.25)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Sets the hosting window's level, and lets it show over full-screen apps.
private struct WindowConfigurator: NSViewRepresentable {
    let onTop: Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let w = view.window else { return }
            w.level = onTop ? .floating : .normal
            w.collectionBehavior = onTop ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.managed]
            w.isMovableByWindowBackground = true
        }
    }
}

enum LiveWindow {
    @MainActor
    static func open(_ openWindow: OpenWindowAction) {
        MurmurWindows.bringToFront { openWindow(id: "live") } match: { $0.contains("live") }
    }
}

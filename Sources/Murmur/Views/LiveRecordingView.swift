import SwiftUI

struct LiveRecordingView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                RecordOrb(isRecording: true, level: state.liveLevel, size: 52) { Task { await state.stopRecording() } }
                if let start = state.recordingStart {
                    Text(timerInterval: start...Date.distantFuture, countsDown: false).font(Theme.timer)
                }
                Spacer()
                Button {
                    Exporter.copy(state.liveLines.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n"))
                } label: { Label("Copy", systemImage: "doc.on.doc") }
                    .glassButton()
            }
            .padding()

            if let id = state.activeID, let rec = state.recording(id) {
                TextField("Title", text: Binding(get: { rec.title }, set: { v in state.update(id) { $0.title = v } }))
                    .textFieldStyle(.plain)
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal)
                TextField("Notes for the summary (who's in the meeting, what it's about)…",
                          text: Binding(get: { rec.notes }, set: { v in state.update(id) { $0.notes = v } }), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .padding([.horizontal, .top])
            }

            if !state.liveStatus.isEmpty {
                Text(state.liveStatus).font(.callout).foregroundStyle(.secondary).padding(.horizontal).padding(.top, 8)
            }

            Divider().padding(.top, 10)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(state.liveLines) { line in
                            SegmentRow(speaker: line.speaker, time: line.start, text: line.text)
                        }
                        ForEach(state.liveVolatile.sorted(by: { $0.key < $1.key }), id: \.key) { speaker, text in
                            if !text.isEmpty {
                                SegmentRow(speaker: speaker, time: nil, text: text).opacity(0.45)
                            }
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding()
                }
                .onChange(of: state.liveLines.count) { proxy.scrollTo("bottom") }
            }
            .overlay {
                if state.liveLines.isEmpty && state.liveVolatile.values.allSatisfy(\.isEmpty) {
                    Text(state.recording(state.activeID)?.mode == .room
                         ? "Words appear here a few seconds after someone speaks.\nEveryone in the room is on the microphone; voices are numbered."
                         : "Words appear here a few seconds after someone speaks.\nYour microphone is labelled You; the call's audio is labelled Others.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct SegmentRow: View {
    let speaker: String
    let time: TimeInterval?
    let text: String
    var continued = false
    var colorKey: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !continued {
                HStack(spacing: 8) {
                    SpeakerChip(name: speaker, colorKey: colorKey, compact: true)
                    if let time { Text(Recording.clock(time)).font(Theme.numeral).foregroundStyle(.tertiary) }
                }
            }
            Text(text)
                .font(Theme.reading)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 640, alignment: .leading)
                .padding(.leading, 2)
        }
    }
}

enum SpeakerColor {
    static func color(for speaker: String) -> Color {
        if speaker == LiveTranscriber.youLabel { return Theme.accent }
        if let n = Int(speaker.filter(\.isNumber)), speaker.hasPrefix("Speaker") {
            return Theme.speakerPalette[(n - 1 + Theme.speakerPalette.count) % Theme.speakerPalette.count]
        }
        let n = speaker.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return Theme.speakerPalette[n % Theme.speakerPalette.count]
    }
}

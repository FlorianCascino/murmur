import SwiftUI

struct LiveRecordingView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Circle().fill(.red).frame(width: 10, height: 10)
                if let start = state.recordingStart {
                    Text(timerInterval: start...Date.distantFuture, countsDown: false)
                        .font(.title2.monospacedDigit())
                }
                Spacer()
                Button {
                    Exporter.copy(state.liveLines.map { "\($0.speaker): \($0.text)" }.joined(separator: "\n"))
                } label: { Label("Copy", systemImage: "doc.on.doc") }
                Button { Task { await state.stopRecording() } } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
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
                    LazyVStack(alignment: .leading, spacing: 12) {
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
                    Text("Words appear here a few seconds after someone speaks.\nYour microphone is labelled You; the call's audio is labelled Others.")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(speaker).font(.callout.weight(.semibold)).foregroundStyle(SpeakerColor.color(for: speaker))
                if let time { Text(Recording.clock(time)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            }
            Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

enum SpeakerColor {
    static let palette: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .brown, .indigo]
    static func color(for speaker: String) -> Color {
        if speaker == LiveTranscriber.youLabel { return .accentColor }
        let n = speaker.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[n % palette.count]
    }
}

import SwiftUI

/// The recordings waiting for an accurate pass, below the list: start them all when you leave
/// your Mac, stop when you need it back.
struct QueueBar: View {
    @Environment(AppState.self) private var state

    var body: some View {
        let queue = state.accurateQueue
        if !queue.isEmpty || state.queueRunning {
            HStack(spacing: 10) {
                if state.queueRunning { ProgressView().controlSize(.small) } else { Image(systemName: "clock").foregroundStyle(.secondary) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(queue.count == 1 ? "1 accurate pass waiting" : "\(queue.count) accurate passes waiting")
                        .font(.callout.weight(.medium))
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if state.queueRunning {
                    Button("Stop") { state.stopQueue() }
                        .help("Stops now and frees the memory. What isn't finished stays in the queue.")
                } else {
                    Button("Start") { state.runQueue() }
                        .glassButton(prominent: true)
                        .help("Runs them one after another and keeps this Mac awake meanwhile")
                }
            }
            .padding(10)
            .background(.bar)
        }
    }

    private var detail: String {
        guard state.queueRunning else { return "Start when you don't need your Mac" }
        if let rec = state.recording(state.queueCurrent) { return "Now: \(rec.title)" }
        return state.isRecording ? "Waits until the recording is done" : "Waiting…"
    }
}

/// Adds a recording to the queue or takes it out.
struct QueueButton: View {
    @Environment(AppState.self) private var state
    let rec: Recording

    var body: some View {
        if rec.queuedForAccurate != nil {
            Button("Remove from Accurate Pass Queue") { state.setQueued(rec.id, false) }
                .disabled(state.queueCurrent == rec.id)
        } else {
            Button("Add to Accurate Pass Queue") { state.setQueued(rec.id, true) }
                .disabled(!state.hasAudio(rec.id) || rec.id == state.activeID || rec.status == .refining)
        }
    }
}

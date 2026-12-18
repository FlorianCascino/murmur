import SwiftUI

/// Search across every meeting, or ask a question and get an answer with its sources.
struct SearchView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @State private var index = SearchIndex.shared
    @State private var query = ""
    @State private var mode: Mode = .find
    @State private var hits: [SearchIndex.Hit] = []
    @State private var answer = ""
    @State private var answerSources: [SearchIndex.Hit] = []
    @State private var busy = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @FocusState private var focused: Bool

    enum Mode: String, CaseIterable, Identifiable {
        case find = "Find", ask = "Ask"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider().opacity(0.4)
            Group {
                if let error {
                    message(error, systemImage: "exclamationmark.triangle")
                } else if mode == .ask, !answer.isEmpty || busy {
                    answerView
                } else if mode == .find, !hits.isEmpty {
                    results(hits)
                } else if busy {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().opacity(0.4)
            footer
        }
        .frame(minWidth: 560, minHeight: 440)
        .tint(Theme.accent)
        .onAppear { focused = true; if index.status.isEmpty { index.schedule(state, delay: 0) } }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: mode == .find ? "magnifyingglass" : "questionmark.bubble")
                .font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 20)
            TextField(mode == .find ? "Search all meetings" : "Ask something about your meetings", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 18))
                .focused($focused)
                .onSubmit(run)
            if busy { ProgressView().controlSize(.small) }
            Picker("Mode", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .onChange(of: mode) { error = nil; if !query.isEmpty { run() } }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if index.isIndexing { ProgressView().controlSize(.mini) }
            Text(index.status.isEmpty ? "Preparing the index…" : index.status)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if !index.hasVectors, !index.isIndexing {
                SettingsLink { Text("Search by meaning…").font(.caption) }
                    .buttonStyle(.link)
                    .help("Choose an embedding model in Settings › Search")
            }
            Button("Rebuild") { Task { await index.rebuild(state) } }
                .controlSize(.small)
                .disabled(index.isIndexing)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text(mode == .find ? "Find a moment in any meeting" : "Ask your meetings")
                .font(.title3.weight(.semibold))
            Text(mode == .find
                 ? "Type words, a name, or a topic. Results show the passage and when it was said."
                 : "For example: what did we agree with the client about the planning? The answer cites the meetings it comes from.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 380)
        }
        .padding(30)
    }

    private func message(_ text: String, systemImage: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage).font(.title2).foregroundStyle(.secondary)
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
        }
        .padding(30)
    }

    private func results(_ list: [SearchIndex.Hit]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, hit in
                    HitRow(number: mode == .ask ? i + 1 : nil, hit: hit, recording: state.recording(hit.chunk.recordingID),
                           terms: SearchIndex.terms(query)) { open(hit) }
                }
            }
            .padding(12)
        }
    }

    private var answerView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if answer.isEmpty {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading your meetings…").foregroundStyle(.secondary) }
                } else {
                    MarkdownView(markdown: answer)
                        .textSelection(.enabled)
                }
                if !answerSources.isEmpty {
                    Text("Sources").font(.headline).padding(.top, 4)
                    ForEach(Array(answerSources.enumerated()), id: \.element.id) { i, hit in
                        HitRow(number: i + 1, hit: hit, recording: state.recording(hit.chunk.recordingID),
                               terms: SearchIndex.terms(query)) { open(hit) }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func run() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        task?.cancel()
        error = nil
        busy = true
        answer = ""
        answerSources = []
        let currentMode = mode
        task = Task {
            let found = await index.search(q, state: state)
            if Task.isCancelled { return }
            if currentMode == .find {
                hits = found
                if found.isEmpty { error = index.meetingCount == 0 ? "No meetings are indexed yet. They are added once their transcript is ready." : "Nothing found for “\(q)”." }
            } else {
                answerSources = Array(found.prefix(8))
                do {
                    let text = try await index.ask(q, hits: found, state: state) { partial in answer = partial }
                    answer = text
                } catch is CancellationError {
                } catch let e {
                    error = "Could not answer: \(e.localizedDescription)"
                }
            }
            busy = false
        }
    }

    private func open(_ hit: SearchIndex.Hit) {
        state.selectedID = hit.chunk.recordingID
        state.filter = .all
        LibraryWindow.open(openWindow)
    }
}

private struct HitRow: View {
    let number: Int?
    let hit: SearchIndex.Hit
    let recording: Recording?
    let terms: [String]
    var open: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if let number {
                        Text("\(number)").font(.caption.weight(.bold)).foregroundStyle(.white)
                            .frame(width: 18, height: 18).background(Circle().fill(Theme.accent))
                    }
                    Text(recording?.title ?? "Meeting").font(.callout.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(where_).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(highlighted)
                    .font(Theme.readingSmall)
                    .lineLimit(4)
                    .foregroundStyle(.primary.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hover ? 0.07 : 0.035)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }

    private var where_: String {
        var parts: [String] = []
        if let d = recording?.createdAt { parts.append(d.formatted(date: .abbreviated, time: .omitted)) }
        switch hit.chunk.kind {
        case .transcript: if let t = hit.chunk.start { parts.append("at \(Recording.clock(t))") }
        case .summary: parts.append("summary")
        case .notes: parts.append("notes")
        }
        return parts.joined(separator: ", ")
    }

    private var highlighted: AttributedString {
        var s = AttributedString(hit.chunk.text)
        let plain = String(s.characters)
        for term in terms {
            var searchStart = plain.startIndex
            while let r = plain.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<plain.endIndex) {
                if let ar = Range(r, in: s) {
                    s[ar].foregroundColor = Theme.accent
                    s[ar].font = Theme.readingSmall.bold()
                }
                searchStart = r.upperBound
            }
        }
        return s
    }
}

enum SearchWindow {
    @MainActor
    static func open(_ openWindow: OpenWindowAction) {
        MurmurWindows.bringToFront { openWindow(id: "search") } match: { $0.contains("search") }
    }
}

import Foundation
import Observation

/// Search over every meeting: by words, and by meaning when an embedding model runs on
/// the llama.cpp server (e.g. Qwen3-Embedding-0.6B started with --embedding).
/// Transcripts, summaries and notes are cut into passages of a minute or so; their vectors
/// are kept in ~/Library/Application Support/Murmur/search-index.json and only recomputed
/// for meetings that changed.
@MainActor
@Observable
final class SearchIndex {
    static let shared = SearchIndex()

    struct Chunk: Codable, Hashable {
        var recordingID: UUID
        var kind: Kind
        var start: TimeInterval?
        var text: String
        var vector: [Float]?

        enum Kind: String, Codable { case transcript, summary, notes }
    }

    struct Hit: Identifiable, Hashable {
        let id = UUID()
        let chunk: Chunk
        let score: Double
    }

    private struct Stored: Codable {
        var model: String
        var signatures: [UUID: String]
        var chunks: [Chunk]
    }

    private(set) var chunks: [Chunk] = []
    private var signatures: [UUID: String] = [:]
    private var vectorModel = ""
    private(set) var isIndexing = false
    private(set) var status = ""
    private var pendingUpdate: Task<Void, Never>?

    private var fileURL: URL {
        LibraryStore.shared.root.deletingLastPathComponent().appendingPathComponent("search-index.json")
    }

    private init() {
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        chunks = stored.chunks
        signatures = stored.signatures
        vectorModel = stored.model
    }

    var meetingCount: Int { Set(chunks.map(\.recordingID)).count }
    var hasVectors: Bool { !Prefs.embeddingModel.isEmpty && vectorModel == Prefs.embeddingModel && chunks.contains { $0.vector != nil } }

    // MARK: Building

    /// Brings the index up to date a few seconds from now (changes come in bursts).
    func schedule(_ state: AppState, delay: Double = 4) {
        pendingUpdate?.cancel()
        pendingUpdate = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await update(state)
        }
    }

    func rebuild(_ state: AppState) async {
        signatures = [:]
        chunks = []
        await update(state)
    }

    func update(_ state: AppState) async {
        guard !isIndexing else { return }
        isIndexing = true
        defer { isIndexing = false }
        let model = Prefs.embeddingModel
        if model != vectorModel {   // another embedding model: every vector must be made again
            signatures = [:]
            vectorModel = model
        }
        let ready = state.recordings.filter { $0.status == .ready && (!$0.activeSegments.isEmpty || !$0.summary.isEmpty) }
        let live = Set(ready.map(\.id))
        chunks.removeAll { !live.contains($0.recordingID) }
        signatures = signatures.filter { live.contains($0.key) }

        let changed = ready.filter { signatures[$0.id] != Self.signature($0) }
        guard !changed.isEmpty else {
            status = summaryText()
            return
        }

        var client: LlamaClient?
        if !model.isEmpty {
            status = "Loading \(ModelLabel.short(model))…"
            _ = await state.connectToServer()
            do {
                try await state.ensureLoaded(model, client: state.embeddingClient, progressFor: nil)
                client = state.embeddingClient
            } catch {
                status = "Search by meaning is unavailable: \(error.localizedDescription)"
            }
        }

        for (n, rec) in changed.enumerated() {
            status = "Indexing \(n + 1) of \(changed.count): \(rec.title)"
            var new = Self.chunks(for: rec)
            if let embedder = client {
                do {
                    for batchStart in stride(from: 0, to: new.count, by: 16) {
                        let range = batchStart..<min(new.count, batchStart + 16)
                        let vectors = try await embedder.embed(new[range].map { Self.passageText($0, title: rec.title) }, model: model)
                        for (i, v) in zip(range, vectors) { new[i].vector = v }
                    }
                } catch {
                    status = "Search by meaning failed: \(error.localizedDescription)"
                    client = nil   // keep indexing words
                }
            }
            chunks.removeAll { $0.recordingID == rec.id }
            chunks.append(contentsOf: new)
            // Without vectors the meeting is indexed again once embeddings work.
            signatures[rec.id] = (client != nil || model.isEmpty) ? Self.signature(rec) : nil
        }
        save()
        if !model.isEmpty { await state.release(model, client: state.embeddingClient) }
        if !status.hasPrefix("Search by meaning") { status = summaryText() }
    }

    private func summaryText() -> String {
        let n = meetingCount
        let base = n == 1 ? "1 meeting indexed" : "\(n) meetings indexed"
        return hasVectors ? "\(base), searching by meaning and words" : "\(base), searching by words"
    }

    private func save() {
        let stored = Stored(model: vectorModel, signatures: signatures, chunks: chunks)
        if let data = try? JSONEncoder().encode(stored) { try? data.write(to: fileURL, options: .atomic) }
    }

    /// Changes when anything searchable in the meeting changes.
    static func signature(_ rec: Recording) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        let text = rec.title + "\u{1}" + rec.summaryText + "\u{1}" + rec.notes + "\u{1}"
            + rec.activeSegments.map { "\(rec.displayName($0.speaker)):\($0.text)" }.joined(separator: "\n")
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    /// Passages of about 700 characters, each starting at a speaker turn.
    static func chunks(for rec: Recording) -> [Chunk] {
        var out: [Chunk] = []
        var text = ""
        var start: TimeInterval?
        for seg in rec.activeSegments {
            let line = "\(rec.displayName(seg.speaker)): \(seg.text)"
            if text.count + line.count > 700, !text.isEmpty {
                out.append(Chunk(recordingID: rec.id, kind: .transcript, start: start, text: text))
                text = ""; start = nil
            }
            if start == nil { start = seg.start }
            text += (text.isEmpty ? "" : "\n") + line
        }
        if !text.isEmpty { out.append(Chunk(recordingID: rec.id, kind: .transcript, start: start, text: text)) }

        var part = ""
        for para in rec.summaryText.components(separatedBy: "\n\n") where !para.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if part.count + para.count > 900, !part.isEmpty {
                out.append(Chunk(recordingID: rec.id, kind: .summary, start: nil, text: part)); part = ""
            }
            part += (part.isEmpty ? "" : "\n\n") + para
        }
        if !part.isEmpty { out.append(Chunk(recordingID: rec.id, kind: .summary, start: nil, text: part)) }
        if !rec.notes.isEmpty { out.append(Chunk(recordingID: rec.id, kind: .notes, start: nil, text: rec.notes)) }
        return out
    }

    private static func passageText(_ c: Chunk, title: String) -> String { "\(title)\n\(c.text)" }

    // MARK: Searching

    func search(_ query: String, state: AppState, limit: Int = 30) async -> [Hit] {
        let terms = Self.terms(query)
        guard !terms.isEmpty else { return [] }

        // Word score (BM25-like): rare words count more, long passages count less.
        let n = Double(max(1, chunks.count))
        var df: [String: Double] = [:]
        let docs = chunks.map { Self.terms($0.text) }
        for d in docs { for t in Set(d) where terms.contains(t) { df[t, default: 0] += 1 } }
        var wordScores = [Double](repeating: 0, count: chunks.count)
        for (i, d) in docs.enumerated() {
            var s = 0.0
            for t in terms {
                let tf = Double(d.lazy.filter { $0 == t || ($0.hasPrefix(t) && t.count >= 4) }.count)
                guard tf > 0 else { continue }
                let idf = log(1 + (n - (df[t] ?? 0) + 0.5) / ((df[t] ?? 0) + 0.5))
                s += idf * tf * 2.2 / (tf + 1.2 * (0.25 + 0.75 * Double(d.count) / 120))
            }
            wordScores[i] = s
        }
        let maxWord = wordScores.max() ?? 0

        // Meaning score.
        var meaning = [Double](repeating: 0, count: chunks.count)
        if hasVectors {
            let model = Prefs.embeddingModel
            _ = await state.connectToServer()
            try? await state.ensureLoaded(model, client: state.embeddingClient, progressFor: nil)
            if let q = try? await state.embeddingClient.embed([Self.queryText(query, model: model)], model: model).first {
                for (i, c) in chunks.enumerated() { if let v = c.vector { meaning[i] = Self.cosine(q, v) } }
            }
        }

        var hits: [Hit] = []
        for i in chunks.indices {
            let w = maxWord > 0 ? wordScores[i] / maxWord : 0
            let score = hasVectors ? 0.65 * max(0, meaning[i]) + 0.35 * w : w
            if score > (hasVectors ? 0.25 : 0) { hits.append(Hit(chunk: chunks[i], score: score)) }
        }
        return Array(hits.sorted { $0.score > $1.score }.prefix(limit))
    }

    /// Qwen3 embedding models expect an instruction in front of a query (not of a passage).
    private static func queryText(_ q: String, model: String) -> String {
        model.lowercased().contains("qwen3-embedding")
            ? "Instruct: Given a question or keywords, find the passages of meeting transcripts and notes that answer it\nQuery: \(q)"
            : q
    }

    static func terms(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stopWords.contains($0) }
    }

    private static let stopWords: Set<String> = [
        "de", "het", "een", "en", "van", "in", "is", "dat", "die", "op", "te", "ik", "je", "we", "wij", "er", "met", "voor",
        "the", "a", "an", "and", "of", "to", "in", "is", "it", "that", "on", "for", "we", "you", "i", "be", "this", "was",
    ]

    private static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in a.indices { dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return Double(dot / max(1e-9, (na.squareRoot() * nb.squareRoot())))
    }

    // MARK: Asking

    /// Answers a question from the best passages, citing them as [1], [2]…
    func ask(_ question: String, hits: [Hit], state: AppState, onText: @escaping @MainActor (String) -> Void) async throws -> String {
        let sources = Array(hits.prefix(8))
        guard !sources.isEmpty else { return "Nothing in your meetings matches that question." }
        let context = sources.enumerated().map { i, h -> String in
            let rec = state.recording(h.chunk.recordingID)
            let when = rec.map { $0.createdAt.formatted(date: .abbreviated, time: .shortened) } ?? ""
            let at = h.chunk.start.map { " at \(Recording.clock($0))" } ?? ""
            return "[\(i + 1)] \(rec?.title ?? "Meeting") (\(when)\(at), \(h.chunk.kind.rawValue))\n\(h.chunk.text)"
        }.joined(separator: "\n\n")
        let system = """
        You answer questions about the user's own meetings, using only the numbered passages given.
        Answer in the language of the question, briefly and concretely. After each fact, cite its passage like [2].
        If the passages do not contain the answer, say so plainly instead of guessing.
        """
        let model = Prefs.model
        if Prefs.manageModels, !model.isEmpty {
            _ = await state.connectToServer()
            try await state.ensureLoaded(model, client: state.client, progressFor: nil)
        }
        return try await state.client.chat(model: model.isEmpty ? nil : model, system: system,
                                           user: "Passages:\n\n\(context)\n\nQuestion: \(question)",
                                           temperature: 0.2, onText: onText)
    }
}

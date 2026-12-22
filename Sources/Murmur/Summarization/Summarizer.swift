import Foundation

/// Turns a transcript into notes with the chosen template and llama.cpp model.
struct Summarizer {
    var client: LlamaClient
    var model: String?
    /// Transcripts longer than this are summarized in parts first (~4 characters per token).
    var maxCharsPerRequest: Int

    static let systemPrompt = """
    You are a careful note-taker. You turn raw meeting transcripts into clear, accurate notes in Markdown.
    Rules:
    - Use only what is in the transcript. Never invent names, numbers, dates or decisions.
    - Speakers are marked {S1}, {S2} and so on. Whenever you mention a speaker, write that marker exactly, with its braces, also for owners of action items: "{S2} sends the report". The app replaces it with the person's name. Never write "Speaker 2" or a speaker's own name instead.
    - The markers come from automatic voice separation and can be wrong. People who are only talked about have no marker; use their names.
    - The transcript is machine-made and has recognition errors; read through them sensibly.
    - Write in the language of the transcript unless the instructions say otherwise.
    - Output only the notes, with no preamble.
    """

    /// - speakers: the voice label behind each marker ({S1} is the first).
    func summarize(recording: Recording, speakers: [String], template: SummaryTemplate,
                   onProgress: @escaping @MainActor (String) -> Void) async throws -> String {
        let transcript = recording.markedTranscript(speakers)
        let context = recording.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let known = speakers.enumerated().compactMap { i, label -> String? in
            let mark = SummaryNames.marker(i)
            if let name = recording.speakerNames[label] { return "\(mark) is \(name)." }
            return label == LiveTranscriber.youLabel ? "\(mark) is the person who made this recording." : nil
        }
        let contextBlock = (known.isEmpty ? "" : "\n" + known.joined(separator: " ") + "\n")
            + (context.isEmpty ? "" : "\nContext from the person who recorded this:\n\(context)\n")

        if transcript.count <= maxCharsPerRequest {
            let user = """
            \(template.instructions)
            \(contextBlock)
            Transcript of "\(recording.title)" (\(Recording.clock(recording.duration))):
            <transcript>
            \(transcript)
            </transcript>
            """
            return try await client.chat(model: model, system: Self.systemPrompt, user: user, onText: onProgress)
        }

        // Long recording: take notes on each part, then write the final notes from those.
        let parts = Self.split(transcript, maxChars: maxCharsPerRequest)
        var partNotes: [String] = []
        for (i, part) in parts.enumerated() {
            try Task.checkCancellation()
            await onProgress("_Reading part \(i + 1) of \(parts.count)…_")
            let user = """
            This is part \(i + 1) of \(parts.count) of a long transcript. Write detailed notes on this part only: topics, facts, decisions, action items with owners, and open questions. Keep the timestamps of key moments.
            \(contextBlock)
            <transcript_part>
            \(part)
            </transcript_part>
            """
            partNotes.append(try await client.chat(model: model, system: Self.systemPrompt, user: user, onText: { _ in }))
        }
        let user = """
        \(template.instructions)
        \(contextBlock)
        The recording "\(recording.title)" (\(Recording.clock(recording.duration))) was too long to read at once, so here are notes on each part in order. Write the final notes from them.
        \(partNotes.enumerated().map { "<part n=\"\($0.offset + 1)\">\n\($0.element)\n</part>" }.joined(separator: "\n"))
        """
        return try await client.chat(model: model, system: Self.systemPrompt, user: user, onText: onProgress)
    }

    static func split(_ text: String, maxChars: Int) -> [String] {
        var parts: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if current.count + line.count + 1 > maxChars, !current.isEmpty {
                parts.append(current)
                current = ""
            }
            current += line + "\n"
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }
}

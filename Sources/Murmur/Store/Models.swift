import Foundation

/// One line of a transcript: who spoke, when, and what they said.
struct TranscriptSegment: Codable, Identifiable, Hashable {
    var id = UUID()
    var speaker: String
    var start: TimeInterval
    var end: TimeInterval
    var text: String
}

/// Which engine separates voices ("Speaker 1", "Speaker 2"…) in the standard pass.
enum SpeakerEngine: String, Codable, CaseIterable, Identifiable {
    case standard    // pyannote (FluidAudio offline pipeline)
    case nemotron    // NVIDIA Nemotron 3 Diarization (FluidAudio, up to 8 speakers)
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: return "Standard"
        case .nemotron: return "Nemotron 3 (more accurate)"
        }
    }
}

/// Who is on which audio source while recording.
enum RecordingMode: String, Codable, CaseIterable, Identifiable {
    /// You on the microphone; everyone else comes through the Mac's audio (Teams, Zoom…).
    case call
    /// Several people around this Mac share its microphone; no call audio is recorded.
    case room
    var id: String { rawValue }
    var title: String {
        switch self {
        case .call: return "Call"
        case .room: return "In the room"
        }
    }
    var detail: String {
        switch self {
        case .call: return "You on the microphone, the others through the call's audio"
        case .room: return "Several people share this Mac's microphone"
        }
    }
    var systemImage: String {
        switch self {
        case .call: return "headphones"
        case .room: return "person.3.fill"
        }
    }
}

/// Per-recording processing choices. New recordings copy the defaults from Settings.
struct ProcessingOptions: Codable, Hashable {
    /// After the standard transcript, run the whole meeting through the audio model
    /// on your llama.cpp server (e.g. Nemotron 3.5 Transcribe) for better text and speakers.
    var accuratePass: Bool = false
    var speakerEngine: SpeakerEngine = .standard
}

enum TranscriptVersion: String, Codable, CaseIterable, Identifiable {
    case standard, accurate
    var id: String { rawValue }
}

/// A folder in the library.
struct Folder: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
}

enum RecordingStatus: String, Codable {
    case recording
    case transcribing
    case summarizing
    case refining      // the accurate pass on the llama.cpp audio model
    case ready
    case failed
}

struct Recording: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var createdAt = Date()
    var duration: TimeInterval = 0
    var status: RecordingStatus = .recording
    var templateID: UUID?
    var notes: String = ""
    /// Standard transcript (Parakeet on this Mac).
    var segments: [TranscriptSegment] = []
    /// Transcript from the audio model on the llama.cpp server, when that pass ran.
    var accurateSegments: [TranscriptSegment]?
    var accurateModel: String?
    /// The audio model's raw output, for checking how it marked speakers.
    var accurateRaw: String?
    /// Which transcript is shown and summarized.
    var preferredVersion: TranscriptVersion = .accurate
    var options = ProcessingOptions()
    var folderID: UUID?
    /// When the microphone owner spoke ([start, end] pairs), to find "You" in the accurate pass.
    var micSpeechRanges: [[Double]]?
    var summary: String = ""
    var summaryModel: String?
    /// The voice label behind each marker in `summary`: {S1} is the first (see SummaryNames).
    var summarySpeakers: [String]?
    /// Names given to voices. Segments keep their own label ("Speaker 2"), so names and colors
    /// survive a new pass and also reach the summary.
    var speakerNames: [String: String] = [:]
    /// Set while the recording waits in the accurate pass queue.
    var queuedForAccurate: Date?
    var errorMessage: String?
    /// Seconds between the start of the recording and the first audio of each track.
    var micOffset: TimeInterval = 0
    var systemOffset: TimeInterval = 0
    var hasMicAudio = false
    var hasSystemAudio = false
    /// Imported files keep their original name here.
    var importedFileName: String?
    var keepAudio = true
    /// How the recording was made: one person on the mic plus call audio, or a shared mic.
    var mode: RecordingMode = .call

    init(title: String) { self.title = title }

    // Decoding tolerates files written by older versions (missing keys get defaults).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ d: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? d }
        id = v(.id, UUID()); title = v(.title, "Recording"); createdAt = v(.createdAt, Date())
        duration = v(.duration, 0); status = v(.status, .ready); templateID = v(.templateID, nil as UUID?)
        notes = v(.notes, ""); segments = v(.segments, []); accurateSegments = v(.accurateSegments, nil as [TranscriptSegment]?)
        accurateModel = v(.accurateModel, nil as String?); accurateRaw = v(.accurateRaw, nil as String?); preferredVersion = v(.preferredVersion, .accurate)
        options = v(.options, ProcessingOptions()); folderID = v(.folderID, nil as UUID?)
        micSpeechRanges = v(.micSpeechRanges, nil as [[Double]]?)
        summary = v(.summary, ""); summaryModel = v(.summaryModel, nil as String?); errorMessage = v(.errorMessage, nil as String?)
        summarySpeakers = v(.summarySpeakers, nil as [String]?); speakerNames = v(.speakerNames, [:])
        queuedForAccurate = v(.queuedForAccurate, nil as Date?)
        micOffset = v(.micOffset, 0); systemOffset = v(.systemOffset, 0); hasMicAudio = v(.hasMicAudio, false)
        hasSystemAudio = v(.hasSystemAudio, false); importedFileName = v(.importedFileName, nil as String?); keepAudio = v(.keepAudio, true)
        mode = v(.mode, hasSystemAudio ? .call : .room)
    }

    /// The transcript in use: the accurate one when it exists and is preferred.
    var activeSegments: [TranscriptSegment] {
        if preferredVersion == .accurate, let a = accurateSegments, !a.isEmpty { return a }
        return segments
    }
    var micSpeech: [ClosedRange<TimeInterval>] {
        (micSpeechRanges ?? []).compactMap { $0.count == 2 && $0[1] >= $0[0] ? $0[0]...$0[1] : nil }
    }
    var hasAccurate: Bool { !(accurateSegments ?? []).isEmpty }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }
}

/// Instructions given to the summary model. Built-ins can be edited and reset.
struct SummaryTemplate: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var instructions: String
    var isBuiltIn = false

    static let meetingID = UUID(uuidString: "6A1B2C3D-0000-4000-8000-000000000001")!
    static let clientID = UUID(uuidString: "6A1B2C3D-0000-4000-8000-000000000002")!
    static let interviewID = UUID(uuidString: "6A1B2C3D-0000-4000-8000-000000000003")!
    static let standupID = UUID(uuidString: "6A1B2C3D-0000-4000-8000-000000000004")!

    static let builtIns: [SummaryTemplate] = [
        SummaryTemplate(
            id: meetingID, name: "Meeting",
            instructions: """
            Write meeting notes with these sections:
            ## Overview — three to five sentences on what the meeting was about and where it landed.
            ## Key points — the main topics discussed, as bullets.
            ## Decisions — every decision that was made. Write "None recorded" if there were none.
            ## Action items — a checklist ("- [ ] owner: task, due date if mentioned").
            """, isBuiltIn: true),
        SummaryTemplate(
            id: clientID, name: "Client call",
            instructions: """
            Write notes on this client call with these sections:
            ## Context — who was on the call and why.
            ## Client needs and concerns — what the client wants, worries about, or pushed back on.
            ## Commitments — what each side promised, with the person who promised it.
            ## Decisions
            ## Next steps — a checklist with owners and dates where they were mentioned.
            """, isBuiltIn: true),
        SummaryTemplate(
            id: interviewID, name: "Interview",
            instructions: """
            Write notes on this interview with these sections:
            ## Summary — a short paragraph.
            ## Questions and answers — each main question with the gist of the answer.
            ## Insights — notable facts, opinions, or quotes from the interviewee (quote exactly).
            ## Follow-ups
            """, isBuiltIn: true),
        SummaryTemplate(
            id: standupID, name: "Quick recap",
            instructions: """
            Write a short recap: one paragraph of what happened, then a bulleted list of action items with owners. Keep it under 150 words.
            """, isBuiltIn: true),
    ]
}

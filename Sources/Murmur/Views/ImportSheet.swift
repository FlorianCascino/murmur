import SwiftUI
import UniformTypeIdentifiers

/// Shown after choosing or dropping audio files: how to transcribe and summarize them.
struct ImportSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let urls: [URL]

    @State private var title = ""
    @State private var folderID: UUID?
    @State private var templateID = Prefs.defaultTemplateID
    @State private var engine = Prefs.defaultSpeakerEngine
    @State private var accurate = Prefs.defaultAccuratePass
    @State private var summarize = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "waveform.badge.plus")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(urls.count == 1 ? "Upload audio" : "Upload \(urls.count) audio files").font(.title3.weight(.semibold))
                    Text("Murmur transcribes on this Mac, separates the speakers and writes the summary with your llama.cpp model.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(urls, id: \.self) { url in
                    Label(url.lastPathComponent, systemImage: "doc.richtext")
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))

            Form {
                if urls.count == 1 {
                    TextField("Title", text: $title, prompt: Text(urls[0].deletingPathExtension().lastPathComponent))
                }
                Picker("Folder", selection: $folderID) {
                    Text("No folder").tag(UUID?.none)
                    ForEach(state.folders) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                Picker("Speaker separation", selection: $engine) {
                    ForEach(SpeakerEngine.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Accurate pass with the audio model", isOn: $accurate)
                if accurate {
                    Text(Prefs.accurateEngine == .nemotron ? NemotronTranscribe.shared.summary
                         : Prefs.transcriptionModel.isEmpty
                         ? "No audio model chosen yet (Settings › Transcription); the server's own model is used."
                         : "Model: \(Prefs.transcriptionModel)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Write a summary afterwards", isOn: $summarize)
                if summarize {
                    Picker("Template", selection: $templateID) {
                        ForEach(state.templates) { Text($0.name).tag($0.id) }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(urls.count == 1 ? "Transcribe" : "Transcribe all") { start() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 480)
        .tint(Theme.accent)
        .onAppear {
            if case .folder(let f) = state.filter { folderID = f }
        }
    }

    private func start() {
        let opts = AppState.ImportOptions(
            title: urls.count == 1 ? title : nil,
            folderID: folderID,
            templateID: templateID,
            processing: ProcessingOptions(accuratePass: accurate, speakerEngine: engine),
            summarize: summarize)
        for url in urls { state.importAudio(url, options: opts) }
        dismiss()
    }
}

extension UTType {
    /// What can be uploaded: any audio or video file.
    static let murmurImportable: [UTType] = [.audio, .movie, .audiovisualContent]
}

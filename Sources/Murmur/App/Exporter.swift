import AppKit
import UniformTypeIdentifiers

enum Exporter {
    enum Kind { case summary, transcript, both }

    static func markdown(_ rec: Recording, kind: Kind) -> String {
        let df = DateFormatter()
        df.dateStyle = .long
        df.timeStyle = .short
        var out = "# \(rec.title)\n\n_\(df.string(from: rec.createdAt)) · \(Recording.clock(rec.duration))_\n\n"
        if kind != .transcript, !rec.summary.isEmpty { out += rec.summaryText + "\n\n" }
        if kind != .summary {
            if kind == .both { out += "---\n\n## Transcript\n\n" }
            out += rec.activeSegments.map { "**\(rec.displayName($0.speaker))** [\(Recording.clock($0.start))]: \($0.text)" }.joined(separator: "\n\n")
            out += "\n"
        }
        return out
    }

    @MainActor
    static func save(_ rec: Recording, kind: Kind) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText, .plainText]
        let suffix = kind == .transcript ? " transcript" : kind == .summary ? " summary" : ""
        panel.nameFieldStringValue = "\(rec.title)\(suffix).md".replacingOccurrences(of: "/", with: "-")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? markdown(rec, kind: kind).write(to: url, atomically: true, encoding: .utf8)
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

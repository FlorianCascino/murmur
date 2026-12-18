import SwiftUI

/// Small Markdown renderer for the summaries: headings, bullets, checkboxes,
/// numbered lists, and inline bold/italic/code/links.
struct MarkdownView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(markdown.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                line(raw)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func line(_ raw: String) -> some View {
        let indent = CGFloat(raw.prefix { $0 == " " }.count / 2) * 16
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.isEmpty {
            Spacer().frame(height: 4)
        } else if t.hasPrefix("### ") {
            inline(String(t.dropFirst(4))).font(.headline).padding(.top, 4)
        } else if t.hasPrefix("## ") {
            inline(String(t.dropFirst(3))).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accent).padding(.top, 10)
        } else if t.hasPrefix("# ") {
            inline(String(t.dropFirst(2))).font(.title2.weight(.bold)).padding(.top, 8)
        } else if t == "---" || t == "***" {
            Divider()
        } else if let rest = t.dropPrefix(["- [ ] ", "* [ ] "]) {
            bullet(Image(systemName: "square"), rest, indent)
        } else if let rest = t.dropPrefix(["- [x] ", "- [X] ", "* [x] "]) {
            bullet(Image(systemName: "checkmark.square"), rest, indent)
        } else if let rest = t.dropPrefix(["- ", "* ", "• "]) {
            bullet(Text("•"), rest, indent)
        } else if let r = t.range(of: #"^\d+[\.\)] "#, options: .regularExpression) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(t[r].trimmingCharacters(in: .whitespaces)).monospacedDigit()
                inline(String(t[r.upperBound...]))
            }
            .padding(.leading, indent)
        } else {
            inline(t).font(Theme.reading).lineSpacing(3)
        }
    }

    private func bullet(_ marker: some View, _ text: String, _ indent: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            marker.foregroundStyle(.secondary)
            inline(text).font(Theme.reading).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, indent)
    }

    private func inline(_ s: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let a = try? AttributedString(markdown: s, options: opts) { return Text(a) }
        return Text(s)
    }
}

private extension String {
    func dropPrefix(_ prefixes: [String]) -> String? {
        for p in prefixes where hasPrefix(p) { return String(dropFirst(p.count)) }
        return nil
    }
}

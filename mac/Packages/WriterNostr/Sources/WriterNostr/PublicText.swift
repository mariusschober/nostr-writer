import Foundation

/// The text of an article as it goes out. The author's file never changes.
public enum PublicText {
    /// Readers show the title above the text, so a first heading that only
    /// repeats it stays in the file and out of the article.
    public static func make(source: String, title: String) -> String {
        // "\r\n" is one Character, so every kind of line ending counts once.
        var lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)[...]
        dropBlankLines(&lines)
        guard let first = lines.popFirst(), !isIndentedCode(first) else { return source }
        let line = plain(first)
        if let heading = heading(in: line) {
            guard same(heading, title) else { return source }
        } else {
            guard let underline = lines.popFirst(), isUnderline(underline), same(line, title) else { return source }
        }
        dropBlankLines(&lines)
        guard let start = lines.first?.startIndex else { return "" }
        return String(source[start...])
    }

    private static func dropBlankLines(_ lines: inout ArraySlice<Substring>) {
        while let line = lines.first, line.allSatisfy({ $0.isWhitespace || $0 == "\u{FEFF}" }) { lines.removeFirst() }
    }

    private static func plain(_ line: Substring) -> String {
        line.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\u{FEFF}")))
    }

    private static func isIndentedCode(_ line: Substring) -> Bool { line.hasPrefix("    ") || line.hasPrefix("\t") }

    /// The words of `# Title` or `# Title #`; nil for any other line.
    private static func heading(in line: String) -> String? {
        guard line.hasPrefix("# ") || line.hasPrefix("#\t") else { return nil }
        var words = line.dropFirst().trimmingCharacters(in: .whitespaces)
        let closed = String(words.reversed().drop { $0 == "#" }.reversed())
        if closed.isEmpty || closed.last?.isWhitespace == true { words = closed.trimmingCharacters(in: .whitespaces) }
        return words
    }

    private static func isUnderline(_ line: Substring) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        return !line.isEmpty && line.allSatisfy { $0 == "=" }
    }

    private static func same(_ heading: String, _ title: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !title.isEmpty && (heading == title || withoutMarks(heading) == withoutMarks(title))
    }

    private static func withoutMarks(_ text: String) -> String { text.filter { !"*_`".contains($0) } }
}

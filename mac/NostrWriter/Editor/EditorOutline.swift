import Foundation
import WriterFoundation

/// One navigable outline entry derived from the document's Markdown structure.
///
/// The outline is a view of exact source: it never rewrites text and never
/// invents structure. Unsupported or malformed content is left as ordinary
/// editable source.
struct OutlineItem: Hashable, Sendable {
    let level: Int
    let title: String
    /// Exact scalar-aligned byte range of the heading's text in the source.
    let byteRange: ByteRange
}

/// The headings of a text: lines that begin with `#`, and lines underlined with
/// `===` or `---`. Where they are is known from the facts, so only the lines of
/// the headings themselves are read.
enum EditorOutline {
    static func items(in source: SourceSnapshot) -> [OutlineItem] {
        let text = Array(source.string.utf16)
        return items(TextFacts(text)) { Array(text[$0]) }
    }

    static func items(_ facts: TextFacts, read: (Range<Int>) -> [UInt16]) -> [OutlineItem] {
        facts.headings.compactMap { item($0, isMarked: facts.paragraphs[$0.paragraph].level > 0, read: read) }
    }

    static func first(_ facts: TextFacts, read: (Range<Int>) -> [UInt16]) -> OutlineItem? {
        facts.headings.first.flatMap { item($0, isMarked: facts.paragraphs[$0.paragraph].level > 0, read: read) }
    }

    private static func item(_ heading: TextFacts.Heading, isMarked: Bool, read: (Range<Int>) -> [UInt16]) -> OutlineItem? {
        let line = String(decoding: read(heading.location..<(heading.location + heading.length)), as: UTF16.self), scalars = line.unicodeScalars
        func trimmed(_ part: Substring.UnicodeScalarView) -> Substring.UnicodeScalarView {
            var part = part.drop { CharacterSet.whitespacesAndNewlines.contains($0) }
            while let last = part.last, CharacterSet.whitespacesAndNewlines.contains(last) { part.removeLast() }
            return part
        }
        var title = trimmed(scalars[...])
        if isMarked {
            title = trimmed(scalars.dropFirst(heading.level))
            // An optional closing run of signs.
            while title.last == "#" { title.removeLast() }
            title = trimmed(title)
        }
        let lower = heading.byte + line.utf8.distance(from: line.startIndex, to: title.startIndex), text = String(title)
        return (try? ByteRange(lowerBound: lower, upperBound: lower + text.utf8.count)).map { OutlineItem(level: heading.level, title: text, byteRange: $0) }
    }
}

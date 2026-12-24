import Foundation

/// A line the author leaves for the next time. It belongs to a place of the text
/// and never becomes part of it.
public struct NextLine: Codable, Equatable, Sendable {
    public var words: String
    /// UTF-16.
    public private(set) var place: Int
    public static let beginning = "Next: "

    public init?(_ words: String, at place: Int) {
        let line = words.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, line != Self.beginning.trimmingCharacters(in: .whitespaces) else { return nil }
        (self.words, self.place) = (String(line.prefix(400)), max(0, place))
    }

    public mutating func edited(_ span: EditSpan) {
        if place > span.oldEnd || place == span.oldEnd && span.oldEnd > span.start { place += span.newEnd - span.oldEnd } else { place = min(place, span.start) }
    }

    /// The first key hides the line. It is over once a sentence was finished
    /// behind its place; when everything is deleted again, it comes back.
    public enum State: Equatable, Sendable { case shown, hidden, over }

    /// - Parameter written: what stands now between the place and the caret
    public static func state(written: [UInt16]) -> State {
        guard written.contains(where: { $0 != 10 && $0 != 13 && $0 != 32 }) else { return written.isEmpty ? .shown : .hidden }
        let sentences = Sentences.ranges(in: written)
        guard let last = sentences.last else { return .hidden }
        return sentences.count > 1 || Sentences.ending(of: written[last]).isFinished ? .over : .hidden
    }
}

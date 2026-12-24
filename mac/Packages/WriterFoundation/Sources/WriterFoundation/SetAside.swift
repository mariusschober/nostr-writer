import Foundation

/// Passages that were taken out of a text and lie beside it.
public struct SetAside: Codable, Equatable, Sendable {
    public struct Passage: Codable, Equatable, Sendable, Identifiable {
        public enum How: String, Codable, Sendable { case parked, cut }
        public var id: UUID
        public var text: String
        public var when: Double
        public var how: How
        /// The sentence it followed.
        public var after: String?
        /// Where its words came from, if they weren't typed here.
        public var source: [SourceMark]?
        public init(id: UUID = UUID(), text: String, when: Double, how: How, after: String? = nil, source: [SourceMark]? = nil) {
            (self.id, self.text, self.when, self.how, self.after, self.source) = (id, text, when, how, after, source)
        }
    }
    public static let days = 30.0
    /// The newest first.
    public private(set) var passages: [Passage] = []
    public init() {}
    public init(_ passages: [Passage]) { self.passages = passages }
    public init(from decoder: any Decoder) throws { passages = try decoder.singleValueContainer().decode([Passage].self) }
    public func encode(to encoder: any Encoder) throws { var one = encoder.singleValueContainer(); try one.encode(passages) }

    /// What the author laid beside.
    public mutating func park(_ passage: Passage) { passages.insert(passage, at: 0) }

    /// What was cut or deleted in one go. It only stays if it is longer than one sentence.
    @discardableResult
    public mutating func cut(_ words: String, at now: Double, after: String? = nil, source: [SourceMark]? = nil) -> Bool {
        guard Self.isWorthKeeping(words), !passages.contains(where: { Self.same($0.text, words) }) else { return false }
        passages.insert(Passage(text: words, when: now, how: .cut, after: after, source: source), at: 0)
        return true
    }

    public static func isWorthKeeping(_ words: String) -> Bool { TextUnit.all(in: Array(words.utf16)).count > 1 }

    /// The words stand in the text again.
    @discardableResult
    public mutating func returned(_ words: String) -> Bool {
        guard let place = passages.firstIndex(where: { Self.same($0.text, words) }) else { return false }
        passages.remove(at: place)
        return true
    }

    @discardableResult
    public mutating func take(_ id: UUID) -> Passage? { passages.firstIndex { $0.id == id }.map { passages.remove(at: $0) } }
    public mutating func putBack(_ passage: Passage, at place: Int) { passages.insert(passage, at: min(max(place, 0), passages.count)) }

    /// What was cut goes by itself after thirty days. What was parked stays.
    @discardableResult
    public mutating func tidy(now: Double) -> Bool {
        let before = passages.count
        passages.removeAll { $0.how == .cut && now - $0.when > Self.days * 86_400 }
        return passages.count != before
    }

    /// Where a passage stood, as a place in the text: behind the sentence it followed, or nil.
    public static func place(of passage: Passage, in text: [UInt16]) -> Int? {
        guard let after = passage.after else { return 0 }
        let sought = Array(after.utf16)
        return TextUnit.all(in: text).first { text[$0.words].elementsEqual(sought) }?.words.upperBound
    }

    /// The sentence before a place.
    public static func sentence(before place: Int, in text: [UInt16]) -> String? {
        TextUnit.all(in: text).last { $0.words.upperBound <= place }.map { String(decoding: text[$0.words], as: UTF16.self) }
    }

    private static func same(_ one: String, _ other: String) -> Bool {
        one.trimmingCharacters(in: .whitespacesAndNewlines) == other.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

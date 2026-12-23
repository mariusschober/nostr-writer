import Foundation
import WriterFoundation

/// What belongs to a text and stands beside it: passages set aside, what the
/// author means just so, where words came from, the line for tomorrow.
///
/// Two of them join to the same result in any order and any number of times.
/// Things are only ever added; what is taken away leaves its name for a while.
public struct TextSide: Hashable, Sendable, Codable {
    public struct Later<Value: Hashable & Sendable & Codable>: Hashable, Sendable, Codable {
        public var at: Double, value: Value?
        public init(at: Double, _ value: Value?) { self.at = at; self.value = value }
        static func newer(_ one: Self?, _ other: Self?) -> Self? {
            guard let one, let other else { return one ?? other }
            if one.at != other.at { return one.at > other.at ? one : other }
            return TextSide.order(one, other) ? other : one
        }
    }

    public struct Passage: Hashable, Sendable, Codable {
        public var id: String, text: String, when: Double, how: String, after: String?
        public init(id: String, text: String, when: Double, how: String, after: String?) { (self.id, self.text, self.when, self.how, self.after) = (id, text, when, how, after) }
    }

    /// A stretch of the text, found again by how it begins and ends.
    public struct Source: Hashable, Sendable, Codable {
        public var kind: String, when: Double?, from: String?, link: String?
        public var head: String, tail: String
        /// Bytes from the beginning of `head` to the end of `tail`.
        public var length: Int
        public init(kind: String, when: Double?, from: String?, link: String?, words: some Collection<UInt8>) {
            (self.kind, self.when, self.from, self.link, length) = (kind, when, from, link, words.count)
            let bytes = Array(words)
            var end = min(Self.edge, bytes.count), start = max(0, bytes.count - Self.edge)
            while end < bytes.count, bytes[end] & 0xC0 == 0x80 { end -= 1 }
            while start < bytes.count, start > 0, bytes[start] & 0xC0 == 0x80 { start += 1 }
            head = String(decoding: bytes[..<end], as: UTF8.self); tail = String(decoding: bytes[start...], as: UTF8.self)
        }
        static let edge = 48

        /// Where it stands in these bytes, or nil.
        public func place(in text: [UInt8]) -> Range<Int>? {
            let head = Array(head.utf8), tail = Array(tail.utf8)
            guard length > 0, length <= text.count, !head.isEmpty, length >= max(head.count, tail.count) else { return nil }
            return text.withUnsafeBufferPointer { text in
                var at = 0
                while at + length <= text.count {
                    guard let next = text[at...(text.count - length)].firstIndex(of: head[0]) else { return nil }
                    if text[next..<(next + head.count)].elementsEqual(head), text[(next + length - tail.count)..<(next + length)].elementsEqual(tail) { return next..<(next + length) }
                    at = next + 1
                }
                return nil
            }
        }
    }

    public struct Line: Hashable, Sendable, Codable { public var words: String, place: Int; public init(words: String, place: Int) { self.words = words; self.place = place } }

    public var aside: [Passage] = []
    /// Passages that were used or thrown away, and when.
    public var asideGone: [String: Double] = [:]
    /// Fingerprints of what the author let be.
    public var meant: [String] = []
    public var sources: [Source] = []
    public var next: Later<Line>?
    /// UTF-16, as the page counts.
    public var caret: Later<Int>?
    /// How it was published: opaque here, written by the page Publish.
    public var article: Later<String>?
    /// Every event of this text that went out, as `kind:id`.
    public var published: [String] = []

    public init() {}

    private enum CodingKeys: String, CodingKey { case aside, asideGone, meant, sources, next, caret, article, published }
    public init(from decoder: any Decoder) throws {
        let one = try decoder.container(keyedBy: CodingKeys.self)
        func list<T: Decodable>(_ key: CodingKeys) throws -> [T] { try one.decodeIfPresent([T].self, forKey: key) ?? [] }
        aside = try list(.aside); meant = try list(.meant); sources = try list(.sources); published = try list(.published)
        asideGone = try one.decodeIfPresent([String: Double].self, forKey: .asideGone) ?? [:]
        next = try one.decodeIfPresent(Later<Line>.self, forKey: .next); caret = try one.decodeIfPresent(Later<Int>.self, forKey: .caret)
        article = try one.decodeIfPresent(Later<String>.self, forKey: .article)
    }
    public func encode(to encoder: any Encoder) throws {
        var one = encoder.container(keyedBy: CodingKeys.self)
        if !aside.isEmpty { try one.encode(aside, forKey: .aside) }
        if !asideGone.isEmpty { try one.encode(asideGone, forKey: .asideGone) }
        if !meant.isEmpty { try one.encode(meant, forKey: .meant) }
        if !sources.isEmpty { try one.encode(sources, forKey: .sources) }
        if !published.isEmpty { try one.encode(published, forKey: .published) }
        try one.encodeIfPresent(next, forKey: .next); try one.encodeIfPresent(caret, forKey: .caret); try one.encodeIfPresent(article, forKey: .article)
    }

    public func isSame(as other: TextSide) -> Bool { var one = self, two = other; one.caret = nil; two.caret = nil; return one == two }

    public func joined(with other: TextSide) -> TextSide {
        var out = TextSide()
        out.asideGone = asideGone.merging(other.asideGone, uniquingKeysWith: max)
        out.aside = Self.union(aside, other.aside, by: \.id).filter { out.asideGone[$0.id] == nil }.sorted { ($1.when, $0.id) < ($0.when, $1.id) }
        out.meant = Array(Set(meant).union(other.meant).sorted().prefix(2_000))
        out.sources = Array(Set(sources).union(other.sources)).sorted(by: Self.order)
        out.published = Set(published).union(other.published).sorted()
        out.next = .newer(next, other.next); out.caret = .newer(caret, other.caret); out.article = .newer(article, other.article)
        return out
    }

    /// Without what no longer stands in the text.
    func fitting(_ text: String) -> TextSide {
        guard !sources.isEmpty else { return self }
        let bytes = Array(text.utf8)
        var out = self
        out.sources = sources.filter { $0.place(in: bytes) != nil }
        return out
    }

    /// Names of what is gone are forgotten after thirty days, always at the same moment of the text's life and not of a Mac's.
    public mutating func tidy(now: Double) { asideGone = asideGone.filter { now - $0.value < 30 * 86_400 } }

    /// The same passage under one name, whatever the two sides say about it.
    private static func union(_ one: [Passage], _ other: [Passage], by id: (Passage) -> String) -> [Passage] {
        var all: [String: Passage] = [:]
        for passage in one + other { if let there = all[id(passage)], !order(there, passage) { continue }; all[id(passage)] = passage }
        return Array(all.values)
    }

    /// Any fixed order does, as long as every Mac has the same.
    static func order<T: Encodable>(_ one: T, _ other: T) -> Bool {
        let coder = JSONEncoder(); coder.outputFormatting = [.sortedKeys]
        return ((try? coder.encode(one)) ?? Data()).lexicographicallyPrecedes((try? coder.encode(other)) ?? Data())
    }
}

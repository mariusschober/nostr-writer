import Foundation
import WriterFoundation

/// What readers marked in an article and wrote about it. Their words are data:
/// checked, made plain and cut before anybody sees them.
public struct ReaderWord: Hashable, Sendable, Identifiable {
    public enum Kind: Sendable { case mark, comment }
    public let id: EventID
    public let kind: Kind
    public let author: NostrPublicKey
    public let createdAt: Int64
    public let text: String
    /// Words of the article it belongs to.
    public let words: String?
    /// The comment it answers.
    public let answers: EventID?

    public static let longest = 2_000

    init?(_ event: NostrEvent, address: String) {
        let kind: Kind
        switch event.kind {
        case 9802 where event.tags.contains(where: { $0.count > 1 && $0[0] == "a" && $0[1] == address }): kind = .mark
        case 1111 where event.tags.contains(where: { $0.count > 1 && $0[0] == "A" && $0[1] == address }): kind = .comment
        default: return nil
        }
        self.kind = kind; id = event.id; author = event.author; createdAt = event.createdAt
        let said = Self.plain(event.content)
        if kind == .mark {
            guard !said.isEmpty else { return nil }
            words = said
            text = Self.plain(event.tags.first { $0.count > 1 && $0[0] == "comment" }?[1] ?? "")
            answers = nil
        } else {
            guard !said.isEmpty else { return nil }
            text = said
            words = Self.quoted(said)
            let above = event.tags.first { $0.count > 1 && $0[0] == "e" }.flatMap { try? EventID(hex: $0[1]) }
            answers = event.tags.contains { $0.count > 1 && $0[0] == "k" && $0[1] == "1111" } ? above : nil
        }
    }

    /// Line ends stay, everything else that isn't a letter one sees goes.
    static func plain(_ text: String) -> String {
        var output = String.UnicodeScalarView(), count = 0
        for scalar in text.unicodeScalars {
            guard count < longest else { break }
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n", .format where scalar.value != 0x200D, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate: continue
            default: output.append(scalar); count += 1
            }
        }
        return String(output).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func quoted(_ text: String) -> String? {
        if let line = text.split(separator: "\n").first(where: { $0.hasPrefix(">") }) { return line.dropFirst().trimmingCharacters(in: .whitespaces) }
        for (open, close) in [("“", "”"), ("„", "“"), ("«", "»"), ("\"", "\"")] as [(Character, Character)] {
            if let start = text.firstIndex(of: open), let end = text[text.index(after: start)...].firstIndex(of: close), text.distance(from: start, to: end) > 8 {
                return text[text.index(after: start)..<end].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// Where marked words stand in the article, whatever its line ends and
    /// quotation marks are. UTF-16.
    public static func place(of words: String, in text: String) -> NSRange? {
        func plain(_ text: String) -> (units: [UInt16], places: [Int]) {
            var units: [UInt16] = [], places: [Int] = []
            for (place, unit) in text.utf16.enumerated() {
                switch unit {
                case 9, 10, 13, 32, 0xA0, 0x202F, 0x2028, 0x2029: if units.last != 32, !units.isEmpty { units.append(32); places.append(place) }
                case 0x2018, 0x2019: units.append(39); places.append(place)
                case 0x201C, 0x201D, 0x201E: units.append(34); places.append(place)
                case 0x200B, 0xFEFF, 0xAD: continue
                default: units.append(unit); places.append(place)
                }
            }
            return (units, places)
        }
        var needle = plain(words).units
        while needle.last == 32 { needle.removeLast() }
        let hay = plain(text)
        guard needle.count > 1, hay.units.count >= needle.count else { return nil }
        let first = needle[0]
        var index = 0
        while index + needle.count <= hay.units.count {
            if hay.units[index] == first, hay.units[index..<(index + needle.count)].elementsEqual(needle) {
                let start = hay.places[index], end = hay.places[index + needle.count - 1] + 1
                return NSRange(location: start, length: end - start)
            }
            index += 1
        }
        return nil
    }
}

public struct Readers: Sendable {
    let pool: RelayPool, identityID: UUID?, relays: [RelayURL]
    public init(pool: RelayPool, identityID: UUID?, relays: [RelayURL]) { self.pool = pool; self.identityID = identityID; self.relays = relays }

    /// Highlights and comments, the oldest first.
    public func words(for article: ArticleNote.Published) async -> [ReaderWord] {
        async let marks = pool.fetch(.init(kinds: [9802], tags: ["a": [article.address]], limit: 300), from: relays, identityID: identityID)
        async let comments = pool.fetch(.init(kinds: [1111], tags: ["A": [article.address]], limit: 300), from: relays, identityID: identityID)
        let events = await marks.events + comments.events
        return events.compactMap { ReaderWord($0, address: article.address) }.sorted { ($0.createdAt, $0.id.hex) < ($1.createdAt, $1.id.hex) }
    }

    public func names(of authors: Set<NostrPublicKey>) async -> [NostrPublicKey: String] {
        guard !authors.isEmpty else { return [:] }
        let found = await pool.fetch(.init(authors: authors.sorted { $0.hex < $1.hex }.prefix(300).map { $0 }, kinds: [0], limit: 600), from: relays, identityID: identityID)
        return People.names(in: found.events).mapValues(\.name)
    }

    /// The tags of an answer (NIP-22): the article above everything, then what is answered.
    public static func tags(answering word: ReaderWord, in article: ArticleNote.Published, relay: String?) -> [[String]] {
        let hint = relay ?? ""
        return [["A", article.address, hint], ["K", "30023"], ["P", article.author, hint],
                ["e", word.id.hex, hint, word.author.hex], ["k", word.kind == .mark ? "9802" : "1111"], ["p", word.author.hex, hint]]
    }
}

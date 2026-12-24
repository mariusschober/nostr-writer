import Foundation
import WriterFoundation

/// What the author has settled for publishing one text. It lies in the text's
/// side file and goes along to the author's other Macs.
public struct ArticleNote: Codable, Equatable, Sendable {
    public struct Published: Codable, Equatable, Sendable {
        public var author: String
        /// `d`: the address for life.
        public var identifier: String
        public var publishedAt: Int64
        /// Of the newest version that went out from here.
        public var createdAt: Int64
        public var event: String
        public var relays: [String]
        public var title: String
        public init(author: String, identifier: String, publishedAt: Int64, createdAt: Int64, event: String, relays: [String], title: String) {
            self.author = author; self.identifier = identifier; self.publishedAt = publishedAt; self.createdAt = createdAt
            self.event = event; self.relays = relays; self.title = title
        }
        public var address: String { "30023:\(author):\(identifier)" }
        /// The link that always leads to the newest version.
        public var link: String? {
            (try? NostrPublicKey(hex: author)).map { NIP19.naddr(identifier: identifier, author: $0, kind: 30023, relays: relays) }
        }
    }
    public struct Picture: Codable, Equatable, Sendable {
        public var sent: PublicText.Sent
        /// SHA-256 of the file on the Mac it was made from.
        public var source: String
        public init(sent: PublicText.Sent, source: String) { self.sent = sent; self.source = source }
    }
    public struct Cover: Codable, Equatable, Sendable {
        public var path: String
        public init(path: String) { self.path = path }
    }

    public var summary: String?
    public var topics: [String] = []
    public var cover: Cover?
    public var people: [String: PublicText.Person] = [:]
    /// By the path in the text, or the cover's.
    public var pictures: [String: Picture] = [:]
    /// Relays the author left out for this text.
    public var leftOut: [String] = []
    /// One for each name articles were published under.
    public var published: [Published] = []
    public init() {}

    public init?(_ text: String) {
        guard let note = try? JSONDecoder().decode(ArticleNote.self, from: Data(text.utf8)) else { return nil }
        self = note
    }
    public var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private enum CodingKeys: String, CodingKey { case summary, topics, cover, people, pictures, leftOut, published }
    public init(from decoder: any Decoder) throws {
        let one = try decoder.container(keyedBy: CodingKeys.self)
        summary = try one.decodeIfPresent(String.self, forKey: .summary)
        topics = try one.decodeIfPresent([String].self, forKey: .topics) ?? []
        cover = try one.decodeIfPresent(Cover.self, forKey: .cover)
        people = try one.decodeIfPresent([String: PublicText.Person].self, forKey: .people) ?? [:]
        pictures = try one.decodeIfPresent([String: Picture].self, forKey: .pictures) ?? [:]
        leftOut = try one.decodeIfPresent([String].self, forKey: .leftOut) ?? []
        published = try one.decodeIfPresent([Published].self, forKey: .published) ?? []
    }

    public func article(of author: String) -> Published? { published.last { $0.author == author } }
    public mutating func remember(_ article: Published) {
        published.removeAll { $0.author == article.author }
        published.append(article)
    }
}

/// An article as the relays have it.
public struct FoundArticle: Hashable, Sendable {
    public let identifier: String, title: String, summary: String, content: String
    public let createdAt: Int64, publishedAt: Int64
    public let event: EventID, author: NostrPublicKey, tags: [[String]]

    public init?(_ event: NostrEvent) {
        guard event.kind == 30023, let identifier = event.unsigned.uniqueTag("d") else { return nil }
        let metadata = ArticleMetadata(tags: event.tags)
        self.identifier = identifier; self.event = event.id; author = event.author; tags = event.tags
        title = RelayText.sanitized(metadata.title); summary = RelayText.sanitized(metadata.summary); content = event.content
        createdAt = event.createdAt
        publishedAt = event.unsigned.uniqueTag("published_at").flatMap { Int64($0) }.map { min($0, event.createdAt) } ?? event.createdAt
    }
}

public enum ArticleAddress {
    /// "Über das Hören" becomes `ueber-das-hoeren`, at most sixty letters.
    public static func readable(_ title: String) -> String {
        let written = ["ä": "ae", "ö": "oe", "ü": "ue", "ß": "ss", "æ": "ae", "ø": "oe", "å": "aa", "œ": "oe", "ł": "l", "đ": "d", "ð": "d", "þ": "th", "ı": "i"]
        var text = title.precomposedStringWithCanonicalMapping.lowercased().map { written[String($0)] ?? String($0) }.joined()
        #if !os(Linux)
        text = text.applyingTransform(.toLatin, reverse: false) ?? text
        #endif
        text = text.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var words: [String] = [], word = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "a"..."z", "0"..."9": word.unicodeScalars.append(scalar)
            case "'", "’", "ʼ", "`": continue
            default: if !word.isEmpty { words.append(word); word = "" }
            }
        }
        if !word.isEmpty { words.append(word) }
        var result = ""
        for word in words {
            let next = result.isEmpty ? word : result + "-" + word
            guard next.count <= 60 else { break }
            result = next
        }
        return result.isEmpty ? String((words.first ?? "").prefix(60)) : result
    }

    public static func random(_ count: Int = 4) -> String {
        let letters = Array("abcdefghijkmnpqrstuvwxyz23456789")
        return String(SecureRandom.bytes(count).map { letters[Int($0) % letters.count] })
    }
}

/// Asks the relays what is out there before anything is said to them.
public struct ArticlePlaces: Sendable {
    public enum Answer: Equatable, Sendable { case found(FoundArticle), nothing, silent(String) }
    public struct Look: Sendable {
        public let answers: [(relay: RelayURL, answer: Answer)]
        public var newest: FoundArticle? {
            answers.compactMap { if case .found(let one) = $0.answer { one } else { nil } }.max { ($0.createdAt, $1.event.hex) < ($1.createdAt, $0.event.hex) }
        }
        public var nobodyAnswered: Bool { answers.allSatisfy { if case .silent = $0.answer { true } else { false } } }
    }
    public enum Choice: Equatable, Sendable {
        case free(String)
        /// The author has another article there.
        case taken(String, FoundArticle?)
    }

    let pool: RelayPool, identityID: UUID?
    let author: NostrPublicKey, relays: [RelayURL]
    var patience: Duration = .seconds(4)

    public init(pool: RelayPool, identityID: UUID?, author: NostrPublicKey, relays: [RelayURL], patience: Duration = .seconds(4)) {
        self.pool = pool; self.identityID = identityID; self.author = author; self.relays = relays; self.patience = patience
    }

    /// Every relay answers for itself, and a slow one only for four seconds.
    private func ask(_ filter: RelayFilter) async -> [(relay: RelayURL, result: RelayQueryResult)] {
        await withTaskGroup(of: (Int, RelayQueryResult).self) { group in
            for (place, relay) in relays.enumerated() {
                group.addTask { [pool, identityID, patience] in
                    let session = await pool.session(for: relay, identityID: identityID)
                    let query = Task { await session.fetch(filter) }
                    let clock = Task { if (try? await Task.sleep(for: patience)) != nil { query.cancel() } }
                    let result = await query.value
                    clock.cancel()
                    return (place, result)
                }
            }
            var results: [Int: RelayQueryResult] = [:]
            for await (place, result) in group { results[place] = result }
            return relays.enumerated().map { ($0.element, results[$0.offset] ?? .init()) }
        }
    }

    public func look(at identifier: String) async -> Look {
        let answers = await ask(.init(authors: [author], kinds: [30023], identifiers: [identifier], limit: 10))
        return Look(answers: answers.map { relay, result in
            if let newest = Self.newest(result.events)[identifier] { return (relay, .found(newest)) }
            return (relay, result.isComplete ? .nothing : .silent(result.problem ?? ""))
        })
    }

    /// The author's articles, the newest version of each, the latest first.
    public func own() async -> (articles: [FoundArticle], isComplete: Bool) {
        let answers = await ask(.init(authors: [author], kinds: [30023], limit: 500))
        let articles = Self.newest(answers.flatMap(\.result.events)).values.filter { !$0.content.isEmpty }
        return (articles.sorted { ($0.createdAt, $0.identifier) > ($1.createdAt, $1.identifier) }, answers.contains { $0.result.isComplete })
    }

    private static func newest(_ events: [NostrEvent]) -> [String: FoundArticle] {
        let byID = Dictionary(events.map { ($0.id, $0) }, uniquingKeysWith: { one, _ in one })
        var result: [String: FoundArticle] = [:]
        for winner in ReplaceableOrdering.resolve(events.compactMap(\.replaceable)).values {
            if let article = byID[winner.eventID].flatMap(FoundArticle.init) { result[article.identifier] = article }
        }
        return result
    }

    /// An address for a new article. The same one would silently replace
    /// another article, so the relays are asked first.
    /// - Parameter known: addresses this Mac knows of, also those still on their way.
    public func address(for title: String, known: Set<String> = [], asNew: Bool = false) async -> Choice {
        let base = ArticleAddress.readable(title)
        guard !base.isEmpty else { return .free("text-" + ArticleAddress.random(6)) }
        guard asNew else {
            let look = await look(at: base)
            if let there = look.newest { return .taken(base, there) }
            if known.contains(base) { return .taken(base, nil) }
            return .free(look.nobodyAnswered ? base + "-" + ArticleAddress.random() : base)
        }
        let names = (2...30).map { "\(base)-\($0)" }
        let answers = await ask(.init(authors: [author], kinds: [30023], identifiers: names, limit: 100))
        guard answers.contains(where: { $0.result.isComplete }) else { return .free(base + "-" + ArticleAddress.random()) }
        let taken = known.union(answers.flatMap(\.result.events).compactMap { $0.unsigned.uniqueTag("d") })
        return .free(names.first { !taken.contains($0) } ?? base + "-" + ArticleAddress.random())
    }

    /// Which of the author's articles a text without a record most likely is:
    /// at least half of the published sentences stand in it.
    public static func likely(_ content: String, among articles: [FoundArticle]) -> FoundArticle? {
        let here = Set(sentences(content))
        guard !here.isEmpty else { return nil }
        var best: (share: Double, article: FoundArticle)?
        for article in articles {
            let there = sentences(article.content)
            guard !there.isEmpty else { continue }
            let share = Double(there.count { here.contains($0) }) / Double(there.count)
            if share >= 0.5, share > best?.share ?? 0 { best = (share, article) }
        }
        return best?.article
    }

    private static func sentences(_ text: String) -> [String] {
        let units = Array(text.utf16)
        return TextUnit.all(in: units).map { String(decoding: units[$0.words], as: UTF16.self) }.filter { $0.contains(where: \.isLetter) }
    }
}

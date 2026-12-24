import Foundation
import WriterFoundation

/// What travels next to an article's text.
public struct ArticleMetadata: Codable, Hashable, Sendable {
    public var title: String
    public var summary: String
    public var topics: [String]
    public var imageURL: String

    public init(title: String = "", summary: String = "", topics: [String] = [], imageURL: String = "") {
        self.title = title; self.summary = summary; self.topics = topics; self.imageURL = imageURL
    }

    /// Splits what someone types: "#Writing, focus" becomes `writing` and `focus`.
    public static func topics(from text: String) -> [String] {
        var seen: Set<String> = []
        return text.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces).drop { $0 == "#" }.lowercased() }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public func validated() throws -> ArticleMetadata {
        var result = self
        result.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        result.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        result.imageURL = imageURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.title.isEmpty else { throw PublishError.titleMissing }
        if !result.imageURL.isEmpty {
            guard let url = URL(string: result.imageURL), url.scheme?.lowercased() == "https", url.host()?.isEmpty == false else { throw PublishError.imageNotHTTPS }
        }
        return result
    }

    var tags: [[String]] {
        var tags = [["title", title]]
        if !summary.isEmpty { tags.append(["summary", summary]) }
        if !imageURL.isEmpty { tags.append(["image", imageURL]) }
        return tags + topics.map { ["t", $0] }
    }

    init(tags: [[String]]) {
        func value(_ name: String) -> String { tags.first { $0.first == name && $0.count > 1 }?[1] ?? "" }
        self.init(title: value("title"), summary: value("summary"), topics: tags.filter { $0.first == "t" && $0.count > 1 }.map { $0[1] }, imageURL: value("image"))
    }
}

public enum PublishError: Error, Equatable, Sendable {
    case titleMissing, imageNotHTTPS, emptyText, noRelays, clockBehind, notReady
}

extension PublishError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .titleMissing: "Give the article a title first."
        case .imageNotHTTPS: "The cover image needs a web address that starts with https."
        case .emptyText: "There is no text to publish yet."
        case .notReady: "Something in the text has to be settled first. Look at the notes beside it."
        case .noRelays: "Choose at least one relay."
        case .clockBehind: "This Mac's clock is behind the last version you published. Check the date and time, then try again."
        }
    }
}

/// What this Mac remembers about one document's article under one identity.
public struct ArticleRecord: Codable, Hashable, Sendable {
    public var documentID: UUID
    public var location: String?
    public let identityID: UUID
    public let identifier: String
    public var publishedAt: Int64
    public var lastCreatedAt: Int64
    public var metadata: ArticleMetadata
    public var relays: [String]
    public var lastDigest: String
}

enum Clock {
    static let largestLead: Int64 = 300

    /// Strictly newer than the last version, but never dated into the future.
    static func next(after last: Int64?, now: Int64) throws -> Int64 {
        let time = max(now, (last ?? 0) + 1)
        guard time <= now + largestLead else { throw PublishError.clockBehind }
        return time
    }

    static func now() -> Int64 { Int64(Date().timeIntervalSince1970) }
}

/// NIP-65 and NIP-37 relay lists, and NIP-42 logins.
public enum RelayLists {
    /// The author's public write relays from a verified kind 10002 event.
    public static func writeRelays(_ event: NostrEvent) -> [RelayURL] {
        guard event.kind == 10002 else { return [] }
        return unique(event.tags.filter { $0.first == "r" && $0.count > 1 && ($0.count == 2 || $0[2] == "write") }.map { $0[1] })
    }

    static func privateList(_ relays: [RelayURL]) -> String {
        "[" + relays.map { "[\"relay\"," + CanonicalJSON.string($0.description) + "]" }.joined(separator: ",") + "]"
    }

    static func privateRelays(decrypted text: String) throws -> [RelayURL] {
        guard let items = try StrictJSONParser.parse(text.utf8).array else { throw NostrEventError.malformed("relay list") }
        return unique(items.compactMap { item in
            guard let tag = item.array, tag.count > 1, tag[0].string == "relay" else { return nil }
            return tag[1].string
        })
    }

    static func authentication(author: NostrPublicKey, relay: RelayURL, challenge: String, now: Int64) -> UnsignedEvent {
        UnsignedEvent(author: author, createdAt: now, kind: 22242, tags: [["relay", relay.description], ["challenge", challenge]], content: "")
    }

    private static func unique(_ texts: [String]) -> [RelayURL] {
        var seen: Set<RelayURL> = []
        return texts.prefix(100).compactMap { try? RelayURL(normalizing: $0) }.filter { seen.insert($0).inserted }
    }
}

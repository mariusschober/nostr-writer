import Foundation
import WriterFoundation

/// Finding the person behind an `@name`, asked only before publishing.
public enum People {
    public struct Known: Hashable, Sendable {
        public var key: NostrPublicKey
        public var relay: String?
        public var name: String?
        public var address: String?
    }

    /// Those the author follows (kind 3), with the relay named there.
    public static func followed(in events: [NostrEvent]) -> [Known] {
        guard let newest = ReplaceableOrdering.winner(of: events.filter { $0.kind == 3 }.compactMap(\.replaceable)),
              let event = events.first(where: { $0.id == newest.eventID }) else { return [] }
        var seen: Set<NostrPublicKey> = []
        return event.tags.filter { $0.first == "p" && $0.count > 1 }.prefix(5_000).compactMap { tag in
            guard let key = try? NostrPublicKey(hex: tag[1]), seen.insert(key).inserted else { return nil }
            let relay = tag.count > 2 ? (try? RelayURL(normalizing: tag[2]))?.description : nil
            let name = tag.count > 3 ? clean(tag[3]) : nil
            return Known(key: key, relay: relay, name: name)
        }
    }

    /// Names from kind 0, the newest of each person.
    public static func names(in events: [NostrEvent]) -> [NostrPublicKey: (name: String, address: String?)] {
        var result: [NostrPublicKey: (name: String, address: String?)] = [:]
        for (author, events) in Dictionary(grouping: events.filter { $0.kind == 0 }, by: \.author) {
            guard let name = NostrProfile.name(in: events) else { continue }
            let newest = ReplaceableOrdering.winner(of: events.compactMap(\.replaceable)).flatMap { one in events.first { $0.id == one.eventID } }
            let address = newest.flatMap { try? StrictJSONParser.parse($0.content.utf8) }?["nip05"]?.string.flatMap(clean)
            result[author] = (name, address)
        }
        return result
    }

    private static func clean(_ text: String) -> String? {
        let text = RelayText.sanitized(text).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : String(text.prefix(60))
    }

    /// Those whose name or address begins with what was typed come first.
    public static func matches(_ typed: String, in people: [Known], limit: Int = 6) -> [Known] {
        func plain(_ text: String) -> String { text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
        let typed = plain(typed.trimmingCharacters(in: .init(charactersIn: "@ ")))
        guard !typed.isEmpty else { return [] }
        return people.compactMap { person -> (Int, Known)? in
            let names = [person.name, person.address].compactMap { $0 }.map(plain)
            if names.contains(where: { $0.hasPrefix(typed) }) { return (0, person) }
            if names.contains(where: { $0.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(typed) } }) { return (1, person) }
            return names.contains { $0.contains(typed) } ? (2, person) : nil
        }.sorted { ($0.0, $0.1.name ?? "", $0.1.key.hex) < ($1.0, $1.1.name ?? "", $1.1.key.hex) }.prefix(limit).map(\.1)
    }

    /// An `npub`, an `nprofile` or a key in letters and digits.
    public static func person(from text: String) -> PublicText.Person? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch try? NIP19.decode(text) {
        case .publicKey(let key): return .init(key: key.hex)
        case .profile(let key, let relays): return .init(key: key.hex, relay: relays.lazy.compactMap { (try? RelayURL(normalizing: $0))?.description }.first)
        default: return nil
        }
    }

    /// `tomas@example.com`, asked at example.com (NIP-05).
    public static func find(address: String, web: any WebFetching = WebRequests()) async -> PublicText.Person? {
        let parts = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }),
              parts[1].contains("."), parts[1].allSatisfy({ $0.isLetter || $0.isNumber || "-.".contains($0) }),
              let url = URL(string: "https://\(parts[1])/.well-known/nostr.json?name=\(parts[0])"),
              let answer = try? await web.send(WebRequest(url)), answer.status == 200,
              let told = try? StrictJSONParser.parse(answer.body), let hex = told["names"]?[String(parts[0])]?.string?.lowercased(),
              let key = try? NostrPublicKey(hex: hex) else { return nil }
        let relay = told["relays"]?[hex]?.array?.lazy.compactMap { $0.string.flatMap { (try? RelayURL(normalizing: $0))?.description } }.first
        return .init(key: key.hex, relay: relay, name: parts[0] == "_" ? String(parts[1]) : String(parts[0]))
    }
}

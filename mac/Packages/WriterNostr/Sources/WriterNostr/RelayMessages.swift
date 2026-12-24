import Foundation
import WriterFoundation

/// What to ask a relay for.
public struct RelayFilter: Hashable, Sendable {
    public var ids: [EventID] = []
    public var authors: [NostrPublicKey] = []
    public var kinds: [Int] = []
    public var identifiers: [String] = []
    /// Other tags of one letter: any of the values will do.
    public var tags: [String: [String]] = [:]
    /// Seconds since 1970, both included.
    public var since: Int64?, until: Int64?
    public var limit: Int

    public init(ids: [EventID] = [], authors: [NostrPublicKey] = [], kinds: [Int] = [], identifiers: [String] = [], tags: [String: [String]] = [:],
                since: Int64? = nil, until: Int64? = nil, limit: Int) {
        self.ids = ids; self.authors = authors; self.kinds = kinds; self.identifiers = identifiers; self.tags = tags; self.since = since; self.until = until; self.limit = limit
    }

    var json: String {
        func list(_ values: [String]) -> String { "[" + values.map(CanonicalJSON.string).joined(separator: ",") + "]" }
        var parts: [String] = []
        if !ids.isEmpty { parts.append("\"ids\":" + list(ids.map(\.hex))) }
        if !authors.isEmpty { parts.append("\"authors\":" + list(authors.map(\.hex))) }
        if !kinds.isEmpty { parts.append("\"kinds\":[" + kinds.map(String.init).joined(separator: ",") + "]") }
        if !identifiers.isEmpty { parts.append("\"#d\":" + list(identifiers)) }
        for (name, values) in tags.sorted(by: { $0.key < $1.key }) { parts.append(CanonicalJSON.string("#" + name) + ":" + list(values)) }
        if let since { parts.append("\"since\":\(since)") }
        if let until { parts.append("\"until\":\(until)") }
        parts.append("\"limit\":\(limit)")
        return "{" + parts.joined(separator: ",") + "}"
    }

    /// A relay's word that an event matches is not enough.
    func matches(_ event: NostrEvent) -> Bool {
        (ids.isEmpty || ids.contains(event.id)) && (authors.isEmpty || authors.contains(event.author))
            && (kinds.isEmpty || kinds.contains(event.kind))
            && event.createdAt >= since ?? .min && event.createdAt <= until ?? .max
            && (identifiers.isEmpty || event.unsigned.uniqueTag("d").map(identifiers.contains) == true)
            && tags.allSatisfy { name, values in event.tags.contains { $0.count > 1 && $0[0] == name && values.contains($0[1]) } }
    }
}

enum RelayMessage: Sendable {
    case event(subscription: String, JSONValue)
    case ok(EventID, accepted: Bool, message: String)
    case endOfStored(String)
    case closed(String, message: String)
    case notice(String)
    case auth(challenge: String)

    init?(_ text: String) {
        guard let items = try? StrictJSONParser.parse(text.utf8).array, let verb = items.first?.string else { return nil }
        switch (verb, items.count) {
        case ("EVENT", 3...):
            guard let subscription = items[1].string else { return nil }
            self = .event(subscription: subscription, items[2])
        case ("OK", 3...):
            guard let hex = items[1].string, let id = try? EventID(hex: hex), let accepted = items[2].bool else { return nil }
            self = .ok(id, accepted: accepted, message: RelayText.sanitized(items.count > 3 ? items[3].string : nil))
        case ("EOSE", 2...):
            guard let subscription = items[1].string else { return nil }
            self = .endOfStored(subscription)
        case ("CLOSED", 2...):
            guard let subscription = items[1].string else { return nil }
            self = .closed(subscription, message: RelayText.sanitized(items.count > 2 ? items[2].string : nil))
        case ("NOTICE", 2...): self = .notice(RelayText.sanitized(items[1].string))
        case ("AUTH", 2...):
            guard let challenge = items[1].string, challenge.utf8.count <= 1024 else { return nil }
            self = .auth(challenge: challenge)
        default: return nil
        }
    }
}

/// Text a relay wrote ends up on screen, so it is made plain and short first.
enum RelayText {
    static func sanitized(_ text: String?) -> String {
        let scalars = (text ?? "").unicodeScalars.lazy.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate: false
            default: true
            }
        }
        var output = String.UnicodeScalarView()
        output.append(contentsOf: scalars.prefix(200))
        return String(output)
    }
}

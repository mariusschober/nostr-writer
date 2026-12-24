import Foundation

/// Why a relay did not take something, in the author's words where they are known.
public enum RelayReason: Equatable, Sendable {
    case tooLarge, login, payment, strangers, tooMany, other(String)

    public init(_ message: String) {
        let text = message.lowercased()
        let (kind, rest) = Self.parts(message)
        func says(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if says("too large", "too big", "too long", "max size", "max_message", "maximum size", "event size", "content length") { self = .tooLarge }
        else if says("payment", "paid", "invoice", "subscribe", "subscription") { self = .payment }
        else if kind == "auth-required" { self = .login }
        else if kind == "rate-limited" || says("too many", "too fast", "slow down", "rate limit") { self = .tooMany }
        else if kind == "restricted" || says("not allowed", "whitelist", "allowlist", "web of trust", "members only", "only accept", "not authorized", "not admitted") { self = .strangers }
        else { self = .other(rest) }
    }

    /// "blocked: no spam" is a word for machines and a sentence for people.
    private static func parts(_ message: String) -> (kind: String, rest: String) {
        guard let colon = message.firstIndex(of: ":"), message[..<colon].allSatisfy({ $0.isLetter || $0 == "-" }) else { return ("", message) }
        let rest = message[message.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return (message[..<colon].lowercased(), rest.isEmpty ? message : rest)
    }

    public func sentence(_ relay: String) -> String {
        switch self {
        case .tooLarge: "\(relay) did not take it: too large."
        case .login: "\(relay) only takes texts from people it knows."
        case .payment: "\(relay) wants to be paid first."
        case .strangers: "\(relay) only takes texts from people it knows."
        case .tooMany: "\(relay) had too many texts at once. The app tries again later."
        case .other(let words): words.isEmpty ? "\(relay) did not take it." : "\(relay) did not take it: “\(words)”."
        }
    }
}

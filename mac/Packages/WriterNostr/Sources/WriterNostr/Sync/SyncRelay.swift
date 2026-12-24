import Foundation
import WriterFoundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A relay that keeps the author's texts, and how one gets in there.
public struct SyncRelay: Codable, Hashable, Sendable, Identifiable {
    public enum Login: String, Codable, Sendable, CaseIterable {
        case none, library
        /// The relay learns whose texts these are. Only after the author agreed.
        case name, both
        public var namesAuthor: Bool { self == .name || self == .both }
    }
    public var address: String
    public var login: Login
    public var size: Shelf.Size
    public var id: String { address }
    public init(address: String, login: Login = .none, size: Shelf.Size = .init()) { self.address = address; self.login = login; self.size = size }
    public var url: RelayURL? { RelaySettings.urls([address]).first }
    /// "relay.example"
    public var host: String { url.flatMap { try? $0.asURL().host() } ?? address }
}

/// What a relay says about itself (NIP-11), as far as it matters here.
public struct RelayFacts: Equatable, Sendable {
    public var name: String?
    public var messageLimit: Int?, contentLimit: Int?, pageLimit: Int?, futureLimit: Int?
    public var needsLogin = false, needsPayment = false
    /// Its clock minus this Mac's, in seconds.
    public var ahead: Double?
    public init() {}

    public init(_ data: Data, date: Date?, now: Date = Date()) {
        self.init()
        ahead = date.map { $0.timeIntervalSince(now) }
        guard let json = try? StrictJSONParser.parse(data, limits: StrictJSONLimits(bytes: 1 << 18, depth: 12, items: 5_000)) else { return }
        name = json["name"]?.string.map { String(RelayText.sanitized($0).prefix(60)) }
        let limits = json["limitation"]
        func number(_ key: String) -> Int? { limits?[key]?.integer.flatMap { $0 > 0 ? Int(clamping: $0) : nil } }
        messageLimit = number("max_message_length"); contentLimit = number("max_content_length"); pageLimit = number("max_limit"); futureLimit = number("created_at_upper_limit")
        needsLogin = limits?["auth_required"]?.bool ?? false; needsPayment = limits?["payment_required"]?.bool ?? false
    }

    /// The largest pieces that fit through here. Sealed they are a third larger, with an envelope around.
    public var size: Shelf.Size? {
        var size: Shelf.Size? = Shelf.Size()
        while let one = size {
            // Room for the padding of NIP-44: eight steps between two powers of two.
            let content = (one.most + one.most / 4 + 200) * 4 / 3
            if content <= contentLimit ?? .max, content + 1_000 <= messageLimit ?? .max { return one }
            size = one.smaller
        }
        return nil
    }
}

public protocol RelayAsking: Sendable { func facts(of relay: RelayURL) async -> RelayFacts? }

public struct RelayInformation: RelayAsking {
    public init() {}
    public func facts(of relay: RelayURL) async -> RelayFacts? {
        guard let url = try? relay.asURL(), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = parts.scheme == "ws" ? "http" : "https"
        guard let page = parts.url else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCache = nil; configuration.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: page)
        request.setValue("application/nostr+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request), let response = response as? HTTPURLResponse, data.count < 1 << 18 else { return nil }
        let reader = DateFormatter()
        reader.locale = Locale(identifier: "en_US_POSIX"); reader.timeZone = TimeZone(identifier: "GMT"); reader.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return RelayFacts(response.statusCode == 200 ? data : Data(), date: response.value(forHTTPHeaderField: "Date").flatMap(reader.date))
    }
}

/// Signs a login with the author's name, if they allowed it for this relay.
public typealias NameLogin = @Sendable (RelayURL, String) async -> NostrEvent?

/// Connections as the library needs them.
public struct LibraryConnections: Sendable {
    let key: LibraryKey, transport: any RelayTransport, timing: RelayTiming, name: NameLogin?
    public init(key: LibraryKey, transport: any RelayTransport = WebSocketTransport(), timing: RelayTiming = .init(), name: NameLogin? = nil) { self.key = key; self.transport = transport; self.timing = timing; self.name = name }

    /// A login with a key that is at hand.
    public static func login(_ key: NostrSecretKey, _ relay: RelayURL, _ challenge: String) -> NostrEvent? {
        try? RelayLists.authentication(author: key.publicKey, relay: relay, challenge: challenge, now: Clock.now()).signed(with: key)
    }

    public func session(_ relay: RelayURL, _ login: SyncRelay.Login) -> RelaySession {
        guard login != .none else { return RelaySession(relay: relay, transport: transport, timing: timing) }
        return RelaySession(relay: relay, transport: transport, timing: timing, logins: { [key, name] relay, challenge in
            var out: [NostrEvent] = []
            if login != .name, let one = try? RelayLists.authentication(author: key.publicKey, relay: relay, challenge: challenge, now: Clock.now()).signed(with: key.signer) { out.append(one) }
            if login != .library, let one = await name?(relay, challenge) { out.append(one) }
            return out
        })
    }
}

/// Tries a relay before anything is promised: write, connect anew, read back, compare, delete.
public enum RelayTrial {
    public enum Outcome: Equatable, Sendable {
        case works(SyncRelay)
        /// It wants to know who is writing. The author decides.
        case wantsName
        case givesNothingBack, wantsPayment
        case refuses(String), unreachable(String)
        /// Seconds by which this Mac is ahead.
        case wrongClock(Double)
    }

    public static func run(_ address: String, _ connections: LibraryConnections, asking: any RelayAsking = RelayInformation(), mayUseName: Bool) async -> (Outcome, RelayFacts?) {
        guard let url = RelaySettings.urls([address]).first else { return (.unreachable("This isn’t the address of a relay."), nil) }
        let facts = await asking.facts(of: url)
        if let ahead = facts?.ahead, ahead < -600 { return (.wrongClock(-ahead), facts) }
        var size = facts?.size ?? .init(), last = Outcome.unreachable("It doesn’t answer.")
        for login in SyncRelay.Login.allCases {
            if login.namesAuthor, connections.name == nil { continue }
            if login.namesAuthor, !mayUseName { return (.wantsName, facts) }
            while true {
                let outcome = await attempt(url, address, login, size, connections, ahead: facts?.ahead ?? 0)
                switch outcome {
                case .works, .givesNothingBack, .unreachable: return (outcome, facts)
                case .refuses(let why):
                    last = outcome
                    if isTooLarge(why), let less = size.smaller { size = less; continue }
                    let isAboutPeople = ["auth-required", "restricted", "blocked"].contains { why.hasPrefix($0) }
                    if !isAboutPeople { return (facts?.needsPayment == true ? .wantsPayment : outcome, facts) }
                default: return (outcome, facts)
                }
                break
            }
        }
        return (facts?.needsPayment == true ? .wantsPayment : last, facts)
    }

    static func isTooLarge(_ why: String) -> Bool { let why = why.lowercased(); return why.contains("too large") || why.contains("too big") || why.contains("too long") || why.contains("size") }

    private static func attempt(_ url: RelayURL, _ address: String, _ login: SyncRelay.Login, _ size: Shelf.Size, _ connections: LibraryConnections, ahead: Double) async -> Outcome {
        let mac = Hex.encode(SecureRandom.bytes(8))
        // As large as anything that will ever go there.
        let words = Hex.encode(SecureRandom.bytes(size.most / 2)), item = LibraryItem.test(mac: mac, words: words)
        guard let event = try? item.event(connections.key, at: Clock.now() + Int64(min(0, ahead))) else { return .refuses("") }
        let first = connections.session(url, login)
        let answer = await first.publish(event)
        await first.shutDown()
        switch answer {
        case .accepted: break
        case .rejected(let why, _), .authenticationRequired(let why): return .refuses(why)
        case .unreachable(let why): return .unreachable(why)
        case .timedOut: return .unreachable("It doesn’t answer.")
        case .cancelled: return .unreachable("Stopped.")
        }
        let second = connections.session(url, login), filter = RelayFilter(authors: [connections.key.publicKey], kinds: [LibraryItem.kind], identifiers: [item.address(connections.key)], limit: 2)
        var back = await second.fetch(filter)
        // Some write a moment later than they answer.
        if back.events.isEmpty, back.isComplete { try? await Task.sleep(for: .seconds(1)); back = await second.fetch(filter) }
        let isBack = back.events.contains { $0.id == event.id && (try? LibraryItem($0, connections.key)) == item }
        if isBack, let gone = try? LibraryDeletion.event([item.address(connections.key)], connections.key, at: event.createdAt + 1) { _ = await second.publish(gone) }
        await second.shutDown()
        if isBack { return .works(SyncRelay(address: address, login: login, size: size)) }
        if let problem = back.problem, problem.hasPrefix("auth-required") || problem.hasPrefix("restricted") { return .refuses(problem) }
        return .givesNothingBack
    }
}

enum LibraryDeletion {
    /// Asks a relay to forget these drawers (NIP-09).
    static func event(_ addresses: [String], _ key: LibraryKey, at time: Int64) throws -> NostrEvent {
        try UnsignedEvent(author: key.publicKey, createdAt: time, kind: 5, tags: addresses.map { ["a", "\(LibraryItem.kind):\(key.publicKey.hex):\($0)"] } + [["k", "\(LibraryItem.kind)"]], content: "").signed(with: key.signer)
    }
}

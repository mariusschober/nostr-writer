import Foundation
import WriterFoundation
@testable import WriterNostr

/// A relay that behaves like the real ones, with all their habits: newest event
/// per address, filters, pages, open subscriptions, logins, deletions, limits.
actor HomeRelay: RelayTransport, RelayAsking {
    enum Mood { case fine, down, silent, loses, takesButKeepsNothing }
    var mood = Mood.fine
    /// Who may write and read. Empty: everybody.
    var guests: Set<String> = []
    var contentLimit = 65_535
    var ahead = 0.0
    /// Cuts the connection after so many more events.
    var cutsAfter: Int?
    private(set) var stored: [String: NostrEvent] = [:]
    private(set) var traffic: [String] = []
    private(set) var published = 0, connections = 0
    private var sockets: [ObjectIdentifier: Socket] = [:]

    func set(_ change: @Sendable (isolated HomeRelay) -> Void) { change(self) }
    func forget(where condition: @Sendable (NostrEvent) -> Bool) { stored = stored.filter { !condition($0.value) } }
    func put(_ event: NostrEvent) { stored[event.unsigned.uniqueTag("d") ?? event.id.hex] = event }

    nonisolated func facts(of relay: RelayURL) async -> RelayFacts? { await itsFacts }
    private var itsFacts: RelayFacts? { guard mood != .down else { return nil }; var one = RelayFacts(); one.ahead = ahead; return one }
    nonisolated func connect(to relay: RelayURL) async throws -> any RelayConnection { try await open() }

    private func open() throws -> Socket {
        guard mood != .down else { throw RelayTransportError.closed }
        connections += 1
        let socket = Socket(self)
        sockets[ObjectIdentifier(socket)] = socket
        if !guests.isEmpty { socket.deliver("[\"AUTH\",\"c\(connections)\"]") }
        return socket
    }
    func hangUp() { for socket in sockets.values { socket.close() }; sockets = [:] }
    func left(_ socket: Socket) { sockets[ObjectIdentifier(socket)] = nil }

    private func knows(_ socket: Socket) -> Bool { guests.isEmpty || guests.contains(socket.who) }

    func handle(_ text: String, _ socket: Socket) {
        traffic.append(text)
        guard mood != .silent, let message = try? StrictJSONParser.parse(text.utf8).array, let verb = message[0].string else { return }
        switch verb {
        case "AUTH", "EVENT":
            guard let event = try? NostrEvent(verifying: message[1]) else { return }
            func say(_ isTaken: Bool, _ why: String = "") { socket.deliver("[\"OK\",\"\(event.id.hex)\",\(isTaken),\(CanonicalJSON.string(why))]") }
            // Only the last login counts.
            if verb == "AUTH" { socket.who = event.author.hex; return say(true) }
            if !guests.isEmpty, !guests.contains(event.author.hex), !knows(socket) { return say(false, socket.who.isEmpty ? "auth-required: log in" : "restricted: not on the list") }
            guard event.content.utf8.count <= contentLimit else { return say(false, "error: content is too large: \(event.content.utf8.count), max is \(contentLimit)") }
            if let left = cutsAfter { cutsAfter = left > 1 ? left - 1 : nil; if left <= 1 { return hangUp() } }
            published += 1
            if mood == .loses || mood == .takesButKeepsNothing { return say(true) }
            if event.kind == 5 { for tag in event.tags where tag.first == "a" { stored[String(tag[1].split(separator: ":")[2])] = nil }; return say(true) }
            let address = event.unsigned.uniqueTag("d") ?? event.id.hex
            // "True" to an older one, and the newer one stays.
            if let there = stored[address], there.createdAt > event.createdAt { return say(true) }
            stored[address] = event
            say(true)
            for other in sockets.values where knows(other) { for (name, filter) in other.subscriptions where filter.matches(event) { other.deliver("[\"EVENT\",\"\(name)\",\(event.json)]") } }
        case "REQ":
            guard let name = message[1].string else { return }
            guard knows(socket) else { return socket.deliver("[\"CLOSED\",\"\(name)\",\"\(socket.who.isEmpty ? "auth-required: log in" : "restricted: not on the list")\"]") }
            func strings(_ key: String) -> [String] { message[2][key]?.array?.compactMap(\.string) ?? [] }
            let filter = RelayFilter(authors: strings("authors").compactMap { try? NostrPublicKey(hex: $0) }, kinds: message[2]["kinds"]?.array?.compactMap(\.integer).map(Int.init) ?? [], identifiers: strings("#d"),
                                     since: message[2]["since"]?.integer, until: message[2]["until"]?.integer, limit: Int(message[2]["limit"]?.integer ?? 500))
            for event in stored.values.filter(filter.matches).sorted(by: { ($1.createdAt, $0.id.hex) < ($0.createdAt, $1.id.hex) }).prefix(min(500, filter.limit)) { socket.deliver("[\"EVENT\",\"\(name)\",\(event.json)]") }
            socket.subscriptions[name] = filter
            socket.deliver("[\"EOSE\",\"\(name)\"]")
        case "CLOSE": socket.subscriptions[message[1].string ?? ""] = nil
        default: break
        }
    }

    final class Socket: RelayConnection, @unchecked Sendable {
        private let relay: HomeRelay, continuation: AsyncStream<String>.Continuation, lock = NSLock()
        private var iterator: AsyncStream<String>.Iterator, isClosed = false
        fileprivate var who = "", subscriptions: [String: RelayFilter] = [:]
        init(_ relay: HomeRelay) { self.relay = relay; let (messages, continuation) = AsyncStream<String>.makeStream(); self.continuation = continuation; iterator = messages.makeAsyncIterator() }
        func deliver(_ text: String) { continuation.yield(text) }
        func send(_ text: String) async throws { guard !lock.withLock({ isClosed }) else { throw RelayTransportError.closed }; await relay.handle(text, self) }
        func receive() async throws -> String { guard let next = await iterator.next() else { throw RelayTransportError.closed }; return next }
        func close() { lock.withLock { isClosed = true }; continuation.finish(); Task { [relay] in await relay.left(self) } }
    }
}

/// Several of them, by name.
struct HomeRelays: RelayTransport, RelayAsking {
    let all: [String: HomeRelay]
    init(_ names: String...) { all = Dictionary(uniqueKeysWithValues: names.map { ("wss://\($0).example", HomeRelay()) }) }
    subscript(_ name: String) -> HomeRelay { all["wss://\(name).example"]! }
    func connect(to relay: RelayURL) async throws -> any RelayConnection { guard let one = all[relay.description] else { throw RelayTransportError.closed }; return try await one.connect(to: relay) }
    func facts(of relay: RelayURL) async -> RelayFacts? { await all[relay.description]?.facts(of: relay) }
    var relays: [SyncRelay] { all.keys.sorted().map { SyncRelay(address: $0) } }
}

/// A folder of texts on one Mac, and its page.
actor TestLibrary: SyncedLibrary {
    var texts: [String: LibraryText] = [:]
    var isWriting = false, isOneWay = false
    /// The disk isn't there.
    var isPulledOut = false
    private var earlier: [String: Ancestors] = [:]
    private(set) var puts = 0
    func set(_ change: @Sendable (isolated TestLibrary) -> Void) { change(self) }
    func write(_ id: String, _ text: String, name: String? = nil) { if texts[id] == nil { texts[id] = LibraryText(id: id, name: name ?? "Text.md", text: text) } else { texts[id]!.text = text; if let name { texts[id]!.name = name } } }
    func numbers() -> [String] { isPulledOut ? [] : texts.keys.sorted() }
    func text(_ id: String) -> LibraryText? { isPulledOut ? nil : texts[id] }
    func put(_ version: SyncedVersion, of id: String, over before: LibraryText?) -> Bool {
        guard !isWriting, !isPulledOut, texts[id]?.text == before?.text || before == nil && texts[id]?.isInTrash == true else { return false }
        puts += 1
        var side = version.side; side.asideGone = [:]
        texts[id] = LibraryText(id: id, name: version.name, text: version.text, side: side, isInTrash: version.isInTrash)
        return true
    }
    func takesIn() -> Bool { !isOneWay }
    func ancestors(of id: String) -> any SyncAncestors { if let one = earlier[id] { return one }; let one = Ancestors(300); earlier[id] = one; return one }
    func card() -> (called: String, drive: String?) { ("Test’s MacBook", isOneWay ? "iCloud Drive" : nil) }
}

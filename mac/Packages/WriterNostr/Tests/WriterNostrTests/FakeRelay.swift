import Foundation
import WriterFoundation
@testable import WriterNostr

/// A relay inside the test process. Each behaviour is set before it is needed,
/// so races are arranged instead of hoped for.
actor FakeRelay {
    enum Answer: Sendable { case accept, reject(String), silence, drop, acceptAfter(Duration) }

    var answers: [Answer] = []
    var fallback: Answer = .accept
    var requiresLogin = false
    /// Takes a known author's event without a login, but answers a request only after one.
    var requiresLoginToRead = false
    /// An addressable event replaces the older one, as real relays do.
    var replaces = false
    /// Says yes and has nothing.
    var forgets = false
    /// How many connections it allows before it refuses. nil means no limit.
    var connectionLimit: (burst: Int, refill: Int, every: Duration)?
    private var bucket = 0
    private var bucketStart = ContinuousClock.now
    private(set) var refusedByLimit = 0
    var refusesConnections = false
    private(set) var received: [String] = []
    private(set) var connections = 0
    private(set) var stored: [EventID: NostrEvent] = [:]
    /// Sent before the stored events, to test what the client refuses.
    var injected: [String] = []
    var ignoresEndOfStored = false
    private var loggedIn: Set<Int> = []
    private var sockets: [Int: Socket] = [:]

    func set(_ change: @Sendable (isolated FakeRelay) -> Void) { change(self) }

    var eventsReceived: [String] { received.filter { $0.hasPrefix("[\"EVENT\"") } }

    func store(_ event: NostrEvent) { stored[event.id] = event }

    func open(_ socket: Socket) throws -> Int {
        guard !refusesConnections else { throw RelayTransportError.closed }
        if let limit = connectionLimit {
            while ContinuousClock.now - bucketStart >= limit.every { bucketStart = bucketStart + limit.every; bucket = max(0, bucket - limit.refill) }
            guard bucket < limit.burst else { refusedByLimit += 1; throw RelayTransportError.closed }
            bucket += 1
        }
        connections += 1
        sockets[connections] = socket
        if requiresLogin || requiresLoginToRead { socket.deliver("[\"AUTH\",\"challenge-\(connections)\"]") }
        return connections
    }

    private func keep(_ event: NostrEvent) {
        if replaces, let address = event.replaceable?.address {
            for old in stored.values where old.replaceable?.address == address && old.createdAt <= event.createdAt { stored[old.id] = nil }
        }
        stored[event.id] = event
    }

    func dropAll() { for socket in sockets.values { socket.close() }; sockets = [:] }

    func handle(_ text: String, from id: Int, socket: Socket) async {
        received.append(text)
        guard let message = try? StrictJSONParser.parse(text.utf8).array, let verb = message.first?.string else { return }
        switch verb {
        case "EVENT", "AUTH":
            guard let event = try? NostrEvent(verifying: message[1]) else { return }
            if verb == "AUTH" { loggedIn.insert(id); return socket.deliver("[\"OK\",\"\(event.id.hex)\",true,\"\"]") }
            if requiresLogin, !loggedIn.contains(id) { return socket.deliver("[\"OK\",\"\(event.id.hex)\",false,\"auth-required: log in\"]") }
            let answer = answers.isEmpty ? fallback : answers.removeFirst()
            switch answer {
            case .accept: if !forgets { keep(event) }; socket.deliver("[\"OK\",\"\(event.id.hex)\",true,\"\"]")
            case .reject(let reason): socket.deliver("[\"OK\",\"\(event.id.hex)\",false,\(CanonicalJSON.string(reason))]")
            case .silence: stored[event.id] = event
            case .drop: stored[event.id] = event; socket.close()
            case .acceptAfter(let delay):
                stored[event.id] = event
                Task { try? await Task.sleep(for: delay); socket.deliver("[\"OK\",\"\(event.id.hex)\",true,\"\"]") }
            }
        case "REQ":
            guard let subscription = message[1].string else { return }
            if requiresLogin || requiresLoginToRead, !loggedIn.contains(id) { return socket.deliver("[\"CLOSED\",\"\(subscription)\",\"auth-required: log in\"]") }
            for item in injected { socket.deliver("[\"EVENT\",\"\(subscription)\",\(item)]") }
            for event in stored.values.sorted(by: { $0.createdAt > $1.createdAt }) { socket.deliver("[\"EVENT\",\"\(subscription)\",\(event.json)]") }
            if !ignoresEndOfStored { socket.deliver("[\"EOSE\",\"\(subscription)\"]") }
        default: break
        }
    }

    final class Socket: RelayConnection, @unchecked Sendable {
        private let relay: FakeRelay
        private let messages: AsyncStream<String>
        private let continuation: AsyncStream<String>.Continuation
        private let lock = NSLock()
        private var iterator: AsyncStream<String>.Iterator
        private var isClosed = false
        fileprivate(set) var id = 0

        init(_ relay: FakeRelay) {
            self.relay = relay
            (messages, continuation) = AsyncStream.makeStream()
            iterator = messages.makeAsyncIterator()
        }
        func opened(as id: Int) { self.id = id }
        func deliver(_ text: String) { continuation.yield(text) }
        func send(_ text: String) async throws {
            guard !lock.withLock({ isClosed }) else { throw RelayTransportError.closed }
            await relay.handle(text, from: id, socket: self)
        }
        func receive() async throws -> String {
            for await message in messages { return message }
            throw RelayTransportError.closed
        }
        func close() { lock.withLock { isClosed = true }; continuation.finish() }
    }
}

struct FakeTransport: RelayTransport {
    let relays: [RelayURL: FakeRelay]
    func connect(to relay: RelayURL) async throws -> any RelayConnection {
        guard let fake = relays[relay] else { throw RelayTransportError.closed }
        let socket = FakeRelay.Socket(fake)
        socket.opened(as: try await fake.open(socket))
        return socket
    }
}

extension RelayURL {
    static func test(_ name: String) -> RelayURL { try! RelayURL(normalizing: "wss://\(name).example") }
}

extension RelayTiming {
    static var fast: RelayTiming {
        var timing = RelayTiming()
        timing.connect = .milliseconds(300); timing.acknowledgement = .milliseconds(300); timing.query = .milliseconds(400); timing.idle = .milliseconds(200)
        return timing
    }
}

func note(_ text: String, _ key: NostrSecretKey, kind: Int = 1, createdAt: Int64 = 1_700_000_000, tags: [[String]] = []) throws -> NostrEvent {
    try UnsignedEvent(author: key.publicKey, createdAt: createdAt, kind: kind, tags: tags, content: text).signed(with: key)
}

/// Waits for something another task does, and fails loudly instead of hanging.
func eventually(_ what: String, within limit: Duration = .seconds(5), _ condition: () async throws -> Bool) async throws {
    let end = ContinuousClock.now + limit
    while ContinuousClock.now < end {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw TimeoutError(what: what)
}
struct TimeoutError: Error, CustomStringConvertible { let what: String; var description: String { "Never happened: \(what)" } }

import Foundation
import WriterFoundation

/// One open socket. The session never sees which library is underneath.
public protocol RelayConnection: Sendable {
    func send(_ text: String) async throws
    /// Next text message. Throws once the socket is gone.
    func receive() async throws -> String
    func close()
}

public protocol RelayTransport: Sendable {
    func connect(to relay: RelayURL) async throws -> any RelayConnection
}

public enum RelayOutcome: Equatable, Sendable {
    case accepted(String)
    /// The relay answered no. `retryable` is true for a temporary refusal.
    case rejected(String, retryable: Bool)
    case authenticationRequired(String)
    case unreachable(String)
    case timedOut
    case cancelled
}

public struct RelayQueryResult: Sendable {
    public var events: [NostrEvent] = []
    /// True only when the relay said it had sent everything it stores.
    public var isComplete = false
    public var problem: String?
}

public struct RelayTiming: Sendable {
    public var connect: Duration = .seconds(10)
    public var acknowledgement: Duration = .seconds(8)
    public var query: Duration = .seconds(12)
    /// An unused socket is closed instead of being kept warm.
    public var idle: Duration = .seconds(30)
    public init() {}
}

/// Signs a relay's NIP-42 challenge, or returns `nil` when the author has not
/// approved identifying themselves to this relay.
public typealias RelayAuthenticator = @Sendable (_ relay: RelayURL, _ challenge: String) async -> NostrEvent?

/// Everything sent to and received from one relay.
///
/// Waiters are registered before anything is sent and are resolved exactly once,
/// whether by an answer, a deadline, a cancellation or a lost socket. Each socket
/// has a generation, and callbacks from an older one are ignored.
public actor RelaySession {
    public nonisolated let relay: RelayURL
    private let transport: any RelayTransport
    private let timing: RelayTiming
    private let authenticator: (@Sendable (RelayURL, String) async -> [NostrEvent])?

    private var generation = 0
    private var connection: (any RelayConnection)?
    private var connecting: Task<any RelayConnection, Error>?
    private var receiving: Task<Void, Never>?
    private var idling: Task<Void, Never>?
    private var isShutDown = false

    private struct Publication {
        let verb: String
        let event: NostrEvent
        var waiters: [UUID: CheckedContinuation<RelayOutcome, Never>]
        var deadline: Task<Void, Never>?
        var retriedAfterAuthentication = false
    }
    private struct Query {
        let filter: RelayFilter
        var result = RelayQueryResult()
        var seen: Set<EventID> = []
        let waiter: CheckedContinuation<RelayQueryResult, Never>
        var deadline: Task<Void, Never>?
        var retriedAfterAuthentication = false
    }
    private var publications: [EventID: Publication] = [:]
    private var queries: [String: Query] = [:]
    private struct Listener { let filter: RelayFilter, continuation: AsyncStream<NostrEvent>.Continuation; var retriedAfterAuthentication = false }
    private var listeners: [String: Listener] = [:]

    private var challenge: String?
    private var authentication: Task<Bool, Never>?

    public init(relay: RelayURL, transport: any RelayTransport, timing: RelayTiming = .init(), authenticator: RelayAuthenticator? = nil) {
        var logins: (@Sendable (RelayURL, String) async -> [NostrEvent])?
        if let authenticator { logins = { relay, challenge in if let one = await authenticator(relay, challenge) { [one] } else { [] } } }
        self.init(relay: relay, transport: transport, timing: timing, logins: logins)
    }

    /// Several logins go out one after the other. On some relays only the last one counts.
    public init(relay: RelayURL, transport: any RelayTransport, timing: RelayTiming = .init(), logins: (@Sendable (RelayURL, String) async -> [NostrEvent])?) {
        self.relay = relay; self.transport = transport; self.timing = timing; authenticator = logins
    }

    // MARK: Publishing

    /// Sends the exact event. Asking twice for the same id shares one attempt.
    public func publish(_ event: NostrEvent) async -> RelayOutcome { await publish(event, verb: "EVENT") }

    private func publish(_ event: NostrEvent, verb: String) async -> RelayOutcome {
        let waiter = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !isShutDown else { return continuation.resume(returning: .cancelled) }
                if publications[event.id] != nil {
                    publications[event.id]?.waiters[waiter] = continuation
                    return
                }
                publications[event.id] = Publication(verb: verb, event: event, waiters: [waiter: continuation])
                armPublication(event.id, after: timing.connect + timing.acknowledgement)
                Task { await self.transmit(event.id) }
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiter, of: event.id) }
        }
    }

    private func transmit(_ id: EventID) async {
        do {
            let connection = try await connected()
            guard let publication = publications[id] else { return }
            try await connection.send("[\"\(publication.verb)\"," + publication.event.json + "]")
            if publications[id] != nil { armPublication(id, after: timing.acknowledgement) }
        } catch {
            resolve(id, .unreachable(Self.explain(error)))
        }
    }

    private func armPublication(_ id: EventID, after delay: Duration) {
        publications[id]?.deadline?.cancel()
        publications[id]?.deadline = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            await self?.resolve(id, .timedOut)
        }
    }

    private func resolve(_ id: EventID, _ outcome: RelayOutcome) {
        guard let publication = publications.removeValue(forKey: id) else { return }
        publication.deadline?.cancel()
        for waiter in publication.waiters.values { waiter.resume(returning: outcome) }
        scheduleIdleClose()
    }

    private func cancelWaiter(_ waiter: UUID, of id: EventID) {
        guard let continuation = publications[id]?.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(returning: .cancelled)
        if publications[id]?.waiters.isEmpty == true { resolve(id, .cancelled) }
    }

    // MARK: Fetching

    /// Stored events that match the filter, each with a checked id and signature.
    public func fetch(_ filter: RelayFilter) async -> RelayQueryResult {
        let subscription = Hex.encode(SecureRandom.bytes(8))
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !isShutDown else { return continuation.resume(returning: .init(problem: "Cancelled")) }
                var query = Query(filter: filter, waiter: continuation)
                query.deadline = Task { [weak self, timing] in
                    guard (try? await Task.sleep(for: timing.query)) != nil else { return }
                    await self?.finish(subscription, problem: "The relay didn’t answer in time.", close: true)
                }
                queries[subscription] = query
                Task { await self.request(subscription) }
            }
        } onCancel: {
            Task { await self.finish(subscription, problem: "Cancelled", close: true) }
        }
    }

    private func request(_ subscription: String) async {
        do {
            let connection = try await connected()
            guard let query = queries[subscription] else { return }
            try await connection.send("[\"REQ\",\"\(subscription)\",\(query.filter.json)]")
        } catch {
            finish(subscription, problem: Self.explain(error), close: false)
        }
    }

    private func finish(_ subscription: String, problem: String?, close: Bool) {
        guard var query = queries.removeValue(forKey: subscription) else { return }
        query.deadline?.cancel()
        query.result.problem = problem
        query.result.isComplete = problem == nil
        query.waiter.resume(returning: query.result)
        if close, let connection { Task { try? await connection.send("[\"CLOSE\",\"\(subscription)\"]") } }
        scheduleIdleClose()
    }

    // MARK: Listening

    /// Events as they come in, stored ones first. Ends when the connection does.
    public func listen(_ filter: RelayFilter) async -> AsyncStream<NostrEvent> {
        let subscription = Hex.encode(SecureRandom.bytes(8))
        let (stream, continuation) = AsyncStream<NostrEvent>.makeStream()
        guard !isShutDown else { continuation.finish(); return stream }
        listeners[subscription] = Listener(filter: filter, continuation: continuation)
        continuation.onTermination = { [weak self] _ in Task { await self?.stopListening(subscription) } }
        await call(for: subscription)
        return stream
    }

    private func call(for subscription: String) async {
        do {
            let connection = try await connected()
            guard let listener = listeners[subscription] else { return }
            try await connection.send("[\"REQ\",\"\(subscription)\",\(listener.filter.json)]")
        } catch { stopListening(subscription) }
    }

    private func stopListening(_ subscription: String) {
        guard let listener = listeners.removeValue(forKey: subscription) else { return }
        listener.continuation.finish()
        if let connection { Task { try? await connection.send("[\"CLOSE\",\"\(subscription)\"]") } }
        scheduleIdleClose()
    }

    // MARK: Connection

    private func connected() async throws -> any RelayConnection {
        idling?.cancel()
        if let connection { return connection }
        if let connecting { return try await connecting.value }
        generation += 1
        let current = generation
        let task = Task { [transport, relay, timing] in
            try await withThrowingTaskGroup(of: (any RelayConnection).self) { group in
                group.addTask { try await transport.connect(to: relay) }
                group.addTask { try await Task.sleep(for: timing.connect); throw RelayTransportError.connectTimedOut }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        }
        connecting = task
        do {
            let opened = try await task.value
            guard current == generation, !isShutDown else { opened.close(); throw CancellationError() }
            connecting = nil
            connection = opened
            challenge = nil; authentication = nil
            receiving = Task { [weak self] in
                while true {
                    do {
                        let text = try await opened.receive()
                        guard let self else { return opened.close() }
                        await self.receive(text, generation: current)
                    } catch {
                        await self?.lose(generation: current, reason: Self.explain(error))
                        return
                    }
                }
            }
            return opened
        } catch {
            if current == generation { connecting = nil }
            throw error
        }
    }

    private func lose(generation lost: Int, reason: String) {
        guard lost == generation, connection != nil else { return }
        dropConnection()
        for id in Array(publications.keys) { resolve(id, .unreachable(reason)) }
        for subscription in Array(queries.keys) { finish(subscription, problem: reason, close: false) }
        for subscription in Array(listeners.keys) { stopListening(subscription) }
    }

    private func dropConnection() {
        generation += 1
        connection?.close(); connection = nil
        connecting?.cancel(); connecting = nil
        receiving?.cancel(); receiving = nil
        idling?.cancel(); idling = nil
        challenge = nil; authentication = nil
    }

    private func scheduleIdleClose() {
        guard publications.isEmpty, queries.isEmpty, listeners.isEmpty, connection != nil else { return }
        idling?.cancel()
        idling = Task { [weak self, timing] in
            guard (try? await Task.sleep(for: timing.idle)) != nil else { return }
            await self?.closeIfIdle()
        }
    }

    private func closeIfIdle() {
        if publications.isEmpty, queries.isEmpty, listeners.isEmpty { dropConnection() }
    }

    public func shutDown() {
        isShutDown = true
        dropConnection()
        for id in Array(publications.keys) { resolve(id, .cancelled) }
        for subscription in Array(queries.keys) { finish(subscription, problem: "Cancelled", close: false) }
        for subscription in Array(listeners.keys) { stopListening(subscription) }
    }

    // MARK: Receiving

    private func receive(_ text: String, generation source: Int) async {
        guard source == generation, let message = RelayMessage(text) else { return }
        switch message {
        case .ok(let id, let accepted, let message):
            guard publications[id] != nil else { return }
            // "duplicate:" means the relay has the event, whatever the flag says.
            if accepted || (message.hasPrefix("duplicate:") && publications[id]?.verb == "EVENT") { return resolve(id, .accepted(message)) }
            if message.hasPrefix("auth-required:"), publications[id]?.verb == "EVENT" {
                guard publications[id]?.retriedAfterAuthentication == false, authenticator != nil else {
                    return resolve(id, .authenticationRequired(message))
                }
                publications[id]?.retriedAfterAuthentication = true
                armPublication(id, after: timing.acknowledgement * 2)
                Task {
                    if await self.authenticate(generation: source) { await self.transmit(id) }
                    else { self.resolve(id, .authenticationRequired(message)) }
                }
                return
            }
            let temporary = ["rate-limited:", "error:"].contains { message.hasPrefix($0) }
            resolve(id, .rejected(message, retryable: temporary))
        case .event(let subscription, let value):
            if let listener = listeners[subscription] {
                if let event = try? NostrEvent(verifying: value), listener.filter.matches(event) { listener.continuation.yield(event) }
                return
            }
            guard let query = queries[subscription], let event = try? NostrEvent(verifying: value),
                  query.filter.matches(event), !query.seen.contains(event.id) else { return }
            queries[subscription]?.seen.insert(event.id)
            queries[subscription]?.result.events.append(event)
            // A relay that ignores the limit doesn't get to fill memory.
            if query.result.events.count + 1 >= query.filter.limit { finish(subscription, problem: nil, close: true) }
        case .endOfStored(let subscription):
            finish(subscription, problem: nil, close: true)
        case .closed(let subscription, let message):
            if let listener = listeners[subscription] {
                guard message.hasPrefix("auth-required:"), !listener.retriedAfterAuthentication, authenticator != nil else { return stopListening(subscription) }
                listeners[subscription]?.retriedAfterAuthentication = true
                Task { if await self.authenticate(generation: source) { await self.call(for: subscription) } else { self.stopListening(subscription) } }
                return
            }
            guard let query = queries[subscription] else { return }
            if message.hasPrefix("auth-required:"), !query.retriedAfterAuthentication, authenticator != nil {
                queries[subscription]?.retriedAfterAuthentication = true
                Task {
                    if await self.authenticate(generation: source) { await self.request(subscription) }
                    else { self.finish(subscription, problem: message, close: false) }
                }
                return
            }
            finish(subscription, problem: message.isEmpty ? "The relay closed the request." : message, close: false)
        case .auth(let challenge): self.challenge = challenge
        case .notice: break
        }
    }

    /// At most one authentication per socket, shared by everything that needs it.
    private func authenticate(generation source: Int) async -> Bool {
        guard source == generation else { return false }
        if let authentication { return await authentication.value }
        guard let challenge, let authenticator else { return false }
        let task = Task { [relay] in
            var isIn = false
            for event in await authenticator(relay, challenge) where Self.isAuthentication(event, relay: relay, challenge: challenge) {
                if case .accepted = await self.publish(event, verb: "AUTH") { isIn = true }
            }
            return isIn
        }
        authentication = task
        return await task.value
    }

    /// Guards against ever sending something else in place of a login.
    private static func isAuthentication(_ event: NostrEvent, relay: RelayURL, challenge: String) -> Bool {
        event.kind == 22242 && event.content.isEmpty
            && event.unsigned.uniqueTag("relay") == relay.description && event.unsigned.uniqueTag("challenge") == challenge
    }

    private static func explain(_ error: Error) -> String {
        if error is CancellationError { return "The connection was closed." }
        return RelayText.sanitized((error as? LocalizedError)?.errorDescription ?? (error as NSError).localizedDescription)
    }
}

public enum RelayTransportError: Error, Equatable, Sendable, LocalizedError {
    case connectTimedOut, closed, unsupportedMessage
    public var errorDescription: String? {
        switch self {
        case .connectTimedOut: "The relay didn’t answer in time."
        case .closed: "The relay closed the connection."
        case .unsupportedMessage: "The relay sent something that isn’t text."
        }
    }
}

/// Keeps one session per relay and identity, so a login never covers someone else.
public actor RelayPool {
    private struct Key: Hashable { let relay: RelayURL, identityID: UUID? }
    private let transport: any RelayTransport
    private let timing: RelayTiming
    private let authenticator: (@Sendable (UUID) -> RelayAuthenticator)?
    private var sessions: [Key: RelaySession] = [:]

    public init(transport: any RelayTransport, timing: RelayTiming = .init(), authenticator: (@Sendable (UUID) -> RelayAuthenticator)? = nil) {
        self.transport = transport; self.timing = timing; self.authenticator = authenticator
    }

    public func session(for relay: RelayURL, identityID: UUID?) -> RelaySession {
        let key = Key(relay: relay, identityID: identityID)
        if let session = sessions[key] { return session }
        let session = RelaySession(relay: relay, transport: transport, timing: timing, authenticator: identityID.flatMap { authenticator?($0) })
        sessions[key] = session
        return session
    }

    /// Asks every relay at once and keeps what verified.
    public func fetch(_ filter: RelayFilter, from relays: [RelayURL], identityID: UUID?) async -> (events: [NostrEvent], problems: [RelayURL: String]) {
        await withTaskGroup(of: (RelayURL, RelayQueryResult).self) { group in
            for relay in relays {
                let session = session(for: relay, identityID: identityID)
                group.addTask { (relay, await session.fetch(filter)) }
            }
            var events: [EventID: NostrEvent] = [:], problems: [RelayURL: String] = [:]
            for await (relay, result) in group {
                for event in result.events { events[event.id] = event }
                problems[relay] = result.problem
            }
            return (Array(events.values), problems)
        }
    }

    /// Closes every socket, for sign-out, sleep and quitting. Later work reconnects.
    public func closeAll() async {
        let open = sessions.values
        sessions = [:]
        for session in open { await session.shutDown() }
    }
}

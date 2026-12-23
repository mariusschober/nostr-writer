import Foundation
import WriterFoundation

/// One thing on its way to relays, saved before anything is sent.
public struct OutboxItem: Codable, Hashable, Sendable, Identifiable {
    public enum Purpose: String, Codable, Sendable { case article, note, draft, draftDeletion, relayList }
    public enum Payload: Codable, Hashable, Sendable {
        case unsigned(UnsignedEvent)
        /// Exact bytes. Every attempt, also after a restart, sends these.
        case signed(String)
    }
    public enum Status: String, Codable, Sendable { case waiting, accepted, rejected, unreachable, needsLogin }
    public struct Delivery: Codable, Hashable, Sendable {
        public let relay: String
        public var status = Status.waiting
        public var message = ""
        public var attempts = 0
        public var lastAttempt: Date?
        /// For drafts: what happened when the relay was asked for the event it accepted.
        public var readBack: ReadBack?
    }
    /// A copy nobody can fetch is no copy.
    public enum ReadBack: String, Codable, Sendable { case returned, needsLogin, absent, noAnswer }
    public enum State: Equatable, Sendable {
        case waitingForKey(String), sending, delivered(accepted: Int, total: Int), failed, cancelled
    }

    public let id: UUID
    public let createdAt: Date
    public let purpose: Purpose
    public let title: String
    public let documentID: UUID?
    public let sourceRevision: UInt64?
    public let sourceDigest: String?
    public let identityID: UUID
    /// `d` of the article or draft.
    public let identifier: String?
    public var payload: Payload
    public var deliveries: [Delivery]
    public var isCancelled = false
    public var keyProblem: String?

    public var accepted: Int { deliveries.count { $0.status == .accepted } }
    var hasWaiting: Bool { deliveries.contains { $0.status == .waiting } }

    public var state: State {
        if isCancelled { return .cancelled }
        if let keyProblem { return .waitingForKey(keyProblem) }
        if hasWaiting { return accepted > 0 ? .delivered(accepted: accepted, total: deliveries.count) : .sending }
        return accepted > 0 ? .delivered(accepted: accepted, total: deliveries.count) : .failed
    }

    /// Nothing more will be sent without the author asking.
    public var isSettled: Bool { isCancelled || (keyProblem == nil && !hasWaiting) }

    public var event: NostrEvent? {
        guard case .signed(let json) = payload else { return nil }
        return try? NostrEvent(verifying: json)
    }

    /// Links for a published article or note.
    public var links: (latest: String?, exact: String)? {
        guard let event else { return nil }
        let relays = deliveries.filter { $0.status == .accepted }.map(\.relay)
        let latest = identifier.map { NIP19.naddr(identifier: $0, author: event.author, kind: UInt32(event.kind), relays: relays) }
        return (latest, NIP19.nevent(event, relays: relays))
    }
}

public struct PublisherTiming: Sendable {
    public var firstRetry: Duration = .seconds(1)
    public var longestRetry: Duration = .seconds(60)
    /// Then it rests until the network returns, the app reopens or the author retries.
    public var attempts = 8
    public init() {}

    func delay(afterAttempts attempts: Int) -> Duration {
        let step = min(firstRetry * (1 << min(attempts - 1, 10)), longestRetry)
        return step * Double.random(in: 0.75...1.25)
    }
}

/// The durable outbox: saves the intent, signs once, saves the signed event,
/// and only then sends. A crash at any point resends the same event.
public actor NostrPublisher {
    private static let articlesName = "articles.json"

    private let vault: NostrIdentityVault
    private let pool: RelayPool
    private let timing: PublisherTiming
    private let folder: DurableFolder
    private let outbox: DurableFolder

    private var items: [UUID: OutboxItem] = [:]
    private var articles: [ArticleRecord]
    private var deliveries: [UUID: Task<Void, Never>] = [:]
    private var observers: [UUID: AsyncStream<[OutboxItem]>.Continuation] = [:]
    private var isSuspended = false
    /// Files that couldn't be read. They are kept, never replaced.
    public private(set) var unreadableFiles: [String] = []

    public init(folder: DurableFolder, vault: NostrIdentityVault, pool: RelayPool, timing: PublisherTiming = .init()) throws {
        self.folder = folder; self.vault = vault; self.pool = pool; self.timing = timing
        outbox = try folder.folder("outbox")
        articles = try folder.load([ArticleRecord].self, from: Self.articlesName) ?? []
        for name in try outbox.names(withExtension: "json") {
            if let item = try? outbox.load(OutboxItem.self, from: name), name == Self.name(item.id) { items[item.id] = item }
            else { unreadableFiles.append(name) }
        }
    }

    private static func name(_ id: UUID) -> String { id.uuidString + ".json" }

    // MARK: Reading

    public var all: [OutboxItem] { items.values.sorted { ($0.createdAt, $0.id.uuidString) > ($1.createdAt, $1.id.uuidString) } }
    public func item(_ id: UUID) -> OutboxItem? { items[id] }

    /// The current outbox now and after every change.
    public func updates() -> AsyncStream<[OutboxItem]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: [OutboxItem].self, bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.stopObserving(id) } }
        continuation.yield(all)
        return stream
    }

    private func stopObserving(_ id: UUID) { observers[id] = nil }

    /// Matched by document. A file at the place of a published one counts as the
    /// same article only if it still has that article's title or exact text.
    public func article(documentID: UUID, location: String?, title: String, digest: String, identityID: UUID) -> ArticleRecord? {
        let mine = articles.filter { $0.identityID == identityID }
        if let record = mine.last(where: { $0.documentID == documentID }) { return record }
        guard let location else { return nil }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return mine.last { $0.location == location && ($0.lastDigest == digest || (!title.isEmpty && $0.metadata.title == title)) }
    }

    // MARK: Publishing

    /// What the author was told this publication would be.
    public enum ArticleTarget: Hashable, Sendable {
        case automatic, newArticle
        /// The `d` of the article it revises.
        case revision(String)
    }

    /// Publishes exactly this revision. Returns once it is safely in the outbox.
    @discardableResult
    public func publishArticle(_ source: SourceSnapshot, location: String?, metadata: ArticleMetadata, relays: [RelayURL],
                               identityID: UUID, target: ArticleTarget = .automatic, publishesDirectly: Bool = false,
                               now: Int64? = nil) async throws -> OutboxItem {
        let metadata = try metadata.validated()
        guard let identity = await vault.identity(identityID) else { throw NostrKeyAccessError.missing }
        guard identity.canSign else { throw NostrKeyAccessError.readOnly }
        let text = PublicText.make(source: String(decoding: source.utf8, as: UTF8.self), title: metadata.title)
        guard text.contains(where: { !$0.isWhitespace }) else { throw PublishError.emptyText }
        guard !relays.isEmpty else { throw PublishError.noRelays }

        let now = now ?? Clock.now()
        let known: ArticleRecord? = switch target {
        case .automatic: article(documentID: source.documentID.rawValue, location: location, title: metadata.title,
                                 digest: source.digestHex, identityID: identityID)
        case .newArticle: nil
        case .revision(let identifier): articles.first { $0.identifier == identifier && $0.identityID == identityID }
        }
        let createdAt = try Clock.next(after: known?.lastCreatedAt, now: now)
        let record = ArticleRecord(
            documentID: source.documentID.rawValue, location: location ?? known?.location, identityID: identityID,
            identifier: known?.identifier ?? Hex.encode(SecureRandom.bytes(16)), publishedAt: known?.publishedAt ?? createdAt,
            lastCreatedAt: createdAt, metadata: metadata, relays: relays.map(\.description),
            publishesDirectly: publishesDirectly, lastDigest: source.digestHex)
        let event = UnsignedEvent(author: try identity.publicKey, createdAt: createdAt, kind: 30023,
                                  tags: [["d", record.identifier]] + metadata.tags + [["published_at", String(record.publishedAt)]], content: text)
        try event.validateForPublishing()
        try checkSize(event)
        // The address is saved before the job, so no crash can give one article two addresses.
        var next = articles
        if let index = next.firstIndex(where: { $0.identifier == record.identifier }) { next[index] = record } else { next.append(record) }
        try folder.save(next, to: Self.articlesName)
        articles = next
        return try enqueue(.article, event: event, title: metadata.title, source: source, identityID: identityID, identifier: record.identifier, relays: relays)
    }

    @discardableResult
    public func publishNote(_ source: SourceSnapshot, relays: [RelayURL], identityID: UUID, now: Int64? = nil) async throws -> OutboxItem {
        guard let identity = await vault.identity(identityID) else { throw NostrKeyAccessError.missing }
        guard identity.canSign else { throw NostrKeyAccessError.readOnly }
        let text = String(decoding: source.utf8, as: UTF8.self)
        guard text.contains(where: { !$0.isWhitespace }) else { throw PublishError.emptyText }
        guard !relays.isEmpty else { throw PublishError.noRelays }
        let event = UnsignedEvent(author: try identity.publicKey, createdAt: now ?? Clock.now(), kind: 1, tags: [], content: text)
        try event.validateForPublishing()
        try checkSize(event)
        let title = String(text.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }?.prefix(80) ?? "")
        return try enqueue(.note, event: event, title: title, source: source, identityID: identityID, identifier: nil, relays: relays)
    }

    public func setPublishesDirectly(_ value: Bool, identifier: String) throws {
        var next = articles
        guard let index = next.firstIndex(where: { $0.identifier == identifier }) else { return }
        next[index].publishesDirectly = value
        try folder.save(next, to: Self.articlesName)
        articles = next
    }

    /// An untitled document gets a new id with its first save. Its article moves
    /// along, so the next publication revises it instead of starting another.
    public func documentWasSaved(_ old: UUID, as new: UUID, location: String) throws {
        guard articles.contains(where: { $0.documentID == old }) else { return }
        var next = articles
        for index in next.indices where next[index].documentID == old { next[index].documentID = new; next[index].location = location }
        try folder.save(next, to: Self.articlesName)
        articles = next
    }

    private func checkSize(_ event: UnsignedEvent) throws {
        let bytes = event.json.utf8.count + 300 // id, signature and the EVENT envelope
        guard bytes <= WebSocketTransport.maximumMessageBytes else { throw NostrEventError.tooLarge(bytes: bytes, limit: WebSocketTransport.maximumMessageBytes) }
    }

    func enqueue(_ purpose: OutboxItem.Purpose, event: UnsignedEvent, title: String, source: SourceSnapshot?, identityID: UUID,
                 identifier: String?, relays: [RelayURL]) throws -> OutboxItem {
        guard !relays.isEmpty else { throw PublishError.noRelays }
        var seen: Set<RelayURL> = []
        let item = OutboxItem(
            id: UUID(), createdAt: Date(), purpose: purpose, title: title, documentID: source?.documentID.rawValue,
            sourceRevision: source?.revision.rawValue, sourceDigest: source?.digestHex, identityID: identityID, identifier: identifier,
            payload: .unsigned(event), deliveries: relays.filter { seen.insert($0).inserted }.map { .init(relay: $0.description) })
        try save(item)
        start(item.id)
        return item
    }

    private func save(_ item: OutboxItem) throws {
        try outbox.save(item, to: Self.name(item.id))
        items[item.id] = item
        announce()
    }

    /// Losing a status is harmless: the relay is asked again with the same event.
    private func note(_ item: OutboxItem) {
        items[item.id] = item
        try? outbox.save(item, to: Self.name(item.id))
        announce()
    }

    private func announce() { for observer in observers.values { observer.yield(all) } }

    // MARK: Author actions

    /// Sends the same signed event again to relays that haven't accepted it.
    public func retry(_ id: UUID) throws {
        guard var item = items[id] else { return }
        stop(id)
        item.isCancelled = false; item.keyProblem = nil
        for index in item.deliveries.indices where item.deliveries[index].status != .accepted {
            item.deliveries[index].status = .waiting; item.deliveries[index].attempts = 0; item.deliveries[index].message = ""
        }
        try save(item)
        start(id)
    }

    /// Stops trying. A relay that already accepted the event keeps it.
    public func cancel(_ id: UUID) throws {
        guard var item = items[id], !item.isSettled else { return }
        item.isCancelled = true
        try save(item)
        stop(id)
    }

    /// Forgets the local entry. Nothing is withdrawn from relays.
    public func remove(_ id: UUID) throws {
        stop(id)
        try outbox.remove(Self.name(id))
        items[id] = nil
        announce()
    }

    /// Picks up everything unfinished: at launch, on wake, when the network
    /// returns, and after a key becomes available again.
    public func resume() {
        isSuspended = false
        for var item in items.values where !item.isCancelled && item.accepted < item.deliveries.count {
            guard deliveries[item.id] == nil else { continue }
            for index in item.deliveries.indices where item.deliveries[index].status == .unreachable {
                item.deliveries[index].status = .waiting; item.deliveries[index].attempts = 0
            }
            guard item.hasWaiting || item.keyProblem != nil else { continue }
            item.keyProblem = nil
            items[item.id] = item
            start(item.id)
        }
        announce()
    }

    /// Before sleep and when quitting. Nothing is lost, everything resumes.
    public func suspend() async {
        isSuspended = true
        for id in Array(deliveries.keys) { stop(id) }
        await pool.closeAll()
    }

    // MARK: Delivery

    private func start(_ id: UUID) {
        guard !isSuspended, deliveries[id] == nil else { return }
        let run = Task { await self.deliver(id) }
        deliveries[id] = run
    }

    private func stop(_ id: UUID) { deliveries.removeValue(forKey: id)?.cancel() }

    private func deliver(_ id: UUID) async {
        defer { if !Task.isCancelled { deliveries[id] = nil } }
        guard let event = await signed(id) else { return }
        await withTaskGroup(of: Void.self) { group in
            for delivery in items[id]?.deliveries ?? [] where delivery.status == .waiting {
                group.addTask { await self.deliver(event, of: id, to: delivery.relay) }
            }
        }
    }

    /// Signs once. A restart finds the signed bytes and uses them.
    private func signed(_ id: UUID) async -> NostrEvent? {
        guard var item = items[id] else { return nil }
        switch item.payload {
        case .signed(let json): return try? NostrEvent(verifying: json)
        case .unsigned(let event):
            do {
                let signed = try await vault.sign(event, as: item.identityID)
                // A cancel or removal may have arrived while the Keychain answered.
                guard !Task.isCancelled, let current = items[id], !current.isCancelled else { return nil }
                item = current
                item.payload = .signed(signed.json); item.keyProblem = nil
                try save(item)
                return signed
            } catch {
                guard !Task.isCancelled, var current = items[id] else { return nil }
                current.keyProblem = (error as? LocalizedError)?.errorDescription ?? "The event couldn't be signed."
                note(current)
                return nil
            }
        }
    }

    private func deliver(_ event: NostrEvent, of id: UUID, to relay: String) async {
        guard let address = RelaySettings.urls([relay]).first, let identityID = items[id]?.identityID else { return }
        while !Task.isCancelled {
            let outcome = await pool.session(for: address, identityID: identityID).publish(event)
            guard !Task.isCancelled, var item = items[id], let index = item.deliveries.firstIndex(where: { $0.relay == relay }) else { return }
            var delivery = item.deliveries[index]
            delivery.attempts += 1; delivery.lastAttempt = Date()
            var again = false
            switch outcome {
            case .accepted(let message):
                delivery.status = .accepted; delivery.message = message
                if item.purpose == .draft { delivery.readBack = await readBack(event, from: address, identityID: identityID) }
            case .rejected(let message, let retryable): delivery.status = .rejected; delivery.message = message; again = retryable
            case .authenticationRequired(let message): delivery.status = .needsLogin; delivery.message = message
            case .unreachable(let message): delivery.status = .unreachable; delivery.message = message; again = true
            case .timedOut: delivery.status = .unreachable; delivery.message = "The relay didn't answer in time."; again = true
            case .cancelled: delivery.status = .unreachable; delivery.message = "The connection was closed."; again = true
            }
            again = again && delivery.attempts < timing.attempts
            if again { delivery.status = .waiting }
            // Reading back took a moment, in which the entry may have been cancelled or removed.
            guard let current = items[id], !Task.isCancelled else { return }
            item = current
            item.deliveries[index] = delivery
            note(item)
            guard again, (try? await Task.sleep(for: timing.delay(afterAttempts: delivery.attempts))) != nil else { return }
        }
    }

    private func readBack(_ event: NostrEvent, from relay: RelayURL, identityID: UUID) async -> OutboxItem.ReadBack {
        let answer = await pool.session(for: relay, identityID: identityID).fetch(.init(ids: [event.id], limit: 1))
        if answer.events.contains(where: { $0.id == event.id }) { return .returned }
        if answer.isComplete { return .absent }
        return answer.problem?.hasPrefix("auth-required:") == true ? .needsLogin : .noAnswer
    }

    /// Asks again for drafts that a relay kept to itself, after the author allowed the login.
    func readBackAgain() async {
        for item in items.values where item.purpose == .draft {
            guard let event = item.event else { continue }
            for delivery in item.deliveries where delivery.status == .accepted && delivery.readBack != .returned {
                guard let relay = RelaySettings.urls([delivery.relay]).first else { continue }
                let answer = await readBack(event, from: relay, identityID: item.identityID)
                guard var current = items[item.id], let index = current.deliveries.firstIndex(where: { $0.relay == delivery.relay }) else { continue }
                current.deliveries[index].readBack = answer
                note(current)
            }
        }
    }
}

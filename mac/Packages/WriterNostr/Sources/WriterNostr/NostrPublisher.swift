import Foundation
import WriterFoundation

/// One thing on its way to relays, saved before anything is sent.
public struct OutboxItem: Codable, Hashable, Sendable, Identifiable {
    public enum Purpose: String, Codable, Sendable { case article, note, draft, draftDeletion, relayList, comment, deletion }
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
        /// What happened when the relay was asked for the event it accepted.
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
    /// Relays that took it and gave it back: only those have it.
    public var arrived: Int { deliveries.count { $0.status == .accepted && $0.readBack == .returned } }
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

    /// Matched by the text's number. A file at the place of a published one counts
    /// as the same article only if it still holds exactly that article's words.
    public func article(documentID: UUID, location: String?, digest: String, identityID: UUID) -> ArticleRecord? {
        let mine = articles.filter { $0.identityID == identityID }
        if let record = mine.last(where: { $0.documentID == documentID }) { return record }
        guard let location else { return nil }
        return mine.last { $0.location == location && $0.lastDigest == digest }
    }

    // MARK: Publishing

    /// Where an article goes: its address for life, and what is known of it.
    public struct Place: Hashable, Sendable {
        public var identifier: String
        /// When it was published first; nil for a new one.
        public var publishedAt: Int64?
        /// The newest version anybody has seen. The next one is dated later.
        public var after: Int64?
        public init(identifier: String, publishedAt: Int64? = nil, after: Int64? = nil) { self.identifier = identifier; self.publishedAt = publishedAt; self.after = after }
    }

    /// Addresses this Mac has given away under one name.
    public func addresses(of identityID: UUID) -> Set<String> { Set(articles.filter { $0.identityID == identityID }.map(\.identifier)) }

    /// Publishes exactly this text. Returns once it is safely in the outbox.
    @discardableResult
    public func publish(_ text: PublicText, of source: SourceSnapshot, location: String?, to relays: [RelayURL], as identityID: UUID,
                        at place: Place, now: Int64? = nil) async throws -> OutboxItem {
        guard let identity = await vault.identity(identityID) else { throw NostrKeyAccessError.missing }
        guard identity.canSign else { throw NostrKeyAccessError.readOnly }
        guard !text.title.isEmpty else { throw PublishError.titleMissing }
        guard text.content.contains(where: { !$0.isWhitespace }) else { throw PublishError.emptyText }
        guard text.isReady else { throw PublishError.notReady }
        guard !relays.isEmpty else { throw PublishError.noRelays }

        let known = articles.first { $0.identifier == place.identifier && $0.identityID == identityID }
        let createdAt = try Clock.next(after: [known?.lastCreatedAt, place.after].compactMap { $0 }.max(), now: now ?? Clock.now())
        let publishedAt = place.publishedAt ?? known?.publishedAt ?? createdAt
        let metadata = ArticleMetadata(title: text.title, summary: text.summary, topics: text.topics, imageURL: text.tags.first { $0[0] == "image" }?[1] ?? "")
        let record = ArticleRecord(
            documentID: source.documentID.rawValue, location: location ?? known?.location, identityID: identityID, identifier: place.identifier,
            publishedAt: publishedAt, lastCreatedAt: createdAt, metadata: metadata, relays: relays.map(\.description), lastDigest: source.digestHex)
        let event = UnsignedEvent(author: try identity.publicKey, createdAt: createdAt, kind: 30023,
                                  tags: text.tags(identifier: place.identifier, publishedAt: publishedAt), content: text.content)
        try event.validateForPublishing()
        try checkSize(event)
        // The address is saved before the job, so no crash can give one article two addresses.
        var next = articles
        if let index = next.firstIndex(where: { $0.identifier == record.identifier && $0.identityID == identityID }) { next[index] = record } else { next.append(record) }
        try folder.save(next, to: Self.articlesName)
        articles = next
        return try enqueue(.article, event: event, title: text.title, source: source, identityID: identityID, identifier: record.identifier, relays: relays)
    }

    /// One sentence, or an answer to a reader.
    @discardableResult
    public func say(_ text: PublicText, tags: [[String]] = [], isComment: Bool = false, to relays: [RelayURL], as identityID: UUID, now: Int64? = nil) async throws -> OutboxItem {
        guard let identity = await vault.identity(identityID) else { throw NostrKeyAccessError.missing }
        guard identity.canSign else { throw NostrKeyAccessError.readOnly }
        guard text.content.contains(where: { !$0.isWhitespace }) else { throw PublishError.emptyText }
        guard !text.remarks.contains(where: \.stops) else { throw PublishError.notReady }
        guard !relays.isEmpty else { throw PublishError.noRelays }
        let given = Set(tags.filter { $0.count > 1 }.map { $0.prefix(2).joined(separator: " ") })
        let event = UnsignedEvent(author: try identity.publicKey, createdAt: now ?? Clock.now(), kind: isComment ? 1111 : 1,
                                  tags: tags + text.tags.filter { !given.contains($0.prefix(2).joined(separator: " ")) }, content: text.content)
        try event.validateForPublishing()
        try checkSize(event)
        let title = String(text.content.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }?.prefix(80) ?? "")
        return try enqueue(isComment ? .comment : .note, event: event, title: title, source: nil, identityID: identityID, identifier: nil, relays: relays)
    }

    /// Asks the relays to delete an article (NIP-09). They may keep it.
    @discardableResult
    public func takeDown(_ article: ArticleNote.Published, relays: [RelayURL], as identityID: UUID, now: Int64? = nil) async throws -> OutboxItem {
        guard let identity = await vault.identity(identityID), identity.publicKeyHex == article.author else { throw NostrKeyAccessError.missing }
        for item in items.values where item.purpose == .article && item.identifier == article.identifier && item.identityID == identityID && !item.isSettled { try cancel(item.id) }
        let createdAt = try Clock.next(after: max(article.createdAt, articles.first { $0.identifier == article.identifier && $0.identityID == identityID }?.lastCreatedAt ?? 0), now: now ?? Clock.now())
        let event = UnsignedEvent(author: try identity.publicKey, createdAt: createdAt, kind: 5, tags: [["a", article.address]] + (article.event.isEmpty ? [] : [["e", article.event]]) + [["k", "30023"]], content: "")
        // From here on it is a text like any other: published again, it is a new article.
        let left = articles.filter { !($0.identifier == article.identifier && $0.identityID == identityID) }
        try folder.save(left, to: Self.articlesName)
        articles = left
        return try enqueue(.deletion, event: event, title: article.title, source: nil, identityID: identityID, identifier: article.identifier, relays: relays)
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
                current.keyProblem = (error as? LocalizedError)?.errorDescription ?? "The event couldn’t be signed."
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
                if Self.isReadBack(item.purpose) { delivery.readBack = await readBack(event, from: address, identityID: identityID, patiently: item.purpose != .draft) }
            case .rejected(let message, let retryable): delivery.status = .rejected; delivery.message = message; again = retryable
            case .authenticationRequired(let message): delivery.status = .needsLogin; delivery.message = message
            case .unreachable(let message): delivery.status = .unreachable; delivery.message = message; again = true
            case .timedOut: delivery.status = .unreachable; delivery.message = "The relay didn’t answer in time."; again = true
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

    private static func isReadBack(_ purpose: OutboxItem.Purpose) -> Bool { [.draft, .article, .note, .comment].contains(purpose) }

    /// Some relays say yes a moment before they have it.
    private func readBack(_ event: NostrEvent, from relay: RelayURL, identityID: UUID, patiently: Bool = false) async -> OutboxItem.ReadBack {
        var last = OutboxItem.ReadBack.noAnswer
        for pause in patiently ? [0, 1, 4] : [0] {
            if pause > 0, (try? await Task.sleep(for: timing.firstRetry * pause)) == nil { break }
            let answer = await pool.session(for: relay, identityID: identityID).fetch(.init(ids: [event.id], limit: 1))
            if answer.events.contains(where: { $0.id == event.id }) { return .returned }
            if answer.problem?.hasPrefix("auth-required:") == true { return .needsLogin }
            last = answer.isComplete ? .absent : .noAnswer
        }
        return last
    }

    /// Asks again for what a relay took and didn't give back: after a login, on wake, when the author asks.
    public func readBackAgain(_ id: UUID? = nil) async {
        for item in items.values where Self.isReadBack(item.purpose) && (id == nil || item.id == id) {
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

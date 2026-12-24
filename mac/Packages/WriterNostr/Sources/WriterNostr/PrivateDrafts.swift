import Foundation
import WriterFoundation

/// A draft that came back from relays: verified, decrypted, and still only a proposal.
public struct RemoteDraft: Sendable, Identifiable, Hashable {
    public var id: String { identifier }
    public let identifier: String
    public let eventID: EventID
    public let createdAt: Int64
    public let kind: Int
    public let metadata: ArticleMetadata
    public let content: String
}

public struct RemoteDraftListing: Sendable {
    public var drafts: [RemoteDraft] = []
    /// Signed by this identity but not readable, for example encrypted by a newer app.
    public var unreadable = 0
    public var problems: [String: String] = [:]
}

public enum DraftSyncState: Equatable, Sendable {
    case localOnly, waiting
    case accepted(Int, total: Int)
    case failed(String)
    /// Another device saved something newer. Nothing local was touched.
    case conflict(RemoteDraft)
    /// The same, known from before a restart. The relays are asked for it again.
    case newerVersionWaiting
    /// The relay took the draft and gives it back only after a login.
    case needsLogin(RelayURL)
}

public enum PrivateDraftError: Error, Equatable, Sendable, LocalizedError {
    case notEnabled, noPrivateRelays, noAnswer, unreadableVersion
    case needsLogin(RelayURL)
    public var errorDescription: String? {
        switch self {
        case .notEnabled: "Encrypted relay drafts are off for this document."
        case .noPrivateRelays: "Choose at least one relay for private drafts first."
        case .noAnswer: "Your relays don’t answer. Your text is safe on this Mac and goes out as soon as they do."
        case .unreadableVersion: "Your relays hold a version this app can’t read, so nothing was sent over it."
        case .needsLogin(let relay): "\(relay.host) gives drafts back only to people it knows."
        }
    }
}

/// NIP-37 wrappers: an unsigned article, encrypted to its own author.
enum DraftWrapper {
    static let kind = 31234
    static let lifetime: Int64 = 90 * 24 * 60 * 60

    static func event(author: NostrPublicKey, identifier: String, targetKind: Int, encrypted: String, createdAt: Int64) -> UnsignedEvent {
        UnsignedEvent(author: author, createdAt: createdAt, kind: kind, tags: [
            ["d", identifier], ["k", String(targetKind)], ["expiration", String(createdAt + lifetime)],
        ], content: encrypted)
    }

    /// Blank content is the tombstone NIP-37 defines.
    static func tombstone(author: NostrPublicKey, identifier: String, targetKind: Int, createdAt: Int64) -> UnsignedEvent {
        UnsignedEvent(author: author, createdAt: createdAt, kind: kind, tags: [["d", identifier], ["k", String(targetKind)]], content: "")
    }

    static func open(_ event: NostrEvent, plaintext: String) throws -> RemoteDraft {
        let inner = try UnsignedEvent(json: plaintext)
        guard inner.pubkey == event.author.hex else { throw NostrEventError.malformed("draft author") }
        guard let identifier = event.unsigned.uniqueTag("d"), event.unsigned.uniqueTag("k") == String(inner.kind) else { throw NostrEventError.malformed("draft kind") }
        return RemoteDraft(identifier: identifier, eventID: event.id, createdAt: event.createdAt, kind: inner.kind,
                           metadata: ArticleMetadata(tags: inner.tags), content: inner.content)
    }
}

public struct DraftTiming: Sendable {
    public var quiet: Duration = .seconds(2)
    public var betweenVersions: Duration = .seconds(30)
    /// Whoever types without a pause still gets a copy this often.
    public var longestWait: Duration = .seconds(30)
    public init() {}
}

/// Keeps encrypted copies of chosen documents on the author's private relays.
///
/// The caller saves locally first. This actor only ever adds remote copies; it
/// never writes to a document, and a newer remote version is reported as a
/// conflict instead of being applied.
public actor PrivateDrafts {
    struct Record: Codable, Hashable {
        var documentID: UUID
        var location: String?
        let identityID: UUID
        let identifier: String
        var isEnabled = true
        var lastCreatedAt: Int64 = 0
        var lastDigest = ""
        var lastEventID: String?
        var sentEventIDs: [String] = []
        /// A newer version from elsewhere that the author hasn't settled yet.
        var conflictEventID: String?
        /// Remote versions the author chose to continue from or to set aside.
        var settledEventIDs: [String] = []
    }
    private struct Pending { let source: SourceSnapshot, metadata: ArticleMetadata, identityID: UUID }
    private static let name = "drafts.json"

    private let folder: DurableFolder
    private let vault: NostrIdentityVault
    private let publisher: NostrPublisher
    private let pool: RelayPool
    private let timing: DraftTiming
    private var records: [Record]
    private var relays: [RelayURL] = []
    private var pending: [UUID: Pending] = [:]
    private var timers: [UUID: (due: ContinuousClock.Instant, task: Task<Void, Never>)] = [:]
    private var waitingSince: [UUID: ContinuousClock.Instant] = [:]
    /// Relays whose newest version of a draft this launch has seen, by the draft's address.
    private var seen: [String: Set<RelayURL>] = [:]
    private var loginNeeded: [UUID: RelayURL] = [:]
    private var unanswered: [UUID: Int] = [:]
    private var lastSent: [UUID: ContinuousClock.Instant] = [:]
    private var problems: [UUID: String] = [:]
    private var conflicts: [UUID: RemoteDraft] = [:]

    public init(folder: DurableFolder, vault: NostrIdentityVault, publisher: NostrPublisher, pool: RelayPool, timing: DraftTiming = .init()) throws {
        self.folder = folder; self.vault = vault; self.publisher = publisher; self.pool = pool; self.timing = timing
        records = try folder.load([Record].self, from: Self.name) ?? []
    }

    /// Only relays the author chose for private drafts. Public ones are never used instead.
    public func use(privateRelays: [RelayURL]) { relays = privateRelays }

    private func index(_ documentID: UUID, _ identityID: UUID) -> Int? {
        records.firstIndex { $0.documentID == documentID && $0.identityID == identityID }
    }

    private func commit(_ record: Record) throws {
        var next = records
        if let index = next.firstIndex(where: { $0.identifier == record.identifier && $0.identityID == record.identityID }) { next[index] = record }
        else { next.append(record) }
        try folder.save(next, to: Self.name)
        records = next
    }

    // MARK: Turning a document's backup on and off

    public func isEnabled(documentID: UUID, location: String?, identityID: UUID) -> Bool {
        if let index = index(documentID, identityID) { return records[index].isEnabled }
        // A reopened file can have a new document id; its path still finds the draft.
        guard let location, var record = records.first(where: { $0.location == location && $0.identityID == identityID }) else { return false }
        record.documentID = documentID
        try? commit(record)
        return record.isEnabled
    }

    public func identifier(documentID: UUID, identityID: UUID) -> String? { index(documentID, identityID).map { records[$0].identifier } }

    public func enable(documentID: UUID, location: String?, identityID: UUID) throws {
        guard !relays.isEmpty else { throw PrivateDraftError.noPrivateRelays }
        var record = index(documentID, identityID).map { records[$0] }
            ?? records.first { location != nil && $0.location == location && $0.identityID == identityID }
            ?? newRecord(documentID: documentID, location: location, identityID: identityID)
        record.documentID = documentID; record.location = location; record.isEnabled = true
        try commit(record)
    }

    /// Nobody else can have written to an address that was made up this moment.
    private func newRecord(documentID: UUID, location: String?, identityID: UUID) -> Record {
        let record = Record(documentID: documentID, location: location, identityID: identityID, identifier: Hex.encode(SecureRandom.bytes(16)))
        seen[record.identifier] = Set(relays)
        return record
    }

    /// See `NostrPublisher.documentWasSaved`.
    public func documentWasSaved(_ old: UUID, as new: UUID, location: String) throws {
        for var record in records where record.documentID == old {
            record.documentID = new; record.location = location
            try commit(record)
        }
        if let conflict = conflicts.removeValue(forKey: old) { conflicts[new] = conflict }
        forgetPending(old)
    }

    /// Continues a draft from another device as a draft of this Mac. It gets an
    /// address of its own: two Macs never write to the same one.
    public func adopt(_ draft: RemoteDraft, documentID: UUID, identityID: UUID) throws {
        var record = index(documentID, identityID).map { records[$0] } ?? newRecord(documentID: documentID, location: nil, identityID: identityID)
        record.isEnabled = true
        try commit(record)
    }

    /// The author keeps both versions and goes on with the local one.
    public func settleConflict(documentID: UUID, identityID: UUID) throws {
        guard let draft = conflicts[documentID], let index = index(documentID, identityID) else { return }
        var record = records[index]
        record.settledEventIDs.append(draft.eventID.hex)
        record.conflictEventID = nil
        record.lastCreatedAt = max(record.lastCreatedAt, draft.createdAt)
        record.lastDigest = ""
        try commit(record)
        conflicts[documentID] = nil
    }

    public func disable(documentID: UUID, identityID: UUID) throws {
        guard let index = index(documentID, identityID) else { return }
        var record = records[index]
        record.isEnabled = false
        try commit(record)
        forgetPending(documentID)
    }

    private func forgetPending(_ id: UUID) {
        timers.removeValue(forKey: id)?.task.cancel()
        pending[id] = nil; waitingSince[id] = nil; problems[id] = nil; loginNeeded[id] = nil; unanswered[id] = nil
    }

    // MARK: Sending

    /// Call after the text is safe on this Mac.
    public func documentChanged(_ source: SourceSnapshot, metadata: ArticleMetadata, identityID: UUID) {
        let id = source.documentID.rawValue
        guard let index = index(id, identityID), records[index].isEnabled, records[index].lastDigest != Self.digest(source, metadata) else { return }
        pending[id] = Pending(source: source, metadata: metadata, identityID: identityID)
        let now = ContinuousClock.now
        let since = waitingSince[id] ?? now
        waitingSince[id] = since
        let earliest = lastSent[id].map { $0 + timing.betweenVersions } ?? now
        schedule(id, at: max(earliest, min(now + timing.quiet, since + timing.longestWait)))
    }

    private func schedule(_ id: UUID, at due: ContinuousClock.Instant) {
        if let timer = timers[id] {
            if timer.due == due { return }
            timer.task.cancel()
        }
        timers[id] = (due, Task { [weak self] in
            guard (try? await Task.sleep(until: due, clock: .continuous)) != nil else { return }
            await self?.timerFired(id)
        })
    }

    /// From here on the version is on its way: typing on must not cancel it.
    private func timerFired(_ id: UUID) async {
        guard !Task.isCancelled else { return }
        timers[id] = nil
        await sendPending(id)
    }

    /// Save Draft, closing and publishing don't wait for the timer.
    public func flush(documentID: UUID) async {
        timers.removeValue(forKey: documentID)?.task.cancel()
        await sendPending(documentID)
    }

    /// When the network is back, the Mac wakes up or a relay was allowed to know the author.
    public func resume() async {
        for id in Array(pending.keys) { await flush(documentID: id) }
    }

    public func loginAllowed() async {
        loginNeeded = [:]
        await publisher.readBackAgain()
        await resume()
    }

    private func sendPending(_ id: UUID) async {
        guard let next = pending[id] else { return }
        do {
            try await send(next)
            if pending[id]?.source == next.source { pending[id] = nil }
            waitingSince[id] = pending[id] == nil ? nil : .now
            problems[id] = nil; loginNeeded[id] = nil; unanswered[id] = nil
        } catch {
            // The text stays local and pending; the next change or flush tries again.
            waitingSince[id] = nil
            if case PrivateDraftError.needsLogin(let relay) = error { loginNeeded[id] = relay } else { loginNeeded[id] = nil }
            problems[id] = (error as? LocalizedError)?.errorDescription ?? "The draft couldn’t be saved to relays."
            // A few more tries, further and further apart, then it rests until something changes.
            if case PrivateDraftError.noAnswer = error, unanswered[id, default: 0] < 5, timers[id] == nil {
                schedule(id, at: .now + timing.betweenVersions * (1 << unanswered[id, default: 0]))
                unanswered[id, default: 0] += 1
            }
        }
    }

    private func send(_ next: Pending) async throws {
        let id = next.source.documentID.rawValue
        guard let index = index(id, next.identityID), records[index].isEnabled else { throw PrivateDraftError.notEnabled }
        guard conflicts[id] == nil else { return }
        guard !relays.isEmpty else { throw PrivateDraftError.noPrivateRelays }
        guard let identity = await vault.identity(next.identityID) else { throw NostrKeyAccessError.missing }
        guard let relays = try await relaysAfterLook(records[index]) else { return }
        let author = try identity.publicKey
        let createdAt = try Clock.next(after: records[index].lastCreatedAt, now: Clock.now())
        // What is typed while this version is on its way waits its turn as well.
        let previouslySent = lastSent[id]
        lastSent[id] = .now
        var isKept = false
        defer { if !isKept { lastSent[id] = previouslySent } }
        let inner = UnsignedEvent(author: author, createdAt: createdAt, kind: 30023, tags: next.metadata.tags,
                                  content: String(decoding: next.source.utf8, as: UTF8.self))
        let encrypted = try await vault.encryptToSelf(inner.json, as: next.identityID)
        guard let current = self.index(id, next.identityID) else { return }
        var record = records[current]
        let event = DraftWrapper.event(author: author, identifier: record.identifier, targetKind: 30023, encrypted: encrypted, createdAt: createdAt)
        record.lastCreatedAt = createdAt
        record.lastDigest = Self.digest(next.source, next.metadata)
        record.lastEventID = event.id.hex
        record.sentEventIDs = record.sentEventIDs.suffix(199) + [event.id.hex]
        try commit(record)
        let item = try await publisher.enqueue(.draft, event: event, title: next.metadata.title, source: next.source,
                                               identityID: next.identityID, identifier: record.identifier, relays: relays)
        isKept = true
        // The newest version is durable now, so older ones no longer matter.
        for older in await publisher.all where older.purpose == .draft && older.identifier == record.identifier && older.id != item.id {
            try? await publisher.remove(older.id)
        }
    }

    /// Looks before it writes: the relays that showed their newest version of this
    /// draft, or nil when one of them is somebody else's and the author has to see it.
    private func relaysAfterLook(_ record: Record) async throws -> [RelayURL]? {
        let known = record.conflictEventID == nil ? seen[record.identifier] ?? [] : []
        let missing = relays.filter { !known.contains($0) }
        guard !missing.isEmpty else { return relays }
        guard let author = try await vault.identity(record.identityID)?.publicKey else { throw NostrKeyAccessError.missing }
        let (events, silent) = await pool.fetch(.init(authors: [author], kinds: [DraftWrapper.kind], identifiers: [record.identifier], limit: 20),
                                                from: missing, identityID: record.identityID)
        guard var record = records.first(where: { $0.identifier == record.identifier && $0.identityID == record.identityID }) else { return nil }
        if let newest = ReplaceableOrdering.winner(of: events.compactMap(\.replaceable)), let event = events.first(where: { $0.id == newest.eventID }),
           !record.sentEventIDs.contains(event.id.hex), !record.settledEventIDs.contains(event.id.hex),
           !event.content.isEmpty, !newest.isExpired(at: Clock.now()) {
            let text: String
            do { text = try await vault.decryptFromSelf(event.content, as: record.identityID) }
            catch let error as NostrKeyAccessError { throw error }
            catch { throw PrivateDraftError.unreadableVersion }
            guard let draft = try? DraftWrapper.open(event, plaintext: text) else { throw PrivateDraftError.unreadableVersion }
            record.conflictEventID = event.id.hex
            try commit(record)
            conflicts[record.documentID] = draft
            return nil
        }
        let answered = known.union(missing.filter { silent[$0] == nil })
        guard !answered.isEmpty else {
            if let relay = missing.first(where: { silent[$0]?.hasPrefix("auth-required:") == true }) { throw PrivateDraftError.needsLogin(relay) }
            throw PrivateDraftError.noAnswer
        }
        if record.conflictEventID != nil {
            // The newer version is gone, but only every relay together can say so.
            guard missing.allSatisfy({ silent[$0] == nil }) else { throw PrivateDraftError.noAnswer }
            record.conflictEventID = nil
            try commit(record)
        }
        seen[record.identifier] = answered
        return relays.filter(answered.contains)
    }

    private static func digest(_ source: SourceSnapshot, _ metadata: ArticleMetadata) -> String {
        Hex.encode(Digests.sha256(Array(source.digestHex.utf8) + metadata.tags.flatMap { $0 }.joined(separator: "\0").utf8))
    }

    public func state(documentID: UUID, identityID: UUID) async -> DraftSyncState {
        guard let index = index(documentID, identityID), records[index].isEnabled else { return .localOnly }
        if let conflict = conflicts[documentID] { return .conflict(conflict) }
        if records[index].conflictEventID != nil { return .newerVersionWaiting }
        if let relay = loginNeeded[documentID] { return .needsLogin(relay) }
        if let problem = problems[documentID] { return .failed(problem) }
        if pending[documentID] != nil { return .waiting }
        let identifier = records[index].identifier
        guard let item = await publisher.all.first(where: { $0.purpose == .draft && $0.identifier == identifier }) else { return .waiting }
        switch item.state {
        case .delivered:
            // Only a copy that can come back counts.
            let accepted = item.deliveries.filter { $0.status == .accepted }
            let kept = accepted.count { $0.readBack != .needsLogin && $0.readBack != .absent }
            if kept > 0 { return .accepted(kept, total: max(item.deliveries.count, relays.count)) }
            if let relay = accepted.first(where: { $0.readBack == .needsLogin }).flatMap({ RelaySettings.urls([$0.relay]).first }) { return .needsLogin(relay) }
            return .failed("The relay accepted the draft and doesn’t have it.")
        case .waitingForKey(let reason): return .failed(reason)
        case .failed: return .failed(item.deliveries.first { !$0.message.isEmpty }?.message ?? "No relay accepted the draft.")
        case .sending, .cancelled: return .waiting
        }
    }

    // MARK: Reading

    /// Newest readable version of each draft on the private relays.
    public func fetch(identityID: UUID) async throws -> RemoteDraftListing {
        guard !relays.isEmpty else { throw PrivateDraftError.noPrivateRelays }
        guard let identity = await vault.identity(identityID) else { throw NostrKeyAccessError.missing }
        let author = try identity.publicKey
        let (events, problems) = await pool.fetch(.init(authors: [author], kinds: [DraftWrapper.kind], limit: 500), from: relays, identityID: identityID)
        var listing = RemoteDraftListing(problems: Dictionary(uniqueKeysWithValues: problems.map { ($0.key.description, $0.value) }))
        var byID: [EventID: NostrEvent] = [:]
        for event in events { byID[event.id] = event }
        // Ordering first: an expired or deleted newest version must not revive an older one.
        for winner in ReplaceableOrdering.resolve(events.compactMap(\.replaceable)).values {
            guard !winner.isExpired(at: Clock.now()), let event = byID[winner.eventID], !event.content.isEmpty else { continue }
            do { listing.drafts.append(try DraftWrapper.open(event, plaintext: try await vault.decryptFromSelf(event.content, as: identityID))) }
            catch let error as NostrKeyAccessError { throw error }
            catch { listing.unreadable += 1 }
        }
        listing.drafts.sort { ($0.createdAt, $0.identifier) > ($1.createdAt, $1.identifier) }
        try noteConflicts(listing.drafts, identityID: identityID)
        return listing
    }

    private func noteConflicts(_ drafts: [RemoteDraft], identityID: UUID) throws {
        for draft in drafts {
            guard var record = records.first(where: { $0.identifier == draft.identifier && $0.identityID == identityID }),
                  !record.sentEventIDs.contains(draft.eventID.hex), !record.settledEventIDs.contains(draft.eventID.hex),
                  draft.createdAt >= record.lastCreatedAt else { continue }
            record.conflictEventID = draft.eventID.hex
            try commit(record)
            conflicts[record.documentID] = draft
        }
    }

    /// Replaces the draft with a tombstone and asks relays to delete earlier
    /// versions. Relays may still keep copies. The local text stays.
    public func removeRemoteDraft(identifier: String, identityID: UUID) async throws {
        guard !relays.isEmpty else { throw PrivateDraftError.noPrivateRelays }
        guard let identity = await vault.identity(identityID) else { throw NostrKeyAccessError.missing }
        let author = try identity.publicKey
        var record = records.first { $0.identifier == identifier && $0.identityID == identityID }
        let createdAt = try Clock.next(after: record?.lastCreatedAt, now: Clock.now())
        let tombstone = DraftWrapper.tombstone(author: author, identifier: identifier, targetKind: 30023, createdAt: createdAt)
        if record != nil {
            record!.isEnabled = false; record!.lastCreatedAt = createdAt; record!.lastDigest = ""; record!.conflictEventID = nil
            record!.sentEventIDs.append(tombstone.id.hex)
            try commit(record!)
            forgetPending(record!.documentID)
            conflicts[record!.documentID] = nil
        }
        for older in await publisher.all where older.purpose == .draft && older.identifier == identifier { try await publisher.remove(older.id) }
        _ = try await publisher.enqueue(.draftDeletion, event: tombstone, title: "", source: nil, identityID: identityID, identifier: identifier, relays: relays)
        let known = (record?.sentEventIDs ?? []).filter { $0 != tombstone.id.hex }
        guard !known.isEmpty else { return }
        let deletion = UnsignedEvent(author: author, createdAt: createdAt, kind: 5, tags: known.map { ["e", $0] } + [["k", String(DraftWrapper.kind)]], content: "")
        _ = try await publisher.enqueue(.draftDeletion, event: deletion, title: "", source: nil, identityID: identityID, identifier: identifier, relays: relays)
    }

    // MARK: The encrypted relay list

    /// Tells the author's other apps where drafts live, without telling anyone else.
    public func publishRelayList(identityID: UUID, writeRelays: [RelayURL]) async throws {
        guard let identity = await vault.identity(identityID) else { throw NostrKeyAccessError.missing }
        let content = try await vault.encryptToSelf(RelayLists.privateList(relays), as: identityID)
        let event = UnsignedEvent(author: try identity.publicKey, createdAt: Clock.now(), kind: 10013, tags: [], content: content)
        _ = try await publisher.enqueue(.relayList, event: event, title: "", source: nil, identityID: identityID, identifier: nil, relays: writeRelays)
    }

    /// Relays found in the author's published lists. They are suggestions until chosen.
    public func proposedRelays(identityID: UUID, from lookup: [RelayURL]) async throws -> (write: [RelayURL], private: [RelayURL]) {
        guard let identity = await vault.identity(identityID) else { throw NostrKeyAccessError.missing }
        let author = try identity.publicKey
        let (events, _) = await pool.fetch(.init(authors: [author], kinds: [10002, 10013], limit: 20), from: lookup, identityID: identityID)
        var write: [RelayURL] = [], hidden: [RelayURL] = []
        for winner in ReplaceableOrdering.resolve(events.compactMap(\.replaceable)).values {
            guard let event = events.first(where: { $0.id == winner.eventID }) else { continue }
            if event.kind == 10002 { write = RelayLists.writeRelays(event) }
            else if identity.canSign, let text = try? await vault.decryptFromSelf(event.content, as: identityID) {
                hidden = (try? RelayLists.privateRelays(decrypted: text)) ?? []
            }
        }
        return (write, hidden)
    }
}

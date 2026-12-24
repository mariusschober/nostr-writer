import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

/// Everything a test needs, on a folder that can be "relaunched".
final class Harness {
    let folder: DurableFolder
    let keys = MemoryKeyStore()
    let relays: [RelayURL: FakeRelay]
    var vault: NostrIdentityVault
    var pool: RelayPool
    var publisher: NostrPublisher
    var drafts: PrivateDrafts
    let urls: [RelayURL]

    static let pace: DraftTiming = {
        var pace = DraftTiming()
        pace.quiet = .milliseconds(40); pace.betweenVersions = .milliseconds(200)
        return pace
    }()
    private let pace: DraftTiming

    /// Another Mac with its own files and the same relays, wired like the app: it
    /// logs in only where the author allowed it.
    func anotherMac(_ name: String, key: NostrSecretKey) async throws -> (drafts: PrivateDrafts, settings: RelaySettingsStore, pool: RelayPool, me: NostrIdentity) {
        let folder = try folder.folder(name)
        let vault = try NostrIdentityVault(folder: folder, keys: MemoryKeyStore()), settings = try RelaySettingsStore(folder: folder)
        let pool = RelayPool(transport: FakeTransport(relays: relays), timing: .fast, authenticator: settings.authenticator(vault: vault))
        let publisher = try NostrPublisher(folder: folder, vault: vault, pool: pool)
        let drafts = try PrivateDrafts(folder: folder, vault: vault, publisher: publisher, pool: pool, timing: pace)
        await drafts.use(privateRelays: urls)
        return (drafts, settings, pool, try await vault.add(key, label: ""))
    }

    init(relays names: [String] = ["one", "two"], pace: DraftTiming = Harness.pace) throws {
        self.pace = pace
        folder = try DurableFolder(FileManager.default.temporaryDirectory.appending(path: "writer-nostr-\(UUID())"))
        urls = names.map(RelayURL.test)
        relays = Dictionary(uniqueKeysWithValues: urls.map { ($0, FakeRelay()) })
        (vault, pool, publisher, drafts) = try Self.open(folder, keys, relays, pace)
    }

    private static func open(_ folder: DurableFolder, _ keys: MemoryKeyStore, _ relays: [RelayURL: FakeRelay], _ pace: DraftTiming) throws -> (NostrIdentityVault, RelayPool, NostrPublisher, PrivateDrafts) {
        let vault = try NostrIdentityVault(folder: folder, keys: keys)
        let pool = RelayPool(transport: FakeTransport(relays: relays), timing: .fast)
        var timing = PublisherTiming()
        timing.firstRetry = .milliseconds(20); timing.longestRetry = .milliseconds(40); timing.attempts = 3
        let publisher = try NostrPublisher(folder: folder, vault: vault, pool: pool, timing: timing)
        return (vault, pool, publisher, try PrivateDrafts(folder: folder, vault: vault, publisher: publisher, pool: pool, timing: pace))
    }

    /// The process dies: nothing in memory survives, only files do.
    func relaunch() async throws {
        await publisher.suspend()
        (vault, pool, publisher, drafts) = try Self.open(folder, keys, relays, pace)
    }

    func relay(_ index: Int) -> FakeRelay { relays[urls[index]]! }
    deinit { try? FileManager.default.removeItem(at: folder.url) }
}

func source(_ text: String, id: DocumentID = DocumentID(), revision: UInt64 = 1) throws -> SourceSnapshot {
    try SourceSnapshot(documentID: id, revision: Revision(revision), utf8: Data(text.utf8))
}

extension NostrPublisher {
    enum Target { case automatic, newArticle, revision(String) }

    /// A text with its metadata set by hand, at the address this Mac knows for it.
    func publishArticle(_ source: SourceSnapshot, location: String?, metadata: ArticleMetadata, relays: [RelayURL], identityID: UUID,
                        target: Target = .automatic, now: Int64? = nil) async throws -> OutboxItem {
        let metadata = try metadata.validated()
        var side = PublicText.Side()
        side.title = metadata.title; side.summary = metadata.summary; side.topics = metadata.topics; side.cover = metadata.imageURL
        let known: String? = switch target {
        case .automatic: article(documentID: source.documentID.rawValue, location: location, digest: source.digestHex, identityID: identityID)?.identifier
        case .newArticle: nil
        case .revision(let identifier): identifier
        }
        return try await publish(PublicText.make(source: String(decoding: source.utf8, as: UTF8.self), side: side), of: source, location: location, to: relays, as: identityID,
                                 at: .init(identifier: known ?? Hex.encode(SecureRandom.bytes(16))), now: now)
    }

    func publishNote(_ source: SourceSnapshot, relays: [RelayURL], identityID: UUID) async throws -> OutboxItem {
        try await say(PublicText.note(String(decoding: source.utf8, as: UTF8.self)), to: relays, as: identityID)
    }
}

final class PublisherTests: XCTestCase {
    private func settled(_ harness: Harness, _ id: UUID) async throws -> OutboxItem {
        try await eventually("delivery settled") { await harness.publisher.item(id)?.isSettled == true }
        let item = await harness.publisher.item(id)
        return try XCTUnwrap(item)
    }

    func testArticleKeepsItsAddressAndExactTextAcrossRevisions() async throws {
        let harness = try Harness(), document = DocumentID()
        let identity = try await harness.vault.add(.generate(), label: "Test")
        let text = "---\ntitle: kept\n---\n\n  e\u{301}\r\nTrailing  \n\n"
        let metadata = ArticleMetadata(title: " Erste Fassung ", summary: "Kurz", topics: ArticleMetadata.topics(from: "#Writing, focus,writing"), imageURL: "https://example.com/a.jpg")
        let first = try await harness.publisher.publishArticle(source(text, id: document), location: nil, metadata: metadata, relays: harness.urls, identityID: identity.id, now: 1000)
        let one = try await settled(harness, first.id)
        XCTAssertEqual(one.state, .delivered(accepted: 2, total: 2))
        let event = try XCTUnwrap(one.event)
        XCTAssertEqual(Array(event.content.utf8), Array("  e\u{301}  \nTrailing  \n\n".utf8))
        let identifier = try XCTUnwrap(event.unsigned.uniqueTag("d"))
        XCTAssertEqual(identifier.count, 32)
        XCTAssertEqual(event.tags, [["d", identifier], ["title", "Erste Fassung"], ["summary", "Kurz"], ["image", "https://example.com/a.jpg"],
                                    ["published_at", "1000"], ["t", "writing"], ["t", "focus"]])

        // Same second: the revision still has to be newer.
        let second = try await harness.publisher.publishArticle(source("New", id: document, revision: 2), location: nil, metadata: .init(title: "Zweite"), relays: harness.urls, identityID: identity.id, now: 1000)
        let revised = try await settled(harness, second.id).event
        XCTAssertEqual(revised?.createdAt, 1001)
        XCTAssertEqual(revised?.unsigned.uniqueTag("d"), identifier)
        XCTAssertEqual(revised?.unsigned.uniqueTag("published_at"), "1000")
        let winner = ReplaceableOrdering.winner(of: [event, revised].compactMap { $0?.replaceable })
        XCTAssertEqual(winner?.eventID, revised?.id)

        // The two links say what they mean.
        let links = try XCTUnwrap(one.links)
        XCTAssertEqual(try NIP19.decode(XCTUnwrap(links.latest)), .address(identifier: identifier, relays: harness.urls.map(\.description), author: event.author, kind: 30023))
        XCTAssertEqual(try NIP19.decode(links.exact), .event(event.id, relays: harness.urls.map(\.description), author: event.author, kind: 30023))

        do {
            _ = try await harness.publisher.publishArticle(source("x", id: document), location: nil, metadata: .init(title: "x"), relays: harness.urls, identityID: identity.id, now: 100)
            XCTFail("a clock far behind must not forge a time")
        } catch { XCTAssertEqual(error as? PublishError, .clockBehind) }
    }

    func testAnotherDocumentOrIdentityGetsItsOwnAddressAndAFilePathFindsTheOldOne() async throws {
        let harness = try Harness(relays: ["one"]), document = DocumentID()
        let one = try await harness.vault.add(.generate(), label: "One"), two = try await harness.vault.add(.generate(), label: "Two")
        func publish(_ id: DocumentID, _ location: String?, _ identity: NostrIdentity) async throws -> String? {
            try await harness.publisher.publishArticle(source("x", id: id), location: location, metadata: .init(title: "x"), relays: harness.urls, identityID: identity.id).identifier
        }
        let first = try await publish(document, "file:///a.md", one)
        let sameFileNewID = try await publish(DocumentID(), "file:///a.md", one)
        let otherIdentity = try await publish(document, "file:///a.md", two)
        let otherDocument = try await publish(DocumentID(), "file:///b.md", one)
        XCTAssertEqual(first, sameFileNewID)
        XCTAssertEqual(Set([first, otherIdentity, otherDocument]).count, 3)
    }

    func testANewTextAtTheOldPlaceOfAnArticleIsAnArticleOfItsOwn() async throws {
        let harness = try Harness(relays: ["one"]), place = "file:///essay.md"
        let identity = try await harness.vault.add(.generate(), label: "")
        func publish(_ text: String, _ title: String, as id: DocumentID = DocumentID(), target: NostrPublisher.Target = .automatic) async throws -> String? {
            try await harness.publisher.publishArticle(source(text, id: id), location: place, metadata: .init(title: title), relays: harness.urls,
                                                       identityID: identity.id, target: target).identifier
        }
        let first = try await publish("First text.", "Bees")
        let other = try await publish("Something else.", "Wasps")
        XCTAssertNotEqual(first, other)
        // The same words under a new title are still the article, and so is whatever becomes of that text.
        let essay = DocumentID()
        let renamed = try await publish("First text.", "On bees", as: essay)
        XCTAssertEqual(first, renamed)
        let revised = try await publish("First text, longer.", "On bees", as: essay)
        XCTAssertEqual(first, revised)
        // Another text is another article, even under the same title.
        let namesake = try await publish("Quite another text.", "On bees")
        XCTAssertNotEqual(first, namesake)
        // What the author was told wins over every guess.
        let told = try await publish("First text, longer.", "On bees", as: essay, target: .newArticle)
        XCTAssertNotEqual(first, told)
        let chosen = try await publish("A third text.", "Hornets", target: .revision(XCTUnwrap(other)))
        XCTAssertEqual(other, chosen)
    }

    func testReadersSeeTheTitleOnce() async throws {
        let harness = try Harness(relays: ["one"]), identity = try await harness.vault.add(.generate(), label: "")
        let item = try await harness.publisher.publishArticle(source("# On bees\n\nThey hum.\n"), location: nil, metadata: .init(title: "On bees"),
                                                              relays: harness.urls, identityID: identity.id)
        let sent = try await settled(harness, item.id).event
        XCTAssertEqual(sent?.content, "They hum.\n")
        XCTAssertEqual(sent?.unsigned.uniqueTag("title"), "On bees")
    }

    func testMistakesAreCaughtBeforeAnythingIsSaved() async throws {
        let harness = try Harness(relays: ["one"])
        let identity = try await harness.vault.add(.generate(), label: "")
        let reader = try await harness.vault.addReadOnly(NostrSecretKey.generate().publicKey, label: "")
        func fails(_ text: String, _ metadata: ArticleMetadata, relays: [RelayURL]? = nil, as id: UUID? = nil) async -> Error? {
            do { _ = try await harness.publisher.publishArticle(source(text), location: nil, metadata: metadata, relays: relays ?? harness.urls, identityID: id ?? identity.id); return nil }
            catch { return error }
        }
        let missingTitle = await fails("x", .init(title: "  "))
        XCTAssertEqual(missingTitle as? PublishError, .titleMissing)
        for address in ["http://a.example/x.png", "file:///a", "javascript:x"] {
            let image = await fails("x", .init(title: "t", imageURL: address))
            XCTAssertEqual(image as? PublishError, .imageNotHTTPS)
        }
        let empty = await fails(" \n", .init(title: "t"))
        XCTAssertEqual(empty as? PublishError, .emptyText)
        let noRelays = await fails("x", .init(title: "t"), relays: [])
        XCTAssertEqual(noRelays as? PublishError, .noRelays)
        let control = await fails("x\u{0}", .init(title: "t"))
        XCTAssertEqual(control as? NostrEventError, .forbiddenControlCharacter(0, byteOffset: 1))
        let readOnly = await fails("x", .init(title: "t"), as: reader.id)
        XCTAssertEqual(readOnly as? NostrKeyAccessError, .readOnly)
        let large = await fails(String(repeating: "a", count: 2 << 20), .init(title: "t"))
        guard case .tooLarge? = large as? NostrEventError else { return XCTFail() }
        let all = await harness.publisher.all
        XCTAssertTrue(all.isEmpty)
    }

    func testACrashAfterSendingResendsTheSameEvent() async throws {
        let harness = try Harness(relays: ["one"])
        await harness.relay(0).set { $0.fallback = .silence }
        let identity = try await harness.vault.add(.generate(), label: "")
        let item = try await harness.publisher.publishNote(source("hello"), relays: harness.urls, identityID: identity.id)
        try await eventually("sent once") { await harness.relay(0).eventsReceived.count == 1 }
        try await harness.relaunch()
        await harness.relay(0).set { $0.fallback = .accept }
        await harness.publisher.resume()
        let final = try await settled(harness, item.id)
        XCTAssertEqual(final.state, .delivered(accepted: 1, total: 1))
        let sent = await harness.relay(0).eventsReceived
        XCTAssertGreaterThanOrEqual(sent.count, 2)
        XCTAssertEqual(Set(sent).count, 1, "every attempt must carry identical bytes")
    }

    func testEachRelayIsReportedOnItsOwn() async throws {
        let harness = try Harness(relays: ["one", "two", "three"])
        await harness.relay(1).set { $0.fallback = .reject("blocked: not here") }
        await harness.relay(2).set { $0.refusesConnections = true }
        let identity = try await harness.vault.add(.generate(), label: "")
        let id = try await harness.publisher.publishNote(source("hello"), relays: harness.urls, identityID: identity.id).id
        let item = try await settled(harness, id)
        XCTAssertEqual(item.deliveries.map(\.status), [.accepted, .rejected, .unreachable])
        XCTAssertEqual(item.deliveries.map(\.attempts), [1, 1, 3])
        XCTAssertEqual(item.state, .delivered(accepted: 1, total: 3))
        await harness.relay(2).set { $0.refusesConnections = false }
        try await harness.publisher.retry(id)
        let retried = try await settled(harness, id)
        XCTAssertEqual(retried.deliveries.map(\.status), [.accepted, .rejected, .accepted])
        let first = await harness.relay(0).eventsReceived.count
        XCTAssertEqual(first, 1, "a relay that accepted isn't asked again")
    }

    func testCancelStopsTryingAndNeverClaimsWithdrawal() async throws {
        let harness = try Harness()
        await harness.relay(1).set { $0.refusesConnections = true }
        let identity = try await harness.vault.add(.generate(), label: "")
        let id = try await harness.publisher.publishNote(source("hello"), relays: harness.urls, identityID: identity.id).id
        try await eventually("one accepted") { await harness.publisher.item(id)?.accepted == 1 }
        try await harness.publisher.cancel(id)
        await harness.relay(1).set { $0.refusesConnections = false }
        await harness.publisher.resume()
        try await Task.sleep(for: .milliseconds(150))
        let item = await harness.publisher.item(id)
        XCTAssertEqual(item?.state, .cancelled)
        XCTAssertEqual(item?.accepted, 1)
        let second = await harness.relay(1).eventsReceived
        XCTAssertTrue(second.isEmpty)
    }

    func testARemovedKeyPausesItsJobsAndNobodyElseSignsThem() async throws {
        let harness = try Harness(relays: ["one"])
        let key = NostrSecretKey.generate()
        let identity = try await harness.vault.add(key, label: "")
        harness.keys.fail(with: .locked)
        let id = try await harness.publisher.publishNote(source("hello"), relays: harness.urls, identityID: identity.id).id
        try await eventually("waiting for key") { if case .waitingForKey = await harness.publisher.item(id)?.state { true } else { false } }
        harness.keys.fail(with: nil)
        try await harness.vault.remove(identity.id)
        _ = try await harness.vault.add(.generate(), label: "Other")
        await harness.publisher.resume()
        try await Task.sleep(for: .milliseconds(80))
        let sent = await harness.relay(0).eventsReceived
        XCTAssertTrue(sent.isEmpty)
        let restored = try await harness.vault.add(key, label: "")
        XCTAssertEqual(restored.id, identity.id)
        await harness.publisher.resume()
        let item = try await settled(harness, id)
        XCTAssertEqual(item.event?.author, key.publicKey)
    }

    func testDamagedOutboxFilesAreKeptAndReported() async throws {
        let harness = try Harness(relays: ["one"])
        try harness.folder.folder("outbox").write(Data("{".utf8), to: "broken.json")
        try await harness.relaunch()
        let unreadable = await harness.publisher.unreadableFiles
        XCTAssertEqual(unreadable, ["broken.json"])
        XCTAssertNotNil(try harness.folder.folder("outbox").read("broken.json"))
    }

    func testObserversSeeEveryChange() async throws {
        let harness = try Harness(relays: ["one"])
        let identity = try await harness.vault.add(.generate(), label: "")
        let updates = await harness.publisher.updates()
        let watching = Task { for await items in updates where items.first?.accepted == 1 { return true }; return false }
        _ = try await harness.publisher.publishNote(source("hello"), relays: harness.urls, identityID: identity.id)
        let seen = await watching.value
        XCTAssertTrue(seen)
    }
}

final class IdentityTests: XCTestCase {
    func testStatesStayDistinctAndNoFailureMakesAKey() async throws {
        let harness = try Harness()
        let identity = try await harness.vault.add(.generate(), label: "Me")
        let event = UnsignedEvent(author: try identity.publicKey, createdAt: 1, kind: 1, tags: [], content: "x")
        func problem() async -> NostrKeyAccessError? {
            do { _ = try await harness.vault.sign(event, as: identity.id); return nil } catch { return error as? NostrKeyAccessError }
        }
        let fine = await problem()
        XCTAssertNil(fine)
        for error in [NostrKeyAccessError.locked, .denied, .unavailable("x")] {
            harness.keys.fail(with: error)
            let found = await problem()
            XCTAssertEqual(found, error)
        }
        harness.keys.fail(with: nil)
        try harness.keys.save(NostrSecretKey.generate().withBytes { $0 }, account: identity.publicKeyHex)
        let swapped = await problem()
        XCTAssertEqual(swapped, .corrupt, "a different key under this name must not sign")
        try harness.keys.remove(account: identity.publicKeyHex)
        let missing = await problem()
        XCTAssertEqual(missing, .missing)
        try await harness.relaunch()
        let listed = await harness.vault.identities
        XCTAssertEqual(listed, [identity])
    }

    func testNoSecretReachesDisk() async throws {
        let harness = try Harness(), key = NostrSecretKey.generate()
        let identity = try await harness.vault.add(key, label: "Me")
        await harness.drafts.use(privateRelays: harness.urls)
        let document = try source("private words nobody may read")
        try await harness.drafts.enable(documentID: document.documentID.rawValue, location: nil, identityID: identity.id)
        await harness.drafts.documentChanged(document, metadata: .init(title: "secret title"), identityID: identity.id)
        await harness.drafts.flush(documentID: document.documentID.rawValue)
        try await eventually("draft delivered") { await harness.relay(0).stored.count == 1 }
        var saved = ""
        for path in try FileManager.default.subpathsOfDirectory(atPath: harness.folder.url.path) {
            saved += (try? String(contentsOf: harness.folder.url.appending(path: path), encoding: .utf8)) ?? ""
        }
        let wire = await harness.relay(0).received.joined()
        for text in [saved, wire] {
            XCTAssertFalse(text.contains(key.nsec) || key.withBytes { text.contains(Hex.encode($0)) })
            XCTAssertFalse(text.contains("private words"))
        }
        XCTAssertFalse(wire.contains("secret title"))
        let exported = try await harness.vault.exportSecret(identity.id)
        XCTAssertEqual(exported, key.nsec)
    }
}

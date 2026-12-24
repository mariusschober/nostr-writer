import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

final class PrivateDraftTests: XCTestCase {
    private func ready(_ harness: Harness, _ document: SourceSnapshot, key: NostrSecretKey = .generate()) async throws -> NostrIdentity {
        let identity = try await harness.vault.add(key, label: "")
        await harness.drafts.use(privateRelays: [harness.urls[0]])
        try await harness.drafts.enable(documentID: document.documentID.rawValue, location: nil, identityID: identity.id)
        return identity
    }

    func testADraftComesBackOnAnotherMacAndIsWrappedAsNIP37Asks() async throws {
        let key = NostrSecretKey.generate(), text = "Entwurf\r\n\u{201E}eigene Worte\u{201C}\n"
        let harness = try Harness(), document = try source(text)
        let identity = try await ready(harness, document, key: key)
        await harness.drafts.documentChanged(document, metadata: .init(title: "Titel", topics: ["a"]), identityID: identity.id)
        await harness.drafts.flush(documentID: document.documentID.rawValue)
        try await eventually("stored") { await harness.relay(0).stored.count == 1 }
        let stored = await harness.relay(0).stored.values.first
        let event = try XCTUnwrap(stored)
        XCTAssertEqual(event.kind, 31234)
        XCTAssertEqual(event.tags.map { $0[0] }, ["d", "k", "expiration"])
        XCTAssertEqual(event.tags[1][1], "30023")
        XCTAssertEqual(event.expiration, event.createdAt + 90 * 86400)
        // The inner event is unsigned and holds only text and metadata.
        let inner = try NIP44.decryptFromSelf(event.content, with: key)
        XCTAssertFalse(inner.contains("\"sig\"") || inner.contains("\"id\"") || inner.contains("file:"))
        let elsewhere = await harness.relay(1).received
        XCTAssertTrue(elsewhere.isEmpty, "drafts never go to a relay that wasn't chosen for them")
        try await eventually("reported") { await harness.drafts.state(documentID: document.documentID.rawValue, identityID: identity.id) == .accepted(1, total: 1) }

        // A second Mac with the same key and the same relay.
        let other = try NostrIdentityVault(folder: DurableFolder(harness.folder.url.appending(path: "other")), keys: MemoryKeyStore())
        let same = try await other.add(key, label: "")
        let folder = try DurableFolder(harness.folder.url.appending(path: "other"))
        let publisher = try NostrPublisher(folder: folder, vault: other, pool: harness.pool)
        let drafts = try PrivateDrafts(folder: folder, vault: other, publisher: publisher, pool: harness.pool)
        await drafts.use(privateRelays: [harness.urls[0]])
        let listing = try await drafts.fetch(identityID: same.id)
        XCTAssertEqual(listing.drafts.count, 1)
        XCTAssertEqual(Array(listing.drafts[0].content.utf8), Array(text.utf8))
        XCTAssertEqual(listing.drafts[0].metadata, .init(title: "Titel", topics: ["a"]))
    }

    func testTypingIsBundledAndPaced() async throws {
        // Long enough that a busy Mac can't stretch the typing past a pause.
        var pace = DraftTiming()
        pace.quiet = .milliseconds(400); pace.betweenVersions = .seconds(2)
        let harness = try Harness(pace: pace), id = DocumentID()
        let identity = try await ready(harness, source("", id: id))
        for revision in 1...20 {
            await harness.drafts.documentChanged(try source("v\(revision)", id: id, revision: UInt64(revision)), metadata: .init(title: "t"), identityID: identity.id)
            try await Task.sleep(for: .milliseconds(5))
        }
        try await eventually("first version") { await harness.relay(0).eventsReceived.count == 1 }
        await harness.drafts.documentChanged(try source("later", id: id, revision: 30), metadata: .init(title: "t"), identityID: identity.id)
        try await Task.sleep(for: .milliseconds(700))
        let early = await harness.relay(0).eventsReceived.count
        XCTAssertEqual(early, 1, "a second version has to wait")
        try await eventually("second version") { await harness.relay(0).eventsReceived.count == 2 }
        // Unchanged text isn't sent again.
        await harness.drafts.documentChanged(try source("later", id: id, revision: 31), metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: id.rawValue)
        try await Task.sleep(for: .milliseconds(60))
        let total = await harness.relay(0).eventsReceived.count
        XCTAssertEqual(total, 2)
        let kept = await harness.publisher.all.filter { $0.purpose == .draft }
        XCTAssertEqual(kept.count, 1, "only the newest version stays in the outbox")
    }

    private func wrapped(_ text: String, _ key: NostrSecretKey, identifier: String, createdAt: Int64) throws -> NostrEvent {
        let inner = UnsignedEvent(author: key.publicKey, createdAt: createdAt, kind: 30023, tags: [["title", text]], content: text)
        return try DraftWrapper.event(author: key.publicKey, identifier: identifier, targetKind: 30023,
                                      encrypted: NIP44.encryptToSelf(inner.json, with: key), createdAt: createdAt).signed(with: key)
    }

    func testANewerRemoteVersionIsAConflictAndStopsSendingUntilSettled() async throws {
        let key = NostrSecretKey.generate(), harness = try Harness(), document = try source("local")
        let identity = try await ready(harness, document, key: key), id = document.documentID.rawValue
        await harness.drafts.documentChanged(document, metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: id)
        try await eventually("stored") { await harness.relay(0).stored.count == 1 }
        let first = await harness.relay(0).stored.values.first
        let identifier = try XCTUnwrap(first?.unsigned.uniqueTag("d"))
        await harness.relay(0).store(try wrapped("from the other Mac", key, identifier: identifier, createdAt: XCTUnwrap(first).createdAt + 10))
        _ = try await harness.drafts.fetch(identityID: identity.id)
        guard case .conflict(let remote) = await harness.drafts.state(documentID: id, identityID: identity.id) else { return XCTFail("expected a conflict") }
        XCTAssertEqual(remote.content, "from the other Mac")

        let sent = await harness.relay(0).eventsReceived.count
        await harness.drafts.documentChanged(try source("local, more", id: document.documentID, revision: 2), metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: id)
        try await Task.sleep(for: .milliseconds(60))
        let stillSent = await harness.relay(0).eventsReceived.count
        XCTAssertEqual(stillSent, sent, "an unsettled conflict must not overwrite the other version")

        try await harness.drafts.settleConflict(documentID: id, identityID: identity.id)
        await harness.drafts.documentChanged(try source("local, more", id: document.documentID, revision: 2), metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: id)
        try await eventually("local version sent") { await harness.relay(0).eventsReceived.count == sent + 1 }
        let listing = try await harness.drafts.fetch(identityID: identity.id)
        XCTAssertEqual(listing.drafts.map(\.content), ["local, more"])
    }

    func testTypingWithoutAPauseStillGoesOut() async throws {
        var pace = DraftTiming()
        pace.quiet = .milliseconds(400); pace.betweenVersions = .milliseconds(300); pace.longestWait = .milliseconds(300)
        let harness = try Harness(relays: ["one"], pace: pace), id = DocumentID()
        let identity = try await ready(harness, source("", id: id))
        let start = ContinuousClock.now
        var revision: UInt64 = 0
        while ContinuousClock.now - start < .seconds(2) {
            revision += 1
            await harness.drafts.documentChanged(try source("t\(revision)", id: id, revision: revision), metadata: .init(title: "t"), identityID: identity.id)
            try await Task.sleep(for: .milliseconds(4))
        }
        let sent = await harness.relay(0).eventsReceived.count
        XCTAssertGreaterThanOrEqual(sent, 2)
        XCTAssertLessThanOrEqual(sent, 8, "and never faster than its pace")
    }

    func testAnUnansweredConflictIsFoundAgainAfterARelaunch() async throws {
        let key = NostrSecretKey.generate(), harness = try Harness(relays: ["one"]), document = try source("local"), id = document.documentID.rawValue
        let identity = try await ready(harness, document, key: key)
        await harness.drafts.documentChanged(document, metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: id)
        try await eventually("stored") { await harness.relay(0).stored.count == 1 }
        let stored = await harness.relay(0).stored.values.first
        let first = try XCTUnwrap(stored)
        await harness.relay(0).store(try wrapped("from the other Mac", key, identifier: XCTUnwrap(first.unsigned.uniqueTag("d")), createdAt: first.createdAt + 10))
        _ = try await harness.drafts.fetch(identityID: identity.id)

        try await harness.relaunch()
        await harness.drafts.use(privateRelays: harness.urls)
        let early = await harness.drafts.state(documentID: id, identityID: identity.id)
        XCTAssertEqual(early, .newerVersionWaiting)
        let sent = await harness.relay(0).eventsReceived.count
        await harness.drafts.documentChanged(try source("local, more", id: document.documentID, revision: 2), metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: id)
        guard case .conflict(let remote) = await harness.drafts.state(documentID: id, identityID: identity.id) else { return XCTFail("the author has to see it") }
        XCTAssertEqual(remote.content, "from the other Mac")
        let after = await harness.relay(0).eventsReceived.count
        XCTAssertEqual(after, sent)
    }

    func testAMacThatWasAwayLooksBeforeItWrites() async throws {
        let key = NostrSecretKey.generate(), harness = try Harness(relays: ["one"]), document = try source("Chapter 1."), id = document.documentID.rawValue
        await harness.relay(0).set { $0.replaces = true }
        let identity = try await ready(harness, document, key: key)
        await harness.drafts.documentChanged(document, metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: id)
        try await eventually("stored") { await harness.relay(0).stored.count == 1 }
        let stored = await harness.relay(0).stored.values.first
        let first = try XCTUnwrap(stored)
        try await harness.relaunch()
        await harness.drafts.use(privateRelays: harness.urls)
        // Meanwhile something newer arrived under the same address.
        await harness.relay(0).store(try wrapped("Chapter 1. Chapter 2.", key, identifier: XCTUnwrap(first.unsigned.uniqueTag("d")), createdAt: first.createdAt + 5))
        await harness.drafts.documentChanged(try source("Chapter 1. And", id: document.documentID, revision: 2), metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: id)
        guard case .conflict(let remote) = await harness.drafts.state(documentID: id, identityID: identity.id) else { return XCTFail("expected a conflict") }
        XCTAssertEqual(remote.content, "Chapter 1. Chapter 2.")
        let sent = await harness.relay(0).eventsReceived.count
        XCTAssertEqual(sent, 1, "nothing was written over it")
    }

    func testTwoMacsNeverShareAnAddress() async throws {
        let key = NostrSecretKey.generate(), harness = try Harness(relays: ["one"]), document = try source("Chapter 1.")
        await harness.relay(0).set { $0.replaces = true }
        let identity = try await ready(harness, document, key: key)
        await harness.drafts.documentChanged(document, metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: document.documentID.rawValue)
        try await eventually("stored") { await harness.relay(0).stored.count == 1 }
        let sofa = try await harness.anotherMac("sofa", key: key), there = DocumentID()
        let found = try await sofa.drafts.fetch(identityID: sofa.me.id)
        try await sofa.drafts.adopt(XCTUnwrap(found.drafts.first), documentID: there.rawValue, identityID: sofa.me.id)
        await sofa.drafts.documentChanged(try source("Chapter 1. Chapter 2.", id: there), metadata: .init(title: "t"), identityID: sofa.me.id)
        await sofa.drafts.flush(documentID: there.rawValue)
        try await eventually("both stored") { await harness.relay(0).stored.count == 2 }
        let all = try await sofa.drafts.fetch(identityID: sofa.me.id)
        XCTAssertEqual(Set(all.drafts.map(\.content)), ["Chapter 1.", "Chapter 1. Chapter 2."])
    }

    func testARelayThatDoesNotAnswerGetsNothingUntilItDoes() async throws {
        let harness = try Harness(relays: ["one"]), document = try source("a"), id = document.documentID.rawValue
        let identity = try await ready(harness, document)
        await harness.drafts.documentChanged(document, metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: id)
        try await eventually("stored") { await harness.relay(0).stored.count == 1 }
        try await harness.relaunch()
        await harness.drafts.use(privateRelays: harness.urls)
        await harness.relay(0).set { $0.refusesConnections = true }
        await harness.drafts.documentChanged(try source("ab", id: document.documentID, revision: 2), metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: id)
        let waiting = await harness.drafts.state(documentID: id, identityID: identity.id)
        XCTAssertEqual(waiting, .failed(PrivateDraftError.noAnswer.errorDescription!))
        await harness.relay(0).set { $0.refusesConnections = false }
        try await eventually("sent by itself") { await harness.relay(0).eventsReceived.count == 2 }
    }

    func testACopyThatNeedsALoginToComeBackSaysSo() async throws {
        let key = NostrSecretKey.generate(), harness = try Harness(relays: ["private"]), document = try source("three months of work"), id = document.documentID.rawValue
        await harness.relay(0).set { $0.requiresLoginToRead = true; $0.replaces = true }
        let mac = try await harness.anotherMac("mac", key: key), relay = harness.urls[0]
        try await mac.drafts.enable(documentID: id, location: nil, identityID: mac.me.id)
        await mac.drafts.documentChanged(document, metadata: .init(title: "t"), identityID: mac.me.id)
        await mac.drafts.flush(documentID: id)
        try await eventually("told") { await mac.drafts.state(documentID: id, identityID: mac.me.id) == .needsLogin(relay) }
        var settings = RelaySettings(); settings.draftRelays = [relay.description]; settings.loginRelays = [relay.description]
        try await mac.settings.save(settings, for: mac.me.id)
        await mac.pool.closeAll()
        await mac.drafts.loginAllowed()
        let state = await mac.drafts.state(documentID: id, identityID: mac.me.id)
        XCTAssertEqual(state, .accepted(1, total: 1))
        let listing = try await mac.drafts.fetch(identityID: mac.me.id)
        XCTAssertEqual(listing.drafts.map(\.content), ["three months of work"])
    }

    func testExpiredDeletedForeignAndUnreadableDrafts() async throws {
        let key = NostrSecretKey.generate(), harness = try Harness(), document = try source("x"), relay = harness.relay(0)
        let identity = try await ready(harness, document, key: key)
        let now = Clock.now()
        await relay.store(try wrapped("expired", key, identifier: "a", createdAt: now - 100 * 86400))
        await relay.store(try wrapped("old", key, identifier: "b", createdAt: now - 50))
        await relay.store(try DraftWrapper.tombstone(author: key.publicKey, identifier: "b", targetKind: 30023, createdAt: now - 40).signed(with: key))
        await relay.store(try wrapped("foreign", .generate(), identifier: "c", createdAt: now))
        await relay.store(try DraftWrapper.event(author: key.publicKey, identifier: "d", targetKind: 30023, encrypted: "plain text", createdAt: now).signed(with: key))
        await relay.store(try wrapped("fine", key, identifier: "e", createdAt: now))
        await relay.store(try note("ambiguous", key, kind: 31234, createdAt: now, tags: [["d", "f"], ["d", "g"]]))
        let listing = try await harness.drafts.fetch(identityID: identity.id)
        XCTAssertEqual(listing.drafts.map(\.content), ["fine"])
        XCTAssertEqual(listing.unreadable, 1)
    }

    func testRemovingADraftLeavesATombstoneAndADeletionRequest() async throws {
        let harness = try Harness(), document = try source("x")
        let identity = try await ready(harness, document)
        await harness.drafts.documentChanged(document, metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: document.documentID.rawValue)
        try await eventually("stored") { await harness.relay(0).stored.count == 1 }
        let draft = await harness.relay(0).stored.values.first
        try await harness.drafts.removeRemoteDraft(identifier: XCTUnwrap(draft?.unsigned.uniqueTag("d")), identityID: identity.id)
        try await eventually("tombstone and request") { await harness.relay(0).stored.count == 3 }
        let deletion = await harness.relay(0).stored.values.first { $0.kind == 5 }
        XCTAssertEqual(deletion?.tags, [["e", try XCTUnwrap(draft).id.hex], ["k", "31234"]])
        let listing = try await harness.drafts.fetch(identityID: identity.id)
        XCTAssertTrue(listing.drafts.isEmpty)
        let state = await harness.drafts.state(documentID: document.documentID.rawValue, identityID: identity.id)
        XCTAssertEqual(state, .localOnly)
    }

    func testOversizedAndRelaylessDraftsStayLocalWithAReason() async throws {
        let harness = try Harness(), document = try source(String(repeating: "a", count: 1 << 20))
        let identity = try await ready(harness, document)
        await harness.drafts.documentChanged(document, metadata: .init(title: "t"), identityID: identity.id)
        await harness.drafts.flush(documentID: document.documentID.rawValue)
        guard case .failed(let reason) = await harness.drafts.state(documentID: document.documentID.rawValue, identityID: identity.id) else { return XCTFail() }
        XCTAssertTrue(reason.contains("1048576"))
        let sent = await harness.relay(0).received
        XCTAssertTrue(sent.isEmpty)
        await harness.drafts.use(privateRelays: [])
        do { try await harness.drafts.enable(documentID: UUID(), location: nil, identityID: identity.id); XCTFail() }
        catch { XCTAssertEqual(error as? PrivateDraftError, .noPrivateRelays) }
    }

    func testThePrivateRelayListIsEncryptedAndFoundAgain() async throws {
        let key = NostrSecretKey.generate(), harness = try Harness(), document = try source("x")
        let identity = try await ready(harness, document, key: key)
        try await harness.drafts.publishRelayList(identityID: identity.id, writeRelays: [harness.urls[1]])
        try await eventually("list stored") { await harness.relay(1).stored.count == 1 }
        let list = await harness.relay(1).stored.values.first
        XCTAssertEqual(list?.kind, 10013)
        XCTAssertEqual(list?.tags, [])
        XCTAssertFalse(list?.json.contains("one.example") ?? true)
        await harness.relay(1).store(try note("", key, kind: 10002, tags: [["r", "wss://both.example"], ["r", "wss://w.example/", "write"], ["r", "wss://r.example", "read"], ["r", "http://bad"]]))
        let proposed = try await harness.drafts.proposedRelays(identityID: identity.id, from: [harness.urls[1]])
        XCTAssertEqual(proposed.write.map(\.description), ["wss://both.example", "wss://w.example"])
        XCTAssertEqual(proposed.private, [harness.urls[0]])
    }
}

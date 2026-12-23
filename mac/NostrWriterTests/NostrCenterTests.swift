// The rehearsal transport these tests publish to is not part of the released app.
#if DEBUG
import AppKit
import WriterFoundation
import WriterNostr
import XCTest

@MainActor
final class NostrCenterTests: XCTestCase {
    private var folder: URL!
    override func setUp() async throws { folder = FileManager.default.temporaryDirectory.appending(path: "nostr-center-\(UUID())", directoryHint: .isDirectory) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func center() -> NostrCenter { NostrCenter(folder: folder, keys: MemoryKeyStore(), transport: RehearsalTransport()) }

    private func setUp(_ center: NostrCenter) async throws {
        try await center.add(.generate(), label: "Synthetic")
        try await center.save(RelaySettings(publicRelays: RehearsalTransport.relays))
    }

    private func source(_ text: String, id: DocumentID = DocumentID()) throws -> SourceSnapshot {
        try SourceSnapshot(documentID: id, revision: Revision(0), utf8: Data(text.utf8))
    }

    func testWritingAloneTouchesNothing() {
        let center = center()
        center.resumeAtLaunch()
        XCTAssertFalse(center.isInUse)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testReviewPublishesTheCapturedRevisionAndRemembersIt() async throws {
        let center = center(); try await setUp(center)
        let source = try source("# A title\n\nWords.")
        let model = PublishModel(center: center, source: source, location: nil, suggestedTitle: "A title")
        await model.load()
        XCTAssertEqual(model.step, .review)
        XCTAssertFalse(model.isRevision)
        XCTAssertEqual(model.chosenRelays, Set(RehearsalTransport.relays))
        model.topics = "Writing, quiet"; model.publishesDirectly = true
        model.publish()
        let id = try await delivered(model, center)
        let item = try XCTUnwrap(center.item(id))
        XCTAssertEqual(item.event?.content, "Words.", "readers see the title once")
        XCTAssertEqual(item.deliveries.first { $0.relay == "wss://refuses.example" }?.status, .rejected)

        let again = PublishModel(center: center, source: source, location: nil, suggestedTitle: "Other")
        await again.load()
        XCTAssertTrue(again.isRevision)
        XCTAssertEqual(again.metadata.title, "A title")
        XCTAssertEqual(again.topics, "writing, quiet")
        XCTAssertTrue(again.publishesDirectly)
    }

    func testChangedRelaysBringTheReviewBack() async throws {
        let center = center(); try await setUp(center)
        let source = try source("Words.")
        let model = PublishModel(center: center, source: source, location: nil, suggestedTitle: "T")
        await model.load(); model.publishesDirectly = true; model.publish()
        _ = try await delivered(model, center)
        let active = try XCTUnwrap(center.active)
        let found = try await center.services().publisher.article(documentID: source.documentID.rawValue, location: nil, digest: "", identityID: active.id)
        let record = try XCTUnwrap(found)
        try await center.save(RelaySettings(publicRelays: ["wss://accepts.example"]))
        let direct = PublishModel(center: center, source: source, location: nil, suggestedTitle: "T")
        await direct.publishDirectly(record)
        XCTAssertEqual(direct.step, .review)
    }

    func testTheReviewSaysWhetherItIsANewArticle() async throws {
        let center = center(); try await setUp(center)
        let place = "file:///synthetic/essay.md", essay = DocumentID()
        let model = PublishModel(center: center, source: try source("First.", id: essay), location: place, suggestedTitle: "Bees")
        await model.load(); model.publish()
        let first = try await delivered(model, center)
        let other = PublishModel(center: center, source: try source("Something else."), location: place, suggestedTitle: "Wasps")
        await other.load()
        XCTAssertFalse(other.isRevision)
        // Not even the old title turns an announced new article into a revision.
        other.metadata.title = "Bees"
        other.publish()
        let second = try await delivered(other, center)
        XCTAssertNotEqual(center.item(first)?.identifier, center.item(second)?.identifier)
        let revision = PublishModel(center: center, source: try source("First, longer.", id: essay), location: place, suggestedTitle: "Bees")
        await revision.load()
        XCTAssertTrue(revision.isRevision)
        let namesake = PublishModel(center: center, source: try source("Quite another text."), location: place, suggestedTitle: "Bees")
        await namesake.load()
        XCTAssertFalse(namesake.isRevision, "a title alone is no article")
    }

    func testACopiedKeyStaysOnThisMacAndLeavesTheClipboard() {
        let board = NSPasteboard(name: .init("nostr-writer-tests-\(UUID())"))
        defer { board.releaseGlobally() }
        Pasteboard.copySecret("synthetic", to: board)
        XCTAssertEqual(board.string(forType: .string), "synthetic")
        XCTAssertTrue(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
        Pasteboard.forgetSecret()
        XCTAssertNil(board.string(forType: .string))
        Pasteboard.copySecret("synthetic", to: board)
        board.clearContents(); board.setString("copied since", forType: .string)
        Pasteboard.forgetSecret()
        XCTAssertEqual(board.string(forType: .string), "copied since")
    }

    func testReadOnlyIdentityCannotReachTheReview() async throws {
        let center = center()
        try await center.addReadOnly(NostrSecretKey.generate().publicKey)
        let model = PublishModel(center: center, source: try source("Words."), location: nil, suggestedTitle: "T")
        await model.load()
        XCTAssertEqual(model.step, .identity)
    }

    func testQuickPostKeepsItsTextUntilTheOutboxHoldsIt() async throws {
        let center = center()
        let model = QuickPostModel(center: center, desk: .forTests())
        model.text = "A synthetic note."
        let early = await model.post()
        XCTAssertFalse(early)
        XCTAssertEqual(model.text, "A synthetic note.")
        try await setUp(center)
        let posted = await model.post()
        XCTAssertTrue(posted)
        XCTAssertEqual(model.text, "")
        let items = try await center.services().publisher.all
        XCTAssertEqual(items.map(\.purpose), [.note])
    }

    func testQuittingWithoutOpeningQuickPostKeepsItsDraft() async throws {
        let desk = WriterDesk.forTests()
        desk.quickNote = "Not sent yet."
        let model = QuickPostModel(center: center(), desk: desk)
        await model.flush()
        XCTAssertEqual(desk.quickNote, "Not sent yet.")
        await model.load()
        XCTAssertEqual(model.text, "Not sent yet.")
        model.text = ""
        await model.flush()
        XCTAssertEqual(desk.quickNote, "")
    }

    private func delivered(_ model: PublishModel, _ center: NostrCenter) async throws -> UUID {
        for _ in 0..<200 {
            if case .delivery(let id) = model.step, let item = center.item(id), item.accepted > 0,
               item.deliveries.allSatisfy({ $0.status != .waiting || $0.attempts > 0 }),
               item.deliveries.contains(where: { $0.status == .rejected }) { return id }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Not delivered: \(model.problem ?? "no problem reported")")
        throw CancellationError()
    }
}
#endif

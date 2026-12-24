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

    func testWritingAloneTouchesNothing() {
        let center = center()
        center.resumeAtLaunch()
        XCTAssertFalse(center.isInUse)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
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

    func testOneSentenceKeepsItsWordsUntilTheOutboxHoldsThem() async throws {
        let center = center(), desk = WriterDesk.forTests()
        let model = SayModel(center: center, desk: desk, seconds: 0.05)
        model.text = "A synthetic note about #rain."
        model.say()
        XCTAssertFalse(model.soon.isRunning, "nobody to say it as")
        try await setUp(center)
        model.say()
        XCTAssertTrue(model.soon.isRunning)
        try await waitFor("the note") { model.sent != nil }
        XCTAssertEqual(desk.quickNote, "")
        let items = try await center.services().publisher.all
        XCTAssertEqual(items.map(\.purpose), [.note])
        try await waitFor("its arrival") { model.saidWords?.contains("on one relay") == true }
        XCTAssertEqual(center.item(try XCTUnwrap(model.sent))?.event?.tags, [["t", "rain"]])
        XCTAssertTrue(try XCTUnwrap(model.link).hasPrefix("https://njump.me/nevent1"))
        await model.flush()
        XCTAssertEqual(desk.quickNote, "", "what was said doesn't come back as unsent")
        model.rest()
        XCTAssertEqual(model.text, "")
    }

    func testTakenBackOrQuitInTheSecondsBeforeNothingIsSigned() async throws {
        let center = center(), desk = WriterDesk.forTests(); try await setUp(center)
        let model = SayModel(center: center, desk: desk, seconds: 0.4)
        model.text = "Better not."
        model.say()
        try await Task.sleep(for: .milliseconds(330))
        XCTAssertTrue(model.soon.takeBack())
        try await Task.sleep(for: .milliseconds(250))
        model.say()
        await model.flush() // The app ends.
        try await Task.sleep(for: .milliseconds(500))
        let items = try await center.services().publisher.all
        XCTAssertTrue(items.isEmpty); XCTAssertNil(model.sent)
        XCTAssertEqual(desk.quickNote, "Better not.")
    }

    func testAChosenSentenceComesWithALinkToItsArticle() throws {
        let author = NostrSecretKey.generate().publicKey, event = String(repeating: "ab", count: 32)
        let article = ArticleNote.Published(author: author.hex, identifier: "on-bees", publishedAt: 1, createdAt: 1, event: event, relays: ["wss://one.example"], title: "On bees")
        let made = SayModel.made("Bees do not hurry.", from: article)
        XCTAssertTrue(made.content.hasPrefix("Bees do not hurry.\n\nnostr:naddr1"))
        XCTAssertEqual(made.tags.first?.prefix(2), ["q", article.address])
        let model = SayModel(center: center(), desk: .forTests())
        model.text = "Unsent."
        model.begin(with: " Bees do not hurry. ", from: article)
        XCTAssertEqual(model.text, "Unsent.\n\nBees do not hurry.", "nothing unsent is lost")
    }

    func testQuittingWithoutOpeningTheCardKeepsItsDraft() async throws {
        let desk = WriterDesk.forTests()
        desk.quickNote = "Not sent yet."
        let model = SayModel(center: center(), desk: desk)
        await model.flush()
        XCTAssertEqual(desk.quickNote, "Not sent yet.")
        await model.load()
        XCTAssertEqual(model.text, "Not sent yet.")
        model.text = ""
        await model.flush()
        XCTAssertEqual(desk.quickNote, "")
    }
}
#endif

// The rehearsal relays these tests publish to are not part of the released app.
#if DEBUG
import AppKit
import WriterExport
import WriterFoundation
import WriterNostr
import XCTest

@MainActor
final class PublishTests: XCTestCase {
    private var folder: URL!, before: WriterDesk!, desk: WriterDesk!
    private var open: [WriterDocument] = []

    override func setUp() async throws {
        PrivateClipboard.use()
        _ = NSApplication.shared
        folder = FileManager.default.temporaryDirectory.appending(path: "publish-\(UUID())", directoryHint: .isDirectory)
        before = WriterDesk.current; desk = .forTests()
    }
    override func tearDown() async throws {
        for document in open { document.close() }
        open = []
        await desk.settle(); await desk.closeKeeper(); await desk.versions.close()
        try? FileManager.default.removeItem(at: desk.folder); try? FileManager.default.removeItem(at: folder)
        WriterDesk.current = before
    }

    private func center(_ relays: [String] = ["wss://accepts.example"]) async throws -> NostrCenter {
        let center = NostrCenter(folder: folder.appending(path: "nostr"), keys: MemoryKeyStore(), transport: RehearsalTransport())
        try await center.add(.generate(), label: "Clara")
        try await center.save(RelaySettings(publicRelays: relays))
        return center
    }

    private func document(_ text: String, _ center: NostrCenter) throws -> WriterDocument {
        let document = try WriterDocument.forTests(text, desk: desk)
        document.nostr = center
        open.append(document)
        return document
    }

    private func model(_ document: WriterDocument, _ center: NostrCenter) async throws -> PublishModel {
        let model = PublishModel(document: document, center: center)
        model.open()
        try await waitFor("the look at the relays") { model.stage == .ready && (!model.text.content.isEmpty || document.page.text.length == 0) }
        return model
    }

    private func publish(_ model: PublishModel, _ center: NostrCenter) async throws -> OutboxItem {
        XCTAssertTrue(model.canPublish, "\(model.remarks) \(String(describing: model.question))")
        model.publish()
        try await waitFor("the article") { model.item?.arrived ?? 0 > 0 || model.problem != nil }
        XCTAssertNil(model.problem)
        return try XCTUnwrap(model.item)
    }

    func testAnArticleGoesOutComesBackAndIsRevisedAtTheSameAddress() async throws {
        let center = try await center(), document = try document("# On paying attention\n\nShe never looked up while she did it. I thought it was thrift.\n", center)
        let first = try await model(document, center)
        XCTAssertEqual(first.mode, .new)
        first.set(summary: "Why I stay with one sentence."); first.add(topic: "Writing, #attention")
        try await waitFor("the summary") { first.text.summary.hasPrefix("Why") && first.text.topics.count == 2 }
        let item = try await publish(first, center), event = try XCTUnwrap(item.event)
        XCTAssertEqual(event.content, "She never looked up while she did it. I thought it was thrift.\n")
        XCTAssertEqual(event.tags.map { $0[0] }, ["d", "title", "summary", "published_at", "t", "t", "L", "l"])
        XCTAssertEqual(event.tags.last, ["l", "en", "ISO-639-1"])
        XCTAssertEqual(event.tags[0][1], "on-paying-attention")
        XCTAssertEqual(first.mode, .sent)
        XCTAssertTrue(PublishWords.arrival(item).title.hasPrefix("Published at"))
        XCTAssertEqual(document.note.published, ["30023:\(event.id.hex)"])

        // Another day, the same text.
        let again = try await model(document, center)
        try await waitFor("the same") { again.mode == .settled }
        XCTAssertFalse(again.canPublish)
        XCTAssertTrue(try XCTUnwrap(again.link).hasPrefix("https://njump.me/naddr1"))

        // A new title doesn't move the article.
        again.set(title: "On attention")
        XCTAssertTrue(document.page.editor.string.hasPrefix("# On attention\n\nShe"))
        document.page.editor.insertText(" I know now that she was getting ready.", replacementRange: NSRange(location: document.page.text.length - 1, length: 0))
        again.textChanged()
        try await waitFor("the revision") { again.mode == .revision && again.text.title == "On attention" && again.text.content.contains("ready") }
        let second = try await publish(again, center), revised = try XCTUnwrap(second.event)
        XCTAssertEqual(revised.tags[0], ["d", "on-paying-attention"])
        XCTAssertEqual(revised.tags.first { $0[0] == "published_at" }, event.tags.first { $0[0] == "published_at" })
        XCTAssertGreaterThan(revised.createdAt, event.createdAt)
        let services = try await center.services()
        let there = await services.pool.fetch(.init(authors: [event.author], kinds: [30023], limit: 10), from: center.relays.publicURLs, identityID: nil).events
        XCTAssertEqual(there.map(\.id), [revised.id], "one article, the newest")
    }

    func testTheSameTitleAsksBeforeItReplacesAnything() async throws {
        let center = try await center()
        _ = try await publish(try await model(try document("# Bees\n\nThe first text about them.\n", center), center), center)
        let other = try await model(try document("# Bees\n\nQuite another one.\n", center), center)
        other.publish()
        try await waitFor("the question") { other.question != nil }
        guard case .taken("bees", let found) = other.question else { return XCTFail("\(String(describing: other.question))") }
        XCTAssertEqual(found?.content, "The first text about them.\n")
        XCTAssertFalse(other.canPublish)
        other.isNewOne()
        let item = try await publish(other, center)
        XCTAssertEqual(item.identifier, "bees-2")
    }

    func testATextThatLostItsRecordIsRecognised() async throws {
        let center = try await center(), words = "# Bees\n\nThey do not hurry at all, and still they are never late for anything. Nobody has told them what an hour is. I have watched them for a whole summer and learned to sit still. That is more than most teachers have managed with me.\n"
        _ = try await publish(try await model(try document(words, center), center), center)
        let copy = try await model(try document(words.replacingOccurrences(of: "Nobody", with: "No one"), center), center)
        guard case .likely(let found) = copy.question else { return XCTFail("not recognised") }
        copy.isRevision(of: found)
        try await waitFor("the look") { copy.stage == .ready && copy.look != nil }
        XCTAssertEqual(copy.published?.identifier, "bees"); XCTAssertEqual(copy.mode, .revision)
    }

    func testANewerVersionFromElsewhereIsJoinedAndNeverOverwritten() async throws {
        let center = try await center(), document = try document("# Bees\n\nOne stays. Two stays.\n", center)
        _ = try await publish(try await model(document, center), center)
        // Another app of the author revises it.
        let services = try await center.services(), identity = try XCTUnwrap(center.active), author = try identity.publicKey
        let note = try XCTUnwrap(document.note.article.flatMap(ArticleNote.init)?.article(of: author.hex))
        let text = PublicText.make(source: "# Bees\n\nOne stays. Two stays. Three came from elsewhere.\n")
        let item = try await services.publisher.publish(text, of: SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data("x".utf8)), location: nil, to: center.relays.publicURLs, as: identity.id, at: .init(identifier: note.identifier, publishedAt: note.publishedAt, after: note.createdAt + 5))
        try await waitFor("its arrival") { center.item(item.id)?.arrived == 1 }

        document.page.editor.insertText("Mine is new. ", replacementRange: NSRange(location: 8, length: 0))
        let model = try await model(document, center)
        XCTAssertNotNil(model.newer); XCTAssertFalse(model.canPublish)
        model.bringIn()
        XCTAssertEqual(document.page.editor.string, "# Bees\n\nMine is new. One stays. Two stays. Three came from elsewhere.\n")
        XCTAssertNil(model.newer)
        try await waitFor("the joined text") { model.text.content.contains("Three") }
        XCTAssertTrue(model.canPublish)
    }

    func testAPictureThatDoesNotArriveHoldsTheArticle() async throws {
        let center = try await center(), folder = desk.folder.appending(path: "texts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 6, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let picture = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let document = try document("# Rain\n\nWords.\n", center)
        _ = await document.saveNow()
        try XCTSkipIf(document.fileURL == nil, "the text got no file here")
        let model = try await model(document, center)
        model.setCover(.data(picture))
        try await waitFor("the picture") { model.coverImage != nil }
        model.publish()
        try await waitFor("the question about a server") { model.needsServer }
        XCTAssertNil(model.published)

        ApplicationEnvironment.defaults.set("https://pictures.example", forKey: NostrCenter.pictureServersKey)
        defer { ApplicationEnvironment.defaults.removeObject(forKey: NostrCenter.pictureServersKey) }
        let web = Shelf(); web.isDown = true; center.web = web
        model.publish()
        try await waitFor("the failure") { model.problem?.contains("server") == true && model.stage == .ready && web.asked > 0 }
        XCTAssertNil(model.published); XCTAssertTrue(center.publications.isEmpty)
        web.isDown = false
        let item = try await publish(model, center)
        let image = try XCTUnwrap(item.event?.tags.first { $0[0] == "image" }?[1])
        XCTAssertTrue(image.hasPrefix("https://pictures.example/"))
        let count = web.asked
        document.page.editor.insertText("More. ", replacementRange: NSRange(location: 8, length: 0))
        model.textChanged()
        try await waitFor("the revision") { model.mode == .revision && model.text.content.contains("More") }
        _ = try await publish(model, center)
        XCTAssertEqual(web.asked, count, "a picture goes out once")
    }

    /// Two hundred texts made of everything: the page shows each word that goes
    /// out, and none that doesn't.
    func testThePageShowsWhatGoesOut() {
        var chance = SystemRandomNumberGenerator()
        let words = ["light", "Übung", "slowly", "naïve", "house", "42", "she", "said", "rain", "stone", "ear"]
        func some(_ count: Int) -> String { (0..<count).map { _ in words.randomElement(using: &chance)! }.joined(separator: " ") }
        for _ in 0..<200 {
            var source = "# \(some(3))\n\n"
            for _ in 0..<Int.random(in: 3...12, using: &chance) {
                switch Int.random(in: 0..<11, using: &chance) {
                case 0: source += "## \(some(2))\n\n"
                case 1: source += "> \(some(6)). \(some(3))\n\n"
                case 2: source += "- \(some(3))\n- **\(some(2))** \(some(1))\n\n"
                case 3: source += "```\n\(some(4))\n```\n\n"
                case 4: source += "| \(some(1)) | \(some(1)) |\n|---|---|\n| \(some(2)) | *\(some(1))* |\n\n"
                case 5: source += "\(some(4))[^1] \(some(2)).\n\n[^1]: \(some(5))\n\n"
                case 6: source += "\(some(3)) <!-- never this secret --> \(some(2))\n\n"
                case 7: source += "\(some(3)) [\(some(2))](https://example.com/\(words[4])) \(some(2)).\n\n"
                case 8: source += "1. \(some(4))\n2. \(some(2))\n\n"
                default: source += "\(some(12)). *\(some(2))* and `\(some(1))` \(some(6)).\n\n"
                }
            }
            let text = PublicText.make(source: source), page = ReaderText().set(text.content).string
            func counted(_ text: String) -> [Substring: Int] { text.split { !$0.isLetter }.filter { words.contains(String($0)) || $0 == "secret" }.reduce(into: [:]) { $0[$1, default: 0] += 1 } }
            // The address of a link isn't read, only clicked.
            var out = text.content.replacingOccurrences(of: "](https://example.com/house)", with: "]")
            if let range = out.range(of: "[^1]:"), out.range(of: "[^1]:", range: range.upperBound..<out.endIndex) != nil { continue }
            out = out.replacingOccurrences(of: "[^1]", with: "")
            XCTAssertEqual(counted(page), counted(out), "\(source)\n----\n\(page)")
            XCTAssertFalse(page.contains("secret"))
        }
    }

    func testWhatIsNewLiesUnderTheWordsThatAreNew() {
        let then = "I thought it was thrift. We talk about attention.\nIt does not keep.", now = "I thought it was thrift. We talk about attention as something.\nIt does not keep. Nothing does."
        let (tints, said) = PublishController.compare(then, now)
        XCTAssertEqual(said, "One sentence is new, one changed.")
        let marked = tints.map { (now as NSString).substring(with: $0.range) }.joined(separator: "|")
        XCTAssertTrue(marked.contains("as something") && marked.contains("Nothing does."), marked)
        XCTAssertFalse(marked.contains("thrift"))
    }

    func testTheColumnStandsWhereItStandsInWrite() {
        let usual = PublishView.places(in: 1240), small = PublishView.places(in: 760)
        XCTAssertEqual(usual.column, 280...920); XCTAssertEqual(usual.rail, 992)
        XCTAssertEqual(small.column.lowerBound, 24)
        XCTAssertLessThanOrEqual(small.column.upperBound + 32, small.rail); XCTAssertLessThanOrEqual(small.rail + 224 + 24, 760)
    }

    func testAPageCanBeShownAndLeft() async throws {
        let center = try await center(), document = try document("# Rain\n\nIt rains on the roof and on the stone.\n", center), window = document.page
        window.go(to: .publish)
        let publish = try XCTUnwrap(window.publish)
        try await waitFor("the page") { publish.page.body.string.contains("It rains") && publish.model.stage == .ready }
        XCTAssertEqual(publish.page.title.string, "Rain")
        window.showPages(nil)
        XCTAssertNotNil(window.preview); XCTAssertNotNil(window.publish)
        window.showPages(nil)
        XCTAssertNil(window.preview); XCTAssertNotNil(window.publish)
        window.go(to: .write)
        XCTAssertNil(window.publish)
    }

    func testCopiedWordsCarryNoColourOfThePaper() throws {
        let board = NSPasteboard(name: .init("nostr-writer-tests-\(UUID())"))
        defer { board.releaseGlobally() }
        ReaderBody.board(ReaderText().set("Some *leaning* words."), board)
        XCTAssertEqual(board.string(forType: .string), "Some leaning words.")
        let words = try XCTUnwrap(board.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) })
        words.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: words.length)) { colour, _, _ in XCTAssertNil(colour) }
        XCTAssertNotNil(board.data(forType: .html))
    }
}

/// A picture server that gives back what it was given.
private final class Shelf: WebFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String: Data] = [:], count = 0, down = false
    var isDown: Bool { get { lock.withLock { down } } set { lock.withLock { down = newValue } } }
    var asked: Int { lock.withLock { count } }
    func send(_ request: WebRequest) async throws -> WebAnswer {
        try lock.withLock {
            if request.method == "PUT" { count += 1 }
            if down { throw URLError(.cannotConnectToHost) }
            guard request.method == "PUT", let body = request.body else { return .init(status: 200, body: kept[request.url.lastPathComponent] ?? Data()) }
            let digest = Hex.encode(SourceSnapshot.sha256(body))
            kept[digest + ".png"] = body
            return .init(status: 201, body: Data("{\"url\":\"https://pictures.example/\(digest).png\",\"sha256\":\"\(digest)\"}".utf8))
        }
    }
}
#endif

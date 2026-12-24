import AppKit
import PDFKit
import WriterFoundation
import WriterNostr
import WriterStorage
import XCTest

/// Two Macs with a folder each, and relays that exist only here.
@MainActor
final class SyncAppTests: XCTestCase {
    private let suite = "com.mariusschober.nostrwriter.tests.sync"
    private var relays: HomeRelays!
    private var before: WriterDesk!
    private var desks: [WriterDesk] = []

    override func setUp() async throws {
        PrivateClipboard.use(); TestDocuments.use()
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        _ = NSApplication.shared
        relays = HomeRelays("one", "two")
        before = WriterDesk.current
    }

    override func tearDown() async throws {
        for desk in desks {
            await desk.secondCopy.finish()
            for document in NSDocumentController.shared.documents.compactMap({ $0 as? WriterDocument }) where document.desk === desk { document.close() }
            await desk.settle(); await desk.closeKeeper(); await desk.versions.close()
            try? FileManager.default.removeItem(at: desk.folder)
        }
        desks = []
        WriterDesk.current = before
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
    }

    private func mac(_ machine: String, folder: URL? = nil, versions: MemoryShelf = MemoryShelf(), key: MemoryShelf = MemoryShelf()) -> WriterDesk {
        let desk = WriterDesk.forTests(folder, shelf: versions, libraryShelf: key)
        var timing = LibrarySync.Timing()
        timing.pause = .milliseconds(30); timing.latest = .milliseconds(200); timing.others = .milliseconds(300); timing.readBack = .milliseconds(50)
        timing.retries = [.milliseconds(80)]; timing.burst = 5_000
        desk.secondCopy.world = .init(transport: relays, asking: relays, timing: timing, machine: machine, isInFront: { true })
        desks.append(desk)
        return desk
    }

    private func add(_ name: String, to desk: WriterDesk) async throws {
        let outcome = try await desk.secondCopy.add("wss://\(name).example")
        guard case .works = outcome else { return XCTFail("\(outcome)") }
    }

    private func join(_ desk: WriterDesk, _ other: WriterDesk) async throws {
        let sheet = try other.secondCopy.sheet(), (found, good, wantsName) = await desk.secondCopy.look(with: sheet, mayUseName: false)
        XCTAssertTrue(found.problems.isEmpty, "\(found.problems)"); XCTAssertFalse(wantsName); XCTAssertEqual(good.count, sheet.relays.count)
        try await desk.secondCopy.join(sheet, good)
    }

    private func words(_ desk: WriterDesk, _ name: String) -> String? { try? String(contentsOf: desk.home.appending(path: name), encoding: .utf8) }

    func testASheetAndARelayBringEverythingToAnotherMac() async throws {
        let one = mac("one"), two = mac("two")
        WriterDesk.current = two
        let text = try WriterDocument.make(Data("A pencil is a good tool.\n\nIt asks for nothing.\n".utf8), name: "On pencils", desk: one)
        text.makeWindowControllers()
        try FileManager.default.createDirectory(at: one.home.appending(path: "Essays"), withIntermediateDirectories: true)
        try Data("A closed text.\n".utf8).write(to: one.home.appending(path: "Essays/Closed.md"))
        try await add("one", to: one)
        try await waitFor("both texts to be read back", seconds: 15) { one.secondCopy.status.relays.first?.kept == 2 }
        XCTAssertEqual(CopiesWords.head(one.secondCopy.status, isOn: true, count: 2), "All 2 texts are in at least two places.")

        try Data("Mine was here before.\n".utf8).write(to: two.home.appending(path: "Mine.md"))
        try await join(two, one)
        try await waitFor("the texts on the other Mac", seconds: 15) { self.words(two, "On pencils.md") != nil && self.words(two, "Essays/Closed.md") != nil }
        XCTAssertEqual(words(two, "On pencils.md"), "A pencil is a good tool.\n\nIt asks for nothing.\n")
        try await waitFor("what was there before to come here", seconds: 15) { self.words(one, "Mine.md") == "Mine was here before.\n" }

        // Written on in the first, and it stands in the closed file of the second.
        text.page.editor.setSelectedRange(NSRange(location: text.page.editor.string.utf16.count, length: 0))
        text.type("Only for a knife.\n")
        await text.saveNow()
        try await waitFor("the new sentence", seconds: 15) { self.words(two, "On pencils.md")?.hasSuffix("Only for a knife.\n") == true }
        for relay in relays.all.values { for line in await relay.traffic { XCTAssertFalse(line.contains("pencil") || line.contains("Essays")) } }
    }

    func testWordsComeInAroundTheCaretAndStandBesideTheirLines() async throws {
        let one = mac("one"), two = mac("two")
        let here = try WriterDocument.make(Data("First sentence here.\n\nMiddle of the text.\n\nLast sentence here.\n".utf8), name: "Shared", desk: one)
        here.makeWindowControllers()
        try await add("one", to: one)
        try await waitFor("the first copy", seconds: 15) { one.secondCopy.status.relays.first?.kept == 1 }
        WriterDesk.current = two
        try await join(two, one)
        try await waitFor("the text there", seconds: 15) { self.words(two, "Shared.md") != nil }
        let known = LibraryText(path: two.home.appending(path: "Shared.md").path, number: here.documentID.rawValue)
        let there = try await two.keeper.opened(known)
        there.makeWindowControllers()

        let window = here.page, editor = window.editor
        editor.setSelectedRange(NSRange(location: 32, length: 0))
        let after = (editor.string as NSString).substring(from: 32)
        there.page.editor.setSelectedRange(NSRange(location: 20, length: 0))
        there.type(" It was written far away.")
        await there.saveNow()
        try await waitFor("the words here", seconds: 15) { editor.string.contains("far away.") }
        XCTAssertTrue((editor.string as NSString).substring(from: editor.selectedRange().location).hasPrefix(after), "The caret stays at its words")
        let arrival = try XCTUnwrap(here.arrival)
        XCTAssertEqual(arrival.sentences, 1)
        XCTAssertNotNil(window.otherMacs)
        XCTAssertNil(editor.textStorage?.attribute(.backgroundColor, at: 25, effectiveRange: nil), "A bar beside it, no colour behind it")
        here.undoManager?.undo()
        XCTAssertFalse(editor.string.contains("far away."), "It can be taken back like anything else")
    }

    func testTwoSentencesForOnePlaceAndAChoice() async throws {
        let desk = mac("one")
        let place = TextMerge.Place(first: "Then I can start. ", second: "Then I let it go. ", isChoice: true)
        let document = try WriterDocument.forTests("So I stay. Then I can start. Then I let it go. \n\nThe end.\n", desk: desk)
        document.note.twice = [place]
        document.page.showOtherMac()
        let other = try XCTUnwrap(document.page.otherMacs), pair = try XCTUnwrap(other.pairs.first)
        other.keep(pair, isFirst: true)
        XCTAssertEqual(document.page.editor.string, "So I stay. Then I can start.\n\nThe end.\n")
        XCTAssertNil(document.note.twice); XCTAssertTrue(other.pairs.isEmpty)
        document.undoManager?.undo()
        document.note.twice = [place]
        document.page.showOtherMac()
        try other.keep(XCTUnwrap(other.pairs.first), isFirst: false)
        XCTAssertEqual(document.page.editor.string, "So I stay. Then I let it go. \n\nThe end.\n")
        // Whoever simply writes on has chosen as well.
        document.undoManager?.undo()
        document.note.twice = [place]
        document.page.showOtherMac()
        document.page.editor.setSelectedRange(NSRange(location: 15, length: 0))
        document.type("really ")
        XCTAssertNil(document.note.twice)
    }

    func testAFolderThatIsGoneTellsNobodyToDeleteAnything() async throws {
        let one = mac("one"), files = FileManager.default
        for number in 1...5 { try Data("Text number \(number).\n".utf8).write(to: one.home.appending(path: "Text \(number).md")) }
        try await add("one", to: one)
        try await waitFor("all of them", seconds: 15) { one.secondCopy.status.relays.first?.kept == 5 }
        let away = one.folder.appending(path: "Elsewhere")
        try files.moveItem(at: one.home, to: away)
        try files.createDirectory(at: one.home, withIntermediateDirectories: true)
        one.keeper.begin(); await one.keeper.settle()
        one.secondCopy.filesChanged()
        await one.secondCopy.checkNow()
        try await waitFor("the question", seconds: 15) { one.secondCopy.status.lost.count == 5 }
        let found = await one.secondCopy.look(with: try one.secondCopy.sheet(), mayUseName: false).found
        XCTAssertEqual(found.texts.count, 5)
        XCTAssertTrue(found.texts.allSatisfy { !$0.version.isInTrash && !$0.version.isGone })
        await one.secondCopy.bringBackMissing()
        try await waitFor("them to come back", seconds: 15) { (1...5).allSatisfy { self.words(one, "Text \($0).md") == "Text number \($0).\n" } }
    }

    func testAMissingKeyIsNeverMadeAnew() async throws {
        let versions = MemoryShelf(), key = MemoryShelf(), one = mac("one", versions: versions, key: key)
        try Data("Words.\n".utf8).write(to: one.home.appending(path: "Words.md"))
        try await add("one", to: one)
        let number = UUID(), sheet = try one.secondCopy.sheet()
        await one.versions.keep(Data("An earlier wording.".utf8), of: number, reason: .begin)
        await one.secondCopy.finish(); await one.versions.close()
        try versions.forget(); try key.forget()

        let same = mac("one", folder: one.folder, versions: versions, key: key)
        XCTAssertThrowsError(try same.secondCopy.key()); XCTAssertTrue(same.secondCopy.isKeyMissing)
        XCTAssertNil(try key.read())
        let lost = await same.versions.versions(of: number)
        XCTAssertTrue(lost.isEmpty); XCTAssertNil(try versions.read(), "No other key takes its place")
        try await same.secondCopy.join(sheet, same.secondCopy.settings.relays)
        XCTAssertFalse(same.secondCopy.isKeyMissing)
        let back = await same.versions.lastText(of: number)
        XCTAssertEqual(back, Data("An earlier wording.".utf8), "The sheet opens the versions as well")
    }

    func testTheSheetCanBeReadByAMachineAndByAPerson() throws {
        let key = try LibraryKey(code: "nwlib1pnce7df3cjggqaurhz8lrrevhprurcmqdv8rct2nxadqcxpspfdqzmtj4y")
        let sheet = RecoverySheet(key: key, relays: ["wss://relay.example", "wss://nostr.land"])
        XCTAssertEqual(key.groups.first, "nwlib1"); XCTAssertEqual(key.groups.count, 16)
        for size in [NSSize(width: 595, height: 842), NSSize(width: 612, height: 792)] {
            let page = RecoverySheetPaper(sheet: sheet, library: "Writer", paper: size), pdf = page.pdf
            let document = try XCTUnwrap(PDFDocument(data: pdf))
            XCTAssertEqual(document.pageCount, 1)
            let words = try XCTUnwrap(document.string)
            for said in ["The key to your texts", "Keep it like a passport.", "From then on this one opens nothing new.", "Your relays: wss://relay.example, wss://nostr.land"] {
                XCTAssertTrue(words.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "  ", with: " ").contains(said), "\(size): \(said)")
            }
            let url = FileManager.default.temporaryDirectory.appending(path: "sheet-\(UUID()).pdf")
            defer { try? FileManager.default.removeItem(at: url) }
            try pdf.write(to: url)
            XCTAssertEqual(SquareReader.read(url), sheet.square)
        }
    }

    func testTheOneQuestionIsAskedOnce() async throws {
        let desk = mac("one"), document = try WriterDocument.forTests(String(repeating: "word ", count: 1_050), desk: desk), window = document.page
        XCTAssertEqual(window.copiesNotes.map(\.id), ["second copy"])
        window.copiesNotes[0].buttons[1].action()
        XCTAssertTrue(window.copiesNotes.isEmpty)
        let short = try WriterDocument.forTests("Few words.", desk: mac("two"))
        XCTAssertTrue(short.page.copiesNotes.isEmpty)
    }

    func testThePageCopiesComesAndGoes() async throws {
        let document = try WriterDocument.forTests("Words.", desk: mac("one")), window = document.page
        window.showCopies(nil)
        XCTAssertNotNil(window.copies); XCTAssertNil(window.frame.places.chosen)
        window.copies?.model.enter(.join)
        window.copies?.model.code = "nwlib1 pnce 7dfb"
        XCTAssertEqual(window.copies?.model.codeProblem, "“b” can’t occur in a code.")
        window.go(to: .write)
        XCTAssertNil(window.copies); XCTAssertEqual(window.frame.places.chosen, .write)
    }

    func testWhatItSays() {
        XCTAssertEqual(CopiesWords.clock(3 * 86_400), "This Mac’s clock is 3 days ahead.")
        XCTAssertEqual(CopiesWords.clock(-3_700), "This Mac’s clock is 1 hour behind.")
        var status = SyncStatus(); status.texts = 212
        var good = SyncStatus.Relay(relay: SyncRelay(address: "wss://one.example")); good.kept = 212; good.checked = Date(); good.state = .inStep
        var bad = SyncStatus.Relay(relay: SyncRelay(address: "wss://two.example")); bad.kept = 211; bad.missing = 1; bad.state = .refusing("error: content is too large")
        status.relays = [good, bad]
        XCTAssertEqual(CopiesWords.head(status, isOn: true, count: 212), "All 212 texts are in at least two places.")
        XCTAssertEqual(CopiesWords.relay(bad, of: status).text, "Refused something: too large for it. The other one has it.")
        XCTAssertFalse(CopiesWords.relay(bad, of: status).isWell)
        XCTAssertEqual(CopiesWords.head(SyncStatus(), isOn: false, count: 14), "All 14 texts are on this Mac, and nowhere else.")
        XCTAssertEqual(CopiesWords.folder(of: ["Essays/One.md", "Essays/Deep/Two.md"]), "Essays"); XCTAssertNil(CopiesWords.folder(of: ["One.md"]))
        XCTAssertEqual(Arrival(places: [], sentences: 4, at: Date()).title, "From another Mac")
        XCTAssertTrue(Arrival(places: [], sentences: 4, at: Date()).said.hasPrefix("Four sentences. They came in at"))
    }
}

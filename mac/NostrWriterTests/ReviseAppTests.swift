import AppKit
import WriterFoundation
import WriterStorage
import XCTest

/// Reading over a text: the lenses, what they leave beside it, and that nothing
/// but the author's own key changes a word.
@MainActor
final class ReviseAppTests: XCTestCase {
    private static let essay = """
    # Rooms

    The room was quiet. I wrote a line. It stood there. Then I basically wrote another one, and after that I went on and on, because the morning was long and the light came in from the side and nobody called, and when I looked up it was noon and the page was full of words that I would keep, or at least most of them, I thought.

    A door closed somewhere. The house was awake.
    """

    private let suite = "com.mariusschober.nostrwriter.tests.revise"

    override func setUp() {
        super.setUp()
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
        super.tearDown()
    }

    private func open(_ text: String = essay) throws -> (WriterDocument, WriterWindowController) {
        PrivateClipboard.use()
        let document = try WriterDocument.forTests(text, desk: .forTests())
        let window = document.page
        window.window?.setContentSize(NSSize(width: 1240, height: 800))
        window.window?.layoutIfNeeded()
        return (document, window)
    }

    private func put(_ words: String, at place: Int, as origin: EditOrigin, in window: WriterWindowController) {
        window.gateway.takeIn(as: origin) { window.editor.textStorage?.replaceCharacters(in: NSRange(location: place, length: 0), with: words) }
    }

    /// The test bundle has no resources; the lists lie beside the sources.
    private static let lists = LensWork.read(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "NostrWriter/Resources/Words"))

    private func wait(_ what: String, _ isTrue: () -> Bool) async throws {
        for _ in 0..<200 { if isTrue() { return }; try await Task.sleep(for: .milliseconds(20)) }
        XCTFail("Waited for \(what)")
    }

    private func press(_ code: UInt16, _ letters: String = "", _ flags: NSEvent.ModifierFlags = [], in editor: NSTextView) {
        editor.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: editor.window?.windowNumber ?? 0, context: nil, characters: letters, charactersIgnoringModifiers: letters, isARepeat: false, keyCode: code)!)
    }

    func testTheLensComesBackAndTheSameKeyTakesTheNextOne() throws {
        let (document, window) = try open()
        window.showRevise(nil)
        XCTAssertEqual(window.revise?.lens, .rhythm)
        window.showRevise(nil)
        XCTAssertEqual(window.revise?.lens, .words)
        window.go(to: .write)
        XCTAssertNil(window.revise)
        window.showRevise(nil)
        XCTAssertEqual(window.revise?.lens, .words)
        XCTAssertEqual(document.lens, .words)
    }

    func testRhythmPointsAtTheLongSentenceAndLetsItBe() async throws {
        let (document, window) = try open()
        window.showRevise(nil)
        let revise = try XCTUnwrap(window.revise)
        try await wait("the mark") { revise.chosen != nil }
        let mark = try XCTUnwrap(revise.chosen)
        XCTAssertTrue(mark.title.contains("words"), mark.title)
        let before = window.editor.string
        XCTAssertTrue(revise.escape())
        XCTAssertEqual(document.meant.count, 1)
        XCTAssertFalse(revise.marks.contains { $0.isSame(as: mark) })
        XCTAssertEqual(window.editor.string, before)
        revise.textChanged()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(revise.marks.contains { $0.isSame(as: mark) }, "What was let be stays so")
    }

    func testReturnRemovesOneWordAndUndoBringsItBack() async throws {
        let (_, window) = try open()
        window.beginRevise(.words)
        window.revise?.lists = Self.lists
        window.revise?.show(.words)
        let revise = try XCTUnwrap(window.revise), before = window.editor.string
        try await wait("the word") { revise.marks.contains { $0.title.contains("basically") } }
        revise.choose(revise.marks.first { $0.title.contains("basically") })
        press(36, "\r", in: window.editor)
        XCTAssertEqual(window.editor.string, before.replacingOccurrences(of: "basically ", with: ""))
        window.writerDocument.undoManager?.undo()
        XCTAssertEqual(window.editor.string, before)
    }

    func testTypingWhileAMarkIsChosenGoesIntoTheText() async throws {
        let (_, window) = try open()
        window.showRevise(nil)
        let revise = try XCTUnwrap(window.revise)
        try await wait("the mark") { revise.chosen != nil }
        let place = try XCTUnwrap(revise.chosen).range.lowerBound
        press(0, "a", in: window.editor)
        XCTAssertNil(revise.chosen)
        XCTAssertLessThanOrEqual(abs(window.editor.selectedRange().location - place), 1)
    }

    func testWhereWordsCameFromIsKeptWhileOneWrites() throws {
        let (document, window) = try open("One sentence of mine. ")
        document.note.sources = SourceMarks()
        window.editor.setSelectedRange(NSRange(location: 22, length: 0))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("Somebody else wrote this whole sentence.", forType: .string)
        window.editor.paste(nil)
        XCTAssertEqual(document.sourceMarks.map(\.0.kind), [.pasted])
        window.editor.setSelectedRange(NSRange(location: 0, length: 0))
        window.editor.breakUndoCoalescing()
        document.type("Before. ")
        XCTAssertEqual(document.sourceMarks.first?.1, 30..<70)
        XCTAssertTrue(document.sourceTally.contains("pasted"), document.sourceTally)
        document.undoManager?.undo(); document.undoManager?.undo()
        XCTAssertTrue(document.sourceMarks.isEmpty)
    }

    func testAPassageLiesBesideAndComesBackWhereItWas() throws {
        let (document, window) = try open("First here. Second there. Third after.")
        window.editor.setSelectedRange(NSRange(location: 15, length: 0))
        window.page.setSelectionAside(nil)
        XCTAssertEqual(window.editor.string, "First here. Third after.")
        XCTAssertEqual(document.aside.passages.count, 1)
        XCTAssertNotNil(window.asideList)
        window.asideList?.put(document.aside.passages[0], whereItWas: true)
        XCTAssertEqual(window.editor.string, "First here. Second there. Third after.")
        XCTAssertTrue(document.aside.passages.isEmpty)
    }

    func testInOwnWordsThePassageGoesAndLiesBeside() throws {
        let (document, window) = try open("Their long thought about rooms. ")
        window.editor.setSelectedRange(NSRange(location: 0, length: 31))
        window.sayInOwnWords(nil)
        XCTAssertNotNil(window.ownWords)
        put("Mine.", at: 32, as: .directNativeInput, in: window)
        window.finishOwnWords()
        XCTAssertNil(window.ownWords)
        XCTAssertEqual(window.editor.string.trimmingCharacters(in: .whitespaces), "Mine.")
        XCTAssertTrue(document.aside.passages.contains { $0.text.contains("Their long thought") })
    }

    func testAnEarlierVersionComesBackOnePlaceAtATime() async throws {
        let (document, window) = try open("One stays. Two was so. Three stays.")
        await document.awaitNumber()
        document.keepVersion(.big)
        try await Task.sleep(for: .milliseconds(300))
        document.takeIn(Data("One stays. Two is now other. Three stays. Four is new.".utf8), named: "Test")
        window.beginRevise(.changes)
        let compare = try XCTUnwrap(window.revise?.compare)
        try await wait("the versions") { !compare.stops.isEmpty }
        compare.show(try XCTUnwrap(compare.stops.last).id)
        try await wait("the changes") { compare.diff != nil }
        XCTAssertTrue(compare.editor.string.contains("Two was so."))
        XCTAssertFalse(compare.editor.isEditable)
        let first = try XCTUnwrap(compare.editor.lines(of: 0..<1).first), here = try XCTUnwrap(window.editor.lines(of: 0..<1).first)
        XCTAssertEqual(first.rect.minX, here.rect.minX, accuracy: 0.6, "The column stays where it is")
        let page = window.editor.string
        press(0, "x", in: compare.editor)
        XCTAssertEqual(window.editor.string, page, "Nobody writes while looking back")
        press(36, "\r", [.option], in: compare.editor)
        XCTAssertEqual(window.editor.string, "One stays. Two was so. Three stays.")
        document.undoManager?.undo()
        XCTAssertEqual(window.editor.string, page)
    }

    func testTheFourViewsAsPictures() async throws {
        guard let folder = ProcessInfo.processInfo.environment["WRITER_PICTURES"] else { throw XCTSkip("Only when pictures are wanted") }
        PageAppTests.registerFaces()
        WritePreferences.shared.paper = .day
        let (document, window) = try open(Self.essay)
        await document.awaitNumber()
        document.keepVersion(.big)
        try await Task.sleep(for: .milliseconds(300))
        document.takeIn(Data(Self.essay.replacingOccurrences(of: "A door closed", with: "An old door fell shut").utf8), named: "Test")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(" Somebody else wrote this sentence about rooms.", forType: .string)
        window.editor.setSelectedRange(NSRange(location: window.editor.string.utf16.count, length: 0))
        window.editor.paste(nil)
        window.showRevise(nil)
        window.revise?.lists = Self.lists
        for lens in Lens.allCases {
            window.revise?.show(lens)
            try await Task.sleep(for: .milliseconds(900))
            let view = try XCTUnwrap(window.window?.contentView)
            view.layoutSubtreeIfNeeded()
            let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            // The window's own paper lies below everything and isn't part of the view.
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
            window.window?.effectiveAppearance.performAsCurrentDrawingAppearance { window.window?.backgroundColor.setFill(); view.bounds.fill() }
            NSGraphicsContext.restoreGraphicsState()
            view.cacheDisplay(in: view.bounds, to: picture)
            try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("revise \(lens.rawValue).png"))
        }
    }
}

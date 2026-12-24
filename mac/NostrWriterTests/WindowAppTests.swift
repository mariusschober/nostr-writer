import AppKit
import WriterFoundation
import WriterStorage
import XCTest

/// One window that shows one text after another, and what lies around them.
@MainActor
final class WindowAppTests: XCTestCase {
    private let suite = "com.mariusschober.nostrwriter.tests.window"
    private var desk: WriterDesk!

    override func setUp() async throws {
        PrivateClipboard.use()
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        _ = NSApplication.shared
        desk = .forTests()
    }

    override func tearDown() async throws {
        for document in NSDocumentController.shared.documents.compactMap({ $0 as? WriterDocument }) where document.desk === desk { document.close() }
        await desk.closeKeeper()
        try? FileManager.default.removeItem(at: desk.folder)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
    }

    private func text(_ name: String, _ words: String) throws -> WriterDocument {
        try WriterDocument.make(Data(words.utf8), name: name, desk: desk)
    }

    private func window(_ document: WriterDocument) throws -> WriterWindowController {
        document.makeWindowControllers()
        let window = try XCTUnwrap(document.shownIn)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    func testEveryTextKeepsItsCaretAndItsUndo() async throws {
        let one = try text("One", "The first text.\n"), two = try text("Two", "The second text.\n")
        let window = try window(one)
        one.pageController?.editor.setSelectedRange(NSRange(location: 4, length: 0))
        one.pageController?.editor.insertText("very ", replacementRange: NSRange(location: NSNotFound, length: 0))

        let didShow = await window.show(two)
        XCTAssertTrue(didShow)
        XCTAssertTrue(window.writerDocument === two && two.shownIn === window && one.shownIn == nil)
        XCTAssertFalse(one.isClosed, "The text before rests, it doesn't close")
        XCTAssertEqual(try one.fileURL.map { try Data(contentsOf: $0) }, Data("The very first text.\n".utf8), "It was saved first")
        window.editor.setSelectedRange(NSRange(location: 0, length: 0))
        window.editor.insertText("Now ", replacementRange: NSRange(location: NSNotFound, length: 0))

        _ = await window.show(one)
        XCTAssertEqual(window.editor.selectedRange().location, 9)
        one.undoManager?.undo()
        XCTAssertEqual(one.sourceBytes, Data("The first text.\n".utf8))
        XCTAssertEqual(two.sourceBytes, Data("Now The second text.\n".utf8), "Undo stays with its text")
    }

    func testAHundredSwapsLeaveFewTextsOpen() async throws {
        let texts = try (0..<12).map { try text("Text \($0)", "Words of text \($0).\n") }
        let window = try window(texts[0])
        for turn in 1...100 {
            let next = texts[turn % texts.count]
            // One that was closed meanwhile would be opened again by the drawer.
            if !next.isClosed { _ = await window.show(next) }
        }
        try await waitFor("the oldest texts to close") { texts.filter { !$0.isClosed }.count <= 7 }
        XCTAssertFalse(window.writerDocument.isClosed)
    }

    func testANewTextComesIntoTheSameWindow() async throws {
        let document = try text("Old", "Old words.\n"), window = try window(document)
        window.newDocument(nil)
        try await waitFor("the empty page") { window.writerDocument !== document }
        XCTAssertEqual(window.editor.string, "")
        let empty = window.writerDocument
        window.newDocument(nil)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(window.writerDocument === empty, "An empty page is new enough")
    }

    func testNothingBesideThePageMovesTheColumn() throws {
        let window = try window(text("Still", "A line that stays.\n"))
        for size in [NSSize(width: 1240, height: 800), NSSize(width: 760, height: 520)] {
            window.window?.setContentSize(size)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let editor = window.editor
            func place() -> NSRect { window.window?.contentView?.layoutSubtreeIfNeeded(); return editor.convert(NSRect(x: editor.columnStart, y: editor.textContainerOrigin.y, width: 1, height: 1), to: nil) }
            let before = place()
            window.toggleDrawer(nil); XCTAssertTrue(window.frame.isShown(.drawer)); XCTAssertEqual(place(), before, "drawer, \(size)")
            window.togglePageSettings(nil); XCTAssertTrue(window.frame.isShown(.margin)); XCTAssertEqual(place(), before, "settings, \(size)")
            window.openAnything(nil); XCTAssertTrue(window.frame.isShown(.sheet)); XCTAssertEqual(place(), before, "open anything, \(size)")
            for _ in 0..<3 { XCTAssertEqual(editor.onEscape?(), true) }
            XCTAssertEqual(editor.onEscape?(), false, "Nothing is left to close")
            window.go(to: .revise); XCTAssertEqual(place(), before, "revise, \(size)")
            window.go(to: .write)
        }
    }

    func testWhatLiesOverThePageKeepsItsUpperEdgeAndStaysInTheWindow() async throws {
        let document = try text("Low", "A low window.\n"), window = try window(document), content = try XCTUnwrap(window.window?.contentView)
        window.window?.setContentSize(NSSize(width: 760, height: 520))
        content.layoutSubtreeIfNeeded()
        window.togglePageSettings(nil); content.layoutSubtreeIfNeeded()
        let settings = try XCTUnwrap(window.frame.margin)
        XCTAssertGreaterThanOrEqual(settings.frame.minY, 56); XCTAssertLessThanOrEqual(settings.frame.maxY, 520)
        window.togglePageSettings(nil)

        window.openAnything(nil); content.layoutSubtreeIfNeeded()
        let panel = try XCTUnwrap(window.frame.sheet?.subviews.first), before = panel.frame
        for name in ["One", "Two", "Three"] {
            let other = try text(name, "\(name).\n")
            let isSaved = await other.saveNow(); XCTAssertTrue(isSaved)
        }
        window.closeOpener(); window.openAnything(nil)
        try await waitFor("more rows") { content.layoutSubtreeIfNeeded(); return (window.frame.sheet?.subviews.first?.frame.height ?? 0) > before.height + 40 }
        XCTAssertEqual(window.frame.sheet?.subviews.first?.frame.minY, before.minY)
    }

    func testThePlaceStaysWithTheText() async throws {
        let one = try text("One", "One.\n"), two = try text("Two", "Two.\n"), window = try window(one)
        window.go(to: .revise)
        _ = await window.show(two)
        XCTAssertEqual(window.frame.places.chosen, .write)
        _ = await window.show(one)
        XCTAssertEqual(window.frame.places.chosen, .revise)
    }

    /// A book is dressed as it opens and not again under the first words somebody types.
    func testATextIsDressedOnceWhenItOpens() async throws {
        let window = try window(try text("Book", "# One\n\nA line.\n"))
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(window.page.styler.dressings, 1)
        XCTAssertEqual(window.editor.gutter, 96)
        // A narrow window has less room beside the words, which takes a second time.
        window.window?.setContentSize(NSSize(width: 760, height: 520))
        window.window?.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertLessThan(window.editor.gutter, 96)
        XCTAssertEqual(window.page.styler.dressings, 2)
    }

    /// New colours for a whole book are in sight at once and everywhere soon, and no key waits for them.
    func testABookGetsNewColoursWithoutAPause() async throws {
        let line = "The *slow* river carried **every** letter past the [old mill](https://example.com) and `nobody` asked it to hurry. "
        let window = try window(try text("Book", String(repeating: "## A chapter\n\n" + String(repeating: line, count: 5) + "\n\n", count: 700)))
        let layout = try XCTUnwrap(window.editor.textLayoutManager), look = window.page.look, end = layout.documentRange.endLocation
        layout.ensureLayout(for: layout.documentRange)
        layout.textViewportLayoutController.layoutViewport()
        func colour(before place: any NSTextLocation, _ steps: Int) throws -> NSColor {
            let place = try XCTUnwrap(layout.location(place, offsetBy: -steps))
            var found: NSColor?
            layout.enumerateRenderingAttributes(from: place, reverse: false) { _, attributes, _ in found = attributes[.foregroundColor] as? NSColor; return false }
            return try XCTUnwrap(found)
        }
        func wear(_ name: Paper.Name) { look.use(Paper(name), light: .off, ink: false, keepsLine: false, size: 20) }
        wear(.day)
        for _ in 0..<400 where look.isColouring { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(look.isColouring)
        let day = try colour(before: end, 40), first = try colour(before: layout.documentRange.location, -20)
        let time = ContinuousClock().measure { wear(.night) }
        XCTAssertLessThan(time, Duration.milliseconds(60))
        XCTAssertTrue(look.isColouring)
        XCTAssertNotEqual(try colour(before: layout.documentRange.location, -20), first, "in sight at once")
        // Typing meanwhile moves everything that still waits.
        window.editor.insertText("Words. ", replacementRange: NSRange(location: 0, length: 0))
        for _ in 0..<400 where look.isColouring { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertFalse(look.isColouring)
        XCTAssertNotEqual(try colour(before: layout.documentRange.endLocation, 40), day, "and at the end soon")
    }

    /// In the smallest window, with large letters too, no word around the page lies on another.
    func testNothingAroundThePageOverlapsInASmallWindow() async throws {
        let document = try text("Small", "One line.\n"), window = try window(document), frame = window.frame
        let content = try XCTUnwrap(window.window?.contentView)
        window.window?.setContentSize(NSSize(width: 760, height: 520))
        for size in [20.0, 28, 34] {
            WritePreferences.shared.size = size
            window.go(to: .revise)
            document.notice = PageNotice(text: "Kept as “Small”.", action: "Choose another place") {}
            window.say("Typed here 126 words, pasted 7, from another app 1. Nobody sees this unless you export it.")
            try await Task.sleep(for: .milliseconds(100))
            content.layoutSubtreeIfNeeded()
            XCTAssertLessThan(frame.places.frame.maxX, frame.lenses.frame.minX, "\(size)")
            XCTAssertGreaterThanOrEqual(frame.places.frame.minX, 80, "\(size): the lights keep their room")
            for word in frame.places.views + frame.lenses.views { XCTAssertGreaterThanOrEqual(word.frame.width.rounded(.up), word.intrinsicContentSize.width.rounded(.down), "\(size)") }
            let news = try XCTUnwrap(frame.page?.page.noticeAction.superview)
            XCTAssertFalse(news.convert(news.bounds, to: frame.view).intersects(frame.footer.frame), "\(size)")
        }
    }

    func testTheTextInTheTrashLeavesItsWindow() async throws {
        let document = try text("Gone", "Words to throw away.\n"), window = try window(document)
        let isThere = await document.saveNow()
        XCTAssertTrue(isThere)
        let isGone = await document.moveToTrash()
        XCTAssertTrue(isGone && document.isClosed)
        XCTAssertFalse(window.writerDocument === document)
        XCTAssertNotNil(window.window)
        if let place = document.placeInTrash { try? FileManager.default.removeItem(at: place) }
    }

    /// Two commands on one key would make one of them unreachable.
    func testEveryKeyOfTheMenuBarHasOneMeaning() {
        func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }
        let keyed = items(AppMenus.make()).filter { !$0.keyEquivalent.isEmpty }
        let byKey = Dictionary(grouping: keyed) { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }
        for (_, items) in byKey { XCTAssertEqual(items.count, 1, items.map(\.title).joined(separator: ", ")) }
        XCTAssertGreaterThan(keyed.count, 40)
    }
}

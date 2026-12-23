import AppKit
import Network
import os
import WriterFoundation
import XCTest

/// What the keys do on the real page. The rules themselves are tested in WriterFoundation.
@MainActor
final class HandsAppTests: XCTestCase {
    private let suite = "com.mariusschober.nostrwriter.tests.hands"

    override func setUp() async throws {
        PrivateClipboard.use()
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)?.set("off", forKey: "recordingChoice")
        _ = NSApplication.shared
        NSPasteboard.general.clearContents()
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
    }

    /// A caret is written as |, a selection as ⟦…⟧.
    private func page(_ text: String) throws -> (WriterDocument, WriterWindowController) {
        let plain = text.filter { !"|⟦⟧".contains($0) }
        let document = try WriterDocument.forTests(plain, desk: .forTests()), page = document.page
        page.window?.makeFirstResponder(page.editor)
        page.window?.contentView?.layoutSubtreeIfNeeded()
        let letters = text as NSString, from = letters.range(of: "⟦"), caret = letters.range(of: "|")
        if from.location != NSNotFound { page.editor.setSelectedRange(NSRange(location: from.location, length: letters.range(of: "⟧").location - from.location - 1)) }
        else if caret.location != NSNotFound { page.editor.setSelectedRange(NSRange(location: caret.location, length: 0)) }
        return (document, page)
    }

    private func shown(_ page: WriterWindowController) -> String {
        let text = NSMutableString(string: page.editor.string), range = page.editor.selectedRange()
        if range.length == 0 { text.insert("|", at: range.location) } else { text.insert("⟧", at: NSMaxRange(range)); text.insert("⟦", at: range.location) }
        return text as String
    }

    private func type(_ words: String, in page: WriterWindowController) {
        for one in words { page.editor.insertText(String(one), replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }

    /// The end of an event, which ends the undo step.
    private func rest() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }

    private func checkBytes(_ document: WriterDocument, _ line: UInt = #line) {
        XCTAssertEqual(document.sourceBytes, Data(document.page.editor.string.utf8), line: line)
    }

    func testReturnTabAndBack() throws {
        for (before, act, after) in [
            ("One|", "return", "One\n\n|"), ("One\n\n|", "back", "One|"), ("- one|", "return", "- one\n- |"), ("- one\n- |", "return", "- one\n\n|"),
            ("- one\n- two|", "tab", "- one\n  - two|"), ("- one\n  - two|", "backtab", "- one\n- two|"), ("One\n\n|", "return", "One\n\n|"),
            ("Words|", "tab", "Words|"), ("One|", "line", "One  \n|"), ("ab|", "back", "a|"), ("One ⟦two⟧ three", "back", "One |three"), ("One ⟦two⟧.", "back", "One|.")
        ] {
            let (document, page) = try page(before)
            switch act {
            case "return": page.editor.insertNewline(nil)
            case "back": page.editor.deleteBackward(nil)
            case "tab": page.editor.insertTab(nil)
            case "backtab": page.editor.insertBacktab(nil)
            default: page.editor.insertLineBreak(nil)
            }
            XCTAssertEqual(shown(page), after, "\(before) \(act)")
            checkBytes(document)
            rest()
            if after.filter({ $0 != "|" }) != before.filter({ !"|⟦⟧".contains($0) }) {
                XCTAssertEqual(document.session?.lastMutation?.command.origin, act.hasSuffix("tab") ? .formatting : .directNativeInput, "\(before) \(act)")
                document.undoManager?.undo()
                XCTAssertEqual(page.editor.string, before.filter { !"|⟦⟧".contains($0) }, "undo \(before) \(act)")
                document.undoManager?.redo()
                XCTAssertEqual(page.editor.string, after.filter { $0 != "|" }, "redo \(before) \(act)")
            }
            document.close()
        }
    }

    func testAQuoteIsSetAndOneUndoBringsThePlainOneBack() throws {
        let (document, page) = try page("Das Messer war alt, und niemand wusste, woher es kam. Er sagte |")
        type("\"", in: page)
        XCTAssertTrue(page.editor.string.hasSuffix("sagte „"), page.editor.string)
        rest()
        document.undoManager?.undo()
        XCTAssertTrue(page.editor.string.hasSuffix("sagte \""), page.editor.string)
        checkBytes(document)
        rest()
        document.undoManager?.undo()
        XCTAssertTrue(page.editor.string.hasSuffix("sagte "), page.editor.string)
        checkBytes(document)
        document.close()

        let (english, second) = try self.page("The knife was old, and nobody knew where it came from. It wasn|")
        type("'t new -- it was \"old\"...", in: second)
        XCTAssertTrue(second.editor.string.hasSuffix("It wasn’t new – it was “old”…"), second.editor.string)
        checkBytes(english)
        english.close()

        WritePreferences.shared.setsQuotes = false
        let (typed, third) = try self.page("|")
        type("\"a\" -- b...", in: third)
        XCTAssertEqual(third.editor.string, "\"a\" -- b...")
        typed.close()
    }

    func testAQuoteAfterAComposedLetter() throws {
        let (document, page) = try page("The knife was old, and nobody knew where it came from. |")
        let nowhere = NSRange(location: NSNotFound, length: 0)
        page.editor.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
        page.editor.insertNewline(nil)
        page.editor.insertText("é", replacementRange: nowhere)
        type("\"", in: page)
        XCTAssertTrue(page.editor.string.hasSuffix("é”"), page.editor.string)
        checkBytes(document)
        page.editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: nowhere)
        page.hands.perform(.bold)
        XCTAssertFalse(page.editor.string.contains("*"), "Nothing happens to a letter that isn’t finished")
        page.editor.insertText("日", replacementRange: nowhere)
        checkBytes(document)
        document.close()
    }

    func testMarksGoAroundTheSelection() throws {
        let (document, page) = try page("One ⟦two⟧ three")
        type("*", in: page); XCTAssertEqual(shown(page), "One *⟦two⟧* three")
        type("*", in: page); XCTAssertEqual(page.editor.string, "One **two** three")
        rest()
        page.hands.perform(.bold); XCTAssertEqual(page.editor.string, "One two three")
        XCTAssertEqual(document.session?.lastMutation?.command.origin, .formatting)
        checkBytes(document)
        document.close()
    }

    func testClicksAndMovingASentence() throws {
        let (document, page) = try page("One is here. Two is there. Three.\n\nNext one.|")
        XCTAssertEqual(page.hands.take(.word, at: 14), NSRange(location: 13, length: 3))
        let sentence = page.hands.take(.sentence, at: 15)
        XCTAssertEqual(sentence, NSRange(location: 13, length: 13))
        XCTAssertEqual(page.hands.drag(.sentence, from: sentence, to: 30), NSRange(location: 13, length: 20))
        XCTAssertEqual(page.hands.drag(.sentence, from: sentence, to: 2), NSRange(location: 0, length: 26))
        XCTAssertEqual(page.hands.take(.paragraph, at: 15), NSRange(location: 0, length: 33))
        page.editor.setSelectedRange(sentence)
        page.hands.perform(.sentenceOn)
        XCTAssertEqual(shown(page), "One is here. Three. ⟦Two is there.⟧\n\nNext one.")
        XCTAssertEqual(document.session?.lastMutation?.command.origin.category, .internalMove)
        checkBytes(document)
        rest()
        XCTAssertEqual(document.undoManager?.undoMenuItemTitle, "Undo Move Sentence")
        document.undoManager?.undo()
        XCTAssertEqual(page.editor.string, "One is here. Two is there. Three.\n\nNext one.")
        document.close()
    }

    func testCuttingASentenceLeavesNoHole() throws {
        let (document, page) = try page("One is here. ⟦Two is there.⟧ Three.")
        page.editor.cut(nil)
        XCTAssertEqual(page.editor.string, "One is here. Three.")
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), "Two is there.")
        XCTAssertEqual(document.session?.lastMutation?.command.origin, .cut)
        checkBytes(document)
        page.editor.setSelectedRange(NSRange(location: page.editor.string.utf16.count, length: 0))
        page.editor.paste(nil)
        XCTAssertTrue(page.editor.string.hasSuffix("Three.Two is there."))
        XCTAssertEqual(document.session?.lastMutation?.command.origin.category, .internalMove)
        document.close()
    }

    // MARK: Pasting

    private func copyElsewhere(_ page: String, plain: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(page, forType: .html); board.setString(plain, forType: .string)
    }

    func testPastingKeepsWhatMattersForAWriter() throws {
        let (document, page) = try page("|")
        copyElsewhere("<html><head><style>p{color:red}</style></head><body><h2>Über Messer</h2><p>One <b>bold</b> <a href='https://example.com'>word</a>.<script>x()</script><img src='https://example.com/a.png'></p><ul><li>a<li>b</ul>", plain: "plain")
        page.editor.paste(nil)
        XCTAssertEqual(page.editor.string, "## Über Messer\n\nOne **bold** [word](https://example.com).\n\n- a\n- b")
        XCTAssertEqual(document.session?.lastMutation?.command.origin, .pasteExternal)
        checkBytes(document)
        rest()
        document.undoManager?.undo()
        XCTAssertEqual(page.editor.string, "")
        copyElsewhere("<p>One <b>bold</b></p>", plain: "One bold")
        page.editor.pasteAsPlainText(nil)
        XCTAssertEqual(page.editor.string, "One bold")
        let item = NSMenuItem(); item.tag = MarkdownTextView.asQuotation
        page.editor.paste(item)
        XCTAssertEqual(page.editor.string, "One bold\n\n> One bold")
        checkBytes(document)
        document.close()
    }

    func testRichTextAndAddresses() throws {
        let bold = NSFont.boldSystemFont(ofSize: 12), plain = NSFont.systemFont(ofSize: 12), text = NSMutableAttributedString(string: "One ", attributes: [.font: plain])
        text.append(NSAttributedString(string: "bold", attributes: [.font: bold]))
        text.append(NSAttributedString(string: " word.\nTwo", attributes: [.font: plain]))
        let data = try XCTUnwrap(text.rtf(from: NSRange(location: 0, length: text.length)))
        XCTAssertEqual(PageReading.readRich(data)?.markdown, "One **bold** word.\n\nTwo")

        let (document, page) = try page("See ⟦this⟧ now")
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString("https://example.com/a", forType: .string)
        page.editor.paste(nil)
        XCTAssertEqual(page.editor.string, "See [this](https://example.com/a) now")
        XCTAssertEqual(document.session?.lastMutation?.command.origin, .pasteExternal)
        checkBytes(document)
        document.close()
    }

    func testRichLists() throws {
        let plain = NSFont.systemFont(ofSize: 12), text = NSMutableAttributedString()
        func add(_ words: String, _ change: (NSMutableParagraphStyle) -> Void = { _ in }) {
            let style = NSMutableParagraphStyle(); change(style)
            text.append(NSAttributedString(string: words + "\n", attributes: [.font: plain, .paragraphStyle: style]))
        }
        let bullets = NSTextList(markerFormat: .disc, options: 0), inner = NSTextList(markerFormat: .disc, options: 0), numbers = NSTextList(markerFormat: .decimal, options: 0)
        add("Words before.")
        add("\t•\tsoft") { $0.textLists = [bullets] }
        add("\t•\tvery soft") { $0.textLists = [bullets, inner] }
        add("\t•\thard") { $0.textLists = [bullets] }
        add("Between.")
        add("\t1.\tsharpen") { $0.textLists = [numbers] }
        add("\t2.\twrite") { $0.textLists = [numbers] }
        let data = try XCTUnwrap(text.rtf(from: NSRange(location: 0, length: text.length)))
        XCTAssertEqual(PageReading.readRich(data)?.markdown, "Words before.\n\n- soft\n  - very soft\n- hard\n\nBetween.\n\n1. sharpen\n2. write")
    }

    /// Whoever put a picture into a page would learn who pastes it, and when.
    func testNothingIsLoadedFromAPage() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0), listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { calls.withLock { $0 += 1 }; $0.cancel() }
        let isReady = expectation(description: "ready")
        listener.stateUpdateHandler = { if case .ready = $0 { isReady.fulfill() } }
        listener.start(queue: .global())
        await fulfillment(of: [isReady], timeout: 5)
        defer { listener.cancel() }
        let here = "http://127.0.0.1:\(try XCTUnwrap(listener.port).rawValue)"
        let page = "<!DOCTYPE html SYSTEM '\(here)/a.dtd'><html><head><link rel='stylesheet' href='\(here)/a.css'></head><body><h1>Für Übermut</h1><img src='\(here)/a.png'><iframe src='\(here)/b'></iframe></body></html>"
        XCTAssertEqual(PageReading.read(Data(page.utf8))?.markdown, "# Für Übermut")
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(calls.withLock { $0 }, 0)
    }

    func testTheFindBarLiesBelowThePageAndMovesNoWord() throws {
        let (document, page) = try page((1...200).map { "Line \($0)." }.joined(separator: "\n\n") + "|")
        defer { document.close() }
        let editor = page.editor, scroll = try XCTUnwrap(editor.enclosingScrollView), place = (editor.string as NSString).range(of: "Line 100.").location
        editor.setSelectedRange(NSRange(location: place, length: 0)); editor.put(place, at: 200)
        func top() throws -> CGFloat {
            page.window?.contentView?.layoutSubtreeIfNeeded()
            return try editor.convert(XCTUnwrap(editor.spot(of: place)), to: nil).maxY
        }
        let before = try top(), item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        editor.performTextFinderAction(item)
        XCTAssertTrue(scroll.isFindBarVisible)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        XCTAssertEqual(try top(), before, accuracy: 1)
        let bar = try XCTUnwrap(scroll.findBarView)
        XCTAssertEqual(bar.convert(bar.bounds, to: scroll).maxY, scroll.bounds.maxY, accuracy: 0.5)
        scroll.isFindBarVisible = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        XCTAssertEqual(try top(), before, accuracy: 1)
    }

    func testBrokenAndHugePagesFallBackToPlainWords() throws {
        let (document, page) = try page("|")
        copyElsewhere("<b><i>one</b></i><p", plain: "one")
        page.editor.paste(nil)
        XCTAssertTrue(page.editor.string.contains("one"))
        page.editor.selectAll(nil)
        copyElsewhere("<b>" + String(repeating: "x", count: PageReading.limit) + "</b>", plain: "short")
        page.editor.paste(nil)
        XCTAssertEqual(page.editor.string, "short")
        checkBytes(document)
        document.close()
    }

    // MARK: The line for tomorrow

    func testALineForTomorrow() throws {
        let (document, page) = try page("The knife was old. |")
        let line = page.nextLine, place = page.editor.selectedRange().location
        document.nextLine = NextLine("Next: the sheath", at: place)
        line.use(document.nextLine)
        XCTAssertTrue(line.isShown)
        XCTAssertFalse(String(decoding: document.sourceBytes, as: UTF8.self).contains("sheath"))
        let view = try XCTUnwrap(page.editor.subviews.first { $0.accessibilityIdentifier() == "next-line" }), spot = try XCTUnwrap(page.editor.spot(of: place))
        XCTAssertEqual(view.frame.minX, spot.maxX + 8, accuracy: 0.5)
        XCTAssertLessThan(abs(view.frame.midY - spot.midY), 6)
        type("T", in: page); XCTAssertFalse(line.isShown, "the first key"); page.editor.deleteBackward(nil); XCTAssertTrue(line.isShown)
        type("The", in: page); XCTAssertFalse(line.isShown)
        for _ in 0..<3 { page.editor.deleteBackward(nil) }
        XCTAssertTrue(line.isShown, "Everything is deleted again")
        type("The sheath was new.", in: page)
        XCTAssertNil(line.line); XCTAssertNil(document.nextLine)
        document.close()
    }
}

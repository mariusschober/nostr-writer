import AppKit
import CoreText
import WriterFoundation
import XCTest

/// The page: faces, lines, papers, ink, light and caret, without a window on the screen.
@MainActor
final class PageAppTests: XCTestCase {
    private let suite = "com.mariusschober.nostrwriter.tests.page"

    override func setUp() async throws {
        PrivateClipboard.use()
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)?.set("off", forKey: "recordingChoice")
        Self.registerFaces()
        _ = NSApplication.shared
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        PaperChoice.mac.adopt()
        unsetenv("NW_TEST_DEFAULTS")
    }

    /// The test bundle has no resources; the faces lie beside the sources.
    static func registerFaces() {
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "NostrWriter/Resources/Fonts")
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
        }
        WriterFace.made = [:]
    }

    private func page(_ text: String) throws -> (WriterDocument, WriterWindowController) {
        let document = try WriterDocument.forTests(text, desk: .forTests()), page = document.page
        page.look.alwaysShowsCaret = true
        page.window?.makeFirstResponder(page.editor)
        page.window?.contentView?.layoutSubtreeIfNeeded()
        return (document, page)
    }

    // MARK: Faces

    func testEveryCutOfRecursiveIsEquallyWide() throws {
        try XCTSkipIf(NSFont(name: "Recursive-SansLinearLight", size: 20) == nil, "The faces are missing.")
        let line = "She turned the pencil, not the blade, and she never looked up while she did it!"
        XCTAssertEqual(line.count, 79)
        func width(_ cut: WriterFace.Cut) -> CGFloat { line.size(withAttributes: [.font: WriterFace.recursive.font(cut)]).width }
        let plain = width(.init())
        XCTAssertGreaterThan(plain, 600)
        for cut in [WriterFace.Cut(isBold: true), .init(isItalic: true), .init(isBold: true, isItalic: true), .init(isNight: true), .init(level: 2), .init(level: 3)] {
            // The slanted cut has one pair of its own: "it" stands 0.8 closer. Every letter is equally wide.
            XCTAssertEqual(width(cut), plain - (cut.isItalic ? 0.8 : 0), accuracy: 0.01, "\(cut)")
            for letter in Set(line).map(String.init) {
                XCTAssertEqual(letter.size(withAttributes: [.font: WriterFace.recursive.font(cut)]).width, letter.size(withAttributes: [.font: WriterFace.recursive.font(.init())]).width, accuracy: 0.01, "\(letter) \(cut)")
            }
            XCTAssertNotEqual(WriterFace.recursive.font(cut), WriterFace.recursive.font(.init()))
        }
        XCTAssertEqual(WriterFace.natural(WriterFace.recursive.font(.init())), 24)
    }

    func testEveryFaceIsTheOneItIsCalled() throws {
        try XCTSkipIf(NSFont(name: "Recursive-SansLinearLight", size: 20) == nil, "The faces are missing.")
        for (face, family) in [(WriterFace.recursive, "Recursive"), (.typewriter, "Courier Prime"), (.book, "Literata")] {
            for cut in [WriterFace.Cut(), .init(isBold: true), .init(isItalic: true), .init(level: 1)] {
                XCTAssertTrue(face.font(cut).familyName?.hasPrefix(family) == true, "\(face) \(String(describing: face.font(cut).familyName))")
            }
        }
        XCTAssertEqual(WriterFace(saved: "georgia"), .book); XCTAssertEqual(WriterFace(saved: "sans"), .recursive)
        XCTAssertEqual(WriterFace(saved: "mono"), .mono); XCTAssertEqual(WriterFace(saved: nil), .recursive)
    }

    // MARK: Lines

    /// The baselines of all lines, from the top.
    private func baselines(_ editor: MarkdownTextView) throws -> [CGFloat] {
        let layout = try XCTUnwrap(editor.textLayoutManager)
        layout.ensureLayout(for: layout.documentRange)
        var found: [CGFloat] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            for line in fragment.textLineFragments where line.characterRange.length > 0 {
                found.append(fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y)
            }
            return true
        }
        return found
    }

    func testEveryLineIsEquallyHigh() throws {
        for face in WriterFace.allCases {
            WritePreferences.shared.face = face
            let (document, page) = try page("Plain words here.\nWith a 🙂 in it.\n北京 is a city.\nSome **bold** and *slanted* words.\nAnd `code` too.\n- a list\n> a quote\n## A second heading\nThe last line.")
            defer { document.close() }
            let lines = try baselines(page.editor)
            XCTAssertEqual(lines.count, 9)
            for (one, two) in zip(lines, lines.dropFirst()) { XCTAssertEqual(two - one, 34, accuracy: 0.51, "\(face)") }
        }
    }

    func testTheLineUnderAHeadingIsLowOnlyWhileAnotherFollows() throws {
        let (document, page) = try page("# On bees\n\nThey hum.\n\n## More\n\nAll day.\n\nEnd.")
        defer { document.close() }
        let storage = try XCTUnwrap(page.editor.textStorage), text = storage.mutableString
        func height(_ place: Int) -> CGFloat {
            let style = storage.attribute(.paragraphStyle, at: place, effectiveRange: nil) as? NSParagraphStyle
            return (style?.maximumLineHeight ?? 0) + (style?.lineSpacing ?? 0)
        }
        XCTAssertEqual(height(10), 28)
        XCTAssertEqual(height(text.range(of: "More\n").location + 5), 12)
        XCTAssertEqual(height(text.range(of: "All day.\n").location + 9), 34)
        // The heading becomes a plain line, and a heading again.
        page.editor.setSelectedRange(NSRange(location: 0, length: 2))
        page.editor.deleteBackward(nil)
        XCTAssertEqual(height(8), 34)
        document.type("# ")
        XCTAssertEqual(height(10), 28)
    }

    func testMarksHangOutsideTheColumn() throws {
        let (document, page) = try page("Plain.\n# One\n## Two\n> Quote\n>\n> Again\n- List\n  - Deeper\n12. Twelve\n- [ ] To do\nLast.")
        defer { document.close() }
        let editor = page.editor, layout = try XCTUnwrap(editor.textLayoutManager), content = try XCTUnwrap(layout.textContentManager), text = try XCTUnwrap(editor.textStorage?.mutableString)
        layout.ensureLayout(for: layout.documentRange)
        func start(of word: String) throws -> CGFloat {
            // Where the letter is drawn. The caret would stand in the middle of the room before it.
            let place = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: text.range(of: word).location))
            let fragment = try XCTUnwrap(layout.textLayoutFragment(for: place)), line = try XCTUnwrap(fragment.textLineFragments.first)
            let index = content.offset(from: fragment.rangeInElement.location, to: place)
            let drawn = CTLineCreateWithAttributedString(line.attributedString)
            for run in try XCTUnwrap(CTLineGetGlyphRuns(drawn) as? [CTRun]) {
                let range = CTRunGetStringRange(run)
                guard index >= range.location, index < range.location + range.length else { continue }
                var indices = [CFIndex](repeating: 0, count: CTRunGetGlyphCount(run)), points = [CGPoint](repeating: .zero, count: indices.count)
                CTRunGetStringIndices(run, CFRange(), &indices); CTRunGetPositions(run, CFRange(), &points)
                let glyph = try XCTUnwrap(indices.firstIndex(of: index))
                return fragment.layoutFragmentFrame.minX + line.typographicBounds.minX + points[glyph].x
            }
            return .nan
        }
        for word in ["Plain", "One", "Two", "Quote", "Again", "List", "Twelve", "To do", "Last"] { XCTAssertEqual(try start(of: word), editor.gutter, accuracy: 0.6, word) }
        XCTAssertEqual(try start(of: "Deeper"), editor.gutter + 28, accuracy: 0.6)
        // Also where a quotation has an empty line.
        XCTAssertEqual(try start(of: ">\n"), try start(of: "> Again"), accuracy: 0.6)
    }

    // MARK: What never changes a letter

    func testTheCaretStaysOnItsLineWhenThePageIsMoved() throws {
        let (document, page) = try page((1...60).map { "# Heading \($0)\n\nWords below it that go on for a while, so that the line is broken once or twice in the column.\n\n- one\n- two" }.joined(separator: "\n\n"))
        defer { document.close() }
        let editor = page.editor, end = editor.string.utf16.count
        editor.setSelectedRange(NSRange(location: end, length: 0))
        for (place, height) in [(end, 300.0), (0, 90), (end, 200)] {
            editor.put(place, at: height)
            XCTAssertEqual(page.look.caret.place.midY, try XCTUnwrap(editor.spot(of: end)).midY, accuracy: 4)
        }
    }

    func testNothingAboutTheLookTouchesTheText() async throws {
        let text = "# On bees\n\nThey *hum*. All **day**, `always`.\n\n- one\n- two [there](https://example.com)\n"
        // A text with a file, so that a need to save it would show.
        let desk = WriterDesk.forTests(), url = desk.folder.appending(path: "Look.md")
        try Data(text.utf8).write(to: url)
        let document = try WriterDocument.opening(url, desk: desk), page = document.page
        defer { document.close() }
        XCTAssertFalse(document.needsSaving)
        let bytes = document.sourceBytes, revision = document.sessionSnapshot?.revision, preferences = WritePreferences.shared
        for face in WriterFace.allCases {
            for paper in PaperChoice.allCases {
                for light in PageLight.Mode.allCases {
                    preferences.face = face; preferences.paper = paper; preferences.light = light
                    preferences.hasFreshInk.toggle(); preferences.keepsWritingLine.toggle(); preferences.zoom(by: 1)
                    page.editor.setSelectedRange(NSRange(location: 14, length: 0))
                }
            }
        }
        XCTAssertEqual(page.editor.string, text)
        XCTAssertEqual(document.sourceBytes, bytes)
        XCTAssertEqual(document.sessionSnapshot?.revision, revision)
        XCTAssertFalse(document.undoManager?.canUndo ?? false)
        XCTAssertFalse(document.needsSaving)
    }

    // MARK: Ink and light

    private func colour(at place: Int, _ page: WriterWindowController) throws -> NSColor? {
        let layout = try XCTUnwrap(page.editor.textLayoutManager), content = try XCTUnwrap(layout.textContentManager)
        layout.textViewportLayoutController.layoutViewport()
        var found: NSColor?
        let location = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: place))
        layout.enumerateRenderingAttributes(from: location, reverse: false) { _, attributes, _ in found = attributes[.foregroundColor] as? NSColor; return false }
        return found
    }

    func testTheSentenceIsWetUntilItIsFinished() throws {
        WritePreferences.shared.paper = .day
        let (document, page) = try page("")
        defer { document.close() }
        var now = 100.0
        page.look.clock = { now }
        let paper = page.look.paper
        document.type("One is here")
        XCTAssertEqual(page.look.ink.wet, 0..<11)
        XCTAssertEqual(try colour(at: 3, page), paper.fresh.colour)
        document.type(".")
        document.type(" ")
        XCTAssertNil(page.look.ink.wet)
        document.type("T")
        XCTAssertEqual(page.look.ink.wet, 13..<14)
        XCTAssertEqual(page.look.ink.drying.map(\.range), [0..<13])
        if !Motion.isReduced { XCTAssertTrue(page.look.isMoving) }
        now += 0.45; page.look.step(at: now)
        XCTAssertNotEqual(try colour(at: 3, page), paper.fresh.colour)
        now += 0.5; page.look.step(at: now)
        XCTAssertEqual(try colour(at: 3, page), paper.ink.colour)
        XCTAssertEqual(try colour(at: 13, page), paper.fresh.colour)
        XCTAssertFalse(page.look.isMoving, "nothing runs once the ink is dry")
        // Looking at a dry sentence leaves it dry.
        page.editor.setSelectedRange(NSRange(location: 2, length: 0))
        XCTAssertNil(page.look.ink.wet)
    }

    func testTheLightFallsOnTheSentenceWithTheCaret() throws {
        WritePreferences.shared.paper = .night; WritePreferences.shared.light = .sentence
        let (document, page) = try page("First one. Second one.\n\nElsewhere.")
        defer { document.close() }
        var now = 100.0
        page.look.clock = { now }
        let paper = page.look.paper
        XCTAssertEqual(paper.name, .night)
        page.editor.setSelectedRange(NSRange(location: 3, length: 0))
        now += 1; page.look.step(at: now)
        XCTAssertEqual(try colour(at: 2, page), paper.ink.colour)
        XCTAssertEqual(try colour(at: 14, page), paper.quiet.colour)
        XCTAssertEqual(try colour(at: 26, page), paper.rest.colour)
        page.editor.setSelectedRange(NSRange(location: 26, length: 0))
        now += 1; page.look.step(at: now)
        XCTAssertEqual(try colour(at: 2, page), paper.rest.colour)
        XCTAssertEqual(try colour(at: 26, page), paper.ink.colour)
    }

    func testParagraphsOutOfSightGetTheNewPaperToo() throws {
        WritePreferences.shared.paper = .day
        let (document, page) = try page((1...300).map { "Line \($0)." }.joined(separator: "\n"))
        defer { document.close() }
        let layout = try XCTUnwrap(page.editor.textLayoutManager), clip = try XCTUnwrap(page.editor.enclosingScrollView?.contentView)
        let far = (page.editor.string as NSString).range(of: "Line 200").location
        func look(at place: Int) {
            page.editor.put(place, at: 0); layout.textViewportLayoutController.layoutViewport()
        }
        look(at: far); XCTAssertGreaterThan(clip.bounds.minY, 2000)
        XCTAssertEqual(try colour(at: far, page), Paper(.day).ink.colour)
        look(at: 0)
        WritePreferences.shared.paper = .night
        look(at: far)
        XCTAssertEqual(try colour(at: far, page), Paper(.night).ink.colour)
        WritePreferences.shared.light = .sentence
        page.look.step(at: page.look.clock() + 1)
        look(at: 0); look(at: far)
        XCTAssertEqual(try colour(at: far, page), Paper(.night).rest.colour)
    }

    func testTheLightGoesOnEverywhereAlsoWhenTheCaretMovesMeanwhile() throws {
        WritePreferences.shared.paper = .night
        let (document, page) = try page("One.\n\nTwo.\n\nThree.")
        defer { document.close() }
        page.editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        WritePreferences.shared.light = .sentence
        page.editor.setSelectedRange(NSRange(location: 7, length: 0))
        page.look.step(at: page.look.clock() + 1)
        XCTAssertEqual(try colour(at: 0, page), Paper(.night).rest.colour)
        XCTAssertEqual(try colour(at: 7, page), Paper(.night).ink.colour)
        XCTAssertEqual(try colour(at: 13, page), Paper(.night).rest.colour)
    }

    func testUndoIsDressedAtOnce() throws {
        let (document, page) = try page("One.")
        defer { document.close() }
        page.editor.setSelectedRange(NSRange(location: 0, length: 0))
        document.type("# ")
        let large = try XCTUnwrap(page.editor.textStorage?.attribute(.font, at: 3, effectiveRange: nil) as? NSFont).pointSize
        document.undoManager?.undo()
        XCTAssertEqual(page.editor.string, "One.")
        XCTAssertLessThan(try XCTUnwrap(page.editor.textStorage?.attribute(.font, at: 1, effectiveRange: nil) as? NSFont).pointSize, large)
        XCTAssertEqual(page.look.caret.place.midX, page.editor.columnStart, accuracy: 1)
        // A click right after it is not overlooked.
        page.editor.setSelectedRange(NSRange(location: 4, length: 0))
        XCTAssertGreaterThan(page.look.caret.place.midX, page.editor.columnStart + 20)
    }

    // MARK: Caret and writing line

    func testTheCaretStandsBehindTheLastLetter() throws {
        let (document, page) = try page("")
        defer { document.close() }
        let caret = page.look.caret
        page.look.showCaret()
        XCTAssertTrue(caret.isShown, "on an empty page too")
        XCTAssertEqual(caret.place.midX, page.editor.columnStart, accuracy: 1)
        document.type("word")
        let first = caret.place
        XCTAssertEqual(first.width, 2.5, accuracy: 0.01); XCTAssertEqual(first.height, 27, accuracy: 0.01)
        let width = "word".size(withAttributes: [.font: try XCTUnwrap(page.editor.font)]).width
        XCTAssertEqual(first.midX, page.editor.columnStart + width, accuracy: 1)
        page.editor.insertNewline(nil)
        // A new paragraph: the empty line between is 24 high, a line of words 34.
        XCTAssertEqual(caret.place.midY - first.midY, 58, accuracy: 1)
        XCTAssertEqual(caret.place.midX, page.editor.columnStart, accuracy: 1)
        page.editor.setSelectedRange(NSRange(location: 0, length: 3))
        XCTAssertFalse(caret.isShown, "a selection has no caret")
        // Other programs still learn where the words are.
        XCTAssertGreaterThan(page.editor.firstRect(forCharacterRange: NSRange(location: 2, length: 0), actualRange: nil).height, 10)
    }

    func testTheHandsWriteAtOneHeight() throws {
        WritePreferences.shared.keepsWritingLine = true
        let (document, page) = try page((1...80).map { "Line \($0)." }.joined(separator: "\n"))
        defer { document.close() }
        let editor = page.editor
        editor.setSelectedRange(NSRange(location: 200, length: 0))
        document.type("a")
        let height = try XCTUnwrap(editor.height(of: editor.selectedRange().location))
        for _ in 0..<6 {
            editor.insertNewline(nil)
            XCTAssertEqual(try XCTUnwrap(editor.height(of: editor.selectedRange().location)), height, accuracy: 1.5)
        }
        for _ in 0..<4 {
            editor.deleteBackward(nil)
            XCTAssertEqual(try XCTUnwrap(editor.height(of: editor.selectedRange().location)), height, accuracy: 1.5)
        }
        // A click moves nothing.
        let before = editor.enclosingScrollView?.contentView.bounds.minY
        editor.setSelectedRange(NSRange(location: editor.selectedRange().location + 60, length: 0))
        XCTAssertEqual(editor.enclosingScrollView?.contentView.bounds.minY, before)
    }

    func testNoRedLinesUntilTheyAreAskedFor() throws {
        let (document, page) = try page("Wrods.")
        defer { document.close() }
        XCTAssertFalse(page.editor.isContinuousSpellCheckingEnabled); XCTAssertFalse(page.editor.isGrammarCheckingEnabled)
        page.editor.toggleContinuousSpellChecking(nil)
        XCTAssertTrue(WritePreferences.shared.checksSpelling)
        let (other, second) = try self.page("More.")
        defer { other.close() }
        XCTAssertTrue(second.editor.isContinuousSpellCheckingEnabled)
    }
}

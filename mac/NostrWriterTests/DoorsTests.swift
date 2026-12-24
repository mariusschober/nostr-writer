import AppKit
import WriterFoundation
import XCTest

/// Words that come in through Shortcuts, Siri and the Services menu.
@MainActor
final class DoorsTests: XCTestCase {
    private let suite = "com.mariusschober.nostrwriter.tests.doors"

    override func setUp() async throws {
        PrivateClipboard.use()
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)?.set("off", forKey: "recordingChoice")
        _ = NSApplication.shared
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
    }

    func testOnlyWordsComeIn() throws {
        XCTAssertEqual(try Doors.clean("  one\r\ntwo\rthree\u{0}\u{1B}[31m\n"), "one\ntwo\nthree[31m")
        XCTAssertThrowsError(try Doors.clean(" \n\u{0}")) { XCTAssertEqual($0 as? Doors.Closed, .nothing) }
        XCTAssertThrowsError(try Doors.clean(String(repeating: "x", count: Doors.most + 1))) { XCTAssertEqual($0 as? Doors.Closed, .tooLong) }
    }

    func testAddedWordsStandBehindTheLastParagraph() throws {
        for (before, after) in [("", "New."), ("Old.", "Old.\n\nNew."), ("Old.\n", "Old.\n\nNew."), ("Old.\n\n", "Old.\n\nNew.")] {
            let document = try WriterDocument.forTests(before, desk: .forTests())
            let editor = try XCTUnwrap(document.openPage()).editor
            editor.setSelectedRange(NSRange(location: 0, length: 0))
            try Doors.add("New.", to: document)
            XCTAssertEqual(editor.string, after)
            if !before.isEmpty { XCTAssertEqual(editor.selectedRange().location, 0) }
            document.close()
        }
    }

    func testAQuotationKeepsWhatIsSelectedAndNamesItsPage() throws {
        let document = try WriterDocument.forTests("Mine.", desk: .forTests()), page = document.page.page
        page.editor.setSelectedRange(NSRange(location: 0, length: 5))
        try Doors.quote("Theirs.", link: "https://example.com/a", in: document, hands: XCTUnwrap(page.editor.hands))
        XCTAssertEqual(page.editor.string, "Mine.\n\n> Theirs.")
        let mark = try XCTUnwrap(document.note.sources?.marks.first { $0.kind == .quotation })
        XCTAssertEqual(mark.link, "https://example.com/a")
        document.close()
    }

    func testOnlyAWebPageIsASource() {
        let board = NSPasteboard(name: .init("doors.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        for (said, isTaken) in [("https://example.com/a", true), ("file:///etc/passwd", false), ("javascript:alert(1)", false), ("https://", false)] {
            board.clearContents(); board.setString(said, forType: .init("org.chromium.source-url"))
            XCTAssertEqual(Doors.source(on: board) != nil, isTaken, said)
        }
    }
}

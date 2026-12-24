import AppKit
import WriterFoundation
import XCTest

/// The page without eyes, without a mouse, and in a large hand.
@MainActor
final class EarsTests: XCTestCase {
    private let text = "# One\n\nFirst words. Second words.\n\n```\n# no heading\n```\n\n## Two\n\nLast words.\n"

    func testHeadingsAndSentencesAreFoundInBothDirections() {
        let letters = Array(text.utf16)
        let first = PageEars.heading(in: letters, from: -1, isForward: true)
        XCTAssertEqual(first?.words, "One, level 1")
        let second = PageEars.heading(in: letters, from: first!.range.lowerBound, isForward: true)
        XCTAssertEqual(second?.words, "Two, level 2", "code has no headings")
        XCTAssertNil(PageEars.heading(in: letters, from: second!.range.lowerBound, isForward: true))
        XCTAssertEqual(PageEars.heading(in: letters, from: second!.range.lowerBound, isForward: false), first)
        XCTAssertEqual(PageEars.heading(in: Array("# Ohne Ende".utf16), from: -1, isForward: true)?.range, 2..<11)
    }

    func testThePageIsReadAsAText() async throws {
        let document = try WriterDocument.forTests(text, desk: .forTests()), page = document.pageController!
        XCTAssertEqual(page.editor.accessibilityLabel(), "Text")
        XCTAssertEqual(page.editor.accessibilityValue() as? String, text)
        XCTAssertEqual(page.editor.accessibilityCustomRotors().count, 2)
        page.ears?.onMarks = { [.init(range: 7..<19, words: "52 words. The longest sentence here.")] }
        XCTAssertEqual(page.editor.accessibilityCustomRotors().map(\.label).first, "Marks")
    }

    func testWhatStandsAroundGrowsWithTheText() {
        XCTAssertEqual([14, 20, 24, 25, 30, 31, 32].map { Around.scale(for: $0) }, [1, 1, 1, 1.15, 1.15, 1.3, 1.3])
    }

    /// Arabic and Hebrew begin at the right edge of the column, and their marks hang beyond it.
    func testParagraphsFromRightToLeftBeginAtTheRight() async throws {
        let document = try WriterDocument.forTests("## שלום\n\nمرحبا بالعالم\n\nWords", desk: .forTests()), editor = document.pageController!.editor
        editor.frame.size.width = 1_000
        let letters = Array("## שלום\n\nمرحبا بالعالم\n\nWords".utf16), right = editor.columnStart + editor.column
        let arabic = letters.firstIndex(of: 0x0645)!, first = try XCTUnwrap(editor.lines(of: arabic..<(arabic + 1)).first?.rect)
        XCTAssertEqual(first.maxX, right, accuracy: 2)
        let sign = try XCTUnwrap(editor.lines(of: 0..<1).first?.rect)
        XCTAssertGreaterThan(sign.minX, right - 1, "the sign hangs in the right margin")
        let latin = letters.count - 5, words = try XCTUnwrap(editor.lines(of: latin..<(latin + 1)).first?.rect)
        XCTAssertEqual(words.minX, editor.columnStart, accuracy: 2)
    }
}

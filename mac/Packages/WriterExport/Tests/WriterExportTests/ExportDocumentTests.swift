import Foundation
import WriterFoundation
import XCTest
@testable import WriterExport

enum Fixture {
    static let torture: String = {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../../product/mac/fixtures/export-torture.md").standardized
        return try! String(contentsOf: url, encoding: .utf8)
    }()
    static func snapshot(_ text: String = torture, options: ExportJob.Options = .init(), images: [String: Data] = ["images/square.png": square]) -> ExportJob {
        ExportJob(source: try! SourceSnapshot(documentID: DocumentID(), revision: Revision(3), utf8: Data(text.utf8)), options: options, images: images)
    }
    /// A 64 by 48 grey PNG.
    static let square = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAAAwCAAAAACEICPDAAAApklEQVR42u3WyQKBAAAA0fls0aK0kuwVol/lB5zm6j7vPiyC5SqM4mSdZpu8KKu62e7afXc4ns6X660fxvvjOb3e868O6Y9If0L6M9JfkP6K9Dek75F+QPoR6e9I/0D6J9JPSP9C+jfSz0i/QPoA6ZdIv0L6EOkjpI+RPkH6NdKnSJ8h/Qbpc6QvkL5E+grpa6RvkH6L9Dukb5F+j/Qd/0/8f+K3+wADQ4b7xAbChAAAAABJRU5ErkJggg==")!
}

final class ExportDocumentTests: XCTestCase {
    private func count(_ blocks: [ExportDocument.Block], _ matches: (ExportDocument.Block) -> Bool) -> Int {
        blocks.reduce(0) { sum, block in
            let inner = switch block {
            case .quote(let blocks): count(blocks, matches)
            case .list(_, let items): items.reduce(0) { $0 + count($1.blocks, matches) }
            default: 0
            }
            return sum + (matches(block) ? 1 : 0) + inner
        }
    }

    func testTortureFixtureKeepsItsMeaning() throws {
        let document = ExportDocument(markdown: Fixture.torture)
        let headings = document.blocks.compactMap { if case .heading(let level, _) = $0 { level } else { nil } }
        XCTAssertEqual(headings, [1, 2, 3, 4, 5, 6, 1])
        XCTAssertEqual(count(document.blocks) { if case .list = $0 { true } else { false } }, 5)
        XCTAssertEqual(count(document.blocks) { if case .quote = $0 { true } else { false } }, 2)
        XCTAssertEqual(count(document.blocks) { if case .code = $0 { true } else { false } }, 3)
        XCTAssertEqual(count(document.blocks) { if case .image = $0 { true } else { false } }, 2)
        XCTAssertEqual(document.footnotes.count, 2)
        XCTAssertEqual(document.firstHeading, "On keeping a notebook")
        XCTAssertEqual(document.warnings.count, 3)
        let table = try XCTUnwrap(document.blocks.compactMap { if case .table(let table) = $0 { table } else { nil } }.first)
        XCTAssertEqual(table.alignments, [.left, .right, .center])
        XCTAssertEqual(ExportDocument.plainText(table.rows[0][2]), "blue | black")
        XCTAssertEqual(table.rows.count, 3)
    }

    func testInlineStylesBreaksAndEscapes() {
        guard case .paragraph(let runs) = ExportDocument(markdown: "a *b **c*** `d*` \\*e\\*\nf  \ng ~~h~~").blocks[0] else { return XCTFail() }
        XCTAssertEqual(runs, [
            .init(content: .text("a ")), .init(content: .text("b "), style: .emphasis), .init(content: .text("c"), style: [.emphasis, .strong]),
            .init(content: .text(" ")), .init(content: .text("d*"), style: .code), .init(content: .text(" *e* f")), .init(content: .lineBreak),
            .init(content: .text("g ")), .init(content: .text("h"), style: .strikethrough),
        ])
    }

    func testOnlySafeLinksStayClickable() {
        for text in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "relative.md", "https:"] { XCTAssertNil(ExportDocument.safeLink(text), text) }
        for text in ["https://example.com", "mailto:a@example.com"] { XCTAssertNotNil(ExportDocument.safeLink(text), text) }
    }

    func testRawHTMLIsKeptAsText() {
        let document = ExportDocument(markdown: "<script>alert(1)</script>\n\nword <b>x</b>")
        XCTAssertEqual(document.blocks.first, .code("<script>alert(1)</script>"))
        guard case .paragraph(let runs) = document.blocks[1] else { return XCTFail() }
        XCTAssertEqual(ExportDocument.plainText(runs), "word <b>x</b>")
        XCTAssertEqual(document.warnings.count, 1)
    }

    func testUnusedFootnoteIsReported() {
        let document = ExportDocument(markdown: "Text.[^a]\n\n[^a]: Used.\n[^b]: Never used.")
        XCTAssertEqual(document.footnotes.count, 1)
        XCTAssertEqual(document.warnings.count, 1)
    }

    func testEmptyAndDeeplyNestedTextIsSafe() {
        XCTAssertEqual(ExportDocument(markdown: "").blocks, [])
        XCTAssertFalse(ExportDocument(markdown: String(repeating: "> ", count: 400) + "deep").blocks.isEmpty)
        XCTAssertFalse(ExportDocument(markdown: String(repeating: "[", count: 20_000)).blocks.isEmpty)
    }
}

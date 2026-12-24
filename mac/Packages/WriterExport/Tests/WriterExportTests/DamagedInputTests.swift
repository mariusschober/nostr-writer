import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import WriterFoundation
import XCTest
@testable import WriterExport

/// Thousands of damaged inputs, the same on every run. Nothing may crash, hang
/// or quietly become a different document.
final class DamagedInputTests: XCTestCase {
    private var dice = Dice(state: 20_261_223)

    func testScrambledMarkdownAlwaysGivesValidWordFiles() throws {
        let signs = ["*", "_", "**", "`", "```\n", "\n", "\n\n", "> ", "- ", "1. ", "# ", "[", "](", ")", "![", "[^1]", "[^1]: ", "[^[", "^[", "[&#94;", "[\\^", "|", "|---|\n", "<div>", "&", "\\", "\t", "    ", "\r\n", "\u{0}", "👩‍💻", "e\u{301}", "ש", "https://a.b/"]
        let source = Array(Fixture.torture.unicodeScalars)
        for round in 0..<300 {
            let start = dice.next(source.count - 600)
            var text = String(String.UnicodeScalarView(source[start..<start + 600]))
            for _ in 0..<(1 + dice.next(25)) {
                let place = text.unicodeScalars.index(text.startIndex, offsetBy: dice.next(text.unicodeScalars.count))
                if dice.next(3) == 0 { text.unicodeScalars.removeSubrange(place...place) } else { text.insert(contentsOf: signs[dice.next(signs.count)], at: place) }
            }
            let word = try WordExport.data(for: Fixture.snapshot(text), createdAt: Date(timeIntervalSince1970: 0))
            for (name, part) in try ZipFiles.unpack(word) where name.hasSuffix(".xml") || name.hasSuffix(".rels") {
                XCTAssertTrue(XMLParser(data: part).parse(), "round \(round), \(name)")
            }
        }
    }

    /// Each of these made the parser read memory that was not its own.
    func testOddFootnoteSignsStayWhatTheyAre() {
        for (text, shown) in [("A [^[a]b] z", "A [^[a]b] z"), ("A [&#94;abc def] z", "A [^abc def] z"), ("A [&Hat;x] z", "A [^x] z"),
                              ("A [\\^abc] z", "A [^abc] z"), ("A `[^[a]` [&amp;](https://example.com) z", "A [^[a] & z"), ("A [^1] [R&D] z", "A  [R&D] z")] {
            let document = ExportDocument(markdown: text + "\n\n[^1]: note [^1]")
            guard case .paragraph(let runs) = document.blocks.first else { XCTFail(text); continue }
            XCTAssertEqual(ExportDocument.plainText(runs), shown, text)
        }
    }

    func testLongRunsOfOneSignTakeNoTime() throws {
        for sign in ["[", ">", "> ", "*", "`", "_", "![", "](", "- ", "|", "[^1]", "<", "&", "\\", "# "] {
            let start = ContinuousClock.now
            _ = try WordExport.data(for: Fixture.snapshot(String(repeating: sign, count: 100_000)), createdAt: Date(timeIntervalSince1970: 0))
            _ = try? MarkdownAssetReferences.relativeImagePaths(in: Fixture.snapshot(String(repeating: sign, count: 100_000)).source)
            let spent = ContinuousClock.now - start
            print("runs", sign, spent)
            XCTAssertLessThan(spent, .seconds(10), sign)
        }
    }

    /// Deeper than any page, but every word is still there and in its place.
    func testDeepNestingKeepsEveryWord() throws {
        for depth in [3, 32, 33, 65, 5_000] {
            let quotes = String(repeating: "> ", count: depth) + "deep *words* here"
            XCTAssertTrue("\(ExportDocument(markdown: quotes).blocks)".contains("words"), "\(depth)")
            let inline = String(repeating: "*a **b ", count: depth) + "middle" + String(repeating: " b** a*", count: depth)
            guard case .paragraph(let runs)? = ExportDocument(markdown: inline).blocks.first else { XCTFail("\(depth)"); continue }
            XCTAssertEqual(ExportDocument.plainText(runs).filter { $0 == "a" || $0 == "b" }.count, depth * 4, "\(depth)")
            let pictures = String(repeating: "![", count: depth) + "x](a/b.png)" + String(repeating: "](c.png)", count: depth - 1)
            XCTAssertEqual(try MarkdownAssetReferences.relativeImagePaths(in: Fixture.snapshot(pictures).source), depth == 1 ? ["a/b.png"] : ["a/b.png", "c.png"], "\(depth)")
        }
    }

    func testDamagedArchivesNeverOpenAsSomethingElse() throws {
        let original = DocumentArchive(title: "Synthetic", source: Data("# Text\n\nThat must stay exact.".utf8), images: ["Text.assets/a.png": Fixture.square], writingRecord: nil)
        let bytes = try original.data()
        for round in 0..<3_000 {
            var damaged = bytes
            for _ in 0..<(1 + dice.next(4)) { damaged[dice.next(damaged.count)] = UInt8(dice.next(256)) }
            if dice.next(4) == 0 { damaged = damaged.prefix(dice.next(damaged.count)) }
            guard let opened = try? DocumentArchive(data: damaged) else { continue }
            XCTAssertEqual(opened.source, original.source, "round \(round)")
            XCTAssertEqual(opened.images, original.images, "round \(round)")
        }
    }
}

/// SplitMix64, so a failure can be repeated.
struct Dice {
    var state: UInt64
    mutating func next(_ sides: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((value ^ (value >> 31)) % UInt64(max(1, sides)))
    }
}

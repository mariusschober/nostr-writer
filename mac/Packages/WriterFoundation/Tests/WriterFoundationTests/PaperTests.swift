import XCTest
@testable import WriterFoundation

final class PaperTests: XCTestCase {
    func testMarksAtTheBeginningOfALine() {
        func mark(_ line: String) -> (LineMark.Kind, Int, Int) { let one = LineMark(Array(line.utf16)); return (one.kind, one.length, one.level) }
        let cases: [(String, LineMark.Kind, Int, Int)] = [
            ("# On bees", .heading(1), 2, 0), ("###### Six", .heading(6), 7, 0), ("####### Seven", .none, 0, 0), ("#bees", .none, 0, 0), ("#", .none, 0, 0), ("## \n", .heading(2), 3, 0),
            ("> She said", .quote, 2, 0), (">", .quote, 1, 0), ("> > Twice", .quote, 4, 0), (">>x", .quote, 2, 0),
            ("- one", .list, 2, 0), ("* one", .list, 2, 0), ("+ one", .list, 2, 0), ("-one", .none, 0, 0), ("-", .none, 0, 0), ("- ", .list, 2, 0),
            ("1. one", .list, 3, 0), ("12) one", .list, 4, 0), ("1234567890. no", .none, 0, 0), ("1990 was", .none, 0, 0), ("3.5 percent", .none, 0, 0),
            ("- [ ] milk", .list, 6, 0), ("- [x] milk", .list, 6, 0), ("- [y] milk", .list, 2, 0), ("- [ ]milk", .list, 2, 0),
            ("  - two", .list, 4, 1), ("\t- two", .list, 3, 1), ("            - deep", .list, 14, 4), ("  indented words", .none, 0, 0),
            ("*emphasis* here", .none, 0, 0), ("**strong**", .none, 0, 0), ("", .none, 0, 0), ("\n", .none, 0, 0)
        ]
        for (line, kind, length, level) in cases {
            let found = mark(line)
            XCTAssertEqual(found.0, kind, line); XCTAssertEqual(found.1, length, line); XCTAssertEqual(found.2, level, line)
        }
    }

    func testTheLightFallsOnWhatIsWritten() {
        XCTAssertEqual(PageLight().level(at: 5), .full)
        let sentence = PageLight(.sentence, sentence: 10..<20, paragraph: 0..<40)
        XCTAssertEqual([5, 10, 19, 20, 40].map(sentence.level(at:)), [.near, .full, .full, .near, .rest])
        let paragraph = PageLight(.paragraph, sentence: 10..<20, paragraph: 0..<40)
        XCTAssertEqual([5, 39, 40].map(paragraph.level(at:)), [.full, .full, .rest])
        XCTAssertEqual(PageLight(.off, sentence: 1..<2, paragraph: 0..<4), PageLight())
        XCTAssertEqual(PageLight.Mode.off.next.next.next, .off)

        // Typing in a sentence keeps the light on it, the next sentence is another one.
        var moved = sentence
        moved.edited(EditSpan(5..<8, delta: 3))
        XCTAssertEqual(moved.lit, 13..<23)
        XCTAssertTrue(sentence.isSame(as: PageLight(.sentence, sentence: 10..<21, paragraph: 0..<41)))
        XCTAssertFalse(sentence.isSame(as: PageLight(.sentence, sentence: 20..<30, paragraph: 0..<40)))
        XCTAssertFalse(sentence.isSame(as: PageLight()))
    }

    func testEveryPaperIsReadable() {
        for name in Paper.Name.allCases {
            let paper = Paper(name)
            XCTAssertGreaterThan(paper.ink.contrast(to: paper.paper), 12, name.rawValue)
            for (what, one) in [("fresh", paper.fresh), ("quiet", paper.quiet), ("violet", paper.violet), ("ember", paper.ember), ("second", paper.second)] {
                XCTAssertGreaterThanOrEqual(one.contrast(to: paper.paper), 4.4, "\(name) \(what)")
            }
            XCTAssertGreaterThan(paper.ink.contrast(to: paper.select), 7, name.rawValue)
            let more = Paper(name, hasMoreContrast: true)
            XCTAssertGreaterThanOrEqual(more.rest.contrast(to: more.paper), 4.5, name.rawValue)
            XCTAssertGreaterThanOrEqual(more.line.contrast(to: more.paper), 3, name.rawValue)
            XCTAssertEqual(more.ink, paper.ink)
        }
        XCTAssertEqual(Ink(0).contrast(to: Ink(0xFFFFFF)), 21, accuracy: 0.001)
    }

    func testColoursFollowRoleLightAndInk() {
        let paper = Paper(.day)
        XCTAssertEqual(paper.colour(.words), paper.ink)
        XCTAssertEqual(paper.colour(.words, wetness: 1), paper.fresh)
        XCTAssertEqual(paper.colour(.mark, wetness: 1), paper.quiet)
        XCTAssertEqual(paper.colour(.link, wetness: 1), paper.violet)
        for role in [Paper.Role.words, .mark, .link, .code] {
            XCTAssertEqual(paper.colour(role, .rest), paper.rest)
            XCTAssertEqual(paper.colour(role, .near), paper.quiet)
        }
    }
}

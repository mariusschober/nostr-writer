import WriterFoundation
import XCTest
@testable import WriterNostr

final class PublicTextTests: XCTestCase {
    private func content(_ source: String, title: String? = "T", _ change: (inout PublicText.Side) -> Void = { _ in }) -> String {
        make(source, title: title, change).content
    }
    private func make(_ source: String, title: String? = "T", _ change: (inout PublicText.Side) -> Void = { _ in }) -> PublicText {
        var side = PublicText.Side()
        side.title = title; change(&side)
        return PublicText.make(source: source, side: side)
    }
    private func check(_ cases: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (source, expected) in cases { XCTAssertEqual(content(source), expected, source.debugDescription, file: file, line: line) }
    }

    private let key = try! NostrPublicKey(hex: "3bf0c63fcb93463407af97a5e5ee64fa883d107ef9e558472c4eb9aaaefa459d")
    private var npub: String { NIP19.npub(key) }

    // MARK: Title

    func testAHeadingThatRepeatsTheTitleGoesOnce() {
        for (source, expected) in [
            ("# On bees\n\nThey hum.\n", "They hum.\n"),
            ("\n\n# On bees #\n\n\nThey hum.", "They hum."),
            ("# On bees\r\n\r\nThey hum.\r\n", "They hum.\n"),
            ("On bees\n===\n\nThey hum.", "They hum."),
            ("On bees\r\n=\r\nThey hum.", "They hum."),
            ("\u{FEFF}# On bees\nThey hum.", "They hum."),
            ("# On *bees*\n\n    code stays\n", "    code stays\n"),
            ("# On `bees`\n\nx", "x"),
            ("<!-- for me -->\n# On bees\n\nx", "x"),
            ("---\ndate: today\n---\n# On bees\n\nx", "x"),
            ("# On bees", ""),
        ] { XCTAssertEqual(content(source, title: " On bees "), expected, source.debugDescription) }
        for source in ["They hum.", "", "They hum.\n", "## On bees\n\nText", "# On wasps\n\nText", "On bees\n\nText", "On bees\n---\n\nText",
                       "    # On bees\n\nText", "Text\n\n# On bees\n", "# On bees#\n\nText"] {
            XCTAssertEqual(content(source, title: "On bees"), source, source.debugDescription)
        }
    }

    func testTheTitleComesFromTheTextUnlessTheAuthorSaysOtherwise() {
        for (source, title) in [("# On bees\n\nx", "On bees"), ("# On **bees** and [wasps](https://a.b)", "On bees and wasps"), ("Words first.\n\n## Later", "Later"),
                                ("---\ntitle: \"From above\"\n---\n# Else", "From above"), ("On bees\n===\n", "On bees"), ("# C#\nText", "C#"),
                                ("No heading.", "File"), ("```\n# code\n```", "File"), ("# snake_case stays", "snake_case stays"), ("# _Bees_ #", "Bees")] {
            var side = PublicText.Side(); side.name = "File"
            XCTAssertEqual(PublicText.make(source: source, side: side).title, title, source)
        }
        XCTAssertFalse(make("Words.", title: nil).isReady)
        XCTAssertTrue(make("Words.").isReady)
    }

    // MARK: Front matter

    func testFrontMatterStaysAtHomeAndSuggests() {
        let source = "---\ntitle: 'On bees'\ndescription: Short.\ntags: [Bees, \"Quiet days\"]\n---\n\nThey hum."
        let text = make(source, title: nil)
        XCTAssertEqual(text.content, "They hum.")
        XCTAssertEqual(text.title, "On bees"); XCTAssertEqual(text.summary, "Short."); XCTAssertEqual(text.topics, ["bees", "quiet days"])
        let set = make(source, title: "Mine") { $0.summary = "Longer."; $0.topics = ["wasps"] }
        XCTAssertEqual([set.title, set.summary] + set.topics, ["Mine", "Longer.", "wasps"])
        XCTAssertEqual(make("---\ntags:\n  - a\n  - b\nx: y\n---\nz").topics, ["a", "b"])
        check([("---\n\nWords.\n\n---\n\nMore.", "---\n\nWords.\n\n---\n\nMore."), ("---\nnever: ends\n\nWords", "---\nnever: ends  \n\nWords".replacingOccurrences(of: "  ", with: "")),
               ("Words\n\n---\na: b\n---", "Words\n\n---\na: b\n---")])
    }

    // MARK: Private notes

    func testPrivateNotesNeverLeave() {
        check([
            ("a <!-- x --> b", "a b"), ("a<!-- x -->b", "ab"), ("<!-- x -->\n\nWords", "Words"), ("One.\n\n<!-- x -->\n\nTwo.", "One.\n\nTwo."),
            ("One.\n\n<!-- x\n\ny\n-->\n\nTwo.", "One.\n\nTwo."), ("One. <!-- x -->\n\nTwo.", "One.\n\nTwo."), ("- a <!-- x -->\n- b", "- a\n- b"),
            ("One.\n\nTwo <!-- never ends\n\nThree.", "One.\n\nTwo"), ("`<!-- shown -->`", "`<!-- shown -->`"), ("```\n<!-- shown -->\n```", "```\n<!-- shown -->\n```"),
            ("<!-- `a -->b` c", "b` c"), ("<!-- ```\n-->\nWords", "Words"), ("\\<!-- x", "\\<!-- x"), ("<!---->x", "x"), ("a <!-- x --><!-- y --> b", "a b"),
            ("    <!-- code -->", "    <!-- code -->"),
        ])
        XCTAssertEqual(make("One. <!-- x").remarks.map(\.words), ["<!--"])
        XCTAssertFalse(content("<<!-- a -->!-- secret -->x").contains("<!--"))
    }

    // MARK: Lines

    func testLinesThatAMachineWrappedAreJoined() {
        let long = String(repeating: "word ", count: 12).trimmingCharacters(in: .whitespaces)
        check([
            (long + "\n" + long + "\nend", long + " " + long + " end"), ("short\nlines\nstay", "short  \nlines  \nstay"),
            (long + "\nshort\nend", long + "  \nshort  \nend"), (long + "  \n" + long + "\nend", long + "  \n" + long + " end"),
            ("a\\\nb", "a\\\nb"), ("a  \nb", "a  \nb"), ("one\n\ntwo", "one\n\ntwo"), ("- a\n- b", "- a\n- b"), ("- a\n  b\n  c", "- a\n  b\n  c"),
            ("- a\n\n  b\n  c", "- a\n\n  b\n  c"), ("> a\n> b", "> a\n> b"), ("> a\nb\nc", "> a\nb\nc"), ("| a | b |\n|---|---|\n| c | d |", "| a | b |\n|---|---|\n| c | d |"),
            ("a | b\n--- | ---\nc | d", "a | b\n--- | ---\nc | d"), ("## H\na\nb", "## H\na  \nb"), ("Head\n---\na", "Head\n---\na"), ("a\n***\nb", "a\n***\nb"),
            ("a\n```\nx\ny\n```\nb", "a\n```\nx\ny\n```\nb"), ("    x\n    y", "    x\n    y"), ("\tx\n\ty", "\tx\n\ty"), ("1. a\n2. b", "1. a\n2. b"),
            ("[^1]: a\nb", "[^1]: a\nb"), ("a `x\ny` b", "a `x\ny` b"), ("- a\n\nb\nc", "- a\n\nb  \nc"),
        ])
    }

    // MARK: HTML

    func testHTMLGoesAndItsWordsStay() {
        check([
            ("a<br>b", "a  \nb"), ("a<br/>\nb", "a  \nb"), ("<div>\n\nWords\n\n</div>", "Words\n"), ("a <b>bold</b> b", "a bold b"), ("<p align=\"center\">x</p>", "x"),
            ("1 < 2 and 3 > 2", "1 < 2 and 3 > 2"), ("`<b>`", "`<b>`"), ("<https://a.b>", "<https://a.b>"), ("<me@a.b>", "<me@a.b>"), ("\\<b>", "\\<b>"),
            ("| a<br>b |\n|---|", "| a b |\n|---|"), ("<<b>script>x", "x"), ("a<sup>2</sup>", "a2"),
        ])
        XCTAssertEqual(make("a<sup>2</sup>").remarks.map(\.text), ["Readers don't get HTML. Its words stay."])
    }

    // MARK: People and posts

    func testPeopleGetTheirAddressAndATag() throws {
        let known = PublicText.Person(key: key.hex, relay: "wss://r.example", name: "Tomas")
        let profile = "nostr:" + NIP19.nprofile(key, relays: ["wss://r.example"])
        let text = make("@tomas and @tomas's bees, by @unknown. me@tomas.com `@tomas` \\@tomas") { $0.people = ["tomas": known] }
        XCTAssertEqual(text.content, "\(profile) and \(profile)'s bees, by @unknown. me@tomas.com `@tomas` \\@tomas")
        XCTAssertEqual(text.tags.filter { $0[0] == "p" }, [["p", key.hex, "wss://r.example"]])
        XCTAssertEqual(text.people.map(\.name), ["tomas", "unknown"]); XCTAssertNil(text.people[1].person)
        check([(npub, "nostr:" + npub), ("@" + npub, "nostr:" + npub), ("nostr:" + npub, "nostr:" + npub), ("(\(npub)).", "(nostr:\(npub))."),
               ("https://njump.me/\(npub)", "https://njump.me/\(npub)"), ("`\(npub)`", "`\(npub)`"), ("[he](\(npub))", "[he](nostr:\(npub))"),
               ("[he](nostr:\(npub))", "[he](nostr:\(npub))"), (npub + "x", npub + "x"), (String(npub.dropLast()) + "q", String(npub.dropLast()) + "q"),
               ("<nostr:\(npub)>", "nostr:" + npub)])
        XCTAssertEqual(make(npub + " " + npub).tags.count { $0[0] == "p" }, 1)
    }

    func testQuotedPostsGetTheirTag() throws {
        let id = String(repeating: "ab", count: 32)
        let note = Bech32.encode("note", try EventID(hex: id).bytes)
        let address = NIP19.naddr(identifier: "on-light", author: key, kind: 30023, relays: ["wss://r.example"])
        let text = make("\(note)\n\n[light](\(address))\n\nnostr:\(address)")
        XCTAssertEqual(text.content, "nostr:\(note)\n\n[light](nostr:\(address))\n\nnostr:\(address)")
        XCTAssertEqual(Set(text.tags.filter { $0[0] == "q" }), [["q", id], ["q", "30023:\(key.hex):on-light", "wss://r.example"]])
    }

    func testASecretKeyStopsEverything() {
        let secret = NIP19.nsec([UInt8](repeating: 7, count: 32))
        for source in [secret, "nostr:" + secret, "[x](\(secret))"] {
            let text = make(source)
            XCTAssertFalse(text.isReady, source); XCTAssertTrue(text.remarks.contains(where: \.stops))
        }
    }

    // MARK: Links

    func testLinksToOwnTexts() {
        let address = NIP19.naddr(identifier: "on-light", author: key, kind: 30023, relays: [])
        for source in ["See [this](On light.md).", "See [this](On%20light.md).", "See [this](<On light.md>).", "See [this](On light.md#part).", "See [this][l].\n\n[l]: <On light.md>"] {
            let text = make(source)
            XCTAssertEqual(text.content.trimmingCharacters(in: .newlines), "See this.", source)
            XCTAssertEqual(text.links, ["On light"], source)
            XCTAssertEqual(text.remarks.first?.text, "“On light” isn't published yet, so its link goes out as plain words.")
            let known = make(source) { $0.articles = ["On light.md": address] }
            XCTAssertEqual(known.content.trimmingCharacters(in: .newlines), "See [this](nostr:\(address)).", source)
            XCTAssertTrue(known.remarks.isEmpty)
        }
        check([("[a](https://b.c/d_(e))", "[a](https://b.c/d_(e))"), ("[a](https://b.c \"t\")", "[a](https://b.c \"t\")"), ("[a](file:///Users/me/x.pdf)", "a"),
               ("[a](/Users/me/x.md)", "a"), ("[a](javascript:alert(1))", "a"), ("file:///Users/me/x.pdf", "x.pdf"), ("[a](#part)", "[a](#part)"),
               ("[a](mailto:b@c.d)", "[a](mailto:b@c.d)"), ("\\[a](b.md)", "\\[a](b.md)"), ("[a [b] c](https://d.e)", "[a [b] c](https://d.e)"),
               ("[a][b]\n\n[b]: https://c.d", "[a][b]\n\n[b]: https://c.d"), ("[ ] open", "[ ] open"), ("`[a](b.md)`", "`[a](b.md)`")])
    }

    func testBracketsAndSignsWithoutEndTakeNoTime() {
        let start = ContinuousClock.now
        for piece in ["a", "[", "![", "<", "`", "@a", "#", "](", " ", "_", "*", "<!--", "a.", "| ", "\\"] { _ = content(String(repeating: piece, count: 20_000)) }
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(10))
        print("signs without end:", ContinuousClock.now - start)
    }

    // MARK: Topics

    func testTopicsInTheText() {
        for (source, topics) in [("#Bees hum", ["bees"]), ("a #bees, #wasps. #bees", ["bees", "wasps"]), ("# Bees", []), ("#1 and #2024", []), ("#2024er", ["2024er"]),
                                 ("https://a.b/#part", []), ("[a](https://a.b/#part)", []), ("`#bees`", []), ("a#b", []), ("\\#bees", []), ("&#x27;", []), ("#Müller-Thurgau", ["müller-thurgau"]),
                                 ("(#bees)", ["bees"]), ("```\n#include\n```", [])] as [(String, [String])] {
            let text = make(source)
            XCTAssertEqual(text.topicsInText, topics, source)
            XCTAssertEqual(text.content, source, source)
        }
        XCTAssertEqual(make("#bees") { $0.topics = ["Wasps", "bees"] }.topics, ["wasps", "bees"])
    }

    // MARK: Pictures

    func testPicturesWaitForTheirAddress() {
        let sent = PublicText.Sent(address: "https://p.example/ab.jpg", type: "image/jpeg", width: 640, height: 480, digest: "ab")
        let source = "![A *bee*](Bees/one two.jpg \"Seen today\")\n\n![](two.png)\n\n![web](https://a.b/c.png)"
        let waiting = make(source)
        XCTAssertEqual(waiting.content, "![A *bee*](picture-on-this-mac:1 \"Seen today\")\n\n![](picture-on-this-mac:2)\n\n![web](https://a.b/c.png)")
        XCTAssertEqual(waiting.waitingPictures.map(\.path), ["Bees/one two.jpg", "two.png"]); XCTAssertFalse(waiting.isReady)
        XCTAssertEqual(waiting.remarks.map(\.text), ["One picture has no description."])
        let ready = make(source) { $0.pictures = ["Bees/one two.jpg": sent, "two.png": sent] }
        XCTAssertEqual(ready.content, "![A *bee*](https://p.example/ab.jpg \"Seen today\")\n\n![](https://p.example/ab.jpg)\n\n![web](https://a.b/c.png)")
        XCTAssertEqual(ready.tags.filter { $0[0] == "imeta" }, [["imeta", "url https://p.example/ab.jpg", "m image/jpeg", "dim 640x480", "alt A bee", "x ab"], ["imeta", "url https://a.b/c.png", "alt web"]])
        XCTAssertTrue(ready.isReady)
        XCTAssertFalse(make("![a](b.png)") { $0.pictures = ["b.png": .init(address: "http://p.example/x", type: "", width: 0, height: 0, digest: "")] }.isReady)
        XCTAssertEqual(content("[![a](b.png)](https://c.d)"), "[![a](picture-on-this-mac:1)](https://c.d)")
        XCTAssertEqual(content("![a][p]\n\n[p]: b.png"), "![a](picture-on-this-mac:1)\n\n")
        XCTAssertEqual(content("`![a](b.png)`"), "`![a](b.png)`")
    }

    // MARK: All together

    func testCodeStaysAsItIs() {
        let inside = "<b>x</b> @tomas #tag \(npub) [a](b.md) ![a](b.png) <!-- n --> file:///Users/x\nshort\nlines"
        for source in ["```\n\(inside)\n```", "~~~ swift\n\(inside)\n~~~", "````\n```\n\(inside)\n```\n````", "> ```\n> <b>x</b>\n> ```", "```\n\(inside)"] {
            let text = make(source) { $0.people = ["tomas": .init(key: key.hex)] }
            XCTAssertEqual(text.content, source); XCTAssertEqual(text.tags, [["title", "T"]]); XCTAssertTrue(text.remarks.isEmpty)
        }
    }

    func testTheOrderOfTheTags() {
        var side = PublicText.Side()
        side.title = "T"; side.summary = "S"; side.cover = "https://a.b/c.jpg"; side.topics = ["x"]
        let text = PublicText.make(source: "\(npub) ![p](https://a.b/d.jpg)", side: side, language: "DE")
        XCTAssertEqual(text.tags(identifier: "t", publishedAt: 5), [["d", "t"], ["title", "T"], ["summary", "S"], ["image", "https://a.b/c.jpg"], ["published_at", "5"], ["t", "x"], ["p", key.hex],
                                                                   ["imeta", "url https://a.b/d.jpg", "alt p"], ["L", "ISO-639-1"], ["l", "de", "ISO-639-1"]])
    }

    func testANoteKeepsItsLines() {
        let note = PublicText.note("One\ntwo #bees <b> \(npub)\n")
        XCTAssertEqual(note.content, "One\ntwo #bees <b> nostr:\(npub)")
        XCTAssertEqual(note.tags, [["t", "bees"], ["p", key.hex]])
    }

    func testTheSameTextAlwaysGivesTheSameArticle() {
        var random = SystemRandomNumberGenerator()
        func mark(_ number: UInt32) -> String { String(Character(Unicode.Scalar(number)!)) }
        let pieces: [String] = ["# T", "\n", "\n\n", "<!-- ", " -->", "`", "```\n", "@tomas", "#bee", "[a](", "b.md)", "![", "](c.png)", "<br>", "<b>", "    ", "- ", "> ", "|", "---\n", "\\", "file:///Users/me/a", "words that hum ",
                      "[x]: On.md\n", mark(0xFDD0) + "0" + mark(0xFDD1), "é", "👩‍👩‍👧", npub, "$1", "(", ")"]
        for _ in 0..<3000 {
            let source = (0..<Int.random(in: 1...24, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            var side = PublicText.Side(); side.title = "T"; side.people = ["tomas": .init(key: key.hex)]
            let once = PublicText.make(source: source, side: side)
            XCTAssertEqual(once, PublicText.make(source: source, side: side))
            XCTAssertFalse(once.content.unicodeScalars.contains { 0xFDD0...0xFDD2 ~= $0.value }, source.debugDescription)
        }
    }

    func testALongTextTakesNoTime() {
        let source = String(repeating: "A sentence with *marks*, a #topic, `code` and [a link](https://a.b/c). ", count: 60) + "\n\n"
        let start = ContinuousClock.now
        XCTAssertFalse(content(String(repeating: source, count: 60)).isEmpty)
        let time = ContinuousClock.now - start
        print("43,000 words:", time)
        XCTAssertLessThan(time, .seconds(6))
    }
}

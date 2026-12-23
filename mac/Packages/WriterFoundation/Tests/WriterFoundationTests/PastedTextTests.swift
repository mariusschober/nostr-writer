import Testing
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import WriterFoundation

/// Reads well-formed pieces of pages for the tests. The app reads real ones.
private final class Reader: NSObject, XMLParserDelegate {
    var stack: [(String, [String: String], [PastedText.Node])] = [("root", [:], [])]
    static func read(_ page: String) -> PastedText.Node {
        let reader = Reader(), parser = XMLParser(data: Data("<body>\(page)</body>".utf8))
        parser.delegate = reader
        #expect(parser.parse(), "\(page)")
        return reader.stack[0].2[0]
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) { stack.append((name, attributes, [])) }
    func parser(_ parser: XMLParser, foundCharacters string: String) { stack[stack.count - 1].2.append(.words(string)) }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let last = stack.removeLast()
        stack[stack.count - 1].2.append(.element(last.0, last.1, last.2))
    }
}

struct PastedTextTests {
    @Test(arguments: [
        ("<p>One <b>bold </b>word.</p>\n<p>Two</p>", "One **bold** word.\n\nTwo"),
        ("<h2><b>A heading</b></h2><p>Words\n   go   on.</p>", "## A heading\n\nWords go on."),
        ("<p><i>slanted</i>, <strong><em>both</em></strong></p>", "*slanted*, ***both***"),
        ("<ul><li>one</li><li>two<ol><li>in</li><li>in too</li></ol></li><li>three</li></ul><p>End</p>", "- one\n- two\n  1. in\n  2. in too\n- three\n\nEnd"),
        ("<ol start=\"4\"><li><p>four</p></li><li><p>five</p></li></ol>", "4. four\n5. five"),
        ("<blockquote><p>One</p><p>Two</p></blockquote><p>Me</p>", "> One\n>\n> Two\n\nMe"),
        ("<p>See <a href=\"https://example.com/a_(b)\">this</a> and <a href=\"javascript:run()\">that</a>.</p>", "See [this](https://example.com/a_%28b%29) and that."),
        ("<p><a href=\"https://example.com\">https://example.com</a></p>", "https://example.com"),
        ("<p>a<script>alert(1)</script><style>p{}</style>b<img src=\"https://example.com/x.png\"/>c</p>", "abc"),
        ("<p>before</p><table><tr><td>cell</td></tr></table><p>after</p>", "before\n\nafter"),
        ("<p>one<br/>two</p>", "one  \ntwo"),
        ("<pre>let a = 1\n  b *c*\n</pre>", "```\nlet a = 1\n  b *c*\n```"),
        ("<p>Use <code>git log</code>.</p>", "Use `git log`."),
        // A document out of Google Docs, all of it inside a bold that isn't.
        ("<b style=\"font-weight:normal;\" id=\"docs-internal-guid-1\"><p><span style=\"font-size:11pt;font-weight:400;\">Plain </span><span style=\"font-weight:700;\">bold</span><span style=\"font-style:italic;\"> slanted</span></p><br/><p><span>Next</span></p></b>", "Plain **bold** *slanted*\n\nNext"),
        // A list out of Word.
        ("<p class=\"MsoListParagraph\" style=\"text-indent:-18.0pt;mso-list:l0 level1 lfo1\"><span style=\"mso-list:Ignore\">·<span>   </span></span>first</p><p class=\"MsoListParagraph\" style=\"mso-list:l0 level2 lfo1\"><span style=\"mso-list:Ignore\">2.<span> </span></span>second</p>", "- first\n  2. second"),
        ("<div><div>loose</div><div>lines</div></div>", "loose\n\nlines"),
        ("<p>  </p><p>\u{A0}</p><p>x</p>", "x"),
        ("<h1>Two<br/>lines</h1>", "# Two lines"),
    ])
    func pages(page: String, markdown: String) { #expect(PastedText(page: Reader.read(page)).markdown == markdown) }

    @Test func plainPagesHaveNoForm() {
        #expect(!PastedText(page: Reader.read("<div style=\"color:red\"><span>let</span> a</div>")).hasForm)
        #expect(PastedText(page: Reader.read("<p>a <b>b</b></p>")).hasForm)
    }

    /// On the main thread, like the app: the others have only a sixteenth of its stack.
    @MainActor @Test func deepPagesEnd() {
        var node = PastedText.Node.words("in")
        for _ in 0..<5_000 { node = .element("div", [:], [node]) }
        #expect(PastedText(page: node).markdown == "")
        // Part of a page is worse than its plain words.
        #expect(!PastedText(page: .element("body", [:], [.element("h1", [:], [.words("Title")]), node])).hasForm)
    }

    @Test func quotation() {
        let text = "Before after"
        let move = TextMoves(text, selection: 6..<7).quote("One\n\nTwo\n")!
        #expect(move.replacement == "\n\n> One\n>\n> Two\n\n")
        #expect(move.selection.lowerBound == 6 + "\n\n> One\n>\n> Two".utf16.count)
        #expect(TextMoves("", selection: 0..<0).quote("a")?.replacement == "> a")
        #expect(TextMoves("", selection: 0..<0).quote(" \n ") == nil)
    }

    @Test(arguments: [
        ("old kitchen knife.jpg", "Bread.md", [String](), "old-kitchen-knife.jpg"),
        ("old kitchen knife.jpg", "Bread.md", ["Old-Kitchen-Knife.JPG", "old-kitchen-knife-2.jpg"], "old-kitchen-knife-3.jpg"),
        ("IMG_1234.HEIC", "Bread and salt.md", [], "Bread-and-salt-1.jpg"),
        ("Screenshot 2026-12-23 at 21.03.11.png", "Bread.md", ["Bread-1.jpg"], "Bread-2.jpg"),
        ("4F2C6A0E-0B0D-4B1E-9C55-0123456789AB.jpeg", "Bread.md", [], "Bread-1.jpg"),
        ("../..\\evil (1)?.png", "x.md", [], "evil-1.jpg"),
        ("Müller’s Garten.png", "x.md", [], "Müller-s-Garten.jpg"),
        ("Imagine.png", "x.md", [], "Imagine.jpg"),
    ])
    func pictureNames(file: String, text: String, taken: [String], name: String) {
        #expect(PictureName.make(from: file, text: text, type: "jpg", taken: taken) == name)
    }
    @Test func clipboardName() { #expect(PictureName.make(from: nil, text: "…", type: "png", taken: ["…-1.png"]) == "…-2.png") }

    @Test func lineForTomorrow() {
        #expect(NextLine("Next: ", at: 3) == nil); #expect(NextLine("  \n", at: 3) == nil)
        var line = NextLine("Next: the knife\n", at: 10)!
        #expect(line.words == "Next: the knife")
        line.edited(EditSpan(2..<5, delta: 3)); #expect(line.place == 13)
        line.edited(EditSpan(13..<14, delta: 1)); #expect(line.place == 13)
        line.edited(EditSpan(5..<5, delta: -20)); #expect(line.place == 5)
        func state(_ text: String) -> NextLine.State { NextLine.state(written: Array(text.utf16)) }
        #expect(state("") == .shown); #expect(state("The kni") == .hidden); #expect(state("\n\n") == .hidden)
        #expect(state("The knife was old. ") == .over)
        #expect(state("The knife was old. It") == .over)
    }
}

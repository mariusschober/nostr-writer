import Foundation

/// What matters to a writer in a text from elsewhere: paragraphs, headings, bold,
/// italic, links, lists and quotations. Everything else stays where it was.
public struct PastedText: Equatable, Sendable {
    public struct Run: Equatable, Sendable {
        public var words: String, isBold: Bool, isItalic: Bool, isCode: Bool, link: String?
        public init(_ words: String, isBold: Bool = false, isItalic: Bool = false, isCode: Bool = false, link: String? = nil) {
            (self.words, self.isBold, self.isItalic, self.isCode, self.link) = (words, isBold, isItalic, isCode, link)
        }
    }

    public enum Kind: Equatable, Sendable {
        case words, heading(Int), code
        /// The number, or nil for a bullet, and how deep it lies.
        case item(Int?, level: Int)
        /// A second paragraph of an item.
        case itemWords(level: Int)
    }

    public struct Block: Equatable, Sendable {
        public var kind: Kind, quotes: Int, runs: [Run]
        public init(_ kind: Kind = .words, quotes: Int = 0, _ runs: [Run]) { (self.kind, self.quotes, self.runs) = (kind, quotes, runs) }
    }

    public var blocks: [Block]
    public init(_ blocks: [Block]) { self.blocks = blocks.compactMap(Self.tidy) }

    /// Whether anything would be lost with the plain words.
    public var hasForm: Bool {
        blocks.contains { block in
            block.kind != .words || block.quotes > 0 || block.runs.contains { $0.isBold || $0.isItalic || $0.isCode || $0.link != nil }
        }
    }

    // MARK: Markdown

    public var markdown: String {
        var text = "", last: Block?
        for block in blocks {
            if let last {
                // Items of one list follow each other without an empty line.
                let isClose = last.isItem && block.isItem && last.quotes == block.quotes
                text += isClose ? "\n" : last.quotes > 0 && block.quotes > 0 ? "\n" + String(repeating: ">", count: min(last.quotes, block.quotes)) + "\n" : "\n\n"
            }
            let quotes = String(repeating: "> ", count: block.quotes), first: String, rest: String
            switch block.kind {
            case .words, .code: (first, rest) = ("", "")
            case .heading(let level): (first, rest) = (String(repeating: "#", count: min(max(level, 1), 6)) + " ", "")
            case .item(let number, let level):
                let depth = String(repeating: "  ", count: min(level, 3))
                first = depth + (number.map { "\($0). " } ?? "- "); rest = depth + "  "
            case .itemWords(let level): first = String(repeating: "  ", count: min(level, 3) + 1); rest = first
            }
            if block.kind == .code {
                let lines = block.runs.map(\.words).joined().trimmingSuffix { $0.isNewline }
                let fence = lines.contains("```") ? "~~~~" : "```"
                text += ([fence] + lines.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) + [fence]).map { quotes + $0 }.joined(separator: "\n")
            } else {
                var lines = Self.write(block.runs, isHeading: block.isHeading).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                if block.isHeading { lines = [lines.joined(separator: " ")] }
                text += lines.enumerated().map { quotes + ($0 == 0 ? first : rest) + $1 }.joined(separator: "  \n")
            }
            last = block
        }
        return text
    }

    private static func write(_ runs: [Run], isHeading: Bool) -> String {
        runs.map { run in
            // Marks touch the words, never the spaces around them, and never go over a line's end.
            run.words.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
                let start = line.prefix { $0.isWhitespace }, words = line.dropFirst(start.count), body = String(words.trimmingSuffix { $0.isWhitespace }), end = words.dropFirst(body.count)
                guard !body.isEmpty else { return String(line) }
                var new = run.isCode ? (body.contains("`") ? "`` \(body) ``" : "`\(body)`") : body
                if run.isItalic { new = "*\(new)*" }
                // A heading is bold already.
                if run.isBold, !isHeading { new = "**\(new)**" }
                if let link = run.link { new = link == body ? body : "[\(new)](\(link))" }
                return start + new + end
            }.joined(separator: "\n")
        }.joined()
    }

    /// Runs alike become one, spaces at the edges go, an empty block goes.
    private static func tidy(_ block: Block) -> Block? {
        var runs: [Run] = []
        for run in block.runs where !run.words.isEmpty {
            var run = run
            // Spaces wear nothing, so that marks don't open and close around them.
            if run.words.allSatisfy(\.isWhitespace), let last = runs.last, !run.words.contains("\n") { run = Run(run.words, isBold: last.isBold, isItalic: last.isItalic, isCode: last.isCode, link: last.link) }
            if var last = runs.last, last.isBold == run.isBold, last.isItalic == run.isItalic, last.isCode == run.isCode, last.link == run.link {
                last.words += run.words; runs[runs.count - 1] = last
            } else { runs.append(run) }
        }
        if block.kind != .code {
            while let first = runs.first, first.words.allSatisfy(\.isWhitespace) { runs.removeFirst() }
            while let last = runs.last, last.words.allSatisfy(\.isWhitespace) { runs.removeLast() }
            guard !runs.isEmpty else { return nil }
            runs[0].words = String(runs[0].words.trimmingPrefix { $0.isWhitespace })
            runs[runs.count - 1].words = String(runs[runs.count - 1].words.trimmingSuffix { $0.isWhitespace })
        }
        guard runs.contains(where: { $0.words.contains { !$0.isWhitespace } }) else { return nil }
        return Block(block.kind, quotes: block.quotes, runs)
    }
}

private extension PastedText.Block {
    var isItem: Bool { switch kind { case .item, .itemWords: true; default: false } }
    var isHeading: Bool { if case .heading = kind { true } else { false } }
}

private extension Substring {
    func trimmingSuffix(_ isGone: (Character) -> Bool) -> Substring {
        var end = endIndex
        while end > startIndex, isGone(self[index(before: end)]) { end = index(before: end) }
        return self[..<end]
    }
}
private extension String {
    func trimmingSuffix(_ isGone: (Character) -> Bool) -> String { String(self[...].trimmingSuffix(isGone)) }
}

// MARK: From a web page

extension PastedText {
    /// One piece of a page, as any reader of HTML can hand it over.
    public indirect enum Node: Sendable {
        case words(String)
        case element(String, [String: String], [Node])
    }

    public init(page: Node) {
        var reader = PageReader()
        reader.read(page, PageReader.Look())
        reader.close()
        // Rather the plain words than a page with some of its words missing.
        self.init(reader.isTooDeep ? [] : reader.blocks)
    }

    /// Only an address somebody can follow later, and nothing that runs.
    public static func link(_ address: String?) -> String? {
        guard let address = address.flatMap(TextMoves.address) else { return nil }
        return address
    }
}

private struct PageReader {
    struct Look { var isBold = false, isItalic = false, isCode = false, keepsSpace = false, link: String? }
    var blocks: [PastedText.Block] = []
    private var runs: [PastedText.Run] = [], kind = PastedText.Kind.words, quotes = 0
    private var lists: [(isNumbered: Bool, next: Int)] = []
    private var depth = 0
    /// Something lies deeper than anybody writes, and it wasn't read.
    private(set) var isTooDeep = false

    private static let left: Set<String> = ["script", "style", "head", "title", "meta", "link", "img", "picture", "svg", "video", "audio", "canvas", "iframe",
                                            "object", "embed", "table", "form", "input", "button", "select", "textarea", "noscript", "template", "math"]
    private static let blocks: Set<String> = ["p", "div", "section", "article", "main", "header", "footer", "aside", "nav", "figure", "figcaption", "address",
                                              "dl", "dt", "dd", "body", "html", "hr", "details", "summary"]

    mutating func close() {
        defer { runs = [] }
        guard runs.contains(where: { $0.words.contains { !$0.isWhitespace } }) else { return }
        blocks.append(.init(kind, quotes: quotes, runs))
        if case .item(_, let level) = kind { kind = .itemWords(level: level) }
    }

    mutating func read(_ node: PastedText.Node, _ look: Look) {
        guard depth < 400 else { isTooDeep = true; return }
        depth += 1; defer { depth -= 1 }
        guard case .element(let rawName, let attributes, let children) = node else {
            guard case .words(let words) = node else { return }
            return add(words, look)
        }
        let name = rawName.lowercased(), style = (attributes["style"] ?? "").lowercased().filter { $0 != " " }
        guard !Self.left.contains(name), !style.contains("display:none"), !style.contains("mso-list:ignore"), attributes["hidden"] == nil else { return }
        var look = look
        switch name {
        case "b", "strong": look.isBold = true
        case "i", "em", "cite", "dfn", "var": look.isItalic = true
        case "code", "kbd", "samp", "tt": look.isCode = true
        case "a": look.link = PastedText.link(attributes["href"]) ?? look.link
        default: break
        }
        if let weight = Self.value("font-weight", in: style) { look.isBold = weight == "bold" || weight == "bolder" || (Int(weight) ?? 0) >= 600 }
        if let slant = Self.value("font-style", in: style) { look.isItalic = slant == "italic" || slant == "oblique" }

        func all(_ look: Look) { for child in children { read(child, look) } }
        switch name {
        case "br":
            if kind == .code { runs.append(.init("\n")) } else if !runs.isEmpty { runs.append(.init("\n", isBold: look.isBold, isItalic: look.isItalic, link: nil)) }
        case "h1", "h2", "h3", "h4", "h5", "h6":
            within(.heading(Int(name.dropFirst())!)) { $0.lookless(look, children) }
        case "blockquote":
            close(); quotes += 1
            let before = kind; kind = .words
            all(look); close()
            quotes -= 1; kind = before
        case "ul", "ol":
            close()
            let before = kind
            lists.append((name == "ol", Int(attributes["start"] ?? "") ?? 1))
            all(look); close()
            lists.removeLast(); kind = before
        case "li":
            close()
            let level = max(0, lists.count - 1), before = kind
            if lists.isEmpty { kind = .item(nil, level: 0) } else {
                kind = .item(lists[level].isNumbered ? lists[level].next : nil, level: level)
                lists[level].next += 1
            }
            all(look); close()
            kind = before
        case "pre":
            within(.code) { reader in var look = Look(); look.keepsSpace = true; for child in children { reader.read(child, look) } }
        case "p" where style.contains("mso-list:") && !style.contains("mso-list:none"):
            // Word writes a list as paragraphs that carry their sign with them.
            let level = max(0, (Self.number(after: "level", in: style) ?? 1) - 1), sign = Self.ignored(children).trimmingCharacters(in: .whitespacesAndNewlines)
            within(.item(Int(sign.prefix { $0.isNumber }), level: level)) { reader in for child in children { reader.read(child, look) } }
        case "p" where (attributes["class"] ?? "").lowercased().contains("msotitle"):
            within(.heading(1)) { $0.lookless(look, children) }
        default:
            if Self.blocks.contains(name) || name.contains(":") && name.hasSuffix(":p") { close(); all(look); close() } else { all(look) }
        }
    }

    private mutating func within(_ new: PastedText.Kind, _ body: (inout PageReader) -> Void) {
        close()
        let before = kind
        kind = new; body(&self)
        if !runs.isEmpty { blocks.append(.init(new, quotes: quotes, runs)); runs = [] }
        kind = before
    }

    private mutating func lookless(_ look: Look, _ children: [PastedText.Node]) {
        var look = look
        look.isBold = false
        for child in children { read(child, look) }
    }

    private mutating func add(_ words: String, _ look: Look) {
        if kind == .code { runs.append(.init(words.replacing("\r\n", with: "\n"))); return }
        // A page may be broken anywhere; only one space counts.
        var new = "", last = runs.last?.words.last
        for one in words {
            if one.isWhitespace, one != "\u{A0}" { if last?.isWhitespace != true, last != nil || !new.isEmpty { new.append(" ") }; last = " " } else {
                new.append(one == "\u{A0}" && last?.isWhitespace == true ? " " : one); last = one
            }
        }
        guard !new.isEmpty else { return }
        runs.append(.init(new, isBold: look.isBold, isItalic: look.isItalic, isCode: look.isCode, link: look.link))
    }

    private static func value(_ name: String, in style: String) -> String? {
        for part in style.split(separator: ";") where part.hasPrefix(name + ":") { return String(part.dropFirst(name.count + 1)) }
        return nil
    }

    private static func number(after word: String, in style: String) -> Int? {
        style.range(of: word).flatMap { Int(style[$0.upperBound...].prefix { $0.isNumber }) }
    }

    /// The sign Word put before an item.
    private static func ignored(_ nodes: [PastedText.Node], inside: Bool = false) -> String {
        nodes.map { node in
            switch node {
            case .words(let words): inside ? words : ""
            case .element(_, let attributes, let children):
                ignored(children, inside: inside || (attributes["style"] ?? "").lowercased().filter { $0 != " " }.contains("mso-list:ignore"))
            }
        }.joined()
    }
}

// MARK: As a quotation

extension TextMoves {
    /// Puts words from elsewhere here as a quotation, in paragraphs of its own.
    public func quote(_ words: String) -> TextMove? {
        let lines = words.replacing("\r\n", with: "\n").replacing("\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.contains(where: { !$0.isEmpty }), !self.lines[index(at: selection.lowerBound)].isCode else { return nil }
        let end = String(decoding: ending, as: UTF16.self), quoted = lines.map { $0.allSatisfy(\.isWhitespace) ? ">" : "> " + $0 }.joined(separator: end)
        let first = self.lines[index(at: selection.lowerBound)], last = self.lines[index(at: selection.upperBound)]
        let before = selection.lowerBound > first.start ? end + end : "", after = selection.upperBound < last.end ? end + end : ""
        let place = selection.lowerBound + (before + quoted).utf16.count
        return TextMove(range: selection, replacement: before + quoted + after, selection: place..<place, name: "Paste as Quotation", cause: .writing)
    }
}

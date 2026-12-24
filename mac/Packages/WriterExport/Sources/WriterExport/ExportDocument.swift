import cmark_gfm
import cmark_gfm_extensions
import Foundation
import WriterFoundation

/// The meaning of a text, read once and shared by the preview, PDF and Word files.
/// Reading never changes the source, runs HTML or fetches anything.
public struct ExportDocument: Equatable, Sendable {
    public struct Style: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let strong = Style(rawValue: 1), emphasis = Style(rawValue: 2)
        public static let strikethrough = Style(rawValue: 4), code = Style(rawValue: 8)
    }

    /// A stretch of text with one appearance. Footnote marks and images are runs too.
    public struct Run: Equatable, Sendable {
        public enum Content: Equatable, Sendable {
            case text(String), lineBreak
            /// The number of an entry in `footnotes`, counted from 1.
            case footnote(Int)
            case image(Image)
        }
        public var content: Content
        public var style: Style = []
        public var link: URL?
    }

    public struct Image: Equatable, Sendable {
        /// The path as written, percent-decoded, or the web address.
        public var path: String
        public var alternativeText: String
        public var caption: String
        public var isRemote: Bool
    }

    public enum Alignment: Equatable, Sendable { case natural, left, center, right }
    public struct ListItem: Equatable, Sendable {
        /// Nil for ordinary items, otherwise whether the task is done.
        public var isChecked: Bool?
        public var blocks: [Block]
    }
    public struct Table: Equatable, Sendable {
        public var alignments: [Alignment]
        public var header: [[Run]]
        public var rows: [[[Run]]]
    }

    public indirect enum Block: Equatable, Sendable {
        case heading(Int, [Run])
        case paragraph([Run])
        case quote([Block])
        case code(String)
        case list(start: Int?, items: [ListItem])
        case table(Table)
        case image(Image)
        case rule
    }

    public var blocks: [Block] = []
    public var footnotes: [[Block]] = []
    /// Things the reader of the export will not see as the author wrote them.
    public var warnings: [String] = []

    public init(source: SourceSnapshot) { self.init(markdown: source.string) }

    public init(markdown: String) {
        guard let root = CommonMark.parse(markdown, isExport: true) else { return }
        defer { cmark_node_free(root) }
        var reader = Reader()
        for node in Reader.children(root) {
            if cmark_node_get_type(node) == CMARK_NODE_FOOTNOTE_DEFINITION {
                footnotes.append(reader.blocks(in: node))
            } else if let block = reader.block(node) { blocks.append(block) }
        }
        let defined = markdown.split(whereSeparator: \.isNewline).count { $0.wholeMatch(of: /\ {0,3}\[\^[^\]\s]+\]:.*/) != nil }
        if defined > footnotes.count { reader.warn("Some footnotes are never referred to in the text, so they aren’t printed.") }
        warnings = reader.warnings
    }

    /// The first heading, or nothing. Used to suggest a title; the heading stays in the text.
    public var firstHeading: String? {
        for case .heading(_, let runs) in blocks { return Self.plainText(runs) }
        return nil
    }

    public static func plainText(_ runs: [Run]) -> String {
        runs.map { run in
            switch run.content {
            case .text(let text): text
            case .lineBreak: "\n"
            case .footnote: ""
            case .image(let image): image.alternativeText
            }
        }.joined()
    }

    /// Links that may be clickable in an export. Everything else stays as text.
    static func safeLink(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "https", "http": return url.host?.isEmpty == false ? url : nil
        case "mailto", "nostr": return url
        default: return nil
        }
    }

    private struct Reader {
        typealias Node = UnsafeMutablePointer<cmark_node>
        var warnings: [String] = []

        mutating func warn(_ text: String) { if !warnings.contains(text) { warnings.append(text) } }

        static func children(_ node: Node) -> [Node] {
            var result: [Node] = [], next = cmark_node_first_child(node)
            while let child = next { result.append(child); next = cmark_node_next(child) }
            return result
        }
        private static func string(_ pointer: UnsafePointer<CChar>?) -> String {
            guard let pointer else { return "" }
            let text = String(cString: pointer)
            guard text.unicodeScalars.contains(CommonMark.separator) else { return text }
            return String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 != CommonMark.separator }))
        }
        private static func typeName(_ node: Node) -> String { string(cmark_node_get_type_string(node)) }

        /// Deeper than this nobody indents and no page has room. What lies below
        /// keeps its words and stands at this level.
        private static let deepest = 32
        private var depth = 0

        mutating func blocks(in node: Node) -> [Block] {
            depth += 1
            defer { depth -= 1 }
            var result: [Block] = []
            guard depth > Self.deepest else {
                for child in Self.children(node) { if let block = block(child) { result.append(block) } }
                return result
            }
            for leaf in Self.leaves(node, isLeaf: { !Self.holdsBlocks($0) }) { if let block = block(leaf) { result.append(block) } }
            return result
        }

        private static func holdsBlocks(_ node: Node) -> Bool {
            [CMARK_NODE_BLOCK_QUOTE, CMARK_NODE_LIST, CMARK_NODE_ITEM].contains(cmark_node_get_type(node)) || typeName(node) == "tasklist"
        }
        /// In the order of the text, without going down level by level.
        private static func leaves(_ node: Node, isLeaf: (Node) -> Bool) -> [Node] {
            var pending = Array(children(node).reversed()), result: [Node] = []
            while let one = pending.popLast() { if isLeaf(one) { result.append(one) } else { pending += children(one).reversed() } }
            return result
        }

        mutating func block(_ node: Node) -> Block? {
            switch cmark_node_get_type(node) {
            case CMARK_NODE_HEADING: return .heading(Int(cmark_node_get_heading_level(node)), runs(in: node))
            case CMARK_NODE_PARAGRAPH:
                let runs = runs(in: node)
                // An image alone in its paragraph is a figure.
                let visible = runs.filter { if case .text(let text) = $0.content { !text.allSatisfy(\.isWhitespace) } else { true } }
                if visible.count == 1, case .image(let image) = visible[0].content { return .image(image) }
                return .paragraph(runs)
            case CMARK_NODE_BLOCK_QUOTE: return .quote(blocks(in: node))
            case CMARK_NODE_CODE_BLOCK:
                var code = Self.string(cmark_node_get_literal(node))
                if code.hasSuffix("\n") { code.removeLast() }
                return .code(code)
            case CMARK_NODE_THEMATIC_BREAK: return .rule
            case CMARK_NODE_HTML_BLOCK:
                warn("HTML in the text is printed as it was written.")
                var html = Self.string(cmark_node_get_literal(node))
                if html.hasSuffix("\n") { html.removeLast() }
                return .code(html)
            case CMARK_NODE_LIST:
                let ordered = cmark_node_get_list_type(node) == CMARK_ORDERED_LIST
                var items: [ListItem] = []
                for item in Self.children(node) {
                    let checked: Bool? = Self.typeName(item) == "tasklist" ? cmark_gfm_extensions_get_tasklist_item_checked(item) : nil
                    items.append(ListItem(isChecked: checked, blocks: blocks(in: item)))
                }
                return .list(start: ordered ? Int(cmark_node_get_list_start(node)) : nil, items: items)
            default:
                if Self.typeName(node) == "table" { return table(node) }
                // Nothing the author wrote may vanish because it isn't known here.
                let text = Self.string(cmark_node_get_literal(node))
                guard !text.isEmpty else { return nil }
                warn("Some Markdown isn’t supported and is printed as plain text.")
                return .paragraph([Run(content: .text(text))])
            }
        }

        private mutating func table(_ node: Node) -> Block {
            let columns = Int(cmark_gfm_extensions_get_table_columns(node))
            var table = Table(alignments: Array(repeating: .natural, count: columns), header: [], rows: [])
            if let alignments = cmark_gfm_extensions_get_table_alignments(node) {
                for column in 0..<columns {
                    switch alignments[column] {
                    case UInt8(ascii: "l"): table.alignments[column] = .left
                    case UInt8(ascii: "c"): table.alignments[column] = .center
                    case UInt8(ascii: "r"): table.alignments[column] = .right
                    default: break
                    }
                }
            }
            for row in Self.children(node) {
                var cells: [[Run]] = []
                for cell in Self.children(row) { cells.append(runs(in: cell)) }
                if cmark_gfm_extensions_get_table_row_is_header(row) != 0 { table.header = cells } else { table.rows.append(cells) }
            }
            return .table(table)
        }

        mutating func runs(in node: Node) -> [Run] {
            var result: [Run] = []
            for child in Self.children(node) { append(child, style: [], link: nil, to: &result) }
            return result
        }

        private mutating func append(_ node: Node, style: Style, link: URL?, to runs: inout [Run]) {
            func add(_ text: String, _ style: Style) {
                guard !text.isEmpty else { return }
                if let last = runs.last, last.style == style, last.link == link, case .text(let before) = last.content {
                    runs[runs.count - 1].content = .text(before + text)
                } else { runs.append(Run(content: .text(text), style: style, link: link)) }
            }
            var style = style, link = link
            switch cmark_node_get_type(node) {
            case CMARK_NODE_TEXT: add(Self.string(cmark_node_get_literal(node)), style); return
            case CMARK_NODE_SOFTBREAK: add(" ", style); return
            case CMARK_NODE_LINEBREAK: runs.append(Run(content: .lineBreak, style: style, link: link)); return
            case CMARK_NODE_CODE: add(Self.string(cmark_node_get_literal(node)), style.union(.code)); return
            case CMARK_NODE_HTML_INLINE:
                warn("HTML in the text is printed as it was written.")
                add(Self.string(cmark_node_get_literal(node)), style); return
            case CMARK_NODE_FOOTNOTE_REFERENCE:
                if let number = Int(Self.string(cmark_node_get_literal(node))) { runs.append(Run(content: .footnote(number), style: style)) }
                return
            case CMARK_NODE_IMAGE:
                let address = Self.string(cmark_node_get_url(node))
                var alternative: [Run] = []
                depth += 1
                for child in depth > 2 * Self.deepest ? Self.leaves(node, isLeaf: { cmark_node_first_child($0) == nil }) : Self.children(node) { append(child, style: [], link: nil, to: &alternative) }
                depth -= 1
                let isRemote = URLComponents(string: address)?.scheme != nil || address.hasPrefix("//")
                if isRemote { warn("Images on the web aren’t downloaded. Their description is printed instead.") }
                runs.append(Run(content: .image(Image(path: isRemote ? address : address.removingPercentEncoding ?? address,
                    alternativeText: ExportDocument.plainText(alternative), caption: Self.string(cmark_node_get_title(node)), isRemote: isRemote)), style: style, link: link))
                return
            case CMARK_NODE_STRONG: style.insert(.strong)
            case CMARK_NODE_EMPH: style.insert(.emphasis)
            case CMARK_NODE_LINK:
                let address = Self.string(cmark_node_get_url(node))
                link = ExportDocument.safeLink(address)
                if link == nil { warn("Links that aren’t web or mail addresses are printed as plain text.") }
            default:
                if Self.typeName(node) == "strikethrough" { style.insert(.strikethrough) }
                else if cmark_node_first_child(node) == nil { add(Self.string(cmark_node_get_literal(node)), style); return }
            }
            depth += 1
            defer { depth -= 1 }
            let inside = depth > 2 * Self.deepest ? Self.leaves(node, isLeaf: { cmark_node_first_child($0) == nil }) : Self.children(node)
            for child in inside { append(child, style: style, link: link, to: &runs) }
        }
    }
}

/// The parser, asked the same way everywhere.
enum CommonMark {
    /// cmark-gfm takes a bracket and a "^" for a footnote even when the "^" does
    /// not come straight from the text, and then reads past the end of its own
    /// memory. A character that no text uses keeps the two apart. It is taken
    /// out again wherever the parser's text is read.
    static let separator = Unicode.Scalar(0xFDD0 as UInt32)!

    /// The caller frees what it gets.
    static func parse(_ markdown: String, isExport: Bool) -> UnsafeMutablePointer<cmark_node>? {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(isExport ? CMARK_OPT_FOOTNOTES | CMARK_OPT_UNSAFE : CMARK_OPT_DEFAULT) else { return nil }
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "tasklist"] {
            if let found = cmark_find_syntax_extension(name) { cmark_parser_attach_syntax_extension(parser, found) }
        }
        var text = markdown.first == "\u{FEFF}" ? String(markdown.dropFirst()) : markdown
        if isExport {
            for opening in ["[^[", "[&", "[\\^"] where text.contains(opening) {
                text = text.replacingOccurrences(of: opening, with: "[\(separator)" + opening.dropFirst())
            }
        }
        text.withUTF8 { bytes in
            bytes.withMemoryRebound(to: CChar.self) { cmark_parser_feed(parser, $0.baseAddress, $0.count) }
        }
        return cmark_parser_finish(parser)
    }
}

/// Everything one export depends on, frozen at one moment.
public struct ExportJob: Sendable {
    public enum Template: String, CaseIterable, Codable, Sendable { case editorial, manuscript }
    public enum Paper: String, CaseIterable, Codable, Sendable {
        case a4, letter
        /// In points.
        public var size: CGSize { self == .a4 ? CGSize(width: 595.28, height: 841.89) : CGSize(width: 612, height: 792) }
        public static func standard(for locale: Locale = .current) -> Paper {
            ["US", "CA"].contains(locale.region?.identifier ?? "") ? .letter : .a4
        }
    }
    public struct Options: Codable, Hashable, Sendable {
        public var template = Template.editorial
        public var paper = Paper.standard()
        /// Printed once above the text when it isn't empty. The source never changes.
        public var title = ""
        public var author = ""
        public var showsTitle = false
        public var showsRunningHeader = true
        public init() {}
    }

    public let source: SourceSnapshot
    public let document: ExportDocument
    public var options: Options
    /// Bytes of images the author's document owns, by the path in the text.
    public let images: [String: Data]

    public init(source: SourceSnapshot, options: Options, images: [String: Data] = [:]) {
        self.source = source; self.options = options; self.images = images
        document = ExportDocument(source: source)
    }
}

import AppKit
import WriterFoundation

/// Reads what another app copied and keeps the paragraphs, headings, bold,
/// italic, links, lists and quotations. Nothing is ever loaded from anywhere.
@MainActor
enum PageReading {
    static let limit = 2 * 1024 * 1024

    /// Nil if the plain words say the same, or if anything goes wrong.
    static func markdown(from board: NSPasteboard) -> String? {
        if let page = board.data(forType: .html), page.count <= limit, let text = read(page), text.hasForm { return text.markdown }
        if let rich = board.data(forType: .rtf), rich.count <= limit, let text = readRich(rich), text.hasForm { return text.markdown }
        return nil
    }

    // MARK: HTML

    static func read(_ page: Data) -> PastedText? {
        // Without a word about it, a page counts as Latin 1 and every ü is lost.
        guard let words = String(data: page, encoding: .utf8) ?? String(data: page, encoding: .utf16) else { return nil }
        let options: XMLNode.Options = [.documentTidyHTML, .nodeLoadExternalEntitiesNever]
        guard let document = try? XMLDocument(xmlString: words, options: options), let root = document.rootElement() else { return nil }
        return PastedText(page: node(root, depth: 0))
    }

    private static func node(_ element: XMLElement, depth: Int) -> PastedText.Node {
        guard depth < 400 else { return .words("") }
        var attributes: [String: String] = [:]
        for one in element.attributes ?? [] { if let name = one.name { attributes[name.lowercased()] = one.stringValue ?? "" } }
        let children: [PastedText.Node] = (element.children ?? []).compactMap { child in
            if let child = child as? XMLElement { return node(child, depth: depth + 1) }
            return child.kind == .text ? .words(child.stringValue ?? "") : nil
        }
        return .element(element.name ?? "", attributes, children)
    }

    // MARK: RTF

    static func readRich(_ data: Data) -> PastedText? {
        guard let text = NSAttributedString(rtf: data, documentAttributes: nil) else { return nil }
        let letters = text.string as NSString
        var blocks: [PastedText.Block] = [], numbers: [Int: Int] = [:], at = 0
        while at < letters.length {
            let whole = letters.paragraphRange(for: NSRange(location: at, length: 0))
            at = NSMaxRange(whole)
            let style = text.attribute(.paragraphStyle, at: whole.location, effectiveRange: nil) as? NSParagraphStyle
            var range = whole, kind = PastedText.Kind.words
            // A table is left, as it is from a page.
            if style?.textBlocks.contains(where: { $0 is NSTextTableBlock }) == true { continue }
            if let lists = style?.textLists, let list = lists.last {
                let line = letters.substring(with: whole), level = lists.count - 1
                // The sign stands in the text, between two tabs.
                var sign = ""
                if line.hasPrefix("\t"), let end = line.dropFirst().firstIndex(of: "\t") {
                    sign = String(line[line.index(after: line.startIndex)..<end])
                    let cut = line[...end].utf16.count
                    range = NSRange(location: whole.location + cut, length: whole.length - cut)
                }
                let isNumbered = list.isOrdered || sign.contains(where: \.isNumber)
                numbers = numbers.filter { $0.key <= level }
                numbers[level] = Int(sign.prefix { $0.isNumber }) ?? (numbers[level] ?? list.startingItemNumber - 1) + 1
                kind = .item(isNumbered ? numbers[level] : nil, level: level)
            } else {
                numbers = [:]
                if let level = style?.headerLevel, level > 0 { kind = .heading(level) }
            }
            var runs: [PastedText.Run] = []
            text.enumerateAttributes(in: range) { look, part, _ in
                let words = letters.substring(with: part).replacing("\u{2028}", with: "\n").filter { $0 != "\u{FFFC}" }.trimmingCharacters(in: .init(charactersIn: "\r\u{2029}"))
                let traits = (look[.font] as? NSFont)?.fontDescriptor.symbolicTraits ?? []
                let link = (look[.link] as? URL)?.absoluteString ?? look[.link] as? String
                let line = NSMaxRange(part) == NSMaxRange(whole) && words.hasSuffix("\n") ? String(words.dropLast()) : words
                runs.append(.init(line, isBold: traits.contains(.bold), isItalic: traits.contains(.italic), link: PastedText.link(link)))
            }
            blocks.append(.init(kind, runs))
        }
        return PastedText(blocks)
    }
}

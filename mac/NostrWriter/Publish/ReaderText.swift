import AppKit
import WriterExport
import WriterFoundation

/// The article as letters on a page, set from the same words that go out.
@MainActor
struct ReaderText {
    /// Names for the people an article mentions, by key.
    var names: [String: String] = [:]
    /// Pictures of this Mac, by the address or the mark that stands in the article.
    var pictures: [String: NSImage] = [:]
    var width: CGFloat = 640

    func set(_ markdown: String) -> NSAttributedString {
        let document = ExportDocument(markdown: markdown), out = NSMutableAttributedString()
        for block in document.blocks { put(block, into: out, .init()) }
        if !document.footnotes.isEmpty {
            rule(into: out)
            for (number, blocks) in document.footnotes.enumerated() {
                for (place, block) in blocks.enumerated() { put(block, into: out, .init(depth: 1, mark: place == 0 ? "\(number + 1)." : nil, isSmall: true)) }
            }
        }
        // The last paragraph needs no line after it.
        if out.string.hasSuffix("\n") { out.deleteCharacters(in: NSRange(location: out.length - 1, length: 1)) }
        return out
    }

    private struct Around {
        var depth = 0, mark: String?, blocks: [NSTextBlock] = [], isSmall = false
        var inside: CGFloat { CGFloat(depth) * 28 }
    }

    private static func style(_ line: CGFloat, before: CGFloat = 0, after: CGFloat = 22, _ around: Around) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = line; style.maximumLineHeight = line
        style.paragraphSpacingBefore = before; style.paragraphSpacing = after
        style.headIndent = around.inside; style.firstLineHeadIndent = around.mark == nil ? around.inside : max(0, around.inside - 28)
        style.tabStops = [NSTextTab(textAlignment: .left, location: around.inside)]
        style.textBlocks = around.blocks
        return style
    }

    /// Extra room goes half above and half below the letters, as on a web page.
    static func attributes(_ font: NSFont, line: CGFloat, colour: NSColor = WriterColor.ink, style: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: colour, .paragraphStyle: style, .baselineOffset: max(0, (line - (font.ascender - font.descender)) / 2)]
    }

    private func put(_ block: ExportDocument.Block, into out: NSMutableAttributedString, _ around: Around) {
        let size: CGFloat = around.isSmall ? 17 : 21, line: CGFloat = around.isSmall ? 27 : 33
        switch block {
        case .heading(let level, let runs):
            let isSecond = level <= 2, size: CGFloat = isSecond ? 27 : 21, line: CGFloat = isSecond ? 36 : 33
            append(runs, size: size, weight: 600, line: line, style: Self.style(line, before: 10, after: 10, around), mark: around.mark, into: out)
        case .paragraph(let runs):
            append(runs, size: size, line: line, style: Self.style(line, after: around.isSmall ? 10 : 22, around), mark: around.mark, into: out)
        case .quote(let blocks):
            let bar = NSTextBlock()
            bar.setBorderColor(WriterColor.line, for: .minX)
            bar.setWidth(2, type: .absoluteValueType, for: .border, edge: .minX)
            bar.setWidth(22, type: .absoluteValueType, for: .padding, edge: .minX)
            var inside = around
            inside.blocks.append(bar)
            for (place, one) in blocks.enumerated() { if place > 0 { inside.mark = nil }; put(one, into: out, inside) }
        case .code(let code):
            let box = NSTextBlock()
            box.backgroundColor = WriterColor.raise
            box.setWidth(18, type: .absoluteValueType, for: .padding)
            box.setWidth(22, type: .absoluteValueType, for: .margin, edge: .maxY)
            var inside = around
            inside.blocks.append(box); inside.mark = nil
            let text = code.hasSuffix("\n") ? String(code.dropLast()) : code
            out.append(NSAttributedString(string: text + "\n", attributes: Self.attributes(Self.code(17), line: 28, style: Self.style(28, after: 0, inside))))
        case .list(let start, let items):
            for (place, item) in items.enumerated() {
                let sign = item.isChecked.map { $0 ? "☑︎" : "☐" } ?? start.map { "\($0 + place)." } ?? "•"
                var inside = around
                inside.depth += 1
                if item.blocks.isEmpty { put(.paragraph([]), into: out, with(sign, inside)) }
                for (number, one) in item.blocks.enumerated() {
                    let from = out.length
                    put(one, into: out, number == 0 ? with(sign, inside) : inside)
                    // The lines of a list stand closer than paragraphs do.
                    if case .paragraph = one { tighten(out, from, isLast: place == items.count - 1 && number == item.blocks.count - 1 && around.depth == 0) }
                }
            }
        case .table(let table): put(table, into: out, around)
        case .image(let image):
            picture(image, into: out, around)
            let said = image.caption.isEmpty ? image.alternativeText : image.caption
            if !said.isEmpty, pictures[image.path] != nil {
                out.append(NSAttributedString(string: said + "\n", attributes: Self.attributes(.systemFont(ofSize: 14), line: 20, colour: WriterColor.quiet, style: Self.style(20, around))))
            }
        case .rule: rule(into: out)
        }
    }

    private func with(_ mark: String, _ around: Around) -> Around { var around = around; around.mark = mark; return around }

    private func tighten(_ out: NSMutableAttributedString, _ from: Int, isLast: Bool) {
        guard !isLast, from < out.length, let style = (out.attribute(.paragraphStyle, at: from, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
        style.paragraphSpacing = 8
        out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: from, length: out.length - from))
    }

    private func rule(into out: NSMutableAttributedString) {
        let around = Around(), style = Self.style(33, around)
        style.alignment = .center
        out.append(NSAttributedString(string: "⁂\n", attributes: Self.attributes(WriterFace.reader(21), line: 33, colour: WriterColor.quiet, style: style)))
    }

    private static func code(_ size: CGFloat) -> NSFont { WriterFace.recursive.font(.init(size: size, isCode: true)) }

    private func put(_ table: ExportDocument.Table, into out: NSMutableAttributedString, _ around: Around) {
        let grid = NSTextTable()
        grid.numberOfColumns = max(1, table.header.count); grid.collapsesBorders = true; grid.hidesEmptyCells = false
        for (row, cells) in ([table.header] + table.rows).enumerated() {
            for column in 0..<grid.numberOfColumns {
                let box = NSTextTableBlock(table: grid, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                box.setBorderColor(WriterColor.line)
                box.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                box.setWidth(7, type: .absoluteValueType, for: .padding, edge: .minY); box.setWidth(7, type: .absoluteValueType, for: .padding, edge: .maxY)
                box.setWidth(14, type: .absoluteValueType, for: .padding, edge: .maxX)
                let style = Self.style(26, after: 0, Around(blocks: around.blocks + [box]))
                let alignment = table.alignments.indices.contains(column) ? table.alignments[column] : .natural
                style.alignment = switch alignment { case .natural: .natural; case .left: .left; case .center: .center; case .right: .right }
                append(cells.indices.contains(column) ? cells[column] : [], size: 17, weight: row == 0 ? 600 : 400, line: 26, style: style, mark: nil, into: out)
            }
        }
        // Air below the last row.
        out.append(NSAttributedString(string: "\n", attributes: Self.attributes(WriterFace.reader(8), line: 22, style: Self.style(22, after: 0, around))))
    }

    private func picture(_ image: ExportDocument.Image, into out: NSMutableAttributedString, _ around: Around) {
        let room = width - around.inside
        if let found = pictures[image.path], found.size.width > 0 {
            let piece = NSTextAttachment()
            piece.image = found
            piece.bounds = NSRect(x: 0, y: 0, width: room, height: (room * found.size.height / found.size.width).rounded())
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = image.alternativeText.isEmpty && image.caption.isEmpty ? 22 : 10
            style.textBlocks = around.blocks; style.firstLineHeadIndent = around.inside
            let line = NSMutableAttributedString(attachment: piece)
            line.append(NSAttributedString(string: "\n"))
            line.addAttributes([.paragraphStyle: style, .font: WriterFace.reader(21)], range: NSRange(location: 0, length: line.length))
            out.append(line)
        } else {
            // Nothing is fetched from strangers while one reads.
            let place = URL(string: image.path)?.host() ?? "a file that isn’t here"
            let words = image.alternativeText.isEmpty ? "A picture from \(place)" : "\(image.alternativeText) (a picture from \(place))"
            out.append(NSAttributedString(string: words + "\n", attributes: Self.attributes(.systemFont(ofSize: 14), line: 20, colour: WriterColor.quiet, style: Self.style(20, around))))
        }
    }

    private func append(_ runs: [ExportDocument.Run], size: CGFloat, weight: CGFloat = 400, line: CGFloat, style: NSParagraphStyle, mark: String?, into out: NSMutableAttributedString) {
        let plain = Self.attributes(WriterFace.reader(size, weight: weight), line: line, style: style)
        if let mark { out.append(NSAttributedString(string: mark + "\t", attributes: plain)) }
        for run in runs {
            var look = plain
            if run.style.contains(.code) { look[.font] = Self.code(size * 0.86) }
            else if run.style.contains(.strong) || run.style.contains(.emphasis) { look[.font] = WriterFace.reader(size, weight: run.style.contains(.strong) ? max(weight, 680) : weight, isItalic: run.style.contains(.emphasis)) }
            if run.style.contains(.strikethrough) { look[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { look[.link] = link; look[.foregroundColor] = WriterColor.link }
            switch run.content {
            case .text(let text): out.append(Self.named(text, look, names))
            case .lineBreak: out.append(NSAttributedString(string: "\u{2028}", attributes: look))
            case .footnote(let number):
                look[.font] = WriterFace.reader((size * 0.62).rounded(), weight: 500); look[.foregroundColor] = WriterColor.quiet
                look[.baselineOffset] = ((look[.baselineOffset] as? CGFloat) ?? 0) + size * 0.34
                out.append(NSAttributedString(string: "\(number)", attributes: look))
            case .image(let image):
                if let found = pictures[image.path], found.size.width > 0 {
                    let piece = NSTextAttachment(), wide = min(width, found.size.width)
                    piece.image = found; piece.bounds = NSRect(x: 0, y: 0, width: wide, height: wide * found.size.height / found.size.width)
                    let one = NSMutableAttributedString(attachment: piece)
                    one.addAttributes([.paragraphStyle: { let free = style.mutableCopy() as! NSMutableParagraphStyle; free.maximumLineHeight = 0; return free }()], range: NSRange(location: 0, length: one.length))
                    out.append(one)
                } else { out.append(NSAttributedString(string: image.alternativeText, attributes: look)) }
            }
        }
        out.append(NSAttributedString(string: "\n", attributes: plain))
    }

    private static let mention = try! NSRegularExpression(pattern: "nostr:((?:npub|nprofile|note|nevent|naddr)1[a-z0-9]+)")

    /// Addresses of people and posts read as names, the way other apps show them.
    static func named(_ text: String, _ look: [NSAttributedString.Key: Any], _ names: [String: String]) -> NSAttributedString {
        let whole = text as NSString, out = NSMutableAttributedString()
        var from = 0
        for found in mention.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            out.append(NSAttributedString(string: whole.substring(with: NSRange(location: from, length: found.range.location - from)), attributes: look))
            let code = whole.substring(with: found.range(at: 1))
            var link = look
            link[.foregroundColor] = WriterColor.link
            link[.link] = URL(string: "nostr:" + code)
            out.append(NSAttributedString(string: names[code] ?? "\(code.prefix(10))…\(code.suffix(4))", attributes: link))
            from = NSMaxRange(found.range)
        }
        out.append(NSAttributedString(string: whole.substring(from: from), attributes: look))
        return out
    }
}

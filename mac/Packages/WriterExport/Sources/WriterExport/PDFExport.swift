#if canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Typesets the document into pages. Preview, print and export all use these
/// exact bytes, so what the author checks is what the reader gets.
public enum PDFExport {
    public struct Result: Sendable {
        public let data: Data
        public let pageCount: Int
        public let warnings: [String]
    }

    /// Checks for cancellation while it works; safe to call off the main actor.
    public static func render(_ job: ExportJob) throws -> Result {
        var composer = Composer(job: job)
        let pieces = try composer.pieces(job.document.blocks)
        let notes = try composer.notes()
        let pages = try Paginator(height: composer.metrics.textHeight, pieces: pieces, notes: notes, continued: composer.continuedLabel()).pages()
        let data = try Painter(job: job, metrics: composer.metrics).paint(pages)
        var warnings = job.document.warnings + composer.warnings
        if let missing = composer.metrics.faces.missing { warnings.append("The typeface \(missing) couldn’t be opened, so another one is used.") }
        return Result(data: data, pageCount: pages.count, warnings: warnings)
    }
}

// MARK: - Measures

/// The faces of the printed page, each built once. A page needs them thousands of times.
private final class Faces {
    enum Kind: Hashable { case text(Double), code }
    private struct Key: Hashable { let kind: Kind, size: Double, isBold: Bool, isItalic: Bool }
    private let isEditorial: Bool
    private var made: [Key: CTFont] = [:]
    /// The name of a face whose file isn't there.
    private(set) var missing: String?

    init(isEditorial: Bool) { self.isEditorial = isEditorial; _ = font(.text(400), 11.5) }

    func font(_ kind: Kind, _ size: Double, isBold: Bool = false, isItalic: Bool = false) -> CTFont {
        let key = Key(kind: kind, size: size, isBold: isBold, isItalic: isItalic)
        if let known = made[key] { return known }
        let font = make(key)
        made[key] = font
        return font
    }

    private func make(_ key: Key) -> CTFont {
        let size = key.size
        guard isEditorial else {
            let cut = key.isBold ? (key.isItalic ? "BoldItalic" : "Bold") : key.isItalic ? "Italic" : "Regular"
            return Self.named("CourierPrime-\(cut)", size) ?? replaced("Courier Prime", by: "Courier New", key)
        }
        switch key.kind {
        case .text(let weight):
            return Self.variable(key.isItalic ? "Newsreader16pt-Italic" : "Newsreader16pt-Regular", size,
                                 ["wght": key.isBold ? max(weight, 650) : weight, "opsz": min(72, max(6, size))]) ?? replaced("Newsreader", by: "Georgia", key)
        case .code:
            return Self.variable("Recursive-SansLinearLight", size, ["MONO": 1, "CASL": 0, "wght": key.isBold ? 680 : 400, "slnt": key.isItalic ? -15 : 0, "CRSV": key.isItalic ? 1 : 0.5])
                ?? replaced("Recursive", by: "Menlo", key)
        }
    }

    private func replaced(_ name: String, by other: String, _ key: Key) -> CTFont {
        if missing == nil { missing = name }
        var traits: CTFontSymbolicTraits = key.isItalic ? [.traitItalic] : []
        if key.isBold { traits.insert(.traitBold) }
        if case .text(let weight) = key.kind, weight >= 600 { traits.insert(.traitBold) }
        let font = CTFontCreateWithName(other as CFString, key.size, nil)
        return traits.isEmpty ? font : CTFontCreateCopyWithSymbolicTraits(font, 0, nil, traits, traits) ?? font
    }

    /// Nothing if the system would hand out another face in its place.
    private static func named(_ name: String, _ size: Double) -> CTFont? {
        let font = CTFontCreateWithName(name as CFString, size, nil)
        return CTFontCopyPostScriptName(font) as String == name ? font : nil
    }

    private static func variable(_ name: String, _ size: Double, _ axes: [String: Double]) -> CTFont? {
        guard named(name, size) != nil else { return nil }
        let variation = Dictionary(uniqueKeysWithValues: axes.map { axis, value in (NSNumber(value: axis.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }), NSNumber(value: value)) })
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: name, kCTFontVariationAttribute: variation] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }
}

/// Editorial is a page to read: a column of 65 letters in the readers' face. A manuscript
/// is a page to work on: typewriter letters and room between the lines for a pencil.
private struct Metrics {
    let isEditorial: Bool
    let faces: Faces
    let page: CGSize
    /// Beside the text, and above and below it.
    let side: Double, edge: Double
    let bodySize: Double
    let lineHeight: Double
    let paragraphSpace: Double
    /// How far the first line of a paragraph stands in.
    let firstLine: Double
    let ink = CGColor(red: 0x1E / 255, green: 0x1A / 255, blue: 0x29 / 255, alpha: 1)
    let soft = CGColor(red: 0x5F / 255, green: 0x59 / 255, blue: 0x6B / 255, alpha: 1)
    let line = CGColor(red: 0xD3 / 255, green: 0xCD / 255, blue: 0xDD / 255, alpha: 1)
    let codeBackground = CGColor(red: 0xF6 / 255, green: 0xF4 / 255, blue: 0xF9 / 255, alpha: 1)

    init(_ options: ExportJob.Options) {
        isEditorial = options.template == .editorial
        faces = Faces(isEditorial: isEditorial)
        page = options.paper.size
        side = isEditorial ? (options.paper.size.width - 360) / 2 : 72
        edge = isEditorial ? 92 : 72
        bodySize = isEditorial ? 11.5 : 12
        lineHeight = isEditorial ? 17 : 24
        paragraphSpace = isEditorial ? 8.5 : 0
        firstLine = isEditorial ? 0 : 36
    }

    var textWidth: Double { page.width - 2 * side }
    var textHeight: Double { page.height - 2 * edge }
    let step = 20.0

    var body: Look { Look(face: .text(400), color: ink, lineHeight: lineHeight, size: bodySize) }
    var title: Look { isEditorial ? Look(face: .text(480), color: ink, lineHeight: 33, size: 30) : Look(isBold: true, color: ink, lineHeight: 24, size: 12) }
    var author: Look { isEditorial ? Look(isItalic: true, color: soft, lineHeight: 17, size: 12) : body }
    var note: Look { isEditorial ? Look(color: ink, lineHeight: 13.5, size: 9.5) : Look(color: ink, lineHeight: 14, size: 10) }
    var caption: Look { Look(isItalic: true, color: soft, lineHeight: 14, size: 10) }
    var code: Look { isEditorial ? Look(face: .code, color: ink, lineHeight: 15, size: 9.5) : Look(face: .code, color: ink, lineHeight: 14, size: 10) }
    func cell(isHeader: Bool) -> Look { Look(face: .text(isHeader ? 600 : 400), isBold: isHeader && !isEditorial, color: ink, lineHeight: 14, size: 10) }

    /// The first heading of a text is its title. Below the second level the size stays, so that a page never shouts.
    func heading(_ level: Int) -> (look: Look, before: Double, after: Double) {
        guard isEditorial else { return (Look(isBold: true, isItalic: level == 6, color: ink, lineHeight: 24, size: 12), 24, 0) }
        switch level {
        case ...1: return (title, 34, 16)
        case 2: return (Look(face: .text(600), color: ink, lineHeight: 22, size: 17), 18, 0)
        default: return (Look(face: .text(600), isItalic: level == 6, color: ink, lineHeight: 18, size: 13), 14, 0)
        }
    }

    func font(_ look: Look) -> CTFont { faces.font(look.face, look.size, isBold: look.isBold, isItalic: look.isItalic) }
}

/// How a piece of text is set.
private struct Look {
    var face = Faces.Kind.text(400)
    var isBold = false, isItalic = false
    var color: CGColor
    var lineHeight: Double, size: Double
    var alignment = ExportDocument.Alignment.natural
}

/// The smallest unit that never breaks across pages: a line, an image, a line of a table row.
private struct Piece {
    enum Role: Equatable { case heading(Int), paragraph, listItem, quote, code, tableRow, tableHeader, figure, caption, note, rule }
    var height: Double
    var spaceBefore = 0.0
    /// Stays on the same page as the piece after it.
    var keepsNext = false
    var notes: [Int] = []
    var role: Role
    /// Pieces of one block share a number, so assistive apps read them as one.
    var block: Int
    var outline: String?
    /// Spoken in place of a picture.
    var alternative: String?
    /// The first line of a footnote.
    var startsNote = false
    /// Repeated on top of the page when a table continues there.
    var tableHeader: [Piece] = []
    /// Draws with the top left corner of the piece at the point, y pointing up.
    var draw: (CGContext, CGPoint) -> Void
}

private final class Picture {
    let image: CGImage, size: CGSize
    init(_ image: CGImage, _ size: CGSize) { self.image = image; self.size = size }
}

private extension NSAttributedString.Key {
    static let writerLink = NSAttributedString.Key("writer.link")
    static let writerStrike = NSAttributedString.Key("writer.strike")
    static let writerNote = NSAttributedString.Key("writer.note")
    static let writerPicture = NSAttributedString.Key("writer.picture")
    static let ctFont = NSAttributedString.Key(kCTFontAttributeName as String)
    static let ctColor = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
    static let ctKern = NSAttributedString.Key(kCTKernAttributeName as String)
    static let ctBaseline = NSAttributedString.Key(kCTBaselineOffsetAttributeName as String)
    static let ctParagraph = NSAttributedString.Key(kCTParagraphStyleAttributeName as String)
    static let ctDelegate = NSAttributedString.Key(kCTRunDelegateAttributeName as String)
}

// MARK: - Turning blocks into pieces

private struct Composer {
    let job: ExportJob
    let metrics: Metrics
    private(set) var warnings: [String] = []
    private var blockNumber = 0
    private var pictures: [String: CGImage] = [:]

    private struct Place {
        /// Distance from the side where the text starts.
        var indent = 0.0
        var bars: [Double] = []
        var isQuote: Bool { !bars.isEmpty }
        var label: Label?
    }
    private struct Label { let text: String }

    init(job: ExportJob) { self.job = job; metrics = Metrics(job.options) }

    private var body: Look { metrics.body }

    mutating func pieces(_ blocks: [ExportDocument.Block]) throws -> [Piece] {
        var result: [Piece] = []
        if job.options.showsTitle, !job.options.title.isEmpty {
            blockNumber += 1
            result += text([.init(content: .text(job.options.title))], look: metrics.title, place: Place(), role: .heading(1), before: 0, keepsNext: true)
            if !job.options.author.isEmpty {
                blockNumber += 1
                result += text([.init(content: .text(job.options.author))], look: metrics.author, place: Place(), role: .paragraph, before: metrics.isEditorial ? 7 : 0, keepsNext: true)
            }
            result.append(space(metrics.isEditorial ? 30 : 24))
        }
        for block in blocks { result += try self.block(block, place: Place()) }
        return result
    }

    /// Every footnote as its own small column of lines.
    mutating func notes() throws -> [[Piece]] {
        let look = metrics.note
        return try job.document.footnotes.enumerated().map { index, blocks in
            var result: [Piece] = []
            for (position, block) in blocks.enumerated() {
                let place = Place(indent: 16, label: position == 0 ? Label(text: String(index + 1)) : nil)
                if case .paragraph(let runs) = block {
                    blockNumber += 1
                    result += text(runs, look: look, place: place, role: .note, before: position == 0 ? 3 : 2, inNote: true)
                } else { result += try self.block(block, place: place).map { var piece = $0; piece.notes = []; return piece } }
            }
            if result.isEmpty { result = text([], look: look, place: Place(indent: 16, label: Label(text: String(index + 1))), role: .note, before: 3) }
            let number = index + 1
            let first = result[0].draw
            result[0].startsNote = true
            result[0].draw = { context, point in
                context.addDestination("note-\(number)" as CFString, at: point)
                first(context, point)
            }
            return result
        }
    }

    /// Stands above the rest of a footnote that began on an earlier page.
    mutating func continuedLabel() -> Piece {
        blockNumber += 1
        return text([.init(content: .text("Footnote continued"), style: .emphasis)], look: Look(color: metrics.soft, lineHeight: 12, size: 8.5),
                    place: Place(indent: 16), role: .note, before: 2)[0]
    }

    private func space(_ height: Double) -> Piece { Piece(height: height, role: .rule, block: 0) { _, _ in } }

    private mutating func block(_ block: ExportDocument.Block, place: Place) throws -> [Piece] {
        try Task.checkCancellation()
        blockNumber += 1
        switch block {
        case .heading(let level, let runs):
            let heading = metrics.heading(level)
            var result = text(runs, look: heading.look, place: place, role: .heading(level), before: heading.before, keepsNext: true)
            result[0].outline = ExportDocument.plainText(runs)
            if heading.after > 0 { result.append(attached(heading.after)) }
            return result
        case .paragraph(let runs):
            let isPlain = place.indent == 0
            return text(runs, look: body, place: place, role: place.isQuote ? .quote : isPlain ? .paragraph : .listItem, before: metrics.paragraphSpace, firstLine: isPlain ? metrics.firstLine : 0)
        case .quote(let blocks):
            var inner = place
            inner.bars.append(place.indent + 3); inner.indent += metrics.step; inner.label = nil
            var result: [Piece] = []
            for (index, block) in blocks.enumerated() {
                var here = inner
                if index == 0 { here.label = place.label }
                result += try self.block(block, place: here)
            }
            return result
        case .list(let start, let items): return try list(start: start, items: items, place: place)
        case .code(let code): return self.code(code, place: place)
        case .table(let table): return self.table(table, place: place)
        case .image(let image): return figure(image, place: place)
        case .rule:
            let width = metrics.textWidth, color = metrics.line
            return [Piece(height: 13, spaceBefore: 9, role: .rule, block: blockNumber) { context, point in
                context.setFillColor(color); context.fill(CGRect(x: point.x, y: point.y - 7, width: width, height: 0.75))
            }]
        }
    }

    private func attached(_ height: Double) -> Piece {
        Piece(height: height, keepsNext: true, role: .rule, block: 0) { _, _ in }
    }

    private mutating func list(start: Int?, items: [ExportDocument.ListItem], place: Place) throws -> [Piece] {
        var result: [Piece] = []
        let widest = start.map { "\($0 + items.count - 1)." } ?? "•"
        let indent = max(metrics.step, Double(widest.count) * (metrics.isEditorial ? 6.5 : 7.2) + 7)
        for (index, item) in items.enumerated() {
            let mark = item.isChecked.map { $0 ? "☑" : "☐" } ?? start.map { "\($0 + index)." } ?? (place.indent.truncatingRemainder(dividingBy: 40) < 20 ? "•" : "–")
            var here = place
            here.indent += indent
            here.label = Label(text: mark)
            if item.blocks.isEmpty { result += text([], look: body, place: here, role: .listItem, before: 3) }
            for (position, block) in item.blocks.enumerated() {
                var pieces = try self.block(block, place: here)
                if position == 0, !pieces.isEmpty { pieces[0].spaceBefore = min(pieces[0].spaceBefore, index == 0 ? 5 : 3) }
                result += pieces
                here.label = nil
            }
        }
        return result
    }

    private mutating func code(_ code: String, place: Place) -> [Piece] {
        let look = metrics.code
        let x = place.indent, width = metrics.textWidth - x, background = metrics.codeBackground, bars = place.bars
        func panel(_ height: Double) -> (CGContext, CGPoint) -> Void {
            { context, point in
                context.setFillColor(background)
                // A hair of overlap hides seams between neighbouring lines.
                context.fill(CGRect(x: point.x + x, y: point.y - height - 0.2, width: width, height: height + 0.4))
            }
        }
        var inner = place
        inner.indent += 8; inner.bars = []; inner.label = nil
        var lines: [Piece] = []
        for line in code.split(separator: "\n", omittingEmptySubsequences: false) {
            let shown = line.replacingOccurrences(of: "\t", with: "    ").replacingOccurrences(of: "\r", with: "")
            lines += text([.init(content: .text(shown))], look: look, place: inner, role: .code, before: 0, isCode: true, trailing: 8)
        }
        let top = Piece(height: 6, spaceBefore: 7, keepsNext: true, role: .code, block: blockNumber, draw: { _, _ in })
        let bottom = Piece(height: 6, role: .code, block: blockNumber, draw: { _, _ in })
        // Short code stays whole; longer code never leaves a single line behind.
        for index in lines.indices where lines.count <= 12 || index == 0 || index >= lines.count - 2 { lines[index].keepsNext = true }
        var result = ([top] + lines + [bottom]).map { piece in
            var piece = piece
            let draw = piece.draw, back = panel(piece.height)
            piece.draw = { context, point in back(context, point); draw(context, point) }
            return piece
        }
        result = result.map { Self.withBars(bars, $0, color: metrics.line) }
        if let label = place.label { result[0] = withLabel(label, result[0], look: body, x: place.indent, rightToLeft: false) }
        result.append(space(4))
        return result
    }

    private mutating func figure(_ image: ExportDocument.Image, place: Place) -> [Piece] {
        let width = metrics.textWidth - place.indent
        guard let picture = picture(image, width: width, height: metrics.textHeight - 60) else {
            return text([.init(content: .text(image.placeholder), style: .emphasis)], look: body, place: place, role: .figure, before: metrics.paragraphSpace)
        }
        let x = place.indent, size = picture.size
        var result = [Piece(height: size.height, spaceBefore: 10, keepsNext: !image.caption.isEmpty, role: .figure, block: blockNumber,
                             alternative: image.alternativeText) { context, point in
            context.interpolationQuality = .high
            context.draw(picture.image, in: CGRect(x: point.x + x, y: point.y - size.height, width: size.width, height: size.height))
        }]
        if !image.caption.isEmpty {
            blockNumber += 1
            result += text([.init(content: .text(image.caption))], look: metrics.caption, place: Place(indent: place.indent), role: .caption, before: 5)
        }
        result.append(space(6))
        return result
    }

    private mutating func picture(_ image: ExportDocument.Image, width: Double, height: Double) -> Picture? {
        guard !image.isRemote else { return nil }
        guard let data = job.images[image.path], let info = ImageInfo(data) else {
            warn("An image could not be found or read. Its description is printed instead."); return nil
        }
        if pictures[image.path] == nil, let source = CGImageSourceCreateWithData(data as CFData, nil) {
            pictures[image.path] = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                // Enough for 300 dots per inch across the page.
                kCGImageSourceThumbnailMaxPixelSize: min(max(info.width, info.height), 3500),
            ] as CFDictionary)
        }
        guard let decoded = pictures[image.path] else { warn("An image could not be found or read. Its description is printed instead."); return nil }
        // The camera's orientation can swap width and height.
        let turned = (decoded.width > decoded.height) != (info.width > info.height) && info.width != info.height
        let natural = turned ? CGSize(width: Double(info.height) / 2, height: Double(info.width) / 2) : CGSize(width: Double(info.width) / 2, height: Double(info.height) / 2)
        let scale = min(1, width / natural.width, height / natural.height)
        return Picture(decoded, CGSize(width: natural.width * scale, height: natural.height * scale))
    }

    private mutating func warn(_ text: String) { if !warnings.contains(text) { warnings.append(text) } }

    private mutating func table(_ table: ExportDocument.Table, place: Place) -> [Piece] {
        let columns = max(table.alignments.count, 1), rows = [table.header] + table.rows
        let whole = metrics.textWidth - place.indent
        let weights = (0..<columns).map { column -> Double in
            let longest = rows.map { $0.indices.contains(column) ? ExportDocument.plainText($0[column]).count : 0 }.max() ?? 0
            return Double(min(max(longest, 6), 60)).squareRoot()
        }
        let total = weights.reduce(0, +), widths = weights.map { whole * $0 / total }
        let padding = min(7.0, whole / Double(columns) / 6)
        let strong = metrics.soft, thin = metrics.line, x = place.indent
        var header: [Piece] = [], result: [Piece] = []
        for (index, row) in rows.enumerated() {
            var cells: [[Piece]] = []
            var left = place.indent
            for column in 0..<columns {
                var look = metrics.cell(isHeader: index == 0)
                look.alignment = table.alignments.indices.contains(column) ? table.alignments[column] : .natural
                cells.append(text(row.indices.contains(column) ? row[column] : [], look: look, place: Place(indent: left + padding), role: index == 0 ? .tableHeader : .tableRow,
                                  before: 0, trailing: metrics.textWidth - left - widths[column] + padding))
                left += widths[column]
            }
            // Line by line across all cells, so even a huge row can continue on the next page.
            let count = max(cells.map(\.count).max() ?? 1, 1)
            var lines: [Piece] = []
            for line in 0..<count {
                let parts = cells.compactMap { $0.indices.contains(line) ? $0[line] : nil }
                let isFirst = line == 0, isLast = line == count - 1
                let content = parts.map(\.height).max() ?? 14
                let height = content + (isFirst ? 4 : 0) + (isLast ? 4 : 0)
                let isEnd = isLast && index == rows.count - 1, top = isFirst
                lines.append(Piece(height: height, keepsNext: !isLast && (count <= 8 || line == 0 || line == count - 2), notes: parts.flatMap(\.notes),
                                   role: index == 0 ? .tableHeader : .tableRow, block: blockNumber) { context, point in
                    if top {
                        context.setFillColor(index <= 1 ? strong : thin)
                        context.fill(CGRect(x: point.x + x, y: point.y - 0.4, width: whole, height: index <= 1 ? 0.8 : 0.5))
                    }
                    for part in parts { part.draw(context, CGPoint(x: point.x, y: point.y - (top ? 4 : 0))) }
                    if isEnd { context.setFillColor(strong); context.fill(CGRect(x: point.x + x, y: point.y - height, width: whole, height: 0.8)) }
                })
            }
            if index == 0 {
                lines[lines.count - 1].keepsNext = rows.count > 1
                header = lines
                lines[0].spaceBefore = 8
            } else { for line in lines.indices { lines[line].tableHeader = header } }
            result += lines
        }
        result = result.map { Self.withBars(place.bars, $0, color: metrics.line) }
        if let label = place.label { result[0] = withLabel(label, result[0], look: body, x: place.indent, rightToLeft: false) }
        result.append(space(8))
        return result
    }

    // MARK: Text

    private mutating func text(_ runs: [ExportDocument.Run], look: Look, place: Place, role: Piece.Role, before: Double, keepsNext: Bool = false,
                               isCode: Bool = false, inNote: Bool = false, trailing: Double = 0, firstLine: Double = 0) -> [Piece] {
        let isRightToLeft = !isCode && Direction.isRightToLeft(ExportDocument.plainText(runs))
        let width = max(metrics.textWidth - place.indent - trailing, 24)
        let string = attributed(runs, look: look, isRightToLeft: isRightToLeft, width: width, inNote: inNote)
        let left = isRightToLeft && trailing == 0 ? 0 : place.indent
        let font = metrics.font(look)
        let ascent = Double(CTFontGetAscent(font)), descent = Double(CTFontGetDescent(font))
        var result: [Piece] = []
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        var start = 0
        let length = string.length, characters = string.string as NSString
        repeat {
            // The first line stands in on the side where reading begins.
            let inset = start == 0 && width > 3 * firstLine ? firstLine : 0, width = width - inset
            var count = length == 0 ? 0 : CTTypesetterSuggestLineBreak(typesetter, start, width)
            if length > 0, count <= 0 { count = characters.rangeOfComposedCharacterSequence(at: start).length }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            var tallest = 0.0, notes: [Int] = []
            string.enumerateAttributes(in: NSRange(location: start, length: count)) { attributes, _, _ in
                if let picture = attributes[.writerPicture] as? Picture { tallest = max(tallest, picture.size.height) }
                if !inNote, let note = attributes[.writerNote] as? Int { notes.append(note) }
            }
            let height = max(look.lineHeight, tallest > 0 ? tallest + descent + 3 : 0)
            let baseline = tallest > 0 ? height - descent - 1 : (look.lineHeight - ascent - descent) / 2 + ascent
            let flush = switch look.alignment {
            case .natural: isRightToLeft ? 1.0 : 0
            case .left: 0.0
            case .center: 0.5
            case .right: 1.0
            }
            // A trailing space or line end must not shift aligned text.
            let shown = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
            let x = left + (isRightToLeft ? 0 : inset) + max(0, (width - shown) * flush)
            let ink = metrics.ink
            result.append(Piece(height: height, notes: notes, role: role, block: blockNumber) { context, point in
                Self.draw(line, in: context, at: CGPoint(x: point.x + x, y: point.y - baseline), size: look.size, ink: ink)
            })
            start += count
        } while start < length
        result[0].spaceBefore = before
        // No single first or last line of a paragraph on its own page.
        if result.count > 1 { result[0].keepsNext = true; result[result.count - 2].keepsNext = true }
        if keepsNext { for index in result.indices { result[index].keepsNext = true } }
        result = result.map { Self.withBars(place.bars, $0, color: metrics.line) }
        if let label = place.label { result[0] = withLabel(label, result[0], look: look, x: place.indent, rightToLeft: isRightToLeft) }
        return result
    }

    private mutating func attributed(_ runs: [ExportDocument.Run], look: Look, isRightToLeft: Bool, width: Double, inNote: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var direction = isRightToLeft ? CTWritingDirection.rightToLeft : .leftToRight
        let paragraph = withUnsafeBytes(of: &direction) { bytes in
            var setting = CTParagraphStyleSetting(spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size, value: bytes.baseAddress!)
            return CTParagraphStyleCreate(&setting, 1)
        }
        for run in runs {
            var here = look
            here.isBold = look.isBold || run.style.contains(.strong)
            // Slanted words stand upright in a slanted line.
            here.isItalic = look.isItalic != run.style.contains(.emphasis)
            if run.style.contains(.code), look.face != .code { here.face = .code; here.size = look.size * (metrics.isEditorial ? 0.86 : 1) }
            var attributes: [NSAttributedString.Key: Any] = [.ctFont: metrics.font(here), .ctColor: look.color, .ctParagraph: paragraph]
            // Large letters stand a little closer.
            if look.size >= 24 { attributes[.ctKern] = look.size * -0.012 }
            if run.style.contains(.strikethrough) { attributes[.writerStrike] = true }
            if let link = run.link { attributes[.writerLink] = link }
            switch run.content {
            case .text(let text): result.append(NSAttributedString(string: text, attributes: attributes))
            case .lineBreak: result.append(NSAttributedString(string: "\n", attributes: attributes))
            case .footnote(let number):
                attributes[.ctFont] = metrics.font(Look(color: look.color, lineHeight: 0, size: look.size * 0.68))
                attributes[.ctBaseline] = look.size * 0.36
                if number <= job.document.footnotes.count { attributes[.writerNote] = number }
                result.append(NSAttributedString(string: String(number), attributes: attributes))
            case .image(let image):
                guard let picture = picture(image, width: width, height: 200) else {
                    here.isItalic = true
                    attributes[.ctFont] = metrics.font(here)
                    result.append(NSAttributedString(string: image.placeholder, attributes: attributes)); continue
                }
                attributes[.writerPicture] = picture
                attributes[.ctDelegate] = Self.delegate(for: picture)
                result.append(NSAttributedString(string: "\u{FFFC}", attributes: attributes))
            }
        }
        return result
    }

    /// Reserves room for a picture inside a line.
    private static func delegate(for picture: Picture) -> CTRunDelegate? {
        var callbacks = CTRunDelegateCallbacks(version: kCTRunDelegateCurrentVersion, dealloc: { Unmanaged<Picture>.fromOpaque($0).release() },
            getAscent: { Unmanaged<Picture>.fromOpaque($0).takeUnretainedValue().size.height }, getDescent: { _ in 0 },
            getWidth: { Unmanaged<Picture>.fromOpaque($0).takeUnretainedValue().size.width })
        return CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(picture).toOpaque())
    }

    private static func draw(_ line: CTLine, in context: CGContext, at origin: CGPoint, size: Double, ink: CGColor) {
        context.textMatrix = .identity
        context.textPosition = origin
        CTLineDraw(line, context)
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
            guard attributes[.writerLink] != nil || attributes[.writerStrike] != nil || attributes[.writerNote] != nil || attributes[.writerPicture] != nil else { continue }
            let range = CTRunGetStringRange(run)
            // A run from right to left starts at its far end.
            let ends = [CTLineGetOffsetForStringIndex(line, range.location, nil), CTLineGetOffsetForStringIndex(line, range.location + range.length, nil)]
            let from = ends.min()!, width = CTRunGetTypographicBounds(run, CFRange(), nil, nil, nil)
            let box = CGRect(x: origin.x + from, y: origin.y - size * 0.25, width: width, height: size * 1.2)
            if let picture = attributes[.writerPicture] as? Picture {
                context.interpolationQuality = .high
                context.draw(picture.image, in: CGRect(origin: CGPoint(x: box.minX, y: origin.y), size: picture.size))
            }
            if let link = attributes[.writerLink] as? URL {
                context.setURL(link as CFURL, for: box)
                context.setFillColor(ink)
                context.fill(CGRect(x: box.minX, y: origin.y - size * 0.16, width: box.width, height: 0.5))
            }
            if attributes[.writerStrike] != nil {
                context.setFillColor(ink)
                context.fill(CGRect(x: box.minX, y: origin.y + size * 0.26, width: box.width, height: 0.7))
            }
            if let note = attributes[.writerNote] as? Int { context.setDestination("note-\(note)" as CFString, for: box.insetBy(dx: -2, dy: -3)) }
        }
    }

    private static func withBars(_ bars: [Double], _ piece: Piece, color: CGColor) -> Piece {
        guard !bars.isEmpty else { return piece }
        var piece = piece
        let draw = piece.draw, height = piece.height, above = piece.spaceBefore
        piece.draw = { context, point in
            context.setFillColor(color)
            for bar in bars { context.fill(CGRect(x: point.x + bar, y: point.y - height - 0.2, width: 1.5, height: height + min(above, 6) + 0.4)) }
            draw(context, point)
        }
        return piece
    }

    /// Puts a bullet, number or note mark into the margin beside the first line.
    private func withLabel(_ label: Label, _ piece: Piece, look: Look, x: Double, rightToLeft: Bool) -> Piece {
        var piece = piece
        let isNote = piece.role == .note
        var small = look
        if isNote { small.size *= 0.8 }
        let font = metrics.font(small), text = metrics.font(look)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: label.text, attributes: [.ctFont: font, .ctColor: metrics.soft]))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let ascent = Double(CTFontGetAscent(text)), descent = Double(CTFontGetDescent(text))
        let baseline = (look.lineHeight - ascent - descent) / 2 + ascent - (isNote ? 1.5 : 0)
        let at = rightToLeft ? metrics.textWidth - x + 7 : x - width - 7
        let draw = piece.draw
        piece.draw = { context, point in
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: point.x + at, y: point.y - baseline)
            CTLineDraw(line, context)
            draw(context, point)
        }
        return piece
    }
}

// MARK: - Filling pages

private enum PageSpace {
    /// Space that notes may take from a page that still has text to show.
    static let largestShareForNotes = 0.5
    static let separator = 12.0
}

private struct Paginator {
    struct Placed { let piece: Piece, top: Double }
    struct Page {
        var pieces: [Placed] = []
        var notes: [Placed] = []
        var used = 0.0
        var noteHeight = 0.0
    }

    let height: Double
    let pieces: [Piece]
    let notes: [[Piece]]
    let continued: Piece

    func pages() throws -> [Page] {
        var pages: [Page] = [], page = Page()
        var printed: Set<Int> = [], waiting: [Piece] = []

        func noteSpace(_ lines: [Piece]) -> Double { lines.reduce(0) { $0 + $1.height + $1.spaceBefore } }
        func addNotes(_ lines: [Piece]) {
            guard !lines.isEmpty else { return }
            if page.notes.isEmpty { page.noteHeight = PageSpace.separator }
            for line in lines {
                page.notes.append(Placed(piece: line, top: page.noteHeight + line.spaceBefore))
                page.noteHeight += line.height + line.spaceBefore
            }
        }
        /// Moves as many waiting note lines onto the page as fit into `space`.
        func continueNotes(upTo space: Double) {
            var taken: [Piece] = [], left = space - (page.notes.isEmpty ? PageSpace.separator : 0)
            let label = page.notes.isEmpty && waiting.first?.startsNote == false ? [continued] : []
            left -= noteSpace(label)
            while let next = waiting.first, next.height + next.spaceBefore <= left {
                left -= next.height + next.spaceBefore
                taken.append(waiting.removeFirst())
            }
            if !taken.isEmpty { addNotes(label + taken) }
        }
        func turnPage() {
            pages.append(page)
            page = Page()
            continueNotes(upTo: height * PageSpace.largestShareForNotes)
        }

        var index = 0
        while index < pieces.count {
            if index % 64 == 0 { try Task.checkCancellation() }
            // Everything that has to stay together, unless it can't fit on any page.
            var end = index
            var chunk = pieces[index].height
            while pieces[end].keepsNext, end + 1 < pieces.count {
                let next = pieces[end + 1]
                guard chunk + next.spaceBefore + next.height <= height * 0.9 else { break }
                chunk += next.spaceBefore + next.height
                end += 1
            }
            let isTop = page.pieces.isEmpty
            if isTop, chunk > height - page.noteHeight {
                // Continued notes leave less room here than on an ordinary page.
                if pieces[index].height > height - page.noteHeight, !page.notes.isEmpty { turnPage(); continue }
                while end > index, chunk > height - page.noteHeight {
                    chunk -= pieces[end].height + pieces[end].spaceBefore
                    end -= 1
                }
            }
            let group = pieces[index...end]
            let repeated = isTop && !pages.isEmpty && !pieces[index].tableHeader.isEmpty ? pieces[index].tableHeader : []
            let needed = (isTop ? repeated.reduce(0) { $0 + $1.height } : pieces[index].spaceBefore) + chunk
            let new = group.flatMap(\.notes).reduce(into: [Int]()) { if !printed.contains($1), !$0.contains($1) { $0.append($1) } }
            let lines = new.flatMap { notes[$0 - 1] }
            let room = height - page.used - page.noteHeight
            let wanted = lines.isEmpty ? 0 : noteSpace(lines) + (page.notes.isEmpty ? PageSpace.separator : 0)
            // Notes that started on an earlier page keep their order.
            let fits = needed + wanted <= room && (lines.isEmpty || waiting.isEmpty)
            // Empty space matters between things, not at the edge of a page.
            if pieces[index].block == 0, end == index, isTop || !fits { index += 1; continue }
            if !fits, !isTop { turnPage(); continue }

            var top = page.used
            for piece in repeated { page.pieces.append(Placed(piece: piece, top: top)); top += piece.height }
            for (offset, piece) in group.enumerated() {
                if !(isTop && offset == 0) { top += piece.spaceBefore }
                page.pieces.append(Placed(piece: piece, top: top))
                top += piece.height
            }
            page.used = top
            printed.formUnion(new)
            if fits { addNotes(lines) } else {
                waiting += lines
                continueNotes(upTo: max(0, height - page.used - page.noteHeight))
            }
            index = end + 1
        }
        while !waiting.isEmpty {
            pages.append(page); page = Page()
            let before = waiting.count
            continueNotes(upTo: height)
            // A single line taller than the page can't happen, but must never loop.
            if waiting.count == before { addNotes([waiting.removeFirst()]) }
        }
        if !page.pieces.isEmpty || !page.notes.isEmpty || pages.isEmpty { pages.append(page) }
        return pages
    }
}

// MARK: - Drawing

private struct Painter {
    let job: ExportJob
    let metrics: Metrics

    func paint(_ pages: [Paginator.Page]) throws -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: metrics.page)
        let title = job.options.title.isEmpty ? job.document.firstHeading ?? "" : job.options.title
        let information = [kCGPDFContextTitle: title, kCGPDFContextAuthor: job.options.author, kCGPDFContextCreator: "Nostr Writer"] as CFDictionary
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, information) else { throw CocoaError(.fileWriteUnknown) }
        var outline: [(level: Int, title: String, page: Int, top: Double)] = []
        for (number, page) in pages.enumerated() {
            try Task.checkCancellation()
            context.beginPDFPage(nil)
            let top = metrics.page.height - metrics.edge
            if number > 0, job.options.showsRunningHeader, !title.isEmpty { centered(title, in: context, at: metrics.page.height - 40) }
            centered(String(number + 1), in: context, at: metrics.isEditorial ? 53 : 34)
            draw(page.pieces, in: context, from: top)
            for placed in page.pieces {
                if let heading = placed.piece.outline, case .heading(let level) = placed.piece.role { outline.append((level, heading, number + 1, top - placed.top)) }
            }
            if !page.notes.isEmpty {
                // Notes stand on the bottom margin, however short the page is.
                let start = metrics.edge + page.noteHeight
                context.setFillColor(metrics.line)
                context.fill(CGRect(x: metrics.side, y: start - 5, width: 90, height: 0.6))
                draw(page.notes, in: context, from: start)
            }
            context.endPDFPage()
        }
        if !outline.isEmpty { CGPDFContextSetOutline(context, [kCGPDFOutlineChildren: nested(outline[...])] as CFDictionary) }
        context.closePDF()
        return data as Data
    }

    /// Neighbouring pieces of one block become one tagged element, in reading order.
    private func draw(_ pieces: [Paginator.Placed], in context: CGContext, from top: Double) {
        var open: Int?
        for placed in pieces {
            let piece = placed.piece
            if piece.block != open {
                if open != nil { CGPDFContextEndTag(context); open = nil }
                if piece.block != 0, let tag = tag(piece.role) {
                    let properties: [CFString: Any] = piece.alternative.map { [CGPDFTagProperty.alternativeText.rawValue: $0] } ?? [:]
                    CGPDFContextBeginTag(context, tag, properties as CFDictionary)
                    open = piece.block
                }
            }
            context.saveGState()
            piece.draw(context, CGPoint(x: metrics.side, y: top - placed.top))
            context.restoreGState()
        }
        if open != nil { CGPDFContextEndTag(context) }
    }

    private func tag(_ role: Piece.Role) -> CGPDFTagType? {
        switch role {
        case .heading(1): .header1
        case .heading(2): .header2
        case .heading(3): .header3
        case .heading(4): .header4
        case .heading(5): .header5
        case .heading: .header6
        case .paragraph, .listItem, .tableRow, .tableHeader: .paragraph
        case .quote: .blockQuote
        case .code: .code
        case .figure: .figure
        case .caption: .caption
        case .note: .note
        case .rule: nil
        }
    }

    private func centered(_ text: String, in context: CGContext, at y: Double) {
        let attributes: [NSAttributedString.Key: Any] = [.ctFont: metrics.font(Look(color: metrics.soft, lineHeight: 0, size: metrics.isEditorial ? 9 : 10)), .ctColor: metrics.soft]
        let whole = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let more = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        let line = CTLineCreateTruncatedLine(whole, metrics.textWidth * 0.8, .end, more) ?? whole
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: (metrics.page.width - CTLineGetTypographicBounds(line, nil, nil, nil)) / 2, y: y)
        CTLineDraw(line, context)
    }

    private func nested(_ entries: ArraySlice<(level: Int, title: String, page: Int, top: Double)>) -> [[CFString: Any]] {
        var result: [[CFString: Any]] = [], rest = entries
        while let entry = rest.first {
            rest = rest.dropFirst()
            let children = rest.prefix { $0.level > entry.level }
            rest = rest.dropFirst(children.count)
            var item: [CFString: Any] = [kCGPDFOutlineTitle: entry.title, kCGPDFOutlineDestination: entry.page,
                                         kCGPDFOutlineDestinationRect: CGRect(x: 0, y: entry.top - 20, width: metrics.page.width, height: 20).dictionaryRepresentation]
            if !children.isEmpty { item[kCGPDFOutlineChildren] = nested(children) }
            result.append(item)
        }
        return result
    }
}
#endif

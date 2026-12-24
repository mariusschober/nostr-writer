import Foundation
import ZIPFoundation

/// Writes a real, editable Word document: semantic styles, true lists, tables,
/// footnotes and links, with page breaks left to the app that opens it.
public enum WordExport {
    public static func data(for job: ExportJob, createdAt: Date = Date()) throws -> Data {
        var writer = WordWriter(job: job)
        let body = writer.document()
        let date = createdAt.formatted(.iso8601)
        let title = job.options.title.isEmpty ? job.document.firstHeading ?? "" : job.options.title
        var parts: [(String, Data)] = [
            ("_rels/.rels", xml("""
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/><Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/></Relationships>
            """)),
            ("docProps/core.xml", xml("""
            <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"><dc:title>\(escape(title))</dc:title><dc:creator>\(escape(job.options.author))</dc:creator><dcterms:created xsi:type="dcterms:W3CDTF">\(date)</dcterms:created><dcterms:modified xsi:type="dcterms:W3CDTF">\(date)</dcterms:modified></cp:coreProperties>
            """)),
            ("docProps/app.xml", xml("<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\"><Application>Nostr Writer</Application></Properties>")),
            ("word/document.xml", body),
            ("word/styles.xml", writer.styles()),
            ("word/numbering.xml", writer.numbering()),
            ("word/settings.xml", xml("""
            <w:settings \(namespaces)><w:zoom w:percent="100"/><w:defaultTabStop w:val="720"/><w:footnotePr><w:footnote w:id="-1"/><w:footnote w:id="0"/></w:footnotePr><w:compat><w:compatSetting w:name="compatibilityMode" w:uri="http://schemas.microsoft.com/office/word" w:val="15"/></w:compat></w:settings>
            """)),
            ("word/fontTable.xml", xml("""
            <w:fonts \(namespaces)><w:font w:name="Georgia"><w:altName w:val="Times New Roman"/><w:family w:val="roman"/><w:pitch w:val="variable"/></w:font><w:font w:name="Courier New"><w:altName w:val="Courier"/><w:family w:val="modern"/><w:pitch w:val="fixed"/></w:font></w:fonts>
            """)),
            ("word/footnotes.xml", writer.footnotes()),
            ("word/footer1.xml", xml("<w:ftr \(namespaces)><w:p><w:pPr><w:pStyle w:val=\"Footer\"/></w:pPr>\(field("PAGE", "1"))</w:p></w:ftr>")),
            ("word/header1.xml", xml("<w:hdr \(namespaces)><w:p><w:pPr><w:pStyle w:val=\"Header\"/></w:pPr>\(job.options.showsRunningHeader && !title.isEmpty ? "<w:r><w:t xml:space=\"preserve\">\(escape(title))</w:t></w:r>" : "")</w:p></w:hdr>")),
        ]
        parts += writer.media.map { ("word/" + $0.path, $0.data) }
        parts.append(("word/_rels/document.xml.rels", writer.relationships(fixed: true)))
        parts.append(("word/_rels/footnotes.xml.rels", writer.relationships(fixed: false)))
        parts.insert(("[Content_Types].xml", writer.contentTypes()), at: 0)

        let archive = try Archive(accessMode: .create)
        // The same input gives the same bytes, apart from the dates above.
        let stamp = Date(timeIntervalSince1970: 315_619_200)
        for (path, data) in parts {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), modificationDate: stamp, compressionMethod: .deflate) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        guard let result = archive.data else { throw CocoaError(.fileWriteUnknown) }
        return result
    }

    static let namespaces = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\""

    static func xml(_ text: String) -> Data { Data(("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n" + text).utf8) }

    static func escape(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "\t", "\n": result.unicodeScalars.append(scalar)
            // XML 1.0 has no way to write these.
            case "\u{0}"..."\u{1F}", "\u{FFFE}", "\u{FFFF}": continue
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    static func field(_ instruction: String, _ value: String, properties: String = "") -> String {
        "<w:r>\(properties)<w:fldChar w:fldCharType=\"begin\"/></w:r><w:r>\(properties)<w:instrText xml:space=\"preserve\"> \(instruction) </w:instrText></w:r><w:r>\(properties)<w:fldChar w:fldCharType=\"separate\"/></w:r><w:r>\(properties)<w:t>\(value)</w:t></w:r><w:r>\(properties)<w:fldChar w:fldCharType=\"end\"/></w:r>"
    }
}

private struct WordWriter {
    private typealias Run = ExportDocument.Run
    private typealias Block = ExportDocument.Block

    let job: ExportJob
    private(set) var media: [(path: String, data: Data)] = []
    private var bodyLinks: [String] = []
    private var noteLinks: [String] = []
    private var isInNotes = false
    private var imageRelationships: [String: Int] = [:]
    private var drawings = 0
    private var usedFootnotes: Set<Int> = []
    /// One entry per list, because Word counts per numbering instance.
    private var lists: [(abstract: Int, level: Int, start: Int?)] = []
    private var isEditorial: Bool { job.options.template == .editorial }
    private var margin: Double { isEditorial ? (job.options.paper.size.width - 360) / 2 : 72 }
    private var edge: Double { isEditorial ? 92 : 72 }
    private var textWidth: Double { job.options.paper.size.width - 2 * margin }
    private static let unit = 360.0

    init(job: ExportJob) { self.job = job }

    // MARK: Parts

    mutating func document() -> Data {
        var body = ""
        if job.options.showsTitle, !job.options.title.isEmpty {
            body += paragraph([Run(content: .text(job.options.title))], style: "Title")
            if !job.options.author.isEmpty { body += paragraph([Run(content: .text(job.options.author))], style: "Subtitle") }
        }
        for block in job.document.blocks { body += self.block(block, indent: 0, quote: 0) }
        // Word needs a paragraph after a table at the end of a section.
        if case .table = job.document.blocks.last { body += "<w:p/>" }
        if body.isEmpty { body = "<w:p/>" }
        let size = job.options.paper.size, side = twips(margin), edge = twips(self.edge)
        body += "<w:sectPr><w:headerReference w:type=\"default\" r:id=\"rId7\"/><w:footerReference w:type=\"default\" r:id=\"rId6\"/><w:footerReference w:type=\"first\" r:id=\"rId6\"/><w:pgSz w:w=\"\(twips(size.width))\" w:h=\"\(twips(size.height))\"/><w:pgMar w:top=\"\(edge)\" w:right=\"\(side)\" w:bottom=\"\(edge)\" w:left=\"\(side)\" w:header=\"620\" w:footer=\"620\" w:gutter=\"0\"/><w:titlePg/></w:sectPr>"
        return WordExport.xml("<w:document \(WordExport.namespaces)><w:body>\(body)</w:body></w:document>")
    }

    mutating func footnotes() -> Data {
        isInNotes = true
        defer { isInNotes = false }
        var notes = "<w:footnote w:type=\"separator\" w:id=\"-1\"><w:p><w:r><w:separator/></w:r></w:p></w:footnote><w:footnote w:type=\"continuationSeparator\" w:id=\"0\"><w:p><w:r><w:continuationSeparator/></w:r></w:p></w:footnote>"
        for (index, blocks) in job.document.footnotes.enumerated() {
            let mark = "<w:r><w:rPr><w:rStyle w:val=\"FootnoteReference\"/></w:rPr><w:footnoteRef/></w:r><w:r><w:t xml:space=\"preserve\"> </w:t></w:r>"
            var content = "", isFirst = true
            for block in blocks {
                if case .paragraph(let runs) = block {
                    content += paragraph(runs, style: "FootnoteText", leading: isFirst ? mark : "")
                } else {
                    if isFirst { content += paragraph([], style: "FootnoteText", leading: mark) }
                    content += self.block(block, indent: 0, quote: 0)
                }
                isFirst = false
            }
            if case .table = blocks.last { content += "<w:p/>" }
            if content.isEmpty { content = paragraph([], style: "FootnoteText", leading: mark) }
            notes += "<w:footnote w:id=\"\(index + 1)\">\(content)</w:footnote>"
        }
        return WordExport.xml("<w:footnotes \(WordExport.namespaces)>\(notes)</w:footnotes>")
    }

    func relationships(fixed: Bool) -> Data {
        let base = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
        var result = ""
        if fixed {
            for (index, part) in [("styles", "styles.xml"), ("numbering", "numbering.xml"), ("settings", "settings.xml"), ("fontTable", "fontTable.xml"),
                                  ("footnotes", "footnotes.xml"), ("footer", "footer1.xml"), ("header", "header1.xml")].enumerated() {
                result += "<Relationship Id=\"rId\(index + 1)\" Type=\"\(base)\(part.0)\" Target=\"\(part.1)\"/>"
            }
        }
        for (index, item) in media.enumerated() { result += "<Relationship Id=\"rImage\(index + 1)\" Type=\"\(base)image\" Target=\"\(item.path)\"/>" }
        for (index, link) in (fixed ? bodyLinks : noteLinks).enumerated() {
            result += "<Relationship Id=\"rLink\(index + 1)\" Type=\"\(base)hyperlink\" Target=\"\(WordExport.escape(link))\" TargetMode=\"External\"/>"
        }
        return WordExport.xml("<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(result)</Relationships>")
    }

    func contentTypes() -> Data {
        let word = "application/vnd.openxmlformats-officedocument.wordprocessingml."
        let parts = [("document", "document.main"), ("styles", "styles"), ("numbering", "numbering"), ("settings", "settings"), ("fontTable", "fontTable"),
                     ("footnotes", "footnotes"), ("footer1", "footer"), ("header1", "header")]
            .map { "<Override PartName=\"/word/\($0.0).xml\" ContentType=\"\(word)\($0.1)+xml\"/>" }.joined()
        return WordExport.xml("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"png\" ContentType=\"image/png\"/><Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/><Default Extension=\"gif\" ContentType=\"image/gif\"/>\(parts)<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/><Override PartName=\"/docProps/app.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.extended-properties+xml\"/></Types>")
    }

    func styles() -> Data {
        let body = isEditorial ? "Georgia" : "Courier New"
        func fonts(_ name: String) -> String { "<w:rFonts w:ascii=\"\(name)\" w:hAnsi=\"\(name)\" w:cs=\"\(name)\"/>" }
        func size(_ points: Double) -> String { "<w:sz w:val=\"\(Int(points * 2))\"/><w:szCs w:val=\"\(Int(points * 2))\"/>" }
        func style(_ id: String, _ name: String, based: String? = "Normal", next: String? = nil, _ paragraph: String, _ run: String = "") -> String {
            "<w:style w:type=\"paragraph\" w:styleId=\"\(id)\"><w:name w:val=\"\(name)\"/>\(based.map { "<w:basedOn w:val=\"\($0)\"/>" } ?? "")\(next.map { "<w:next w:val=\"\($0)\"/>" } ?? "")<w:qFormat/><w:pPr>\(paragraph)</w:pPr><w:rPr>\(run)</w:rPr></w:style>"
        }
        let line = isEditorial ? 340 : 480, after = isEditorial ? 170 : 0, plain = isEditorial ? 11.0 : 12
        var result = "<w:docDefaults><w:rPrDefault><w:rPr>\(fonts(body))<w:color w:val=\"1E1A29\"/>\(size(plain))</w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:widowControl/><w:spacing w:after=\"\(after)\" w:line=\"\(line)\" w:lineRule=\"atLeast\"/></w:pPr></w:pPrDefault></w:docDefaults>"
        result += "<w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/></w:style>"
        result += style("BodyText", "Body Text", isEditorial ? "" : "<w:ind w:firstLine=\"720\"/>")
        result += style("Title", "Title", next: "BodyText", "<w:keepNext/><w:spacing w:before=\"0\" w:after=\"\(isEditorial ? 140 : 0)\" w:line=\"240\" w:lineRule=\"\(isEditorial ? "auto" : "atLeast")\"/>", isEditorial ? size(28) : "<w:b/><w:bCs/>")
        result += style("Subtitle", "Subtitle", next: "BodyText", "<w:spacing w:after=\"\(isEditorial ? 600 : 480)\"/>", isEditorial ? "<w:i/><w:iCs/><w:color w:val=\"5F596B\"/>" + size(12) : "")
        let tight = isEditorial ? " w:line=\"264\" w:lineRule=\"auto\"" : ""
        for level in 1...6 {
            let points = isEditorial ? [28, 16, 12.5, 12.5, 12.5, 12.5][level - 1] : 12, before = isEditorial ? [680, 360, 280, 280, 280, 280][level - 1] : 480
            let after = isEditorial ? (level == 1 ? 320 : 120) : 0, isBold = !isEditorial || level > 1
            result += style("Heading\(level)", "heading \(level)", next: "BodyText", "<w:keepNext/><w:keepLines/><w:spacing w:before=\"\(before)\" w:after=\"\(after)\"\(tight)/><w:outlineLvl w:val=\"\(level - 1)\"/>",
                            (isBold ? "<w:b/><w:bCs/>" : "") + (level == 6 ? "<w:i/><w:iCs/>" : "") + size(points))
        }
        result += style("Quote", "Quote", "<w:pBdr><w:left w:val=\"single\" w:sz=\"12\" w:space=\"10\" w:color=\"D3CDDD\"/></w:pBdr>", "")
        result += style("Code", "Code", "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F6F4F9\"/><w:spacing w:before=\"60\" w:after=\"160\" w:line=\"240\" w:lineRule=\"atLeast\"/>", fonts("Courier New") + size(isEditorial ? 9.5 : 10))
        result += style("Caption", "caption", "<w:spacing w:before=\"60\" w:after=\"240\" w:line=\"270\" w:lineRule=\"atLeast\"/>", "<w:i/><w:iCs/><w:color w:val=\"5F596B\"/>" + size(9))
        result += style("Figure", "Figure", next: "Caption", "<w:keepNext/><w:spacing w:before=\"160\" w:after=\"60\"/>")
        result += style("ListParagraph", "List Paragraph", "<w:spacing w:after=\"60\"/>")
        result += style("TableText", "Table Text", "<w:spacing w:before=\"40\" w:after=\"40\" w:line=\"270\" w:lineRule=\"atLeast\"/>", size(isEditorial ? 9.5 : 10))
        result += style("TableHeader", "Table Header", based: "TableText", "<w:keepNext/>", "<w:b/><w:bCs/>")
        result += style("FootnoteText", "footnote text", "<w:spacing w:after=\"40\" w:line=\"260\" w:lineRule=\"atLeast\"/>", size(isEditorial ? 9 : 10))
        result += style("Header", "header", "<w:spacing w:after=\"0\"/><w:jc w:val=\"center\"/>", "<w:color w:val=\"5F596B\"/>" + size(9))
        result += style("Footer", "footer", "<w:spacing w:after=\"0\"/><w:jc w:val=\"center\"/>", "<w:color w:val=\"5F596B\"/>" + size(9))
        result += "<w:style w:type=\"character\" w:styleId=\"Hyperlink\"><w:name w:val=\"Hyperlink\"/><w:rPr><w:u w:val=\"single\"/></w:rPr></w:style>"
        result += "<w:style w:type=\"character\" w:styleId=\"FootnoteReference\"><w:name w:val=\"footnote reference\"/><w:rPr><w:vertAlign w:val=\"superscript\"/></w:rPr></w:style>"
        result += "<w:style w:type=\"character\" w:styleId=\"CodeCharacter\"><w:name w:val=\"Code Character\"/><w:rPr>\(fonts("Courier New"))\(size(isEditorial ? 10 : 12))</w:rPr></w:style>"
        result += "<w:style w:type=\"table\" w:default=\"1\" w:styleId=\"TableNormal\"><w:name w:val=\"Normal Table\"/><w:tblPr><w:tblInd w:w=\"0\" w:type=\"dxa\"/><w:tblCellMar><w:top w:w=\"0\" w:type=\"dxa\"/><w:left w:w=\"108\" w:type=\"dxa\"/><w:bottom w:w=\"0\" w:type=\"dxa\"/><w:right w:w=\"108\" w:type=\"dxa\"/></w:tblCellMar></w:tblPr></w:style>"
        result += "<w:style w:type=\"table\" w:styleId=\"TableGrid\"><w:name w:val=\"Table Grid\"/><w:basedOn w:val=\"TableNormal\"/><w:tblPr><w:tblBorders><w:top w:val=\"single\" w:sz=\"8\" w:space=\"0\" w:color=\"8A8497\"/><w:bottom w:val=\"single\" w:sz=\"8\" w:space=\"0\" w:color=\"8A8497\"/><w:insideH w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"E5E2EA\"/></w:tblBorders></w:tblPr></w:style>"
        return WordExport.xml("<w:styles \(WordExport.namespaces)>\(result)</w:styles>")
    }

    /// Kinds of list: 0 bullets, 1 numbers, 2 open tasks, 3 finished tasks.
    func numbering() -> Data {
        var result = ""
        for kind in 0..<4 {
            result += "<w:abstractNum w:abstractNumId=\"\(kind)\"><w:multiLevelType w:val=\"multilevel\"/>"
            for level in 0..<9 {
                let format = kind == 1 ? "decimal" : "bullet"
                let mark = switch kind { case 1: "%\(level + 1)."; case 2: "☐"; case 3: "☑"; default: ["•", "–", "▪"][level % 3] }
                result += "<w:lvl w:ilvl=\"\(level)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"\(format)\"/><w:lvlText w:val=\"\(mark)\"/><w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"\(Int(Self.unit) * (level + 1))\" w:hanging=\"\(Int(Self.unit))\"/></w:pPr></w:lvl>"
            }
            result += "</w:abstractNum>"
        }
        for (index, list) in lists.enumerated() {
            result += "<w:num w:numId=\"\(index + 1)\"><w:abstractNumId w:val=\"\(list.abstract)\"/>"
            if let start = list.start { result += "<w:lvlOverride w:ilvl=\"\(list.level)\"><w:startOverride w:val=\"\(start)\"/></w:lvlOverride>" }
            result += "</w:num>"
        }
        return WordExport.xml("<w:numbering \(WordExport.namespaces)>\(result)</w:numbering>")
    }

    // MARK: Blocks

    private func twips(_ points: Double) -> Int { Int((points * 20).rounded()) }

    /// `indent` counts list levels, `quote` counts quotation levels.
    private mutating func block(_ block: Block, indent: Int, quote: Int, listLevel: Int = 0) -> String {
        switch block {
        case .heading(let level, let runs): return paragraph(runs, style: "Heading\(min(max(level, 1), 6))", indent: indent, quote: 0)
        case .paragraph(let runs): return paragraph(runs, style: quote > 0 ? "Quote" : indent == 0 && !isInNotes ? "BodyText" : nil, indent: indent, quote: quote)
        case .quote(let blocks): return blocks.map { self.block($0, indent: indent, quote: quote + 1, listLevel: listLevel) }.joined()
        case .code(let code): return paragraph([Run(content: .text(code))], style: "Code", indent: indent, quote: quote, isCode: true)
        case .rule: return "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"D3CDDD\"/></w:pBdr><w:spacing w:before=\"120\" w:after=\"240\"/></w:pPr></w:p>"
        case .image(let image):
            let hasCaption = !image.caption.isEmpty
            return paragraph([Run(content: .image(image))], style: hasCaption ? "Figure" : nil, indent: indent, quote: 0)
                + (hasCaption ? paragraph([Run(content: .text(image.caption))], style: "Caption", indent: indent, quote: 0) : "")
        case .list(let start, let items): return list(start: start, items: items, indent: indent, quote: quote, level: listLevel)
        case .table(let table): return self.table(table, indent: indent)
        }
    }

    private mutating func list(start: Int?, items: [ExportDocument.ListItem], indent: Int, quote: Int, level: Int) -> String {
        let depth = min(level, 8)
        lists.append((start == nil ? 0 : 1, depth, start))
        let plain = lists.count
        var tasks: [Bool: Int] = [:], result = ""
        for item in items {
            var number = plain
            if let checked = item.isChecked {
                if tasks[checked] == nil { lists.append((checked ? 3 : 2, depth, nil)); tasks[checked] = lists.count }
                number = tasks[checked]!
            }
            let mark = "<w:numPr><w:ilvl w:val=\"\(depth)\"/><w:numId w:val=\"\(number)\"/></w:numPr>"
            var rest = item.blocks[...]
            if case .paragraph(let runs) = rest.first { result += paragraph(runs, style: "ListParagraph", indent: indent + 1, quote: quote, numbering: mark); rest = rest.dropFirst() }
            else { result += paragraph([], style: "ListParagraph", indent: indent + 1, quote: quote, numbering: mark) }
            for block in rest { result += self.block(block, indent: indent + 1, quote: quote, listLevel: level + 1) }
        }
        return result
    }

    private mutating func table(_ table: ExportDocument.Table, indent: Int) -> String {
        let columns = max(table.alignments.count, 1)
        let width = twips(textWidth) - indent * Int(Self.unit)
        // Columns share the width by how much they have to say, within limits.
        let weights = (0..<columns).map { column -> Double in
            let longest = ([table.header] + table.rows).map { $0.indices.contains(column) ? ExportDocument.plainText($0[column]).count : 0 }.max() ?? 0
            return Double(min(max(longest, 6), 60)).squareRoot()
        }
        let total = weights.reduce(0, +)
        let widths = weights.map { Int(Double(width) * $0 / total) }
        var result = "<w:tbl><w:tblPr><w:tblStyle w:val=\"TableGrid\"/><w:tblW w:w=\"\(widths.reduce(0, +))\" w:type=\"dxa\"/>\(indent > 0 ? "<w:tblInd w:w=\"\(indent * Int(Self.unit))\" w:type=\"dxa\"/>" : "")<w:tblLayout w:type=\"fixed\"/><w:tblLook w:val=\"0020\" w:firstRow=\"1\"/></w:tblPr><w:tblGrid>\(widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined())</w:tblGrid>"
        for (index, row) in ([table.header] + table.rows).enumerated() {
            result += "<w:tr>" + (index == 0 ? "<w:trPr><w:tblHeader/></w:trPr>" : "")
            for column in 0..<columns {
                let alignment = switch table.alignments.indices.contains(column) ? table.alignments[column] : .natural { case .center: "center"; case .right: "right"; case .left: "left"; case .natural: "" }
                result += "<w:tc><w:tcPr><w:tcW w:w=\"\(widths[column])\" w:type=\"dxa\"/></w:tcPr>"
                    + paragraph(row.indices.contains(column) ? row[column] : [], style: index == 0 ? "TableHeader" : "TableText", alignment: alignment) + "</w:tc>"
            }
            result += "</w:tr>"
        }
        return result + "</w:tbl><w:p><w:pPr><w:spacing w:after=\"60\" w:line=\"120\" w:lineRule=\"exact\"/></w:pPr></w:p>"
    }

    // MARK: Paragraphs and runs

    private mutating func paragraph(_ runs: [Run], style: String?, indent: Int = 0, quote: Int = 0, numbering: String = "",
                                    alignment: String = "", leading: String = "", isCode: Bool = false) -> String {
        let isRightToLeft = !isCode && Direction.isRightToLeft(ExportDocument.plainText(runs))
        var properties = style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? ""
        properties += numbering
        if quote > 0, style != "Quote" { properties += "<w:pBdr><w:left w:val=\"single\" w:sz=\"12\" w:space=\"10\" w:color=\"D3CDDD\"/></w:pBdr>" }
        if isRightToLeft { properties += "<w:bidi/>" }
        let left = Double(indent) * Self.unit + Double(quote) * Self.unit
        // "left" is the side the text starts on, also for right-to-left text.
        if left > 0 { properties += "<w:ind w:left=\"\(Int(left))\"\(numbering.isEmpty ? "" : " w:hanging=\"\(Int(Self.unit))\"")/>" }
        if !alignment.isEmpty { properties += "<w:jc w:val=\"\(alignment)\"/>" }
        return "<w:p>\(properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>")\(leading)\(runs.map { run($0) }.joined())</w:p>"
    }

    private mutating func run(_ run: Run) -> String {
        var properties = run.link == nil ? "" : "<w:rStyle w:val=\"Hyperlink\"/>"
        if run.style.contains(.code), run.link == nil { properties += "<w:rStyle w:val=\"CodeCharacter\"/>" }
        if run.style.contains(.strong) { properties += "<w:b/><w:bCs/>" }
        if run.style.contains(.emphasis) { properties += "<w:i/><w:iCs/>" }
        if run.style.contains(.strikethrough) { properties += "<w:strike/>" }
        func wrap(_ extra: String = "") -> String { properties.isEmpty && extra.isEmpty ? "" : "<w:rPr>\(properties)\(extra)</w:rPr>" }
        let content: String
        switch run.content {
        case .lineBreak: content = "<w:r>\(wrap())<w:br/></w:r>"
        case .text(let text):
            content = Direction.segments(text).map { segment in
                "<w:r>\(wrap(segment.isRightToLeft ? "<w:rtl/>" : ""))\(Self.characters(segment.text))</w:r>"
            }.joined()
        case .footnote(let number):
            let mark = "<w:rPr><w:rStyle w:val=\"FootnoteReference\"/></w:rPr>"
            if isInNotes || number > job.document.footnotes.count { content = "<w:r>\(mark)<w:t>\(number)</w:t></w:r>" }
            else if usedFootnotes.insert(number).inserted {
                content = "<w:bookmarkStart w:id=\"\(number)\" w:name=\"_RefNote\(number)\"/><w:r>\(mark)<w:footnoteReference w:id=\"\(number)\"/></w:r><w:bookmarkEnd w:id=\"\(number)\"/>"
            } else {
                // A note can be printed only once; later marks point back to it.
                content = WordExport.field("NOTEREF _RefNote\(number) \\f \\h", String(number), properties: mark)
            }
        case .image(let image): content = drawing(image) ?? "<w:r><w:rPr><w:i/></w:rPr>\(Self.characters(image.placeholder))</w:r>"
        }
        guard let link = run.link?.absoluteString else { return content }
        var links = isInNotes ? noteLinks : bodyLinks
        let index = links.firstIndex(of: link) ?? { links.append(link); return links.count - 1 }()
        if isInNotes { noteLinks = links } else { bodyLinks = links }
        return "<w:hyperlink r:id=\"rLink\(index + 1)\" w:history=\"1\">\(content)</w:hyperlink>"
    }

    private static func characters(_ text: String) -> String {
        var result = "", plain = ""
        func flush() { if !plain.isEmpty { result += "<w:t xml:space=\"preserve\">\(WordExport.escape(plain))</w:t>"; plain = "" } }
        for character in text {
            if character == "\t" { flush(); result += "<w:tab/>" }
            else if character.isNewline { flush(); result += "<w:br/>" }
            else { plain.append(character) }
        }
        flush()
        return result
    }

    private mutating func drawing(_ image: ExportDocument.Image) -> String? {
        guard !image.isRemote, let data = job.images[image.path], let info = ImageInfo(data) else { return nil }
        if imageRelationships[image.path] == nil {
            media.append(("media/image\(media.count + 1).\(info.format.rawValue)", data))
            imageRelationships[image.path] = media.count
        }
        drawings += 1
        let size = info.fitted(width: textWidth, height: job.options.paper.size.height - 2 * edge - 60)
        let extent = "cx=\"\(Int(size.width * 12_700))\" cy=\"\(Int(size.height * 12_700))\""
        let name = "name=\"Image \(drawings)\" descr=\"\(WordExport.escape(image.alternativeText))\""
        return "<w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent \(extent)/><wp:docPr id=\"\(drawings)\" \(name)/><a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic><pic:nvPicPr><pic:cNvPr id=\"\(drawings)\" \(name)/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed=\"rImage\(imageRelationships[image.path]!)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext \(extent)/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>"
    }
}

extension ExportDocument.Image {
    /// Stands in for a picture that can't be shown.
    var placeholder: String { "[Image: \(alternativeText.isEmpty ? path : alternativeText)]" }
}

/// Reading direction by the first letter that has one, as the Unicode rules say.
enum Direction {
    static func isRightToLeft(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if isRightToLeft(scalar) { return true }
            if scalar.properties.isAlphabetic { return false }
        }
        return false
    }

    private static func isRightToLeft(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
        default: false
        }
    }

    /// Splits text where its direction changes. Spaces and marks join the part before them.
    static func segments(_ text: String) -> [(text: String, isRightToLeft: Bool)] {
        var result: [(text: String, isRightToLeft: Bool)] = []
        for character in text {
            let first = character.unicodeScalars.first!
            let direction = isRightToLeft(first) ? true : (first.properties.isAlphabetic || first.properties.numericType != nil ? false : result.last?.isRightToLeft ?? false)
            if result.last?.isRightToLeft == direction { result[result.count - 1].text.append(character) }
            else { result.append((String(character), direction)) }
        }
        return result
    }
}

/// Size and kind of an image, read from its first bytes without decoding it.
struct ImageInfo {
    enum Format: String { case png, jpeg, gif }
    let format: Format
    let width: Int
    let height: Int

    init?(_ data: Data) {
        let bytes = [UInt8](data.prefix(1 << 20))
        func big(_ at: Int, _ count: Int) -> Int { bytes[at..<(at + count)].reduce(0) { $0 << 8 | Int($1) } }
        if bytes.count > 24, bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            format = .png; width = big(16, 4); height = big(20, 4)
        } else if bytes.count > 10, bytes.starts(with: Array("GIF8".utf8)) {
            format = .gif; width = Int(bytes[6]) | Int(bytes[7]) << 8; height = Int(bytes[8]) | Int(bytes[9]) << 8
        } else if bytes.starts(with: [0xFF, 0xD8]) {
            var at = 2, found: (Int, Int)?
            while at + 9 < bytes.count, bytes[at] == 0xFF {
                let marker = bytes[at + 1]
                if marker == 0xFF { at += 1; continue }
                if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) { found = (big(at + 7, 2), big(at + 5, 2)); break }
                at += 2 + big(at + 2, 2)
            }
            guard let found else { return nil }
            format = .jpeg; width = found.0; height = found.1
        } else { return nil }
        guard width > 0, height > 0, width <= 50_000, height <= 50_000, width * height <= 50_000_000 else { return nil }
    }

    /// 144 pixels to the inch, never wider or taller than the page allows.
    func fitted(width maximumWidth: Double, height maximumHeight: Double) -> CGSize {
        let natural = (width: Double(width) / 2, height: Double(height) / 2)
        let scale = min(1, maximumWidth / natural.width, maximumHeight / natural.height)
        return CGSize(width: natural.width * scale, height: natural.height * scale)
    }
}

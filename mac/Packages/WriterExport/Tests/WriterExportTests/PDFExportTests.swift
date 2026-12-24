#if canImport(PDFKit)
import AppKit
import PDFKit
import WriterFoundation
import XCTest
@testable import WriterExport

final class PDFExportTests: XCTestCase {
    /// The app brings these faces along; a package test has to fetch them.
    override class func setUp() {
        super.setUp()
        var mac = URL(filePath: #filePath)
        for _ in 0..<5 { mac.deleteLastPathComponent() }
        let folder = mac.appending(path: "NostrWriter/Resources/Fonts")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.filter { $0.pathExtension == "ttf" } ?? []
        for file in files { CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) }
    }

    /// 60 to 72 letters in a line, whichever way it is printed.
    func testLinesAreAsLongAsAnEyeCanFollow() throws {
        let words = Array(repeating: "She turned the pencil, not the blade, and she never looked up while she did it.", count: 40).joined(separator: " ")
        for template in ExportJob.Template.allCases {
            for paper in ExportJob.Paper.allCases {
                let (result, document) = try pdf(words, options(template, paper))
                XCTAssertEqual(result.warnings, [])
                let lines = try XCTUnwrap(document.page(at: 0)?.string).split(separator: "\n").map(\.count).filter { $0 > 40 }
                let usual = Double(lines.reduce(0, +)) / Double(lines.count)
                XCTAssertTrue((56...74).contains(usual), "\(template) \(paper): \(usual)")
            }
        }
    }

    private func options(_ template: ExportJob.Template, _ paper: ExportJob.Paper) -> ExportJob.Options {
        var options = ExportJob.Options(); options.template = template; options.paper = paper; return options
    }
    private func pdf(_ text: String, _ options: ExportJob.Options? = nil) throws -> (PDFExport.Result, PDFDocument) {
        let result = try PDFExport.render(Fixture.snapshot(text, options: options ?? self.options(.editorial, .a4)))
        return (result, try XCTUnwrap(PDFDocument(data: result.data)))
    }
    /// PDFKit says where a picture stands with a sign of its own, sometimes between two words.
    private func squeezed(_ text: String?) -> String { (text ?? "").filter { !$0.isWhitespace && $0 != "\u{FFFC}" } }

    func testEveryTemplateAndPaperKeepsTextLinksOutlineAndMargins() throws {
        for template in ExportJob.Template.allCases {
            for paper in ExportJob.Paper.allCases {
                let (result, document) = try pdf(Fixture.torture, options(template, paper))
                let name = "\(template) \(paper)"
                XCTAssertEqual(document.pageCount, result.pageCount, name)
                let text = squeezed(document.string)
                // PDFKit may read the last line of the image's text before the
                // picture beside it, so only its two ends are looked for.
                for expected in ["bothatonce", "inlinecodewith<angle>&\"quotes\"", "Grüße", "русский", "日本語", "한국어", "blue|black", "Alongernotethatneeds", "Figure1.Asyntheticpicture",
                                 "RawHTMLisprinted", "withoutalinebreak.", "averyveryveryverylongpathsegment", "[Image:This", "missing]"] {
                    XCTAssertTrue(text.contains(expected), "\(name): \(expected)")
                }
                let pages = (0..<document.pageCount).compactMap(document.page(at:))
                for page in pages {
                    XCTAssertEqual(page.bounds(for: .mediaBox).width, paper.size.width, accuracy: 0.01)
                    XCTAssertFalse(squeezed(page.string).count < 40, "\(name): a page is nearly empty")
                }
                let links = pages.flatMap(\.annotations).compactMap { ($0.action as? PDFActionURL)?.url?.absoluteString ?? $0.url?.absoluteString }
                XCTAssertTrue(links.contains("https://example.com/path?a=1&b=2"), name)
                XCTAssertTrue(links.contains("mailto:nobody@example.com"), name)
                XCTAssertFalse(links.contains { $0.hasPrefix("javascript") }, name)
                let outline = try XCTUnwrap(document.outlineRoot, name)
                XCTAssertEqual(outline.child(at: 0)?.label, "On keeping a notebook")
                XCTAssertEqual(outline.numberOfChildren, 2)
                XCTAssertNotNil(outline.child(at: 1)?.destination?.page)
                XCTAssertEqual(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "On keeping a notebook")
                for page in pages { try assertMargins(page, name) }
            }
        }
    }

    /// Ink may touch the text area, the header and the footer, and nothing else.
    private func assertMargins(_ page: PDFPage, _ name: String) throws {
        let image = try bitmap(page, scale: 1)
        let limit = name.hasPrefix("editorial") ? 100 : 68
        for y in 0..<image.pixelsHigh {
            for x in Array(0..<limit) + Array((image.pixelsWide - limit)..<image.pixelsWide) {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.brightnessComponent < 0.75 { return XCTFail("\(name): ink in the side margin at \(x), \(y) on page \(page.label ?? "?")") }
            }
        }
    }

    private func bitmap(_ page: PDFPage, scale: Double) throws -> NSBitmapImageRep {
        let size = page.bounds(for: .mediaBox).size
        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: image)).cgContext
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: image.pixelsWide, height: image.pixelsHigh))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return image
    }

    func testLongTablesRepeatTheirHeaderAndKeepEveryRow() throws {
        let rows = (1...120).map { "| row\($0)x | \($0) |" }.joined(separator: "\n")
        let (result, document) = try pdf("| Heading | Number |\n|---|---|\n" + rows)
        XCTAssertGreaterThan(result.pageCount, 2)
        for page in 0..<document.pageCount { XCTAssertTrue(try XCTUnwrap(document.page(at: page)?.string).contains("Heading")) }
        for row in 1...120 { XCTAssertTrue(try XCTUnwrap(document.string).contains("row\(row)x")) }
    }

    func testATableRowTallerThanAPageContinues() throws {
        let words = (1...1500).map { "w\($0)x" }
        let (result, document) = try pdf("| A | B |\n|---|---|\n| \(words.joined(separator: " ")) | short |")
        XCTAssertGreaterThan(result.pageCount, 1)
        let text = squeezed(document.string)
        for word in words { XCTAssertTrue(text.contains(word), word) }
    }

    func testLongFootnotesContinueAndStayInOrder() throws {
        let words = (1...1400).map { "n\($0)x" }
        let body = (1...60).map { "Paragraph \($0) of the text, long enough to say something." }.joined(separator: "\n\n")
        let (_, document) = try pdf("Start.[^a]\n\n\(body)[^b]\n\n[^a]: \(words.joined(separator: " "))\n[^b]: Lastnote.")
        let text = squeezed(document.string)
        for word in words { XCTAssertTrue(text.contains(word), word) }
        XCTAssertTrue(text.contains("Footnotecontinued"))
        XCTAssertTrue(text.contains("Lastnote."))
        XCTAssertTrue(text.contains("Paragraph60"))
    }

    func testHeadingsStayWithTheirText() throws {
        for lines in 30...60 {
            let (_, document) = try pdf(Array(repeating: "Line.", count: lines).joined(separator: "  \n") + "\n\n## Lonely\n\nFollowing text.")
            let pages = (0..<document.pageCount).compactMap { document.page(at: $0)?.string }
            XCTAssertTrue(pages.contains { $0.contains("Lonely") && $0.contains("Following text.") }, "\(lines) lines")
        }
    }

    func testEmptyTextGivesOneEmptyPage() throws { XCTAssertEqual(try pdf("").0.pageCount, 1) }

    func testTitleAppearsOnceAboveTheText() throws {
        var options = options(.editorial, .a4)
        options.title = "My Title"; options.author = "An Author"; options.showsTitle = true
        let (_, document) = try pdf("Text.", options)
        XCTAssertTrue(try XCTUnwrap(document.string).contains("My Title"))
        XCTAssertTrue(try XCTUnwrap(document.string).contains("An Author"))
        XCTAssertEqual(document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "An Author")
    }

    func testABookSizedTextIsFastAndCanBeCancelled() async throws {
        let text = (1...300).map { "## Chapter \($0)\n\n" + Array(repeating: "Fifty words of ordinary prose follow each other here.", count: 6).joined(separator: " ") }.joined(separator: "\n\n")
        let job = Fixture.snapshot(text, options: options(.editorial, .a4))
        let started = ContinuousClock.now
        XCTAssertGreaterThan(try PDFExport.render(job).pageCount, 20)
        let time = ContinuousClock.now - started
        print("PDF of 15,000+ words: \(time)")
        XCTAssertLessThan(time, .seconds(10))
        let task = Task.detached { try PDFExport.render(job) }
        task.cancel()
        do { _ = try await task.value; XCTFail("A cancelled export must not finish") } catch { XCTAssertTrue(error is CancellationError) }
    }

    /// Pages for a person to look at: `NW_EXPORT_OUT=folder swift test`.
    func testWritesSamplesWhenAsked() throws {
        guard let folder = ProcessInfo.processInfo.environment["NW_EXPORT_OUT"] else { throw XCTSkip("NW_EXPORT_OUT is not set") }
        for template in ExportJob.Template.allCases {
            for paper in ExportJob.Paper.allCases {
                let (result, document) = try pdf(Fixture.torture, options(template, paper))
                let base = URL(filePath: folder).appending(path: "\(template)-\(paper)")
                try result.data.write(to: base.appendingPathExtension("pdf"))
                for number in 0..<document.pageCount {
                    let image = try bitmap(XCTUnwrap(document.page(at: number)), scale: 1.5)
                    try image.representation(using: .png, properties: [:])?.write(to: URL(filePath: base.path + "-\(number + 1).png"))
                }
            }
        }
    }
}
#endif

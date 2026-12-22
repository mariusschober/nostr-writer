import Foundation
import XCTest
import ZIPFoundation
@testable import WriterExport
#if canImport(FoundationXML)
import FoundationXML
#endif

final class WordExportTests: XCTestCase {
    private final class Reader: NSObject, XMLParserDelegate {
        var elements: [String: Int] = [:]
        var text = ""
        private var isText = false
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            elements[name, default: 0] += 1; isText = name == "w:t"
        }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { isText = false; if name == "w:p" { text += "\n" } }
        func parser(_ parser: XMLParser, foundCharacters string: String) { if isText { text += string } }
    }

    private func parts(_ data: Data) throws -> [String: Data] {
        let archive = try Archive(data: data, accessMode: .read)
        var result: [String: Data] = [:]
        for entry in archive { var part = Data(); _ = try archive.extract(entry) { part.append($0) }; result[entry.path] = part }
        return result
    }

    private func read(_ data: Data) throws -> Reader {
        let parser = XMLParser(data: data), reader = Reader()
        parser.delegate = reader
        XCTAssertTrue(parser.parse(), parser.parserError?.localizedDescription ?? "")
        return reader
    }

    func testEveryPartIsWellFormedAndNothingIsLost() throws {
        for template in ExportJob.Template.allCases {
            var options = ExportJob.Options()
            options.template = template; options.title = "A <title> & more"; options.showsTitle = true
            let job = Fixture.snapshot(options: options)
            let parts = try parts(try WordExport.data(for: job))
            for (path, data) in parts where path.hasSuffix(".xml") || path.hasSuffix(".rels") { _ = try read(data) }
            let body = try read(try XCTUnwrap(parts["word/document.xml"]))
            for word in ["change of mind", "javascript", "survive", "veryveryverylong", "Third depth", "indented code", "blue | black", "日本語の文章", "مرحبا", "Raw HTML is printed", "without a line break", "[Image: This picture is missing]"] where word != "javascript" {
                XCTAssertTrue(body.text.contains(word), word)
            }
            XCTAssertEqual(body.elements["w:tbl"], 1)
            XCTAssertEqual(body.elements["w:tr"], 4)
            XCTAssertEqual(body.elements["w:footnoteReference"], 2)
            XCTAssertEqual(body.elements["pic:pic"], 2)
            XCTAssertEqual(parts.keys.filter { $0.hasPrefix("word/media/") }.count, 1)
            XCTAssertTrue(try read(try XCTUnwrap(parts["word/footnotes.xml"])).text.contains("A longer note"))
            let links = String(decoding: try XCTUnwrap(parts["word/_rels/document.xml.rels"]), as: UTF8.self)
            XCTAssertFalse(links.contains("javascript"))
            XCTAssertTrue(links.contains("https://example.com/path?a=1&amp;b=2"))
        }
    }

    func testSameInputGivesTheSameFile() throws {
        let job = Fixture.snapshot(), date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(try WordExport.data(for: job, createdAt: date), try WordExport.data(for: job, createdAt: date))
    }

    func testControlCharactersAndEmptyTextStayValid() throws {
        for text in ["", "a\u{1}b\u{FFFF}c", "| a |\n|---|\n| b |", "- \n- x", "1. # Heading in a list"] {
            let parts = try parts(try WordExport.data(for: Fixture.snapshot(text)))
            _ = try read(try XCTUnwrap(parts["word/document.xml"]))
        }
    }

    func testImageSizesAreReadAndLimited() throws {
        let info = try XCTUnwrap(ImageInfo(Fixture.square))
        XCTAssertEqual([info.width, info.height], [64, 48])
        XCTAssertNil(ImageInfo(Data("not an image".utf8)))
        XCTAssertEqual(info.fitted(width: 16, height: 100).height, 12)
    }

    /// Leaves files for other programs to open: `NW_EXPORT_OUT=folder swift test`.
    func testWritesSamplesWhenAsked() throws {
        guard let folder = ProcessInfo.processInfo.environment["NW_EXPORT_OUT"] else { throw XCTSkip("NW_EXPORT_OUT is not set") }
        for template in ExportJob.Template.allCases {
            var options = ExportJob.Options(); options.template = template
            try WordExport.data(for: Fixture.snapshot(options: options)).write(to: URL(filePath: folder).appending(path: "\(template.rawValue).docx"))
        }
    }
}

import Foundation
import WriterFoundation
import XCTest
import ZIPFoundation
@testable import WriterExport

final class ArchiveTests: XCTestCase {
    private let text = Data("# Café\n\n![x](My%20Text.assets/a.png)\r\n\u{FEFF}end".utf8)
    private var archive: DocumentArchive { DocumentArchive(title: "Café: a/b", source: text, images: ["My Text.assets/a.png": Fixture.square], writingRecord: Data("<html></html>".utf8)) }

    private func zip(_ entries: [(String, Entry.EntryType, Data)]) throws -> Data {
        let archive = try Archive(accessMode: .create)
        for (path, type, data) in entries {
            try archive.addEntry(with: path, type: type, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { data.subdata(in: Int($0)..<Int($0) + $1) }
        }
        return try XCTUnwrap(archive.data)
    }

    func testRoundTripKeepsEveryByte() throws {
        let opened = try DocumentArchive(data: archive.data())
        XCTAssertEqual(opened, archive)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try opened.restore(to: folder, name: "My Text")
        XCTAssertEqual(try Data(contentsOf: file), text)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("My Text.assets/a.png")), Fixture.square)
        XCTAssertThrowsError(try opened.restore(to: folder, name: "My Text"), "An existing folder is never written into")
        XCTAssertEqual(try Data(contentsOf: file), text)
    }

    func testArchiveHoldsOnlyWhatItSays() throws {
        let files = try ZipFiles.unpack(archive.data())
        XCTAssertEqual(Set(files.keys), ["source.md", "My Text.assets/a.png", "writing-record.html", "manifest.json", "README.txt"])
    }

    func testUnsafeArchivesAreRefused() throws {
        for path in ["../evil.md", "/etc/evil", "a/../../evil", "a\\b", "a//b", "./a", "C:evil"] {
            XCTAssertThrowsError(try ZipFiles.unpack(zip([(path, .file, text)])), path) { XCTAssertEqual($0 as? ArchiveError, .unsafePath, path) }
        }
        XCTAssertThrowsError(try ZipFiles.unpack(zip([("link", .symlink, Data("/etc/passwd".utf8))]))) { XCTAssertEqual($0 as? ArchiveError, .unsafePath) }
        for pair in [("a.md", "a.md"), ("a.md", "A.md"), ("caf\u{e9}", "cafe\u{301}")] {
            XCTAssertThrowsError(try ZipFiles.unpack(zip([(pair.0, .file, text), (pair.1, .file, text)]))) { XCTAssertEqual($0 as? ArchiveError, .unsafePath) }
        }
        XCTAssertThrowsError(try ZipFiles.unpack(zip((0...4096).map { ("f\($0)", .file, Data()) }))) { XCTAssertEqual($0 as? ArchiveError, .tooLarge) }
        XCTAssertThrowsError(try ZipFiles.unpack(Data("not a zip".utf8))) { XCTAssertEqual($0 as? ArchiveError, .notAnArchive) }
    }

    func testDecompressionBombsAreRefused() throws {
        let bomb = try zip([("source.md", .file, Data(count: 5_000_000))])
        XCTAssertThrowsError(try ZipFiles.unpack(bomb, maximumOutput: 1_000_000)) { XCTAssertEqual($0 as? ArchiveError, .tooLarge) }
        XCTAssertThrowsError(try ZipFiles.unpack(bomb, maximumRatio: 20)) { XCTAssertEqual($0 as? ArchiveError, .tooLarge) }
    }

    func testChangedOrAddedFilesAreNoticed() throws {
        var files = try ZipFiles.unpack(archive.data())
        files["source.md"] = Data("other".utf8)
        XCTAssertThrowsError(try DocumentArchive(data: zip(files.map { ($0.key, .file, $0.value) }))) { XCTAssertEqual($0 as? ArchiveError, .altered) }
        files["source.md"] = text; files["run.command"] = Data("rm".utf8)
        XCTAssertThrowsError(try DocumentArchive(data: zip(files.map { ($0.key, .file, $0.value) }))) { XCTAssertEqual($0 as? ArchiveError, .altered) }
        let program = DocumentArchive(title: "x", source: text, images: ["a.assets/run.command": Data("rm".utf8)])
        XCTAssertThrowsError(try DocumentArchive(data: program.data())) { XCTAssertEqual($0 as? ArchiveError, .altered) }
        XCTAssertThrowsError(try DocumentArchive(title: "x", source: text, images: ["../a.png": Fixture.square]).data())
        XCTAssertThrowsError(try DocumentArchive(title: "x", source: text, images: ["Source.md": Fixture.square]).data())
    }

    func testPrivateHistoryNeedsItsOwnKey() throws {
        let start = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data("secret".utf8))
        let end = try SourceSnapshot(documentID: start.documentID, revision: Revision(1), utf8: Data("open".utf8))
        let record = LocalEditRecord(epochID: CaptureEpochID(), revision: Revision(0), range: try ByteRange(lowerBound: 0, upperBound: 6), deleted: Data("secret".utf8),
                                     inserted: Data("open".utf8), originCategory: .directNativeInput, postDigest: end.digest, recordedAtEpochSeconds: 1_700_000_000.25)
        let zip = try PrivateHistoryExport(title: "T", source: end, records: [record], gaps: [], annotations: []).archive()
        let sealed = try PrivateFile.seal(zip), again = try PrivateFile.seal(zip)
        XCTAssertNotEqual(sealed.key, again.key)
        XCTAssertEqual(sealed.key.count, 43)
        XCTAssertTrue(sealed.file.starts(with: Data("NWPRIVATE1\n".utf8)))
        XCTAssertNil(sealed.file.range(of: Data("source.md".utf8)))
        XCTAssertEqual(try PrivateFile.open(sealed.file, key: " \(sealed.key)\n"), zip)
        let history = try XCTUnwrap(ZipFiles.unpack(zip)["history.json"])
        XCTAssertTrue(String(decoding: history, as: UTF8.self).contains("\"deleted\" : \"secret\""))

        XCTAssertThrowsError(try PrivateFile.open(sealed.file, key: again.key)) { XCTAssertEqual($0 as? ArchiveError, .wrongKey) }
        for key in ["", "abc", sealed.key + "=", String(sealed.key.dropLast()), "é" + sealed.key.dropFirst()] { XCTAssertThrowsError(try PrivateFile.open(sealed.file, key: key), key) }
        for index in [12, 30, sealed.file.count - 1] {
            var changed = sealed.file; changed[index] ^= 1
            XCTAssertThrowsError(try PrivateFile.open(changed, key: sealed.key))
        }
        XCTAssertThrowsError(try PrivateFile.open(sealed.file.dropLast(), key: sealed.key))
        XCTAssertThrowsError(try PrivateFile.open(sealed.file.prefix(20), key: sealed.key)) { XCTAssertEqual($0 as? ArchiveError, .damaged) }
        XCTAssertThrowsError(try PrivateFile.open(zip, key: sealed.key)) { XCTAssertEqual($0 as? ArchiveError, .notAnArchive) }
    }

    func testVeryRepetitiveTextStillOpens() throws {
        let source = try SourceSnapshot(documentID: DocumentID(), revision: Revision(1), utf8: Data(String(repeating: "la ", count: 900_000).utf8))
        let zip = try PrivateHistoryExport(title: "T", source: source, records: [], gaps: [], annotations: []).archive()
        let sealed = try PrivateFile.seal(zip)
        XCTAssertEqual(try PrivateFile.open(sealed.file, key: sealed.key), zip)
    }

    func testAPrivateFileMayNotHideABomb() throws {
        let sealed = try PrivateFile.seal(zip([("history.json", .file, Data(count: 5_000_000))]))
        XCTAssertThrowsError(try PrivateFile.open(sealed.file, key: sealed.key)) { XCTAssertEqual($0 as? ArchiveError, .tooLarge) }
    }
}

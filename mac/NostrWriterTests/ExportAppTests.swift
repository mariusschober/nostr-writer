import AppKit
import PDFKit
import WriterExport
import WriterFoundation
import WriterStorage
import XCTest

/// Preview and archives with a real document and real files.
@MainActor
final class ExportAppTests: XCTestCase {
    private let suite = "com.mariusschober.nostrwriter.tests.export"
    private var root: URL!

    override func setUp() async throws {
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)?.set("off", forKey: "recordingChoice")
        root = FileManager.default.temporaryDirectory.appending(path: "writer-export-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
        try? FileManager.default.removeItem(at: root)
    }

    private func document(_ text: String, desk: WriterDesk) async throws -> WriterDocument {
        let document = try WriterDocument.forTests(desk: desk)
        let snapshot = try XCTUnwrap(document.sessionSnapshot)
        try document.applyObserved(EditCommand(id: UUID(), expectedRevision: snapshot.revision, range: try ByteRange(lowerBound: 0, upperBound: 0),
            replacement: Data(text.utf8), origin: .pasteExternal, undoGroup: UUID()), capture: .observed)
        return document
    }

    func testPreviewFollowsTheTextAndRemembersItsSettings() async throws {
        _ = NSApplication.shared
        let desk = WriterDesk.forTests(root.appending(path: "desk"))
        let document = try await document("# First\n\nSome text.", desk: desk)
        let before = document.sourceBytes
        let model = ExportPreviewModel(document: document)
        model.start()
        let isReady = await model.settled()
        XCTAssertTrue(isReady)
        XCTAssertEqual(model.pages?.pageCount, 1)
        XCTAssertEqual(PDFDocument(data: try XCTUnwrap(model.pdf))?.string, model.pages?.string)

        let snapshot = try XCTUnwrap(document.sessionSnapshot)
        try document.applyObserved(EditCommand(id: UUID(), expectedRevision: snapshot.revision, range: try ByteRange(lowerBound: snapshot.byteCount, upperBound: snapshot.byteCount),
            replacement: Data(" Changed later.".utf8), origin: .directNativeInput, undoGroup: UUID()), capture: .observed)
        model.sourceChanged(to: document.sessionSnapshot)
        XCTAssertTrue(model.isStale, "Old pages are never offered as current")
        let isReadyAgain = await model.settled()
        XCTAssertTrue(isReadyAgain)
        XCTAssertTrue(try XCTUnwrap(model.pages?.string).contains("Changed later."))
        XCTAssertNotEqual(document.sourceBytes, before)

        let written = document.sourceBytes
        model.options.template = .manuscript; model.options.paper = .letter
        _ = await model.settled()
        XCTAssertEqual(model.pages?.page(at: 0)?.bounds(for: .mediaBox).width, 612)
        XCTAssertEqual(document.sourceBytes, written, "Settings never touch the text")

        _ = await document.saveNow()
        let id = try XCTUnwrap(document.sessionSnapshot?.documentID.rawValue)
        let saved = try JSONDecoder().decode(ExportJob.Options.self, from: XCTUnwrap(desk.note(id).exportOptions))
        XCTAssertEqual(saved, model.options)
        document.close()
    }

    func testCancelledPreviewLeavesNothingBehind() async throws {
        _ = NSApplication.shared
        let document = try await document(String(repeating: "Many words in a long text. ", count: 20_000), desk: .forTests(root.appending(path: "desk")))
        let model = ExportPreviewModel(document: document)
        model.start()
        while !model.isRendering { await Task.yield() }
        model.cancel()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(model.isRendering); XCTAssertNil(model.pages); XCTAssertNil(model.pdf)
        document.close()
    }

    func testFailedExportKeepsTheOldFile() async throws {
        let folder = root.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let file = folder.appending(path: "essay.pdf")
        try Data("old".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        do { try await ExportedFile.write(Data("new".utf8), to: file); XCTFail("The folder can't be written to") } catch {}
        XCTAssertEqual(try Data(contentsOf: file), Data("old".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["essay.pdf"])
    }

    func testRestoringAnArchiveNeverTouchesAnExistingFolder() throws {
        let archive = DocumentArchive(title: "My/Essay", source: Data("text".utf8))
        let first = try ArchiveOpening.restore(archive, into: root), second = try ArchiveOpening.restore(archive, into: root)
        XCTAssertEqual(first.lastPathComponent, "My-Essay.md")
        XCTAssertEqual(second.deletingLastPathComponent().lastPathComponent, "My-Essay 2")
        XCTAssertEqual(try Data(contentsOf: first), try Data(contentsOf: second))
    }
}

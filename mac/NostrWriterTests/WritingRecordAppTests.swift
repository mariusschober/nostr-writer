import AppKit
import WriterFoundation
import WriterStorage
import XCTest

/// The writing record of a real document: from the first untitled words, over
/// the first save, to a later day with the reopened file.
@MainActor
final class WritingRecordAppTests: XCTestCase {
    private let suite = "com.mariusschober.nostrwriter.tests.record"
    private var root: URL!

    override func setUp() async throws {
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        root = FileManager.default.temporaryDirectory.appending(path: "writer-record-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
        try? FileManager.default.removeItem(at: root)
    }

    private func append(_ text: String, to document: WriterDocument, as origin: EditOrigin, capture: CaptureCompleteness = .observed) throws {
        let snapshot = try XCTUnwrap(document.sessionSnapshot)
        try document.applyObserved(EditCommand(id: UUID(), expectedRevision: snapshot.revision,
            range: try ByteRange(lowerBound: snapshot.byteCount, upperBound: snapshot.byteCount),
            replacement: Data(text.utf8), origin: origin, undoGroup: UUID()), capture: capture)
    }

    private func waitUntilObserving(_ document: WriterDocument) async throws {
        for _ in 0..<200 where document.recordingState != .observing { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(document.recordingState, .observing)
    }

    func testRecordSpansFirstSaveAndReopening() async throws {
        _ = NSApplication.shared
        let key = SyntheticNativeRecoveryKey()
        let journal = try HistoryJournal(configuration: .init(databaseURL: root.appending(path: "history.sqlite")), keyProvider: key)
        let folder = root.appending(path: "desk", directoryHint: .isDirectory)
        let desk = WriterDesk(folder: folder, ownHome: folder.appending(path: "Documents"), shelf: MemoryShelf(), history: HistoryKeeper(journal: journal))
        let document = WriterDocument()
        document.desk = desk
        document.fileType = "net.daringfireball.markdown"
        document.consent.choose(.requested)
        document.makeWindowControllers()
        // Before the journal is open: these first characters must not get lost.
        try append("First words", to: document, as: .directNativeInput)
        try await waitUntilObserving(document)
        let id = document.sessionSnapshot?.documentID
        try append(" pasted", to: document, as: .pasteExternal)
        let file = root.appending(path: "essay.md")
        try await document.save(to: file, ofType: "net.daringfireball.markdown", for: .saveAsOperation)
        XCTAssertEqual(document.sessionSnapshot?.documentID, id, "the first save keeps the text's identity")
        try append(" more", to: document, as: .directNativeInput)
        try append("?", to: document, as: .directNativeInput, capture: .gap(CaptureGapReason.opaqueInput.rawValue))
        let made = try await document.writingRecord()
        let first = try XCTUnwrap(made)
        XCTAssertEqual(first.composition, [.typed: 16, .pasted: 7, .unknown: 1])
        XCTAssertTrue(first.isContinuous)
        try await document.save(to: file, ofType: "net.daringfireball.markdown", for: .saveOperation)
        document.close()

        let reopened = try WriterDocument.opening(file, desk: desk)
        try await waitUntilObserving(reopened)
        XCTAssertEqual(reopened.sessionSnapshot?.documentID, id)
        try append(" again", to: reopened, as: .directNativeInput)
        let remade = try await reopened.writingRecord()
        let second = try XCTUnwrap(remade)
        XCTAssertEqual(second.composition, [.typed: 22, .pasted: 7, .unknown: 1])
        XCTAssertTrue(second.isContinuous)

        // A second document made with Save As can still show where it came from.
        try await reopened.save(to: root.appending(path: "copy.md"), ofType: "net.daringfireball.markdown", for: .saveAsOperation)
        XCTAssertNotEqual(reopened.sessionSnapshot?.documentID, id)
        try await waitUntilObserving(reopened)
        try append("!", to: reopened, as: .directNativeInput)
        let copied = try await reopened.writingRecord()
        XCTAssertEqual(copied?.composition, [.typed: 23, .pasted: 7, .unknown: 1])
        reopened.close()
    }

    /// What was typed a moment before the window closed, or before the app quit,
    /// is in the history the next day. Even when the journal had not opened yet.
    func testTheLastWordsReachTheHistory() async throws {
        _ = NSApplication.shared
        for quits in [false, true] {
            for waits in [false, true] {
                let folder = root.appending(path: "\(quits)-\(waits)", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let key = SyntheticNativeRecoveryKey()
                let configuration = DocumentStoreConfiguration(databaseURL: folder.appending(path: "history.sqlite"))
                let desk = WriterDesk(folder: folder, ownHome: folder.appending(path: "Documents"), shelf: MemoryShelf(),
                                      history: HistoryKeeper(journal: try HistoryJournal(configuration: configuration, keyProvider: key)))
                let document = WriterDocument()
                document.desk = desk
                document.fileType = "net.daringfireball.markdown"
                document.consent.choose(.requested)
                document.makeWindowControllers()
                if waits { try await waitUntilObserving(document) }
                try append("The last", to: document, as: .directNativeInput)
                try append(" words.", to: document, as: .directNativeInput)
                let id = try XCTUnwrap(document.sessionSnapshot?.documentID)
                document.close()
                if quits { await AppDelegate.finish(desk) } else { await desk.history.close() }

                let journal = try HistoryJournal(configuration: configuration, keyProvider: key)
                let words = try await journal.records(documentID: id).map { String(decoding: $0.record.inserted, as: UTF8.self) }
                XCTAssertEqual(words, ["The last", " words."], "quits \(quits), waits \(waits)")
                let gaps = try await journal.gaps(documentID: id), open = try await journal.openEpoch(documentID: id)
                XCTAssertEqual(gaps.last?.reason, .boundaryClose)
                XCTAssertNil(open)
                await journal.close()
            }
        }
    }
}

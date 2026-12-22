import Foundation
import XCTest
@testable import WriterFoundation

final class WritingRecordTests: XCTestCase {
    /// Performs edits the way the app does and keeps their records.
    private struct Writer {
        var text = SourceSnapshot.make("")
        var records: [LocalEditRecord] = []
        var clock = 1_800_000_000.0
        var epoch = CaptureEpochID()

        mutating func edit(_ lower: Int, _ upper: Int, _ new: String, _ origin: EditOriginCategory = .directNativeInput,
                           kind: AssistanceKind? = nil, after seconds: Double = 1, recorded: Bool = true) throws {
            clock += seconds
            var bytes = text.utf8
            let deleted = bytes.subdata(in: lower..<upper)
            bytes.replaceSubrange(lower..<upper, with: Data(new.utf8))
            let post = try SourceSnapshot(documentID: text.documentID, revision: text.revision.next!, utf8: bytes)
            if recorded {
                records.append(LocalEditRecord(epochID: epoch, revision: text.revision, range: try ByteRange(lowerBound: lower, upperBound: upper),
                                               deleted: deleted, inserted: Data(new.utf8), originCategory: origin, assistanceKind: kind,
                                               postDigest: post.digest, recordedAtEpochSeconds: clock))
            }
            text = post
        }
        func record(gaps: [CaptureGap] = [], annotations: [SourceAnnotation] = []) -> WritingRecord {
            WritingRecord(title: "T", source: text, records: records, gaps: gaps, annotations: annotations, createdAt: Date(timeIntervalSince1970: clock))
        }
    }

    func testTypedPastedAndDictatedCharactersAreToldApart() throws {
        var writer = Writer()
        try writer.edit(0, 0, "Hello ")
        try writer.edit(6, 6, "wörld", .pasteExternal)
        try writer.edit(12, 12, " again", .assistance, kind: .dictation)
        let record = writer.record()
        XCTAssertEqual(record.composition, [.typed: 6, .pasted: 5, .dictated: 6])
        XCTAssertEqual(record.composition.values.reduce(0, +), record.characters)
        XCTAssertEqual(record.charactersPasted, 5)
        XCTAssertTrue(record.isContinuous)
        XCTAssertTrue(record.describes(writer.text))
    }

    func testPastedTextStaysPastedThroughCutUndoAndCopy() throws {
        var writer = Writer()
        try writer.edit(0, 0, "own ")
        try writer.edit(4, 4, "foreign", .pasteExternal)
        try writer.edit(4, 11, "", .cut)
        try writer.edit(0, 0, "foreign", .internalMove)
        XCTAssertEqual(writer.record().composition, [.typed: 4, .pasted: 7])
        try writer.edit(11, 11, "foreign", .internalCopy)
        XCTAssertEqual(writer.record().composition, [.typed: 4, .pasted: 14])
        try writer.edit(0, 18, "", .directNativeInput)
        try writer.edit(0, 0, "foreignown foreign", .undo)
        XCTAssertEqual(writer.record().composition, [.typed: 4, .pasted: 14])
    }

    func testUnidentifiedWholeDocumentChangeOnlyClaimsWhatChanged() throws {
        var writer = Writer()
        try writer.edit(0, 0, "one two three")
        try writer.edit(0, 13, "one TWO three", .unknown)
        XCTAssertEqual(writer.record().composition, [.typed: 10, .unknown: 3])
        XCTAssertFalse(writer.record().notes.isEmpty)
    }

    func testUnrecordedChangeMakesOlderTextUnknownInsteadOfTyped() throws {
        var writer = Writer()
        try writer.edit(0, 0, "typed while recording")
        try writer.edit(0, 0, "secretly ", recorded: false)
        writer.epoch = CaptureEpochID()
        try writer.edit(0, 0, "new ")
        let record = writer.record()
        XCTAssertEqual(record.composition, [.typed: 4, .beforeRecording: 30])
        XCTAssertFalse(record.isContinuous)
        XCTAssertEqual(record.edits, 1)
    }

    func testReopeningTheSameTextKeepsTheChainAndCountsSessions() throws {
        var writer = Writer()
        try writer.edit(0, 0, "monday")
        writer.epoch = CaptureEpochID()
        writer.text = try SourceSnapshot(documentID: writer.text.documentID, revision: Revision(40), utf8: writer.text.utf8)
        try writer.edit(6, 6, " tuesday", after: 86_400)
        try writer.edit(14, 14, "!", after: 60)
        try writer.edit(15, 15, "!", after: 600)
        let record = writer.record(gaps: [.init(reason: .userPaused, revision: Revision(1), recordedAtEpochSeconds: 1_800_000_100),
                                          .init(reason: .boundaryClose, revision: Revision(1), recordedAtEpochSeconds: 1_800_000_101)])
        XCTAssertTrue(record.isContinuous)
        XCTAssertEqual(record.sessions.count, 2)
        XCTAssertEqual(record.activeSeconds, 60)
        XCTAssertEqual(record.interruptions, 1)
    }

    func testForgedOrMissingRecordsNeverRaiseTheTypedShare() throws {
        var writer = Writer()
        try writer.edit(0, 0, "pasted text", .pasteExternal)
        try writer.edit(11, 11, " typed")
        writer.records.removeFirst()
        XCTAssertEqual(writer.record().composition, [.typed: 6, .beforeRecording: 11])
        writer.records = []
        XCTAssertEqual(writer.record().composition, [.beforeRecording: 17])
        XCTAssertEqual(writer.record().summary, "Nothing was recorded for this version of the text.")
    }

    func testPageCarriesTheDataAndEscapesTheText() throws {
        var writer = Writer()
        try writer.edit(0, 0, "Words </script> & more")
        let annotation = SourceAnnotation(kind: .quotation, range: try ByteRange(lowerBound: 0, upperBound: 5), description: "</script><b>x", url: nil, revision: writer.text.revision)
        var record = writer.record(annotations: [annotation])
        record.title = "<script>alert(1)</script>"
        let page = try record.html()
        XCTAssertEqual(try WritingRecord(html: page), record)
        let text = String(decoding: page, as: UTF8.self)
        XCTAssertFalse(text.contains("<script>alert"))
        XCTAssertFalse(text.contains("Words"), "the record never contains the text itself")
        XCTAssertTrue(text.contains("does not prove that a human wrote it"))
        XCTAssertThrowsError(try WritingRecord(html: Data("<html></html>".utf8)))
    }

    func testSmallRemaindersAreNotRoundedAway() {
        XCTAssertEqual(WritingRecord.percent(0.998), "more than 99%")
        XCTAssertEqual(WritingRecord.percent(0.002), "less than 1%")
        XCTAssertEqual(WritingRecord.percent(1), "100%")
    }

    func testLongDocumentStaysFast() throws {
        var writer = Writer()
        try writer.edit(0, 0, String(repeating: "word ", count: 20_000))
        for index in 0..<3_000 { try writer.edit(index * 7, index * 7 + 1, "x") }
        let start = Date()
        XCTAssertEqual(writer.record().share(.typed), 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}

private extension SourceSnapshot {
    static func make(_ text: String) -> SourceSnapshot { try! SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data(text.utf8)) }
}

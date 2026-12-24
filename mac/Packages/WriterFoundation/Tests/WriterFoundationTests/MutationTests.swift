import XCTest
@testable import WriterFoundation

final class MutationTests: XCTestCase {
    func testSlicedDataUsesDocumentRelativeByteOffsets() throws {
        let sliced = Data("prefixé!".utf8).dropFirst(6)
        XCTAssertEqual(sliced.startIndex, 6)
        let source = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: sliced)
        XCTAssertEqual(source.utf8.startIndex, 0)
        XCTAssertEqual(source.utf8, Data("é!".utf8))
        let command = EditCommand(id: UUID(), expectedRevision: source.revision,
            range: try ByteRange(lowerBound: 0, upperBound: 2), replacement: Data("e".utf8),
            origin: .unknown, undoGroup: UUID())
        let receipt = try command.applying(to: source, completeness: .recordingOff)
        XCTAssertEqual(receipt.deleted, Data("é".utf8))
        XCTAssertEqual(receipt.post.utf8, Data("e!".utf8))
    }
    func testMutationRejectsStaleRevisionAndPreservesExactDeletedBytes() throws {
        let original = try SourceSnapshot(documentID: DocumentID(), revision: Revision(8), utf8: Data("a e\u{301}\r\n".utf8))
        let command = EditCommand(id: UUID(), expectedRevision: original.revision,
                                  range: try ByteRange(lowerBound: 2, upperBound: 5), replacement: Data("é".utf8),
                                  origin: .knownAssistance(.spelling), undoGroup: UUID())
        let receipt = try command.applying(to: original, completeness: .descriptiveOnly)
        XCTAssertEqual(receipt.deleted, Data("e\u{301}".utf8))
        XCTAssertEqual(receipt.post.utf8, Data("a é\r\n".utf8))
        XCTAssertEqual(receipt.post.revision, Revision(9))
        XCTAssertEqual(receipt.command.origin, .knownAssistance(.spelling))
        XCTAssertThrowsError(try command.applying(to: receipt.post, completeness: .observed))
        XCTAssertEqual(original.utf8, Data("a e\u{301}\r\n".utf8))
    }
    func testInvalidReplacementAndExhaustedRevisionFailWithoutMutation() throws {
        let original = try SourceSnapshot(documentID: DocumentID(), revision: Revision(UInt64.max), utf8: Data())
        let command = EditCommand(id: UUID(), expectedRevision: original.revision,
                                  range: try ByteRange(lowerBound: 0, upperBound: 0), replacement: Data([0xff]),
                                  origin: .pasteExternal, undoGroup: UUID())
        XCTAssertThrowsError(try command.applying(to: original, completeness: .recordingOff))
        let other = try SourceSnapshot(documentID: original.documentID, revision: Revision(0), utf8: Data())
        let invalid = EditCommand(id: UUID(), expectedRevision: other.revision, range: command.range,
                                  replacement: command.replacement, origin: .unknown, undoGroup: UUID())
        XCTAssertThrowsError(try invalid.applying(to: other, completeness: .gap("unsupported")))
    }

    /// The short way to the next revision gives the same as the strict one, and
    /// refuses to cut a character.
    func testTheNextRevisionEqualsOneMadeFromAllItsBytes() throws {
        let bits = ["a", "word ", "é", "e\u{301}", "👩‍💻", "我", "\r\n", "\u{FEFF}", ""]
        var dice = SystemRandomNumberGenerator()
        var source = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data("Größe 👍 und mehr\n".utf8))
        for _ in 0..<3_000 {
            let from = Int.random(in: 0...source.byteCount, using: &dice), to = min(source.byteCount, from + Int.random(in: 0...8, using: &dice))
            let words = Data(bits.randomElement(using: &dice)!.utf8), range = try ByteRange(lowerBound: from, upperBound: to)
            let command = EditCommand(id: UUID(), expectedRevision: source.revision, range: range, replacement: words, origin: .unknown, undoGroup: UUID())
            var expected = source.utf8
            expected.replaceSubrange(from..<to, with: words)
            guard (try? source.nativeRange(for: range)) != nil else {
                XCTAssertThrowsError(try command.applying(to: source, completeness: .recordingOff)); continue
            }
            let receipt = try command.applying(to: source, completeness: .recordingOff)
            let strict = try SourceSnapshot(documentID: source.documentID, revision: receipt.post.revision, utf8: expected)
            XCTAssertEqual(receipt.post, strict); XCTAssertEqual(receipt.post.digest, strict.digest)
            XCTAssertEqual(receipt.post.utf16Count, strict.utf16Count); XCTAssertEqual(receipt.deleted, source.utf8.subdata(in: from..<to))
            source = receipt.post
        }
    }

    func testSeveralChangesAreOneStretch() {
        let bits = ["", "x", "yz", "12345"]
        for _ in 0..<2_000 {
            let old = Array("the quick brown fox".utf16)
            var text = old, span: EditSpan?
            for _ in 0..<Int.random(in: 1...5) {
                let from = Int.random(in: 0...text.count), to = min(text.count, from + Int.random(in: 0...4)), put = Array(bits.randomElement()!.utf16)
                text.replaceSubrange(from..<to, with: put)
                let new = from..<(from + put.count), delta = put.count - (to - from)
                if span == nil { span = EditSpan(new, delta: delta) } else { span?.add(new, delta: delta) }
            }
            let one = span!
            var again = old
            again.replaceSubrange(one.start..<one.oldEnd, with: text[one.start..<one.newEnd])
            XCTAssertEqual(again, text)
        }
    }
}

import Foundation
import WriterFoundation
import XCTest
@testable import WriterNostr

final class SignedRecordTests: XCTestCase {
    private func record(_ text: String = "Hello </script> world", title: String = "A <b>title</b>") throws -> WritingRecord {
        let start = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data())
        let end = try SourceSnapshot(documentID: start.documentID, revision: Revision(1), utf8: Data(text.utf8))
        let edit = LocalEditRecord(epochID: CaptureEpochID(), revision: Revision(0), range: try ByteRange(lowerBound: 0, upperBound: 0), deleted: Data(), inserted: end.utf8,
                                   originCategory: .directNativeInput, postDigest: end.digest, recordedAtEpochSeconds: 1_800_000_000)
        return WritingRecord(title: title, source: end, records: [edit], gaps: [], annotations: [], createdAt: Date(timeIntervalSince1970: 1_800_000_100))
    }

    func testSignatureCoversExactlyTheDataInTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = try NostrIdentityVault(folder: DurableFolder(folder), keys: MemoryKeyStore())
        let identity = try await vault.add(.generate(), label: "")
        let record = try record()
        let html = try await SignedRecord.html(record, as: identity, vault: vault)
        let checked = try SignedRecord.check(html)
        XCTAssertEqual(checked.record, record)
        XCTAssertEqual(checked.verdict, .signed(npub: identity.npub))
        XCTAssertEqual(try SignedRecord.check(record.html()).verdict, .unsigned)

        let text = String(decoding: html, as: UTF8.self)
        let raised = text.replacingOccurrences(of: "\"characters\" : \(record.characters)", with: "\"characters\" : 9999")
        XCTAssertNotEqual(raised, text)
        XCTAssertEqual(try SignedRecord.check(Data(raised.utf8)).verdict, .invalid)

        // A signature taken from another record doesn't carry over.
        let other = try await vault.sign(SignedRecord.event(for: self.record("Other").data(), sourceSHA256: record.sourceSHA256, author: identity.publicKey, createdAt: Date()), as: identity.id)
        XCTAssertEqual(try SignedRecord.check(record.html(signature: .init(event: other.json, signer: identity.npub))).verdict, .invalid)
        XCTAssertEqual(try SignedRecord.check(record.html(signature: .init(event: "{}", signer: identity.npub))).verdict, .invalid)
    }

    func testADamagedRecordNeverKeepsItsSignature() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = try NostrIdentityVault(folder: DurableFolder(folder), keys: MemoryKeyStore())
        let identity = try await vault.add(.generate(), label: "")
        let record = try record(), html = try await SignedRecord.html(record, as: identity, vault: vault)
        // Every byte in turn, so no part of the file is left out.
        for place in html.indices {
            var damaged = html
            damaged[place] ^= 1
            guard let checked = try? SignedRecord.check(damaged), case .signed(let signer) = checked.verdict else { continue }
            XCTAssertEqual(checked.record, record, "byte \(place)")
            XCTAssertEqual(signer, identity.npub, "byte \(place)")
        }
        for length in stride(from: 0, to: html.count, by: 37) { _ = try? SignedRecord.check(html.prefix(length)) }
    }

    func testReadOnlyIdentityCannotSign() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let vault = try NostrIdentityVault(folder: DurableFolder(folder), keys: MemoryKeyStore())
        let identity = try await vault.addReadOnly(NostrSecretKey.generate().publicKey, label: "")
        do { _ = try await SignedRecord.html(record(), as: identity, vault: vault); XCTFail("There is no key to sign with") }
        catch { XCTAssertEqual(error as? NostrKeyAccessError, .readOnly) }
    }
}

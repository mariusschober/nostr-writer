#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import WriterFoundation

/// The complete private history of a text, deleted words and times included.
/// It only ever leaves the app encrypted, with a key that is handed over separately.
public struct PrivateHistoryExport: Sendable {
    public let title: String
    public let source: SourceSnapshot
    public let records: [LocalEditRecord]
    public let gaps: [CaptureGap]
    public let annotations: [SourceAnnotation]

    public init(title: String, source: SourceSnapshot, records: [LocalEditRecord], gaps: [CaptureGap], annotations: [SourceAnnotation]) {
        self.title = title; self.source = source; self.records = records; self.gaps = gaps; self.annotations = annotations
    }

    private struct History: Encodable {
        struct Edit: Encodable { var revision: UInt64, time: String, from: Int, to: Int, deleted: String, inserted: String, origin: String, assistance: String?, resultSHA256: String }
        struct Gap: Encodable { var revision: UInt64, time: String, reason: String }
        struct Mark: Encodable { var kind: String, from: Int, to: Int, revision: UInt64, description: String, url: String?, isStale: Bool }
        var format = "nostr-writer-history", version = 1
        var title: String, edits: [Edit], gaps: [Gap], marks: [Mark]
    }

    /// The ZIP that `PrivateFile` encrypts.
    public func archive(createdAt: Date = Date()) throws -> Data {
        let dates = ISO8601DateFormatter(); dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func time(_ seconds: Double) -> String { dates.string(from: Date(timeIntervalSince1970: seconds)) }
        let history = History(title: title, edits: records.map {
            .init(revision: $0.revision.rawValue, time: time($0.recordedAtEpochSeconds), from: $0.range.lowerBound, to: $0.range.upperBound,
                  deleted: String(decoding: $0.deleted, as: UTF8.self), inserted: String(decoding: $0.inserted, as: UTF8.self),
                  origin: $0.originCategory.rawValue, assistance: $0.assistanceKind?.rawValue, resultSHA256: $0.postDigest.hex)
        }, gaps: gaps.map { .init(revision: $0.revision.rawValue, time: time($0.recordedAtEpochSeconds), reason: $0.reason.rawValue) },
           marks: annotations.map { .init(kind: $0.kind.rawValue, from: $0.range.lowerBound, to: $0.range.upperBound, revision: $0.revision.rawValue, description: $0.description, url: $0.url, isStale: $0.isStale) })
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let about = """
        Private writing history from Nostr Writer.

        source.md is the text as it stood when this was exported.
        history.json holds every recorded edit in order, with its time, the words that were deleted and the words that were added.
        Positions count bytes of UTF-8. This shows what the app observed. It is not a proof that a human wrote the text.

        """
        let files = [("source.md", source.utf8), ("history.json", try encoder.encode(history)), ("README.txt", Data(about.utf8))]
        let small = try ZipFiles.pack(files, date: createdAt)
        // Very repetitive text compresses so well that opening it would look like an attack.
        let isPlausible = files.reduce(0) { $0 + $1.1.count } <= small.count * ZipFiles.maximumRatio
        return isPlausible ? small : try ZipFiles.pack(files, date: createdAt, compressed: false)
    }
}

/// The `.nwprivate` container: a fixed header, a nonce, and AES-GCM over a ZIP.
public enum PrivateFile {
    static let header = Data("NWPRIVATE1\n".utf8)

    /// A new key every time. It is never stored; whoever loses it can't open the file.
    public static func seal(_ archive: Data) throws -> (file: Data, key: String) {
        let key = SymmetricKey(size: .bits256)
        guard archive.count <= ZipFiles.maximumInput - header.count - 28 else { throw ArchiveError.tooLarge }
        let box = try AES.GCM.seal(archive, using: key, nonce: AES.GCM.Nonce(), authenticating: header)
        guard let combined = box.combined else { throw ArchiveError.damaged }
        let text = key.withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return (header + combined, text)
    }

    /// Nothing inside is looked at until the whole file has proved genuine.
    public static func open(_ file: Data, key text: String) throws -> Data {
        guard file.count <= ZipFiles.maximumInput else { throw ArchiveError.tooLarge }
        guard file.starts(with: header) else { throw ArchiveError.notAnArchive }
        guard file.count >= header.count + 28 else { throw ArchiveError.damaged }
        let plain = text.filter { !$0.isWhitespace }
        let isBase64URL = plain.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
        guard plain.utf8.count == 43, isBase64URL,
              let key = Data(base64Encoded: plain.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="), key.count == 32 else { throw ArchiveError.wrongKey }
        let archive: Data
        do {
            archive = try AES.GCM.open(AES.GCM.SealedBox(combined: Data(file.dropFirst(header.count))), using: SymmetricKey(data: key), authenticating: header)
        } catch { throw ArchiveError.wrongKey }
        _ = try ZipFiles.unpack(archive, maximumOutput: 100 * 1024 * 1024, maximumRatio: ZipFiles.maximumRatio)
        return archive
    }
}

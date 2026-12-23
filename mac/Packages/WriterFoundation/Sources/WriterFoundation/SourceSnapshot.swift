import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Typed failures from exact-source snapshot construction.
public enum SourceSnapshotError: Error, Equatable, Sendable {
    /// The supplied bytes are not well-formed UTF-8. `byteOffset` is the index of
    /// the first byte that cannot begin or continue a valid scalar.
    case invalidUTF8(byteOffset: Int)
}

extension SourceSnapshotError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidUTF8(let byteOffset):
            return "Source bytes are not valid UTF-8 (first invalid byte at offset \(byteOffset))."
        }
    }
}

/// An immutable, exactly identified revision of one document's source bytes.
///
/// The snapshot stores the bytes as supplied. It never re-encodes, trims,
/// line-ending-normalises or Unicode-normalises them, so two spellings of the
/// same visible text stay distinct values with distinct digests. Content
/// identity is `utf8` byte equality; Swift's canonically
/// equivalent `String ==` is deliberately not used anywhere in this type.
public struct SourceSnapshot: Hashable, Sendable {

    /// Stable document identity this revision belongs to.
    public let documentID: DocumentID

    /// Monotonic revision of the source within the document session.
    public let revision: Revision

    /// Exact UTF-8 source bytes as supplied.
    public let utf8: Data

    /// SHA-256 over `utf8`. Always exactly 32 bytes. Worked out when somebody
    /// asks for the first time, because most revisions live for one keystroke.
    public var digest: Data { digestOnce.value(of: utf8) }
    private let digestOnce: DigestOnce

    /// Number of UTF-16 code units in the source. Counted once, because the
    /// editor asks for it on every keystroke.
    public let utf16Count: Int

    /// Creates a snapshot after strict UTF-8 validation. For everything that
    /// comes from outside.
    ///
    /// Throws ``SourceSnapshotError/invalidUTF8(byteOffset:)`` if the bytes are
    /// not well-formed UTF-8. Overlong encodings, surrogate code points and
    /// scalars above U+10FFFF are rejected; noncharacters and unassigned code
    /// points are accepted unchanged, as UTF-8 permits.
    public init(documentID: DocumentID, revision: Revision, utf8: Data) throws {
        if let invalidOffset = SourceSnapshot.firstInvalidUTF8Offset(in: utf8) {
            throw SourceSnapshotError.invalidUTF8(byteOffset: invalidOffset)
        }
        self.documentID = documentID
        self.revision = revision
        // Data slices may retain a nonzero startIndex; protocol offsets start at zero.
        self.utf8 = Data(utf8)
        self.digestOnce = DigestOnce()
        self.utf16Count = utf8.withUnsafeBytes { SourceSnapshot.utf16Count(in: $0, before: $0.count) }
    }

    /// The next revision: `source` with one part replaced. It reads only what
    /// changed, so an edit costs one copy of the text and nothing more.
    init(_ source: SourceSnapshot, revision: Revision, replacing range: ByteRange, with replacement: Data) throws {
        if let invalidOffset = SourceSnapshot.firstInvalidUTF8Offset(in: replacement) {
            throw SourceSnapshotError.invalidUTF8(byteOffset: invalidOffset)
        }
        let old = source.utf8
        guard range.upperBound <= old.count else { throw CoordinateError.outOfBounds(limit: old.count, requested: range.upperBound) }
        // The replacement must never complete or cut a character of the text.
        for edge in [range.lowerBound, range.upperBound] where edge < old.count && SourceSnapshot.isContinuation(old[edge]) {
            throw CoordinateError.notScalarAligned(offset: edge, encoding: .utf8)
        }
        var bytes = Data(capacity: old.count - (range.upperBound - range.lowerBound) + replacement.count)
        bytes.append(old[..<range.lowerBound]); bytes.append(replacement); bytes.append(old[range.upperBound...])
        documentID = source.documentID
        self.revision = revision
        utf8 = bytes
        digestOnce = DigestOnce()
        utf16Count = source.utf16Count - SourceSnapshot.utf16Count(of: old[range.lowerBound..<range.upperBound]) + SourceSnapshot.utf16Count(of: replacement)
    }

    /// The same words under another number.
    public func numbered(_ number: DocumentID) -> SourceSnapshot { SourceSnapshot(self, number: number) }

    private init(_ source: SourceSnapshot, number: DocumentID) {
        documentID = number; revision = source.revision; utf8 = source.utf8
        utf16Count = source.utf16Count; digestOnce = source.digestOnce
    }

    // The digest follows from the bytes and says nothing new.
    public static func == (one: SourceSnapshot, other: SourceSnapshot) -> Bool {
        one.revision == other.revision && one.documentID == other.documentID && one.utf8 == other.utf8
    }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(documentID); hasher.combine(revision); hasher.combine(utf8.count)
    }

    // MARK: - Digests

    private final class DigestOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var digest: Data?
        func value(of bytes: Data) -> Data {
            lock.withLock {
                if let digest { return digest }
                let fresh = SourceSnapshot.sha256(bytes)
                digest = fresh
                return fresh
            }
        }
    }

    /// SHA-256 of `data`, as 32 raw bytes.
    public static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    /// Lowercase hexadecimal rendering of `digest`.
    public var digestHex: String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Byte facts

    /// Exact number of source bytes.
    public var byteCount: Int { utf8.count }

    /// Number of UTF-8 bytes. Same as `byteCount`; named for protocol parity.
    public var utf8Count: Int { utf8.count }

    /// Number of Unicode scalars in the source.
    public var scalarCount: Int { string.unicodeScalars.count }

    /// The source text decoded from the exact stored bytes.
    ///
    /// Decoding is total because `utf8` was validated at construction. Do not use
    /// Swift string comparison for integrity; compare `utf8` or `digest`.
    public var string: String {
        String(decoding: utf8, as: UTF8.self)
    }

    // MARK: - Identity

    /// Byte-for-byte equality with another snapshot, ignoring identity metadata.
    public func hasIdenticalBytes(to other: SourceSnapshot) -> Bool {
        utf8 == other.utf8
    }

    // MARK: - Coordinate conversion

    /// Converts a half-open UTF-8 byte interval to the equivalent UTF-16 range.
    ///
    /// Both bounds must land on Unicode scalar boundaries. A bound inside a
    /// multibyte scalar is rejected rather than rounded, because a rounded
    /// selection would silently cover different bytes than the caller asked for.
    public func nativeRange(for byteRange: ByteRange) throws -> NativeRange {
        guard byteRange.upperBound <= utf8.count else {
            throw CoordinateError.outOfBounds(limit: utf8.count, requested: byteRange.upperBound)
        }
        guard let lower = utf16Offset(atUTF8Boundary: byteRange.lowerBound) else {
            throw CoordinateError.notScalarAligned(offset: byteRange.lowerBound, encoding: .utf8)
        }
        guard let upper = utf16Offset(atUTF8Boundary: byteRange.upperBound) else {
            throw CoordinateError.notScalarAligned(offset: byteRange.upperBound, encoding: .utf8)
        }
        return try NativeRange(location: lower, length: upper - lower)
    }

    /// Converts a UTF-16 range to the equivalent half-open UTF-8 byte interval.
    ///
    /// A range that starts or ends inside a surrogate pair is rejected, since no
    /// half-open byte interval corresponds to half a scalar.
    public func byteRange(for nativeRange: NativeRange) throws -> ByteRange {
        let limit = utf16Count
        guard nativeRange.upperBound <= limit else {
            throw CoordinateError.outOfBounds(limit: limit, requested: nativeRange.upperBound)
        }
        guard let lower = utf8Offset(atUTF16Boundary: nativeRange.lowerBound) else {
            throw CoordinateError.notScalarAligned(offset: nativeRange.lowerBound, encoding: .utf16)
        }
        guard let upper = utf8Offset(atUTF16Boundary: nativeRange.upperBound) else {
            throw CoordinateError.notScalarAligned(offset: nativeRange.upperBound, encoding: .utf16)
        }
        return try ByteRange(lowerBound: lower, upperBound: upper)
    }

    // MARK: - UTF-8 validation

    /// First byte offset that is not part of well-formed UTF-8, or `nil` when valid.
    ///
    /// This is a strict RFC 3629 check: overlong encodings, surrogate code
    /// points and scalars above U+10FFFF are rejected. The validator only
    /// inspects encodings; it never normalises or rewrites content.
    public static func firstInvalidUTF8Offset(in data: Data) -> Int? {
        guard !data.isEmpty else { return nil }
        return data.withUnsafeBytes { raw -> Int? in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count
            var index = 0

            func isContinuation(_ byte: UInt8) -> Bool {
                byte >= 0x80 && byte <= 0xBF
            }

            while index < count {
                // Most writing is plain ASCII, so look at eight bytes at once.
                if index + 8 <= count, raw.loadUnaligned(fromByteOffset: index, as: UInt64.self) & SourceSnapshot.highBits == 0 {
                    index += 8
                    continue
                }
                let lead = bytes[index]
                if lead < 0x80 {
                    index += 1
                    continue
                }
                switch lead {
                case 0xC2...0xDF:
                    guard index + 1 < count, isContinuation(bytes[index + 1]) else { return index }
                    index += 2
                case 0xE0:
                    guard index + 2 < count,
                          bytes[index + 1] >= 0xA0, bytes[index + 1] <= 0xBF,
                          isContinuation(bytes[index + 2]) else { return index }
                    index += 3
                case 0xE1...0xEC, 0xEE...0xEF:
                    guard index + 2 < count,
                          isContinuation(bytes[index + 1]),
                          isContinuation(bytes[index + 2]) else { return index }
                    index += 3
                case 0xED:
                    // Excludes the surrogate range U+D800...U+DFFF.
                    guard index + 2 < count,
                          bytes[index + 1] >= 0x80, bytes[index + 1] <= 0x9F,
                          isContinuation(bytes[index + 2]) else { return index }
                    index += 3
                case 0xF0:
                    guard index + 3 < count,
                          bytes[index + 1] >= 0x90, bytes[index + 1] <= 0xBF,
                          isContinuation(bytes[index + 2]),
                          isContinuation(bytes[index + 3]) else { return index }
                    index += 4
                case 0xF1...0xF3:
                    guard index + 3 < count,
                          isContinuation(bytes[index + 1]),
                          isContinuation(bytes[index + 2]),
                          isContinuation(bytes[index + 3]) else { return index }
                    index += 4
                case 0xF4:
                    guard index + 3 < count,
                          bytes[index + 1] >= 0x80, bytes[index + 1] <= 0x8F,
                          isContinuation(bytes[index + 2]),
                          isContinuation(bytes[index + 3]) else { return index }
                    index += 4
                default:
                    // 0x80...0xC1 are stray continuations or overlong leads;
                    // 0xF5...0xFF exceed the Unicode range.
                    return index
                }
            }
            return nil
        }
    }

    // MARK: - Scalar arithmetic

    /// UTF-8 encoding length of a scalar, in bytes.
    static func utf8Length(of scalar: Unicode.Scalar) -> Int {
        let value = scalar.value
        if value <= 0x7F { return 1 }
        if value <= 0x7FF { return 2 }
        if value <= 0xFFFF { return 3 }
        return 4
    }

    // MARK: - Boundary lookup

    // These read the validated bytes directly. In valid UTF-8 every scalar has
    // exactly one lead byte, and only a lead byte of 0xF0 or more stands for
    // two UTF-16 units. Eight bytes are counted at a time, so a book costs a
    // fraction of a millisecond.

    private static let highBits: UInt64 = 0x8080_8080_8080_8080

    private static func isContinuation(_ byte: UInt8) -> Bool { byte & 0xC0 == 0x80 }

    /// UTF-16 units begun by the lead bytes among eight bytes, in any order.
    private static func utf16Units(in word: UInt64) -> Int {
        let continuations = word & ~(word << 1) & highBits
        let fourByteLeads = word & (word << 1) & (word << 2) & (word << 3) & highBits
        return 8 - continuations.nonzeroBitCount + fourByteLeads.nonzeroBitCount
    }

    private static func utf16Units(of byte: UInt8) -> Int { isContinuation(byte) ? 0 : byte >= 0xF0 ? 2 : 1 }

    private static func utf16Count(of bytes: Data) -> Int { bytes.withUnsafeBytes { utf16Count(in: $0, before: $0.count) } }

    private static func utf16Count(in bytes: UnsafeRawBufferPointer, before end: Int) -> Int {
        var index = 0, total = 0
        while index + 8 <= end {
            total += utf16Units(in: bytes.loadUnaligned(fromByteOffset: index, as: UInt64.self))
            index += 8
        }
        while index < end { total += utf16Units(of: bytes[index]); index += 1 }
        return total
    }

    /// UTF-16 offset for an exact UTF-8 scalar boundary, or `nil` if unaligned.
    private func utf16Offset(atUTF8Boundary target: Int) -> Int? {
        utf8.withUnsafeBytes { bytes in
            guard target >= 0, target <= bytes.count, target == bytes.count || !SourceSnapshot.isContinuation(bytes[target]) else { return nil }
            return SourceSnapshot.utf16Count(in: bytes, before: target)
        }
    }

    /// UTF-8 offset for an exact UTF-16 scalar boundary, or `nil` if unaligned.
    private func utf8Offset(atUTF16Boundary target: Int) -> Int? {
        utf8.withUnsafeBytes { bytes in
            var index = 0, passed = 0
            while index + 8 <= bytes.count {
                let units = SourceSnapshot.utf16Units(in: bytes.loadUnaligned(fromByteOffset: index, as: UInt64.self))
                guard passed + units < target else { break }
                passed += units
                index += 8
            }
            while index < bytes.count {
                let units = SourceSnapshot.utf16Units(of: bytes[index])
                if units > 0, passed >= target { return passed == target ? index : nil }
                passed += units
                index += 1
            }
            return passed == target ? index : nil
        }
    }
}

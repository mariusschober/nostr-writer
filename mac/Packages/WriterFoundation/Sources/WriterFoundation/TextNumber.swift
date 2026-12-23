import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// The number that belongs to a text wherever its file goes. It lies in an
/// extended attribute, so the text itself stays free of it.
public enum TextNumber {
    // "#S" is how macOS marks an attribute that travels with iCloud and copies
    // (`xattr_name_with_flags` with `XATTR_FLAG_SYNCABLE`).
    static let attribute = "com.mariusschober.nostrwriter.id#S"

    public static func read(at url: URL) -> UUID? {
        #if canImport(Darwin)
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = getxattr(url.path, attribute, &bytes, bytes.count, 0, 0)
        return count == 36 ? UUID(uuidString: String(decoding: bytes[..<36], as: UTF8.self)) : nil
        #else
        return nil
        #endif
    }

    /// False where the disk keeps no attributes. The text is safe there too; its
    /// number is then found by its place.
    @discardableResult
    public static func write(_ number: UUID, at url: URL) -> Bool {
        #if canImport(Darwin)
        let bytes = Array(number.uuidString.utf8)
        return setxattr(url.path, attribute, bytes, bytes.count, 0, 0) == 0
        #else
        return false
        #endif
    }

    /// Which number a file has that has just been opened.
    /// - Parameters:
    ///   - found: the number the file carries.
    ///   - knownPlace: where the app last saw that number, if a file still lies there.
    ///   - atPlace: the number last seen at this file's place, with its last text.
    public static func settle(found: UUID?, place: URL, knownPlace: URL?, atPlace: (number: UUID, lastText: String?)?, text: String) -> UUID {
        if let found {
            // Finder's Duplicate copies the number too. The file the app knows keeps it.
            if let knownPlace, knownPlace.standardizedFileURL.path != place.standardizedFileURL.path { return UUID() }
            return found
        }
        if let atPlace, let last = atPlace.lastText, TextMerge.share(of: last, in: text) >= 0.5 { return atPlace.number }
        return UUID()
    }
}

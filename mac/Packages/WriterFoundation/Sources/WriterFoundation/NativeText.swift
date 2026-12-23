import Foundation

/// Reads the text of a native view as UTF-8. This runs on every keystroke, over
/// the whole text, so it takes the characters out in one call and lets
/// Foundation convert them, instead of walking the view's string piece by piece.
public enum NativeText {
    public static func utf8(of text: NSString) -> Data {
        let length = text.length
        guard length > 0 else { return Data() }
        let characters = UnsafeMutablePointer<unichar>.allocate(capacity: length)
        defer { characters.deallocate() }
        text.getCharacters(characters, range: NSRange(location: 0, length: length))
        let plain = NSString(charactersNoCopy: characters, length: length, freeWhenDone: false)
        // One UTF-16 unit never needs more than three bytes.
        var bytes = Data(count: length * 3)
        let capacity = bytes.count
        var used = 0
        var remaining = NSRange(location: 0, length: 0)
        let converted = bytes.withUnsafeMutableBytes {
            plain.getBytes($0.baseAddress, maxLength: capacity, usedLength: &used, encoding: String.Encoding.utf8.rawValue,
                           options: [], range: NSRange(location: 0, length: length), remaining: &remaining)
        }
        // Half of a surrogate pair has no UTF-8 form. Swift replaces it with U+FFFD.
        guard converted, remaining.length == 0 else {
            return Data(String(decoding: UnsafeBufferPointer(start: characters, count: length), as: UTF16.self).utf8)
        }
        bytes.removeSubrange(used..<capacity)
        return bytes
    }
}

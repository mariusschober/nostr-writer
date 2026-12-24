import Foundation

/// Reads the text of a native view as UTF-8. This runs on every keystroke, over
/// the whole text, so it takes the characters out in one call and lets
/// Foundation convert them, instead of walking the view's string piece by piece.
public enum NativeText {
    public static func utf8(of text: NSString) -> Data {
        let length = text.length
        guard length > 0 else { return Data() }
        let characters = UnsafeMutableBufferPointer<unichar>.allocate(capacity: length)
        defer { characters.deallocate() }
        text.getCharacters(characters.baseAddress!, range: NSRange(location: 0, length: length))
        return utf8(of: UnsafeBufferPointer(characters))
    }

    /// The characters of a part of the text, to be read on another thread.
    public static func characters(of text: NSString, in range: Range<Int>) -> [UInt16] {
        [UInt16](unsafeUninitializedCapacity: range.count) { room, count in
            if !range.isEmpty { text.getCharacters(room.baseAddress!, range: NSRange(range)) }
            count = range.count
        }
    }

    public static func utf8(of characters: [UInt16]) -> Data { characters.withUnsafeBufferPointer { utf8(of: $0) } }

    static func utf8(of characters: UnsafeBufferPointer<unichar>) -> Data {
        // On the Mac a mark at the very start is read as a byte order and
        // dropped. It belongs to the text, so it is written by hand.
        let marks = characters.prefix { $0 == 0xFEFF }.count, length = characters.count - marks
        guard length > 0, characters[marks] != 0xFFFE else { return standard(characters) }
        // The initializer asks for writable characters but only reads them.
        let start = UnsafeMutablePointer(mutating: characters.baseAddress! + marks)
        let plain = NSString(charactersNoCopy: start, length: length, freeWhenDone: false)
        let whole = NSRange(location: 0, length: length)
        // One UTF-16 unit never needs more than three bytes.
        let capacity = length * 3
        var bytes = Data(count: capacity), used = 0, remaining = NSRange(location: 0, length: 0)
        let converted = plain.length == length && bytes.withUnsafeMutableBytes {
            plain.getBytes($0.baseAddress, maxLength: capacity, usedLength: &used, encoding: String.Encoding.utf8.rawValue,
                           options: [], range: whole, remaining: &remaining)
        }
        // Half of a surrogate pair has no UTF-8 form. Swift replaces it with U+FFFD.
        guard converted, remaining.length == 0 else { return standard(characters) }
        bytes.removeSubrange(used..<capacity)
        return marks == 0 ? bytes : Data(String(repeating: "\u{FEFF}", count: marks).utf8) + bytes
    }

    /// Swift's own conversion: always right, and slower.
    private static func standard(_ characters: UnsafeBufferPointer<unichar>) -> Data {
        Data(String(decoding: characters, as: UTF16.self).utf8)
    }
}

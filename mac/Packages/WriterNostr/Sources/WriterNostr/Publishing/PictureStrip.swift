import Foundation

/// Takes everything out of a picture file that isn't the picture: place, camera,
/// serial number, names, programs, notes and hidden previews. The pixels stay
/// byte for byte. Nil if the file is of another kind or doesn't add up; then it
/// has to be written anew.
public enum PictureStrip {
    public struct Clean: Equatable, Sendable { public let data: Data, type: String }

    public static func clean(_ data: Data) -> Clean? {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return jpeg(bytes).map { Clean(data: Data($0), type: "image/jpeg") } }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return png(bytes).map { Clean(data: Data($0), type: "image/png") } }
        if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) { return gif(bytes).map { Clean(data: Data($0), type: "image/gif") } }
        if bytes.count > 16, bytes.starts(with: Array("RIFF".utf8)), bytes[8..<12].elementsEqual("WEBP".utf8) { return webp(bytes).map { Clean(data: Data($0), type: "image/webp") } }
        return nil
    }

    /// Keeps what the picture needs to be decoded and its colours: the frame, the
    /// tables, JFIF, the ICC profile and Adobe's mark. Ends where the picture ends,
    /// because telephones hang more pictures behind it.
    private static func jpeg(_ bytes: [UInt8]) -> [UInt8]? {
        var out: [UInt8] = [0xFF, 0xD8], at = 2
        while at + 1 < bytes.count {
            guard bytes[at] == 0xFF else { return nil }
            let mark = bytes[at + 1]
            if mark == 0xFF { at += 1; continue }
            if mark == 0xD9 { return out + [0xFF, 0xD9] }
            guard at + 3 < bytes.count else { return nil }
            let length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]), end = at + 2 + length
            guard length >= 2, end <= bytes.count else { return nil }
            let inside = bytes[(at + 4)..<end]
            let keeps: Bool = switch mark {
            case 0xE0: inside.starts(with: Array("JFIF\0".utf8))
            case 0xE2: inside.starts(with: Array("ICC_PROFILE\0".utf8))
            case 0xEE: inside.starts(with: Array("Adobe".utf8))
            case 0xE1...0xEF, 0xFE: false
            default: true
            }
            if keeps { out += bytes[at..<end] }
            at = end
            guard mark == 0xDA else { continue }
            // The letters of the picture itself, up to the next real mark.
            let start = at
            while at + 1 < bytes.count, !(bytes[at] == 0xFF && bytes[at + 1] != 0 && !(0xD0...0xD7).contains(bytes[at + 1]) && bytes[at + 1] != 0xFF) { at += 1 }
            guard at + 1 < bytes.count else { return nil }
            out += bytes[start..<at]
        }
        return nil
    }

    private static func png(_ bytes: [UInt8]) -> [UInt8]? {
        // Everything a reader must know, colours, and animation.
        let kept: Set<String> = ["IHDR", "PLTE", "IDAT", "IEND", "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "cICP", "sBIT", "bKGD", "pHYs", "acTL", "fcTL", "fdAT"]
        var out = Array(bytes[0..<8]), at = 8
        while at + 12 <= bytes.count {
            let length = bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }, end = at + 12 + length
            guard end <= bytes.count else { return nil }
            let name = String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self)
            if kept.contains(name) { out += bytes[at..<end] }
            // A part nobody may leave out, and that isn't known here.
            else if bytes[at + 4] & 0x20 == 0 { return nil }
            at = end
            if name == "IEND" { return out }
        }
        return nil
    }

    private static func gif(_ bytes: [UInt8]) -> [UInt8]? {
        guard bytes.count > 13 else { return nil }
        func table(_ flags: UInt8) -> Int { flags & 0x80 != 0 ? 3 << (Int(flags & 7) + 1) : 0 }
        func blocks(_ start: Int) -> Int? {
            var at = start
            while at < bytes.count { let size = Int(bytes[at]); at += 1 + size; if size == 0 { return at } }
            return nil
        }
        var at = 13 + table(bytes[10])
        guard at < bytes.count else { return nil }
        var out = Array(bytes[0..<at])
        while at < bytes.count {
            switch bytes[at] {
            case 0x3B: return out + [0x3B]
            case 0x2C:
                guard at + 10 < bytes.count, let end = blocks(at + 11 + table(bytes[at + 9])), end <= bytes.count else { return nil }
                out += bytes[at..<end]; at = end
            case 0x21:
                guard at + 2 < bytes.count, let end = blocks(at + 2), end <= bytes.count else { return nil }
                let repeats = bytes[at + 1] == 0xFF && at + 14 <= bytes.count && ["NETSCAPE2.0", "ANIMEXTS1.0"].contains(String(decoding: bytes[(at + 3)..<(at + 14)], as: UTF8.self))
                if bytes[at + 1] == 0xF9 || bytes[at + 1] == 0x01 || repeats { out += bytes[at..<end] }
                at = end
            default: return nil
            }
        }
        return nil
    }

    private static func webp(_ bytes: [UInt8]) -> [UInt8]? {
        let kept: Set<String> = ["VP8 ", "VP8L", "VP8X", "ALPH", "ANIM", "ANMF", "ICCP"]
        var out: [UInt8] = [], at = 12
        while at + 8 <= bytes.count {
            let length = (0..<4).reduce(0) { $0 | Int(bytes[at + 4 + $1]) << (8 * $1) }, end = at + 8 + length + length % 2
            guard end <= bytes.count || end == bytes.count + 1 else { return nil }
            if kept.contains(String(decoding: bytes[at..<(at + 4)], as: UTF8.self)) {
                let start = out.count
                out += bytes[at..<min(end, bytes.count)]
                // The head no longer promises what went.
                if bytes[at..<(at + 4)].elementsEqual("VP8X".utf8), length > 0 { out[start + 8] &= ~0x0C }
            }
            at = end
        }
        guard !out.isEmpty else { return nil }
        let size = out.count + 4
        return Array("RIFF".utf8) + (0..<4).map { UInt8(size >> (8 * $0) & 255) } + Array("WEBP".utf8) + out
    }
}

import Foundation

/// Pictures lie in a folder beside the text, under names one can read.
public enum PictureName {
    public static let folder = "Pictures"

    /// - Parameters:
    ///   - file: the name the picture came with, or nil from the clipboard
    ///   - text: the name of the text it goes into
    ///   - taken: what lies in the folder already
    public static func make(from file: String?, text: String, type: String, taken: some Sequence<String>) -> String {
        let taken = Set(taken.map { $0.lowercased().precomposedStringWithCanonicalMapping })
        func isFree(_ name: String) -> Bool { !taken.contains("\(name).\(type)".lowercased().precomposedStringWithCanonicalMapping) }
        if let file, let name = clean((file as NSString).deletingPathExtension), says(name) {
            if isFree(name) { return "\(name).\(type)" }
            return "\(name)-\((2...).first { isFree("\(name)-\($0)") }!).\(type)"
        }
        let name = clean((text as NSString).deletingPathExtension) ?? "Picture"
        return "\(name)-\((1...).first { isFree("\(name)-\($0)") }!).\(type)"
    }

    private static func clean(_ name: String) -> String? {
        let signs = Set("/\\:*?\"<>|#%()[]{}^`'“”‘’!&$+=@,;~")
        var new = ""
        for one in name.precomposedStringWithCanonicalMapping {
            if one.isWhitespace || signs.contains(one) || one.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }) {
                if !new.isEmpty, new.last != "-" { new.append("-") }
            } else if !(one == "-" && new.last == "-"), !(new.isEmpty && (one == "." || one == "-")) { new.append(one) }
            if new.utf8.count > 80 { break }
        }
        while let last = new.last, last == "-" || last == "." { new.removeLast() }
        return new.isEmpty ? nil : new
    }

    /// Whether a name tells what is to be seen, and not only when or with what it was made.
    private static func says(_ name: String) -> Bool {
        let low = name.lowercased()
        for sign in ["img", "dsc", "dscn", "dscf", "pxl", "mvimg", "screenshot", "screen-shot", "bildschirmfoto", "capture-d", "captura-de", "whatsapp-image", "image", "photo", "clipboard", "unknown", "unnamed", "download"] where low.hasPrefix(sign) {
            let rest = low.dropFirst(sign.count)
            if sign.hasPrefix("screen") || sign.hasPrefix("bild") || sign.hasPrefix("capt") || sign.hasPrefix("whats") || rest.allSatisfy({ $0.isNumber || "-_.e".contains($0) }) { return false }
        }
        return low.contains { $0.isLetter } && UUID(uuidString: String(low.prefix(36))) == nil && !low.allSatisfy { $0.isHexDigit || $0 == "-" || $0 == "_" }
    }
}

import AppKit

/// The four faces of the page. Each is cut from its file by its axes, so bold and
/// slanted letters of Recursive are exactly as wide as the plain ones.
enum WriterFace: String, CaseIterable, Sendable {
    case recursive, typewriter, book, mono

    var name: String {
        switch self {
        case .recursive: "Recursive"
        case .typewriter: "Typewriter"
        case .book: "Book"
        case .mono: "System Mono"
        }
    }

    /// Settings of earlier versions keep their meaning.
    init(saved: String?) {
        self = switch saved {
        case "mono", "typewriter", "book", "recursive": WriterFace(rawValue: saved!)!
        case "georgia": .book
        default: .recursive
        }
    }

    /// What a piece of the text needs. The number of `size` is that of Recursive;
    /// the others are set so that they look as large.
    struct Cut: Hashable, Sendable {
        var size: CGFloat = 20
        /// 1 to 6 for a heading, 0 for everything else.
        var level = 0
        var isBold = false, isItalic = false, isCode = false, isNight = false

        /// How high the letters are drawn.
        var letters: CGFloat { level == 1 ? size * 1.35 : size }
        /// From one line to the next: 34 at size 20, 38 in a first heading.
        var line: CGFloat { (size * (level == 1 ? 1.9 : 1.7)).rounded() }
    }

    /// Tests that bring the faces late empty it.
    @MainActor static var made: [Key: NSFont] = [:]
    struct Key: Hashable { let face: WriterFace, cut: Cut }

    /// Building a font costs more than drawing with it, so each is built once.
    @MainActor
    func font(_ cut: Cut) -> NSFont {
        let key = Key(face: self, cut: cut)
        if let known = Self.made[key] { return known }
        let new = make(cut)
        if Self.made.count > 400 { Self.made = [:] }
        Self.made[key] = new
        return new
    }

    private func make(_ cut: Cut) -> NSFont {
        let size = cut.letters
        switch self {
        case .recursive:
            var weight: CGFloat = switch cut.level { case 0: cut.isNight ? 370 : 390; case 1: 640; case 2: 680; default: 560 }
            if cut.isBold { weight = max(weight, 680) }
            return Self.variable("Recursive-SansLinearLight", size, [
                "MONO": cut.isCode ? 1 : 0, "CASL": cut.isCode ? 0 : 0.35, "wght": weight,
                "slnt": cut.isItalic ? -15 : 0, "CRSV": cut.isItalic ? 1 : 0.5
            ]) ?? Self.mono(cut)
        case .typewriter:
            let isBold = cut.isBold || cut.level > 0
            let name = switch (isBold, cut.isItalic) { case (true, true): "BoldItalic"; case (true, false): "Bold"; case (false, true): "Italic"; default: "Regular" }
            return NSFont(name: "CourierPrime-\(name)", size: size * 1.15) ?? Self.mono(cut)
        case .book:
            if cut.isCode { return Self.mono(cut) }
            let points = size * 1.075
            return Self.variable(cut.isItalic ? "Literata-Italic" : "Literata-Regular", points,
                                 ["wght": cut.isBold || cut.level > 0 ? 700 : 400, "opsz": min(72, max(7, points))]) ?? Self.mono(cut)
        case .mono: return Self.mono(cut)
        }
    }

    private static func mono(_ cut: Cut) -> NSFont {
        let font = NSFont.monospacedSystemFont(ofSize: cut.letters * 0.95, weight: cut.isBold || cut.level > 0 ? .bold : .regular)
        guard cut.isItalic else { return font }
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)), size: font.pointSize) ?? font
    }

    static func variable(_ name: String, _ size: CGFloat, _ axes: [String: CGFloat]) -> NSFont? {
        // Without the file the system would silently hand out another face.
        guard NSFont(name: name, size: size) != nil else { return nil }
        let variation = Dictionary(uniqueKeysWithValues: axes.map { axis, value in
            (NSNumber(value: axis.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }), NSNumber(value: Double(value)))
        })
        return NSFont(descriptor: NSFontDescriptor(fontAttributes: [.name: name, .variation: variation]), size: size)
    }

    /// The face readers get, cut for its size.
    static func reader(_ size: CGFloat, weight: CGFloat = 400, isItalic: Bool = false) -> NSFont {
        variable(isItalic ? "Newsreader16pt-Italic" : "Newsreader16pt-Regular", size, ["wght": weight, "opsz": min(72, max(6, size))])
            ?? NSFont(name: isItalic ? "Georgia-Italic" : weight > 500 ? "Georgia-Bold" : "Georgia", size: size) ?? .systemFont(ofSize: size)
    }

    /// The height a line of this font takes by itself.
    static func natural(_ font: NSFont) -> CGFloat { (font.ascender - font.descender + font.leading).rounded(.up) }
}

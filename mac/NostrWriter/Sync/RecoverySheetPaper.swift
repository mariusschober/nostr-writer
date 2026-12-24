import AppKit
import CoreImage
import WriterFoundation
import WriterNostr

/// One sheet of paper that brings everything back. Black on white, and every
/// line of it a line, so that it can be read in twenty years.
final class RecoverySheetPaper: NSView {
    private let sheet: RecoverySheet, library: String, date: Date
    /// The design is drawn for a sheet of this size.
    private static let design = NSSize(width: 496, height: 736)

    init(sheet: RecoverySheet, library: String, paper: NSSize, date: Date = Date()) {
        (self.sheet, self.library, self.date) = (sheet, library, date)
        super.init(frame: NSRect(origin: .zero, size: paper))
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func knowsPageRange(_ range: NSRangePointer) -> Bool { range.pointee = NSRange(location: 1, length: 1); return true }
    override func rectForPage(_ page: Int) -> NSRect { bounds }

    var pdf: Data { dataWithPDF(inside: bounds) }

    private static func reading(_ size: CGFloat, isStrong: Bool = false) -> NSFont {
        let font = NSFont(name: "Newsreader", size: size) ?? NSFont(descriptor: NSFont.systemFont(ofSize: size).fontDescriptor.withDesign(.serif) ?? .init(), size: size) ?? .systemFont(ofSize: size)
        guard isStrong else { return font }
        // 'wght' of the typeface.
        let heavy = font.fontDescriptor.addingAttributes([.variation: [0x7767_6874: 600]])
        return NSFont(descriptor: heavy, size: size) ?? font
    }

    static func groups(of key: LibraryKey) -> [String] { key.groups }

    override func draw(_ dirtyRect: NSRect) {
        let ink = NSColor.black, quiet = NSColor(white: 0.35, alpha: 1)
        let scale = min(bounds.width / Self.design.width, bounds.height / Self.design.height)
        let margin = 46 * scale, width = bounds.width - 2 * margin, bottom = bounds.height - 44 * scale
        var y = 44 * scale

        @discardableResult
        func put(_ words: NSAttributedString, x: CGFloat = margin, y: CGFloat, width: CGFloat) -> CGFloat {
            let room = NSSize(width: width, height: .greatestFiniteMagnitude), size = words.boundingRect(with: room, options: [.usesLineFragmentOrigin, .usesFontLeading])
            words.draw(with: NSRect(x: x, y: y, width: width, height: ceil(size.height)), options: [.usesLineFragmentOrigin, .usesFontLeading])
            return ceil(size.height)
        }
        func set(_ words: String, _ font: NSFont, line: CGFloat, _ colour: NSColor = ink) -> NSAttributedString {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = line * scale; style.maximumLineHeight = line * scale
            return NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: colour, .paragraphStyle: style])
        }

        NSColor.white.setFill(); bounds.fill()
        put(set("The key to your texts", Self.reading(40 * scale), line: 44), y: y, width: 240 * scale)
        let square = 148 * scale
        Self.draw(sheet.square, in: NSRect(x: bounds.width - margin - square, y: y, width: square, height: square))
        y += square + 26 * scale

        let mono = NSFont.monospacedSystemFont(ofSize: 17 * scale, weight: .regular), step = (width - 62 * scale) / 3
        for (place, group) in sheet.key.groups.enumerated() {
            put(set(group, mono, line: 24), x: margin + CGFloat(place % 4) * step, y: y + CGFloat(place / 4) * 32 * scale, width: 90 * scale)
        }
        y += (CGFloat((sheet.key.groups.count + 3) / 4) * 32 - 8 + 12) * scale
        let small = NSFont.systemFont(ofSize: 12.5 * scale)
        y += put(set("Made on \(date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "en_GB")))) for the library “\(library)”.", small, line: 18, quiet), y: y, width: width) + 24 * scale

        for (strong, rest) in Self.paragraphs {
            let words = NSMutableAttributedString(attributedString: set(strong, Self.reading(16.5 * scale, isStrong: true), line: 24))
            words.append(set(rest, Self.reading(16.5 * scale), line: 24))
            y += put(words, y: y, width: width) + 11 * scale
        }
        guard !sheet.relays.isEmpty else { return }
        let relays = set("Your relays: \(sheet.relays.joined(separator: ", "))", small, line: 18, quiet)
        let height = ceil(relays.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
        put(relays, y: max(y, bottom - height), width: width)
    }

    static let paragraphs = [
        ("Keep it like a passport. ", "Whoever has this page can read your texts. Without it, and without your Macs, nobody can, and neither can we."),
        ("To use it, ", "open Nostr Writer on a new Mac, choose “I have a recovery sheet”, and hold the code to the camera, or type it."),
        ("It is not your Nostr key. ", "Nobody can publish in your name with it. If this page is ever lost, make a new key on any of your Macs. From then on this one opens nothing new."),
    ]

    /// The square as one shape, not as a picture.
    private static func draw(_ words: String, in rect: NSRect) {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return }
        filter.setValue(Data(words.utf8), forKey: "inputMessage"); filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage else { return }
        let count = Int(image.extent.width), rows = Int(image.extent.height)
        var dots = [UInt8](repeating: 255, count: count * rows * 4)
        CIContext(options: [.useSoftwareRenderer: true]).render(image, toBitmap: &dots, rowBytes: count * 4, bounds: image.extent, format: .RGBA8, colorSpace: nil)
        // The empty edge of the picture is the paper's.
        func isDark(_ x: Int, _ y: Int) -> Bool { dots[(y * count + x) * 4] < 128 }
        let dark = (0..<rows).flatMap { y in (0..<count).filter { isDark($0, y) }.map { ($0, y) } }
        guard let left = dark.map(\.0).min(), let top = dark.map(\.1).min(), let right = dark.map(\.0).max() else { return }
        let size = rect.width / CGFloat(right - left + 1), path = NSBezierPath()
        for y in 0..<rows {
            var x = 0
            while x < count {
                guard isDark(x, y) else { x += 1; continue }
                let start = x
                while x < count, isDark(x, y) { x += 1 }
                path.appendRect(NSRect(x: rect.minX + CGFloat(start - left) * size, y: rect.minY + CGFloat(y - top) * size, width: CGFloat(x - start) * size, height: size))
            }
        }
        NSColor.black.setFill(); path.fill()
    }
}

import AppKit
import SwiftUI

/// Colours with one job each, made for long reading in both appearances.
enum WriterColor {
    static let paper = dynamic(light: (0.992, 0.988, 0.976), dark: (0.106, 0.102, 0.122))
    static let ink = dynamic(light: (0.129, 0.118, 0.161), dark: (0.925, 0.910, 0.878))
    /// The light in the icon's keyhole.
    static let caret = dynamic(light: (0.878, 0.337, 0.212), dark: (1.0, 0.576, 0.361))
    /// Markdown's own signs: readable, but behind the words.
    static let sign = dynamic(light: (0.443, 0.424, 0.475), dark: (0.608, 0.592, 0.627))
    /// Behind words that came from elsewhere and wait to be read.
    static let mark = dynamic(light: (0.925, 0.906, 0.973), dark: (0.165, 0.137, 0.259))
    static let link = dynamic(light: (0.353, 0.239, 0.702), dark: (0.722, 0.647, 0.996))
    /// Captions and counts. The system's secondary grey is too faint for small
    /// type on paper; this stays above 6 to 1 in both appearances.
    static let quiet = dynamic(light: (0.361, 0.345, 0.392), dark: (0.722, 0.710, 0.741))
    /// Text outside the sentence or paragraph being written.
    static let resting = dynamic(light: (0.443, 0.424, 0.475), dark: (0.541, 0.525, 0.561))

    private static func dynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> NSColor {
        NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        }
    }
}

extension ShapeStyle where Self == Color {
    /// Captions beside or below the words that matter.
    static var quiet: Color { Color(nsColor: WriterColor.quiet) }
}

/// Dresses Markdown while it is typed. Only fonts, colours and indents change;
/// the characters stay exactly as written.
///
/// Work is bounded by the edited paragraph, so a keystroke costs the same in a
/// note and in a book. Opening or closing a code block changes what follows:
/// the next page at once, the rest of a long text in small steps once the hands rest.
@MainActor
final class MarkdownStyler: NSObject, @preconcurrency NSTextStorageDelegate {
    private var body = NSFont.systemFont(ofSize: 18)
    private var bold = NSFont.boldSystemFont(ofSize: 18)
    private var italic = NSFont.systemFont(ofSize: 18)
    private var code = NSFont.monospacedSystemFont(ofSize: 17, weight: .regular)
    private var headings: [NSFont] = []
    private var plain = NSMutableParagraphStyle()

    /// Whether a paragraph begins inside a fenced code block.
    private static let insideFence = NSAttributedString.Key("NostrWriterInsideFence")
    private static let list = try! NSRegularExpression(pattern: #"^\s*(?:[-*+]|\d{1,9}[.)])\s+(?:\[[ xX]\]\s+)?"#)
    private static let inlineCode = try! NSRegularExpression(pattern: #"(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    private static let strong = try! NSRegularExpression(pattern: #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let emphasis = try! NSRegularExpression(pattern: #"(?<![\w*_\\])([*_])(?![\s*_])(.+?)(?<![\s*_\\])\1(?![\w*_])"#)
    private static let link = try! NSRegularExpression(pattern: #"(!?\[)([^\]\n]*)(\]\([^)\n]*\)|\]\[[^\]\n]*\])"#)

    func use(_ font: NSFont) {
        let manager = NSFontManager.shared, size = font.pointSize
        body = font
        bold = manager.convert(font, toHaveTrait: .boldFontMask)
        italic = manager.convert(font, toHaveTrait: .italicFontMask)
        code = .monospacedSystemFont(ofSize: (size * 0.94).rounded(), weight: .regular)
        headings = [1.5, 1.25, 1.1].map { manager.convert(bold, toSize: (size * $0).rounded()) }
        plain = NSMutableParagraphStyle()
        plain.lineSpacing = (size * 0.45).rounded()
    }

    var paragraphStyle: NSParagraphStyle { plain }

    /// How many paragraphs after an edit are dressed before the key returns.
    static let reach = 60
    /// Where paragraphs may still wear the clothes of an older code block.
    private var unfinished: [Int] = []
    private weak var unfinishedStorage: NSTextStorage?
    private var edits = 0
    var hasUnfinishedWork: Bool { !unfinished.isEmpty }

    /// The text view that shows the text, so that dressing leaves its caret alone.
    weak var editor: NSTextView?
    /// Changed characters that wait to be dressed.
    private var changed: NSRange?

    func restyle(_ storage: NSTextStorage) {
        unfinished = []; changed = nil
        dress(storage) { self.style(storage, covering: NSRange(location: 0, length: storage.length)) }
    }

    /// Only notes what changed. Dressing here would widen the edit to the whole
    /// paragraph, and the text view would then put the caret at its end.
    func textStorage(_ storage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        let oldEnd = NSMaxRange(range) - delta
        unfinished = unfinished.map { $0 >= oldEnd ? $0 + delta : min($0, range.location) }
        if let earlier = changed {
            let start = min(earlier.location, range.location), earlierEnd = NSMaxRange(earlier)
            let end = max(NSMaxRange(range), earlierEnd >= oldEnd ? earlierEnd + delta : earlierEnd)
            changed = NSRange(location: start, length: end - start)
        } else { changed = range }
        edits += 1
        // The text view asks for it right after the key; this is for every other way.
        DispatchQueue.main.async { [weak self, edits] in
            guard let self, edits == self.edits, let storage = editor?.textStorage else { return }
            dressChanges(in: storage)
        }
    }

    /// Dresses what changed, once the edit itself is over.
    func dressChanges(in storage: NSTextStorage) {
        // Text an input method is still composing changes with every key.
        guard let range = changed, editor?.hasMarkedText() != true else { return }
        changed = nil
        dress(storage) { self.style(storage, covering: range) }
        continueLater(storage, after: 0.3)
    }

    private func dress(_ storage: NSTextStorage, _ work: () -> Void) {
        let selection = editor?.selectedRanges
        storage.beginEditing()
        work()
        storage.endEditing()
        if let editor, let selection, editor.selectedRanges != selection { editor.selectedRanges = selection }
    }

    /// Every key starts the wait again, so this work never comes between keys.
    private func continueLater(_ storage: NSTextStorage, after pause: TimeInterval) {
        guard !unfinished.isEmpty else { return }
        unfinishedStorage = storage
        let edit = edits
        DispatchQueue.main.asyncAfter(deadline: .now() + pause) { [weak self] in
            guard let self, edit == edits, let storage = unfinishedStorage else { return }
            guard editor?.hasMarkedText() != true else { return continueLater(storage, after: 0.3) }
            guard let next = unfinished.min() else { return }
            unfinished.removeAll { $0 == next }
            if next < storage.length { dress(storage) { self.style(storage, covering: NSRange(location: next, length: 0)) } }
            continueLater(storage, after: 0)
        }
    }

    private func style(_ storage: NSTextStorage, covering edited: NSRange) {
        let text = storage.mutableString as NSString
        guard text.length > 0 else { return }
        let first = text.paragraphRange(for: NSRange(location: min(edited.location, text.length), length: 0))
        var location = first.location
        var isInside = false
        if location > 0 {
            let before = text.paragraphRange(for: NSRange(location: location - 1, length: 0))
            isInside = storage.attribute(Self.insideFence, at: before.location, effectiveRange: nil) as? Bool ?? false
            if Self.isFence(text.substring(with: before)) { isInside.toggle() }
        }
        let end = min(NSMaxRange(edited), text.length)
        var beyond = 0
        while location < text.length {
            let range = text.paragraphRange(for: NSRange(location: location, length: 0))
            // Beyond the edit, go on only while a code block changed what follows.
            if location > end || (location == end && location > first.location) {
                if storage.attribute(Self.insideFence, at: location, effectiveRange: nil) as? Bool == isInside { break }
                if beyond == Self.reach { unfinished.append(location); break }
                beyond += 1
            }
            let line = text.substring(with: range)
            clothe(line, range, isInside, storage)
            if Self.isFence(line) { isInside.toggle() }
            location = NSMaxRange(range)
        }
    }

    private static func isFence(_ line: String) -> Bool {
        let start = line.drop { $0 == " " }
        return start.hasPrefix("```") || start.hasPrefix("~~~")
    }

    private func clothe(_ line: String, _ range: NSRange, _ isInside: Bool, _ storage: NSTextStorage) {
        storage.addAttributes([.font: body, .foregroundColor: WriterColor.ink, .paragraphStyle: plain, Self.insideFence: isInside], range: range)
        func part(_ found: NSRange) -> NSRange { NSRange(location: range.location + found.location, length: found.length) }
        func sign(_ found: NSRange) { storage.addAttribute(.foregroundColor, value: WriterColor.sign, range: part(found)) }

        if isInside || Self.isFence(line) {
            storage.addAttribute(.font, value: code, range: range)
            if Self.isFence(line) { sign(NSRange(location: 0, length: range.length)) }
            return
        }
        let whole = NSRange(location: 0, length: range.length)
        var base = body
        let hashes = line.prefix { $0 == "#" }.count
        if (1...6).contains(hashes), line.dropFirst(hashes).first.map({ $0 == " " || $0 == "\t" }) ?? false {
            base = hashes <= headings.count ? headings[hashes - 1] : bold
            storage.addAttribute(.font, value: base, range: range)
            sign(NSRange(location: 0, length: hashes))
        } else if line.hasPrefix(">") {
            let marks = line.prefix { $0 == ">" || $0 == " " }.utf16.count
            sign(NSRange(location: 0, length: marks))
            hang(marks, line, range, storage)
        } else if let marker = Self.list.firstMatch(in: line, range: whole)?.range {
            sign(marker)
            hang(marker.length, line, range, storage)
        }

        // Most paragraphs hold none of these signs and are done here.
        guard line.contains(where: { "*_`[".contains($0) }) else { return }
        var literal: [NSRange] = []
        for match in Self.inlineCode.matches(in: line, range: whole) {
            storage.addAttribute(.font, value: code, range: part(match.range))
            let mark = match.range(at: 1).length
            sign(NSRange(location: match.range.location, length: mark))
            sign(NSRange(location: NSMaxRange(match.range) - mark, length: mark))
            literal.append(match.range)
        }
        for match in Self.link.matches(in: line, range: whole) where !literal.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
            sign(match.range(at: 1)); sign(match.range(at: 3))
            storage.addAttribute(.foregroundColor, value: WriterColor.link, range: part(match.range(at: 2)))
            // Signs inside an address are part of it.
            literal.append(match.range(at: 3))
        }
        for (expression, mask) in [(Self.strong, NSFontTraitMask.boldFontMask), (Self.emphasis, .italicFontMask)] {
            for match in expression.matches(in: line, range: whole) where !literal.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                let content = part(match.range(at: 2)), mark = match.range(at: 1).length
                let current = storage.attribute(.font, at: content.location, effectiveRange: nil) as? NSFont ?? base
                let font = current == body ? (mask == .boldFontMask ? bold : italic) : NSFontManager.shared.convert(current, toHaveTrait: mask)
                storage.addAttribute(.font, value: font, range: content)
                sign(NSRange(location: match.range.location, length: mark))
                sign(NSRange(location: NSMaxRange(match.range) - mark, length: mark))
            }
        }
    }

    /// Lines after the first align with the words, not with the sign.
    private func hang(_ length: Int, _ line: String, _ range: NSRange, _ storage: NSTextStorage) {
        let style = plain.mutableCopy() as! NSMutableParagraphStyle
        style.headIndent = min((line as NSString).substring(to: length).size(withAttributes: [.font: body]).width, 160)
        storage.addAttribute(.paragraphStyle, value: style, range: range)
    }
}

import AppKit
import WriterFoundation

extension NSAttributedString.Key {
    /// What a piece of the text is, as `Paper.Role`. The colour comes when it is drawn.
    static let writerRole = NSAttributedString.Key("NostrWriterRole")
}

/// Dresses Markdown while it is typed: typefaces, the height of lines, and marks
/// that hang outside the column. The characters stay exactly as written.
///
/// Work is bounded by the edited paragraph, so a keystroke costs the same in a
/// note and in a book. Opening or closing a code block changes what follows:
/// the next page at once, the rest of a long text in small steps once the hands rest.
@MainActor
final class MarkdownStyler: NSObject, @preconcurrency NSTextStorageDelegate {
    private var face = WriterFace.recursive, body = WriterFace.Cut(), gutter: CGFloat = 0
    private var plain = NSParagraphStyle(), lowered: [CGFloat: NSParagraphStyle] = [:]
    private var widths: [String: CGFloat] = [:]
    /// Between two depths of a list, and between two stops of the tab key.
    static let step: CGFloat = 28

    /// Whether a paragraph begins inside a fenced code block.
    private static let insideFence = NSAttributedString.Key("NostrWriterInsideFence")
    private static let inlineCode = try! NSRegularExpression(pattern: #"(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    private static let strong = try! NSRegularExpression(pattern: #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let emphasis = try! NSRegularExpression(pattern: #"(?<![\w*_\\])([*_])(?![\s*_])(.+?)(?<![\s*_\\])\1(?![\w*_])"#)
    private static let link = try! NSRegularExpression(pattern: #"(!?\[)([^\]\n]*)(\]\([^)\n]*\)|\]\[[^\]\n]*\])"#)

    /// - Parameter gutter: the free room on both sides of the column, inside the text container.
    /// - Returns: whether the text has to be dressed again.
    @discardableResult
    func use(_ face: WriterFace, size: CGFloat, isNight: Bool = false, gutter: CGFloat = 96) -> Bool {
        let body = WriterFace.Cut(size: size, isNight: isNight)
        guard face != self.face || body != self.body || gutter != self.gutter else { return false }
        (self.face, self.body, self.gutter) = (face, body, gutter)
        widths = [:]
        plain = paragraph(body, first: gutter, head: gutter)
        lowered = [:]
        for height: CGFloat in [28, 12] {
            let style = plain.mutableCopy() as! NSMutableParagraphStyle
            style.minimumLineHeight = (height * size / 20).rounded(); style.maximumLineHeight = style.minimumLineHeight; style.lineSpacing = 0
            lowered[height] = style.copy() as? NSParagraphStyle
        }
        return true
    }

    var font: NSFont { face.font(body) }
    var paragraphStyle: NSParagraphStyle { plain }
    /// What an empty page is written in.
    var typing: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: WriterColor.ink, .paragraphStyle: plain] }

    /// Every line is as high as the design says, whatever stands in it.
    private func paragraph(_ cut: WriterFace.Cut, first: CGFloat, head: CGFloat, isFromRight: Bool = false) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle(), natural = min(WriterFace.natural(face.font(cut)), cut.line)
        style.minimumLineHeight = natural; style.maximumLineHeight = natural
        style.lineSpacing = cut.line - natural
        style.firstLineHeadIndent = first; style.headIndent = head; style.tailIndent = -gutter
        style.tabStops = []; style.defaultTabInterval = Self.step
        // Only a direction that is said turns the two indents round.
        if isFromRight { style.baseWritingDirection = .rightToLeft }
        return style.copy() as! NSParagraphStyle
    }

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
    var isWaiting: Bool { changed != nil }

    static func isInsideCode(_ place: Int, in storage: NSTextStorage) -> Bool {
        place < storage.length && storage.attribute(insideFence, at: place, effectiveRange: nil) as? Bool == true
    }

    /// How often a whole text was dressed. In a book, once is half a second.
    private(set) var dressings = 0

    func restyle(_ storage: NSTextStorage) {
        dressings += 1
        unfinished = []; changed = nil
        dress(storage) {
            // Undressed first: then every stretch is added at the end of the list of stretches,
            // and none of those behind it has to move.
            storage.setAttributes([:], range: NSRange(location: 0, length: storage.length))
            self.style(storage, covering: NSRange(location: 0, length: storage.length), isNew: true)
        }
        // Left alone, the text goes over everything behind the caret again with every key.
        storage.ensureAttributesAreFixed(in: NSRange(location: 0, length: storage.length))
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

    /// - Parameter isNew: nothing is worth comparing, everything is dressed again.
    private func style(_ storage: NSTextStorage, covering edited: NSRange, isNew: Bool = false) {
        let text = storage.mutableString as NSString
        guard text.length > 0 else { return }
        let first = text.paragraphRange(for: NSRange(location: min(edited.location, text.length), length: 0))
        var location = first.location
        var isInside = false
        // How large the heading in the line before is, or 0.
        var heading = 0
        if location > 0 {
            let before = text.paragraphRange(for: NSRange(location: location - 1, length: 0)), line = text.substring(with: before)
            isInside = storage.attribute(Self.insideFence, at: before.location, effectiveRange: nil) as? Bool ?? false
            if Self.isFence(line) { isInside.toggle() } else if !isInside, case .heading(let level) = LineMark(Array(line.utf16)).kind { heading = level }
        }
        let end = min(NSMaxRange(edited), text.length)
        var beyond = 0
        while location < text.length {
            let range = text.paragraphRange(for: NSRange(location: location, length: 0))
            // Beyond the edit, go on only while a code block changed what follows.
            if location > end || (location == end && location > first.location) {
                if storage.attribute(Self.insideFence, at: location, effectiveRange: nil) as? Bool == isInside {
                    // The empty line under a heading is lower than others.
                    let wanted = empty(after: heading)
                    if !isInside, text.substring(with: range).allSatisfy(\.isNewline),
                       storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle != wanted {
                        storage.addAttribute(.paragraphStyle, value: wanted, range: range)
                    }
                    break
                }
                if beyond == Self.reach { unfinished.append(location); break }
                beyond += 1
            }
            let line = text.substring(with: range)
            if isNew {
                heading = clothe(line, range, isInside, after: heading, storage)
            } else {
                let wanted = NSMutableAttributedString(string: line)
                heading = clothe(line, NSRange(location: 0, length: range.length), isInside, after: heading, wanted)
                wear(wanted, range, storage)
            }
            if Self.isFence(line) { isInside.toggle() }
            location = NSMaxRange(range)
        }
    }

    /// What a new letter at this place most likely wears: the clothes of the one before it.
    /// The text view alone keeps only the attributes it knows, and a letter that has to be
    /// dressed afterwards costs a stretch of its own.
    static func clothes(for place: Int, in storage: NSTextStorage) -> [NSAttributedString.Key: Any]? {
        guard place > 0, place <= storage.length, storage.mutableString.character(at: place - 1) != 10 else { return nil }
        return storage.attributes(at: place - 1, effectiveRange: nil)
    }

    /// Changes only what a letter does not wear yet. Each stretch that changes moves
    /// everything the text keeps about what follows, so a key in a book would cost
    /// more than one in a note.
    private func wear(_ clothes: NSAttributedString, _ range: NSRange, _ storage: NSTextStorage) {
        // Nearly every key leaves the paragraph dressed as it should be, and this says so at once.
        if storage.attributedSubstring(from: range).isEqual(to: clothes) { return }
        clothes.enumerateAttributes(in: NSRange(location: 0, length: clothes.length)) { wanted, part, _ in
            func put(_ stretch: Range<Int>) {
                storage.addAttributes(wanted, range: NSRange(stretch))
                if wanted[.kern] == nil { storage.removeAttribute(.kern, range: NSRange(stretch)) }
            }
            let end = range.location + NSMaxRange(part)
            var location = range.location + part.location, different: Int?
            while location < end {
                var worn = NSRange()
                let now = storage.attributes(at: location, effectiveRange: &worn)
                let isWorn = (now[.kern] == nil) == (wanted[.kern] == nil) && wanted.allSatisfy { key, value in (now[key] as? NSObject)?.isEqual(value) == true }
                if isWorn, let start = different { put(start..<location); different = nil } else if !isWorn, different == nil { different = location }
                location = min(end, NSMaxRange(worn))
            }
            if let start = different { put(start..<end) }
        }
    }

    private func empty(after heading: Int) -> NSParagraphStyle { heading == 0 ? plain : lowered[heading == 1 ? 28 : 12] ?? plain }

    /// Whether the first letter with a direction is an Arabic or a Hebrew one.
    private static func isFromRight(_ letters: ArraySlice<UInt16>) -> Bool {
        for letter in letters {
            switch letter {
            case 0..<0x41, 0x5B..<0x61, 0x7B..<0xAA, 0x2000..<0x2070: continue
            // The high halves 0xD802, 0xD803, 0xD83A and 0xD83B begin the rarer scripts from the right.
            case 0x590..<0x900, 0xFB1D..<0xFE00, 0xFE70..<0xFEFF, 0xD802...0xD803, 0xD83A...0xD83B: return true
            case 0xD83C...0xD83E, 0xDC00..<0xE000: continue
            default: return false
            }
        }
        return false
    }

    private static func isFence(_ line: String) -> Bool {
        let start = line.drop { $0 == " " }
        return start.hasPrefix("```") || start.hasPrefix("~~~")
    }

    /// - Parameter above: how large the heading in the line before is, or 0.
    /// - Returns: the same for this line.
    private func clothe(_ line: String, _ range: NSRange, _ isInside: Bool, after above: Int, _ storage: NSMutableAttributedString) -> Int {
        func part(_ found: NSRange) -> NSRange { NSRange(location: range.location + found.location, length: found.length) }
        func set(_ role: Paper.Role, _ found: NSRange) { storage.addAttribute(.writerRole, value: role.rawValue, range: part(found)) }
        func dress(_ cut: WriterFace.Cut, _ style: NSParagraphStyle, _ role: Paper.Role = .words) {
            storage.addAttributes([.font: face.font(cut), .foregroundColor: WriterColor.ink, .paragraphStyle: style, .writerRole: role.rawValue, Self.insideFence: isInside], range: range)
            storage.removeAttribute(.kern, range: range)
        }

        if isInside || Self.isFence(line) {
            var code = body; code.isCode = true
            dress(code, plain, Self.isFence(line) ? .mark : .code)
            return 0
        }
        let letters = Array(line.utf16), mark = LineMark(letters)
        var base = body, level = 0
        if case .heading(let found) = mark.kind { level = found; base.level = found }
        if mark.length == 0 {
            dress(body, letters.count <= 2 && line.allSatisfy(\.isNewline) ? empty(after: above) : plain)
        } else {
            let sign = String(decoding: letters[..<mark.length], as: UTF16.self), width = width(of: sign.last == " " ? sign : sign + " "), head = gutter + CGFloat(mark.level) * Self.step
            // The empty line of a quotation has no space behind its sign, and it stands below the others all the same.
            // A sign wider than the gutter moves the words right, never out of the window.
            dress(base, paragraph(base, first: max(0, head - width), head: max(head, width), isFromRight: Self.isFromRight(letters[mark.length...])))
            let hanging = NSRange(location: 0, length: mark.length)
            storage.addAttribute(.font, value: font, range: part(hanging))
            set(.mark, hanging)
            if sign.last == " " { storage.addAttribute(.kern, value: gap, range: part(NSRange(location: mark.length - 1, length: 1))) }
        }

        // Most paragraphs hold none of these signs and are done here.
        guard letters.contains(where: { $0 == 42 || $0 == 95 || $0 == 96 || $0 == 91 }) else { return level }
        let whole = NSRange(location: mark.length, length: range.length - mark.length)
        var literal: [NSRange] = [], heavy: [NSRange] = []
        func isFree(_ match: NSTextCheckingResult) -> Bool { !literal.contains { NSIntersectionRange($0, match.range).length > 0 } }
        func edges(_ match: NSTextCheckingResult) {
            let mark = match.range(at: 1).length
            set(.mark, NSRange(location: match.range.location, length: mark))
            set(.mark, NSRange(location: NSMaxRange(match.range) - mark, length: mark))
        }
        for match in Self.inlineCode.matches(in: line, range: whole) {
            var code = base; code.isCode = true
            storage.addAttribute(.font, value: face.font(code), range: part(match.range))
            set(.code, match.range); edges(match)
            literal.append(match.range)
        }
        for match in Self.link.matches(in: line, range: whole) where isFree(match) {
            set(.mark, match.range(at: 1)); set(.mark, match.range(at: 3)); set(.link, match.range(at: 2))
            // Signs inside an address are part of it.
            literal.append(match.range(at: 3))
        }
        for match in Self.strong.matches(in: line, range: whole) where isFree(match) {
            var bold = base; bold.isBold = true
            storage.addAttribute(.font, value: face.font(bold), range: part(match.range(at: 2)))
            edges(match); heavy.append(match.range(at: 2))
        }
        for match in Self.emphasis.matches(in: line, range: whole) where isFree(match) {
            var slanted = base; slanted.isItalic = true
            storage.addAttribute(.font, value: face.font(slanted), range: part(match.range(at: 2)))
            slanted.isBold = true
            for one in heavy {
                let both = NSIntersectionRange(one, match.range(at: 2))
                if both.length > 0 { storage.addAttribute(.font, value: face.font(slanted), range: part(both)) }
            }
            edges(match)
        }
        return level
    }

    /// Added to the last space of a sign, so that the words stand a little away from it.
    private var gap: CGFloat { body.size * 0.25 }

    private func width(of sign: String) -> CGFloat {
        if let known = widths[sign] { return known }
        let width = sign.replacing("\t", with: "    ").size(withAttributes: [.font: font]).width + (sign.last == " " ? gap : 0)
        widths[sign] = width
        return width
    }
}

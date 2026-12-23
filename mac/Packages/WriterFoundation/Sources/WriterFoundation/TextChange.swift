import Foundation

/// The smallest set of replacements that turns one text into another, found by
/// sentence, so that a page can take in new words without being set anew.
public struct TextChange: Equatable, Sendable {
    /// In UTF-16 units of the old text.
    public let range: NSRange
    public let text: String

    /// From the beginning to the end, none touching another. Apply them from the
    /// end to the beginning and every range stays right.
    public static func between(_ old: String, _ new: String) -> [TextChange] {
        if old.utf8.elementsEqual(new.utf8) { return [] }
        let a = TextMerge.sentences(old), b = TextMerge.sentences(new)
        let partners = TextMerge.partners(of: a, in: b)
        var starts = [0]
        for sentence in a { starts.append(starts.last! + String(decoding: sentence.bytes, as: UTF8.self).utf16.count) }
        var found: [TextChange] = [], copied = 0
        func note(_ gone: Range<Int>, _ come: Range<Int>) {
            let old = String(decoding: a[gone].flatMap(\.bytes), as: UTF8.self), new = String(decoding: b[come].flatMap(\.bytes), as: UTF8.self)
            let same = common(Array(old), Array(new))
            let text = String(decoding: Array(new.utf16)[same.start..<(new.utf16.count - same.end)], as: UTF16.self)
            let range = NSRange(location: starts[gone.lowerBound] + same.start, length: old.utf16.count - same.start - same.end)
            guard range.length > 0 || !text.isEmpty else { return }
            if let last = found.last, NSMaxRange(last.range) == range.location {
                found[found.count - 1] = TextChange(range: NSRange(location: last.range.location, length: last.range.length + range.length), text: last.text + text)
            } else { found.append(TextChange(range: range, text: text)) }
        }
        // Sentences count as equal when only the space behind them differs. On
        // the page that space matters too.
        func settleSpaces(to end: Int) {
            for index in copied..<max(copied, end) { if let partner = partners[index], a[index].bytes != b[partner].bytes { note(index..<index + 1, partner..<partner + 1) } }
        }
        for change in TextMerge.changes(a.count, b.count, partners) {
            settleSpaces(to: change.old.lowerBound)
            note(change.old, change.new)
            copied = change.old.upperBound
        }
        settleSpaces(to: a.count)
        return found
    }

    /// What both share at the beginning and at the end, in whole characters.
    /// Swift calls "é" and "e" with an accent equal; the page and the file don't.
    private static func common(_ a: [Character], _ b: [Character]) -> (start: Int, end: Int) {
        func equal(_ x: Character, _ y: Character) -> Bool { x == y && x.utf16.elementsEqual(y.utf16) }
        var first = 0, last = 0, start = 0, end = 0
        while first < min(a.count, b.count), equal(a[first], b[first]) { start += a[first].utf16.count; first += 1 }
        while last < min(a.count, b.count) - first, equal(a[a.count - 1 - last], b[b.count - 1 - last]) { end += a[a.count - 1 - last].utf16.count; last += 1 }
        return (start, end)
    }

    /// Where a place in the old text lies after the changes. Words that come in
    /// exactly at the caret come after it.
    public static func place(_ location: Int, after changes: [TextChange]) -> Int {
        var moved = 0
        for change in changes {
            let length = change.text.utf16.count
            if change.range.location >= location { break }
            if NSMaxRange(change.range) <= location { moved += length - change.range.length; continue }
            return change.range.location + moved + min(location - change.range.location, length)
        }
        return location + moved
    }
}

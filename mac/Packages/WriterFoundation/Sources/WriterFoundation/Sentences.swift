/// What a sentence is, for ink, light, rhythm, moving, versions and listening.
///
/// The system's own tokenizers change between versions of macOS. Two Macs must
/// give the same answer, so the rules stand here.
public enum Sentences {
    /// The sentences of a line, as UTF-16 ranges. Together they are the line from
    /// `from` on: the spaces after a sentence belong to it, and so does the end of
    /// the line.
    /// - Parameter from: where the words begin, behind a mark such as "- ".
    public static func ranges(in line: [UInt16], from: Int = 0) -> [Range<Int>] {
        guard from < line.count else { return [] }
        var scalars: [Unicode.Scalar] = [], places: [Int] = []
        scalars.reserveCapacity(line.count - from); places.reserveCapacity(line.count - from)
        var iterator = line[from...].makeIterator(), decoder = UTF16(), place = from
        reading: while true {
            switch decoder.decode(&iterator) {
            case .emptyInput: break reading
            case .error: scalars.append("\u{FFFD}"); places.append(place); place += 1
            case .scalarValue(let one): scalars.append(one); places.append(place); place += UTF16.width(one)
            }
        }
        var out: [Range<Int>] = [], start = from, at = 0
        while at < scalars.count {
            guard isEnd(scalars[at]) else { at += 1; continue }
            let first = at
            while at < scalars.count, isEnd(scalars[at]) { at += 1 }
            let needsNoSpace = isWideEnd(scalars[at - 1]), isPoint = at == first + 1 && scalars[first] == "."
            while at < scalars.count, closers.contains(scalars[at]) { at += 1 }
            // French leaves a space before the closing sign.
            var beyond = at
            while beyond < scalars.count, isSpace(scalars[beyond]) { beyond += 1 }
            if beyond > at, beyond < scalars.count, scalars[beyond] == "»", beyond + 1 == scalars.count || isSpace(scalars[beyond + 1]) { at = beyond + 1 }
            guard at < scalars.count else { break }
            guard needsNoSpace || isSpace(scalars[at]) else { continue }
            while at < scalars.count, isSpace(scalars[at]) { at += 1 }
            guard at < scalars.count else { break }
            if startsSmall(scalars, at) || isPoint && isShortened(scalars, first, next: at) { continue }
            out.append(start..<places[at]); start = places[at]
        }
        out.append(start..<line.count)
        return out
    }

    /// How many sentences a text has. An empty line holds none.
    public static func count(in text: String) -> Int {
        text.utf16.split { $0 == 10 || $0 == 13 }.reduce(0) { count, row in
            let row = Array(row), length = LineMark(row).length
            guard row.dropFirst(length).contains(where: { $0 != 32 && $0 != 9 }) else { return count }
            return count + ranges(in: row, from: length).count
        }
    }

    /// The sentence that holds a place, or the last one at the end of the line.
    public static func index(of place: Int, in ranges: [Range<Int>]) -> Int? {
        ranges.firstIndex { place < $0.upperBound } ?? (ranges.isEmpty ? nil : ranges.count - 1)
    }

    /// Whether a sentence is finished, and whether a space was already typed after it.
    public static func ending(of sentence: some BidirectionalCollection<UInt16>) -> (isFinished: Bool, hasSpace: Bool) {
        var rest = sentence[...], hasSpace = false
        while let last = rest.last, last == 32 || last == 9 || last == 10 || last == 13 || last == 0xA0 { rest.removeLast(); hasSpace = true }
        while let last = rest.last, let one = Unicode.Scalar(last), closers.contains(one) { rest.removeLast() }
        return (rest.last.flatMap(Unicode.Scalar.init).map(isEnd) ?? false, hasSpace)
    }

    private static let closers: Set<Unicode.Scalar> = ["\"", "”", "“", "’", "'", "»", ")", "]", "*", "_"]
    private static let openers: Set<Unicode.Scalar> = ["\"", "“", "„", "‘", "‚", "'", "«", "»", "(", "[", "*", "_", "¿", "¡"]
    private static func isWideEnd(_ one: Unicode.Scalar) -> Bool { one == "。" || one == "！" || one == "？" }
    private static func isEnd(_ one: Unicode.Scalar) -> Bool { one == "." || one == "!" || one == "?" || one == "…" || isWideEnd(one) }
    private static func isSpace(_ one: Unicode.Scalar) -> Bool { one.properties.isWhitespace }
    private static func isLetter(_ one: Unicode.Scalar) -> Bool { one.properties.isAlphabetic }

    private static func startsSmall(_ scalars: [Unicode.Scalar], _ place: Int) -> Bool {
        var at = place
        while at < scalars.count, openers.contains(scalars[at]) { at += 1 }
        return at < scalars.count && scalars[at].properties.isLowercase
    }

    private static let short: Set<String> = [
        "z", "d", "u", "o", "B", "h", "e.g", "i.e", "bzw", "usw", "vgl", "Vgl", "ca", "Nr", "Dr", "Prof", "Mr", "Mrs", "Ms", "St", "vs", "etc", "p", "S", "No",
        "fig", "Fig", "env", "M", "Mme"
    ]
    private static let months: Set<String> = [
        "Januar", "Jänner", "Februar", "Feber", "März", "April", "Mai", "Juni", "Juli", "August", "September", "Oktober", "November", "Dezember",
        "January", "February", "March", "May", "June", "July", "October", "December", "Jan", "Feb", "Mär", "Mar", "Apr", "Jun", "Jul", "Aug", "Sep", "Sept", "Okt", "Oct", "Nov", "Dez", "Dec"
    ]

    /// A point that ends a shortened word or a number of a day, and no sentence.
    private static func isShortened(_ scalars: [Unicode.Scalar], _ point: Int, next: Int) -> Bool {
        var from = point
        while from > 0, isLetter(scalars[from - 1]) || scalars[from - 1] == "." && from > 1 && isLetter(scalars[from - 2]) { from -= 1 }
        if from < point {
            var word = String.UnicodeScalarView(); word.append(contentsOf: scalars[from..<point])
            let text = String(word), last = text.unicodeScalars.split(separator: ".").last ?? text.unicodeScalars[...]
            // A letter behind a number is a unit or a name, such as "7B".
            if from > 0, scalars[from - 1].properties.numericType != nil { return false }
            return short.contains(text) || last.count == 1 && last.first != "I" && last.first?.properties.isUppercase == true
        }
        while from > 0, ("0"..."9").contains(scalars[from - 1]) { from -= 1 }
        guard (1...2).contains(point - from), from == 0 || !",.:-/".unicodeScalars.contains(scalars[from - 1]) else { return false }
        var name = String.UnicodeScalarView()
        for one in scalars[next...] { guard isLetter(one) else { break }; name.append(one) }
        return months.contains(String(name))
    }
}

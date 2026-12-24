/// Brings two versions of one text together without losing a sentence.
///
/// The unit is the sentence, because a sentence is one thought: changes to
/// different sentences combine silently, and two different versions of the same
/// sentence are both kept, next to each other, for the author to choose from.
/// The result is the same on every Mac, whichever side is named first.
///
/// Why nothing can vanish: a sentence is left out only where one side removed it
/// and the other side left it as it was in `base`. That holds for every base both
/// sides have taken in, so an old or a missing base can bring a deleted sentence
/// back, but can never lose one. What both sides have is checked at the end.
public enum TextMerge {
    /// A place both sides wrote at, where the text now holds both, one after the
    /// other. The mark ends by itself as soon as the author touches either part.
    public struct Place: Hashable, Sendable, Codable {
        public let first: String, second: String
        /// Two versions of the same sentence. Otherwise both sides only added something here.
        public let isChoice: Bool
        public init(first: String, second: String, isChoice: Bool) { (self.first, self.second, self.isChoice) = (first, second, isChoice) }
        public func isOpen(in text: String) -> Bool { text.contains(first + second) }
    }

    public static func merge(base: String?, _ one: String, _ other: String) -> (text: String, places: [Place]) {
        if one == other { return (one, []) }
        // A fixed order makes the result independent of who is "local".
        let (left, right) = one.utf8.lexicographicallyPrecedes(other.utf8) ? (one, other) : (other, one)
        if base == left { return (right, []) }
        if base == right { return (left, []) }
        let a = sentences(left), b = sentences(right)
        // Without a base, whatever both sides have in common is taken as one.
        let o = base.map(sentences) ?? zip(a, partners(of: a, in: b)).compactMap { $1 == nil ? nil : $0 }
        let inA = partners(of: o, in: a), inB = partners(of: o, in: b)
        var changesA = changes(o.count, a.count, inA)[...], changesB = changes(o.count, b.count, inB)[...]

        var out = Page(), places: [Place] = [], at = 0
        /// What neither side touched. Only the space behind it may differ.
        func copy(to end: Int) {
            for i in at..<end { let x = a[inA[i]!], y = b[inB[i]!]; out.append(x.bytes.count > y.bytes.count ? x : y) }
        }
        while let start = [changesA.first, changesB.first].compactMap(\.self).min(by: { ($0.old.lowerBound, $0.old.upperBound) < ($1.old.lowerBound, $1.old.upperBound) }) {
            // Everything either side did to the same stretch of the base.
            var old = start.old, fromA: [Sentence] = [], fromB: [Sentence] = []
            func touches(_ change: Change?) -> Bool { change.map { $0.old == old || $0.old.lowerBound < old.upperBound } ?? false }
            while true {
                if touches(changesA.first) { let c = changesA.removeFirst(); old = old.lowerBound..<max(old.upperBound, c.old.upperBound); fromA += a[c.new] }
                else if touches(changesB.first) { let c = changesB.removeFirst(); old = old.lowerBound..<max(old.upperBound, c.old.upperBound); fromB += b[c.new] }
                else { break }
            }
            copy(to: old.lowerBound)
            settle(fromA[...], fromB[...], isChoice: !old.isEmpty, into: &out, &places)
            at = old.upperBound
        }
        copy(to: o.count)
        // Twins can hide each other: of two equal sentences one side removed the
        // first and the other side the second. Then what both have counts as the base.
        if base != nil, !Set(a).intersection(b).isSubset(of: out.sentences) { return merge(base: nil, one, other) }
        return (out.text, places)
    }

    /// What replaces a stretch of the base that both sides may have changed.
    private static func settle(_ a: ArraySlice<Sentence>, _ b: ArraySlice<Sentence>, isChoice: Bool, into out: inout Page, _ places: inout [Place]) {
        var a = a, b = b, tail: [Sentence] = []
        // What both sides wrote alike appears once.
        while let x = a.first, x == b.first { out.append(x); a.removeFirst(); b.removeFirst() }
        while let x = a.last, x == b.last { tail.insert(x, at: 0); a.removeLast(); b.removeLast() }
        // One side only wrote on: its version already holds the other.
        if holds(a, b) { b = [] } else if holds(b, a) { a = [] }
        if !a.isEmpty, !b.isEmpty {
            let start = out.bytes.count
            for x in a { out.append(x) }
            out.separate(byParagraph: a.contains(.newline) || b.contains(.newline))
            let middle = out.bytes.count
            for x in b { out.append(x) }
            places.append(Place(first: String(decoding: out.bytes[start..<middle], as: UTF8.self), second: String(decoding: out.bytes[middle...], as: UTF8.self), isChoice: isChoice))
        } else { for x in a + b { out.append(x) } }
        for x in tail { out.append(x) }
    }

    private static func holds(_ long: ArraySlice<Sentence>, _ short: ArraySlice<Sentence>) -> Bool {
        guard let last = short.last else { return true }
        guard long.count >= short.count, long.prefix(short.count - 1).elementsEqual(short.dropLast()) else { return false }
        return long[long.startIndex + short.count - 1].words.starts(with: last.words)
    }

    /// A sentence with the space behind it. The space doesn't count when sentences are compared.
    struct Sentence: Hashable, Sendable {
        static let newline = Sentence([0x0A])
        let bytes: [UInt8], words: ArraySlice<UInt8>
        init(_ bytes: [UInt8]) { self.bytes = bytes; words = bytes == [0x0A] ? bytes[...] : bytes[..<((bytes.lastIndex { !Page.isSpace($0) } ?? -1) + 1)] }
        static func == (a: Self, b: Self) -> Bool { a.words == b.words }
        func hash(into hasher: inout Hasher) { words.withUnsafeBytes { hasher.combine(bytes: $0) } }
    }

    /// The text as it is put together.
    private struct Page {
        var bytes: [UInt8] = [], sentences = Set<Sentence>()
        var text: String { String(decoding: bytes, as: UTF8.self) }
        static func isSpace(_ byte: UInt8) -> Bool { [0x20, 0x09, 0x0A, 0x0D].contains(byte) }
        /// A sentence that ended its paragraph may now be followed by another one.
        mutating func append(_ sentence: Sentence) {
            if let next = sentence.bytes.first, !Self.isSpace(next) { separate(byParagraph: false) }
            bytes += sentence.bytes; sentences.insert(sentence)
        }
        mutating func separate(byParagraph: Bool) {
            if let last = bytes.last, !Self.isSpace(last) { bytes += byParagraph ? [0x0A, 0x0A] : [0x20] }
        }
    }

    struct Change { let old: Range<Int>, new: Range<Int> }

    static func changes(_ old: Int, _ new: Int, _ partners: [Int?]) -> [Change] {
        var out: [Change] = [], i = 0, j = 0
        for (at, partner) in partners.enumerated() {
            guard let partner else { continue }
            if i < at || j < partner { out.append(Change(old: i..<at, new: j..<partner)) }
            i = at + 1; j = partner + 1
        }
        if i < old || j < new { out.append(Change(old: i..<old, new: j..<new)) }
        return out
    }

    /// Own rules, not the system's: every Mac and every system version has to cut
    /// the same text at the same places. A wrong cut after "e.g." is harmless.
    static func sentences(_ text: String) -> [Sentence] {
        let bytes = Array(text.utf8)
        var out: [Sentence] = [], start = 0, i = 0
        func has(_ x: [UInt8], at i: Int) -> Bool { i + x.count <= bytes.count && bytes[i..<i + x.count].elementsEqual(x) }
        func end(at i: Int) -> Int? {
            if [0x2E, 0x21, 0x3F].contains(bytes[i]) { return i + 1 }                                   // . ! ?
            return bytes[i] >= 0xE2 && (has([0xE2, 0x80, 0xA6], at: i) || has([0xE3, 0x80, 0x82], at: i)) ? i + 3 : nil     // … 。
        }
        while i < bytes.count {
            if bytes[i] == 0x0A {
                if start < i { out.append(Sentence(Array(bytes[start..<i]))) }
                out.append(.newline); i += 1; start = i
            } else if var stop = end(at: i) {
                while stop < bytes.count, let more = end(at: stop) { stop = more }
                closing: while stop < bytes.count {                                                      // " ' ) ] * _ and ’ “ ”
                    if [0x22, 0x27, 0x29, 0x5D, 0x2A, 0x5F].contains(bytes[stop]) { stop += 1 }
                    else if has([0xE2, 0x80, 0x99], at: stop) || has([0xE2, 0x80, 0x9C], at: stop) || has([0xE2, 0x80, 0x9D], at: stop) { stop += 3 }
                    else { break closing }
                }
                if stop < bytes.count, bytes[stop] == 0x20 || bytes[stop] == 0x09 {
                    while stop < bytes.count, bytes[stop] == 0x20 || bytes[stop] == 0x09 { stop += 1 }
                    out.append(Sentence(Array(bytes[start..<stop]))); start = stop
                }
                i = stop
            } else { i += 1 }
        }
        if start < bytes.count { out.append(Sentence(Array(bytes[start...]))) }
        return out
    }

    /// For every sentence of `o` its partner in `x`, in order. Sentences that
    /// occur once on both sides are the anchors, so a novel takes milliseconds
    /// and a moved paragraph doesn't pull its neighbours apart.
    static func partners(of o: [Sentence], in x: [Sentence]) -> [Int?] {
        var result = [Int?](repeating: nil, count: o.count)
        var open = [(o.indices, x.indices)]
        while var (a, b) = open.popLast() {
            while let i = a.first, let j = b.first, o[i] == x[j] { result[i] = j; a.removeFirst(); b.removeFirst() }
            while let i = a.last, let j = b.last, o[i] == x[j] { result[i] = j; a.removeLast(); b.removeLast() }
            if a.isEmpty || b.isEmpty { continue }
            var seen: [Sentence: (inA: Int, inB: Int, i: Int, j: Int)] = [:]
            for i in a { seen[o[i], default: (0, 0, 0, 0)].inA += 1; seen[o[i]]!.i = i }
            for j in b where seen[x[j]] != nil { seen[x[j]]!.inB += 1; seen[x[j]]!.j = j }
            let anchors = rising(seen.values.filter { $0.inA == 1 && $0.inB == 1 }.map { ($0.i, $0.j) }.sorted { $0.0 < $1.0 })
            if anchors.isEmpty {
                // Only repeated or no common sentences. Large stretches are simply different.
                guard a.count * b.count <= 250_000 else { continue }
                var gone = Set<Int>(), new = Set<Int>()
                for change in Array(x[b]).difference(from: Array(o[a])) {
                    switch change { case .remove(let at, _, _): gone.insert(at); case .insert(let at, _, _): new.insert(at) }
                }
                var j = 0
                for i in 0..<a.count where !gone.contains(i) { while new.contains(j) { j += 1 }; result[a.lowerBound + i] = b.lowerBound + j; j += 1 }
                continue
            }
            var i = a.lowerBound, j = b.lowerBound
            for (atI, atJ) in anchors { result[atI] = atJ; open.append((i..<atI, j..<atJ)); i = atI + 1; j = atJ + 1 }
            open.append((i..<a.upperBound, j..<b.upperBound))
        }
        return result
    }

    /// The longest run of pairs whose second number also rises.
    private static func rising(_ pairs: [(Int, Int)]) -> [(Int, Int)] {
        var tops: [Int] = [], before = [Int?](repeating: nil, count: pairs.count)
        for p in pairs.indices {
            var low = 0, high = tops.count
            while low < high { let mid = (low + high) / 2; if pairs[tops[mid]].1 < pairs[p].1 { low = mid + 1 } else { high = mid } }
            before[p] = low > 0 ? tops[low - 1] : nil
            if low == tops.count { tops.append(p) } else { tops[low] = p }
        }
        var run: [(Int, Int)] = [], at = tops.last
        while let p = at { run.append(pairs[p]); at = before[p] }
        return run.reversed()
    }
}

extension TextMerge {
    /// How much of an earlier version is still there, from 0 to 1. Used to tell
    /// a text that was rewritten from another text under the same name.
    public static func share(of earlier: String, in text: String) -> Double {
        func words(_ text: String) -> Set<Sentence> { Set(sentences(text).filter { !$0.words.isEmpty && $0 != .newline }) }
        let before = words(earlier)
        guard !before.isEmpty else { return words(text).isEmpty ? 1 : 0 }
        return Double(before.intersection(words(text)).count) / Double(before.count)
    }
}

extension TextMerge {
    /// The bytes of each sentence, one after the other the whole text.
    public static func sentenceBytes(_ text: String) -> [[UInt8]] { sentences(text).map { Array($0.bytes) } }
}

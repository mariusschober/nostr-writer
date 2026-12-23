/// What others can know of a text that lies in a file and is open here.
///
/// Another program, or a cloud drive, may have read the file an hour ago and now
/// writes what it held then, with its own change. Compared with the last saved
/// text it seems to have deleted everything written since. It has not: it never
/// saw it. A sentence can only have been removed by someone who has seen it, and
/// someone has seen it only if what they write also holds a sentence from here
/// that is as young or younger.
///
/// One mistake stays possible, and it is the harmless one: a sentence that another
/// program removes right after it was written here stays, until it is removed here.
///
/// It lives as long as the text is open. Not on the main thread: it reads the
/// whole text at every save.
public struct FileMemory: Sendable {
    /// The second "Yes." of a text is another sentence than the first.
    private struct Key: Hashable, Sendable {
        let sentence: TextMerge.Sentence, count: Int
        var isBreak: Bool { sentence == .newline }
        /// Two people may both write "Yes." without having read each other.
        var isProof: Bool { count == 1 && sentence.words.count >= 16 }
    }

    private var saves = 0, last: [Key]
    /// At which save a sentence first went into the file from here. What came
    /// through the file has no number: the others know it.
    private var born: [Key: Int] = [:], known: Set<Key>
    /// At which save a sentence was gone from the page, and how often others have
    /// brought it back in all.
    private var cut: [Key: Int] = [:], back: [Key: Int] = [:]
    /// The page as it was after others wrote the last time.
    private var settled: String?

    public init(opened text: String) { last = Self.keys(text); known = Set(last) }

    /// The page was written to the file.
    public mutating func saved(_ text: String) {
        let keys = Self.keys(text), now = Set(keys)
        saves += 1
        for x in now where known.insert(x).inserted { born[x] = saves }
        for x in last where !x.isBreak && !now.contains(x) { cut[x] = saves }
        for x in now { cut[x] = nil }
        last = keys
    }

    /// Others have written `theirs` into the file. Returns what belongs on the page.
    public mutating func takeIn(_ theirs: String, page: String) -> (text: String, places: [TextMerge.Place]) {
        if theirs == page { settled = page; return (page, []) }
        let found = Self.keys(theirs), there = Set(found), mine = Set(Self.keys(page))
        let seen = there.compactMap { $0.isProof ? born[$0] : nil }.max() ?? 0
        // What they can't have seen, they haven't removed. An unseen sentence takes
        // the line breaks before it along, the last one also those behind it.
        var base: [Key] = [], isSeen = !last.isEmpty && last.last { !$0.isBreak }.map { there.contains($0) || (born[$0] ?? 0) <= seen } ?? true
        for x in last.reversed() {
            if !x.isBreak { isSeen = there.contains(x) || (born[x] ?? 0) <= seen }
            if isSeen { base.append(x) }
        }
        base.reverse()
        // What was cut here since they read the file, they only still have. After
        // three times they mean it; without that, two Macs could go on for ever.
        var other: [Key] = []
        for x in found {
            if let gone = cut[x], gone > seen, !mine.contains(x), back[x, default: 0] < 3 { back[x, default: 0] += 1 } else { other.append(x) }
        }
        known.formUnion(there)
        var result = TextMerge.merge(base: Self.text(base), page, Self.text(other))
        // The same sentences in another order: both sides have to choose the same one.
        if page == settled, result.text < theirs, Self.isSame(result.text, theirs) { result = (theirs, []) }
        settled = result.text
        return result
    }

    private static func keys(_ text: String) -> [Key] {
        var count: [TextMerge.Sentence: Int] = [:]
        return TextMerge.sentences(text).map { count[$0, default: 0] += 1; return Key(sentence: $0, count: count[$0]!) }
    }
    private static func text(_ keys: [Key]) -> String { String(decoding: keys.flatMap(\.sentence.bytes), as: UTF8.self) }
    private static func isSame(_ a: String, _ b: String) -> Bool { Set(keys(a).filter { !$0.isBreak }) == Set(keys(b).filter { !$0.isBreak }) }
}

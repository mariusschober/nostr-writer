import Foundation

/// The text of an article exactly as it goes out: words, tags and what the
/// author should look at first. The author's file never changes, and the page
/// shown before publishing is drawn from this result.
public struct PublicText: Equatable, Sendable {
    /// Somebody a text speaks about.
    public struct Person: Codable, Hashable, Sendable {
        public var key: String
        public var relay: String?
        public var name: String?
        public init(key: String, relay: String? = nil, name: String? = nil) { self.key = key; self.relay = relay; self.name = name }
    }

    /// A picture that has a public address.
    public struct Sent: Codable, Hashable, Sendable {
        public var address: String
        /// What the server holds: type, size in pixels, SHA-256.
        public var type: String
        public var width: Int, height: Int
        public var digest: String
        public init(address: String, type: String, width: Int, height: Int, digest: String) {
            self.address = address; self.type = type; self.width = width; self.height = height; self.digest = digest
        }
    }

    /// What the author has settled beside the text.
    public struct Side: Equatable, Sendable {
        public var title: String?
        /// Stands in where neither the author nor the text gives a title.
        public var name = ""
        public var summary: String?
        public var topics: [String] = []
        public var cover: String?
        public var people: [String: Person] = [:]
        /// By the path as it stands in the text.
        public var pictures: [String: Sent] = [:]
        /// The `naddr` of the author's own published texts, by path.
        public var articles: [String: String] = [:]
        public init() {}
    }

    public struct Picture: Equatable, Sendable {
        /// As it stands in the text, percent-decoded.
        public let path: String
        public let description: String
        public let sent: Sent?
        /// What stands in the article until the picture has an address.
        public let stand: String
    }

    public struct Mention: Equatable, Sendable {
        public let name: String
        public let person: Person?
    }

    public struct Remark: Equatable, Sendable {
        public let text: String
        /// Words of the source to look for when the author clicks.
        public let words: String?
        /// Nothing goes out while this stands.
        public var stops = false
        public init(text: String, words: String?, stops: Bool = false) { self.text = text; self.words = words; self.stops = stops }
    }

    public var title = ""
    public var summary = ""
    public var topics: [String] = []
    /// Those that stand in the text itself and leave only with their words.
    public var topicsInText: [String] = []
    public var content = ""
    /// Everything but `d` and `published_at`, which belong to the address.
    public var tags: [[String]] = []
    public var pictures: [Picture] = []
    public var people: [Mention] = []
    /// Links to texts of one's own that aren't published.
    public var links: [String] = []
    public var remarks: [Remark] = []

    public init() {}

    /// The scheme that marks a picture without an address. It never goes out.
    public static let standIn = "picture-on-this-mac:"
    public var waitingPictures: [Picture] { pictures.filter { $0.sent == nil } }
    public var isReady: Bool { waitingPictures.isEmpty && !remarks.contains(where: \.stops) && !title.isEmpty && content.contains { !$0.isWhitespace } }

    /// In the order the plan of the format gives: identity first, then what the
    /// reader sees, then what the text points to.
    public func tags(identifier: String, publishedAt: Int64) -> [[String]] {
        let head = tags.prefix { ["title", "summary", "image"].contains($0[0]) }
        return [["d", identifier]] + head + [["published_at", String(publishedAt)]] + tags.dropFirst(head.count)
    }

    // MARK: Making

    public static func make(source: String, side: Side = Side(), language: String? = nil) -> PublicText {
        var work = Work(side: side)
        var text = Work.plainEnds(source)
        let front = Work.takeFrontMatter(&text)
        text = work.withoutCommentsAndCode(text)
        text = work.withoutHTML(text)

        var result = PublicText()
        let heading = work.firstHeading(text)
        result.title = (Work.set(side.title) ?? Work.set(front.title) ?? Work.set(heading) ?? side.name).trimmingCharacters(in: .whitespacesAndNewlines)
        text = work.withoutTitle(text, title: result.title)
        text = work.inlineReferences(text)
        text = work.pictures(text)
        text = work.links(text)
        text = work.paragraphs(text)
        text = work.peopleAndPosts(text)
        let written = work.topics(text)
        result.content = work.unmasked(text)

        result.summary = (Work.set(side.summary) ?? Work.set(front.summary) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        result.topicsInText = written
        result.topics = Work.unique((side.topics.isEmpty ? front.topics : side.topics).flatMap(ArticleMetadata.topics(from:)) + written)
        result.pictures = work.found
        result.people = work.mentions
        result.links = work.unpublished
        result.remarks = work.remarks(title: result.title)

        result.tags = [["title", result.title]]
        if !result.summary.isEmpty { result.tags.append(["summary", result.summary]) }
        if let cover = Work.set(side.cover) { result.tags.append(["image", cover]) }
        result.tags += result.topics.map { ["t", $0] } + work.p + work.q
        var described: Set<String> = []
        for picture in work.found { if let sent = picture.sent, described.insert(sent.address).inserted { result.tags.append(Work.imeta(sent, picture.description)) } }
        if let language, language.count == 2 { result.tags += [["L", "ISO-639-1"], ["l", language.lowercased(), "ISO-639-1"]] }
        return result
    }

    /// One sentence for the feed: people, posts and topics count there too.
    public static func note(_ source: String, people: [String: Person] = [:]) -> PublicText {
        var side = Side()
        side.people = people
        var work = Work(side: side)
        var text = work.addresses(Work.plainEnds(source).trimmingCharacters(in: .whitespacesAndNewlines))
        text = work.peopleAndPosts(text)
        var result = PublicText()
        result.topicsInText = work.topics(text)
        result.topics = result.topicsInText
        result.content = work.unmasked(text)
        result.people = work.mentions
        result.remarks = work.remarks(title: "-")
        result.tags = result.topics.map { ["t", $0] } + work.p + work.q
        return result
    }
}

/// One pass over one text. What must not be touched again is taken out and a
/// mark that no text uses stands in its place until the end.
private struct Work {
    static let open = mark(0xFDD0), close = mark(0xFDD1), gone = mark(0xFDD2)
    private static func mark(_ number: UInt32) -> Character { Character(Unicode.Scalar(number)!) }
    let side: PublicText.Side
    var kept: [String] = []
    var found: [PublicText.Picture] = []
    var mentions: [PublicText.Mention] = []
    var unpublished: [String] = []
    var p: [[String]] = [], q: [[String]] = []
    var hadHTML: String?, openComment = false, localLink: String?, secret: String?

    static func set(_ text: String?) -> String? { text.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } }
    static func unique(_ words: [String]) -> [String] { var seen: Set<String> = []; return words.filter { seen.insert($0).inserted } }

    static func plainEnds(_ source: String) -> String {
        var scalars = String.UnicodeScalarView()
        var wasReturn = false
        for scalar in source.unicodeScalars {
            switch scalar {
            case _ where 0xFDD0...0xFDD2 ~= scalar.value: continue
            case "\r": scalars.append("\n"); wasReturn = true; continue
            case "\n": if !wasReturn { scalars.append("\n") }
            case "\u{FEFF}": if !scalars.isEmpty { scalars.append(scalar) }
            default: scalars.append(scalar)
            }
            wasReturn = false
        }
        return String(scalars)
    }

    mutating func keep(_ text: String) -> String {
        kept.append(text)
        return "\(Self.open)\(kept.count - 1)\(Self.close)"
    }

    /// Something kept may hold something kept earlier.
    func unmasked(_ text: String) -> String {
        guard text.contains(Self.open) else { return text }
        var result = "", rest = text[...]
        while let start = rest.firstIndex(of: Self.open), let end = rest[start...].firstIndex(of: Self.close) {
            result += rest[..<start]
            if let number = Int(rest[rest.index(after: start)..<end]), kept.indices.contains(number) { result += unmasked(kept[number]) }
            rest = rest[rest.index(after: end)...]
        }
        return result + rest
    }

    // MARK: Patterns

    private static let patterns = Patterns()
    private final class Patterns: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [String: NSRegularExpression] = [:]
        func get(_ pattern: String) -> NSRegularExpression {
            lock.withLock {
                if let known = made[pattern] { return known }
                // The patterns are written below and tested, never made from a text.
                let new = try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
                made[pattern] = new
                return new
            }
        }
    }

    /// Hands every match with its groups to `change`; nil leaves it alone.
    private static func replace(_ pattern: String, in text: String, _ change: ([String]) -> String?) -> String {
        let whole = text as NSString
        let matches = patterns.get(pattern).matches(in: text, range: NSRange(location: 0, length: whole.length))
        guard !matches.isEmpty else { return text }
        var result = "", end = 0
        for match in matches {
            let groups = (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : whole.substring(with: match.range(at: $0)) }
            guard let new = change(groups) else { continue }
            result += whole.substring(with: NSRange(location: end, length: match.range.location - end)) + new
            end = NSMaxRange(match.range)
        }
        return result + whole.substring(from: end)
    }

    private static func fits(_ pattern: String, _ text: String) -> Bool {
        patterns.get(pattern).firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    // MARK: Front matter

    struct Front { var title: String?, summary: String?, topics: [String] = [] }

    static func takeFrontMatter(_ text: inout String) -> Front {
        var front = Front()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count > 2, lines[0].trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return front }
        let inside = lines[1..<end]
        // A line across the page at the top of a text is not front matter.
        guard inside.contains(where: { fits(#"^[\p{L}\p{N}_-]+\s*:(\s|$)"#, String($0)) }),
              inside.allSatisfy({ fits(#"^(\s*$|\s*#|\s+\S|\s*-\s|[\p{L}\p{N}_ -]+:(\s|$)|[\]}])"#, String($0)) }) else { return front }
        var list = false
        func bare(_ text: some StringProtocol) -> String {
            let text = text.trimmingCharacters(in: .whitespaces)
            guard text.count > 1, let first = text.first, first == text.last, first == "\"" || first == "'" else { return text }
            return String(text.dropFirst().dropLast())
        }
        for line in inside {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if list, trimmed.hasPrefix("- ") { front.topics.append(bare(trimmed.dropFirst(2))); continue }
            guard let colon = line.firstIndex(of: ":"), line.first?.isWhitespace == false else { continue }
            list = false
            let value = bare(line[line.index(after: colon)...])
            switch line[..<colon].lowercased() {
            case "title": front.title = value
            case "summary": front.summary = value
            case "description": front.summary = front.summary ?? value
            case "tags", "topics", "keywords":
                list = value.isEmpty
                front.topics += value.trimmingCharacters(in: .init(charactersIn: "[]")).split(separator: ",").map { bare($0) }.filter { !$0.isEmpty }
            default: break
            }
        }
        text = lines[(end + 1)...].joined(separator: "\n")
        return front
    }

    // MARK: Comments and code

    /// Whichever begins first counts: a comment may quote code, and code may
    /// show a comment.
    mutating func withoutCommentsAndCode(_ text: String) -> String {
        let characters = Array(text)
        var result = "", index = 0, wasBlank = true, isInList = false

        func lineEnd(_ start: Int) -> Int { characters[start...].firstIndex(of: "\n") ?? characters.count }
        func run(_ character: Character, at start: Int) -> Int {
            var end = start
            while end < characters.count, characters[end] == character { end += 1 }
            return end - start
        }
        func begins(_ words: String, at start: Int) -> Bool {
            let words = Array(words)
            return start + words.count <= characters.count && characters[start..<(start + words.count)].elementsEqual(words)
        }

        while index < characters.count {
            if index == 0 || characters[index - 1] == "\n", result.isEmpty || result.last == "\n" {
                let end = lineEnd(index), line = characters[index..<end]
                let indent = line.prefix { $0 == " " }.count
                // A fence, possibly inside a quotation or a list.
                var start = index
                while start < end, characters[start] == " " || characters[start] == ">" { start += 1 }
                if start < end, characters[start] == "`" || characters[start] == "~" {
                    let mark = characters[start], length = run(mark, at: start)
                    if length >= 3, mark == "~" || !characters[(start + length)..<end].contains("`") {
                        var close = min(end + 1, characters.count), last = characters.count
                        while close < characters.count {
                            let next = lineEnd(close)
                            var inside = close
                            while inside < next, characters[inside] == " " || characters[inside] == ">" { inside += 1 }
                            let count = inside < next && characters[inside] == mark ? run(mark, at: inside) : 0
                            if count >= length, characters[(inside + count)..<next].allSatisfy(\.isWhitespace) { last = next; break }
                            close = next + 1
                        }
                        result += keep(String(characters[index..<last]))
                        index = last; wasBlank = false
                        continue
                    }
                }
                let isBlank = line.allSatisfy(\.isWhitespace)
                if !isBlank, wasBlank, !isInList, indent >= 4 || line.first == "\t" {
                    var last = end, next = end + 1
                    while next < characters.count {
                        let stop = lineEnd(next), more = characters[next..<stop]
                        if more.first == "\t" || more.prefix(4).count == 4 && more.prefix(4).allSatisfy({ $0 == " " }) { if !more.allSatisfy(\.isWhitespace) { last = stop } }
                        else if !more.allSatisfy(\.isWhitespace) { break }
                        next = stop + 1
                    }
                    result += keep(String(characters[index..<last]))
                    index = last; wasBlank = false
                    continue
                }
                if !isBlank {
                    if Self.fits(#"^\s*([-*+]|\d{1,9}[.)])(\s|$)"#, String(line)) { isInList = true }
                    else if wasBlank, indent == 0, line.first != "\t" { isInList = false }
                }
                wasBlank = isBlank
            }
            let character = characters[index]
            if character == "\\", index + 1 < characters.count, characters[index + 1] != "\n" {
                result.append(character); result.append(characters[index + 1]); index += 2
            } else if character == "<", begins("<!--", at: index) {
                var end = index + 4
                while end < characters.count, !begins("-->", at: end) { end += 1 }
                if end >= characters.count { openComment = true }
                result.append(Self.gone)
                index = min(end + 3, characters.count)
            } else if character == "`" {
                let length = run("`", at: index)
                var end = index + length, close: Int?
                while end < characters.count {
                    if characters[end] == "`" {
                        let count = run("`", at: end)
                        if count == length { close = end + count; break }
                        end += count
                    } else if characters[end] == "\n", end + 1 < characters.count, characters[(end + 1)..<lineEnd(end + 1)].allSatisfy(\.isWhitespace) { break }
                    else { end += 1 }
                }
                if let close { result += keep(String(characters[index..<close])); index = close }
                else { result += String(repeating: "`", count: length); index += length }
            } else { result.append(character); index += 1 }
        }
        return Self.tidied(result)
    }

    /// Takes the marks of what went away, with the lines that held nothing else.
    private static func tidied(_ text: String) -> String {
        guard text.contains(gone) else { return text }
        var lines: [String] = []
        var skipBlank = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let isBlank = line.allSatisfy(\.isWhitespace)
            if !line.contains(gone) {
                if skipBlank, isBlank { skipBlank = false; continue }
                skipBlank = false
                lines.append(String(line)); continue
            }
            if line.allSatisfy({ $0 == gone || $0.isWhitespace }) {
                skipBlank = skipBlank || (lines.last.map { $0.allSatisfy(\.isWhitespace) } ?? true)
                continue
            }
            var clean = replace("(^|[ \\t])\(gone)+([ \\t]|$)", in: String(line)) { groups in
                groups[2].isEmpty ? "" : groups[1]
            }
            clean.removeAll { $0 == gone }
            lines.append(clean)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: HTML

    mutating func withoutHTML(_ text: String) -> String {
        var text = text
        let tag = #"(?<!\\|\]\(|\]: )</?([A-Za-z][A-Za-z0-9-]*)(\s[^<>]*)?/?>|(?<!\\)<(!--)"#
        while true {
            var first: String?
            let next = Self.replace(tag, in: text) { groups in
                first = first ?? groups[0]
                return groups[1].lowercased() == "br" ? "\(Self.gone)\(Self.close)\(Self.gone)" : String(Self.gone)
            }
            guard let first else { break }
            hadHTML = hadHTML ?? first
            // A break in a table would end its row.
            var lines = next.components(separatedBy: "\n")
            for index in lines.indices where lines[index].contains("\(Self.gone)\(Self.close)\(Self.gone)") {
                let mark = "\(Self.gone)\(Self.close)\(Self.gone)", isRow = lines[index].drop { $0 == " " }.first == "|"
                lines[index] = lines[index].replacingOccurrences(of: mark, with: isRow ? " " : "  \n")
                while lines[index].hasSuffix("  \n") { lines[index].removeLast(); }
            }
            text = Self.tidied(lines.joined(separator: "\n"))
        }
        return text
    }

    // MARK: Title

    func firstHeading(_ text: String) -> String? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            let line = String(line)
            if Self.fits(#"^ {0,3}#{1,6}[ \t]+\S"#, line) {
                let words = line.trimmingCharacters(in: .whitespaces).drop { $0 == "#" }
                return plainWords(Self.replace(#"(^|[ \t]+)#+[ \t]*$"#, in: String(words)) { _ in "" })
            }
            if index + 1 < lines.count, !line.allSatisfy(\.isWhitespace), Self.fits(#"^ {0,3}=+[ \t]*$"#, String(lines[index + 1])) { return plainWords(line) }
        }
        return nil
    }

    /// Words without the marks around them.
    private func plainWords(_ text: String) -> String {
        var text = text
        text = Self.replace(#"!?\[([^\[\]]*)\]\([^()]*\)"#, in: text) { $0[1] }
        text = unmasked(text)
        text = Self.replace(#"\\([!-/:-@\[-`{-~])"#, in: text) { $0[1] }
        text = text.replacingOccurrences(of: "**", with: "").filter { !"*`".contains($0) }
        text = Self.replace(#"(?<![\p{L}\p{N}])_+(?=\S)|(?<=\S)_+(?![\p{L}\p{N}])"#, in: text) { _ in "" }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Readers show the title above the text, so a first heading that only
    /// repeats it stays in the file and out of the article.
    func withoutTitle(_ source: String, title: String) -> String {
        var lines = source.split(separator: "\n", omittingEmptySubsequences: false)[...]
        func dropBlankLines() { while let line = lines.first, line.allSatisfy(\.isWhitespace) { lines.removeFirst() } }
        dropBlankLines()
        let whole = lines.joined(separator: "\n")
        guard let first = lines.popFirst(), !first.hasPrefix("    "), !first.hasPrefix("\t") else { return whole }
        let line = first.trimmingCharacters(in: .whitespaces)
        func same(_ heading: String) -> Bool {
            let title = title.trimmingCharacters(in: .whitespacesAndNewlines), heading = plainWords(heading)
            return !title.isEmpty && (heading == title || heading == plainWords(title))
        }
        if line.hasPrefix("# ") || line.hasPrefix("#\t") {
            guard same(Self.replace(#"(^|[ \t]+)#+[ \t]*$"#, in: String(line.dropFirst())) { _ in "" }) else { return whole }
        } else {
            guard let underline = lines.popFirst(), Self.fits(#"^ {0,3}=+[ \t]*$"#, String(underline)), same(line) else { return whole }
        }
        dropBlankLines()
        return lines.joined(separator: "\n")
    }

    // MARK: Pictures and links

    private static let target = #"[ \t]*(<[^<>\n]*>|[^()<>\n"]*?\.(?:md|markdown|txt|png|jpe?g|gif|heic|webp|tiff?|avif)(?:#[^()<>\n"]*?)?(?=[ \t]*(?:\)|"|'))|(?:[^\s()\\]|\\.)*(?:\([^\s()]*\)[^\s()]*)*)([ \t]+(?:"[^"\n]*"|'[^'\n]*'))?[ \t]*"#

    private static func address(_ text: String) -> String {
        var text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("<"), text.hasSuffix(">") { text = String(text.dropFirst().dropLast()) }
        return text
    }

    private static func isOnTheWeb(_ address: String) -> Bool { fits(#"^(?i:https?://|mailto:|tel:|#|//)"#, address) }

    /// `[words][here]` with `[here]: On light.md` far below: only addresses that
    /// can't go out as they are are brought to their words.
    func inlineReferences(_ text: String) -> String {
        var places: [String: String] = [:]
        let rest = Self.replace(#"^ {0,3}\[([^\]\n^][^\]\n]*)\]:[ \t]*(<[^<>\n]*>|\S+)([ \t]+(?:"[^"\n]*"|'[^'\n]*'))?[ \t]*(?:\n|\z)"#, in: text) { groups in
            guard !Self.isOnTheWeb(Self.address(groups[2])) else { return nil }
            let name = groups[1].lowercased()
            if places[name] == nil { places[name] = groups[2] + groups[3] }
            return ""
        }
        guard !places.isEmpty else { return text }
        return Self.replace(#"(?<!\\)(!?)\[([^\[\]\n]+)\](?!\()(?:\[([^\[\]\n]*)\])?"#, in: rest) { groups in
            guard let place = places[(groups[3].isEmpty ? groups[2] : groups[3]).lowercased()] else { return nil }
            return "\(groups[1])[\(groups[2])](\(place))"
        }
    }

    mutating func pictures(_ text: String) -> String {
        var work = self
        let result = Self.replace(#"(?<!\\)!\[((?:[^\[\]\\]++|\\.|\[[^\[\]]*\])*)\]\("# + Self.target + #"\)"#, in: text) { groups in
            let address = Self.address(groups[2]), path = address.removingPercentEncoding ?? address
            let description = work.plainWords(groups[1])
            if let known = work.found.first(where: { $0.path == path }) {
                return work.keep("![\(work.unmasked(groups[1]))](\(known.sent?.address ?? known.stand)\(groups[3]))")
            }
            var sent = work.side.pictures[path]
            let isWeb = Self.fits(#"^(?i:https?://)"#, address)
            if sent == nil, isWeb {
                work.found.append(.init(path: address, description: description, sent: .init(address: address, type: "", width: 0, height: 0, digest: ""), stand: ""))
                return work.keep(groups[0])
            }
            if let known = sent, !known.address.lowercased().hasPrefix("https://") { sent = nil }
            let stand = PublicText.standIn + String(work.found.count + 1)
            work.found.append(.init(path: path, description: description, sent: sent, stand: stand))
            return work.keep("![\(work.unmasked(groups[1]))](\(sent?.address ?? stand)\(groups[3]))")
        }
        self = work
        return result
    }

    static func imeta(_ sent: PublicText.Sent, _ description: String) -> [String] {
        var tag = ["imeta", "url " + sent.address]
        if !sent.type.isEmpty { tag.append("m " + sent.type) }
        if sent.width > 0, sent.height > 0 { tag.append("dim \(sent.width)x\(sent.height)") }
        if !description.isEmpty { tag.append("alt " + description) }
        if !sent.digest.isEmpty { tag.append("x " + sent.digest) }
        return tag
    }

    mutating func links(_ text: String) -> String {
        var work = self
        let result = Self.replace(#"(?<!\\)\[((?:[^\[\]\\]++|\\.|\[[^\[\]]*\])*)\]\("# + Self.target + #"\)"#, in: text) { groups in
            let words = groups[1], address = Self.address(groups[2])
            if let nostr = work.point(at: address) { return "[\(words)]" + work.keep("(\(nostr)\(groups[3]))") }
            if Self.isOnTheWeb(address) { return "[\(words)]" + work.keep("(\(groups[2])\(groups[3]))") }
            if address.isEmpty { return "[\(words)]" + work.keep("()") }
            var path = address.removingPercentEncoding ?? address
            if let hash = path.lastIndex(of: "#"), path[..<hash].contains(".") { path = String(path[..<hash]) }
            let hasScheme = Self.fits(#"^[A-Za-z][A-Za-z0-9+.-]*:"#, path)
            guard !hasScheme, Self.fits(#"\.(?i:md|markdown|txt)$"#, path) else { work.localLink = work.localLink ?? words; return words }
            if let known = work.side.articles[path] ?? work.side.articles[path.replacingOccurrences(of: "./", with: "")], let nostr = work.point(at: known) {
                return "[\(words)]" + work.keep("(\(nostr)\(groups[3]))")
            }
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            if !work.unpublished.contains(name) { work.unpublished.append(name) }
            return words
        }
        self = work
        return addresses(result)
    }

    /// Addresses in the open stay whole: a "#" in one is no topic.
    mutating func addresses(_ text: String) -> String {
        var work = self
        let result = Self.replace(#"<(?:[A-Za-z][A-Za-z0-9+.-]*:|[^\s<>@]+@)[^\s<>]*>|(?i:https?|file)://[^\s<>\x{FDD0}\x{FDD1}]+|(?<![\p{L}\p{N}._%+-])[\p{L}\p{N}._%+-]++@[\p{L}\p{N}-]+\.[\p{L}\p{N}.-]*[\p{L}\p{N}]|^ {0,3}\[[^\]\n]+\]:[ \t]*\S+"#, in: text) { groups in
            let bare = groups[0].trimmingCharacters(in: .init(charactersIn: "<>"))
            if bare.lowercased().hasPrefix("file:") {
                work.localLink = work.localLink ?? bare
                return (bare.removingPercentEncoding ?? bare).split(separator: "/").last.map(String.init) ?? ""
            }
            if bare.lowercased().hasPrefix("nostr:") { return bare }
            // A footnote's words are words.
            if groups[0].drop(while: { $0 == " " }).hasPrefix("[^") { return nil }
            return work.keep(groups[0])
        }
        self = work
        return result
    }

    // MARK: Paragraphs

    mutating func paragraphs(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var result: [String] = [], index = 0, isInList = false
        func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
        func isList(_ line: String) -> Bool { Self.fits(#"^\s*([-*+]|\d{1,9}[.)])(\s|$)"#, line) }
        /// Begins something that is not a paragraph.
        func stands(_ line: String) -> Bool {
            isList(line) || Self.fits(#"^ {0,3}(#{1,6}(\s|$)|>|([-*_])([ \t]*\3){2,}[ \t]*$|\[\^?[^\]]+\]:|\|)|^( {4}|\t)"#, line)
                || (line.drop { $0 == " " }.first == Self.open && isBlock(line))
        }
        while index < lines.count {
            let line = lines[index]
            if isBlank(line) { result.append(line); index += 1; continue }
            if isList(line) { isInList = true } else if line.first?.isWhitespace == false, index == 0 || isBlank(lines[index - 1]) { isInList = false }
            guard !stands(line), !isInList else {
                result.append(line); index += 1
                // What hangs on below a list or a quotation belongs to it.
                let hangs = isList(line) || isInList || Self.fits(#"^ {0,3}(>|\[\^|\|)"#, line)
                while hangs, index < lines.count, !isBlank(lines[index]), !stands(lines[index]) { result.append(lines[index]); index += 1 }
                continue
            }
            var end = index + 1
            while end < lines.count, !isBlank(lines[end]), !stands(lines[end]), !Self.fits(#"^ {0,3}(=+|-+)[ \t]*$"#, lines[end]) { end += 1 }
            let isTable = end > index + 1 && lines[index + 1].contains("-") && Self.fits(#"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$"#, lines[index + 1])
            let isHeading = end < lines.count && Self.fits(#"^ {0,3}(=+|-+)[ \t]*$"#, lines[end])
            result += isTable || isHeading ? Array(lines[index..<end]) : joined(Array(lines[index..<end]))
            if isHeading { result.append(lines[end]); end += 1 }
            index = end
        }
        return result.joined(separator: "\n")
    }

    /// A block of code takes whole lines; code within a line doesn't.
    private func isBlock(_ line: String) -> Bool {
        let whole = line.trimmingCharacters(in: .whitespaces)
        guard whole.last == Self.close, whole.dropFirst().firstIndex(of: Self.open) == nil, let number = Int(whole.dropFirst().dropLast()), kept.indices.contains(number) else { return false }
        return Self.fits(#"\A(\s*>)*\s*(```|~~~)|\A( {4}|\t)"#, kept[number])
    }

    private func joined(_ lines: [String]) -> [String] {
        guard lines.count > 1 else { return lines }
        func breaks(_ line: String) -> Bool { line.hasSuffix("  ") || line.hasSuffix("\\") }
        let isWrapped = lines.dropLast().allSatisfy { breaks($0) || unmasked($0).count >= 55 }
        var result = [lines[0]]
        for line in lines.dropFirst() {
            let last = result[result.count - 1]
            if breaks(last) { result.append(line) }
            else if isWrapped { result[result.count - 1] = last.trimmingCharacters(in: .whitespaces) + " " + line.drop { $0.isWhitespace } }
            else { result[result.count - 1] = Self.replace(#"(?<![ \t])[ \t]+$"#, in: last) { _ in "" } + "  "; result.append(line) }
        }
        return result
    }

    // MARK: People, posts, topics

    mutating func peopleAndPosts(_ text: String) -> String {
        var work = self
        var result = Self.replace(#"(?<![\p{L}\p{N}/\\])@?(?:nostr:)?((?:npub|nprofile|note|nevent|naddr|nsec)1[02-9ac-hj-np-z]{20,})(?![\p{L}\p{N}])"#, in: text) { groups in
            work.point(at: groups[1]).map { work.keep($0) }
        }
        result = Self.replace(#"(?<![\p{L}\p{N}_@./\\])@([\p{L}\p{N}_](?:[\p{L}\p{N}_.-]*[\p{L}\p{N}_])?)"#, in: result) { groups in
            let name = groups[1], person = work.side.people[name]
            if !work.mentions.contains(where: { $0.name == name }) { work.mentions.append(.init(name: name, person: person)) }
            guard let person, let key = try? NostrPublicKey(hex: person.key) else { return nil }
            work.add(person: key, relay: person.relay)
            return work.keep("nostr:" + NIP19.nprofile(key, relays: person.relay.map { [$0] } ?? []))
        }
        self = work
        return result
    }

    private mutating func add(person: NostrPublicKey, relay: String?) {
        guard !p.contains(where: { $0[1] == person.hex }) else { return }
        p.append(["p", person.hex] + (relay.map { [$0] } ?? []))
    }

    /// The `nostr:` address of a person, a post or an article, with its tag.
    private mutating func point(at text: String) -> String? {
        let bare = text.lowercased().hasPrefix("nostr:") ? String(text.dropFirst(6)) : text
        guard Self.fits(#"\A(?:npub|nprofile|note|nevent|naddr|nsec)1"#, bare), let entity = try? NIP19.decode(bare) else { return nil }
        func quote(_ id: String, _ relays: [String], _ author: String? = nil) {
            guard !q.contains(where: { $0[1] == id }) else { return }
            q.append(["q", id] + (relays.first.map { [$0] } ?? (author == nil ? [] : [""])) + (author.map { [$0] } ?? []))
        }
        switch entity {
        case .secretKey: secret = secret ?? bare; return nil
        case .publicKey(let key): add(person: key, relay: nil)
        case .profile(let key, let relays): add(person: key, relay: relays.first)
        case .note(let id): quote(id.hex, [])
        case .event(let id, let relays, let author, _): quote(id.hex, relays, author?.hex)
        case .address(let identifier, let relays, let author, let kind): quote("\(kind):\(author.hex):\(identifier)", relays)
        }
        return "nostr:" + bare
    }

    func topics(_ text: String) -> [String] {
        var words: [String] = []
        _ = Self.replace(##"(?<![\p{L}\p{N}_&/\\#])#([\p{L}\p{N}_](?:[\p{L}\p{N}_-]*[\p{L}\p{N}_])?)"##, in: text) { groups in
            if groups[1].contains(where: \.isLetter) { words.append(groups[1].lowercased()) }
            return nil
        }
        return Self.unique(words)
    }

    // MARK: Remarks

    func remarks(title: String) -> [PublicText.Remark] {
        var remarks: [PublicText.Remark] = []
        if let secret { remarks.append(.init(text: "Your text contains a secret key. Take it out first.", words: secret, stops: true)) }
        if title.isEmpty { remarks.append(.init(text: "Give it a title first.", words: nil, stops: true)) }
        if openComment { remarks.append(.init(text: "A private note never ends, so nothing after it goes out.", words: "<!--")) }
        for name in unpublished { remarks.append(.init(text: "“\(name)” isn’t published yet, so its link goes out as plain words.", words: name)) }
        if let localLink { remarks.append(.init(text: "A link leads only to this Mac, so it goes out as plain words.", words: localLink)) }
        if let hadHTML { remarks.append(.init(text: "Readers don’t get HTML. Its words stay.", words: hadHTML)) }
        let bare = found.filter { $0.description.isEmpty }
        if let first = bare.first { remarks.append(.init(text: bare.count == 1 ? "One picture has no description." : "\(bare.count) pictures have no description.", words: first.path)) }
        return remarks
    }
}

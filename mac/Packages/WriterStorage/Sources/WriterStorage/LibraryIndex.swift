import Foundation
import WriterFoundation

/// What the app knows about one text without opening it.
public struct LibraryText: Identifiable, Equatable, Sendable {
    public let path: String
    public var number: UUID?
    public var title: String
    /// When the file was last written.
    public var modified: Double
    public var size: Int, words: Int
    public var publishedAt: Double?
    /// False while the file lies in iCloud only. It is fetched when somebody opens it.
    public var isHere: Bool
    public var id: String { path }

    public init(path: String, number: UUID? = nil, title: String = "", modified: Double = 0, size: Int = 0, words: Int = 0, publishedAt: Double? = nil, isHere: Bool = true) {
        (self.path, self.number, self.title, self.modified) = (path, number, title, modified)
        (self.size, self.words, self.publishedAt, self.isHere) = (size, words, publishedAt, isHere)
    }

    public var url: URL { URL(fileURLWithPath: path) }
}

/// A sentence that was found, and where it stands in its text.
public struct FoundSentence: Equatable, Sendable {
    public let text: LibraryText
    public let words: String
    /// UTF-16, in the text.
    public let place: Range<Int>
}

/// Titles, dates and sentences of all texts, so that the drawer and ⌘O answer at
/// once. The files are the truth: this can be deleted at any time and builds
/// itself again. It lies on the same disk as the texts and says nothing new.
public actor LibraryIndex {
    public static let kinds: Set<String> = ["md", "markdown", "mdown", "txt", "text"]
    /// Longer files are listed and not read.
    static let longest = 8 * 1024 * 1024
    private static let version = 2

    private let place: URL
    private var connection: SQLiteConnection?
    private var known: [String: LibraryText] = [:]
    /// Files that were read since the start. For tests.
    private(set) var reads = 0

    public init(_ place: URL) { self.place = place }

    public struct Changes: Equatable, Sendable {
        public var isChanged = false
        /// Folders that could not be looked into.
        public var missing: [String] = []
    }

    // MARK: The file

    private func open() -> SQLiteConnection? {
        if let connection { return connection }
        for _ in 0..<2 {
            do {
                try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let new = try SQLiteConnection(path: place.path, busyTimeoutMilliseconds: 2_000)
                if try new.userVersion() != Self.version {
                    guard try new.tableNames().isEmpty else { new.close(); throw CocoaError(.fileReadCorruptFile) }
                    try new.withTransaction {
                        try new.execute("CREATE TABLE texts (id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, number TEXT, title TEXT NOT NULL, modified REAL NOT NULL, size INTEGER NOT NULL, words INTEGER NOT NULL, published REAL, here INTEGER NOT NULL)")
                        try new.execute("CREATE TABLE sentences (id INTEGER PRIMARY KEY, text INTEGER NOT NULL, start INTEGER NOT NULL, end INTEGER NOT NULL, words TEXT NOT NULL)")
                        try new.execute("CREATE INDEX sentences_text ON sentences(text)")
                        // Small letters without accents, so that "gruss" and "grüß" find each other.
                        try new.execute("CREATE VIRTUAL TABLE plain USING fts5(words, tokenize = 'unicode61 remove_diacritics 0')")
                        try new.setUserVersion(Self.version)
                    }
                }
                known = [:]
                let rows = try new.prepare("SELECT path, number, title, modified, size, words, published, here FROM texts")
                while try rows.step() {
                    let path = try rows.requiredText(0)
                    known[path] = LibraryText(path: path, number: rows.columnText(1).flatMap(UUID.init), title: try rows.requiredText(2), modified: rows.columnDouble(3),
                                              size: Int(rows.columnInt64(4)), words: Int(rows.columnInt64(5)), publishedAt: rows.columnText(6).flatMap(Double.init), isHere: rows.columnInt64(7) != 0)
                }
                connection = new
                return new
            } catch {
                // Whatever is wrong with it, the texts are there to build it again.
                for end in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: place.path + end) }
            }
        }
        return nil
    }

    public func close() { connection?.close(); connection = nil }

    /// Everything it holds goes, such as when private data is erased.
    public func forgetAll() {
        close(); known = [:]
        for end in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: place.path + end) }
    }

    // MARK: Looking at the disk

    private struct Seen { let path: String, modified: Double, size: Int, isHere: Bool }

    /// Compares whole folders with what is known. Only a file whose date or size
    /// changed is read again.
    @discardableResult
    public func look(into folders: [URL]) -> Changes {
        var changes = Changes(), seen: [String: Seen] = [:], roots: [String] = []
        for folder in folders {
            let root = Self.real(folder)
            guard let found = Self.files(in: root) else { changes.missing.append(folder.path); roots.append(root.path); keepKnown(in: root.path, &seen); continue }
            roots.append(root.path)
            for one in found { seen[one.path] = one }
        }
        changes.isChanged = take(seen, gone: { path in seen[path] == nil })
        return changes
    }

    /// Looks again at single files or folders, as the system reported them.
    @discardableResult
    public func look(at paths: [String], in folders: [URL]) -> Changes {
        guard open() != nil else { return Changes() }
        let roots = folders.map { Self.real($0).path }
        var seen: [String: Seen] = [:], looked: [String] = []
        for path in paths {
            let url = Self.real(URL(fileURLWithPath: path)), path = url.path
            guard let root = roots.first(where: { path == $0 || path.hasPrefix($0 + "/") }) else { continue }
            var isFolder: ObjCBool = false
            let isThere = FileManager.default.fileExists(atPath: path, isDirectory: &isFolder)
            // A folder that is away for the moment takes nothing with it.
            if !FileManager.default.fileExists(atPath: root) { continue }
            looked.append(path)
            if isThere, isFolder.boolValue {
                guard !Self.isLeftOut(url, below: root) else { continue }
                for one in Self.files(in: url) ?? [] { seen[one.path] = one }
            } else if isThere, !Self.isLeftOut(url, below: root), let one = Self.see(url) { seen[path] = one }
        }
        let isChanged = take(seen, gone: { path in seen[path] == nil && looked.contains { path == $0 || path.hasPrefix($0 + "/") } })
        return Changes(isChanged: isChanged)
    }

    private func keepKnown(in root: String, _ seen: inout [String: Seen]) {
        _ = open()
        for (path, text) in known where path.hasPrefix(root + "/") { seen[path] = Seen(path: path, modified: text.modified, size: text.size, isHere: text.isHere) }
    }

    private static func real(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }

    private static let packages: Set<String> = ["app", "bundle", "framework", "photoslibrary", "rtfd", "pages", "numbers", "key", "textbundle", "scriv", "xcodeproj"]
    private static func isLeftOut(_ url: URL, below root: String) -> Bool {
        let parts = url.path.dropFirst(root.count).split(separator: "/")
        return parts.contains { $0.hasPrefix(".") || $0 == PictureName.folder || $0.hasSuffix(".assets") || packages.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    /// Nil if the folder can't be read.
    private static func files(in root: URL) -> [Seen]? {
        guard let top = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return nil }
        var found: [Seen] = [], waiting = top.map { root.appendingPathComponent($0) }, depth = 0
        while let url = waiting.popLast() {
            depth += 1
            guard depth < 200_000 else { break }
            guard !isLeftOut(url, below: url.deletingLastPathComponent().path) else {
                // In iCloud only: ".Name.md.icloud" stands for "Name.md".
                if let one = placeholder(url) { found.append(one) }
                continue
            }
            var isFolder: ObjCBool = false
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil, FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            if isFolder.boolValue { waiting += ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).map { url.appendingPathComponent($0) } }
            else if let one = see(url) { found.append(one) }
        }
        return found
    }

    private static func placeholder(_ url: URL) -> Seen? {
        let name = url.lastPathComponent
        guard name.hasPrefix("."), name.hasSuffix(".icloud") else { return nil }
        let real = url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(7)))
        guard kinds.contains(real.pathExtension.lowercased()) else { return nil }
        let facts = try? FileManager.default.attributesOfItem(atPath: url.path)
        return Seen(path: real.path, modified: (facts?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, size: 0, isHere: false)
    }

    private static func see(_ url: URL) -> Seen? {
        guard kinds.contains(url.pathExtension.lowercased()), let facts = try? FileManager.default.attributesOfItem(atPath: url.path),
              facts[.type] as? FileAttributeType == .typeRegular else { return nil }
        var isHere = true
        #if canImport(Darwin)
        if let state = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]), state.isUbiquitousItem == true {
            isHere = state.ubiquitousItemDownloadingStatus != .notDownloaded
        }
        #endif
        return Seen(path: url.path, modified: (facts[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0, size: (facts[.size] as? NSNumber)?.intValue ?? 0, isHere: isHere)
    }

    private func take(_ seen: [String: Seen], gone isGone: (String) -> Bool) -> Bool {
        guard let connection = open() else { return false }
        let gone = known.keys.filter(isGone)
        let new = seen.values.filter { one in
            guard let before = known[one.path] else { return true }
            return before.modified != one.modified || before.size != one.size || before.isHere != one.isHere
        }.sorted { $0.modified > $1.modified }
        guard !gone.isEmpty || !new.isEmpty else { return false }
        // A renamed file keeps what is remembered about it.
        var published = Dictionary(gone.compactMap { path in known[path].flatMap { text in text.number.flatMap { number in text.publishedAt.map { (number, $0) } } } }, uniquingKeysWith: max)
        do {
            try connection.withTransaction {
                let sentences = try Writer(connection)
                for path in gone { try sentences.remove(path); }
                for one in new {
                    var text = LibraryText(path: one.path, number: nil, title: Self.name(of: one.path), modified: one.modified, size: one.size, words: 0, publishedAt: known[one.path]?.publishedAt, isHere: one.isHere)
                    var found: [(Range<Int>, String)] = []
                    if one.isHere {
                        text.number = TextNumber.read(at: text.url)
                        if one.size <= Self.longest, let data = try? Data(contentsOf: text.url), let words = String(data: data, encoding: .utf8) {
                            reads += 1
                            let read = Self.read(words)
                            text.title = read.title ?? text.title; text.words = read.words; found = read.sentences
                        }
                        if text.publishedAt == nil, let number = text.number { text.publishedAt = published.removeValue(forKey: number) }
                    }
                    try sentences.remove(one.path)
                    try sentences.add(text, found)
                    known[one.path] = text
                }
            }
            for path in gone { known[path] = nil }
        } catch {
            // Half a change is worse than none. The next look begins anew.
            forgetAll()
        }
        return true
    }

    private static func name(of path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// The title, the number of words, and every sentence with its place.
    static func read(_ text: String) -> (title: String?, words: Int, sentences: [(Range<Int>, String)]) {
        let letters = Array(text.utf16)
        var title: String?, first: String?, found: [(Range<Int>, String)] = [], start = 0, isCode = false, isHead = false, line = 0
        while start < letters.count {
            var end = start
            while end < letters.count, letters[end] != 10, letters[end] != 13 { end += 1 }
            let row = Array(letters[start..<end]), words = String(decoding: row, as: UTF16.self)
            if line == 0, words == "---" { isHead = true } else if isHead, words == "---" { isHead = false; start = end + 1; line += 1; continue }
            let isFence = words.hasPrefix("```") || words.hasPrefix("~~~")
            if isFence { isCode.toggle() }
            if !isHead, !isFence, !row.isEmpty {
                let mark = isCode ? LineMark() : LineMark(row)
                for one in Sentences.ranges(in: row, from: mark.length) {
                    var upper = one.upperBound
                    while upper > one.lowerBound, row[upper - 1] == 32 || row[upper - 1] == 9 { upper -= 1 }
                    guard upper > one.lowerBound else { continue }
                    let sentence = String(decoding: row[one.lowerBound..<upper], as: UTF16.self)
                    guard sentence.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
                    found.append(((start + one.lowerBound)..<(start + upper), sentence))
                }
                if title == nil, !isCode, first == nil || mark.kind != .none, let plain = FileName.firstLine(of: words) {
                    if title == nil, case .heading = mark.kind { title = plain }
                    if first == nil { first = plain }
                }
            }
            start = end + 1
            if end + 1 < letters.count, letters[end] == 13, letters[end + 1] == 10 { start += 1 }
            line += 1
        }
        return (title ?? first, TextFacts(letters).words, found)
    }

    private struct Writer {
        let id: SQLiteStatement, text: SQLiteStatement, sentence: SQLiteStatement, plain: SQLiteStatement, noPlain: SQLiteStatement, noSentences: SQLiteStatement, noText: SQLiteStatement

        init(_ connection: SQLiteConnection) throws {
            id = try connection.prepare("SELECT id FROM texts WHERE path = ?1")
            text = try connection.prepare("INSERT INTO texts (path, number, title, modified, size, words, published, here) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8) RETURNING id")
            sentence = try connection.prepare("INSERT INTO sentences (text, start, end, words) VALUES (?1, ?2, ?3, ?4) RETURNING id")
            plain = try connection.prepare("INSERT INTO plain (rowid, words) VALUES (?1, ?2)")
            noPlain = try connection.prepare("DELETE FROM plain WHERE rowid IN (SELECT id FROM sentences WHERE text = ?1)")
            noSentences = try connection.prepare("DELETE FROM sentences WHERE text = ?1")
            noText = try connection.prepare("DELETE FROM texts WHERE id = ?1")
        }

        private func run(_ statement: SQLiteStatement, _ bind: (SQLiteStatement) throws -> Void) throws -> Int64 {
            statement.clearBindings()
            try bind(statement)
            guard try statement.step() else { return 0 }
            let id = statement.columnInt64(0)
            // To the end, so that the statement is free again.
            while try statement.step() {}
            return id
        }

        func remove(_ path: String) throws {
            let old = try run(id) { try $0.bindText(1, path) }
            guard old != 0 else { return }
            for statement in [noPlain, noSentences, noText] { _ = try run(statement) { try $0.bindInt64(1, old) } }
        }

        func add(_ new: LibraryText, _ sentences: [(Range<Int>, String)]) throws {
            let id = try run(text) {
                try $0.bindText(1, new.path)
                if let number = new.number { try $0.bindText(2, number.uuidString) }
                try $0.bindText(3, new.title); try $0.bindDouble(4, new.modified); try $0.bindInt64(5, Int64(new.size)); try $0.bindInt64(6, Int64(new.words))
                if let published = new.publishedAt { try $0.bindDouble(7, published) }
                try $0.bindInt64(8, new.isHere ? 1 : 0)
            }
            for (place, words) in sentences {
                let row = try run(sentence) { try $0.bindInt64(1, id); try $0.bindInt64(2, Int64(place.lowerBound)); try $0.bindInt64(3, Int64(place.upperBound)); try $0.bindText(4, words) }
                _ = try run(plain) { try $0.bindInt64(1, row); try $0.bindText(2, Finding.plain(words)) }
            }
        }
    }

    // MARK: Asking

    /// Newest first.
    /// - Parameter folder: only what lies in it, or everything
    public func texts(in folder: URL? = nil) -> [LibraryText] {
        _ = open()
        let root = folder.map { Self.real($0).path + "/" }
        return known.values.filter { root == nil || $0.path.hasPrefix(root!) }.sorted { ($0.modified, $1.path) > ($1.modified, $0.path) }
    }

    public func notePublished(_ number: UUID, at moment: Double) {
        guard let connection = open(), let statement = try? connection.prepare("UPDATE texts SET published = ?1 WHERE number = ?2") else { return }
        try? statement.bindDouble(1, moment); try? statement.bindText(2, number.uuidString)
        _ = try? statement.step()
        for (path, text) in known where text.number == number { known[path]?.publishedAt = moment }
    }

    /// Titles that hold all the words: whole words first, then beginnings, then
    /// the middle of words, and newer texts before older ones.
    public func titles(with words: String, limit: Int = 8) -> [LibraryText] {
        let asked = Finding.words(words)
        guard !asked.isEmpty else { return Array(texts().prefix(limit)) }
        return Array(texts().enumerated().compactMap { index, text in Finding.rank(asked, in: Finding.plain(text.title)).map { ($0, index, text) } }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.prefix(limit).map(\.2))
    }

    public func sentences(with words: String, limit: Int = 8) -> [FoundSentence] {
        let asked = Finding.words(words)
        guard !asked.isEmpty, asked.joined().count >= 2, let connection = open() else { return [] }
        let quoted = asked.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }
        var found: [FoundSentence] = [], taken = Set<Int64>()
        let columns = "SELECT s.id, t.path, s.words, s.start, s.end FROM plain p JOIN sentences s ON s.id = p.rowid JOIN texts t ON t.id = s.text"
        func gather(_ condition: String, _ value: String) {
            guard found.count < limit, let rows = try? connection.prepare("\(columns) WHERE \(condition) ORDER BY t.modified DESC, s.start LIMIT \(limit * 3)") else { return }
            try? rows.bindText(1, value)
            while found.count < limit, (try? rows.step()) == true {
                guard taken.insert(rows.columnInt64(0)).inserted, let path = rows.columnText(1), let text = known[path], let words = rows.columnText(2) else { continue }
                found.append(FoundSentence(text: text, words: words, place: Int(rows.columnInt64(3))..<Int(rows.columnInt64(4))))
            }
        }
        gather("plain MATCH ?1", quoted.joined(separator: " "))
        gather("plain MATCH ?1", quoted.map { $0 + "*" }.joined(separator: " "))
        if asked.count == 1 || found.isEmpty {
            // The longest word decides, the others are looked for in what it finds.
            let longest = asked.max { $0.count < $1.count }!.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: "_", with: "")
            if longest.count >= 3 {
                let before = found.count
                gather("p.words LIKE ?1", "%\(longest)%")
                found = Array(found[..<before]) + found[before...].filter { one in Finding.rank(asked, in: Finding.plain(one.words)) != nil }
            }
        }
        return found
    }
}

/// How words are compared: small, without accents.
public enum Finding {
    public static func plain(_ words: String) -> String {
        words.replacingOccurrences(of: "ß", with: "ss").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
    }

    public static func words(_ asked: String) -> [String] {
        plain(asked).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// 0 for whole words, 1 for beginnings, 2 for the middle of words, nil if one is missing.
    public static func rank(_ asked: [String], in plain: String) -> Int? {
        let there = words(plain)
        var worst = 0
        for word in asked {
            if there.contains(word) { continue }
            if there.contains(where: { $0.hasPrefix(word) }) { worst = max(worst, 1) } else if plain.contains(word) { worst = 2 } else { return nil }
        }
        return worst
    }

    /// Where the words stand in a sentence, to show them.
    public static func marks(_ asked: String, in sentence: String) -> [Range<String.Index>] {
        words(asked).flatMap { word -> [Range<String.Index>] in
            var found: [Range<String.Index>] = [], from = sentence.startIndex
            while let one = sentence.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<sentence.endIndex) { found.append(one); from = one.upperBound }
            return found
        }.sorted { $0.lowerBound < $1.lowerBound }
    }
}

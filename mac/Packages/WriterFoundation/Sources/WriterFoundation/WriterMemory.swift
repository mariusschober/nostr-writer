import Foundation

/// What the app remembers about texts, in plain files beside nothing secret:
/// the texts themselves lie in the open on the same disk. None of it needs a
/// key, and a file that can't be read costs only the memory it held.
public struct WriterMemory: Sendable {
    public struct Folder: Codable, Equatable, Sendable {
        public var bookmark: Data
        public var path: String
        public init(bookmark: Data, path: String) { self.bookmark = bookmark; self.path = path }
    }

    public struct Known: Codable, Equatable, Sendable {
        public var path: String
        public var bookmark: Data?
        public var title: String?
        public var openedAt: Double?
        public var isPinned: Bool?
        /// SHA-256 of the text as it was seen there.
        public var digest: Data?
        public init(path: String, bookmark: Data? = nil, title: String? = nil, openedAt: Double? = nil, isPinned: Bool? = nil, digest: Data? = nil) {
            self.path = path; self.bookmark = bookmark; self.title = title; self.openedAt = openedAt; self.isPinned = isPinned; self.digest = digest
        }
    }

    public struct Library: Codable, Equatable, Sendable {
        /// Where new texts live. Nil means the app's own folder.
        public var home: Folder?
        public var folders: [Folder] = []
        /// Where each text was last seen, by its number.
        public var texts: [String: Known] = [:]
        /// Texts and settings from the encrypted store of earlier builds are here.
        public var hasOldStore: Bool?
        public init() {}
    }

    public struct Selection: Codable, Equatable, Sendable {
        public var location: Int, length: Int
        public init(location: Int, length: Int) { self.location = location; self.length = length }
        public init(_ range: NSRange) { self.init(location: range.location, length: range.length) }
    }

    /// The side file of one text.
    public struct Note: Codable, Equatable, Sendable {
        public var selection: Selection?
        /// When the caret came there, and when the line below was left: of two Macs the later one counts.
        public var selectedAt: Double?, nextAt: Double?
        /// Sentences that were written on two Macs at once and still stand twice.
        public var twice: [TextMerge.Place]?
        /// First letter of the first line that was visible.
        public var firstVisible: Int?
        public var place: String?
        public var isNamedByAuthor: Bool?
        /// The app made the file, so it may take it away again if it stays empty.
        public var isMadeByApp: Bool?
        public var pictures: Data?
        public var pictureFolder: Data?
        public var exportOptions: Data?
        /// The encoding a text was imported with.
        public var textImport: Data?
        public var parent: UUID?
        /// What the author wants to write next.
        public var nextLine: NextLine?
        /// What the author looked at and wants just so.
        public var meant: [Meant]?
        /// Where the words came from that weren't typed here. Nil: nobody has looked yet.
        public var sources: SourceMarks?
        public var aside: SetAside?
        /// How it is published, as the page Publish wrote it down, and when that was.
        public var article: String?
        public var articleAt: Double?
        /// Every event of this text that went out, as `kind:id`.
        public var published: [String]?
        /// The way of revising that was used last.
        public var lens: String?
        public init() {}
    }

    public struct Frame: Codable, Equatable, Sendable {
        public var x: Double, y: Double, width: Double, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
    }

    public struct Session: Codable, Equatable, Sendable {
        public struct Window: Codable, Equatable, Sendable {
            public var number: UUID
            public var path: String
            public var bookmark: Data?
            public var frame: Frame
            public init(number: UUID, path: String, bookmark: Data? = nil, frame: Frame) { self.number = number; self.path = path; self.bookmark = bookmark; self.frame = frame }
        }
        /// From the back to the front.
        public var windows: [Window]
        public var savedAt: Double?
        public init(windows: [Window] = [], savedAt: Double? = nil) { self.windows = windows; self.savedAt = savedAt }
    }

    /// Words whose own file could not be written.
    public struct Spare: Codable, Equatable, Sendable {
        public var number: UUID
        public var path: String?
        /// SHA-256 of the text as it was last saved to that file.
        public var savedDigest: Data?
        public init(number: UUID, path: String?, savedDigest: Data?) { self.number = number; self.path = path; self.savedDigest = savedDigest }
    }

    public let folder: DurableFolder
    private let texts: DurableFolder

    public init(_ url: URL) throws {
        folder = try DurableFolder(url)
        texts = try folder.folder("Texts")
    }

    public func library() -> Library { load(Library.self, "library.json", in: folder) ?? Library() }
    public func keep(_ library: Library) throws { try folder.save(library, to: "library.json") }
    public func note(_ number: UUID) -> Note { load(Note.self, "\(number.uuidString).json", in: texts) ?? Note() }
    public func keep(_ note: Note, for number: UUID) throws { try texts.save(note, to: "\(number.uuidString).json") }
    public func session() -> Session { load(Session.self, "Session.json", in: folder) ?? Session() }
    public func keep(_ session: Session) throws { try folder.save(session, to: "Session.json") }
    public func quickNote() -> String { (try? folder.read("Quick note.md")).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self) } ?? "" }
    public func keepQuickNote(_ text: String) throws { try folder.write(Data(text.utf8), to: "Quick note.md") }

    // MARK: Spare copies

    /// Which text it is comes first, so words never lie there without a name.
    public func keep(_ spare: Spare, words: Data) throws {
        let folder = try folder.folder("Spare")
        try folder.save(spare, to: "\(spare.number.uuidString).json")
        try folder.write(words, to: "\(spare.number.uuidString).md")
    }

    public func forgetSpare(_ number: UUID) throws {
        let place = folder.url.appending(path: "Spare", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: place.appending(path: "\(number.uuidString).md").path) else { return }
        let folder = try folder.folder("Spare")
        try folder.remove("\(number.uuidString).md"); try folder.remove("\(number.uuidString).json")
    }

    public func spares() -> [(spare: Spare, words: Data)] {
        guard FileManager.default.fileExists(atPath: folder.url.appending(path: "Spare").path), let folder = try? folder.folder("Spare") else { return [] }
        return ((try? folder.names(withExtension: "md")) ?? []).compactMap { name in
            guard let words = (try? folder.read(name)).flatMap({ $0 }) else { return nil }
            let number = String(name.dropLast(3)), known = load(Spare.self, "\(number).json", in: folder)
            return (known ?? Spare(number: UUID(uuidString: number) ?? UUID(), path: nil, savedDigest: nil), words)
        }
    }

    /// A file that can't be read is put aside and never overwritten.
    private func load<Value: Decodable>(_ type: Value.Type, _ name: String, in folder: DurableFolder) -> Value? {
        do { return try folder.load(type, from: name) } catch {
            let aside = folder.url.appending(path: "\(name) unreadable")
            if !FileManager.default.fileExists(atPath: aside.path) { try? FileManager.default.moveItem(at: folder.url.appending(path: name), to: aside) }
            return nil
        }
    }
}

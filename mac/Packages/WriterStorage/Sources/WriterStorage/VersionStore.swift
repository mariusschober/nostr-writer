#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import WriterFoundation

/// Where the key to earlier versions lies.
public protocol VersionKeyShelf: Sendable {
    /// Nil if there is none. Throws if it can't be said, such as while the
    /// Keychain is locked; then nothing is made, changed or put aside.
    func read() throws -> Data?
    func keep(_ key: Data) throws
}

/// One earlier version of a text.
public struct TextVersion: Sendable, Equatable, Identifiable {
    public enum Reason: String, Sendable, CaseIterable {
        /// Before the first change after opening, or after a long pause.
        case begin
        /// The hands rested.
        case rest
        /// A sentence that was there before is different now.
        case sentence
        /// Before many words went or came at once.
        case big
        /// Around words that came from another app or another Mac.
        case elsewhere
        /// As it went out to readers.
        case published
        case closed
        /// ⌘S.
        case asked
    }

    public let id: Int64
    public let madeAt: Double
    public let reason: Reason
    /// Bytes of the whole text.
    public let size: Int
}

/// The author's undo across days. Each version holds only what differs from the
/// one before, sealed. It stays on this Mac, and nothing else depends on it: if
/// its key is gone, the texts open as always.
public actor VersionStore {
    public static let wholeEvery = 50
    /// The key to the versions, closed with the key of the library.
    public static let sealedKey = "key"
    private let database: SQLiteConnection
    private let key: SymmetricKey
    /// The newest version of each text that is being written.
    private var newest: [UUID: Newest] = [:]
    /// Which entries don't open, for the texts that were looked through.
    private var unreadable: [UUID: Set<TextVersion.ID>] = [:]
    private var isClosed = false

    private struct Newest { var id: Int64, text: Data, reason: TextVersion.Reason, sinceWhole: Int }

    public struct Opening: Sendable {
        public let store: VersionStore
        /// Earlier versions whose key is gone. They were put aside, not deleted.
        public let putAside: URL?
    }

    /// Opens the store in `parent/Versions`, and makes key and store if there are none.
    public static func open(in parent: URL, shelf: any VersionKeyShelf, today: Date = Date()) throws -> Opening {
        let folder = parent.appending(path: "Versions", directoryHint: .isDirectory)
        let file = folder.appending(path: "versions.sqlite")
        var kept = try shelf.read()
        if let bytes = kept, bytes.count != 32 { kept = nil }
        var putAside: URL?
        if FileManager.default.fileExists(atPath: file.path) {
            if let kept, let store = try open(file, SymmetricKey(data: kept)) { return Opening(store: store, putAside: nil) }
            // The recovery sheet still opens the key, so nothing is put aside and no other one is made.
            if kept == nil, FileManager.default.fileExists(atPath: folder.appending(path: sealedKey).path) { throw RecoveryKeyError.missing }
            putAside = try setAside(folder, in: parent, today: today)
        }
        let bytes: Data
        if let kept { bytes = kept } else {
            bytes = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try shelf.keep(bytes)
            guard try shelf.read() == bytes else { throw RecoveryKeyError.unavailable("The key to earlier versions could not be kept.") }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let store = try open(file, SymmetricKey(data: bytes)) else { throw StorageError.invariantViolation("A new version store did not open.") }
        return Opening(store: store, putAside: putAside)
    }

    /// Nil if the key doesn't fit or the file isn't a store. Throws if the disk
    /// or another process is in the way, which says nothing about the store.
    private static func open(_ file: URL, _ key: SymmetricKey) throws -> VersionStore? {
        let database: SQLiteConnection
        do {
            database = try SQLiteConnection(path: file.path, busyTimeoutMilliseconds: 5_000)
        } catch let error as StorageError {
            if isDamage(error) { return nil }
            throw error
        }
        do {
            if try !database.tableNames().contains("versions") {
                try database.withTransaction {
                    try database.execute("""
                        CREATE TABLE versions (id INTEGER PRIMARY KEY AUTOINCREMENT, text_id TEXT NOT NULL, made_at REAL NOT NULL,
                        reason TEXT NOT NULL, size INTEGER NOT NULL, is_whole INTEGER NOT NULL, head INTEGER NOT NULL, tail INTEGER NOT NULL,
                        nonce BLOB NOT NULL, sealed BLOB NOT NULL)
                        """)
                    try database.execute("CREATE INDEX versions_text ON versions(text_id, id)")
                    try database.execute("CREATE TABLE lock (id INTEGER PRIMARY KEY CHECK (id = 1), check_value BLOB NOT NULL)")
                    let insert = try database.prepare("INSERT INTO lock (id, check_value) VALUES (1, ?)")
                    try insert.bindBlob(1, try RecoveryCipher.keyCheckValue(for: key))
                    _ = try insert.step()
                }
            }
            try database.execute("CREATE TABLE IF NOT EXISTS shared (version INTEGER PRIMARY KEY, text_id TEXT NOT NULL, made_at REAL NOT NULL, nonce BLOB NOT NULL, sealed BLOB NOT NULL)")
            try database.execute("CREATE INDEX IF NOT EXISTS shared_text ON shared(text_id, version)")
            let check = try database.prepare("SELECT check_value FROM lock WHERE id = 1")
            guard try check.step(), try check.requiredBlob(0) == RecoveryCipher.keyCheckValue(for: key) else { database.close(); return nil }
            // Nobody else holds this connection; from here on it is the actor's.
            nonisolated(unsafe) let connection = database, itsKey = key
            return VersionStore(database: connection, key: itsKey)
        } catch let error as StorageError {
            database.close()
            if isDamage(error) { return nil }
            throw error
        }
    }

    private static func isDamage(_ error: StorageError) -> Bool {
        switch error { case .corruptDatabase: true; default: false }
    }

    private static func setAside(_ folder: URL, in parent: URL, today: Date) throws -> URL {
        let day = Date.FormatStyle(locale: Locale(identifier: "en_GB")).day().month(.wide).year().format(today)
        let name = FileName.free("Versions, locked on \(day)") { FileManager.default.fileExists(atPath: parent.appending(path: $0).path) }
        let aside = parent.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folder, to: aside)
        return aside
    }

    private init(database: SQLiteConnection, key: SymmetricKey) { self.database = database; self.key = key }

    // MARK: - Keeping

    /// Keeps the text as it is. A text that is already kept isn't kept twice,
    /// unless this time it went out or came from elsewhere.
    @discardableResult
    public func keep(_ text: Data, of number: UUID, reason: TextVersion.Reason, at now: Double = Date().timeIntervalSince1970) throws -> TextVersion? {
        try ensureOpen()
        // An entry that doesn't open costs only itself: the next one is whole.
        let last: Newest?
        do { last = try newest(of: number) } catch StorageError.tamperDetected { last = nil }
        if let last, last.text == text, last.reason == reason || ![.published, .elsewhere].contains(reason) { return nil }
        let (id, entry) = try database.withTransaction {
            // Told by the one before only if that is still the newest on the disk.
            let isNext = try last.map { try newestID(of: number) == $0.id && $0.sinceWhole < Self.wholeEvery - 1 } ?? false
            let entry = Entry(text, after: isNext ? last?.text : nil)
            return (try insert(entry, of: number, reason: reason, madeAt: now, size: text.count), entry)
        }
        newest[number] = Newest(id: id, text: text, reason: reason, sinceWhole: entry.isWhole ? 0 : (last?.sinceWhole ?? 0) + 1)
        return TextVersion(id: id, madeAt: now, reason: reason, size: text.count)
    }

    /// A closed text no longer needs its newest version at hand.
    public func letGo(_ number: UUID) { newest[number] = nil }

    // MARK: - What several Macs share

    /// Versions that were sent or taken in, for ninety days: where two Macs wrote,
    /// the words both began with tell what each of them did. They stand in a row of
    /// their own and never among the author's versions.
    public static let sharedDays = 90.0

    /// The same text's number in that row.
    static func shadow(of number: UUID) -> UUID {
        var bytes = StorageEncoding.uuid(number)
        for place in bytes.indices { bytes[place] ^= 0x5A }
        return UUID(uuidString: Self.name(bytes)) ?? number
    }
    private static func name(_ bytes: Data) -> String {
        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        return [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(Array(hex)[$0]) }.joined(separator: "-")
    }

    /// - Parameter about: everything that isn't the text, in the caller's own words
    public func keepShared(_ text: Data, about: Data, of number: UUID, at now: Double = Date().timeIntervalSince1970) throws {
        let shadow = Self.shadow(of: number), before = try newestID(of: shadow)
        let last = try? newest(of: shadow)
        // The same words under another clock are an entry of their own.
        let entry = Entry(text, after: last.flatMap { $0.id == before && $0.sinceWhole < Self.wholeEvery - 1 ? $0.text : nil })
        let nonce = Data(AES.GCM.Nonce()), sealed = try RecoveryCipher.seal(about, key: key, nonce: nonce, aad: Data("NWSHARED1".utf8) + StorageEncoding.uuid(number))
        let id = try database.withTransaction {
            let id = try insert(entry, of: shadow, reason: .elsewhere, madeAt: now, size: text.count)
            let row = try database.prepare("INSERT INTO shared (version, text_id, made_at, nonce, sealed) VALUES (?, ?, ?, ?, ?)")
            try row.bindInt64(1, id); try row.bindText(2, number.uuidString); try row.bindDouble(3, now); try row.bindBlob(4, nonce); try row.bindBlob(5, sealed)
            _ = try row.step()
            return id
        }
        newest[shadow] = Newest(id: id, text: text, reason: .elsewhere, sinceWhole: entry.isWhole ? 0 : (last?.sinceWhole ?? 0) + 1)
    }

    /// The newest first, without their words.
    public func shared(of number: UUID) throws -> [(id: TextVersion.ID, about: Data)] {
        try ensureOpen()
        let rows = try database.prepare("SELECT version, nonce, sealed FROM shared WHERE text_id = ? ORDER BY version DESC")
        try rows.bindText(1, number.uuidString)
        var found: [(id: TextVersion.ID, about: Data)] = []
        while try rows.step() {
            if let about = try? RecoveryCipher.open(try rows.requiredBlob(2), key: key, nonce: try rows.requiredBlob(1), aad: Data("NWSHARED1".utf8) + StorageEncoding.uuid(number)) { found.append((rows.columnInt64(0), about)) }
        }
        return found
    }
    public func sharedText(_ id: TextVersion.ID, of number: UUID) throws -> Data? { try text(of: id, in: Self.shadow(of: number)) }

    // MARK: - Looking back

    /// The versions that can be read, from the oldest to the newest.
    public func versions(of number: UUID) throws -> [TextVersion] {
        let all = try entries(of: number)
        if unreadable[number] == nil {
            var readable: Set<TextVersion.ID> = []
            try read(number, upTo: nil) { version, _ in readable.insert(version.id) }
            unreadable[number] = Set(all.map(\.id)).subtracting(readable)
        }
        return all.filter { unreadable[number]?.contains($0.id) != true }
    }

    private func entries(of number: UUID) throws -> [TextVersion] {
        try ensureOpen()
        let select = try database.prepare("SELECT id, made_at, reason, size FROM versions WHERE text_id = ? ORDER BY id")
        try select.bindText(1, number.uuidString)
        var found: [TextVersion] = []
        // A reason of a later build doesn't hide the others.
        while try select.step() { if let version = try? Self.version(select) { found.append(version) } }
        return found
    }

    public func text(of version: TextVersion.ID, in number: UUID) throws -> Data? {
        var result: Data?
        try read(number, upTo: version) { if $0.id == version { result = $1 } }
        return result
    }

    /// Goes through all versions of a text once, from the oldest to the newest.
    public func forEachText(of number: UUID, _ body: @Sendable (TextVersion, Data) -> Void) throws { try read(number, upTo: nil) { body($0, $1) } }

    public func lastText(of number: UUID) throws -> Data? {
        do { return try newest(of: number)?.text } catch StorageError.tamperDetected { return try versions(of: number).last.flatMap { try text(of: $0.id, in: number) } }
    }

    public func texts() throws -> [UUID] {
        try ensureOpen()
        let select = try database.prepare("SELECT DISTINCT text_id FROM versions")
        var found: [UUID] = []
        while try select.step() { if let id = UUID(uuidString: try select.requiredText(0)) { found.append(id) } }
        return found
    }

    // MARK: - Thinning and forgetting

    /// All of the last seven days stay, then one an hour for thirty days, then
    /// one a day. The first, the newest, every published version and every one
    /// from elsewhere stay for good.
    static func staying(_ versions: [TextVersion], now: Double, calendar: Calendar) -> Set<TextVersion.ID> {
        var staying: Set<TextVersion.ID> = [], slots: [String: TextVersion.ID] = [:]
        for version in versions {
            let age = now - version.madeAt
            if version.id == versions.first?.id || version.id == versions.last?.id || version.reason == .published || version.reason == .elsewhere || age < 7 * 86_400 {
                staying.insert(version.id)
            } else {
                let parts = calendar.dateComponents(age < 37 * 86_400 ? [.year, .month, .day, .hour] : [.year, .month, .day], from: Date(timeIntervalSince1970: version.madeAt))
                slots["\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)-\(parts.hour ?? -1)"] = version.id
            }
        }
        return staying.union(slots.values)
    }

    /// Returns how many versions went.
    @discardableResult
    public func thin(now: Double = Date().timeIntervalSince1970, calendar: Calendar = .current) throws -> Int {
        var gone = 0
        let shared = Set(try sharedRows())
        for number in try texts() {
            let all = try entries(of: number), isShared = all.contains { shared.contains($0.id) }
            let staying = isShared ? Set(all.filter { now - $0.madeAt < Self.sharedDays * 86_400 || $0.id == all.last?.id }.map(\.id)) : Self.staying(all, now: now, calendar: calendar)
            guard staying.count < all.count else { continue }
            // What can't be read stays, and nothing is told by it.
            let closed = Set(all.map(\.id)).subtracting(try versions(of: number).map(\.id))
            try database.withTransaction {
                var before: (id: Int64, text: Data)?, sinceWhole = 0, mustRewrite = false
                try read(number, upTo: nil) { version, text in
                    let remove = try self.database.prepare("DELETE FROM versions WHERE id = ?")
                    try remove.bindInt64(1, version.id)
                    guard staying.contains(version.id) else { _ = try remove.step(); gone += 1; mustRewrite = true; return }
                    // What follows a version that went has to be told anew.
                    if mustRewrite {
                        let isNext = before.map { last in !closed.contains { last.id < $0 && $0 < version.id } } ?? false
                        let entry = Entry(text, after: isNext && sinceWhole < Self.wholeEvery - 1 ? before?.text : nil)
                        _ = try remove.step()
                        _ = try self.insert(entry, of: number, reason: version.reason, madeAt: version.madeAt, size: version.size, id: version.id)
                        sinceWhole = entry.isWhole ? 0 : sinceWhole + 1
                        mustRewrite = false
                    } else { sinceWhole += 1 }
                    before = (version.id, text)
                }
            }
            newest[number] = nil; unreadable[number] = nil
        }
        try database.execute("DELETE FROM shared WHERE version NOT IN (SELECT id FROM versions)")
        return gone
    }

    private func sharedRows() throws -> [TextVersion.ID] {
        let rows = try database.prepare("SELECT version FROM shared")
        var found: [TextVersion.ID] = []
        while try rows.step() { found.append(rows.columnInt64(0)) }
        return found
    }

    public func forget(_ number: UUID) throws {
        try ensureOpen()
        try database.withTransaction {
            for one in [number, Self.shadow(of: number)] {
                newest[one] = nil; unreadable[one] = nil
                let remove = try database.prepare("DELETE FROM versions WHERE text_id = ?")
                try remove.bindText(1, one.uuidString)
                _ = try remove.step()
            }
            let remove = try database.prepare("DELETE FROM shared WHERE text_id = ?")
            try remove.bindText(1, number.uuidString)
            _ = try remove.step()
        }
    }

    public func forgetAll() throws {
        try ensureOpen()
        newest = [:]; unreadable = [:]
        try database.withTransaction { try database.execute("DELETE FROM versions"); try database.execute("DELETE FROM shared") }
        try database.execute("VACUUM")
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true; newest = [:]
        try? database.checkpointAndClose()
        database.close()
    }

    // MARK: - Entries

    /// A version as it lies on the disk: the changed middle, and how much of the
    /// version before stands before and after it.
    private struct Entry {
        let isWhole: Bool, head: Int, tail: Int, middle: Data, digest: Data

        init(_ text: Data, after before: Data?) {
            digest = SourceSnapshot.sha256(text)
            if let before {
                let (head, tail) = Self.common(before, text)
                let middle = Data(text.dropFirst(head).dropLast(tail))
                if middle.count <= text.count / 2 || text.isEmpty { (isWhole, self.head, self.tail, self.middle) = (false, head, tail, middle); return }
            }
            (isWhole, head, tail, middle) = (true, 0, 0, text)
        }

        static func common(_ a: Data, _ b: Data) -> (Int, Int) {
            a.withUnsafeBytes { a in b.withUnsafeBytes { b in
                let most = min(a.count, b.count)
                var head = 0
                while head < most, a[head] == b[head] { head += 1 }
                var tail = 0
                while tail < most - head, a[a.count - 1 - tail] == b[b.count - 1 - tail] { tail += 1 }
                return (head, tail)
            } }
        }
    }

    private static func aad(_ number: UUID, _ reason: TextVersion.Reason, _ madeAt: Double, _ size: Int, _ isWhole: Bool, _ head: Int, _ tail: Int) -> Data {
        var out = Data("NWVERSION1".utf8)
        out.append(StorageEncoding.uuid(number))
        for value in [madeAt.bitPattern, UInt64(size), isWhole ? 1 : 0, UInt64(head), UInt64(tail)] { out.append(StorageEncoding.uint64(value)) }
        out.append(Data(reason.rawValue.utf8))
        return out
    }

    private func insert(_ entry: Entry, of number: UUID, reason: TextVersion.Reason, madeAt: Double, size: Int, id: Int64? = nil) throws -> Int64 {
        let nonce = Data(AES.GCM.Nonce())
        // The digest lies sealed too: in the open it would betray a known text.
        let sealed = try RecoveryCipher.seal(entry.digest + entry.middle, key: key, nonce: nonce,
                                             aad: Self.aad(number, reason, madeAt, size, entry.isWhole, entry.head, entry.tail))
        let insert = try database.prepare("INSERT INTO versions (\(id == nil ? "" : "id, ")text_id, made_at, reason, size, is_whole, head, tail, nonce, sealed) VALUES (\(id == nil ? "" : "?10, ")?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)")
        try insert.bindText(1, number.uuidString); try insert.bindDouble(2, madeAt); try insert.bindText(3, reason.rawValue)
        try insert.bindInt64(4, Int64(size)); try insert.bindInt64(5, entry.isWhole ? 1 : 0)
        try insert.bindInt64(6, Int64(entry.head)); try insert.bindInt64(7, Int64(entry.tail))
        try insert.bindBlob(8, nonce); try insert.bindBlob(9, sealed)
        if let id { try insert.bindInt64(10, id) }
        _ = try insert.step()
        if let id { return id }
        let last = try database.prepare("SELECT last_insert_rowid()")
        guard try last.step() else { throw StorageError.invariantViolation("A kept version has no number.") }
        return last.columnInt64(0)
    }

    private static func version(_ row: SQLiteStatement) throws -> TextVersion {
        guard let reason = TextVersion.Reason(rawValue: try row.requiredText(2)) else { throw StorageError.tamperDetected("A version has an unknown reason.") }
        return TextVersion(id: row.columnInt64(0), madeAt: row.columnDouble(1), reason: reason, size: Int(row.columnInt64(3)))
    }

    /// Rebuilds the texts one after the other, beginning at the last whole one
    /// that is needed. What doesn't open is left out, with everything that is
    /// told by it, up to the next whole one. `body` may change the rows it has
    /// been given.
    private func read(_ number: UUID, upTo version: TextVersion.ID?, _ body: (TextVersion, Data) throws -> Void) throws {
        try ensureOpen()
        var start: Int64 = 0
        if let version {
            let whole = try database.prepare("SELECT COALESCE(MAX(id), 0) FROM versions WHERE text_id = ? AND is_whole = 1 AND id <= ?")
            try whole.bindText(1, number.uuidString); try whole.bindInt64(2, version)
            if try whole.step() { start = whole.columnInt64(0) }
        }
        let numbers = try database.prepare("SELECT id FROM versions WHERE text_id = ? AND id >= ? AND id <= ? ORDER BY id")
        try numbers.bindText(1, number.uuidString); try numbers.bindInt64(2, start); try numbers.bindInt64(3, version ?? .max)
        var ids: [Int64] = []
        while try numbers.step() { ids.append(numbers.columnInt64(0)) }
        var before: Data? = Data()
        for id in ids {
            guard let (found, text) = try content(of: id, in: number, after: before) else { before = nil; continue }
            before = text
            try body(found, text)
        }
    }

    /// Nil if the entry is damaged or was told by one that is.
    private func content(of id: Int64, in number: UUID, after before: Data?) throws -> (TextVersion, Data)? {
        do {
            let row = try database.prepare("SELECT id, made_at, reason, size, is_whole, head, tail, nonce, sealed FROM versions WHERE id = ?")
            try row.bindInt64(1, id)
            guard try row.step() else { return nil }
            let found = try Self.version(row), isWhole = row.columnInt64(4) == 1, head = Int(row.columnInt64(5)), tail = Int(row.columnInt64(6))
            guard isWhole || before != nil else { return nil }
            let before = before ?? Data()
            let content = try RecoveryCipher.open(try row.requiredBlob(8), key: key, nonce: try row.requiredBlob(7),
                                                  aad: Self.aad(number, found.reason, found.madeAt, found.size, isWhole, head, tail))
            guard content.count >= 32, isWhole || head >= 0 && tail >= 0 && head + tail <= before.count else { return nil }
            let middle = content.dropFirst(32), text = isWhole ? Data(middle) : Data(before.prefix(head)) + middle + before.suffix(tail)
            return SourceSnapshot.sha256(text) == content.prefix(32) ? (found, text) : nil
        } catch let error as StorageError {
            // A locked or full disk says nothing about the entry.
            switch error { case .tamperDetected, .corruptDatabase: return nil; default: throw error }
        }
    }

    private func newestID(of number: UUID) throws -> Int64 {
        let select = try database.prepare("SELECT COALESCE(MAX(id), 0) FROM versions WHERE text_id = ?")
        try select.bindText(1, number.uuidString)
        return try select.step() ? select.columnInt64(0) : 0
    }

    private func newest(of number: UUID) throws -> Newest? {
        if let known = newest[number] { return known }
        let select = try database.prepare("SELECT MAX(id), (SELECT COUNT(*) FROM versions b WHERE b.text_id = ?1 AND b.id > COALESCE((SELECT MAX(id) FROM versions c WHERE c.text_id = ?1 AND c.is_whole = 1), 0)) FROM versions WHERE text_id = ?1")
        try select.bindText(1, number.uuidString)
        guard try select.step(), select.columnInt64(0) > 0 else { return nil }
        let id = select.columnInt64(0), since = Int(select.columnInt64(1))
        var found: Newest?
        try read(number, upTo: id) { version, text in if version.id == id { found = Newest(id: id, text: text, reason: version.reason, sinceWhole: since) } }
        guard let found else { throw StorageError.tamperDetected("The newest version doesn’t open.") }
        newest[number] = found
        return found
    }

    private func ensureOpen() throws { if isClosed { throw StorageError.storeClosed } }
}

import AppKit
import CryptoKit
import WriterFoundation
import WriterNostr
import WriterStorage

/// What the app remembers beside the texts: where they are, how they were left,
/// their earlier versions and, where the author wants it, their writing history.
/// No text needs any of it to be opened, written or saved.
@MainActor
final class WriterDesk: ObservableObject {
    static var current: WriterDesk = isTesting ? .forTests(ApplicationEnvironment.testSuite == nil ? nil : PrivateData.current.folder) : .init(folder: PrivateData.current.folder, ownHome: .documentsDirectory, shelf: KeychainShelf(), libraryShelf: KeychainShelf(account: "library"))

    /// Tests never see the author's texts, folders or Keychain.
    private static var isTesting: Bool { ApplicationEnvironment.testSuite != nil || NSClassFromString("XCTestCase") != nil }

    static func forTests(_ folder: URL? = nil, shelf: any VersionKeyShelf = MemoryShelf(), libraryShelf: any LibraryKeyShelf = MemoryShelf()) -> WriterDesk {
        let folder = folder ?? .temporaryDirectory.appending(path: "desk-\(UUID())", directoryHint: .isDirectory)
        return WriterDesk(folder: folder, ownHome: folder.appending(path: "Documents", directoryHint: .isDirectory), shelf: shelf, libraryShelf: libraryShelf)
    }

    let folder: URL
    /// The app's own folder. New texts live here until the author chooses another.
    let ownHome: URL
    let versions: VersionKeeper
    let history: HistoryKeeper
    @Published private(set) var library = WriterMemory.Library()
    /// Nil if not even the app's own folder can be written. Writing goes on.
    let memory: WriterMemory?

    private let bookmarks = NativeSourceBookmarks()
    private let writing = DispatchQueue(label: "WriterDesk", qos: .utility)
    private var homeLease: SelectedSourceLease?
    private var versionsOnTheirWay: Task<Void, Never>?
    private(set) var isClosed = false
    /// Set while the app quits: windows that close now shall come back.
    var isQuitting = false

    init(folder: URL, ownHome: URL, shelf: any VersionKeyShelf, libraryShelf: any LibraryKeyShelf = MemoryShelf(), history: HistoryKeeper? = nil) {
        self.folder = folder; self.ownHome = ownHome
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.createDirectory(at: ownHome, withIntermediateDirectories: true)
        memory = try? WriterMemory(folder)
        versions = VersionKeeper(folder: folder, shelf: shelf, libraryShelf: libraryShelf); self.libraryShelf = libraryShelf
        self.history = history ?? HistoryKeeper(folder: folder, shelf: shelf)
        library = memory?.library() ?? .init()
    }

    /// Knows every text. Built when somebody asks for the first time.
    var keeper: LibraryKeeper {
        if let knownKeeper { return knownKeeper }
        let keeper = LibraryKeeper(desk: self)
        knownKeeper = keeper
        return keeper
    }
    private var knownKeeper: LibraryKeeper?

    /// The same texts on relays and on the author's other Macs, if that is wanted.
    private(set) lazy var secondCopy = SecondCopy(desk: self, shelf: libraryShelf)
    private let libraryShelf: any LibraryKeyShelf

    func closeKeeper() async { await knownKeeper?.close() }

    /// Nothing has been written here yet.
    var isNew: Bool { library.texts.isEmpty }

    /// Texts that no window shows, with their undo steps, the last one at the end.
    private var resting: [WriterDocument] = []

    /// The window shows another text now. The last few stay as they were left.
    func rest(_ document: WriterDocument) {
        resting.removeAll { $0 === document || $0.isClosed || !$0.windowControllers.isEmpty }
        guard document.sessionSnapshot?.byteCount ?? 0 > 0 else { document.close(); return }
        resting.append(document)
        while resting.count > 6 {
            let oldest = resting.removeFirst()
            Task { if await oldest.saveNow(), oldest.windowControllers.isEmpty, !oldest.isClosed { oldest.close() } }
        }
    }

    // MARK: - Remembering

    /// Small files, written in order and away from the keyboard.
    private func write(_ work: @escaping @Sendable (WriterMemory) throws -> Void) {
        guard let memory, !isClosed else { return }
        writing.async { try? work(memory) }
    }

    func changeLibrary(_ change: (inout WriterMemory.Library) -> Void) {
        var next = library
        change(&next)
        guard next != library else { return }
        library = next
        write { [next] in try $0.keep(next) }
    }

    func note(_ number: UUID) -> WriterMemory.Note {
        // What is still on its way to the disk is newer than what lies there.
        writing.sync { memory?.note(number) ?? .init() }
    }
    func keep(_ note: WriterMemory.Note, for number: UUID) { write { try $0.keep(note, for: number) } }

    var quickNote: String {
        get { writing.sync { memory?.quickNote() ?? "" } }
        set { write { try $0.keepQuickNote(newValue) } }
    }

    // MARK: - Spare copies

    /// True once the words lie on the disk.
    func keepSpare(_ spare: WriterMemory.Spare, words: Data) async -> Bool {
        guard let memory, !isClosed else { return false }
        return await withCheckedContinuation { done in
            writing.async { done.resume(returning: (try? memory.keep(spare, words: words)) != nil) }
        }
    }

    func forgetSpare(_ number: UUID) async {
        guard let memory, !isClosed else { return }
        await withCheckedContinuation { done in writing.async { try? memory.forgetSpare(number); done.resume() } }
    }

    /// Words that couldn't reach their file the last time go there now, like
    /// words from another app: both versions become one text.
    func bringBackSpares() async {
        for (spare, words) in memory?.spares() ?? [] {
            let place = self.place(of: spare.number) ?? spare.path.map { URL(filePath: $0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            guard let place, let theirs = try? Data(contentsOf: place), let document = await document(at: place), document.sessionSnapshot != nil else {
                // No file any more: the words become a text of their own at home.
                let name = spare.path.map { URL(filePath: $0).deletingPathExtension().lastPathComponent }
                if let document = try? WriterDocument.open(words, number: spare.number, name: name, desk: self) {
                    document.cameFromSpare(SourceSnapshot.sha256(words)); await document.saveNow()
                }
                continue
            }
            if theirs == words { await forgetSpare(spare.number); continue }
            var text = words
            if SourceSnapshot.sha256(theirs) != spare.savedDigest {
                // Somebody else wrote into the file meanwhile. The last saved version tells whose words are new.
                var base: Data?
                for version in await versions.versions(of: spare.number).reversed() {
                    if let old = await versions.text(of: version.id, in: spare.number), SourceSnapshot.sha256(old) == spare.savedDigest { base = old; break }
                }
                guard let base else {
                    let name = place.deletingPathExtension().lastPathComponent
                    if let other = try? WriterDocument.open(words, name: name, in: holds(place) ? place.deletingLastPathComponent() : nil, desk: self), await other.saveNow() { await forgetSpare(spare.number) }
                    continue
                }
                let (a, b, c) = (String(decoding: base, as: UTF8.self), String(decoding: words, as: UTF8.self), String(decoding: theirs, as: UTF8.self))
                text = Data(await Task.detached { TextMerge.merge(base: a, b, c).text }.value.utf8)
            }
            document.keepVersion(.elsewhere)
            document.cameFromSpare(SourceSnapshot.sha256(words))
            document.takeIn(text, named: "Words That Were Kept")
            await document.saveNow()
        }
    }

    private func document(at place: URL) async -> WriterDocument? {
        if let open = NSDocumentController.shared.documents.compactMap({ $0 as? WriterDocument }).first(where: { $0.fileURL?.standardizedFileURL == place.standardizedFileURL }) { return open }
        return try? await NSDocumentController.shared.openDocument(withContentsOf: place, display: true).0 as? WriterDocument
    }

    /// Returns once everything is on the disk.
    func settle() async {
        await versionsOnTheirWay?.value
        await withCheckedContinuation { done in writing.async { done.resume() } }
    }

    /// Private data is being erased, so nothing more is written.
    func close() { isClosed = true; writing.sync {} }

    // MARK: - Numbers and places

    /// The number of the file at `url`. `candidate` is a number last seen at this
    /// place; whether it is the same text only its words can tell.
    func number(at url: URL, digest: Data) -> (number: UUID, candidate: UUID?) {
        let path = url.standardizedFileURL.path
        guard let found = TextNumber.read(at: url) else {
            guard let (key, known) = library.texts.first(where: { $0.value.path == path }), let before = UUID(uuidString: key) else { return (UUID(), nil) }
            return known.digest == digest ? (before, nil) : (UUID(), before)
        }
        let known = place(of: found).flatMap { TextNumber.read(at: $0) == found ? $0 : nil }
        return (TextNumber.settle(found: found, place: url, knownPlace: known, atPlace: nil, text: ""), nil)
    }

    /// Where a text is now, also if it was moved in Finder.
    func place(of number: UUID) -> URL? {
        guard let known = library.texts[number.uuidString] else { return nil }
        if let bookmark = known.bookmark, let url = try? bookmarks.resolve(bookmark).url { return url }
        let url = URL(filePath: known.path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func remember(_ number: UUID, at url: URL, digest: Data) {
        let path = url.standardizedFileURL.path
        var known = library.texts[number.uuidString] ?? .init(path: path)
        if known.path != path || known.bookmark == nil { known.bookmark = holds(url) ? nil : try? bookmarks.create(for: url) }
        known.path = path; known.title = url.deletingPathExtension().lastPathComponent; known.digest = digest; known.openedAt = Date().timeIntervalSince1970
        changeLibrary { library in
            // One place holds one text.
            for (other, value) in library.texts where value.path == path && other != number.uuidString {
                known.isPinned = known.isPinned ?? value.isPinned
                library.texts[other] = nil
            }
            library.texts[number.uuidString] = known
        }
    }

    /// The text is in the Trash. Its versions stay for as long as it might come back.
    func forgetPlace(of number: UUID) { changeLibrary { $0.texts[number.uuidString] = nil } }

    // MARK: - Home

    /// The folder new texts go to. If the chosen one can't be reached, the app's own.
    var home: URL { homeLease?.url ?? openHome() ?? ownHome }
    /// The name of the chosen folder while it can't be reached.
    var missingHome: String? { library.home != nil && home == ownHome ? library.home.map { URL(filePath: $0.path).lastPathComponent } : nil }

    private func openHome() -> URL? {
        guard let chosen = library.home, let grant = try? bookmarks.open(chosen.bookmark) else { return nil }
        homeLease = SelectedSourceLease(acquired: grant.url)
        guard FileManager.default.fileExists(atPath: grant.url.path) else { homeLease = nil; return nil }
        if let renewed = grant.renewed { changeLibrary { $0.home?.bookmark = renewed } }
        return grant.url
    }

    /// Whether the app may write here without asking.
    func holds(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return [ownHome, home].contains { let root = $0.standardizedFileURL.resolvingSymlinksInPath().path; return path == root || path.hasPrefix(root + "/") }
    }

    /// A free place in `folder` for a text that has no file yet.
    func newPlace(named name: String, in folder: URL? = nil) -> URL {
        let folder = folder ?? home
        let free = FileName.free(name) { FileManager.default.fileExists(atPath: folder.appending(path: "\($0).md").path) }
        return folder.appending(path: "\(free).md", directoryHint: .notDirectory)
    }

    /// Asks where texts shall live, and brings those there that the app kept so far.
    func chooseHome() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.title = "Where should your texts live?"; panel.message = panel.title; panel.prompt = "Keep them here"
        panel.directoryURL = FileManager.default.homeDirectory(forUser: NSUserName())?.appending(path: "Documents")
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { await self?.live(in: url) }
        }
    }

    func live(in chosen: URL) async {
        let real = FileManager.default.homeDirectory(forUser: NSUserName()) ?? .homeDirectory
        let access = chosen.startAccessingSecurityScopedResource() ? SelectedSourceLease(acquired: chosen) : nil
        defer { _ = access }
        var folder = chosen
        if [real, real.appending(path: "Documents"), real.appending(path: "Desktop")].contains(where: { $0.standardizedFileURL.path == chosen.standardizedFileURL.path }) {
            folder = chosen.appending(path: "Writer", directoryHint: .isDirectory)
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let bookmark = try bookmarks.create(for: folder)
            changeLibrary { $0.home = .init(bookmark: bookmark, path: folder.standardizedFileURL.path) }
            homeLease = nil
            await moveOwnTexts(to: home)
        } catch { NSApp.presentError(error) }
    }

    /// Every text from the app's own folder. One that can't be moved stays where it is.
    private func moveOwnTexts(to folder: URL) async {
        guard folder.standardizedFileURL != ownHome.standardizedFileURL else { return }
        let open = NSDocumentController.shared.documents.compactMap { $0 as? WriterDocument }
        // Open texts first: they take their pictures along themselves.
        for document in open {
            guard await document.saveNow(), let file = document.fileURL, file.deletingLastPathComponent().standardizedFileURL.path == ownHome.standardizedFileURL.path else { continue }
            try? await document.moveFile(to: newPlace(named: file.deletingPathExtension().lastPathComponent, in: folder), grantedAssetFolder: folder)
        }
        for file in (try? FileManager.default.contentsOfDirectory(at: ownHome, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
            guard !open.contains(where: { $0.fileURL?.standardizedFileURL == file.standardizedFileURL }) else { continue }
            let destination = file.pathExtension == "md" ? newPlace(named: file.deletingPathExtension().lastPathComponent, in: folder) : folder.appending(path: file.lastPathComponent)
            if (try? FileManager.default.moveItem(at: file, to: destination)) != nil, let number = TextNumber.read(at: destination) {
                changeLibrary { $0.texts[number.uuidString]?.path = destination.standardizedFileURL.path; $0.texts[number.uuidString]?.bookmark = nil }
            }
        }
    }

    // MARK: - Versions

    static var keepsVersions: Bool {
        get { ApplicationEnvironment.defaults.object(forKey: "keepsVersions") as? Bool ?? true }
        set { ApplicationEnvironment.defaults.set(newValue, forKey: "keepsVersions") }
    }

    /// Keeps a version after those that were asked for before it.
    func keepVersion(_ reason: TextVersion.Reason, thin: Bool = false, _ text: @escaping @MainActor () async -> (number: UUID, bytes: Data)?) {
        guard Self.keepsVersions, !isClosed else { return }
        let now = Date().timeIntervalSince1970, before = versionsOnTheirWay
        versionsOnTheirWay = Task { [versions] in
            await before?.value
            guard let text = await text() else { return }
            await versions.keep(text.bytes, of: text.number, reason: reason, at: now)
            if thin { await versions.thinOnceADay() }
        }
    }

    // MARK: - Coming back

    /// Notes which texts are open, and where.
    func noteSession(savedAt: Double? = nil) {
        guard !isQuitting else { return }
        var session = lastSession
        session.savedAt = savedAt ?? session.savedAt
        session.windows = NSApp.orderedWindows.reversed().compactMap { window in
            guard let document = (window.windowController as? WriterWindowController)?.writerDocument, document.desk === self,
                  let url = document.fileURL, let number = document.session?.snapshot.documentID.rawValue else { return nil }
            let frame = window.frame
            return .init(number: number, path: url.standardizedFileURL.path, bookmark: library.texts[number.uuidString]?.bookmark,
                         frame: .init(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height))
        }
        guard session != lastSession else { return }
        lastSession = session
        write { [session] in try $0.keep(session) }
    }
    private(set) lazy var lastSession = memory?.session() ?? .init()

    /// Opens a remembered place. The lease belongs to the document that uses it.
    func open(_ window: WriterMemory.Session.Window) -> (url: URL, lease: SelectedSourceLease?)? {
        if let bookmark = window.bookmark, let grant = try? bookmarks.open(bookmark) { return (grant.url, SelectedSourceLease(acquired: grant.url)) }
        if let url = place(of: window.number) { return (url, nil) }
        let url = URL(filePath: window.path)
        return FileManager.default.fileExists(atPath: url.path) ? (url, nil) : nil
    }
}

/// The key to earlier versions in the Keychain: the protected one where this
/// build may use it, else the login one.
struct KeychainShelf: LibraryKeyShelf {
    var account = "versions"
    private var store: KeychainKeyStore { KeychainKeyStore(service: PrivateData.current.versionsService, label: "Nostr Writer \(account)") }

    func read() throws -> Data? {
        do { return Data(try store.read(account: account)) }
        catch NostrKeyAccessError.missing { return nil }
        catch { throw RecoveryKeyError.unavailable(error.localizedDescription) }
    }

    func keep(_ key: Data) throws {
        do { try store.save(Array(key), account: account) } catch { throw RecoveryKeyError.unavailable(error.localizedDescription) }
    }
}

extension KeychainShelf {
    func forget() throws { do { try store.remove(account: account) } catch NostrKeyAccessError.missing {} catch { throw RecoveryKeyError.unavailable(error.localizedDescription) } }
    var older: any LibraryKeyShelf { KeychainShelf(account: account + " before") }
}

/// Where the key of the library lies, and the one before it for a while.
protocol LibraryKeyShelf: VersionKeyShelf {
    func forget() throws
    var older: any LibraryKeyShelf { get }
}

/// For tests, which must never touch anybody's Keychain.
final class MemoryShelf: LibraryKeyShelf, @unchecked Sendable {
    private let lock = NSLock()
    private var key: Data?
    private let refuses: Bool
    init(_ key: Data? = nil, refuses: Bool = false) { self.key = key; self.refuses = refuses }
    func read() throws -> Data? { try lock.withLock { if refuses { throw RecoveryKeyError.denied("No key for anybody.") }; return key } }
    func keep(_ key: Data) throws { try lock.withLock { if refuses { throw RecoveryKeyError.denied("No key for anybody.") }; self.key = key } }
    func forget() throws { lock.withLock { key = nil } }
    private var before: MemoryShelf?
    var older: any LibraryKeyShelf { lock.withLock { if let before { return before }; let new = MemoryShelf(); before = new; return new } }
}

/// Opens the versions when they are first needed. If that fails, only they
/// pause, and are tried again ten minutes later.
actor VersionKeeper {
    private let folder: URL
    private let shelf: any VersionKeyShelf, libraryShelf: any LibraryKeyShelf
    private var store: VersionStore?
    private var nextTry = ContinuousClock.Instant.now
    /// Versions whose key is gone, put aside at this launch.
    private(set) var putAside: URL?
    private(set) var problem: String?

    init(folder: URL, shelf: any VersionKeyShelf, libraryShelf: any LibraryKeyShelf = MemoryShelf()) { self.folder = folder; self.shelf = shelf; self.libraryShelf = libraryShelf }

    private func open() -> VersionStore? {
        if let store { return store }
        guard .now >= nextTry else { return nil }
        do {
            let opening: VersionStore.Opening
            do { opening = try VersionStore.open(in: folder, shelf: shelf) }
            // The key of the library, from the Keychain or the recovery sheet, opens this one.
            catch RecoveryKeyError.missing where unseal() { opening = try VersionStore.open(in: folder, shelf: shelf) }
            store = opening.store; putAside = opening.putAside ?? putAside; problem = nil; isKeyMissing = false
        } catch {
            isKeyMissing = (error as? RecoveryKeyError) == .missing
            problem = error.localizedDescription; nextTry = .now + .seconds(600)
        }
        return store
    }

    func keep(_ text: Data, of number: UUID, reason: TextVersion.Reason, at now: Double = Date().timeIntervalSince1970) async {
        do { _ = try await open()?.keep(text, of: number, reason: reason, at: now) } catch { problem = error.localizedDescription }
    }
    /// The versions are there, and only the recovery sheet can open them.
    private(set) var isKeyMissing = false
    private var sealed: URL { folder.appending(path: "Versions/\(VersionStore.sealedKey)", directoryHint: .notDirectory) }

    private func unseal() -> Bool {
        guard let library = try? libraryShelf.read(), let key = try? LibraryKey(bytes: Array(library)), let closed = try? String(contentsOf: sealed, encoding: .utf8),
              let bytes = try? key.open(closed), bytes.count == 32 else { return false }
        return (try? shelf.keep(Data(bytes))) != nil
    }

    /// Closes the key to the versions with the key of the library, so that one sheet of paper opens both.
    func seal(with library: LibraryKey) {
        guard open() != nil, let key = try? shelf.read(), let closed = try? library.seal(Array(key)) else { return }
        try? Data(closed.utf8).write(to: sealed, options: .atomic)
    }
    /// There is another key of the library now. Whatever waited for it is tried at once.
    func tryAgain() { nextTry = .now; _ = open() }

    func share(_ text: Data, about: Data, of number: UUID) async { try? await open()?.keepShared(text, about: about, of: number) }
    func shared(of number: UUID) async -> [(id: TextVersion.ID, about: Data)] { (try? await open()?.shared(of: number)) ?? [] }
    func sharedText(_ id: TextVersion.ID, of number: UUID) async -> Data? { try? await open()?.sharedText(id, of: number) }

    func versions(of number: UUID) async -> [TextVersion] { (try? await open()?.versions(of: number)) ?? [] }
    func text(of version: TextVersion.ID, in number: UUID) async -> Data? { try? await open()?.text(of: version, in: number) }
    func lastText(of number: UUID) async -> Data? { try? await open()?.lastText(of: number) }
    func letGo(_ number: UUID) async { await store?.letGo(number) }

    func thinOnceADay() async {
        let key = "thinnedVersionsAt", today = Date().timeIntervalSince1970
        let last = await MainActor.run { ApplicationEnvironment.defaults.double(forKey: key) }
        guard today - last > 86_400, let store = open() else { return }
        await MainActor.run { ApplicationEnvironment.defaults.set(today, forKey: key) }
        _ = try? await store.thin()
    }

    /// Bytes on the disk.
    func size() -> Int {
        let place = folder.appending(path: "Versions", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
    func empty() async { try? await open()?.forgetAll() }
    func close() async { await store?.close(); store = nil; nextTry = .now }
}

/// Every single edit, for authors who want a writing record. Off until asked for.
actor HistoryKeeper {
    private let folder: URL
    private let shelf: any VersionKeyShelf
    private var opening: Task<HistoryJournal, Error>?

    init(folder: URL, shelf: any VersionKeyShelf) { self.folder = folder; self.shelf = shelf }
    init(journal: HistoryJournal) { folder = .temporaryDirectory; shelf = MemoryShelf(); opening = Task { journal } }

    func journal() async throws -> HistoryJournal {
        if let opening { return try await opening.value }
        let task = Task { try await open() }
        opening = task
        do { return try await task.value } catch { opening = nil; throw error }
    }

    /// Closes the journal at the end of the app. No document closes it: it is
    /// shared by all of them.
    func close() async {
        await HistoryEndings.wait()
        guard let opening else { return }
        if let journal = try? await opening.value { await journal.close() }
        self.opening = nil
    }

    private struct ShelfKey: RecoveryKeyProviding {
        let key: Data
        func loadRecoveryKey() async throws -> SymmetricKey { SymmetricKey(data: key) }
    }

    private func open() async throws -> HistoryJournal {
        let place = folder.appending(path: "History", directoryHint: .isDirectory), file = place.appending(path: "history.sqlite")
        // A history that an earlier build began goes on where it is.
        if !FileManager.default.fileExists(atPath: file.path), let old = try? await OldStore.history(in: folder) { return old }
        var key = try shelf.read()
        if key?.count != 32 {
            let new = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try shelf.keep(new)
            key = try shelf.read()
        }
        guard let key, key.count == 32 else { throw RecoveryKeyError.missing }
        let make = { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        try make()
        // Tells one key from another without giving it away.
        let sign = Data(SHA256.hash(data: key)), signFile = place.appending(path: "key")
        if let before = try? Data(contentsOf: signFile), before != sign {
            // Its key is gone. Nothing is deleted, and a new history begins.
            let name = FileName.free("History, locked on \(FileName.dayName(Date()).dropFirst("Text of ".count))") { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
            try FileManager.default.moveItem(at: place, to: folder.appending(path: name))
            try make()
        }
        try sign.write(to: signFile, options: .atomic)
        return try HistoryJournal(configuration: .init(databaseURL: file), keyProvider: ShelfKey(key: key))
    }
}

/// The last words of closed documents on their way into the writing history.
/// Closing a window never waits for them; quitting does.
@MainActor
enum HistoryEndings {
    private static var running: [UUID: Task<Void, Never>] = [:]

    static func add(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        running[id] = Task { await work(); running[id] = nil }
    }

    static func wait() async { for ending in Array(running.values) { await ending.value } }
}

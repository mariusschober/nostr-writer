import AppKit
import WriterFoundation
import WriterNostr
import WriterStorage

/// The author's folder, as the other Macs see it: texts by number, with their
/// place in the folder for a name. Files stay plain files, and pages stay pages.
@MainActor
final class DeskLibrary: SyncedLibrary {
    private unowned let desk: WriterDesk
    private unowned let copy: SecondCopy
    private let file: URL

    /// A text whose name was taken here. It keeps its own name everywhere else.
    struct Alias: Codable, Equatable { var shared: String, here: String }
    private struct Names: Codable, Equatable {
        var aliases: [String: Alias] = [:]
        /// Files on disks that can't hold a number.
        var numbers: [String: UUID] = [:]
    }
    private var names: Names { didSet { if names != oldValue { try? JSONEncoder().encode(names).write(to: file, options: .atomic) } } }

    /// Where each text lay at the last look.
    private(set) var places: [String: URL] = [:]
    private var seen: [String: Double] = [:]
    /// Names that no other Mac could write.
    private(set) var leftOut: [String] = []

    init(desk: WriterDesk, copy: SecondCopy) {
        (self.desk, self.copy) = (desk, copy)
        file = desk.folder.appending(path: "Sync/Names.json", directoryHint: .notDirectory)
        names = (try? JSONDecoder().decode(Names.self, from: Data(contentsOf: file))) ?? .init()
    }

    private var isReachable: Bool { !desk.isClosed && desk.missingHome == nil }
    private var documents: [WriterDocument] { NSDocumentController.shared.documents.compactMap { $0 as? WriterDocument }.filter { $0.desk === desk && !$0.isClosed } }
    private func document(_ number: UUID) -> WriterDocument? { documents.first { $0.documentID.rawValue == number } }

    // MARK: - Names

    private static func real(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }

    /// Home, and other folders the author wants on the relays too. Those go along under their own name.
    private var roots: [(name: String, url: URL)] {
        [("", desk.home)] + desk.keeper.folders.dropFirst().filter { copy.settings.folders.contains($0.standardizedFileURL.path) }.map { ($0.lastPathComponent, $0) }
    }

    /// "Essays/On light.md", or nil if it lies outside.
    private func name(of path: String) -> String? {
        let path = Self.real(URL(filePath: path))
        for root in roots {
            let start = Self.real(root.url) + "/"
            if path.hasPrefix(start) { return (root.name.isEmpty ? "" : root.name + "/") + path.dropFirst(start.count) }
        }
        return nil
    }

    private func place(for name: String) -> URL {
        for root in roots.dropFirst() where name.hasPrefix(root.name + "/") { return root.url.appending(path: String(name.dropFirst(root.name.count + 1)), directoryHint: .notDirectory) }
        return desk.home.appending(path: name, directoryHint: .notDirectory)
    }

    /// The place, or the next free one beside it.
    private func freePlace(for name: String) throws -> URL {
        let wanted = place(for: name), folder = wanted.deletingLastPathComponent(), files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let stem = FileName.free(wanted.deletingPathExtension().lastPathComponent) { files.fileExists(atPath: folder.appending(path: "\($0).\(wanted.pathExtension)").path) }
        return folder.appending(path: "\(stem).\(wanted.pathExtension)", directoryHint: .notDirectory)
    }

    private func remember(_ id: String, _ shared: String, at url: URL) {
        let here = name(of: url.path) ?? ""
        names.aliases[id] = here == shared || here.isEmpty ? nil : Alias(shared: shared, here: here)
        places[id] = url
    }

    // MARK: - What there is

    func numbers() async -> [String] {
        guard isReachable else { return [] }
        let keeper = desk.keeper
        if !keeper.hasBegun { keeper.begin() }
        await keeper.settle()
        let all = await keeper.index.texts()
        var open: [String: UUID] = [:]
        for document in documents where document.hasFile { await document.awaitNumber(); if let url = document.fileURL { open[Self.real(url)] = document.documentID.rawValue } }
        // Of two files with one number the one the app knows is the text, and the other one a copy.
        func isKnown(_ text: WriterStorage.LibraryText) -> Bool { open[Self.real(text.url)] != nil || text.number.flatMap { desk.library.texts[$0.uuidString] }.map { Self.real(URL(filePath: $0.path)) == Self.real(text.url) } == true }
        var found: [String: URL] = [:], unwritable: [String] = []
        for text in all.sorted(by: { (isKnown($0) ? 0 : 1, $0.modified) < (isKnown($1) ? 0 : 1, $1.modified) }) {
            guard let name = name(of: text.path) else { continue }
            guard LibraryName.isSafe(name) else { unwritable.append(name); continue }
            let path = Self.real(text.url)
            var number = open[path] ?? text.number ?? names.numbers[path]
            if number == nil || found[number!.uuidString] != nil {
                guard text.isHere else { continue }
                number = await give(text.url, isCopy: number != nil)
            }
            if let number { found[number.uuidString] = text.url }
        }
        guard isReachable else { return [] }
        places = found; leftOut = unwritable.sorted()
        seen = Dictionary(all.map { ($0.path, $0.modified) }, uniquingKeysWith: { $1 })
        return found.keys.sorted()
    }

    /// A text without a number, or with the number of another one, gets its own.
    private func give(_ url: URL, isCopy: Bool) async -> UUID? {
        guard let bytes = await Task.detached(operation: { try? Data(contentsOf: url) }).value else { return nil }
        var number = UUID()
        if !isCopy {
            let known = desk.number(at: url, digest: SourceSnapshot.sha256(bytes))
            number = known.number
            if let candidate = known.candidate {
                let last = await desk.versions.lastText(of: candidate).map { String(decoding: $0, as: UTF8.self) }, words = String(decoding: bytes, as: UTF8.self)
                number = await Task.detached { TextNumber.settle(found: nil, place: url, knownPlace: nil, atPlace: (candidate, last), text: words) }.value
            }
        }
        // Somebody opened it meanwhile, so it has one.
        if let open = documents.first(where: { $0.fileURL.map(Self.real) == Self.real(url) }) { return open.documentID.rawValue }
        if !TextNumber.write(number, at: url) || TextNumber.read(at: url) != number { names.numbers[Self.real(url)] = number }
        return number
    }

    /// Which texts were changed by another app, or came or went, since the last look.
    func news() async -> [String] {
        let all = await desk.keeper.index.texts(), before = seen
        let changed = all.filter { before[$0.path] != $0.modified }, now = Set(all.map(\.path)), gone = before.keys.filter { !now.contains($0) }
        seen = Dictionary(all.map { ($0.path, $0.modified) }, uniquingKeysWith: { $1 })
        return changed.compactMap { $0.number?.uuidString } + gone.compactMap { path in places.first { $0.value.path == path }?.key }
    }

    /// Where it is now, also if it was moved out of the folder.
    private func whereabouts(of number: UUID) -> URL? {
        if let url = places[number.uuidString], FileManager.default.fileExists(atPath: url.path) { return url }
        guard let url = desk.place(of: number), !url.pathComponents.contains(".Trash"), TextNumber.read(at: url) == number else { return nil }
        return url
    }

    func text(_ id: String) async -> SharedText? {
        guard let number = UUID(uuidString: id), !desk.isClosed else { return nil }
        if let document = document(number) {
            // Only what the file has goes out. Otherwise a crash here would look like a deletion there.
            if document.needsSaving { await document.saveNow() }
            guard !document.needsSaving, let source = document.savedFile?.source, let url = document.fileURL else { return nil }
            var note = document.note
            note.sources?.digest = source.digest
            return SharedText(id: id, name: sharedName(id, url), text: source.string, side: TextSide(note, text: source.utf8))
        }
        guard let url = whereabouts(of: number) else { return nil }
        let isHere = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus != .notDownloaded
        guard isHere, let bytes = await Task.detached(operation: { try? Data(contentsOf: url) }).value, bytes.count <= 8 * 1_024 * 1_024, SourceSnapshot.firstInvalidUTF8Offset(in: bytes) == nil else { return nil }
        return SharedText(id: id, name: sharedName(id, url), text: String(decoding: bytes, as: UTF8.self), side: TextSide(desk.note(number), text: bytes))
    }

    private func sharedName(_ id: String, _ url: URL) -> String {
        guard let here = name(of: url.path) else { return "" }
        if let alias = names.aliases[id], alias.here == here { return alias.shared }
        return here
    }

    // MARK: - What comes

    func takesIn() async -> Bool { isReachable && copy.drive == nil }

    func put(_ version: SyncedVersion, of id: String, over before: SharedText?) async -> Bool {
        guard let number = UUID(uuidString: id), isReachable, !desk.isQuitting else { return false }
        guard let before else { return version.isInTrash || version.isGone ? true : lay(version, number) }
        guard let url = document(number)?.fileURL ?? whereabouts(of: number) else { return false }
        let wasOpen = document(number) != nil
        guard let document = try? await desk.keeper.opened(WriterStorage.LibraryText(path: url.path, number: number)) else { return false }
        defer { if !wasOpen, !document.isClosed, document.windowControllers.isEmpty { document.close() } }
        await document.awaitNumber()
        let old = Data(before.text.utf8)
        // Never between two keys, nor over words this version doesn't know.
        guard document.documentID.rawValue == number, document.isResting, !Self.isMenuOpen, !document.isSavingSource, document.savedFile?.source.utf8 == old, document.sourceBytes == old else { return false }
        if version.isInTrash { return await document.moveToTrash(byOtherMac: true) }
        let words = Data(version.text.utf8)
        var note = document.note
        note.sources?.digest = document.savedFile?.source.digest
        version.side.write(to: &note, text: words)
        note.twice = version.places.isEmpty ? nil : version.places
        if words != old { document.keepVersion(.elsewhere) }
        document.takeIn(words, note: note, fromOtherMac: words != old)
        if words != old { document.arrived(from: copy.otherMac) }
        guard await document.saveNow() else { return false }
        document.keepNote()
        if version.name != before.name, !before.name.isEmpty { await rename(document, id, version.name) } else if let url = document.fileURL { places[id] = url }
        if let window = document.shownIn, window.writerDocument === document { window.showOtherMac() }
        return true
    }

    /// Menus and sheets wait for an answer about the text as it stands.
    private static var isMenuOpen: Bool { RunLoop.main.currentMode == .eventTracking }

    /// A text that is new on this Mac.
    private func lay(_ version: SyncedVersion, _ number: UUID) -> Bool {
        guard LibraryName.isSafe(version.name), document(number) == nil else { return false }
        let id = number.uuidString, words = Data(version.text.utf8), wanted = place(for: version.name)
        do {
            var url = wanted
            // The very same words may lie there already, from a backup or an earlier key.
            if FileManager.default.fileExists(atPath: wanted.path), places.values.contains(where: { $0.path == wanted.path }) || (try? Data(contentsOf: wanted)) != words { url = try freePlace(for: version.name) }
            if !FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try words.write(to: url, options: .withoutOverwriting)
            }
            if !TextNumber.write(number, at: url) { names.numbers[Self.real(url)] = number }
            var note = desk.note(number)
            // Typed on the other Mac. Nothing says that it was there before.
            note.sources = note.sources ?? SourceMarks()
            version.side.write(to: &note, text: words)
            note.twice = version.places.isEmpty ? nil : version.places
            desk.keep(note, for: number)
            remember(id, version.name, at: url)
            return true
        } catch { return false }
    }

    /// It has another name or folder on the other Mac.
    private func rename(_ document: WriterDocument, _ id: String, _ name: String) async {
        guard LibraryName.isSafe(name), let old = document.fileURL else { return }
        guard Self.real(place(for: name)) != Self.real(old) else { remember(id, name, at: old); return }
        do {
            let place = try freePlace(for: name)
            try await document.moveFile(to: place, grantedAssetFolder: roots[0].url)
            remember(id, name, at: place)
        } catch { names.aliases[id] = Alias(shared: name, here: self.name(of: old.path) ?? "") }
    }

    // MARK: - Around it

    func card() async -> (called: String, drive: String?) { (copy.thisMac, copy.drive) }

    func ancestors(of id: String) async -> any SyncAncestors { EarlierVersions(versions: desk.versions, number: UUID(uuidString: id) ?? UUID()) }
}

/// The versions that were sent or taken in, where a merge finds what both Macs began with.
struct EarlierVersions: SyncAncestors {
    let versions: VersionKeeper, number: UUID

    func keep(_ version: SyncedVersion) async {
        var about = version
        about.text = ""
        guard let sealed = try? JSONEncoder().encode(about) else { return }
        await versions.share(Data(version.text.utf8), about: sealed, of: number)
    }

    func base(of one: SyncClock, _ other: SyncClock) async -> SyncedVersion? {
        var best: (TextVersion.ID, SyncedVersion)?
        for (id, about) in await versions.shared(of: number) {
            guard let version = try? JSONDecoder().decode(SyncedVersion.self, from: about), one.includes(version.clock), other.includes(version.clock) else { continue }
            if best == nil || best!.1.clock.total < version.clock.total { best = (id, version) }
        }
        guard var (id, version) = best, let text = await versions.sharedText(id, of: number) else { return nil }
        version.text = String(decoding: text, as: UTF8.self)
        return version
    }
}

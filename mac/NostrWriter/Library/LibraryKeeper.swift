import AppKit
import WriterFoundation
import WriterStorage

/// Knows every text in the author's folders and keeps knowing them. Built when
/// the drawer or ⌘O is wanted for the first time, or when the app has nothing to do.
@MainActor
final class LibraryKeeper: ObservableObject {
    @Published private(set) var texts: [LibraryText] = []
    /// The folder the drawer shows. Nil for all of them.
    @Published var folder: String? { didSet { if folder != oldValue { show() } } }
    /// Something that didn't work, in one sentence.
    @Published var notice: String?

    unowned let desk: WriterDesk
    let index: LibraryIndex
    let undo = UndoManager()
    private var access: [String: SelectedSourceLease] = [:]
    private var watcher: FolderWatcher?
    private var looking: Task<Void, Never>?
    private var watched: [String] = []

    init(desk: WriterDesk) {
        self.desk = desk
        index = LibraryIndex(desk.folder.appending(path: "Index.sqlite", directoryHint: .notDirectory))
    }

    // MARK: Folders

    /// Home first, then what the author added.
    var folders: [URL] {
        let home = desk.home
        return [home] + desk.library.folders.compactMap { known in
            guard known.path != home.standardizedFileURL.path else { return nil }
            return open(known)
        }
    }

    private func open(_ known: WriterMemory.Folder) -> URL {
        if let lease = access[known.path] { return lease.url }
        guard let grant = try? NativeSourceBookmarks().open(known.bookmark) else { return URL(filePath: known.path, directoryHint: .isDirectory) }
        access[known.path] = SelectedSourceLease(acquired: grant.url)
        if let renewed = grant.renewed {
            desk.changeLibrary { library in
                if let place = library.folders.firstIndex(where: { $0.path == known.path }) { library.folders[place].bookmark = renewed }
            }
        }
        return grant.url
    }

    var title: String { folder.map { URL(filePath: $0).lastPathComponent } ?? (desk.library.folders.isEmpty ? desk.home.lastPathComponent : "All Texts") }

    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = "Its texts will stand with yours. Nothing in it is changed."; panel.prompt = "Add"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            Task {
                do {
                    let bookmark = try await ScopedSourceFiles().bookmarkForExplicitSelection(url), path = url.standardizedFileURL.path
                    self.desk.changeLibrary { library in
                        library.folders.removeAll { $0.path == path }
                        library.folders.append(.init(bookmark: bookmark, path: path))
                    }
                    self.folder = path
                    self.begin()
                } catch { self.notice = "That folder couldn’t be opened. Nothing in it was changed." }
            }
        }
    }

    func leaveOut(_ path: String) {
        desk.changeLibrary { $0.folders.removeAll { $0.path == path } }
        access[path] = nil
        if folder == path { folder = nil }
        begin()
    }

    // MARK: Looking

    /// Looks at everything once and then listens. Also after the folders have changed.
    func begin() {
        let folders = folders, paths = folders.map(\.path)
        if paths != watched || watcher == nil {
            watcher?.stop(); watched = paths
            watcher = FolderWatcher(paths) { [weak self] changed in Task { @MainActor [weak self] in self?.look(at: changed) } }
        }
        look(at: nil)
    }

    var hasBegun: Bool { watcher != nil }

    private func look(at changed: [String]?) {
        let folders = folders, before = looking
        looking = Task { [weak self, index] in
            if before == nil, let self { await publish() }
            await before?.value
            let changes = if let changed { await index.look(at: changed, in: folders) } else { await index.look(into: folders) }
            guard let self else { return }
            notice = changes.missing.isEmpty ? nil : "“\(URL(filePath: changes.missing[0]).lastPathComponent)” can’t be reached now. Its texts are where you left them."
            if changes.isChanged || changed == nil { await publish() }
            if changes.isChanged { desk.secondCopy.filesChanged() }
        }
    }

    /// Everything that was asked for has been looked at.
    func settle() async { await looking?.value }

    private func show() { Task { await publish() } }

    private func publish() async {
        let folder = folder, known = await index.texts(in: folder.map { URL(filePath: $0, directoryHint: .isDirectory) })
        guard folder == self.folder else { return }
        let next = folder == nil ? withLooseTexts(known) : known
        if next != texts { texts = next }
    }

    /// Texts that were opened from somewhere else are still the author's.
    private func withLooseTexts(_ known: [LibraryText]) -> [LibraryText] {
        let roots = folders.map { $0.standardizedFileURL.resolvingSymlinksInPath().path + "/" }
        let loose = desk.library.texts.compactMap { number, text -> LibraryText? in
            guard text.bookmark != nil, !roots.contains(where: { URL(filePath: text.path).resolvingSymlinksInPath().path.hasPrefix($0) }) else { return nil }
            return LibraryText(path: text.path, number: UUID(uuidString: number), title: text.title ?? URL(filePath: text.path).deletingPathExtension().lastPathComponent,
                               modified: text.openedAt ?? 0, size: 0, words: 0, publishedAt: nil, isHere: true)
        }
        return loose.isEmpty ? known : (known + loose).sorted { $0.modified > $1.modified }
    }

    func close() async {
        watcher?.stop(); watcher = nil
        looking?.cancel(); await looking?.value
        await index.forgetAll()
    }

    // MARK: Opening

    func document(for text: LibraryText) -> WriterDocument? {
        let place = text.url.standardizedFileURL.resolvingSymlinksInPath()
        return NSDocumentController.shared.documents.compactMap { $0 as? WriterDocument }.first { $0.fileURL?.standardizedFileURL.resolvingSymlinksInPath() == place }
    }

    /// The document of a text, without showing it.
    func opened(_ text: LibraryText) async throws -> WriterDocument {
        if let open = document(for: text) { return open }
        var url = text.url, lease: SelectedSourceLease?
        if let number = text.number, let known = desk.library.texts[number.uuidString], known.bookmark != nil,
           let place = desk.open(.init(number: number, path: known.path, bookmark: known.bookmark, frame: .init(x: 0, y: 0, width: 0, height: 0))) { (url, lease) = (place.url, place.lease) }
        guard let document = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: false).0 as? WriterDocument else { throw CocoaError(.fileReadUnknown) }
        if let lease { document.retainSelectedScope(lease) }
        // Only the page gives a text its number, its notes and the state of its file.
        guard document.openPage() != nil else { throw CocoaError(.fileReadUnknown) }
        return document
    }

    // MARK: What can be done with a text

    func rename(_ text: LibraryText, to name: String) {
        let clean = FileName.clean(name)
        guard !clean.isEmpty, clean != text.url.deletingPathExtension().lastPathComponent else { return }
        move(text.url, to: text.url.deletingLastPathComponent(), named: clean, called: "Rename")
    }

    func move(_ text: LibraryText, to folder: URL) { move(text.url, to: folder, named: text.url.deletingPathExtension().lastPathComponent, called: "Move") }

    private func move(_ url: URL, to folder: URL, named name: String, called: String) {
        let free = FileName.free(name) { FileManager.default.fileExists(atPath: folder.appending(path: "\($0).\(url.pathExtension)").path) }
        let place = folder.appending(path: "\(free).\(url.pathExtension)", directoryHint: .notDirectory)
        work(with: url) { [weak self] document in
            try await document.moveFile(to: place, grantedAssetFolder: folder)
            if called == "Rename" { document.nameIsTheAuthors() }
            guard let self else { return }
            undo.registerUndo(withTarget: self) { keeper in
                keeper.move(place, to: url.deletingLastPathComponent(), named: url.deletingPathExtension().lastPathComponent, called: called)
            }
            undo.setActionName(called)
        }
    }

    func duplicate(_ text: LibraryText) {
        work(with: text.url) { [weak self] document in
            let copy = try document.copyOfItsOwn()
            guard await copy.saveNow(evenEmpty: true), let place = copy.fileURL else { throw CocoaError(.fileWriteUnknown) }
            copy.close()
            guard let self else { return }
            undo.registerUndo(withTarget: self) { $0.trash(place, called: "Duplicate") }
            undo.setActionName("Duplicate")
        }
    }

    func trash(_ text: LibraryText) { trash(text.url, called: "Move to Trash") }

    private func trash(_ url: URL, called: String) {
        work(with: url) { [weak self] document in
            guard await document.moveToTrash() else { return }
            guard let self, let trashed = document.placeInTrash else { return }
            undo.registerUndo(withTarget: self) { $0.bringBack(trashed, to: url, called: called) }
            undo.setActionName(called)
        }
    }

    private func bringBack(_ trashed: URL, to url: URL, called: String) {
        let name = url.deletingPathExtension().lastPathComponent, folder = url.deletingLastPathComponent()
        let free = FileName.free(name) { FileManager.default.fileExists(atPath: folder.appending(path: "\($0).\(url.pathExtension)").path) }
        do {
            try FileManager.default.moveItem(at: trashed, to: folder.appending(path: "\(free).\(url.pathExtension)"))
            undo.registerUndo(withTarget: self) { $0.trash(url, called: called) }
            undo.setActionName(called)
            look(at: [url.path])
        } catch { notice = "It is still in the Trash. Finder can put it back." }
    }

    private func work(with url: URL, _ body: @escaping @MainActor (WriterDocument) async throws -> Void) {
        Task {
            let text = LibraryText(path: url.path, number: TextNumber.read(at: url))
            let wasOpen = document(for: text) != nil
            do {
                let document = try await opened(text)
                defer { if !wasOpen, !document.isClosed { document.close() } }
                guard await document.saveNow() else { throw CocoaError(.fileWriteUnknown) }
                try await body(document)
            } catch { notice = "That didn’t work. The text is where it was, unchanged." }
        }
    }
}

extension LibraryText {
    /// "yesterday", or when it was published if nothing has been written since.
    @MainActor
    func when(now: Date = Date()) -> String {
        if let publishedAt, modified <= publishedAt + 60 { return "published \(When.day(Date(timeIntervalSince1970: publishedAt), now: now))" }
        return When.said(Date(timeIntervalSince1970: modified), now: now, usesTwelveHours: Self.usesTwelveHours)
    }
    private static let usesTwelveHours = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .current)?.contains("a") == true
}

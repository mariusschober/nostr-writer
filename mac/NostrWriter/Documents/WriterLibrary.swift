import AppKit
import SwiftUI
import WriterFoundation
import WriterStorage

final class SelectedSourceLease: Sendable {
    let url: URL
    init(acquired url: URL) { self.url = url }
    deinit { url.stopAccessingSecurityScopedResource() }
}

/// The folders and texts the sidebar shows. What it remembers is on the desk.
@MainActor
final class WriterLibraryModel: ObservableObject {
    struct OpenDocument: Identifiable {
        let document: WriterDocument
        let title: String
        var id: ObjectIdentifier { ObjectIdentifier(document) }
    }
    struct Folder: Identifiable {
        let path: String
        /// Nil for the folder new texts go to, which is always allowed.
        let bookmark: Data?
        var entries: [LibraryFileEntry] = []
        var notice: String?
        var id: String { path }
        var title: String { URL(filePath: path).lastPathComponent }
    }
    struct Text: Identifiable {
        let id: UUID
        let url: URL
        let title: String
        let isPinned: Bool
    }

    @Published private(set) var folders: [Folder] = []
    @Published private(set) var found: [LibraryFileEntry] = []
    @Published private(set) var notice: String?
    @Published var query = "" { didSet { search() } }
    private let desk: WriterDesk
    private let access = LibraryFolders()
    private var searching: Task<Void, Never>?
    private var listing: Task<Void, Never>?

    init(desk: WriterDesk) { self.desk = desk }

    // Snapshot presentation values so SwiftUI can see a title change even when
    // NSDocument keeps the same object identity through Save As or a move.
    var openDocuments: [OpenDocument] {
        NSDocumentController.shared.documents.compactMap { document in
            guard let document = document as? WriterDocument else { return nil }
            return OpenDocument(document: document, title: document.displayName ?? "Untitled")
        }
    }

    /// Last opened first.
    var recent: [Text] {
        desk.library.texts.sorted { ($0.value.openedAt ?? 0) > ($1.value.openedAt ?? 0) }.prefix(40).compactMap { number, known in
            guard let id = UUID(uuidString: number) else { return nil }
            let url = URL(filePath: known.path)
            return Text(id: id, url: url, title: known.title ?? url.deletingPathExtension().lastPathComponent, isPinned: known.isPinned == true)
        }
    }

    func refresh() {
        listing?.cancel()
        listing = Task { [weak self] in
            guard let self else { return }
            var next = [Folder(path: desk.home.path, bookmark: nil, notice: desk.missingHome.map { "“\($0)” can’t be reached. New texts are kept in the app until it is back." })]
            next += desk.library.folders.filter { $0.path != self.desk.home.path }.map { Folder(path: $0.path, bookmark: $0.bookmark) }
            for index in next.indices {
                do {
                    let list = try await list(next[index])
                    next[index].entries = list.entries
                    if list.limited { next[index].notice = "This folder is very large. Not everything is shown." }
                } catch { next[index].notice = "This folder can’t be reached. Locate it to use it again." }
                guard !Task.isCancelled else { return }
            }
            folders = next
        }
    }

    private func list(_ folder: Folder, query: String = "") async throws -> LibraryFolderListing {
        guard let bookmark = folder.bookmark else { return try await access.list(.selectedURL(URL(filePath: folder.path, directoryHint: .isDirectory)), query: query) }
        let list = try await access.list(.bookmark(bookmark), query: query)
        keep(list.renewedBookmark, for: folder.path)
        return list
    }

    private func search() {
        searching?.cancel(); found = []; notice = nil
        let words = query
        guard !words.isEmpty else { return }
        searching = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let folders = self?.folders else { return }
            for folder in folders {
                guard !Task.isCancelled, let self else { return }
                let list = try? await self.list(folder, query: words)
                guard !Task.isCancelled else { return }
                for entry in list?.entries ?? [] where !found.contains(where: { $0.url == entry.url }) { found.append(entry) }
                if list == nil || list?.limited == true || list?.unreadableCount ?? 0 > 0 { notice = "Not every file could be searched." }
            }
        }
    }

    /// A folder the author once allowed stays allowed while macOS renews its bookmark.
    private func keep(_ renewed: Data?, for path: String) {
        guard let renewed else { return }
        desk.changeLibrary { library in
            if let index = library.folders.firstIndex(where: { $0.path == path }) { library.folders[index].bookmark = renewed }
        }
    }

    // MARK: Folders

    func chooseFolder(replacing old: Folder? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = old.map { "Where is “\($0.title)” now?" } ?? "Show the texts of this folder in the sidebar."
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            Task {
                do {
                    let bookmark = try await ScopedSourceFiles().bookmarkForExplicitSelection(url), path = url.standardizedFileURL.path
                    self.desk.changeLibrary { library in
                        library.folders.removeAll { $0.path == path || $0.path == old?.path }
                        library.folders.append(.init(bookmark: bookmark, path: path))
                    }
                    self.refresh()
                } catch { self.notice = "That folder couldn’t be opened. Nothing in it was changed." }
            }
        }
    }

    func removeFolder(_ folder: Folder) {
        desk.changeLibrary { $0.folders.removeAll { $0.path == folder.path } }
        folders.removeAll { $0.path == folder.path }
    }

    // MARK: Texts

    func open(_ entry: LibraryFileEntry) {
        guard let folder = folders.first(where: { LibraryFolders.contains(entry.url, in: URL(filePath: $0.path)) }), let bookmark = folder.bookmark else { return open(entry.url, lease: nil) }
        guard let grant = try? NativeSourceBookmarks().open(bookmark) else { return notice = "This folder can’t be reached. Locate it to use it again." }
        keep(grant.renewed, for: folder.path)
        open(entry.url, lease: SelectedSourceLease(acquired: grant.url))
    }

    func open(_ text: Text) {
        guard let place = desk.open(.init(number: text.id, path: text.url.path, bookmark: desk.library.texts[text.id.uuidString]?.bookmark, frame: .init(x: 0, y: 0, width: 0, height: 0))) else { return offerLocate(text) }
        open(place.url, lease: place.lease) { [weak self] in self?.offerLocate(text) }
    }

    private func open(_ url: URL, lease: SelectedSourceLease?, otherwise: (() -> Void)? = nil) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
            if let lease { (document as? WriterDocument)?.retainSelectedScope(lease) }
            guard let error else { return }
            if let otherwise { otherwise() } else { NSApp.presentError(error) }
        }
    }

    func pin(_ text: Text) { desk.changeLibrary { $0.texts[text.id.uuidString]?.isPinned = !text.isPinned } }
    func remove(_ text: Text) { desk.forgetPlace(of: text.id) }

    private func offerLocate(_ text: Text) {
        let alert = NSAlert()
        alert.messageText = "“\(text.title)” isn’t where it was"
        alert.informativeText = "Show the app where the file is now, or take it off the list. That deletes nothing."
        alert.addButton(withTitle: "Locate…"); alert.addButton(withTitle: "Take off the List"); alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: locate(text)
        case .alertSecondButtonReturn: remove(text)
        default: break
        }
    }

    func locate(_ text: Text) {
        let panel = NSOpenPanel()
        panel.message = "Where is “\(text.title)” now?"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            open(url, lease: nil)
        }
    }
}

struct WriterLibrarySidebar: View {
    @ObservedObject var model: WriterLibraryModel
    @ObservedObject var nostr: NostrCenter

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.quiet).accessibilityHidden(true)
                TextField("Search documents", text: $model.query).textFieldStyle(.plain)
                    .help("Search the names and words of the texts in your folders.")
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(.quaternary.opacity(0.6), in: .capsule)
            .padding(.horizontal, 12).padding(.vertical, 8)
            List { if model.query.isEmpty { everything } else { results } }
                .listStyle(.sidebar).buttonStyle(.plain)
            HStack {
                Button { NSDocumentController.shared.newDocument(nil) } label: { Label("New", systemImage: "square.and.pencil") }
                Spacer()
                Button { NSDocumentController.shared.openDocument(nil) } label: { Image(systemName: "doc") }
                    .help("Open a Document").accessibilityLabel("Open a Document")
                Button { model.chooseFolder() } label: { Image(systemName: "folder.badge.plus") }
                    .help("Add a Folder to the Library").accessibilityLabel("Add Library Folder")
            }
            .buttonStyle(.borderless).padding(12)
        }
        .frame(minWidth: 180, idealWidth: 232).onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in model.refresh() }
    }

    @ViewBuilder private var results: some View {
        Section("Results") {
            ForEach(model.found) { entry in Button { model.open(entry) } label: { Label(entry.relativePath, systemImage: "doc.text") } }
            if let notice = model.notice { Text(notice).font(.caption).foregroundStyle(.quiet) }
        }
    }

    @ViewBuilder private var everything: some View {
        let texts = model.recent, pinned = texts.filter(\.isPinned)
        if !model.openDocuments.isEmpty {
            Section("Open") {
                ForEach(model.openDocuments) { entry in
                    Button { entry.document.showWindows() } label: { Label(entry.title, systemImage: "doc.text") }
                }
            }
        }
        if !nostr.publications.isEmpty {
            Section("Nostr") {
                Button { NSApp.sendAction(#selector(AppDelegate.showOutbox(_:)), to: nil, from: nil) } label: { Label("Outbox", systemImage: "paperplane") }
                    .badge(nostr.needsAttention)
            }
        }
        if !pinned.isEmpty { Section("Pinned") { ForEach(pinned) { row($0, symbol: "pin") } } }
        ForEach(model.folders) { folder in
            Section {
                ForEach(folder.entries) { entry in Button { model.open(entry) } label: { Label(entry.relativePath, systemImage: "doc.text") } }
                if let notice = folder.notice { Text(notice).font(.caption).foregroundStyle(.quiet) }
            } header: {
                HStack {
                    Text(folder.title)
                    Spacer()
                    if folder.bookmark != nil {
                        Menu {
                            Button("Locate…") { model.chooseFolder(replacing: folder) }
                            Button("Remove from Library") { model.removeFolder(folder) }
                        } label: { Image(systemName: "ellipsis") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Folder options")
                    }
                }
            }
        }
        Section("Recent") {
            ForEach(texts) { row($0, symbol: "doc.text") }
            if texts.isEmpty { Text("Open a document to add it here.").foregroundStyle(.quiet).font(.callout) }
        }
        if let notice = model.notice { Text(notice).font(.caption).foregroundStyle(.quiet) }
    }

    private func row(_ text: WriterLibraryModel.Text, symbol: String) -> some View {
        Button { model.open(text) } label: { Label(text.title, systemImage: symbol) }
            .contextMenu {
                Button(text.isPinned ? "Unpin" : "Pin") { model.pin(text); model.objectWillChange.send() }
                Button("Locate…") { model.locate(text) }
                Button("Take off the List") { model.remove(text); model.objectWillChange.send() }
            }
    }
}

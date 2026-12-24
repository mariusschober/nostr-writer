import AppKit
import UniformTypeIdentifiers
import WriterFoundation
import WriterStorage
import WriterExport

@MainActor
final class DocumentAssets {
    struct PreparedSave {
        let records: [ManagedAsset]
        let folderBookmark: Data?
    }
    private weak var document: WriterDocument?
    private let files = ManagedAssets()
    private let bookmarks: any SourceBookmarkProviding
    /// The pictures and the folder they lie in belong to what the app remembers about the text.
    private(set) var records: [ManagedAsset] {
        get { document?.note.pictures.flatMap { try? JSONDecoder().decode([ManagedAsset].self, from: $0) } ?? [] }
        set { document?.note.pictures = newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue) }
    }
    private(set) var folderBookmark: Data? {
        get { document?.note.pictureFolder }
        set { document?.note.pictureFolder = newValue }
    }
    init(document: WriterDocument, bookmarks: any SourceBookmarkProviding = NativeSourceBookmarks()) {
        self.document = document; self.bookmarks = bookmarks
    }

    func apply(_ prepared: PreparedSave) { records = prepared.records; folderBookmark = prepared.folderBookmark }

    func chooseImage() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.png, .jpeg, .heic, .heif, .gif, .webP, .tiff]; panel.title = "Insert Picture"; panel.prompt = "Insert"
        panel.begin { [weak self] response in
            guard response == .OK, let self else { return }
            insert(panel.urls.map(Hands.Picture.file))
        }
    }

    /// Puts pictures at the caret, or at the place where they were dropped.
    func insert(_ pictures: [Hands.Picture], at place: Int? = nil) {
        Task {
            var place = place
            for picture in pictures {
                do {
                    switch picture {
                    case .file(let url): try await insertImage(url, at: place)
                    case .data(let data): try await insertImage(data, at: place)
                    }
                    place = nil
                } catch is CancellationError { return }
                catch let error as CocoaError where error.code == .userCancelled { return }
                catch SourceFileError.sourceTooLarge {
                    document?.notice = PageNotice(text: "That picture is too large. One may have 20 MB and 50 million points, all of a text together 100 MB.")
                } catch {
                    document?.notice = PageNotice(text: "The picture couldn’t be inserted. Your text is unchanged.")
                }
            }
        }
    }

    func insertImage(_ selected: URL, at place: Int? = nil, grantedFolder: URL? = nil) async throws {
        try await insertImage(at: place, grantedFolder: grantedFolder) { [files, bookmarks] name, folder, existing in
            // A separate start owns this operation; existing document scope survives.
            let isOpen = bookmarks.start(selected)
            defer { if isOpen { bookmarks.stop(selected) } }
            return try await files.importImage(selected, documentName: name, into: folder, existing: existing)
        }
    }

    func insertImage(_ data: Data, at place: Int? = nil, grantedFolder: URL? = nil) async throws {
        try await insertImage(at: place, grantedFolder: grantedFolder) { [files] name, folder, existing in
            try await files.importImage(data, named: nil, documentName: name, into: folder, existing: existing)
        }
    }

    private func insertImage(at place: Int?, grantedFolder: URL?, _ take: @MainActor (String, URL, [ManagedAsset]) async throws -> ManagedAsset) async throws {
        // The picture lies beside the text, so the text needs its place first.
        guard let document, await document.saveNow(evenEmpty: true), let sourceURL = document.fileURL,
              !document.isSavingSource, !document.isLifecycleTransitionActive, let source = document.session?.snapshot,
              let controller = document.pageController else { throw SourceAccessError.unavailable }
        let selection = place.map { NSRange(location: min($0, controller.text.length), length: 0) } ?? controller.editor.selectedRange()
        let folder = try await folderGrant(for: sourceURL.deletingLastPathComponent(), explicit: grantedFolder)
        defer { if folder.started { bookmarks.stop(folder.url) } }
        guard document.session?.snapshot == source, document.fileURL == sourceURL, !document.isSavingSource, !document.isLifecycleTransitionActive else { throw CocoaError(.userCancelled) }
        document.setLifecycleBusy(true)
        defer { document.setLifecycleBusy(false) }
        let asset = try await take(sourceURL.lastPathComponent, folder.url, records)
        let bookmark = try await keep(folder.url)
        records.append(asset); folderBookmark = bookmark
        document.keepNote()
        document.setLifecycleBusy(false)
        // Whoever wrote on meanwhile gets the picture where the caret is now.
        guard let now = document.session?.snapshot, document.fileURL == sourceURL, !document.isComposing else { throw CocoaError(.userCancelled) }
        let target = now == source ? selection : controller.editor.selectedRange()
        try document.insertManagedImageLink("![](\(asset.markdownPath))", at: target, expecting: now)
        // The caret waits where the description goes.
        controller.editor.setSelectedRange(NSRange(location: target.location + 2, length: 0))
    }

    /// Puts a picture beside the text without writing it into the text.
    func keepBeside(_ picture: Hands.Picture) async throws -> String {
        guard let document, await document.saveNow(evenEmpty: true), let sourceURL = document.fileURL, !document.isLifecycleTransitionActive else { throw SourceAccessError.unavailable }
        let folder = try await folderGrant(for: sourceURL.deletingLastPathComponent(), explicit: nil)
        defer { if folder.started { bookmarks.stop(folder.url) } }
        let name = sourceURL.lastPathComponent, asset: ManagedAsset
        switch picture {
        case .file(let url):
            let isOpen = bookmarks.start(url)
            defer { if isOpen { bookmarks.stop(url) } }
            asset = try await files.importImage(url, documentName: name, into: folder.url, existing: records)
        case .data(let data): asset = try await files.importImage(data, named: nil, documentName: name, into: folder.url, existing: records)
        }
        let bookmark = try await keep(folder.url)
        records.append(asset); folderBookmark = bookmark
        document.keepNote()
        return asset.relativePath
    }

    func prepareDestination(_ url: URL, source: SourceSnapshot, additionalSources: [SourceSnapshot] = [], grantedFolder: URL? = nil) async throws -> PreparedSave {
        guard !records.isEmpty else { return PreparedSave(records: [], folderBookmark: nil) }
        let referenced = try await Task.detached {
            try ([source] + additionalSources).reduce(into: Set<String>()) { result, snapshot in
                result.formUnion(try MarkdownAssetReferences.relativeImagePaths(in: snapshot))
            }
        }.value
        let selected = records.filter { referenced.contains($0.relativePath) }
        guard !selected.isEmpty else { return PreparedSave(records: [], folderBookmark: nil) }
        let grant = try folderOfPictures()
        let original = grant.url
        defer { if grant.started { bookmarks.stop(original) } }
        let target = url.deletingLastPathComponent()
        if original.standardizedFileURL.resolvingSymlinksInPath().path == target.standardizedFileURL.resolvingSymlinksInPath().path {
            try await files.verify(selected, in: original)
            return PreparedSave(records: selected, folderBookmark: self.folderBookmark)
        }
        let folder = try await folderGrant(for: target, explicit: grantedFolder)
        defer { if folder.started { bookmarks.stop(folder.url) } }
        try await files.copy(selected, from: original, to: folder.url)
        return PreparedSave(records: selected, folderBookmark: try await keep(folder.url))
    }

    struct ExportImages: Sendable {
        var images: [String: Data] = [:]
        var missing = 0
        /// Some images could be read if the author allowed the folder.
        var needsFolder = false
    }

    /// Reads the images the text refers to, and only inside the folder that the
    /// author has already allowed. Never asks for anything.
    func exportImages(for source: SourceSnapshot) async -> ExportImages {
        await read(await Task.detached { (try? MarkdownAssetReferences.relativeImagePaths(in: source)) ?? [] }.value)
    }

    func read(_ paths: Set<String>) async -> ExportImages {
        var result = ExportImages()
        guard !paths.isEmpty else { return result }
        guard let fileURL = document?.fileURL else { result.missing = paths.count; return result }
        guard let grant = try? folderOfPictures() else {
            result.missing = paths.count; result.needsFolder = true; return result
        }
        let folder = grant.url
        defer { if grant.started { bookmarks.stop(folder) } }
        let root = folder.standardizedFileURL.resolvingSymlinksInPath()
        guard root.path == fileURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path else {
            result.missing = paths.count; result.needsFolder = true; return result
        }
        let reader = CoordinatedSourceFiles()
        var total = 0
        for path in paths.sorted() {
            let url = path.split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1)) }.standardizedFileURL.resolvingSymlinksInPath()
            guard !Task.isCancelled, LibraryFolders.contains(url, in: root),
                  let bytes = try? await reader.readBinaryInput(url, maximumBytes: 20 * 1024 * 1024), total + bytes.count <= 100 * 1024 * 1024 else { result.missing += 1; continue }
            total += bytes.count; result.images[path] = bytes
        }
        return result
    }

    /// Asks for the document's folder so that its images can be read.
    func allowImages(for source: SourceSnapshot) async throws {
        guard let document, let sourceURL = document.fileURL else { throw SourceAccessError.unavailable }
        let folder = try await folderGrant(for: sourceURL.deletingLastPathComponent(), explicit: nil)
        defer { if folder.started { bookmarks.stop(folder.url) } }
        folderBookmark = try await keep(folder.url)
        document.keepNote()
    }

    /// A folder the app may always use needs no bookmark.
    private func keep(_ folder: URL) async throws -> Data? {
        if document?.desk.holds(folder) == true { return nil }
        return try await ScopedSourceFiles(bookmarks: bookmarks).bookmarkForExplicitSelection(folder)
    }

    /// The folder this text's pictures lie in, which is the folder of the text.
    private func folderOfPictures() throws -> Grant {
        if let folder = document?.folderOfText, document?.desk.holds(folder) == true {
            return Grant(url: folder, started: false)
        }
        guard let folderBookmark else { throw SourceAccessError.invalidBookmark }
        return Grant(url: try openFolder(folderBookmark), started: true)
    }

    /// Starts access to the images' folder; the caller stops it. A bookmark that
    /// had aged is replaced, here and in the library.
    private func openFolder(_ bookmark: Data) throws -> URL {
        let grant = try bookmarks.open(bookmark)
        if let renewed = grant.renewed {
            folderBookmark = renewed
            document?.keepNote()
        }
        return grant.url
    }

    // A simple operation-owned grant. Do not use SelectedSourceLease here:
    // this method balances access explicitly before returning from its caller.
    private struct Grant { let url: URL; let started: Bool }
    private func folderGrant(for expected: URL, explicit: URL?) async throws -> Grant {
        let canonical = expected.standardizedFileURL.resolvingSymlinksInPath().path
        if explicit == nil, document?.desk.holds(expected) == true { return Grant(url: expected, started: false) }
        if explicit == nil, let folderBookmark,
           let url = try? openFolder(folderBookmark) {
            if url.standardizedFileURL.resolvingSymlinksInPath().path == canonical { return Grant(url: url, started: true) }
            bookmarks.stop(url)
        }
        let selected: URL
        if let explicit { selected = explicit }
        else {
            let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
            panel.directoryURL = expected; panel.title = "Allow Access to Document Folder"
            panel.message = "Select this document’s folder so Nostr Writer can store its managed images beside it."
            selected = try await withCheckedThrowingContinuation { continuation in
                panel.begin { response in
                    if response == .OK, let url = panel.url { continuation.resume(returning: url) }
                    else { continuation.resume(throwing: CocoaError(.userCancelled)) }
                }
            }
        }
        guard selected.standardizedFileURL.resolvingSymlinksInPath().path == canonical else { throw SourceAccessError.permissionDenied }
        let started = bookmarks.start(selected)
        return Grant(url: selected, started: started)
    }
}

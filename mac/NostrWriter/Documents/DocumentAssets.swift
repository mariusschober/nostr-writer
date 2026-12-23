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
    private(set) var records: [ManagedAsset] = []
    private(set) var folderBookmark: Data?
    init(document: WriterDocument, bookmarks: any SourceBookmarkProviding = NativeSourceBookmarks()) {
        self.document = document; self.bookmarks = bookmarks
    }

    func restore(_ record: DocumentCatalogRecord) {
        guard records.isEmpty else { return }
        records = record.managedAssets ?? []; folderBookmark = record.assetFolderBookmark
    }
    func inherit(from parent: DocumentAssets) { records = parent.records; folderBookmark = parent.folderBookmark }
    func apply(_ prepared: PreparedSave) { records = prepared.records; folderBookmark = prepared.folderBookmark }

    func chooseImage() {
        guard let document, document.fileURL != nil, !document.isSavingSource, !document.isLifecycleTransitionActive else {
            showError("Save the document before inserting an image, so the image can be stored beside it."); return
        }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg]; panel.title = "Insert Image"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            Task {
                do { try await self.insertImage(url) }
                catch is CancellationError { }
                catch let error as CocoaError where error.code == .userCancelled { }
                catch { self.showError("The image could not be safely inserted. Your source text is unchanged. Check folder access, local recovery and image limits (20 MiB per image, 100 MiB total, 50 megapixels).") }
            }
        }
    }

    func insertImage(_ selected: URL, grantedFolder: URL? = nil) async throws {
        guard let document, let sourceURL = document.fileURL, let library = document.recoveryLibrary,
              !document.isSavingSource, !document.isLifecycleTransitionActive else { throw SourceAccessError.unavailable }
        await document.awaitRecoveryAttachment()
        try await document.flushRecovery(at: .save)
        guard !document.isSavingSource, !document.isLifecycleTransitionActive, document.recovery != nil, let source = document.session?.snapshot,
              let controller = document.windowControllers.first as? WriterWindowController else { throw SourceAccessError.unavailable }
        let selection = controller.editor.selectedRange()
        let folder = try await folderGrant(for: sourceURL.deletingLastPathComponent(), explicit: grantedFolder)
        defer { if folder.started { bookmarks.stop(folder.url) } }
        // A separate start owns this operation; the transient value below does
        // not retain a second lease after stop. Existing document scope survives.
        let imageAccess = bookmarks.start(selected)
        defer { if imageAccess { bookmarks.stop(selected) } }
        guard document.session?.snapshot == source, document.fileURL == sourceURL, !document.isSavingSource, !document.isLifecycleTransitionActive else { throw CocoaError(.userCancelled) }
        document.setLifecycleBusy(true)
        defer { document.setLifecycleBusy(false) }
        let asset = try await files.importImage(selected, documentName: sourceURL.lastPathComponent, into: folder.url, existing: records)
        let bookmark = try await ScopedSourceFiles(bookmarks: bookmarks).bookmarkForExplicitSelection(folder.url)
        try await library.recordAssets(source.documentID, assets: records + [asset], folderBookmark: bookmark)
        records.append(asset); folderBookmark = bookmark
        // The native text operation owns selection and undo; its explicit origin
        // is formatting/imported material, never a reconstructed key event.
        document.setLifecycleBusy(false)
        try document.insertManagedImageLink("![Image](\(asset.markdownPath))", at: selection, expecting: source)
    }

    func prepareDestination(_ url: URL, source: SourceSnapshot, additionalSources: [SourceSnapshot] = [], grantedFolder: URL? = nil) async throws -> PreparedSave {
        guard !records.isEmpty else { return PreparedSave(records: [], folderBookmark: nil) }
        guard let folderBookmark else { throw SourceAccessError.invalidBookmark }
        let referenced = try await Task.detached {
            try ([source] + additionalSources).reduce(into: Set<String>()) { result, snapshot in
                result.formUnion(try MarkdownAssetReferences.relativeImagePaths(in: snapshot))
            }
        }.value
        let selected = records.filter { referenced.contains($0.relativePath) }
        guard !selected.isEmpty else { return PreparedSave(records: [], folderBookmark: nil) }
        let original = try openFolder(folderBookmark)
        defer { bookmarks.stop(original) }
        let target = url.deletingLastPathComponent()
        if original.standardizedFileURL.resolvingSymlinksInPath().path == target.standardizedFileURL.resolvingSymlinksInPath().path {
            try await files.verify(selected, in: original)
            return PreparedSave(records: selected, folderBookmark: self.folderBookmark)
        }
        if grantedFolder == nil {
            let alert = NSAlert(); alert.messageText = "Copy linked images with this document?"
            alert.informativeText = "Copy the \(selected.count) managed images into the destination folder. Relative links and source text stay unchanged. The original images remain available to the original document."
            alert.addButton(withTitle: "Copy Images"); alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { throw CocoaError(.userCancelled) }
        }
        let folder = try await folderGrant(for: target, explicit: grantedFolder)
        defer { if folder.started { bookmarks.stop(folder.url) } }
        try await files.copy(selected, from: original, to: folder.url)
        return PreparedSave(records: selected, folderBookmark: try await ScopedSourceFiles(bookmarks: bookmarks).bookmarkForExplicitSelection(folder.url))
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
        var result = ExportImages()
        let paths = await Task.detached { (try? MarkdownAssetReferences.relativeImagePaths(in: source)) ?? [] }.value
        guard !paths.isEmpty else { return result }
        guard let fileURL = document?.fileURL else { result.missing = paths.count; return result }
        guard let folderBookmark, let folder = try? openFolder(folderBookmark) else {
            result.missing = paths.count; result.needsFolder = true; return result
        }
        defer { bookmarks.stop(folder) }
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
        guard let document, let sourceURL = document.fileURL, let library = document.recoveryLibrary else { throw SourceAccessError.unavailable }
        await document.awaitRecoveryAttachment()
        let folder = try await folderGrant(for: sourceURL.deletingLastPathComponent(), explicit: nil)
        defer { if folder.started { bookmarks.stop(folder.url) } }
        let bookmark = try await ScopedSourceFiles(bookmarks: bookmarks).bookmarkForExplicitSelection(folder.url)
        try await library.recordAssets(source.documentID, assets: records, folderBookmark: bookmark)
        folderBookmark = bookmark
    }

    /// Starts access to the images' folder; the caller stops it. A bookmark that
    /// had aged is replaced, here and in the library.
    private func openFolder(_ bookmark: Data) throws -> URL {
        let grant = try bookmarks.open(bookmark)
        if let renewed = grant.renewed {
            folderBookmark = renewed
            if let library = document?.recoveryLibrary, let id = document?.session?.snapshot.documentID, !records.isEmpty {
                Task { [records] in try? await library.recordAssets(id, assets: records, folderBookmark: renewed) }
            }
        }
        return grant.url
    }

    // A simple operation-owned grant. Do not use SelectedSourceLease here:
    // this method balances access explicitly before returning from its caller.
    private struct Grant { let url: URL; let started: Bool }
    private func folderGrant(for expected: URL, explicit: URL?) async throws -> Grant {
        let canonical = expected.standardizedFileURL.resolvingSymlinksInPath().path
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
            panel.message = "Select this document's folder so Nostr Writer can store its managed images beside it."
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

    private func showError(_ message: String) {
        let alert = NSAlert(); alert.messageText = "Image unavailable"; alert.informativeText = message
        alert.addButton(withTitle: "Back to Writing"); alert.runModal()
    }
}

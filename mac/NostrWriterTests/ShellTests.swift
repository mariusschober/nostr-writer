import XCTest
import AppKit
import WriterExport
import WriterFoundation
import WriterStorage

@MainActor
final class ShellTests: XCTestCase {
    func testConsentIsOffUntilExplicitChoice() throws {
        let name = "com.mariusschober.nostrwriter.tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let consent = RecordingConsent(defaults: defaults)
        XCTAssertEqual(consent.choice, .off)
        consent.choose(.requested)
        XCTAssertEqual(RecordingConsent(defaults: defaults).choice, .requested)
        consent.choose(.off)
        XCTAssertEqual(consent.choice, .off)
    }

    func testDocumentRoundTripsExactSourceBytes() throws {
        let document = WriterDocument()
        let bytes = Data([0xef, 0xbb, 0xbf]) + Data("# Cafe\u{301}\r\n\r\n  \n".utf8)
        try document.read(from: bytes, ofType: "net.daringfireball.markdown")
        XCTAssertEqual(try document.data(ofType: "net.daringfireball.markdown"), bytes)
        _ = NSApplication.shared
        document.makeWindowControllers()
        let controller = try XCTUnwrap(document.windowControllers.first as? WriterWindowController)
        XCTAssertEqual(Data(controller.editor.string.utf8), bytes)
        try document.write(controller.editor.string + "x")
        XCTAssertEqual(document.sourceBytes, bytes + Data("x".utf8))
        XCTAssertThrowsError(try document.read(from: Data([0xff]), ofType: "public.plain-text"))
        XCTAssertEqual(try document.data(ofType: "net.daringfireball.markdown"), bytes + Data("x".utf8))
    }

    func testScratchEditorUsesTextKitTwoAndNoAutomaticWordingChanges() {
        _ = NSApplication.shared
        let controller = WriterWindowController(writerDocument: WriterDocument())
        XCTAssertNotNil(controller.editor.textLayoutManager)
        XCTAssertFalse(controller.editor.isAutomaticTextReplacementEnabled)
        XCTAssertFalse(controller.editor.isAutomaticTextCompletionEnabled)
        let window = controller.window!
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 760, height: 520)), display: false)
        window.contentView!.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.frame.size, NSSize(width: 760, height: 520))
        XCTAssertGreaterThan(controller.editor.enclosingScrollView!.contentSize.width, 400)
    }

    func testTheWordCountFollowsTyping() async throws {
        setenv("NW_TEST_DEFAULTS", "com.mariusschober.nostrwriter.tests.\(UUID())", 1)
        defer { unsetenv("NW_TEST_DEFAULTS") }
        _ = NSApplication.shared
        let document = WriterDocument()
        document.consent.choose(.off)
        document.makeWindowControllers()
        defer { document.close() }
        let controller = try XCTUnwrap(document.windowControllers.first as? WriterWindowController)
        controller.go(to: .revise)
        let editor = controller.editor
        editor.insertText("Five words on a page", replacementRange: NSRange(location: 0, length: 0))
        func labels(in view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { labels(in: $0) }
        }
        let root = try XCTUnwrap(controller.window?.contentView)
        for _ in 0..<40 where !labels(in: root).contains(where: { $0.hasPrefix("5 words, 1 sentence") }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(labels(in: root).contains { $0.hasPrefix("5 words") }, "\(labels(in: root))")
    }

    func testWindowOpensInTheMiddleOfTheScreen() throws {
        _ = NSApplication.shared
        let window = try XCTUnwrap(WriterWindowController(writerDocument: WriterDocument()).window)
        let room = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first).visibleFrame
        XCTAssertTrue(room.insetBy(dx: -1, dy: -1).contains(window.frame), "\(window.frame) in \(room)")
        XCTAssertEqual(window.frame.midX, room.midX, accuracy: 2)
    }

    func testHeadingsOfAWindowsFileAreFound() throws {
        let text = "# One\r\n\r\nWords\r\n\r\nTwo\r\n---\r\n\r\n```\r\n# not a heading\r\n```\r\n### Drei \u{E4}\r\n"
        let source = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data(text.utf8))
        let items = EditorOutline.items(in: source)
        XCTAssertEqual(items.map(\.title), ["One", "Two", "Drei \u{E4}"])
        XCTAssertEqual(items.map(\.level), [1, 2, 3])
        for item in items {
            XCTAssertEqual(String(decoding: source.utf8[item.byteRange.lowerBound..<item.byteRange.upperBound], as: UTF8.self), item.title)
        }
    }

    /// A file from Windows often starts with a mark nobody sees. Typing keeps it.
    func testTypingKeepsTheInvisibleMarkAtTheStart() throws {
        let start = "\u{FEFF}Erste Zeile\r\nZweite \u{1F44D}\r\n"
        let document = WriterDocument()
        document.consent.choose(.off)
        try document.read(from: Data(start.utf8), ofType: "net.daringfireball.markdown")
        document.makeWindowControllers()
        defer { document.close() }
        let editor = try XCTUnwrap((document.windowControllers.first as? WriterWindowController)?.editor)
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        editor.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(document.sourceBytes, Data((start + "!").utf8))
        XCTAssertEqual(document.sessionSnapshot?.revision, Revision(1))
    }

    func testSessionRejectsStaleAsyncCompletion() throws {
        let old = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data("Old".utf8))
        let session = DocumentSession(snapshot: old)
        try session.apply(EditCommand(id: UUID(), expectedRevision: old.revision,
                                      range: try ByteRange(lowerBound: 0, upperBound: 3),
                                      replacement: Data("New".utf8), origin: .unknown, undoGroup: UUID()))
        XCTAssertFalse(session.acceptsCompletion(for: old))
        XCTAssertTrue(session.acceptsCompletion(for: session.snapshot))
        XCTAssertEqual(session.snapshot.utf8, Data("New".utf8))
    }
    func testNativeUndoSynchronizesExactDocumentSource() throws {
        _ = NSApplication.shared
        let document = WriterDocument(), original = Data("Cafe\u{301} 😀\r\n".utf8)
        try document.read(from: original, ofType: "net.daringfireball.markdown")
        document.makeWindowControllers()
        let editor = try XCTUnwrap((document.windowControllers.first as? WriterWindowController)?.editor)
        let undo = try XCTUnwrap(editor.undoManager)
        let source = try XCTUnwrap(document.session?.snapshot)
        undo.beginUndoGrouping()
        try document.insertManagedImageLink("![image](owned.assets/a.png)", at: NSRange(location: editor.string.utf16.count, length: 0), expecting: source)
        undo.endUndoGrouping()
        let inserted = document.sourceBytes
        undo.undo()
        XCTAssertEqual(Data(editor.string.utf8), original); XCTAssertEqual(document.sourceBytes, original)
        undo.redo()
        XCTAssertEqual(Data(editor.string.utf8), inserted); XCTAssertEqual(document.sourceBytes, inserted)
        document.close()
    }

    func testAPictureIsUndoneRememberedAndTakenAlong() async throws {
        _ = NSApplication.shared
        let desk = WriterDesk.forTests(), root = desk.folder.appending(path: "Elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: desk.folder) }
        let original = "Cafe\u{301} 😀\r\n", document = try WriterDocument.forTests(original, desk: desk)
        document.assets = DocumentAssets(document: document, bookmarks: SyntheticAssetBookmarks())
        let first = root.appending(path: "Original.md")
        try await document.save(to: first, ofType: WriterDocument.markdown, for: .saveAsOperation)
        let picture = try TestPicture.png(), selected = root.appending(path: "input.png")
        try picture.write(to: selected)
        let editor = document.page.editor
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        let undo = try XCTUnwrap(editor.undoManager)
        undo.beginUndoGrouping()
        try await document.assets.insertImage(selected, grantedFolder: root)
        undo.endUndoGrouping()
        let asset = try XCTUnwrap(document.assets.records.first)
        let withImage = Data((original + "![](\(asset.markdownPath))").utf8)
        XCTAssertEqual(document.sourceBytes, withImage)
        XCTAssertEqual(asset.relativePath, "Pictures/input.png")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: original.utf16.count + 2, length: 0))
        XCTAssertEqual(document.session?.lastMutation?.command.origin, .formatting)
        undo.undo(); XCTAssertEqual(document.sourceBytes, Data(original.utf8))
        undo.redo(); XCTAssertEqual(document.sourceBytes, withImage)
        let id = try XCTUnwrap(document.sessionSnapshot?.documentID)

        // Save As makes a second text. Both know the picture.
        let second = root.appending(path: "Copy.md")
        try await document.save(to: second, ofType: WriterDocument.markdown, for: .saveAsOperation)
        let copyID = try XCTUnwrap(document.sessionSnapshot?.documentID)
        XCTAssertNotEqual(copyID, id); XCTAssertEqual(document.derivedFrom?.documentID, id)
        XCTAssertEqual(try Data(contentsOf: second), withImage)
        document.keepNote()
        let note = desk.note(copyID.rawValue)
        XCTAssertEqual(try JSONDecoder().decode([ManagedAsset].self, from: XCTUnwrap(note.pictures)), [asset])
        XCTAssertNotNil(note.pictureFolder)

        // A move takes the pictures along and leaves the others where they were.
        let destination = root.appending(path: "destination", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let moved = destination.appending(path: "Moved.md")
        try await document.moveFile(to: moved, grantedAssetFolder: destination)
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        XCTAssertEqual(try Data(contentsOf: moved), withImage)
        XCTAssertEqual(try Data(contentsOf: destination.appending(path: asset.relativePath)), picture)
        XCTAssertEqual(try Data(contentsOf: root.appending(path: asset.relativePath)), picture)
        let neighbor = destination.appending(path: "occupied.md")
        try Data("unrelated".utf8).write(to: neighbor)
        do { try await document.moveFile(to: neighbor); XCTFail("Move must refuse an occupied target") } catch { XCTAssertEqual(error as? SourceFileError, .alreadyExists) }
        XCTAssertEqual(try Data(contentsOf: neighbor), Data("unrelated".utf8))
        XCTAssertEqual(document.fileURL?.standardizedFileURL, moved.standardizedFileURL)
        document.close()

        let markdown = "![owned](\(asset.markdownPath))\n```\n![code](code.assets/x.png)\n```\n[link](link.assets/x.png)\n![remote](https://example.com/x.png)\n![escape](../x.png)"
        let source = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data(markdown.utf8))
        XCTAssertEqual(try MarkdownAssetReferences.relativeImagePaths(in: source), [asset.relativePath])
    }
}

private struct SyntheticAssetBookmarks: SourceBookmarkProviding {
    func create(for url: URL) throws -> Data { Data(url.absoluteString.utf8) }
    func resolve(_ bookmark: Data) throws -> ResolvedSourceBookmark {
        guard let url = URL(string: String(decoding: bookmark, as: UTF8.self)) else { throw SourceAccessError.invalidBookmark }
        return ResolvedSourceBookmark(url: url, isStale: false)
    }
    func start(_ url: URL) -> Bool { true }
    func stop(_ url: URL) {}
}

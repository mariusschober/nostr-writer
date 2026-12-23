import AppKit
import XCTest

/// Pictures of the page without a window on the screen. Run with
/// `TEST_RUNNER_WRITER_PICTURES=<folder>` in front of `xcodebuild`; the texts to
/// show are the Markdown files in that folder, the pictures land beside them.
@MainActor
enum PagePictures {
    static var folder: URL? {
        ProcessInfo.processInfo.environment["WRITER_PICTURES"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// Lays a window out at the size of the design's boards and draws it into a PNG.
    static func take(_ window: NSWindow, as name: String) throws {
        guard let folder else { throw XCTSkip("Pictures are made on request.") }
        let view = try XCTUnwrap(window.contentView)
        settle(window)
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: folder.appending(path: "\(name).png"))
    }

    static func settle(_ window: NSWindow, size: NSSize? = nil) {
        if let size { window.setContentSize(size) }
        for _ in 0..<2 {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        }
    }
}

@MainActor
final class PagePictureTests: XCTestCase {
    private let suite = "com.mariusschober.nostrwriter.tests.pictures"

    override func setUp() {
        super.setUp()
        PrivateClipboard.use()
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
        super.tearDown()
    }

    func testPicturesOfThePage() throws {
        guard let folder = PagePictures.folder else { throw XCTSkip("Pictures are made on request.") }
        _ = NSApplication.shared
        PageAppTests.registerFaces()
        for paper in [PaperChoice.day, .lamp, .night] {
        WritePreferences.shared.paper = paper
        WritePreferences.shared.light = paper == .night ? .sentence : .off
        for text in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where text.pathExtension == "md" {
            let document = WriterDocument()
            document.consent.choose(.off)
            try document.read(from: Data(contentsOf: text), ofType: "net.daringfireball.markdown")
            document.makeWindowControllers()
            defer { document.close() }
            let page = document.page, window = try XCTUnwrap(page.window), length = page.editor.textStorage?.length ?? 0
            window.makeFirstResponder(page.editor)
            page.look.alwaysShowsCaret = true
            PagePictures.settle(window, size: NSSize(width: 1240, height: 800))
            // As if the last words were being written.
            page.editor.setSelectedRange(NSRange(location: length, length: 0))
            page.editor.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0))
            page.editor.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
            // Nothing ticks in a window that is not on the screen.
            page.look.step(at: page.look.clock() + 1)
            page.editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
            try PagePictures.take(window, as: "\(text.deletingPathExtension().lastPathComponent)-\(paper.rawValue)")
        }
        }
    }
}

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
    static func take(_ window: NSWindow, as name: String, size: NSSize = NSSize(width: 1240, height: 800)) throws {
        guard let folder else { throw XCTSkip("Pictures are made on request.") }
        window.setContentSize(size)
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: folder.appending(path: "\(name).png"))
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
            // As if the last words were being written.
            page.editor.setSelectedRange(NSRange(location: length, length: 0))
            page.editor.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0))
            page.editor.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0))
            try PagePictures.take(window, as: "\(text.deletingPathExtension().lastPathComponent)-\(paper.rawValue)")
        }
        }
    }
}

import AppKit
import WriterFoundation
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
        // The window's own paper lies below everything and isn't part of the view.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        window.effectiveAppearance.performAsCurrentDrawingAppearance { window.backgroundColor.setFill(); view.bounds.fill() }
        NSGraphicsContext.restoreGraphicsState()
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

    /// The whole window, with each of the things in its margins.
    func testPicturesOfTheWindow() throws {
        guard PagePictures.folder != nil else { throw XCTSkip("Pictures are made on request.") }
        _ = NSApplication.shared
        PageAppTests.registerFaces()
        let desk = WriterDesk.forTests()
        let words = """
            # The short pencil

            It had been sharpened so often that only the last third was left. Nobody threw it away, because it still wrote.

            Three things a pencil needs:

            - a point that is sharp enough
            - paper that holds still
              - a table, or a knee
            - someone who begins

            > A line you can rub out is easier to begin than one that stays.
            >
            > So begin.

            On the desk lay a knife, and beside it some shavings.\u{20}
            """
        for (name, text) in [("Paper that holds still", "# Paper that holds still\n\nIt lay flat."), ("A knife for one purpose", "A knife for one purpose.\n"), ("Shavings", "Shavings on the desk.\n")] {
            try WriterDocument.make(Data(text.utf8), name: name, desk: desk).close()
        }
        for paper in [PaperChoice.day, .night] {
            WritePreferences.shared.paper = paper
            for size in [NSSize(width: 1240, height: 800), NSSize(width: 760, height: 520)] {
                let document = try WriterDocument.make(Data(words.utf8), name: "The short pencil \(paper.rawValue) \(Int(size.width))", desk: desk)
                document.makeWindowControllers()
                let controller = document.page, window = try XCTUnwrap(controller.window), end = words.utf16.count
                window.makeFirstResponder(controller.editor)
                controller.look.alwaysShowsCaret = true
                PagePictures.settle(window, size: size)
                func take(_ name: String) throws {
                    PagePictures.settle(window)
                    controller.look.step(at: controller.look.clock() + 1)
                    controller.editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
                    try PagePictures.take(window, as: "window-\(name)-\(paper.rawValue)-\(Int(size.width))")
                }
                controller.editor.setSelectedRange(NSRange(location: end, length: 0))
                document.nextLine = NextLine("Next: who left the knife there", at: end)
                controller.nextLine.use(document.nextLine)
                controller.editor.put(end, at: size.height * 0.6)
                try take("tomorrow")
                controller.editor.put(0, at: 90)
                try take("list")
                controller.toggleDrawer(nil); try take("drawer"); _ = controller.editor.onEscape?()
                controller.togglePageSettings(nil); try take("settings"); _ = controller.editor.onEscape?()
                controller.openAnything(nil); try take("open"); _ = controller.editor.onEscape?()
                document.close()
            }
        }
    }
}

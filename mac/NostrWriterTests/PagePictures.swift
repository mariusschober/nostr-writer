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

// The rehearsal relays are not part of the released app.
#if DEBUG
import PDFKit
import SwiftUI
import WriterExport
import WriterNostr
import WriterStorage

/// Every view of the app in the three papers, with texts, a key and relays that exist only here.
@MainActor
final class GalleryTests: XCTestCase {
    private final class StillMac: FocusSystem {
        private(set) var isProtecting = false
        func protect(_ window: NSWindow) throws { isProtecting = true }
        func release() { isProtecting = false }
        func putBack() {}
        func displaysChanged() {}
    }

    private static let words = """
        # The short pencil

        It had been sharpened so often that only the last third was left. Nobody threw it away, because it still wrote. I basically kept it for the morning, and after that I went on and on with it, because the light came in from the side and nobody called, and when I looked up it was noon and the page was full of words that I would keep, or at least most of them, I thought.

        ## What a pencil needs

        - a point that is *sharp* enough
        - paper that holds still
          - a table, or a knee
        - someone who **begins**

        > A line you can rub out is easier to begin than one that stays.

        On the desk lay a knife, and beside it some shavings. See [the workshop](https://example.com/workshop) and `sharpen()`.
        """

    private let suite = "com.mariusschober.nostrwriter.tests.gallery.\(getpid())"
    private let usual = NSSize(width: 1240, height: 800), small = NSSize(width: 760, height: 520)
    private var before: WriterDesk!, desk: WriterDesk!, folder: URL!
    private var open: [WriterDocument] = []

    override func setUp() async throws {
        guard PagePictures.folder != nil else { throw XCTSkip("Pictures are made on request.") }
        PrivateClipboard.use(); TestDocuments.use()
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)?.set("off", forKey: "recordingChoice")
        _ = NSApplication.shared
        PageAppTests.registerFaces()
        folder = .temporaryDirectory.appending(path: "gallery-\(UUID())", directoryHint: .isDirectory)
        before = WriterDesk.current; desk = .forTests(folder.appending(path: "desk"))
        WriterDesk.current = desk
    }

    override func tearDown() async throws {
        guard desk != nil else { return }
        for document in open { document.close() }
        open = []
        await desk.secondCopy.finish(); await desk.settle(); await desk.closeKeeper(); await desk.versions.close()
        WriterDesk.current = before
        try? FileManager.default.removeItem(at: folder)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
    }

    // MARK: Tools

    /// Paper, size of the window, size of the text, and what the pictures are called after.
    private var looks: [(paper: PaperChoice, size: NSSize, text: Double, name: String)] {
        [(.day, usual, 20, "day"), (.lamp, usual, 20, "lamp"), (.night, usual, 20, "night"), (.day, small, 20, "day-small"), (.day, usual, 28, "day-28"), (.night, small, 28, "night-small-28")]
    }
    private func wear(_ look: (paper: PaperChoice, size: NSSize, text: Double, name: String)) {
        WritePreferences.shared.paper = look.paper; WritePreferences.shared.size = look.text
    }

    private func page(_ text: String, _ name: String, nostr: NostrCenter? = nil, focus: FocusCenter? = nil, size: NSSize) throws -> (WriterDocument, WriterWindowController, NSWindow) {
        let document = try WriterDocument.make(Data(text.utf8), name: name, desk: desk)
        document.nostr = nostr; document.focus = focus
        if document.windowControllers.isEmpty { document.makeWindowControllers() }
        open.append(document)
        let controller = document.page, window = try XCTUnwrap(controller.window)
        window.makeFirstResponder(controller.editor)
        controller.look.alwaysShowsCaret = true
        PagePictures.settle(window, size: size)
        return (document, controller, window)
    }

    private func take(_ controller: WriterWindowController, _ name: String, wait: Double = 0.2) async throws {
        try await Task.sleep(for: .seconds(wait))
        let window = try XCTUnwrap(controller.window)
        PagePictures.settle(window)
        controller.look.step(at: controller.look.clock() + 1)
        controller.editor.textLayoutManager?.textViewportLayoutController.layoutViewport()
        try PagePictures.take(window, as: name)
    }

    /// Layers aren't drawn by `cacheDisplay`, so this one asks the layers themselves.
    private func takeLayers(_ controller: WriterWindowController, _ name: String) throws {
        let window = try XCTUnwrap(controller.window), view = try XCTUnwrap(window.contentView), target = try XCTUnwrap(PagePictures.folder)
        PagePictures.settle(window)
        view.wantsLayer = true
        view.displayIfNeeded()
        let size = view.bounds.size
        let picture = try XCTUnwrap(CGContext(data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        picture.scaleBy(x: 2, y: 2)
        window.effectiveAppearance.performAsCurrentDrawingAppearance { picture.setFillColor(window.backgroundColor.cgColor) }
        picture.fill(CGRect(origin: .zero, size: size))
        // The layers count from the top, the picture from the bottom.
        picture.translateBy(x: 0, y: size.height); picture.scaleBy(x: 1, y: -1)
        try XCTUnwrap(view.layer).render(in: picture)
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(picture.makeImage()))
        try XCTUnwrap(image.representation(using: .png, properties: [:])).write(to: target.appending(path: "\(name).png"))
    }

    private func take(_ window: NSWindow, _ name: String, wait: Double = 0.3) async throws {
        try await Task.sleep(for: .seconds(wait))
        try PagePictures.take(window, as: name)
    }

    private func takePages(_ data: Data, _ name: String) throws {
        let pages = try XCTUnwrap(PDFDocument(data: data)), target = try XCTUnwrap(PagePictures.folder)
        for number in 0..<min(2, pages.pageCount) {
            let page = try XCTUnwrap(pages.page(at: number)), size = page.bounds(for: .mediaBox).size
            let image = page.thumbnail(of: NSSize(width: size.width * 1.5, height: size.height * 1.5), for: .mediaBox)
            let picture = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: target.appending(path: "\(name)-\(number + 1).png"))
        }
    }

    // MARK: Pictures

    func testWriteAndItsMargins() async throws {
        for look in looks.prefix(3) {
            wear(look)
            let (document, first, _) = try page("", "First", size: look.size)
            try await take(first, "first-\(look.name)")
            document.close()
        }
        for (name, text) in [("Paper that holds still", "# Paper that holds still\n\nIt lay flat."), ("A knife for one purpose", "A knife for one purpose.\n"), ("Shavings", "Shavings on the desk.\n")] {
            let one = try WriterDocument.make(Data(text.utf8), name: name, desk: desk)
            _ = await one.saveNow()
            one.close()
        }
        for look in looks {
            wear(look)
            let (_, empty, _) = try page("", "Empty \(look.name)", size: look.size)
            try await take(empty, "empty-\(look.name)")
            let (_, controller, _) = try page(Self.words, "The short pencil \(look.name)", size: look.size)
            controller.editor.setSelectedRange(NSRange(location: 60, length: 0)); controller.editor.put(0, at: 90)
            try await take(controller, "page-\(look.name)")
            controller.toggleDrawer(nil); try await take(controller, "drawer-\(look.name)", wait: 0.6); _ = controller.editor.onEscape?()
            controller.togglePageSettings(nil); try await take(controller, "settings-\(look.name)"); _ = controller.editor.onEscape?()
            controller.openAnything(nil)
            try await take(controller, "open-\(look.name)", wait: 0.6)
            controller.opener?.asked = "p"
            try await take(controller, "open-found-\(look.name)", wait: 0.6)
            controller.closeOpener()
        }
    }

    func testReviseAndCompare() async throws {
        let lists = LensWork.read(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "NostrWriter/Resources/Words"))
        for look in looks {
            wear(look)
            let (document, controller, _) = try page(Self.words, "Revised \(look.name)", size: look.size)
            await document.awaitNumber()
            document.keepVersion(.big)
            try await Task.sleep(for: .milliseconds(300))
            document.takeIn(Data(Self.words.replacingOccurrences(of: "Nobody threw it away, because it still wrote.", with: "Nobody threw it out.").utf8), named: "Test")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(" Somebody else wrote this sentence about pencils.", forType: .string)
            controller.editor.setSelectedRange(NSRange(location: controller.editor.string.utf16.count, length: 0))
            controller.editor.paste(nil)
            controller.editor.put(0, at: 90)
            controller.showRevise(nil)
            controller.revise?.lists = lists
            for lens in Lens.allCases {
                controller.revise?.show(lens)
                try await take(controller, "revise-\(lens.rawValue)-\(look.name)", wait: 0.9)
            }
        }
    }

    func testPublishAndSay() async throws {
        let center = NostrCenter(folder: folder.appending(path: "nostr"), keys: MemoryKeyStore(), transport: RehearsalTransport())
        try await center.add(.generate(), label: "Clara")
        try await center.save(RelaySettings(publicRelays: RehearsalTransport.relays))
        for look in looks {
            wear(look)
            let (_, blank, _) = try page("", "Untitled \(look.name)", nostr: center, size: look.size)
            blank.showPublish(nil)
            try await take(blank, "publish-untitled-\(look.name)", wait: 0.6)
            let (_, controller, _) = try page(Self.words.replacingOccurrences(of: "The short pencil", with: "The short pencil \(look.name)"), "Published \(look.name)", nostr: center, size: look.size)
            controller.showPublish(nil)
            let model = try XCTUnwrap(controller.publish?.model)
            try await waitFor("the page") { model.stage == .ready && !model.text.content.isEmpty }
            model.set(summary: "Why I kept it."); model.add(topic: "writing, tools")
            try await take(controller, "publish-\(look.name)", wait: 0.6)
            // The texts resemble each other, so the app asks. Each is a new one here.
            if model.question != nil { model.isNewOne() }
            try await waitFor("the button") { model.canPublish }
            model.publish()
            try await take(controller, "publish-soon-\(look.name)", wait: 0.6)
            try await waitFor("the article", seconds: 15) { model.item?.arrived ?? 0 > 0 || model.problem != nil }
            try await take(controller, "publish-sent-\(look.name)", wait: 1)

            for (state, words) in [("empty", ""), ("words", "A line you can rub out is easier to begin than one that stays."), ("long", String(repeating: "It had been sharpened so often that only the last third was left. ", count: 5))] {
                let say = SayModel(center: center, desk: desk)
                say.text = words
                let host = NSHostingController(rootView: SayCard(model: say, center: center, soon: say.soon, onSetUp: {}, onOpenAsText: {}, onClose: {}).padding(40))
                let window = NSWindow(contentViewController: host)
                window.isReleasedWhenClosed = false
                window.backgroundColor = WriterColor.line
                try await take(window, "say-\(state)-\(look.name)")
                window.close()
            }
        }
    }

    func testCopiesAndTheSheet() async throws {
        let relays = HomeRelays("one", "two")
        var timing = LibrarySync.Timing()
        timing.pause = .milliseconds(30); timing.latest = .milliseconds(200); timing.others = .milliseconds(300); timing.readBack = .milliseconds(50)
        desk.secondCopy.world = .init(transport: relays, asking: relays, timing: timing, machine: "one", isInFront: { true })
        wear(looks[0])
        let (_, first, _) = try page(Self.words, "Before", size: usual)
        first.showCopies(nil)
        try await take(first, "copies-none", wait: 0.6)
        for name in ["one", "two"] {
            guard case .works = try await desk.secondCopy.add("wss://\(name).example") else { return XCTFail(name) }
        }
        try await waitFor("the copies", seconds: 15) { self.desk.secondCopy.status.relays.count == 2 && self.desk.secondCopy.status.relays.allSatisfy { $0.kept > 0 } }
        for look in looks {
            wear(look)
            let (_, controller, _) = try page(Self.words, "Copied \(look.name)", size: look.size)
            controller.showCopies(nil)
            try await take(controller, "copies-\(look.name)", wait: 1.2)
            controller.copies?.model.enter(.join)
            controller.copies?.model.code = "nwlib1 abcd"
            try await take(controller, "copies-join-\(look.name)", wait: 0.4)
        }
        let sheet = try desk.secondCopy.sheet()
        for (name, paper) in [("a4", NSSize(width: 595, height: 842)), ("letter", NSSize(width: 612, height: 792))] {
            try takePages(RecoverySheetPaper(sheet: sheet, library: "Texts", paper: paper).pdf, "sheet-\(name)")
        }
    }

    func testSession() async throws {
        for look in looks {
            wear(look)
            var time = 100.0
            let center = FocusCenter(system: StillMac(), defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), now: { time })
            center.isWritingOverride = true
            let (_, controller, _) = try page(Self.words, "Session \(look.name)", focus: center, size: look.size)
            controller.editor.setSelectedRange(NSRange(location: 60, length: 0))
            let session = try XCTUnwrap(controller.session)
            session.ask(for: FocusPlan(), title: "The short pencil")
            try await Task.sleep(for: .milliseconds(300))
            try takeLayers(controller, "session-setup-\(look.name)")
            session.closeNight()
            XCTAssertNil(center.begin(FocusPlan(), in: controller))
            time += 600; center.tick()
            try await Task.sleep(for: .milliseconds(300))
            try takeLayers(controller, "session-running-\(look.name)")
            session.showEdge()
            try await Task.sleep(for: .milliseconds(300))
            try takeLayers(controller, "session-edge-\(look.name)")
            time += 5_000; center.tick()
            _ = session.escape()
            try await take(controller, "session-farewell-\(look.name)", wait: 1.2)
            session.endFarewell(); center.endNow()
        }
    }

    func testHelpAndPaper() async throws {
        for look in looks where look.size == usual {
            wear(look)
            let help = HelpWindowController()
            try await take(try XCTUnwrap(help.window), "help-\(look.name)")
            help.close()
        }
        wear(looks[0])
        let (document, controller, _) = try page(Self.words + "\n\n" + String(repeating: "Another paragraph follows, so that there is a second page to look at. It says little and says it slowly.\n\n", count: 30), "On paper", size: usual)
        controller.showPages(nil)
        let model = try XCTUnwrap(controller.preview?.model)
        for template in [ExportJob.Options().template, .manuscript] {
            for paper in [ExportJob.Paper.a4, .letter] {
                model.options.template = template; model.options.paper = paper
                let isReady = await model.settled()
                XCTAssertTrue(isReady)
                try takePages(try XCTUnwrap(model.pdf), "paper-\(template)-\(paper)")
            }
        }
        for look in looks {
            wear(look)
            PagePictures.settle(try XCTUnwrap(controller.window), size: look.size)
            try await take(controller, "pages-\(look.name)", wait: 0.6)
        }
        _ = document
    }
}
#endif

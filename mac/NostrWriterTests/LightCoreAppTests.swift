import AppKit
import WriterFoundation
import XCTest

/// A key costs the same in a note and in a novel, and nothing runs at rest.
@MainActor
final class LightCoreAppTests: XCTestCase {
    private let suite = "com.mariusschober.nostrwriter.tests.light"
    private var root: URL!

    override func setUp() async throws {
        PrivateClipboard.use()
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        UserDefaults(suiteName: suite)?.set("off", forKey: "recordingChoice")
        root = FileManager.default.temporaryDirectory.appending(path: "writer-light-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        _ = NSApplication.shared
    }

    override func tearDown() async throws {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
        try? FileManager.default.removeItem(at: root)
    }

    /// Stands between the page and the app and measures what the app does.
    @MainActor
    private final class Stopwatch: NSObject, @preconcurrency NSTextStorageDelegate, NSTextViewDelegate {
        let controller: WriterWindowController
        var spent = Duration.zero
        init(_ controller: WriterWindowController) { self.controller = controller }
        private func timed<T>(_ body: () -> T) -> T {
            let start = ContinuousClock.now
            defer { spent += ContinuousClock.now - start }
            return body()
        }
        func undoManager(for view: NSTextView) -> UndoManager? { controller.page.undoManager(for: view) }
        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            timed { controller.page.textView(view, shouldChangeTextIn: range, replacementString: replacementString) }
        }
        func textDidChange(_ notification: Notification) { timed { controller.page.textDidChange(notification) } }
        func textViewDidChangeSelection(_ notification: Notification) { timed { controller.page.textViewDidChangeSelection(notification) } }
        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
            guard mask.contains(.editedCharacters) else { return }
            timed { controller.text.textStorage(storage, didProcessEditing: mask, range: range, changeInLength: delta) }
        }
    }

    private static func book(words: Int) -> String {
        let sentence = "The *slow* river carried **every** letter past the old mill and nobody asked it to hurry. "
        var text = "", count = 0, chapter = 0
        while count < words {
            chapter += 1
            text += "## Chapter \(chapter)\n\n" + String(repeating: sentence, count: 6) + "\n\n- one thing to remember\n\n"
            count += 2 + 6 * 16 + 4
        }
        return text
    }

    private func milliseconds(_ time: Duration) -> Double { Double(time.components.seconds) * 1_000 + Double(time.components.attoseconds) / 1e15 }

    func testAKeyCostsTheSameInANovel() throws {
        // `TEST_RUNNER_WRITER_LIGHT=sentence` measures with the light on.
        if let light = ProcessInfo.processInfo.environment["WRITER_LIGHT"].flatMap(PageLight.Mode.init) { WritePreferences.shared.light = light }
        var ends: [Double] = []
        // `TEST_RUNNER_WRITER_WORDS=300000` looks at one length only.
        let only = ProcessInfo.processInfo.environment["WRITER_WORDS"].flatMap { Int($0) }
        for words in only.map({ [$0] }) ?? [2_000, 20_000, 100_000, 300_000] {
            let text = Self.book(words: words)
            let document = WriterDocument()
            document.desk = .forTests(root.appending(path: "\(words)"))
            let opening = try ContinuousClock().measure {
                try document.read(from: Data(text.utf8), ofType: WriterDocument.markdown)
                document.makeWindowControllers()
            }
            defer { document.close() }
            let editor = document.page.editor, watch = Stopwatch(document.page)
            editor.delegate = watch; editor.textStorage?.delegate = watch
            defer { editor.delegate = document.page.page; editor.textStorage?.delegate = document.page.text }
            let middle = (editor.string as NSString).paragraphRange(for: NSRange(location: text.utf16.count / 2, length: 0)).location
            editor.setSelectedRange(NSRange(location: middle, length: 0))
            var keys: [Double] = []
            for letter in String(repeating: "writing ", count: 125) {
                // Each key is an event of its own.
                autoreleasepool {
                    watch.spent = .zero
                    editor.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0))
                    keys.append(milliseconds(watch.spent))
                }
            }
            XCTAssertEqual(document.sourceBytes, Data(editor.string.utf8))
            keys.sort()
            let end = keys[keys.count * 95 / 100]
            ends.append(end)
            print("PERFORMANCE own words=\(words) openMS=\(Int(milliseconds(opening))) keyMedianMS=\(String(format: "%.3f", keys[keys.count / 2])) keyP95MS=\(String(format: "%.3f", end)) keyMaxMS=\(String(format: "%.3f", keys.last!))")
            #if !DEBUG
            XCTAssertLessThan(end, 0.2, "\(words) words")
            XCTAssertLessThan(milliseconds(opening), 2_000, "\(words) words")
            #endif
        }
        #if !DEBUG
        if only == nil { XCTAssertLessThanOrEqual(ends[2], ends[0] * 2, "a novel costs at most twice a note") }
        #endif
    }

    func testNothingRunsAtRest() async throws {
        let document = try WriterDocument.forTests("A page.\n", desk: .forTests(root.appending(path: "desk")))
        defer { document.close() }
        document.type("More words.")
        func used() -> Double { var usage = rusage(); getrusage(RUSAGE_SELF, &usage); return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6 }
        try await Task.sleep(for: .seconds(12))
        XCTAssertFalse(document.needsSaving)
        // Only the moment that keeps a version, far away, and nothing repeats.
        let due = document.timerDue, now = ProcessInfo.processInfo.systemUptime
        XCTAssertGreaterThan(due - now, 30)
        let before = used()
        try await Task.sleep(for: .seconds(10))
        let share = (used() - before) / 10 * 100
        print("PERFORMANCE rest CPUPercent=\(String(format: "%.3f", share))")
        XCTAssertLessThan(share, 1)
        XCTAssertEqual(document.timerDue, due, "nobody looked in between")
    }

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state &+= 0x9E3779B97F4A7C15; var z = state; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31) }
    }

    /// Whatever is done to the page: page, revision and facts agree after it.
    func testPageRevisionAndFactsAgreeAfterEveryEdit() throws {
        let document = try WriterDocument.forTests("# A page\n\nWith a few words.\n", desk: .forTests(root.appending(path: "desk")))
        defer { document.close() }
        let editor = document.page.editor, gateway = document.page.gateway
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        let bits = ["a", " ", "word", "\n", "\r\n", "\r", "é", "e\u{301}", "👩‍💻", "👍", "我", "# ", "```\n", "---\n", "**", "- ", "[a](b)", "\u{FEFF}"]
        var dice = Dice(state: 11), done: [String: Int] = [:]
        for step in 0..<10_000 {
            let string = editor.string as NSString, length = string.length
            func place() -> Int { let one = Int.random(in: 0...length, using: &dice); return one == length ? one : string.rangeOfComposedCharacterSequence(at: one).location }
            let one = place(), other = place(), range = NSRange(location: min(one, other), length: min(abs(one - other), length > 3_000 ? 3_000 : 12))
            let whole = range.length == 0 ? range : string.rangeOfComposedCharacterSequences(for: range)
            let kind = ["type", "type", "type", "replace", "delete", "paste", "undo", "redo", "all", "compose", "format"].randomElement(using: &dice)!
            undo.beginUndoGrouping()
            var isOpen = true
            func end() { if isOpen { undo.endUndoGrouping(); isOpen = false } }
            switch kind {
            case "type": editor.setSelectedRange(NSRange(location: one, length: 0)); document.type(bits.randomElement(using: &dice)!)
            case "replace": editor.insertText(bits.randomElement(using: &dice)!, replacementRange: whole)
            case "delete": editor.setSelectedRange(whole); if whole.length > 0 { editor.deleteBackward(nil) }
            case "paste": editor.setSelectedRange(whole); NSPasteboard.general.clearContents(); NSPasteboard.general.setString("one two\nthree " + bits.randomElement(using: &dice)!, forType: .string); editor.paste(nil)
            case "undo": end(); if undo.canUndo { undo.undo() }
            case "redo": end(); if undo.canRedo { undo.redo() }
            case "all":
                let new = string.replacingOccurrences(of: "word", with: "text")
                gateway.performProgrammatic(origin: .findReplace) { editor.insertText(new, replacementRange: NSRange(location: 0, length: length)) }
            case "compose":
                editor.setSelectedRange(NSRange(location: one, length: 0))
                editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                editor.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                editor.insertText("日本", replacementRange: NSRange(location: NSNotFound, length: 0))
            default: editor.setSelectedRange(whole); document.page.hands.perform(.bold)
            }
            end()
            editor.breakUndoCoalescing()
            done[kind, default: 0] += 1
            let page = Data(editor.string.utf8)
            guard document.sourceBytes == page, document.page.text.facts.paragraphs == TextFacts(utf8: page).paragraphs else {
                return XCTFail("step \(step), \(kind): page \(page.count), revision \(document.sourceBytes.count), facts \(document.page.text.facts.utf8) bytes")
            }
        }
        print("AGREE \(done)")
    }
}

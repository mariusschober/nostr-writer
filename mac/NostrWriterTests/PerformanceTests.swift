import WriterFoundation
import XCTest

/// Opening and typing in a book, drawn in a real window. Debug builds are
/// slower than the app people get, so these numbers are upper bounds.
@MainActor
final class PerformanceTests: XCTestCase {
    /// About 100,000 words with headings, lists, emphasis, links, quotes and code.
    private static let book: String = {
        let sentence = "The *slow* river carried **every** letter past the [old mill](https://example.com/mill) and `nobody` asked it to hurry. "
        var parts: [String] = []
        for chapter in 1...520 {
            parts.append("## Chapter \(chapter)\n")
            parts.append(String(repeating: sentence, count: 6) + "\n")
            parts.append("- first thing to remember\n- second thing, a little longer than the first\n")
            parts.append("> \(sentence)\n")
            parts.append(String(repeating: sentence, count: 4) + "\n")
            if chapter % 10 == 0 { parts.append("```swift\nlet chapter = \(chapter)\n```\n") }
        }
        return parts.joined(separator: "\n")
    }()

    private func milliseconds(_ body: () throws -> Void) rethrows -> Double {
        let time = try ContinuousClock().measure(body)
        return Double(time.components.seconds) * 1_000 + Double(time.components.attoseconds) / 1e15
    }

    /// The promise is 50 ms in the app people get, which `measure.sh` checks.
    /// The same work without optimization only has to show big losses.
    #if DEBUG
    private let limit = 100.0
    #else
    private let limit = 50.0
    #endif

    func testABookOpensAndTypesWithoutWaiting() throws {
        _ = NSApplication.shared
        let words = Self.book.split(whereSeparator: \.isWhitespace).count
        XCTAssertGreaterThan(words, 95_000)
        let document = WriterDocument()
        document.consent.choose(.off)
        var controller: WriterWindowController!
        let opening = try milliseconds {
            try document.read(from: Data(Self.book.utf8), ofType: "net.daringfireball.markdown")
            document.makeWindowControllers()
            controller = try XCTUnwrap(document.windowControllers.first as? WriterWindowController)
            controller.showWindow(nil)
            controller.window?.displayIfNeeded()
        }
        defer { document.close() }

        let editor = controller.editor, length = editor.string.utf16.count
        // Watching slows the keys down, so a watched run only tells where time goes.
        let isWatched = ProcessInfo.processInfo.environment["NW_WATCH"] != nil
        for (place, position) in [("start", 0), ("middle", length / 2), ("end", length)] {
            let location = (editor.string as NSString).paragraphRange(for: NSRange(location: position, length: 0)).location
            editor.setSelectedRange(NSRange(location: location, length: 0))
            editor.scrollRangeToVisible(editor.selectedRange())
            controller.window?.displayIfNeeded()
            let watcher = isWatched && place == "middle" ? MainThreadWatcher() : nil
            var keys: [Double] = [], parts: [(Double, Double, Double)] = []
            for letter in String(repeating: "writing ", count: 8) {
                // Everything the keystroke set off, up to the drawn frame.
                let before = (editor.textStorage?.delegate as? MarkdownStyler)?.dressed ?? 0
                let insert = milliseconds { editor.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0)) }
                let react = milliseconds { RunLoop.main.run(until: Date()) }
                let draw = milliseconds { controller.window?.displayIfNeeded() }
                keys.append(insert + react + draw)
                parts.append((insert, react, draw))
                if isWatched, place == "middle", keys.count <= 20 {
                    let caret = editor.selectedRange().location, text = editor.string as NSString
                    print("KEY \(keys.count - 1) caret=\(caret) dressed=\(((editor.textStorage?.delegate as? MarkdownStyler)?.dressed ?? 0) - before) line=\(text.substring(with: text.paragraphRange(for: NSRange(location: caret, length: 0))).prefix(60).debugDescription)")
                }
            }
            let slowest = keys.enumerated().sorted { $0.element > $1.element }.prefix(6).map { "\($0.offset):\(Int(parts[$0.offset].0))+\(Int(parts[$0.offset].1))+\(Int(parts[$0.offset].2))" }
            print("PERFORMANCE slowest place=\(place) key:insert+react+draw \(slowest.joined(separator: " "))")
            keys.sort()
            let p95 = keys[keys.count * 95 / 100]
            print("PERFORMANCE words=\(words) place=\(place) openMS=\(Int(opening)) keyMedianMS=\(String(format: "%.1f", keys[keys.count / 2])) keyP95MS=\(String(format: "%.1f", p95)) keyMaxMS=\(String(format: "%.1f", keys.last!))")
            watcher?.report()
            if !isWatched { XCTAssertLessThanOrEqual(p95, limit, "typing at the \(place)") }
        }
        // Where the time goes, to know what to look at when a number grows.
        let source = try XCTUnwrap(document.sessionSnapshot)
        let storage = try XCTUnwrap(editor.textStorage)
        let reading = milliseconds { _ = NativeText.utf8(of: storage.mutableString) }
        let checking = try milliseconds { _ = try SourceSnapshot(documentID: source.documentID, revision: source.revision, utf8: source.utf8) }
        let status = milliseconds { controller.refreshStatus() }
        let headings = milliseconds { _ = EditorOutline.items(in: source) }
        print("PERFORMANCE parts readingMS=\(reading) checkingMS=\(checking) statusMS=\(status) headingsMS=\(headings)")
        XCTAssertLessThanOrEqual(opening, 3_000)
        XCTAssertEqual(document.sourceBytes, Data(editor.string.utf8))
    }
}

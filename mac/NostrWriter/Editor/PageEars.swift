import AppKit
import WriterFoundation

/// The page for ears: a text, and ways to go through it by headings, by
/// sentences and, where one reads over it, by what a lens found.
@MainActor
final class PageEars: NSObject, NSAccessibilityCustomRotorItemSearchDelegate {
    /// A place in the text with the words that are said for it.
    struct Stop: Equatable { let range: Range<Int>; var words: String? }

    private unowned let editor: MarkdownTextView
    private let read: () -> [UInt16]
    var onMarks: (() -> [Stop])? { didSet { list() } }
    private let headings = NSAccessibilityCustomRotor(rotorType: .heading, itemSearchDelegate: nil)
    private let sentences = NSAccessibilityCustomRotor(label: "Sentences", itemSearchDelegate: nil)
    private let marks = NSAccessibilityCustomRotor(label: "Marks", itemSearchDelegate: nil)

    init(editor: MarkdownTextView, read: @escaping () -> [UInt16]) {
        self.editor = editor; self.read = read
        super.init()
        for one in [headings, sentences, marks] { one.itemSearchDelegate = self }
        list()
    }

    private func list() { editor.setAccessibilityCustomRotors(onMarks == nil ? [headings, sentences] : [marks, headings, sentences]) }

    func rotor(_ rotor: NSAccessibilityCustomRotor, resultFor search: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        let letters = read(), here = search.currentItem?.targetRange ?? editor.selectedRange()
        let from = here.location == NSNotFound ? 0 : min(here.location, letters.count), isForward = search.searchDirection == .next
        let found = switch rotor {
        case headings: Self.heading(in: letters, from: from, isForward: isForward)
        case marks: Self.next(onMarks?() ?? [], from: from, isForward: isForward)
        default: Self.next(TextUnit.all(in: letters).map { Stop(range: $0.words) }, from: from, isForward: isForward)
        }
        guard let found, found.range.upperBound <= letters.count else { return nil }
        let words = found.words ?? String(decoding: letters[found.range], as: UTF16.self)
        guard search.filterString.isEmpty || words.localizedStandardContains(search.filterString) else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: editor)
        result.targetRange = NSRange(found.range)
        result.customLabel = words
        return result
    }

    nonisolated static func next(_ stops: [Stop], from place: Int, isForward: Bool) -> Stop? {
        isForward ? stops.first { $0.range.lowerBound > place } : stops.last { $0.range.lowerBound < place }
    }

    nonisolated static func heading(in letters: [UInt16], from place: Int, isForward: Bool) -> Stop? {
        var stops: [Stop] = [], start = 0, isInside = false
        while start < letters.count {
            let end = letters[start...].firstIndex(of: 10) ?? letters.count, line = Array(letters[start..<end])
            let words = String(decoding: line, as: UTF16.self), bare = words.drop { $0 == " " }
            if bare.hasPrefix("```") || bare.hasPrefix("~~~") { isInside.toggle() } else if !isInside {
                let mark = LineMark(line)
                if case .heading(let level) = mark.kind, mark.length < line.count { stops.append(Stop(range: (start + mark.length)..<end, words: "\(words.dropFirst(mark.length)), level \(level)")) }
            }
            start = end + 1
        }
        return next(stops, from: place, isForward: isForward)
    }
}

/// A word one can press, with a ring in the colour of the caret while the keyboard is on it.
class PaperButton: NSButton {
    override init(frame: NSRect) { super.init(frame: frame); focusRingType = .none }
    required init?(coder: NSCoder) { nil }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard window?.firstResponder === self, window?.isKeyWindow == true else { return }
        WriterColor.caret.setStroke()
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
        ring.lineWidth = 2
        ring.stroke()
    }
}

/// Everything around the page keeps in step with a text that is set large.
enum Around {
    /// 1, or 1.15 for a text above 24 points, or 1.3 above 30.
    static func scale(for text: Double) -> CGFloat { text > 30 ? 1.3 : text > 24 ? 1.15 : 1 }
    @MainActor static var scale: CGFloat { scale(for: WritePreferences.shared.shownSize) }
}

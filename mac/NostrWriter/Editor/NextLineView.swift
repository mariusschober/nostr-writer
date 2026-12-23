import AppKit
import WriterFoundation

/// The line for tomorrow, beside the place where the writing goes on. It is
/// drawn over the page and never stands in the text.
@MainActor
final class NextLineView: NSObject, NSTextFieldDelegate {
    private let editor: MarkdownTextView, page: PageStorage
    private let label = NSTextField(labelWithString: "")
    private var field: NSTextField?
    private(set) var line: NextLine?
    /// Where the words end that were written at its place since it was shown.
    private var end = 0
    private var state = NextLine.State.shown
    private var colour = NSColor.secondaryLabelColor
    var onChange: ((NextLine?) -> Void)?
    var isShown: Bool { !label.isHidden && line != nil }

    init(editor: MarkdownTextView, page: PageStorage) {
        (self.editor, self.page) = (editor, page)
        super.init()
        label.isHidden = true; label.lineBreakMode = .byTruncatingTail; label.maximumNumberOfLines = 3
        label.cell?.wraps = true
        label.setAccessibilityIdentifier("next-line")
        editor.addSubview(label)
    }

    func dress(face: WriterFace, colour: NSColor) {
        self.colour = colour
        for one in [label, field].compactMap({ $0 }) { one.font = face.font(WriterFace.Cut(size: 14, isItalic: true)); one.textColor = colour }
        place()
    }

    /// The line this text was left with.
    func use(_ line: NextLine?) { self.line = line; comeBack() }

    /// When the text is opened or comes to the front again.
    func comeBack() {
        guard let line else { return hide() }
        end = line.place; state = .shown
        place()
    }

    private func hide() { label.isHidden = true }

    // MARK: Writing goes on

    func edited(_ span: EditSpan) {
        guard let before = line?.place else { return }
        line?.edited(span)
        let now = line?.place ?? 0, delta = span.newEnd - span.oldEnd
        if span.start >= before, span.start <= end { end = max(end, span.oldEnd) + delta } else if span.oldEnd <= before { end += delta } else if span.start < before { end = now }
        end = max(end, now)
        state = .hidden
    }

    /// The first key hides the line; a finished sentence at its place ends it.
    func textChanged() {
        guard let line else { return }
        let last = min(end, page.length)
        if last > line.place { state = NextLine.state(written: page.read(line.place..<last)) } else if editor.selectedRange().location == line.place { state = .shown }
        if state == .over { self.line = nil; onChange?(nil) }
        place()
    }

    func place() {
        guard let line, state == .shown, field == nil, line.place <= page.length, let spot = editor.spot(of: line.place) else { return hide() }
        label.stringValue = line.words
        label.setAccessibilityLabel("Line for tomorrow: \(line.words)")
        label.isHidden = false
        put(label, at: spot, of: line.place)
    }

    /// Beside the caret where nothing stands, otherwise in the right margin.
    private func put(_ view: NSTextField, at spot: CGRect, of place: Int) {
        let right = editor.columnStart + editor.column
        let follows = place < page.length && ![10, 13].contains(page.read(place..<(place + 1)).first ?? 10)
        let x = follows || spot.maxX > right - 80 ? right + 12 : spot.maxX + 8
        let room = max(60, (x > right ? editor.bounds.width - 12 : right) - x), height = min(80, view.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: room, height: 200)).height ?? 20)
        let line = (view.font?.ascender ?? 12) - (view.font?.descender ?? -4)
        view.frame = NSRect(x: x, y: spot.midY - line / 2 - 1, width: room, height: height)
    }

    // MARK: Leaving one

    /// Opens one line at the caret. Return keeps it, Esc drops it.
    func ask() {
        guard field == nil, !editor.hasMarkedText(), let spot = editor.spot(of: editor.selectedRange().location) else { return }
        let field = NSTextField(string: line?.words ?? NextLine.beginning)
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.usesSingleLineMode = true; field.font = label.font; field.textColor = colour
        field.delegate = self
        field.setAccessibilityLabel("Line for tomorrow"); field.setAccessibilityIdentifier("next-line-field")
        self.field = field
        hide()
        editor.addSubview(field)
        put(field, at: spot, of: editor.selectedRange().location)
        editor.window?.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.leaveWordsToTheAuthor()
        field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): finish(keeps: true); return true
        case #selector(NSResponder.cancelOperation(_:)): finish(keeps: false); return true
        default: return false
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) { if field != nil { finish(keeps: true, returns: false) } }

    private func finish(keeps: Bool, returns: Bool = true) {
        guard let field else { return }
        self.field = nil
        let words = field.stringValue
        field.delegate = nil
        if returns { editor.window?.makeFirstResponder(editor) }
        field.removeFromSuperview()
        if keeps {
            line = NextLine(words, at: editor.selectedRange().location)
            onChange?(line)
        }
        comeBack()
    }
}

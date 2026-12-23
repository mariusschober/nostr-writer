import AppKit
import WriterFoundation

/// Puts another version of a text on the page without a jolt: only what differs
/// is changed, the caret stays in its sentence, and its line where it was.
@MainActor
enum PageChange {
    /// - Parameter dress: gives the new words their look. Any change of it can move the lines, so the page is put back after it.
    /// - Returns: where the page is different now, sentence by sentence.
    static func apply(_ new: String, to editor: MarkdownTextView, gateway: EditorMutationGateway, undo: UndoManager?, named name: String, dress: ([NSRange]) -> Void = { _ in }) -> [NSRange] {
        guard let storage = editor.textStorage else { return [] }
        let changes = TextChange.between(String(storage.mutableString), new)
        guard !changes.isEmpty else { return [] }
        let selection = editor.selectedRange()
        // If the caret is out of sight, what is being read keeps its place.
        let anchor = editor.isInSight(selection.location) ? selection.location : editor.firstVisible
        let height = editor.height(of: anchor)

        editor.breakUndoCoalescing()
        undo?.beginUndoGrouping()
        gateway.takeIn {
            for change in changes.reversed() where editor.shouldChangeText(in: change.range, replacementString: change.text) {
                storage.replaceCharacters(in: change.range, with: change.text)
                editor.didChangeText()
            }
        }
        undo?.setActionName(name)
        undo?.endUndoGrouping()
        editor.breakUndoCoalescing()

        let start = TextChange.place(selection.location, after: changes), end = TextChange.place(NSMaxRange(selection), after: changes)
        editor.setSelectedRange(NSRange(location: start, length: max(0, end - start)))
        var moved = 0
        let places = changes.map { change in
            defer { moved += change.text.utf16.count - change.range.length }
            return NSRange(location: change.range.location + moved, length: change.text.utf16.count)
        }
        dress(places)
        if let height { editor.put(TextChange.place(anchor, after: changes), at: height) }
        return places
    }
}

extension NSClipView {
    /// The nearest place the page can stand at.
    func nearest(_ y: CGFloat) -> CGFloat {
        let highest = -contentInsets.top
        return max(highest, min(y, documentRect.maxY + contentInsets.bottom - bounds.height))
    }
}

extension MarkdownTextView {
    private var clip: NSClipView? { enclosingScrollView?.contentView }

    private func top(of place: Int) -> CGFloat? { spot(of: place)?.minY }

    /// Where a caret before this letter stands, in the view.
    func spot(of place: Int) -> CGRect? {
        guard let window, let manager = textLayoutManager, let content = manager.textContentManager,
              let start = content.location(content.documentRange.location, offsetBy: min(place, textStorage?.length ?? 0)) else { return nil }
        let spot = NSTextRange(location: start)
        manager.ensureLayout(for: spot)
        var found: CGRect?
        manager.enumerateTextSegments(in: spot, type: .standard, options: []) { _, frame, _, _ in found = frame; return false }
        if let found { return found.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y) }
        // An empty page has no line yet. `firstRect` knows only what is in sight.
        let onScreen = firstRect(forCharacterRange: NSRange(location: min(place, textStorage?.length ?? 0), length: 0), actualRange: nil)
        guard onScreen.origin.y.isFinite, onScreen != .zero else { return nil }
        return convert(window.convertFromScreen(onScreen), from: nil)
    }

    /// How far below the upper edge of what is visible.
    func height(of place: Int) -> CGFloat? {
        guard let clip, let top = top(of: place) else { return nil }
        return top - clip.bounds.minY
    }

    func isInSight(_ place: Int) -> Bool {
        guard let clip, let height = height(of: place) else { return false }
        return height > -20 && height < clip.bounds.height
    }

    /// The first letter in sight.
    var firstVisible: Int {
        guard let clip else { return 0 }
        return characterIndexForInsertion(at: NSPoint(x: columnStart + 1, y: clip.bounds.minY + (font?.pointSize ?? 16)))
    }

    /// Scrolls so that the line with this letter is `height` below the upper edge.
    func put(_ place: Int, at height: CGFloat) {
        guard let clip, let scroll = enclosingScrollView else { return }
        // After a change, and for far lines, the real place is known only once what is in sight is laid out.
        for _ in 0..<4 {
            layoutSubtreeIfNeeded()
            textLayoutManager?.textViewportLayoutController.layoutViewport()
            guard let top = top(of: place) else { return }
            let y = clip.nearest(top - height)
            if abs(y - clip.bounds.minY) < 0.5 { break }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
        }
        // Lines above that got their real height have moved the words below the caret's old place.
        onLayout?()
    }
}

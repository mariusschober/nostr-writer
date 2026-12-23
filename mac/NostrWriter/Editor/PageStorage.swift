import AppKit
import WriterFoundation

/// Listens to the text on the page and hands every change on: to the facts, the
/// gateway and the styler, in this order. Nobody changes anything inside that
/// call; the styler dresses once the key is over.
@MainActor
final class PageStorage: NSObject, @preconcurrency NSTextStorageDelegate {
    private(set) var facts = TextFacts()
    private weak var storage: NSTextStorage?
    private weak var gateway: EditorMutationGateway?
    private weak var styler: MarkdownStyler?
    private weak var look: PageLook?
    var onEdit: ((EditSpan) -> Void)?

    /// From now on. What is on the page already is no change.
    func listen(to storage: NSTextStorage, gateway: EditorMutationGateway, styler: MarkdownStyler, look: PageLook? = nil) {
        (self.storage, self.gateway, self.styler, self.look) = (storage, gateway, styler, look)
        facts.replaceAll(read(0..<storage.length))
        storage.delegate = self
    }

    func read(_ range: Range<Int>) -> [UInt16] {
        guard let storage else { return [] }
        return NativeText.characters(of: storage.mutableString, in: range)
    }

    func textStorage(_ storage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        let new = range.location..<NSMaxRange(range), text = storage.mutableString
        facts.edited(new, delta: delta) { NativeText.characters(of: text, in: $0) }
        gateway?.pageChanged(new, delta: delta)
        look?.edited(EditSpan(new, delta: delta))
        onEdit?(EditSpan(new, delta: delta))
        styler?.textStorage(storage, didProcessEditing: editedMask, range: range, changeInLength: delta)
    }

    // MARK: What the app asks for

    var length: Int { storage?.length ?? 0 }
    var words: Int { facts.words }
    func words(in range: NSRange) -> Int { facts.words(in: range.location..<NSMaxRange(range), read: read) }
    var outline: [OutlineItem] { EditorOutline.items(facts, read: read) }
    var firstHeading: OutlineItem? { EditorOutline.first(facts, read: read) }
    func byte(at position: Int) -> Int? { facts.byte(at: position, read: read) }
    func position(atByte byte: Int) -> Int? { facts.position(atByte: byte, read: read) }
}

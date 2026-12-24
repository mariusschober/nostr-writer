import AppKit
import WriterFoundation

/// The single live TextKit 2 editor view.
///
/// It exists to observe *actual native delivery* — typed input, input-method
/// composition and commit, pasteboard operations, drag/drop and native
/// assistance — without guessing from the resulting text. It never owns
/// revisions, never records history and never invents physical-typing
/// certainty: it only reports the cause of the next mutation to the gateway,
/// which commits exactly one receipt.
@MainActor
final class MarkdownTextView: NSTextView {

    /// The observed cause of the next text mutation.
    enum Delivery: Equatable {
        case typed
        case imeComposition
        case imeCommit
        case spellingCorrection
        case pasteInternalCopy
        case pasteInternalMove
        case pasteExternal
        case cut
        case drop
        /// A mutation whose cause the app declares explicitly (formatting,
        /// find/replace, image insertion, dictation).
        case programmatic
        /// No observed cause: the gateway treats this as an honest gap.
        case unknown
    }

    /// Cause of the next programmatic mutation, when one is declared.
    var programmaticOrigin: EditOrigin?
    /// Returns true when Escape was handled (for example leaving focus mode).
    var onEscape: (() -> Bool)?
    /// Off while a session asked for no copy, cut or paste.
    var allowsClipboard = true
    /// Off while a session keeps text from outside away.
    var allowsServices = true
    var onRefusedCopy: (() -> Void)?
    /// Asked first about every key while one reads over the text. True if it was meant for something else.
    var onKey: ((NSEvent) -> Bool)?
    /// Asked about a click, with its place in the view.
    var onClick: ((NSPoint, NSEvent) -> Bool)?
    /// The marks of words that are being copied.
    var carry: ((NSRange) -> SourceMarks.Carried?)?
    /// What the keys do beyond their letter.
    var hands: Hands?
    /// Whether a paragraph lies in a block of code.
    var isInsideCode: (Int) -> Bool = { _ in false }
    func isInsideCode(at place: Int) -> Bool { isInsideCode(place) }

    /// Width of the text column. Beside it lies a gutter for marks, the rest of the window is margin.
    var column: CGFloat = 680 { didSet { centreColumn() } }
    /// Free room on both sides of the column, inside the text container.
    private(set) var gutter: CGFloat = 96
    var onGutterChange: (() -> Void)?
    /// The column moved or got another width.
    var onLayout: (() -> Void)?
    var onAppearanceChange: (() -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        centreColumn()
        if old.width != frame.width { onLayout?() }
    }

    private func centreColumn() {
        // Before the window has laid it out, there is no margin to measure.
        guard frame.width >= 320 else { return }
        let margin = max(60, ((frame.width - column) / 2).rounded(.down)), gutter = min(96, max(44, margin - 16))
        let inset = NSSize(width: margin - gutter, height: 0)
        if inset != textContainerInset { textContainerInset = inset }
        guard gutter != self.gutter else { return }
        self.gutter = gutter
        onGutterChange?()
    }

    /// Where the words begin.
    var columnStart: CGFloat { textContainerOrigin.x + gutter }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); onAppearanceChange?() }

    /// While a key does its work, the page decides alone how it moves.
    private(set) var isTyping = false
    func whileTyping(_ body: () -> Void) {
        let before = isTyping
        isTyping = true
        defer { isTyping = before }
        body()
    }

    /// What follows can be undone alone, also within one key.
    func beginUndoStep() {
        breakUndoCoalescing()
        guard let undo = undoManager, undo.groupsByEvent, undo.groupingLevel == 1, !undo.isUndoing, !undo.isRedoing else { return }
        // The event closes what is open when it ends, but opens only one group by itself.
        undo.endUndoGrouping(); undo.beginUndoGrouping()
    }
    override func scrollRangeToVisible(_ range: NSRange) { if !isTyping { super.scrollRangeToVisible(range) } }

    override func toggleContinuousSpellChecking(_ sender: Any?) {
        super.toggleContinuousSpellChecking(sender)
        WritePreferences.shared.checksSpelling = isContinuousSpellCheckingEnabled
    }

    override func toggleGrammarChecking(_ sender: Any?) {
        super.toggleGrammarChecking(sender)
        WritePreferences.shared.checksGrammar = isGrammarCheckingEnabled
    }

    private(set) var pendingDelivery: Delivery = .unknown
    /// Counts the causes the gateway took, so a cause nobody took is dropped.
    private var takenDeliveries = 0
    /// The id of the internal ancestry token validated for the most recent
    /// paste. Nil when the paste did not carry a real in-app source operation.
    private(set) var lastAncestryID: UUID?
    /// Latches an accepted marked-text composition so the *commit* that follows
    /// is classified as an IME commit even if AppKit clears the marked range
    /// before delivering the final insertion.
    private var heldComposition = false

    /// Private pasteboard type marking app-internal lineage; never leaves the app.
    static let ancestryPasteboardType = NSPasteboard.PasteboardType("com.mariusschober.nostrwriter.ancestry")

    /// Consumes and clears the pending cause, so it cannot be reused twice.
    func consumeDelivery() -> Delivery {
        defer { forgetDelivery(); takenDeliveries += 1 }
        return pendingDelivery
    }

    /// Declares the cause of a programmatic mutation (formatting, find/replace…).
    func setProgrammaticDelivery(_ origin: EditOrigin) {
        pendingDelivery = .programmatic
        programmaticOrigin = origin
    }

    func forgetDelivery() { pendingDelivery = .unknown; programmaticOrigin = nil; lastAncestryID = nil }

    /// Names the cause of what `body` changes, for as long as `body` runs. If it
    /// changes nothing, the name goes with it and the next letter gets its own.
    private func delivering<Result>(_ delivery: Delivery, origin: EditOrigin? = nil, ancestry: UUID? = nil,
                                    _ body: () -> Result) -> Result {
        let before = (pendingDelivery, programmaticOrigin, lastAncestryID), taken = takenDeliveries
        (pendingDelivery, programmaticOrigin, lastAncestryID) = (delivery, origin, ancestry)
        let wasTyping = isTyping
        isTyping = true
        defer { isTyping = wasTyping }
        defer { if takenDeliveries == taken { (pendingDelivery, programmaticOrigin, lastAncestryID) = before } }
        return body()
    }

    /// A cause already declared by a command wins over plain typing.
    private func typing(_ body: () -> Void) {
        if pendingDelivery == .unknown { delivering(.typed, body) } else { body() }
    }

    /// To what stands around the page, forward or back.
    var onLeave: ((Bool) -> Void)?

    override func keyDown(with event: NSEvent) {
        // ⇥ belongs to the lists, so ⌃⇥ leaves the page.
        if event.keyCode == 48, event.modifierFlags.contains(.control), !hasMarkedText(), let onLeave { onLeave(!event.modifierFlags.contains(.shift)); return }
        if !hasMarkedText(), onKey?(event) == true { return }
        super.keyDown(with: event)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let isCommit = hasMarkedText() || heldComposition
        heldComposition = false
        if isCommit { delivering(.imeCommit) { super.insertText(string, replacementRange: replacementRange) } }
        else {
            let typed = pendingDelivery == .unknown && replacementRange.location == NSNotFound ? string as? String : nil
            if let typed, hands?.surrounds(with: typed) == true { return }
            typing { super.insertText(string, replacementRange: replacementRange) }
            if let typed { hands?.wasTyped(typed) }
            return
        }
        // A quote can come out of a dead key.
        if let typed = string as? String { hands?.wasTyped(typed) }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        heldComposition = true
        delivering(.imeComposition) { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
    }

    override func unmarkText() {
        heldComposition = false
        delivering(.imeCommit) { super.unmarkText() }
    }

    override func cancelOperation(_ sender: Any?) {
        if onEscape?() == true { return }
        super.cancelOperation(sender)
    }

    /// Accepting a spelling correction is known assistance, not fresh typing.
    override func changeSpelling(_ sender: Any?) {
        delivering(.programmatic, origin: .knownAssistance(.spelling)) { super.changeSpelling(sender) }
    }

    /// Replace/Replace All from the native find bar are declared as
    /// find/replace, never as direct typing.
    override func performFindPanelAction(_ sender: Any?) {
        if let item = sender as? NSValidatedUserInterfaceItem,
           let action = NSTextFinder.Action(rawValue: item.tag),
           action == .replace || action == .replaceAll {
            delivering(.programmatic, origin: .findReplace) { super.performFindPanelAction(sender) }
        } else { super.performFindPanelAction(sender) }
    }

    /// Return begins a paragraph or goes on with a list, and never piles up empty lines.
    override func insertNewline(_ sender: Any?) {
        guard let hands, !hasMarkedText() else { return typing { super.insertNewline(sender) } }
        if let event = NSApp.currentEvent, event.type == .keyDown, event.modifierFlags.contains(.shift) { return insertLineBreak(sender) }
        hands.perform { $0.newParagraph() }
    }
    override func insertLineBreak(_ sender: Any?) {
        guard let hands, !hasMarkedText() else { return typing { super.insertLineBreak(sender) } }
        hands.perform { $0.newLine() }
    }
    /// ⌥Return, where a line for tomorrow is offered.
    var onLeaveLine: (() -> Bool)?
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { if onLeaveLine?() != true { insertNewline(sender) } }
    /// A tab at the beginning of a line would turn a paragraph into code.
    override func insertTab(_ sender: Any?) {
        guard let hands, !hasMarkedText() else { return typing { super.insertTab(sender) } }
        hands.perform { $0.tab(isOut: false) }
    }
    override func insertTabIgnoringFieldEditor(_ sender: Any?) { insertTab(sender) }
    override func insertBacktab(_ sender: Any?) {
        guard let hands, !hasMarkedText() else { return super.insertBacktab(sender) }
        hands.perform { $0.tab(isOut: true) }
    }

    override func deleteBackward(_ sender: Any?) {
        guard let hands, !hasMarkedText() else { return super.deleteBackward(sender) }
        if selectedRange().length > 0 { return takeOut { super.deleteBackward(sender) } }
        if !hands.perform({ $0.back() }) { typing { super.deleteBackward(sender) } }
    }
    override func deleteForward(_ sender: Any?) {
        guard selectedRange().length > 0 else { return typing { super.deleteForward(sender) } }
        takeOut { super.deleteForward(sender) }
    }

    /// Words that go take one of their two spaces along.
    private func takeOut(_ body: () -> Void) {
        if let hole = hands?.hole, hole != selectedRange() { setSelectedRange(hole) }
        typing(body)
    }

    /// Taking words away is work at the same place as adding them, so the page moves by the same rule.
    override func deleteWordBackward(_ sender: Any?) { whileTyping { super.deleteWordBackward(sender) } }
    override func deleteWordForward(_ sender: Any?) { whileTyping { super.deleteWordForward(sender) } }
    override func deleteToBeginningOfLine(_ sender: Any?) { whileTyping { super.deleteToBeginningOfLine(sender) } }
    override func deleteToEndOfLine(_ sender: Any?) { whileTyping { super.deleteToEndOfLine(sender) } }
    override func deleteToBeginningOfParagraph(_ sender: Any?) { whileTyping { super.deleteToBeginningOfParagraph(sender) } }
    override func deleteToEndOfParagraph(_ sender: Any?) { whileTyping { super.deleteToEndOfParagraph(sender) } }

    // MARK: Clicking

    /// Three clicks take the sentence, four the paragraph, and dragging goes on like that.
    override func mouseDown(with event: NSEvent) {
        if onClick?(convert(event.locationInWindow, from: nil), event) == true { return }
        guard let hands, event.clickCount >= 3, !hasMarkedText(), event.modifierFlags.isDisjoint(with: [.shift, .command, .control, .option]) else { return super.mouseDown(with: event) }
        let unit: TextMoves.Unit = event.clickCount == 3 ? .sentence : .paragraph
        func place(_ event: NSEvent) -> Int { characterIndexForInsertion(at: convert(event.locationInWindow, from: nil)) }
        let first = hands.take(unit, at: place(event))
        setSelectedRange(first)
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            autoscroll(with: next)
            setSelectedRange(hands.drag(unit, from: first, to: place(next)), affinity: .downstream, stillSelecting: true)
        }
        setSelectedRange(selectedRange(), affinity: .downstream, stillSelecting: false)
    }

    override func insertCompletion(_ word: String, forPartialWordRange charRange: NSRange, movement: Int, isFinal flag: Bool) {
        delivering(.programmatic, origin: .knownAssistance(.completion)) {
            super.insertCompletion(word, forPartialWordRange: charRange, movement: movement, isFinal: flag)
        }
    }

    /// Services and Paste as Plain Text arrive here without passing `paste`.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard pendingDelivery == .unknown else { return super.readSelection(from: pboard, type: type) }
        return delivering(.pasteExternal) { super.readSelection(from: pboard, type: type) }
    }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        allowsServices && allowsClipboard ? super.validRequestor(forSendType: sendType, returnType: returnType) : nil
    }

    override func dragSelection(with event: NSEvent, offset mouseOffset: NSSize, slideBack: Bool) -> Bool {
        allowsClipboard && super.dragSelection(with: event, offset: mouseOffset, slideBack: slideBack)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        let clipboard: [Selector] = [#selector(copy(_:)), #selector(cut(_:)), #selector(paste(_:)), #selector(pasteAsPlainText(_:)), #selector(pasteAsRichText(_:))]
        if !allowsClipboard, let action = item.action, clipboard.contains(action) { return false }
        return super.validateUserInterfaceItem(item)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        guard allowsClipboard else { onRefusedCopy?(); return }
        pasting { super.pasteAsPlainText(sender) }
    }

    override func pasteAsRichText(_ sender: Any?) { pasteAsPlainText(sender) }

    override func copy(_ sender: Any?) {
        guard allowsClipboard else { onRefusedCopy?(); return }
        let words = selectedWords, carried = carry?(selectedRange())
        super.copy(sender)
        OwnClipboard.remember(words, as: .internalCopy, carried)
    }

    override func cut(_ sender: Any?) {
        guard allowsClipboard else { onRefusedCopy?(); return }
        let words = selectedWords
        guard words != nil else { return }
        let carried = carry?(selectedRange())
        super.copy(sender)
        let hole = hands?.hole ?? selectedRange()
        breakUndoCoalescing()
        delivering(.cut) { super.insertText("", replacementRange: hole) }
        undoManager?.setActionName("Cut")
        breakUndoCoalescing()
        OwnClipboard.remember(words, as: .internalMove, carried)
    }

    override func paste(_ sender: Any?) {
        guard allowsClipboard else { onRefusedCopy?(); return }
        let board = NSPasteboard.general, isQuotation = (sender as? NSMenuItem)?.tag == Self.asQuotation
        if isQuotation, let hands, let words = board.string(forType: .string) {
            let own = OwnClipboard.current?.sourceRecordID
            return hands.pasteQuotation(words, as: own.map { .internalCopy($0) } ?? .pasteExternal)
        }
        // Words copied in the app come back exactly as they were.
        if OwnClipboard.current == nil, let hands, hands.paste(from: board) { return }
        pasting { super.paste(sender) }
    }

    /// The menu item that pastes a quotation sends the same `paste(_:)`, so macOS
    /// knows that the author asked for the clipboard.
    static let asQuotation = 5_006

    /// Words the author copied or cut in one of their own texts stay their own.
    private func pasting(_ body: () -> Void) {
        guard let own = OwnClipboard.current else { return delivering(.pasteExternal, body) }
        let length = (textStorage?.length ?? 0)
        delivering(own.originCategory == .internalMove ? .pasteInternalMove : .pasteInternalCopy, ancestry: own.sourceRecordID, body)
        if (textStorage?.length ?? 0) != length { OwnClipboard.wasPasted() }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        // A drop is an observed cause. The private lineage marker only decides
        // whether it also carries real in-document ancestry, never the text.
        if let hands, isPicture(sender) {
            hands.onPictures?(Hands.pictures(on: sender.draggingPasteboard), characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil)))
            return true
        }
        return delivering(.drop) { super.performDragOperation(sender) }
    }

    private func isPicture(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingSource as? NSView !== self && sender.draggingPasteboard.string(forType: .string) == nil && !Hands.pictures(on: sender.draggingPasteboard).isEmpty
    }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + Hands.pictureTypes }
    /// Asked with every step of the mouse, so the answer of the first is kept.
    private var dragsPicture = false
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragsPicture = isPicture(sender)
        let usual = super.draggingEntered(sender)
        return dragsPicture ? .copy : usual
    }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let usual = super.draggingUpdated(sender)
        return dragsPicture ? .copy : usual
    }

    private var selectedWords: Data? {
        let range = selectedRange()
        guard range.length > 0, let text = textStorage?.mutableString, NSMaxRange(range) <= text.length else { return nil }
        return Data(text.substring(with: range).utf8)
    }
}

/// What the author last copied or cut in one of their own texts. It counts until
/// anything else reaches the clipboard, in this app or another.
@MainActor
enum OwnClipboard {
    private static var token: AncestryToken?
    private static var changeCount = 0
    /// Where the words came from, for the text they are put into.
    private(set) static var carried: SourceMarks.Carried?

    static func remember(_ words: Data?, as kind: EditOriginCategory, _ marks: SourceMarks.Carried? = nil) {
        let board = NSPasteboard.general
        guard let words, let copied = board.string(forType: .string), Data(copied.utf8) == words else { return }
        let new = AncestryToken(originCategory: kind, sourceRecordID: UUID(), payloadDigest: SourceSnapshot.sha256(words))
        // Added after the copy, which clears whatever was there before.
        board.addTypes([MarkdownTextView.ancestryPasteboardType], owner: nil)
        board.setData(Data(new.id.uuidString.utf8), forType: MarkdownTextView.ancestryPasteboardType)
        token = new; carried = marks
        changeCount = board.changeCount
    }

    static var current: AncestryToken? {
        let board = NSPasteboard.general
        guard let token, board.changeCount == changeCount,
              let words = board.string(forType: .string), token.matches(payload: Data(words.utf8)) else { return nil }
        return token
    }

    /// Cut words move once. Pasted again, they are a copy.
    static func wasPasted() {
        guard let old = token, old.originCategory == .internalMove else { return }
        token = AncestryToken(id: old.id, originCategory: .internalCopy, sourceRecordID: old.sourceRecordID, payloadDigest: old.payloadDigest)
    }
}

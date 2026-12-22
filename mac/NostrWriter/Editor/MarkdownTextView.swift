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

    /// Width of the text column. The rest of the window is margin.
    var columnWidth: CGFloat = 720 { didSet { centreColumn() } }
    var onInsetChange: ((NSSize) -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        centreColumn()
    }

    private func centreColumn() {
        let inset = NSSize(width: max(28, ((frame.width - columnWidth) / 2).rounded()), height: 56)
        guard inset != textContainerInset else { return }
        textContainerInset = inset
        onInsetChange?(inset)
    }
    private(set) var pendingDelivery: Delivery = .unknown
    /// Exact bytes captured by an in-app copy/cut, used to prove an internal
    /// paste carries a real source payload rather than merely identical text.
    private var internalClipboard: AncestryToken?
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
        defer { pendingDelivery = .unknown; programmaticOrigin = nil; lastAncestryID = nil }
        return pendingDelivery
    }

    /// Declares the cause of a programmatic mutation (formatting, find/replace…).
    func setProgrammaticDelivery(_ origin: EditOrigin) {
        pendingDelivery = .programmatic
        programmaticOrigin = origin
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        if hasMarkedText() || heldComposition {
            pendingDelivery = .imeCommit
        } else if pendingDelivery == .unknown {
            // A pure native insertion at the caret is direct native input. An
            // existing programmatic cause (formatting, dictation) is preserved.
            pendingDelivery = .typed
        }
        heldComposition = false
        super.insertText(string, replacementRange: replacementRange)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        heldComposition = true
        pendingDelivery = .imeComposition
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    override func unmarkText() {
        heldComposition = false
        pendingDelivery = .imeCommit
        super.unmarkText()
    }

    override func cancelOperation(_ sender: Any?) {
        if onEscape?() == true { return }
        super.cancelOperation(sender)
    }

    /// Accepting a spelling correction is known assistance, not fresh typing.
    override func changeSpelling(_ sender: Any?) {
        pendingDelivery = .programmatic
        programmaticOrigin = .knownAssistance(.spelling)
        super.changeSpelling(sender)
    }

    /// Replace/Replace All from the native find bar are declared as
    /// find/replace, never as direct typing.
    override func performFindPanelAction(_ sender: Any?) {
        if let item = sender as? NSValidatedUserInterfaceItem,
           let action = NSTextFinder.Action(rawValue: item.tag),
           action == .replace || action == .replaceAll {
            pendingDelivery = .programmatic
            programmaticOrigin = .findReplace
        }
        super.performFindPanelAction(sender)
    }

    /// Return and Tab are typed like any other key, but AppKit does not always
    /// deliver them through `insertText`.
    override func insertNewline(_ sender: Any?) { noteTyping(); super.insertNewline(sender) }
    override func insertLineBreak(_ sender: Any?) { noteTyping(); super.insertLineBreak(sender) }
    override func insertTab(_ sender: Any?) { noteTyping(); super.insertTab(sender) }
    private func noteTyping() { if pendingDelivery == .unknown { pendingDelivery = .typed } }

    override func insertCompletion(_ word: String, forPartialWordRange charRange: NSRange, movement: Int, isFinal flag: Bool) {
        setProgrammaticDelivery(.knownAssistance(.completion))
        super.insertCompletion(word, forPartialWordRange: charRange, movement: movement, isFinal: flag)
    }

    /// Services and Paste as Plain Text arrive here without passing `paste`.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if pendingDelivery == .unknown { pendingDelivery = .pasteExternal }
        return super.readSelection(from: pboard, type: type)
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
        super.pasteAsPlainText(sender)
    }

    override func pasteAsRichText(_ sender: Any?) { pasteAsPlainText(sender) }

    override func copy(_ sender: Any?) {
        guard allowsClipboard else { onRefusedCopy?(); return }
        captureInternalPayload(kind: .internalCopy)
        super.copy(sender)
    }

    override func cut(_ sender: Any?) {
        guard allowsClipboard else { onRefusedCopy?(); return }
        captureInternalPayload(kind: .internalMove)
        pendingDelivery = .cut
        super.cut(sender)
    }

    override func paste(_ sender: Any?) {
        guard allowsClipboard else { onRefusedCopy?(); return }
        if let token = internalClipboard,
           let pasted = NSPasteboard.general.string(forType: .string),
           token.matches(payload: Data(pasted.utf8)) {
            pendingDelivery = token.originCategory == .internalMove ? .pasteInternalMove : .pasteInternalCopy
            // Carry the real copy/cut operation identity forward instead of
            // inventing a fresh one per delivery.
            lastAncestryID = token.sourceRecordID
        } else {
            pendingDelivery = .pasteExternal
            lastAncestryID = nil
        }
        internalClipboard = nil
        super.paste(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        // A drop is an observed cause. The private lineage marker only decides
        // whether it also carries real in-document ancestry, never the text.
        pendingDelivery = .drop
        return super.performDragOperation(sender)
    }

    private func captureInternalPayload(kind: EditOriginCategory) {
        let range = selectedRange()
        guard range.length > 0, let swiftRange = Range(range, in: string) else { return }
        let payload = Data(string[swiftRange].utf8)
        let token = AncestryToken(originCategory: kind, sourceRecordID: UUID(),
                                  payloadDigest: SourceSnapshot.sha256(payload))
        internalClipboard = token
        // Advertise the private marker so an in-app drag can be recognised.
        let pasteboard = NSPasteboard.general
        pasteboard.setData(Data(token.id.uuidString.utf8), forType: Self.ancestryPasteboardType)
    }
}

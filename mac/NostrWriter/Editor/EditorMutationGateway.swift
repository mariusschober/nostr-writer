import AppKit
import WriterFoundation

/// Stage 07 seam: a narrow, local policy for external (non-native-typing)
/// insertion. Stage 03 only *exposes* the seam and proves it can refuse an
/// external paste without enabling global input interception, Accessibility
/// permission or locked-session UI; the locked session itself is Stage 07.
struct WriteInputPolicy: Equatable {
    /// Native typing, IME, undo and in-app commands are always allowed. Only
    /// externally-sourced insertion (paste, drop, Services, accessibility) is
    /// governed here.
    var allowsExternalInsertion = true

    /// Whether this observed delivery is external insertion.
    static func isExternalInsertion(_ delivery: MarkdownTextView.Delivery) -> Bool {
        switch delivery {
        case .pasteExternal, .drop: true
        case .typed, .imeComposition, .imeCommit, .spellingCorrection,
             .pasteInternalCopy, .pasteInternalMove, .cut, .programmatic, .unknown: false
        }
    }

    /// Text the author did not type here: pasted, dropped, dictated, completed,
    /// replaced in bulk, or arriving on a way the app doesn't recognise.
    /// Deleting is always possible, and so is undoing.
    static func isFromOutside(_ origin: EditOrigin, replacement: String?) -> Bool {
        guard replacement?.isEmpty != true else { return false }
        return switch origin {
        case .pasteExternal, .drop, .findReplace, .externalReload, .recover, .unknown: true
        case .knownAssistance(let kind): kind != .spelling
        case .directNativeInput, .nativeIMEUpdate, .nativeIMECommit, .cut, .internalMove, .internalCopy, .undo, .redo, .formatting: false
        }
    }
}

/// The one revision/cause gateway for the live editor.
///
/// Every text mutation reaches the document through this object. It commits at
/// most one receipt for each real mutation, attaches the observed delivery cause
/// and records an honest capture gap — never a fabricated physical-typing claim —
/// when the cause or range cannot be established. It never replays a mutation
/// into the same text storage.
@MainActor
final class EditorMutationGateway {
    private unowned let document: WriterDocument
    private weak var editor: MarkdownTextView?
    private weak var page: PageStorage?
    private var pending: Pending?
    /// What the page has changed since the last revision, as the text storage
    /// reported it. While an input method composes, it covers the composition.
    private var changed: EditSpan?
    private var reports = 0
    /// Stage 07 input-policy seam. Defaults to the ordinary writing policy.
    var inputPolicy = WriteInputPolicy()
    /// Set when the policy refused an external insertion, so the UI can explain
    /// an honest gap instead of silently dropping the paste.
    private(set) var lastRefusedExternalInsertion = false

    /// Tells the author, quietly, why nothing was inserted.
    var onRefusal: (() -> Void)?

    /// Clears the refusal flag once the UI has explained it (or a policy is
    /// disengaged), so a stale refusal is never reported twice.
    func clearExternalInsertionRefusal() { lastRefusedExternalInsertion = false }

    /// Cause declared by an app command (`performProgrammatic`) that the text
    /// view does not itself know.
    private var declaredOrigin: EditOrigin?
    private var isReconciling = false

    /// What a key or a command said it was going to do.
    private struct Pending {
        let range: NSRange
        let replacement: String
        let origin: EditOrigin
        /// The last thing the page reported is what was said.
        var isConfirmed = false

        var span: EditSpan { EditSpan(range.location..<(range.location + replacement.utf16.count), delta: replacement.utf16.count - range.length) }
        func fits(_ new: Range<Int>, delta: Int) -> Bool {
            delta == replacement.utf16.count - range.length && new.lowerBound <= range.location && new.upperBound >= range.location + replacement.utf16.count
        }
    }

    init(document: WriterDocument) { self.document = document }

    func attach(_ editor: MarkdownTextView, page: PageStorage) { self.editor = editor; self.page = page }

    /// The text storage changed. Nothing is published before the change is over.
    func pageChanged(_ new: Range<Int>, delta: Int) {
        if changed == nil { changed = EditSpan(new, delta: delta); reports = 1 } else { changed?.add(new, delta: delta); reports += 1 }
        let isConfirmed = pending?.fits(new, delta: delta) == true
        pending?.isConfirmed = isConfirmed
    }

    /// Runs `body` with an explicit, declared cause so programmatic edits keep
    /// their real origin (formatting, find/replace, dictation) rather than
    /// looking typed.
    func performProgrammatic(origin: EditOrigin, _ body: () -> Void) {
        declaredOrigin = origin
        editor?.setProgrammaticDelivery(origin)
        defer { declaredOrigin = nil; editor?.forgetDelivery() }
        body()
    }

    /// Runs `body`, which puts another version of the text on the page in small
    /// changes, and commits them as one. No policy stands in its way: these are
    /// the author's own words from elsewhere.
    func takeIn(as origin: EditOrigin = .externalReload, _ body: () -> Void) {
        isReconciling = true
        body()
        isReconciling = false
        commitWhatChanged(as: origin)
    }

    /// Records the observed cause before a text change.
    @discardableResult
    func shouldChange(in range: NSRange, replacement: String?) -> Bool {
        guard !isReconciling else { return true }
        guard document.sessionSnapshot != nil else { pending = nil; return true }
        // Read the declared programmatic cause before consuming the delivery,
        // which clears both fields.
        let declaredProgrammatic = editor?.programmaticOrigin
        let ancestryID = editor?.lastAncestryID
        let delivery = editor?.consumeDelivery() ?? .unknown
        // Stage 07 seam: refuse an external insertion only when a policy is
        // actually engaged. The ordinary writing policy allows it, so normal
        // pasting and dropping are unchanged.
        let origin = origin(for: delivery, declaredProgrammatic: declaredProgrammatic, ancestryID: ancestryID)
        if !inputPolicy.allowsExternalInsertion,
           WriteInputPolicy.isExternalInsertion(delivery) || WriteInputPolicy.isFromOutside(origin, replacement: replacement) {
            lastRefusedExternalInsertion = true
            pending = nil
            onRefusal?()
            return false
        }
        guard let replacement else {
            // A represented-object replacement (e.g. a deleted attachment) has
            // no text payload; treat it as an observed deletion.
            pending = nil
            return true
        }
        pending = Pending(range: range, replacement: replacement, origin: origin)
        return true
    }

    /// Commits exactly one receipt for the mutation that just happened.
    ///
    /// What the storage reported is the edit. Its cause is the one that was
    /// announced, if the report confirms the announcement; otherwise the cause is
    /// the one a command declared, or an honest gap.
    func didChange() {
        // Intermediate input-method composition is not a committed edit.
        guard !isReconciling, let editor, !editor.hasMarkedText() else { return }
        guard let changed else { pending = nil; return }
        let said = pending
        if let said, said.isConfirmed, reports == 1, commit(said.span, as: said.origin, isPrediction: true) { return }
        let origin: EditOrigin = if let said, Self.isCertain(said) { said.origin } else { undoing ?? declaredOrigin ?? .unknown }
        commit(changed, as: origin)
    }

    /// Whether a cause covers more than the one range it was announced for: a
    /// composition consists of several, and so do undoing and replacing everywhere.
    private static func isCertain(_ said: Pending) -> Bool {
        switch said.origin {
        case .undo, .redo, .findReplace: true
        case .nativeIMECommit, .nativeIMEUpdate: said.isConfirmed
        default: false
        }
    }

    /// Reconciles the document with the page after a change that came without a
    /// callback of the text view, such as undo through the undo manager.
    func commitWhatChanged(as origin: EditOrigin) {
        guard let changed else { pending = nil; return }
        commit(changed, as: origin)
    }

    /// Publishes one stretch of the page as the next revision.
    /// - Parameter isPrediction: only if the page confirms it; false if it doesn't.
    @discardableResult
    private func commit(_ span: EditSpan, as origin: EditOrigin, isPrediction: Bool = false) -> Bool {
        guard let source = document.sessionSnapshot, let page else { return false }
        let edit = edit(span, of: page, since: source)
        if isPrediction, edit == nil { return false }
        changed = nil; pending = nil; reports = 0
        guard let (range, words) = edit else { takeWholePage(cause: origin); return true }
        // The same letters again are no edit.
        guard source.utf8[range.lowerBound..<range.upperBound] != words else { return true }
        publish(range, words, as: origin)
        return true
    }

    /// The bytes of a stretch before and after, or nil if the paragraphs around
    /// it would then not read as they do on the page.
    private func edit(_ span: EditSpan, of page: PageStorage, since source: SourceSnapshot) -> (ByteRange, Data)? {
        let facts = page.facts
        guard span.start <= span.newEnd, span.newEnd <= facts.utf16, let lower = page.byte(at: span.start), let end = page.byte(at: span.newEnd) else { return nil }
        // Behind the stretch nothing changed, so the old end is as far from the end.
        let upper = source.byteCount - (facts.utf8 - end)
        guard lower <= upper, let range = try? ByteRange(lowerBound: lower, upperBound: upper) else { return nil }
        let words = NativeText.utf8(of: page.read(span.start..<span.newEnd))
        let (_, first) = facts.place(span.start), (last, lastStart) = facts.place(span.newEnd)
        let stop = lastStart + facts.paragraphs[last].utf16
        let around = NativeText.utf8(of: page.read(first..<stop))
        guard let from = page.byte(at: first), around.count - (lower - from) - words.count >= 0 else { return nil }
        let rest = around.count - (lower - from) - words.count
        guard upper + rest <= source.byteCount,
              source.utf8[from..<lower] + words + source.utf8[upper..<(upper + rest)] == around else { return nil }
        return (range, words)
    }

    private func publish(_ range: ByteRange, _ words: Data, as origin: EditOrigin) {
        guard let source = document.sessionSnapshot else { return }
        do {
            try document.applyObserved(EditCommand(id: UUID(), expectedRevision: source.revision, range: range, replacement: words,
                                                   origin: origin, undoGroup: UUID()), capture: capture(for: origin))
        } catch {
            // The live editor no longer matches the session; reload the exact
            // source rather than persist an unverified buffer.
            isReconciling = true
            editor?.string = String(decoding: source.utf8, as: UTF8.self)
            isReconciling = false
            changed = nil
            document.refreshWindows()
        }
    }

    // MARK: The whole page

    /// The page is right, whatever the revision says.
    private func takeWholePage(cause: EditOrigin) {
        guard let page, let source = document.sessionSnapshot, let range = try? ByteRange(lowerBound: 0, upperBound: source.byteCount) else { return }
        let live = NativeText.utf8(of: page.read(0..<page.length))
        if live != source.utf8 { publish(range, live, as: cause) }
    }

    /// Compares the whole page with the revision about to be written, away from
    /// the keyboard. They have never differed; if they ever do, the page wins.
    func checkWholePage() async {
        guard let editor, let page, !editor.hasMarkedText(), changed == nil, let source = document.sessionSnapshot else { return }
        let letters = page.read(0..<page.length)
        let isSame = await Task.detached { NativeText.utf8(of: letters) == source.utf8 }.value
        guard !isSame, !editor.hasMarkedText(), changed == nil, document.sessionSnapshot == source else { return }
        takeWholePage(cause: .unknown)
        assertionFailure("The page and its revision were not the same")
    }

    /// What the undo manager is doing at this moment.
    private var undoing: EditOrigin? {
        guard let undo = document.undoManager else { return nil }
        return undo.isUndoing ? .undo(UUID()) : undo.isRedoing ? .redo(UUID()) : nil
    }

    /// An explained cause is descriptive; anything else is an honest gap.
    private func capture(for origin: EditOrigin) -> CaptureCompleteness {
        origin.category.isExplained ? .descriptiveOnly : .gap(CaptureGapReason.opaqueInput.rawValue)
    }

    /// Maps an observed delivery to its honest cause. Internal so the
    /// classification table can be verified deterministically without driving
    /// every native input path through a real window.
    func origin(for delivery: MarkdownTextView.Delivery, declaredProgrammatic: EditOrigin?,
                ancestryID: UUID? = nil) -> EditOrigin {
        // Native undo/redo are observed from the actual undo manager state, so
        // a real undo is never recorded as an opaque mutation.
        if let undoing { return undoing }
        switch delivery {
        case .typed: return .directNativeInput
        case .imeComposition: return .nativeIMEUpdate
        case .imeCommit: return .nativeIMECommit
        case .spellingCorrection: return .knownAssistance(.spelling)
        case .pasteExternal: return .pasteExternal
        // Ancestry is only claimed with the token captured by the real in-app
        // copy/cut. Without it the change is an honest gap, never invented
        // lineage.
        case .pasteInternalCopy: return ancestryID.map { .internalCopy($0) } ?? .unknown
        case .pasteInternalMove: return ancestryID.map { .internalMove($0) } ?? .unknown
        case .cut: return .cut
        case .drop: return .drop
        case .programmatic: return declaredProgrammatic ?? declaredOrigin ?? .unknown
        case .unknown: return declaredOrigin ?? .unknown
        }
    }
}

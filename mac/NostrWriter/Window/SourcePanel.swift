import AppKit
import SwiftUI
import WriterFoundation

/// Where a passage came from, and what is kept of how the text was written.
/// A small panel beside the page until both find their place in Revise.
@MainActor
final class SourcePanel {
    private let model = EditorInspectorModel()
    private var panel: NSPanel?
    private weak var page: PageController?
    var isShown: Bool { panel?.isVisible == true }

    init() {
        model.onDeleteHistory = { [weak self] in self?.confirmDeleteLocalHistory() }
        model.onTogglePause = { [weak self] in
            guard let self, let document = page?.writerDocument else { return }
            if case .paused = document.recordingState { document.resumeRecording() } else { document.stopRecording(pausing: true) }
            refresh()
        }
        model.onExportRecord = { [weak self] in self?.page?.writerDocument.exportWritingRecord(nil) }
        model.onRemoveAnnotation = { [weak self] id in self?.page?.writerDocument.removeAnnotation(id); self?.refresh() }
        model.onToggleDictation = { [weak self] in self?.page?.toggleDictation(nil); self?.refresh() }
        model.onMarkSource = { [weak self] kind, description, url in self?.mark(kind, description, url) }
    }

    func use(_ page: PageController) { self.page = page; refresh() }

    func show(beside window: NSWindow) {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 520), styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
            panel.title = "Where It Came From"; panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = true
            let host = NSHostingController(rootView: EditorInspectorView(model: model))
            host.sizingOptions = []
            panel.contentViewController = host
            panel.setContentSize(NSSize(width: 320, height: 520))
            self.panel = panel
        }
        guard let panel else { return }
        if !panel.isVisible {
            let room = window.screen?.visibleFrame ?? window.frame
            panel.setFrameOrigin(NSPoint(x: min(window.frame.maxX - 340, room.maxX - 340), y: max(room.minY, window.frame.midY - 260)))
        }
        model.notice = "Select a passage, choose a category, describe the source, then mark it."
        panel.orderFront(nil)
        refresh()
    }

    func close() { panel?.orderOut(nil) }

    func refresh() {
        guard isShown, let document = page?.writerDocument else { return }
        (model.recording, model.recordingDetail) = switch document.recordingState {
        case .off: ("Recording off", "No detailed revisions or deleted text are stored.")
        case .observing: ("Recording on", "Detailed revisions are stored encrypted on this Mac until you delete them.")
        case .paused: ("Recording paused", "Earlier history is preserved; new detail is not recorded.")
        case .pausedLimit: ("Recording paused", "Detailed history reached its limit. Your writing is unaffected.")
        case .gap(let reason): ("Recording gap", "Detail is not continuous (\(reason)). Your writing is unchanged.")
        }
        if let problem = document.historyError { model.notice = problem }
        let state = document.recordingState
        model.isPaused = state == .paused
        model.canPause = state == .paused || state == .observing
        model.dictation = switch page?.dictation.state ?? .idle {
        case .idle: "Off"
        case .listening: "Listening — speak now"
        case .unavailable(let reason), .denied(let reason): reason
        }
        model.annotations = document.annotations.map { annotation in
            EditorInspectorModel.AnnotationRow(id: annotation.id, title: annotation.description,
                detail: "\(annotation.kind.rawValue.capitalized) · bytes \(annotation.range.lowerBound)–\(annotation.range.upperBound)", isStale: annotation.isStale)
        }
        selectionChanged()
    }

    func selectionChanged() {
        guard isShown, let editor = page?.editor, let text = editor.textStorage?.mutableString else { return }
        let selection = editor.selectedRange(), hasSelection = selection.length > 0 && NSMaxRange(selection) <= text.length
        model.selectedText = hasSelection ? text.substring(with: selection) : ""
        model.canAnnotate = hasSelection && page?.writerDocument.sessionSnapshot != nil
    }

    private func mark(_ kind: AnnotationKind, _ description: String, _ url: String?) {
        guard let page, let snapshot = page.writerDocument.sessionSnapshot else { return }
        let selection = page.editor.selectedRange()
        guard selection.length > 0, let range = try? snapshot.byteRange(for: NativeRange(location: selection.location, length: selection.length)) else {
            model.notice = "Select a passage first."
            return
        }
        page.writerDocument.addAnnotation(kind: kind, range: range, description: description, url: url)
        model.annotationDescription = ""; model.annotationURL = ""
        model.notice = "Marked the selected passage as \(kind.rawValue)."
        refresh()
    }

    /// Destruction stays honest: the owner sees exactly what is and is not
    /// removed before any history is deleted. Deletion is never one-click.
    private func confirmDeleteLocalHistory() {
        guard let window = page?.window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete this document's detailed writing history?"
        alert.informativeText = """
        This permanently removes the recorded detailed history for this document, \
        including deleted text and timing.

        Your document and its earlier versions are not deleted. Deleting history \
        cannot recall a writing record you already exported or erase backups.
        """
        alert.addButton(withTitle: "Delete History")
        alert.addButton(withTitle: "Cancel")
        let document = page?.writerDocument
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { await document?.deleteLocalHistory(); self?.refresh() }
        }
    }
}

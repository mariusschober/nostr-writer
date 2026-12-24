import AppKit
import SwiftUI

/// A few lines to write on, in the draft's face and with its caret. Nobody
/// writes here but the author.
struct WordField: NSViewRepresentable {
    @Binding var text: String
    var size: CGFloat = 21, line: CGFloat = 34
    var isEditable = true
    /// Changes whenever the keys should come here.
    var turn = 0
    var label = "Your words"
    /// Return alone sends too.
    var sendsOnReturn = false
    var onSend: () -> Void = {}
    var onEscape: () -> Void = {}

    final class Field: NSTextView {
        var onSend: (() -> Void)?, onEscape: (() -> Void)?, sendsOnReturn = false, turn = -1

        static func make() -> Field {
            let storage = NSTextStorage(), layout = NSLayoutManager(), room = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
            storage.addLayoutManager(layout); layout.addTextContainer(room)
            room.lineFragmentPadding = 0; room.widthTracksTextView = true
            let view = Field(frame: .zero, textContainer: room)
            view.drawsBackground = false; view.isRichText = false; view.textContainerInset = .zero; view.insertionPointColor = WriterColor.caret; view.allowsUndo = true
            view.isAutomaticTextReplacementEnabled = false; view.isAutomaticSpellingCorrectionEnabled = false; view.isAutomaticTextCompletionEnabled = false
            view.isAutomaticQuoteSubstitutionEnabled = false; view.isAutomaticDashSubstitutionEnabled = false; view.isContinuousSpellCheckingEnabled = false
            if #available(macOS 15.0, *) { view.writingToolsBehavior = .none }
            view.inlinePredictionType = .no
            view.selectedTextAttributes = [.backgroundColor: WriterColor.select]
            view.isVerticallyResizable = false
            return view
        }

        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if isEditable { window?.makeFirstResponder(self) } }
        override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self, event.charactersIgnoringModifiers == "\r", event.modifierFlags.contains(.command) else { return super.performKeyEquivalent(with: event) }
            onSend?()
            return true
        }
        override func doCommand(by selector: Selector) {
            switch selector {
            case #selector(NSResponder.cancelOperation(_:)): onEscape?()
            case #selector(NSResponder.insertNewline(_:)) where sendsOnReturn && !hasMarkedText(): onSend?()
            default: super.doCommand(by: selector)
            }
        }

        func height(in width: CGFloat) -> CGFloat {
            guard let layoutManager, let textContainer else { return 0 }
            textContainer.size.width = width
            layoutManager.ensureLayout(for: textContainer)
            return max(layoutManager.usedRect(for: textContainer).height, layoutManager.extraLineFragmentRect.maxY).rounded(.up)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: WordField
        init(_ parent: WordField) { self.parent = parent }
        func textDidChange(_ note: Notification) {
            guard let view = note.object as? Field else { return }
            parent.text = view.string
            view.invalidateIntrinsicContentSize()
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    private var look: [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle(), font = WritePreferences.shared.face.font(.init(size: size))
        style.minimumLineHeight = line; style.maximumLineHeight = line
        return [.font: font, .foregroundColor: WriterColor.ink, .paragraphStyle: style, .baselineOffset: max(0, (line - (font.ascender - font.descender)) / 2)]
    }

    func makeNSView(context: Context) -> Field {
        let view = Field.make()
        view.delegate = context.coordinator
        view.setAccessibilityLabel(label)
        view.typingAttributes = look
        return view
    }

    func updateNSView(_ view: Field, context: Context) {
        context.coordinator.parent = self
        view.onSend = onSend; view.onEscape = onEscape; view.sendsOnReturn = sendsOnReturn; view.isEditable = isEditable
        if view.string != text { view.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: look)); view.typingAttributes = look }
        if view.turn != turn { view.turn = turn; DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Field, context: Context) -> CGSize? {
        let width = proposal.width ?? 200
        guard width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: max(line, nsView.height(in: width)))
    }
}

/// The words that are only a button.
struct WordButton: View {
    let title: String
    var isStrong = false
    var size: CGFloat = 13
    let act: () -> Void
    init(_ title: String, isStrong: Bool = false, size: CGFloat = 13, act: @escaping () -> Void) { self.title = title; self.isStrong = isStrong; self.size = size; self.act = act }
    var body: some View {
        Button(action: act) { Text(title).font(.system(size: size, weight: isStrong ? .semibold : .regular)).foregroundStyle(Color(nsColor: isStrong ? WriterColor.ink : WriterColor.quiet)).contentShape(.rect) }
            .buttonStyle(.plain)
    }
}

/// The line that fills while something can still be taken back.
struct SoonLine: View {
    let began: Date, seconds: Double
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { time in
            let gone = min(1, max(0, time.date.timeIntervalSince(began) / seconds)), left = max(1, Int((seconds * (1 - gone)).rounded(.up)))
            HStack(spacing: 10) {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(nsColor: WriterColor.line))
                    Capsule().fill(Color(nsColor: WriterColor.caret)).frame(width: 120 * gone)
                }.frame(width: 120, height: 2).accessibilityHidden(true)
                Text("Goes out in \(left) \(left == 1 ? "second" : "seconds")").font(.system(size: 13 * Around.scale).monospacedDigit()).foregroundStyle(Color(nsColor: WriterColor.ink)).fixedSize()
            }
        }
    }
}

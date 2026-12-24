import AppKit
import SwiftUI
import WriterFoundation

/// The passages that lie beside a text, in its right margin.
@MainActor
final class AsideList: NSView {
    private let page: PageController
    private var chosen = 0
    private let host = NSHostingView<AnyView>.laid(AnyView(EmptyView()), label: "Passages set aside")
    var onClose: (() -> Void)?
    var isRaised = false { didSet { write() } }
    private var passages: [SetAside.Passage] { page.writerDocument.aside.passages }

    init(page: PageController) {
        self.page = page
        super.init(frame: .zero)
        addSubview(host)
        write()
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var fittingSize: NSSize { host.fittingSize }
    override func layout() { super.layout(); host.frame = bounds }
    override func becomeFirstResponder() -> Bool { write(true); return true }
    override func resignFirstResponder() -> Bool { write(false); return true }

    func write(_ isActive: Bool? = nil) {
        let isActive = isActive ?? (window?.firstResponder === self), passages = passages, face = WritePreferences.shared.face, now = Date()
        chosen = min(chosen, max(0, passages.count - 1))
        host.rootView = AnyView(InMargin(isRaised: isRaised) {
            VStack(alignment: .leading, spacing: 0) {
                if passages.isEmpty { Text("Nothing is set aside. ⌥⌘X lays a sentence here.").font(.system(size: 13 * Around.scale)).foregroundStyle(.quiet) }
                ForEach(Array(passages.enumerated()), id: \.element.id) { place, one in
                    VStack(alignment: .leading, spacing: 4) {
                        if place > 0 { Rectangle().fill(Color(nsColor: WriterColor.line)).frame(height: 1).padding(.bottom, 8) }
                        Text(one.text.trimmingCharacters(in: .whitespacesAndNewlines)).font(Font(face.font(.init(size: 15)))).lineSpacing(4).lineLimit(4).foregroundStyle(Color(nsColor: WriterColor.ink))
                        Text(Self.when(one, now)).font(.system(size: 12.5 * Around.scale)).foregroundStyle(.quiet)
                    }
                    .padding(.horizontal, 6).padding(.bottom, 10)
                    .background(isActive && place == self.chosen ? Color(nsColor: WriterColor.mark) : .clear, in: .rect(cornerRadius: 6))
                    .contentShape(.rect).onTapGesture { [weak self] in self?.put(one, whereItWas: false) }
                    .draggable(one.text)
                    .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                }
            }.frame(width: 224, alignment: .leading)
        })
        superview?.needsLayout = true
    }

    static func when(_ one: SetAside.Passage, _ now: Date, calendar: Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970: one.when), time = SourceText.time(date, now, calendar)
        return (one.how == .parked ? "parked " : "cut ") + (time.hasPrefix("Today") ? "today" : time.hasPrefix("Yesterday") ? "yesterday" : time)
    }

    override func keyDown(with event: NSEvent) {
        let all = passages, isBack = event.modifierFlags.contains(.option)
        switch Int(event.keyCode) {
        case 125: chosen = min(chosen + 1, max(0, all.count - 1)); write()
        case 126: chosen = max(0, chosen - 1); write()
        case 36, 76: if all.indices.contains(chosen) { put(all[chosen], whereItWas: isBack) }
        case 51, 117: if all.indices.contains(chosen) { throwAway(all[chosen], at: chosen) }
        case 53: onClose?()
        default:
            // Any other key wants to write.
            onClose?()
            page.editor.keyDown(with: event)
        }
    }

    func put(_ one: SetAside.Passage, whereItWas: Bool) {
        let editor = page.editor, length = page.text.length
        if whereItWas {
            guard let place = SetAside.place(of: one, in: page.text.read(0..<length)) else { page.writerDocument.notice = PageNotice(text: "The sentence before it is gone. Return puts it at the caret."); return }
            editor.setSelectedRange(NSRange(location: place, length: 0))
        }
        let caret = editor.selectedRange(), before = caret.location > 0 ? page.text.read((caret.location - 1)..<caret.location).first : 10
        let after = NSMaxRange(caret) < length ? page.text.read(NSMaxRange(caret)..<(NSMaxRange(caret) + 1)).first : 10
        let words = one.text.trimmingCharacters(in: .whitespacesAndNewlines)
        func isBlank(_ one: UInt16?) -> Bool { [10, 13, 32].contains(one ?? 10) }
        let whole = (isBlank(before) ? "" : " ") + words + (isBlank(after) ? "" : " "), end = caret.location + whole.utf16.count
        page.hands.make(TextMove(range: caret.location..<NSMaxRange(caret), replacement: whole, selection: end..<end, name: "Put Passage In", cause: .moving))
        page.window?.makeFirstResponder(editor)
    }

    private func throwAway(_ one: SetAside.Passage, at place: Int) {
        let document = page.writerDocument
        document.changeAside { $0.take(one.id) }
        document.undoManager?.registerUndo(withTarget: document) { document in MainActor.assumeIsolated { document.changeAside { $0.putBack(one, at: place) } } }
        document.undoManager?.setActionName("Throw Passage Away")
        write()
    }
}

/// A passage from elsewhere waits in the text while the author says it anew.
@MainActor
final class OwnWords {
    private let page: PageController
    private(set) var passage: Range<Int>
    var onChange: (() -> Void)?

    init(page: PageController, passage: Range<Int>) {
        (self.page, self.passage) = (page, passage)
        paint()
        page.editor.setSelectedRange(NSRange(location: passage.upperBound, length: 0))
        page.window?.makeFirstResponder(page.editor)
    }

    private func paint() { page.look.paint([.init(range: passage, colour: page.look.paper.second, strength: 0.75)]) }

    func edited(_ span: EditSpan) -> Bool {
        // What is typed right behind it doesn't belong to it.
        guard let new = span.moves(passage) else { leave(); return false }
        passage = new; paint()
        return true
    }

    func leave() { page.look.paint([]) }

    /// The passage goes and lies beside the text.
    func finish() {
        page.look.paint([])
        page.setAside(passage)
    }
}

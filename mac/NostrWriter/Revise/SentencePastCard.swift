import AppKit
import SwiftUI
import WriterFoundation

/// Every earlier wording of one sentence, over its paragraph. The text isn't
/// touched before Return.
@MainActor
final class SentencePastCard: NSView {
    private let page: PageController
    private(set) var past: SentencePast
    private(set) var chosen = 0
    private let range: Range<Int>
    private var waiting: [Int64] = [], working: Task<Void, Never>?
    private let host = NSHostingView<AnyView>.laid(AnyView(EmptyView()), label: "The past of this sentence")
    var onClose: (() -> Void)?

    init?(page: PageController) {
        let letters = page.text.read(0..<page.text.length), place = page.editor.selectedRange().location
        guard let past = SentencePast(of: place, in: letters, now: Date().timeIntervalSince1970), let range = SentencePast.range(of: place, in: letters) else { return nil }
        (self.page, self.past, self.range) = (page, past, range)
        super.init(frame: .zero)
        addSubview(host)
        write()
        look()
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        let editor = page.editor, width = min(bounds.width - 32, editor.column + 64)
        host.frame.size.width = width
        let size = host.fittingSize, y = editor.lines(of: range.lowerBound..<(range.lowerBound + 1)).first.map { convert(NSPoint(x: 0, y: $0.rect.minY), from: editor).y } ?? 200
        host.frame = NSRect(x: ((bounds.width - width) / 2).rounded(), y: min(max(60, y - 24), max(60, bounds.height - size.height - 24)), width: width, height: min(size.height, bounds.height - 80))
    }

    /// Goes back until there is one wording more than is shown.
    private func look() {
        guard working == nil, !past.isFinished else { return }
        let document = page.writerDocument, wanted = chosen + 2, isFirst = waiting.isEmpty
        working = Task { [weak self] in
            await document.awaitNumber()
            let number = document.documentID.rawValue
            if isFirst { let all = await document.desk.versions.versions(of: number); self?.waiting = all.reversed().map(\.id); self?.times = Dictionary(all.map { ($0.id, $0.madeAt) }, uniquingKeysWith: { $1 }) }
            while let self, !Task.isCancelled, !past.isFinished, past.wordings.count <= wanted, let id = waiting.first {
                waiting.removeFirst()
                guard let text = await document.desk.versions.text(of: id, in: number) else { continue }
                let before = past, time = times[id] ?? 0
                past = await Task.detached { var one = before; one.look(at: Array(String(decoding: text, as: UTF8.self).utf16), from: time); return one }.value
            }
            guard let self else { return }
            working = nil
            isAtEnd = past.isFinished || waiting.isEmpty
            write()
        }
    }
    private var times: [Int64: Double] = [:], isAtEnd = false

    private func write() {
        let face = WritePreferences.shared.face, rows = past.wordings.enumerated().map { place, one in
            (place == 0 ? "now" : { let time = SourceText.time(Date(timeIntervalSince1970: one.at), Date()); return time.prefix(1).lowercased() + time.dropFirst() }(), String(decoding: one.words, as: UTF16.self))
        }
        let chosen = chosen, isAlone = isAtEnd && rows.count == 1
        host.rootView = AnyView(VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { place, row in
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(row.0).font(.system(size: 12.5 * Around.scale, weight: place == chosen ? .semibold : .regular)).foregroundStyle(Color(nsColor: place == chosen ? WriterColor.ink : WriterColor.quiet)).frame(width: 112, alignment: .leading)
                    Text(row.1).font(Font(face.font(.init(size: 18)))).lineSpacing(6).foregroundStyle(Color(nsColor: place == chosen ? WriterColor.ink : WriterColor.quiet)).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 5).contentShape(.rect).onTapGesture { [weak self] in self?.choose(place) }
                .accessibilityElement(children: .combine).accessibilityAddTraits(place == chosen ? .isSelected : [])
            }
            if isAlone { Text("This sentence has always been so.").font(.system(size: 13 * Around.scale)).foregroundStyle(.quiet).padding(.top, 6) }
        }
        .padding(24).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: WriterColor.raise), in: .rect(cornerRadius: 12))
        .shadow(color: Color(nsColor: WriterColor.ink).opacity(0.14), radius: 20, y: 12))
        needsLayout = true
    }

    func choose(_ place: Int) {
        chosen = min(max(0, place), past.wordings.count - 1)
        write(); look()
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 126: choose(chosen - 1)
        case 125: choose(chosen + 1)
        case 36, 76: keep()
        case 53: onClose?()
        default: NSSound.beep()
        }
    }
    /// ⌥⌘↑ goes back in time, ⌥⌘↓ forward again.
    func step(_ by: Int) { choose(chosen + by) }

    private func keep() {
        let words = past.wordings[chosen].words
        if chosen > 0 {
            let end = range.lowerBound + words.count
            page.writerDocument.puttingBack { page.hands.make(TextMove(range: range, replacement: String(decoding: words, as: UTF16.self), selection: end..<end, name: "Earlier Wording", cause: .formatting), as: .recover) }
        }
        onClose?()
    }
    override func mouseDown(with event: NSEvent) { onClose?() }
    override func removeFromSuperview() { working?.cancel(); super.removeFromSuperview() }
}

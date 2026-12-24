import AppKit
import SwiftUI

/// What stands level with a line of the text: notes on its right, a word on its
/// left. Clicks between them reach the page.
@MainActor
final class BesideView: NSView {
    struct Piece {
        let id: String
        let view: NSView
        /// The middle of the line it belongs to, in this view.
        var middle: CGFloat
        var isLeft = false
    }
    private var pieces: [Piece] = []
    var column: ClosedRange<CGFloat> = 280...960
    var isNarrow = false
    /// Notes begin below this.
    var floor: CGFloat = 0
    /// Stands at its place and doesn't move with the text.
    var rail: NSView? { didSet { if oldValue !== rail { oldValue?.removeFromSuperview(); if let rail { addSubview(rail) } }; needsLayout = true } }

    /// From top to bottom, for the keyboard.
    var inOrder: [NSView] { pieces.filter { !$0.view.isHidden }.sorted { $0.middle < $1.middle }.map(\.view) + (rail.map { [$0] } ?? []) }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { let found = super.hitTest(point); return found === self ? nil : found }

    func show(_ new: [Piece]) {
        let kept = Set(new.map { ObjectIdentifier($0.view) })
        for one in pieces where !kept.contains(ObjectIdentifier(one.view)) { one.view.removeFromSuperview() }
        for one in new where one.view.superview !== self { addSubview(one.view) }
        pieces = new
        place()
    }

    /// Where two notes would touch, the lower one moves down.
    func place() {
        if let rail {
            let size = rail.fittingSize
            rail.frame = NSRect(x: isNarrow ? bounds.width - size.width - 16 : column.upperBound + 32, y: isNarrow ? 64 : 128, width: size.width, height: min(size.height, bounds.height - 168))
        }
        var end = floor > 0 ? floor : -CGFloat.infinity
        for one in pieces.sorted(by: { $0.middle < $1.middle }) {
            let size = one.view.fittingSize
            if one.isLeft {
                one.view.frame = NSRect(x: max(min(6, column.lowerBound - 6 - size.width), column.lowerBound - 24 - size.width), y: one.middle - size.height / 2, width: size.width, height: size.height)
                one.view.isHidden = one.middle < 60
                continue
            }
            let wanted = one.middle - (isNarrow ? 26 : 10), y = max(wanted, end + 18)
            one.view.isHidden = wanted < 56 || y > bounds.height - 44
            guard !one.view.isHidden else { continue }
            one.view.frame = NSRect(x: isNarrow ? bounds.width - size.width - 16 : column.upperBound + 32, y: y, width: size.width, height: size.height)
            end = y + size.height
        }
    }
    override func layout() { super.layout(); place() }
}

/// One note, with what can be done about it while it is chosen.
struct LensNote: View {
    struct Action: Identifiable { let title: String, isStrong: Bool, act: @MainActor () -> Void; var id: String { title } }
    let title: String
    let text: String
    var titleColour = WriterColor.ink
    var isChosen = false
    var isStacked = false
    var actions: [Action] = []
    var onChoose: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(isChosen || !text.isEmpty ? .semibold : .medium).foregroundStyle(Color(nsColor: titleColour)).lineLimit(2)
            if !text.isEmpty { Text(text).foregroundStyle(.quiet).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
            if !actions.isEmpty {
                (isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 14))) {
                    ForEach(actions) { one in
                        Button(one.title) { one.act() }.buttonStyle(.plain).fontWeight(one.isStrong ? .semibold : .regular)
                            .foregroundStyle(Color(nsColor: one.isStrong ? WriterColor.ink : WriterColor.quiet))
                    }
                }.padding(.top, 3)
            }
        }
        .font(.system(size: 13 * Around.scale)).frame(width: 224, alignment: .leading)
        .contentShape(.rect).onTapGesture { onChoose() }
        .accessibilityElement(children: .contain).accessibilityLabel("Note").accessibilityAddTraits(isChosen ? .isSelected : [])
        .accessibilityAction { onChoose() }
    }
}

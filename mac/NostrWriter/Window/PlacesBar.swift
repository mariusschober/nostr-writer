import AppKit
import WriterFoundation

/// Three places around the same text.
enum WriterPlace: String, CaseIterable {
    case write, revise, publish

    var name: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    var key: String { switch self { case .write: "1"; case .revise: "2"; case .publish: "3" } }
}

/// Words in a row, each as wide as it is. Laid out by hand, because a stack
/// cuts its first word when the letters grow.
@MainActor
class WordRow: NSView {
    let spacing: CGFloat
    private(set) var views: [NSView] = []

    init(spacing: CGFloat) { self.spacing = spacing; super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    func set(_ new: [NSView]) { views = new; for one in new { addSubview(one) } }
    private var widths: [CGFloat] { views.map { $0.intrinsicContentSize.width.rounded(.up) } }
    var width: CGFloat { widths.reduce(0, +) + spacing * CGFloat(max(0, views.count - 1)) }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        for (one, width) in zip(views, widths) { one.frame = NSRect(x: x, y: 0, width: width, height: bounds.height); x += width + spacing }
    }
}

/// Write, Revise, Publish. The chosen one stands behind a small keyhole.
@MainActor
final class PlacesBar: WordRow {
    static let height: CGFloat = 28
    var onChoice: ((WriterPlace) -> Void)?
    /// Nil while something else stands in front of the page.
    private(set) var chosen: WriterPlace? = .write
    private var buttons: [NSButton] = []

    init() {
        super.init(spacing: 26)
        for place in WriterPlace.allCases {
            let button = PaperButton(title: place.name, target: self, action: #selector(choose(_:)))
            button.isBordered = false; button.setButtonType(.momentaryChange)
            button.imagePosition = .imageLeading; button.imageHugsTitle = true
            button.identifier = NSUserInterfaceItemIdentifier(place.rawValue)
            button.setAccessibilityIdentifier("place-\(place.rawValue)")
            button.setAccessibilityRole(.radioButton)
            button.toolTip = "⌘\(place.key)"
            buttons.append(button)
        }
        set(buttons)
        setAccessibilityRole(.radioGroup); setAccessibilityLabel("Place")
        dress()
    }
    required init?(coder: NSCoder) { nil }

    func show(_ place: WriterPlace?) { chosen = place; dress() }

    /// Also after the paper has changed.
    func dress() {
        // The row gets wider or narrower with it.
        needsLayout = true; superview?.needsLayout = true
        for (button, place) in zip(buttons, WriterPlace.allCases) {
            let isChosen = place == chosen
            button.attributedTitle = NSAttributedString(string: place.name, attributes: [
                .font: NSFont.systemFont(ofSize: 13 * Around.scale, weight: isChosen ? .semibold : .medium),
                .foregroundColor: isChosen ? WriterColor.ink : WriterColor.quiet
            ])
            button.image = isChosen ? Self.keyhole : nil
            button.setAccessibilityValue(isChosen)
        }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); dress() }

    @objc private func choose(_ sender: NSButton) {
        guard let place = sender.identifier.flatMap({ WriterPlace(rawValue: $0.rawValue) }) else { return }
        onChoice?(place)
    }

    /// Drawn anew at each use, so that it follows the paper.
    private static var keyhole: NSImage {
        // Two points of air on the right belong to the picture; the button adds the rest.
        let image = NSImage(size: NSSize(width: 7.6, height: 9), flipped: true) { _ in
            WriterColor.caret.setFill()
            let hole = NSBezierPath()
            hole.appendArc(withCenter: NSPoint(x: 31, y: 31), radius: 31, startAngle: 0, endAngle: 360)
            hole.move(to: NSPoint(x: 16, y: 54)); hole.line(to: NSPoint(x: 46, y: 54))
            hole.line(to: NSPoint(x: 54, y: 100)); hole.line(to: NSPoint(x: 8, y: 100)); hole.close()
            hole.transform(using: AffineTransform(scaleByX: 5.6 / 62, byY: 0.09))
            hole.windingRule = .nonZero
            hole.fill()
            return true
        }
        image.accessibilityDescription = nil
        return image
    }
}

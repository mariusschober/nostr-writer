import AppKit

/// Four ways to look at one's own text.
enum Lens: String, CaseIterable, Sendable {
    case rhythm, words, changes, sources
    var name: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    var next: Lens { Self.allCases[(Self.allCases.firstIndex(of: self)! + 1) % Self.allCases.count] }
}

@MainActor
final class LensBar: NSStackView {
    var onChoice: ((Lens) -> Void)?
    private var buttons: [LensButton] = []
    private(set) var chosen = Lens.rhythm

    init() {
        super.init(frame: .zero)
        orientation = .horizontal; spacing = 16; alignment = .centerY
        for lens in Lens.allCases {
            let button = LensButton(title: lens.name, target: self, action: #selector(choose(_:)))
            button.isBordered = false; button.setButtonType(.momentaryChange)
            button.identifier = NSUserInterfaceItemIdentifier(lens.rawValue)
            button.setAccessibilityIdentifier("lens-\(lens.rawValue)"); button.setAccessibilityRole(.radioButton)
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
            buttons.append(button)
        }
        setViews(buttons, in: .center)
        setAccessibilityRole(.radioGroup); setAccessibilityLabel("Ways to look at the text")
        dress()
    }
    required init?(coder: NSCoder) { nil }

    func show(_ lens: Lens) { chosen = lens; dress() }

    func dress() {
        for (button, lens) in zip(buttons, Lens.allCases) {
            let isChosen = lens == chosen
            button.attributedTitle = NSAttributedString(string: lens.name, attributes: [.font: NSFont.systemFont(ofSize: 13 * Around.scale, weight: isChosen ? .semibold : .regular), .foregroundColor: isChosen ? WriterColor.ink : WriterColor.quiet])
            button.isChosen = isChosen
            button.setAccessibilityValue(isChosen)
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); dress() }
    @objc private func choose(_ sender: NSButton) { if let lens = sender.identifier.flatMap({ Lens(rawValue: $0.rawValue) }) { onChoice?(lens) } }
}

private final class LensButton: PaperButton {
    var isChosen = false { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isChosen else { return }
        WriterColor.ink.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.height - 1 : 0, width: bounds.width, height: 1).fill()
    }
}

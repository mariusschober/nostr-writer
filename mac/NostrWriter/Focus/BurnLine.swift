import AppKit
import WriterFoundation

/// A session at the upper edge of the window: what has burnt, and an ember at
/// the end of it. No clock and no number.
@MainActor
final class BurnLine: NSView {
    static let height: CGFloat = 10
    private let track = CALayer(), burnt = CAGradientLayer(), ember = CAGradientLayer()
    private(set) var part = 0.0
    private var isLeaving = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        burnt.colors = [Night.violet, Night.coral, Night.amber].map(\.cgColor); burnt.locations = [0, 0.55, 1]
        burnt.startPoint = CGPoint(x: 0, y: 0.5); burnt.endPoint = CGPoint(x: 1, y: 0.5)
        burnt.anchorPoint = CGPoint(x: 0, y: 0)
        ember.type = .radial
        ember.colors = [NSColor(srgbRed: 1, green: 196 / 255, blue: 107 / 255, alpha: 0.95), NSColor(srgbRed: 1, green: 138 / 255, blue: 79 / 255, alpha: 0.4), NSColor(srgbRed: 1, green: 138 / 255, blue: 79 / 255, alpha: 0)].map(\.cgColor)
        ember.locations = [0, 0.45, 1]
        ember.startPoint = CGPoint(x: 0.5, y: 0.5); ember.endPoint = CGPoint(x: 1, y: 1)
        ember.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
        for one in [track, burnt, ember] { layer?.addSublayer(one) }
        // Who can't see it hears the same in the menu Session.
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() { super.layout(); place(over: 0) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsLayout = true }

    /// Moves to a part of the whole. Time comes in single pixels and needs no movement of its own.
    func burn(to new: Double, over seconds: Double = 0) {
        guard new != part, !isLeaving else { return }
        part = new
        place(over: Motion.isReduced ? 0 : seconds)
    }

    /// Burns back while a session is left early.
    func burnBack(over seconds: Double) { part = 0; place(over: Motion.isReduced ? 0 : seconds, evenly: true) }

    /// The goal. The line reaches the other edge and fades.
    func arrive(then done: @escaping @MainActor @Sendable () -> Void) {
        part = 1; isLeaving = true
        place(over: Motion.writingLine.seconds)
        NSAnimationContext.runAnimationGroup({ $0.duration = Motion.isReduced ? 0 : 0.9; animator().alphaValue = 0 }, completionHandler: { MainActor.assumeIsolated { done() } })
    }

    private func place(over seconds: Double, evenly: Bool = false) {
        let width = bounds.width * part
        // Where it is at this moment, if it is still on its way.
        let from = burnt.presentation()?.bounds.width ?? burnt.bounds.width
        CATransaction.begin(); CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance { track.backgroundColor = WriterColor.line.cgColor }
        track.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 2)
        burnt.position = .zero; burnt.bounds = CGRect(x: 0, y: 0, width: width, height: 2)
        ember.position = CGPoint(x: width, y: 1)
        for one in [burnt, ember] { one.removeAllAnimations(); one.contentsScale = window?.backingScaleFactor ?? 2 }
        CATransaction.commit()
        guard seconds > 0, from != width else { return }
        let curve = evenly ? CAMediaTimingFunction(name: .linear) : Motion.curve
        for (layer, path, start, end) in [(burnt, "bounds.size.width", from, width), (ember, "position.x", from, width)] {
            let move = CABasicAnimation(keyPath: path)
            move.fromValue = start; move.toValue = end; move.duration = seconds; move.timingFunction = curve
            layer.add(move, forKey: "move")
        }
    }
}

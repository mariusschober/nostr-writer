import AppKit

/// The caret. It is simply there while someone types, glides after a jump, and
/// breathes when the hands rest. The window server draws the breath, so the app
/// does nothing meanwhile.
@MainActor
final class CaretView: NSView {
    enum Move { case typed, stepped, jumped }

    private let bar = CALayer()
    var colour = NSColor.red { didSet { bar.backgroundColor = colour.cgColor } }
    /// The light around it at night.
    var glow: NSColor? {
        didSet { bar.shadowColor = glow?.cgColor; bar.shadowOpacity = glow == nil ? 0 : 1 }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        bar.cornerRadius = 1.25; bar.isHidden = true
        bar.shadowOffset = .zero; bar.shadowRadius = 7
        bar.actions = ["position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull(), "shadowPath": NSNull(), "shadowOpacity": NSNull(), "shadowColor": NSNull()]
        layer?.addSublayer(bar)
        layer?.zPosition = 10
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Where it stands, for tests.
    var place: CGRect { bar.frame }
    var isShown: Bool { !bar.isHidden }
    var isMoving: Bool { bar.animationKeys()?.isEmpty == false }

    func hide() { bar.removeAllAnimations(); bar.isHidden = true }

    func show(at rect: CGRect, _ move: Move) {
        let old = bar.position, wasHidden = bar.isHidden
        CATransaction.begin(); CATransaction.setDisableActions(true)
        bar.isHidden = false
        bar.bounds = CGRect(origin: .zero, size: rect.size)
        bar.position = CGPoint(x: rect.midX, y: rect.midY)
        bar.shadowPath = CGPath(roundedRect: bar.bounds.insetBy(dx: -1, dy: -1), cornerWidth: 2, cornerHeight: 2, transform: nil)
        CATransaction.commit()
        bar.removeAllAnimations()
        if move == .jumped, !wasHidden, old != bar.position, Motion.caretAfterJump.seconds > 0 {
            let glide = CABasicAnimation(keyPath: "position")
            glide.fromValue = NSValue(point: old); glide.toValue = NSValue(point: bar.position)
            glide.duration = Motion.caretAfterJump.seconds; glide.timingFunction = Motion.curve
            bar.add(glide, forKey: "glide")
        }
        if breathes { breathe(after: move == .typed ? 0.9 : 0.3) }
    }

    /// Not while an input method composes.
    var isComposing = false

    private var breathes: Bool {
        guard !isComposing, !Motion.isReduced, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        // Where the system's caret stands still, ours does too.
        return UserDefaults.standard.object(forKey: "NSTextInsertionPointBlinkPeriodOff").map { ($0 as? NSNumber)?.doubleValue != 0 } ?? true
    }

    private func breathe(after pause: Double) {
        let breath = CAKeyframeAnimation(keyPath: "opacity")
        breath.values = [1, 1, 0.28, 1]; breath.keyTimes = [0, 0.55, 0.78, 1]
        breath.timingFunctions = (0..<3).map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
        breath.duration = 3.4; breath.repeatCount = 6
        breath.beginTime = bar.convertTime(CACurrentMediaTime(), from: nil) + pause
        breath.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
        bar.add(breath, forKey: "breath")
    }
}

/// The lamp behind the line being written, at night.
@MainActor
final class GlowView: NSView {
    private let light = CAGradientLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        light.type = .radial
        light.colors = [0.075, 0.045, 0.012, 0].map { NSColor(srgbRed: 1, green: 150 / 255, blue: 96 / 255, alpha: $0).cgColor }
        light.locations = [0, 0.38, 0.72, 1]
        light.startPoint = CGPoint(x: 0.5, y: 0.5); light.endPoint = CGPoint(x: 1, y: 1)
        light.bounds = CGRect(x: 0, y: 0, width: 1600, height: 460)
        light.actions = ["position": NSNull()]
        layer?.addSublayer(light)
        layer?.zPosition = -1
        isHidden = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func shine(on point: CGPoint) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        light.position = point
        CATransaction.commit()
    }
}

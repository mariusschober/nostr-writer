import AppKit

/// Everything that moves, how long it takes, and the one way it slows down.
enum Motion: Double {
    // Thousandths of a second.
    case caretAfterJump = 90, barReturns = 120, writingLine = 160, light = 180, drawer = 200, places = 220, barLeaves = 400, keyholeOpens = 700, inkDries = 900

    /// Nothing moves for those who asked the system for that.
    static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var seconds: Double { Self.isReduced ? 0 : rawValue / 1000 }

    static var curve: CAMediaTimingFunction { CAMediaTimingFunction(controlPoints: 0.215, 0.61, 0.355, 1) }
    /// The same curve for what is drawn step by step.
    static func eased(_ part: Double) -> Double { let left = 1 - min(1, max(0, part)); return 1 - left * left * left }

    @MainActor
    func run(_ changes: () -> Void, then done: (@MainActor @Sendable () -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = seconds
            context.timingFunction = Self.curve
            context.allowsImplicitAnimation = false
            changes()
        }, completionHandler: done.map { done in { MainActor.assumeIsolated { done() } } })
    }
}

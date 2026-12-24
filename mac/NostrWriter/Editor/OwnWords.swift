import AppKit
import SwiftUI

extension NSTextView {
    /// The author's words stay the author's: nothing predicts, completes,
    /// corrects or calculates.
    func leaveWordsToTheAuthor() {
        inlinePredictionType = .no
        isAutomaticTextCompletionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        if #available(macOS 15.0, *) {
            mathExpressionCompletionType = .no
            writingToolsBehavior = .none
        }
    }
}

/// SwiftUI makes its text views itself and shares one between all fields of a
/// window, so each is set up at the moment it takes the keyboard.
private struct FieldWatcher: NSViewRepresentable {
    final class Watcher: NSView {
        private var watch: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watch = window?.observe(\.firstResponder, options: [.initial, .new]) { window, _ in
                MainActor.assumeIsolated { (window.firstResponder as? NSTextView)?.leaveWordsToTheAuthor() }
            }
        }
    }

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) {}
}

extension View {
    /// For every window with a field that takes the author's words.
    func leavesWordsToTheAuthor() -> some View { background(FieldWatcher().accessibilityHidden(true)) }
}

/// Keeps a window out of screen sharing and pictures of the screen while a key can be read in it.
private struct KeyWatcher: NSViewRepresentable {
    final class Watcher: NSView {
        private weak var hidden: NSWindow?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            hidden?.sharingType = .readOnly
            hidden = window
            window?.sharingType = .none
        }
    }
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) {}
}

extension View {
    func keepsKeyFromScreenSharing() -> some View { background(KeyWatcher().accessibilityHidden(true)) }
}

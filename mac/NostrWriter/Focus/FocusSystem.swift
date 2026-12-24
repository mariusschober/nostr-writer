import AppKit
import SwiftUI

/// What a locked session does to the Mac, behind a seam so tests can watch it
/// and make it fail.
@MainActor
protocol FocusSystem: AnyObject {
    /// Hides the Dock and menu bar, switches off app switching and covers the
    /// other displays. Throws when the Mac doesn't accept that.
    func protect(_ window: NSWindow) throws
    /// Gives everything back but the size of the window, so that nothing moves
    /// under a sentence. Safe to call at any time, any number of times.
    func release()
    /// The window as it was before.
    func putBack()
    /// Covers a display that was connected during the session.
    func displaysChanged()
    var isProtecting: Bool { get }
}

enum FocusSystemError: LocalizedError {
    case refused
    var errorDescription: String? { "This Mac doesn’t let go of the Dock and the menu bar right now. Nothing was started." }
}

@MainActor
final class MacFocusSystem: FocusSystem {
    private var added: NSApplication.PresentationOptions = []
    private var frameBefore: NSRect?
    private weak var window: NSWindow?
    private var shields: [NSWindow] = []
    private(set) var isProtecting = false

    func protect(_ window: NSWindow) throws {
        guard !isProtecting else { return }
        self.window = window
        let before = NSApp.presentationOptions
        // Force Quit, log out, the power button and assistive technology stay
        // available on purpose, so their options are never touched.
        var wanted: NSApplication.PresentationOptions = [.disableProcessSwitching, .disableHideApplication]
        if !before.contains(.hideDock) { wanted.insert(.autoHideDock) }
        if !before.contains(.hideMenuBar) { wanted.insert(.autoHideMenuBar) }
        added = wanted.subtracting(before)
        NSApp.presentationOptions = before.union(added)
        guard NSApp.presentationOptions.isSuperset(of: added) else {
            release(); putBack()
            throw FocusSystemError.refused
        }
        isProtecting = true
        if !window.styleMask.contains(.fullScreen) {
            // After a pause it is that of the first beginning.
            frameBefore = frameBefore ?? window.frame
            // The visible area grows once the menu bar and Dock are gone.
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, self.isProtecting, let window, let screen = window.screen else { return }
                window.setFrame(screen.visibleFrame, display: true)
            }
        }
        coverOtherDisplays()
    }

    func release() {
        // Only what this app added goes away; anything else may have an owner.
        if !added.isEmpty { NSApp.presentationOptions = NSApp.presentationOptions.subtracting(added) }
        added = []
        shields.forEach { $0.orderOut(nil) }
        shields = []
        isProtecting = false
    }

    func putBack() {
        guard !isProtecting else { return }
        if let window, let frameBefore, !window.styleMask.contains(.fullScreen) {
            let isVisible = NSScreen.screens.contains { $0.visibleFrame.intersects(frameBefore) }
            window.setFrame(frameBefore, display: true)
            if !isVisible { window.center() }
        }
        frameBefore = nil; window = nil
    }

    func displaysChanged() {
        guard isProtecting, let window else { return }
        if window.screen == nil, let screen = NSScreen.main { window.setFrameOrigin(screen.visibleFrame.origin) }
        if !window.styleMask.contains(.fullScreen), let screen = window.screen { window.setFrame(screen.visibleFrame, display: true) }
        coverOtherDisplays()
    }

    private func coverOtherDisplays() {
        shields.forEach { $0.orderOut(nil) }
        shields = NSScreen.screens.filter { $0 != window?.screen }.map { screen in
            let shield = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            shield.isReleasedWhenClosed = false
            shield.level = .floating
            shield.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            shield.contentView = NSHostingView(rootView: OtherDisplay())
            shield.setFrame(screen.frame, display: true)
            shield.orderFrontRegardless()
            return shield
        }
        window?.makeKeyAndOrderFront(nil)
    }
}

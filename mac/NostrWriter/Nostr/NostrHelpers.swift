import AppKit
import SwiftUI

enum RelayName {
    static func short(_ relay: String) -> String { relay.hasPrefix("wss://") ? String(relay.dropFirst(6)) : relay }
}

struct Problem: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("problem")
    }
}

@MainActor
enum Pasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Marks the text as secret for clipboard managers and removes it after a minute.
    static func copySecret(_ text: String) {
        copySecret(text, to: .general)
        Task {
            let copied = secret?.change
            try? await Task.sleep(for: .seconds(60))
            // A key copied again in the meantime has a minute of its own.
            if secret?.change == copied { forgetSecret() }
        }
    }

    private static var secret: (board: NSPasteboard, change: Int)?

    static func copySecret(_ text: String, to board: NSPasteboard) {
        // Universal Clipboard would hand it to every device nearby.
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(text, forType: .string)
        board.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        secret = (board, board.changeCount)
    }

    /// Also when the app quits. Something copied since then stays.
    static func forgetSecret() {
        guard let (board, change) = secret else { return }
        secret = nil
        if board.changeCount == change { board.clearContents() }
    }
}

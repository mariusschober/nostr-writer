import AppKit
import ObjectiveC

/// Unit tests copy and paste on a clipboard of their own, so they never replace
/// what the owner of the Mac has copied. AppKit asks for the general pasteboard
/// through the same class method, so its own paste command follows.
enum PrivateClipboard {
    nonisolated(unsafe) static let board = NSPasteboard(name: NSPasteboard.Name("com.mariusschober.nostrwriter.tests.\(UUID())"))
    private static let installed: Bool = {
        guard let original = class_getClassMethod(NSPasteboard.self, #selector(getter: NSPasteboard.general)),
              let replacement = class_getClassMethod(NSPasteboard.self, #selector(NSPasteboard.nw_testGeneral)) else { return false }
        _ = board
        method_exchangeImplementations(original, replacement)
        return NSPasteboard.general.name == board.name
    }()

    /// Stops the run if the real clipboard would be used after all.
    static func use() { precondition(installed, "The private clipboard could not be installed") }
}

private extension NSPasteboard {
    @objc dynamic class func nw_testGeneral() -> NSPasteboard { PrivateClipboard.board }
}

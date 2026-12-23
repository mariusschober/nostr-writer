import AppKit

/// Keeps a locked session on its one document, however another one is asked for:
/// menu, Finder, Dock or recent files.
@MainActor
final class WriterDocumentController: NSDocumentController {
    private var focus: FocusCenter? { (NSApp.delegate as? AppDelegate)?.focus }

    override func newDocument(_ sender: Any?) {
        guard focus?.permits(.newDocument) ?? true else { return }
        super.newDocument(sender)
    }

    override func openDocument(_ sender: Any?) {
        guard focus?.permits(.openDocument) ?? true else { return }
        super.openDocument(sender)
    }

    override func openDocument(withContentsOf url: URL, display displayDocument: Bool, completionHandler: @escaping (NSDocument?, Bool, (any Error)?) -> Void) {
        guard focus?.permits(.openDocument) ?? true else { completionHandler(nil, false, CocoaError(.userCancelled)); return }
        (NSApp.delegate as? AppDelegate)?.wasAskedForAFile = true
        super.openDocument(withContentsOf: url, display: displayDocument, completionHandler: completionHandler)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        focus?.rests(item.action) != true && super.validateUserInterfaceItem(item)
    }
}

@main
@MainActor
enum NostrWriterMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // The first document controller made becomes the shared one.
        _ = WriterDocumentController()
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

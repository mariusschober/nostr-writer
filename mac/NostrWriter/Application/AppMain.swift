import AppKit
import WriterFoundation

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

/// This app is running already: it comes to the front, gets the files this one
/// was asked to open, and this one leaves.
@MainActor
private final class Handover: NSObject, NSApplicationDelegate {
    private let running: NSRunningApplication?

    init(to holder: Int32?) {
        running = holder.flatMap { NSRunningApplication(processIdentifier: $0) }
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").first { $0.processIdentifier != getpid() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let place = running?.bundleURL else { return }
        NSWorkspace.shared.open(urls, withApplicationAt: place, configuration: .init()) { _, _ in }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        running?.activate()
        // Files to open arrive around the launch.
        Task { try? await Task.sleep(for: .seconds(1)); exit(0) }
    }
}

@main
@MainActor
enum NostrWriterMain {
    static func main() {
        let app = NSApplication.shared
        // Before anything is read: two apps on one folder would spoil each other's work.
        switch RunningMark.take(in: PrivateData.current.folder) {
        case .ours(let mark, let endedBadly): (AppDelegate.mark, AppDelegate.endedBadly) = (mark, endedBadly)
        case .taken(let holder):
            let handover = Handover(to: holder)
            app.delegate = handover
            app.setActivationPolicy(.prohibited)
            withExtendedLifetime(handover) { app.run() }
            return
        case nil: break
        }
        let delegate = AppDelegate()
        app.delegate = delegate
        // The first document controller made becomes the shared one.
        _ = WriterDocumentController()
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

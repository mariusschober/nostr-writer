import AppKit
import Security
import WriterStorage

/// What the app keeps for itself on this Mac, and how to be rid of it.
struct PrivateData {
    /// Holds earlier versions, writing history, what the app remembers and, in its own folder, Nostr.
    let folder: URL
    let recoveryService: String
    var versionsService = ""
    let nostrService: String
    /// Deletes every key of one Keychain service.
    var deleteKeys: (String) throws -> Void = PrivateData.deleteKeychainItems

    static var current: PrivateData {
        #if DEBUG
        let environment = "Development", services = "com.mariusschober.nostrwriter.development"
        #else
        let environment = "Release", services = "com.mariusschober.nostrwriter"
        #endif
        var data = PrivateData(folder: URL.applicationSupportDirectory.appending(path: "NostrWriter/\(environment)", directoryHint: .isDirectory),
                               recoveryService: "\(services).recovery", versionsService: "\(services).versions", nostrService: "\(services).nostr-identity")
        #if DEBUG
        if let suite = ApplicationEnvironment.testSuite {
            data = PrivateData(folder: FileManager.default.temporaryDirectory.appending(path: "private-\(suite)"), recoveryService: "", nostrService: "", deleteKeys: { _ in })
        }
        #endif
        return data
    }

    /// Keys go first: without them, what a crash or a backup leaves behind
    /// can't be read any more. Each part is tried even if another one fails.
    func erase(includingNostr: Bool) throws {
        var failure: (any Error)?
        func attempt(_ body: () throws -> Void) { do { try body() } catch { failure = failure ?? error } }
        attempt { try deleteKeys(recoveryService) }
        attempt { try deleteKeys(versionsService) }
        if includingNostr { attempt { try deleteKeys(nostrService) } }
        let files = FileManager.default
        if files.fileExists(atPath: folder.path) {
            attempt {
                for item in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                where includingNostr || item.lastPathComponent != RecoveryBootstrap.nostrFolder {
                    attempt { try files.removeItem(at: item) }
                }
                // An empty folder would look like a damaged installation.
                if try files.contentsOfDirectory(atPath: folder.path).isEmpty { try files.removeItem(at: folder) }
            }
        }
        if let failure { throw failure }
    }

    static func deleteKeychainItems(service: String) throws {
        for protected in [true, false] {
            var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
            if protected { query[kSecUseDataProtectionKeychain as String] = true }
            // The login Keychain may delete one item at a time.
            for _ in 0..<256 {
                let status = SecItemDelete(query as CFDictionary)
                if status == errSecItemNotFound || (protected && status == errSecMissingEntitlement) { break }
                guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
            }
        }
    }
}

@MainActor
final class PrivateDataEraser: NSObject {
    static let shared = PrivateDataEraser()
    private var includingNostr = false

    /// Asks, saves every open document, erases and quits.
    func ask() {
        guard (NSApp.delegate as? AppDelegate)?.focus.isRunning != true else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Erase what Nostr Writer keeps on this Mac?"
        alert.informativeText = "This deletes earlier versions, writing history, the quick note, the list of your texts and your settings. It can't be undone.\n\nYour texts stay where they are. Open ones are saved and closed first. Nostr Writer then quits."
        let copy = WriterDesk.current.secondCopy
        if copy.isOn {
            alert.informativeText += "\n\nThe copies on your relays and your other Macs stay as they are."
            if copy.settings.printedAt == nil, copy.settings.triedAt == nil { alert.informativeText = "Without the recovery sheet nobody can open the copies on your relays again. Print it first.\n\n" + alert.informativeText }
        }
        alert.addButton(withTitle: "Erase and Quit").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.buttons[0].keyEquivalent = ""
        let nostr = NSButton(checkboxWithTitle: "Also delete my Nostr keys and outbox", target: nil, action: nil)
        nostr.toolTip = "Without a backup of the key you can't publish as this identity again."
        let note = NSTextField(wrappingLabelWithString: "Without a backup of your key you lose that identity for good. What you published stays public.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize); note.textColor = WriterColor.quiet
        note.preferredMaxLayoutWidth = 230
        let stack = NSStackView(views: [nostr, note])
        stack.orientation = .vertical; stack.alignment = .leading
        stack.setFrameSize(stack.fittingSize)
        alert.accessoryView = stack
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        includingNostr = nostr.state == .on
        NSDocumentController.shared.closeAllDocuments(withDelegate: self, didCloseAllSelector: #selector(documentsClosed(_:didCloseAll:contextInfo:)), contextInfo: nil)
    }

    @objc private func documentsClosed(_ controller: NSDocumentController, didCloseAll: Bool, contextInfo: UnsafeMutableRawPointer?) {
        // A text that can't be saved keeps everything.
        guard didCloseAll else { return }
        Task {
            let delegate = NSApp.delegate as? AppDelegate
            await delegate?.nostr.suspend()
            let desk = WriterDesk.current
            await desk.secondCopy.finish()
            await desk.settle()
            await desk.closeKeeper()
            // From here on nothing is written that would bring it back.
            desk.close()
            await desk.versions.close()
            await desk.history.close()
            do { try PrivateData.current.erase(includingNostr: includingNostr) } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Some private data is still on this Mac"
                alert.informativeText = "\(error.localizedDescription)\n\nOpen Nostr Writer again and repeat the command."
                alert.runModal()
            }
            controller.clearRecentDocuments(nil)
            if let name = Bundle.main.bundleIdentifier { ApplicationEnvironment.defaults.removePersistentDomain(forName: name) }
            NSApp.terminate(nil)
        }
    }
}

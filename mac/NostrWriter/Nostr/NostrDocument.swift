import AppKit
import SwiftUI
import WriterFoundation
import WriterNostr

/// What Nostr knows about one open document.
struct NostrDocumentStatus {
    var article: ArticleRecord?
    /// The identity this document's encrypted drafts belong to; nil when they are off.
    var draftIdentity: UUID?
    var draft = DraftSyncState.localOnly
    var lastLook: ContinuousClock.Instant?

    var hasConflict: Bool { if case .conflict = draft { true } else { false } }
    var draftText: String? {
        guard draftIdentity != nil else { return nil }
        return switch draft {
        case .localOnly: nil
        case .waiting: "Encrypted draft waiting"
        case .accepted(let count, let total): count == total ? "Encrypted on \(count) \(count == 1 ? "relay" : "relays")" : "Encrypted on \(count) of \(total) relays"
        case .failed(let reason): "Encrypted draft not saved: \(reason)"
        case .conflict: "Newer draft found"
        case .newerVersionWaiting: "A newer version is waiting for you"
        case .needsLogin(let relay): "Kept by \(relay.host), which gives it back only to people it knows"
        }
    }
    /// The relay that wants to know the author before it gives a draft back.
    var loginRelay: RelayURL? { if case .needsLogin(let relay) = draft { relay } else { nil } }
}

extension WriterDocument {
    var articleTitle: String {
        if let snapshot = sessionSnapshot, let heading = EditorOutline.items(in: snapshot).first?.title, !heading.isEmpty { return heading }
        return fileURL?.deletingPathExtension().lastPathComponent ?? ""
    }
    var nostrLocation: String? { fileURL.map(Self.nostrLocation) }
    private static func nostrLocation(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().absoluteString }

    func followNostr() {
        guard let nostr else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(nostrDidChange(_:)), name: NostrCenter.didChange, object: nostr)
        refreshNostr()
    }

    func stopFollowingNostr() {
        NotificationCenter.default.removeObserver(self, name: NostrCenter.didChange, object: nil)
        guard nostrStatus.draftIdentity != nil, let id = sessionSnapshot?.documentID.rawValue, let nostr else { return }
        Task { try? await nostr.services().drafts.flush(documentID: id) }
    }

    @objc private func nostrDidChange(_ notification: Notification) { refreshNostr() }

    func refreshNostr() {
        guard let nostr, nostr.isInUse, let id = sessionSnapshot?.documentID.rawValue else { return }
        let location = nostrLocation, title = articleTitle, digest = sessionSnapshot?.digestHex ?? ""
        Task { [weak self] in
            guard let services = try? await nostr.services() else { return }
            var status = NostrDocumentStatus()
            if let identity = nostr.active {
                status.article = await services.publisher.article(documentID: id, location: location, title: title, digest: digest, identityID: identity.id)
                if await services.drafts.isEnabled(documentID: id, location: location, identityID: identity.id) {
                    status.draftIdentity = identity.id
                    status.draft = await services.drafts.state(documentID: id, identityID: identity.id)
                }
            }
            guard let self, self.sessionSnapshot?.documentID.rawValue == id else { return }
            status.lastLook = self.nostrStatus.lastLook
            self.nostrStatus = status
            self.refreshWindows()
        }
    }

    func nostrDocumentWasSaved(_ old: DocumentID, as new: DocumentID, at url: URL) {
        guard let nostr, nostr.isInUse else { return }
        let location = Self.nostrLocation(url)
        Task { [weak self] in
            guard let services = try? await nostr.services() else { return }
            try? await services.publisher.documentWasSaved(old.rawValue, as: new.rawValue, location: location)
            try? await services.drafts.documentWasSaved(old.rawValue, as: new.rawValue, location: location)
            guard let self else { return }
            self.refreshNostr()
            if let snapshot = self.sessionSnapshot { self.sendEncryptedDraftIfEnabled(snapshot) }
        }
    }

    // MARK: Encrypted drafts

    /// The text is in local recovery first; this only queues another copy.
    func sendEncryptedDraftIfEnabled(_ source: SourceSnapshot) {
        guard let identityID = nostrStatus.draftIdentity, let nostr else { return }
        let metadata = nostrStatus.article?.metadata
        Task { [weak self] in
            guard let self, let services = try? await nostr.services() else { return }
            await services.drafts.documentChanged(source, metadata: metadata ?? ArticleMetadata(title: self.articleTitle), identityID: identityID)
        }
    }

    @objc func toggleEncryptedDraft(_ sender: Any?) {
        guard let nostr, let snapshot = sessionSnapshot else { return }
        let id = snapshot.documentID.rawValue, location = nostrLocation
        if let identityID = nostrStatus.draftIdentity {
            Task {
                do { try await nostr.services().drafts.disable(documentID: id, identityID: identityID); refreshNostr() }
                catch { presentError(error) }
            }
            return
        }
        Task {
            do {
                let services = try await nostr.services()
                guard let identity = nostr.active, identity.canSign, !nostr.relays.draftRelays.isEmpty else { offerDraftSetup(); return }
                guard confirmDrafts(on: nostr.relays.draftRelays) else { return }
                try await services.drafts.enable(documentID: id, location: location, identityID: identity.id)
                nostrStatus.draftIdentity = identity.id
                if let current = sessionSnapshot { sendEncryptedDraftIfEnabled(current) }
                refreshNostr()
            } catch { presentError(error) }
        }
    }

    private func offerDraftSetup() {
        let alert = NSAlert()
        alert.messageText = "Choose where private drafts go"
        alert.informativeText = "Encrypted drafts need your Nostr identity and at least one relay you trust to keep them."
        alert.addButton(withTitle: "Open Settings"); alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { (NSApp.delegate as? AppDelegate)?.showNostrSettings() }
    }

    private func confirmDrafts(on relays: [String]) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Keep an encrypted copy of this document on relays?"
        alert.informativeText = "Only your key can read it. \(relays.map(RelayName.short).formatted()) will see your public key, the size, and when you save. Copies expire after 90 days without changes."
        if (sessionSnapshot?.byteCount ?? 0) > 60_000 { alert.informativeText += "\n\nThis document is long. Some other Nostr apps can't open encrypted drafts of this size." }
        alert.addButton(withTitle: "Keep Encrypted Copy"); alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc func removeEncryptedDraft(_ sender: Any?) {
        guard let nostr, let identityID = nostrStatus.draftIdentity, let id = sessionSnapshot?.documentID.rawValue else { return }
        let alert = NSAlert()
        alert.messageText = "Remove the encrypted copy from relays?"
        alert.informativeText = "Relays are asked to delete it, but they may keep old copies. The document on your Mac stays."
        alert.addButton(withTitle: "Remove"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            do {
                let drafts = try await nostr.services().drafts
                if let identifier = await drafts.identifier(documentID: id, identityID: identityID) {
                    try await drafts.removeRemoteDraft(identifier: identifier, identityID: identityID)
                }
                refreshNostr()
            } catch { presentError(error) }
        }
    }

    /// Asks the private relays whether another device went on writing. At most
    /// every five minutes, and only for documents that have an encrypted copy.
    func lookForNewerDraft() {
        guard let nostr, let identityID = nostrStatus.draftIdentity else { return }
        if let last = nostrStatus.lastLook, .now - last < .seconds(300) { return }
        nostrStatus.lastLook = .now
        Task { [weak self] in
            _ = try? await nostr.services().drafts.fetch(identityID: identityID)
            self?.refreshNostr()
        }
    }

    @objc func allowDraftLogin(_ sender: Any?) {
        guard let nostr, let relay = nostrStatus.loginRelay else { return }
        Task {
            do { try await nostr.allowDraftLogin(relay: relay.description); refreshNostr() }
            catch { presentError(error) }
        }
    }

    @objc func reviewNewerDraft(_ sender: Any?) {
        guard case .conflict(let remote) = nostrStatus.draft, let nostr, let identityID = nostrStatus.draftIdentity,
              let id = sessionSnapshot?.documentID.rawValue else { return }
        let alert = NSAlert()
        alert.messageText = "This text was also changed on another device"
        alert.informativeText = "The other version is from \(Date(timeIntervalSince1970: Double(remote.createdAt)).formatted(date: .abbreviated, time: .shortened)). Both are kept: it opens in its own window, and this document continues as it is."
        alert.addButton(withTitle: "Keep Both"); alert.addButton(withTitle: "Later")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            do {
                // The other version is open and recoverable before this one moves on.
                _ = try Self.open(remote)
                try await nostr.services().drafts.settleConflict(documentID: id, identityID: identityID)
                if let current = sessionSnapshot { sendEncryptedDraftIfEnabled(current) }
                refreshNostr()
            } catch { presentError(error) }
        }
    }

    /// Opens a draft from relays as a new, unsaved document.
    @discardableResult
    static func open(_ draft: RemoteDraft) throws -> WriterDocument {
        let source = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data(draft.content.utf8))
        let document = WriterDocument()
        document.fileType = "net.daringfireball.markdown"
        document.recoveryLibrary = (NSApp.delegate as? AppDelegate)?.recoveryLibrary
        try document.restoreRecoveredSource(source, title: draft.metadata.title.isEmpty ? "Untitled" : draft.metadata.title)
        NSDocumentController.shared.addDocument(document)
        NSFileCoordinator.addFilePresenter(document)
        document.makeWindowControllers(); document.showWindows()
        return document
    }
}

/// Shows publishing in a document's window.
@MainActor
final class NostrPresenter {
    private let center: NostrCenter
    private weak var window: NSWindow?
    private var sheet: NSWindow?

    init(center: NostrCenter, window: NSWindow) { self.center = center; self.window = window }

    func publish(_ document: WriterDocument) {
        guard let record = document.nostrStatus.article, record.publishesDirectly, let identity = center.active,
              identity.id == record.identityID, identity.canSign, Set(record.relays).isSubset(of: center.relays.publicRelays),
              let source = document.sessionSnapshot else { review(document); return }
        let model = PublishModel(center: center, source: source, location: document.nostrLocation, suggestedTitle: document.articleTitle)
        present(model)
        Task { await model.publishDirectly(record) }
    }

    func review(_ document: WriterDocument) {
        guard let source = document.sessionSnapshot else { return }
        present(PublishModel(center: center, source: source, location: document.nostrLocation, suggestedTitle: document.articleTitle))
    }

    private func present(_ model: PublishModel) {
        guard let window, window.attachedSheet == nil else { return }
        let host = NSHostingController(rootView: PublishSheet(model: model, center: center))
        host.sizingOptions = [.preferredContentSize]
        let sheet = NSWindow(contentViewController: host)
        model.close = { [weak self, weak window] in
            guard let self, let sheet = self.sheet else { return }
            window?.endSheet(sheet); self.sheet = nil
        }
        self.sheet = sheet
        window.beginSheet(sheet)
    }
}

// MARK: - Drafts from other devices

struct RemoteDraftsView: View {
    @ObservedObject var center: NostrCenter
    @State private var listing: RemoteDraftListing?
    @State private var problem: String?
    @State private var isLoading = false

    var body: some View {
        VStack(spacing: 0) {
            if let listing, !listing.drafts.isEmpty {
                List(listing.drafts) { draft in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(draft.metadata.title.isEmpty ? "Untitled" : draft.metadata.title).lineLimit(1)
                            Text("\(Date(timeIntervalSince1970: Double(draft.createdAt)).formatted(date: .abbreviated, time: .shortened)) · \(draft.content.prefix(80))")
                                .font(.caption).foregroundStyle(.quiet).lineLimit(1)
                        }
                        Spacer()
                        Button("Open") { open(draft) }
                    }.padding(.vertical, 4)
                }
            } else if isLoading {
                ProgressView("Reading your encrypted drafts…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No drafts on your relays", systemImage: "lock.doc",
                                       description: Text(problem ?? "Turn on “Keep Encrypted Draft on Relays” in a document to continue it on another Mac."))
            }
            if let notice { Text(notice).font(.caption).foregroundStyle(.quiet).padding(10) }
        }
        .frame(minWidth: 460, minHeight: 300)
        .toolbar { Button { load() } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(isLoading) }
        .onAppear(perform: load)
    }

    private var notice: String? {
        guard let listing else { return nil }
        var parts: [String] = []
        if listing.unreadable > 0 { parts.append("\(listing.unreadable) \(listing.unreadable == 1 ? "draft" : "drafts") couldn't be read.") }
        if !listing.problems.isEmpty { parts.append("Couldn't reach \(listing.problems.keys.sorted().map(RelayName.short).formatted()).") }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func load() {
        guard !isLoading else { return }
        isLoading = true; problem = nil
        Task {
            defer { isLoading = false }
            do {
                let services = try await center.services()
                guard let identity = center.active else { problem = "Set up your Nostr identity in Settings first."; return }
                listing = try await services.drafts.fetch(identityID: identity.id)
            } catch { problem = error.localizedDescription }
        }
    }

    private func open(_ draft: RemoteDraft) {
        guard let identity = center.active else { return }
        Task {
            do {
                let document = try WriterDocument.open(draft)
                guard let id = document.sessionSnapshot?.documentID.rawValue else { return }
                try await center.services().drafts.adopt(draft, documentID: id, identityID: identity.id)
                document.refreshNostr()
            } catch { problem = error.localizedDescription }
        }
    }
}

@MainActor
final class RemoteDraftsWindowController: NSWindowController {
    init(center: NostrCenter) {
        let window = NSWindow(contentViewController: NSHostingController(rootView: RemoteDraftsView(center: center)))
        window.title = "Drafts on Relays"
        window.styleMask = [.titled, .closable, .resizable]
        window.setContentSize(NSSize(width: 520, height: 380))
        super.init(window: window)
        window.center()
    }
    required init?(coder: NSCoder) { nil }
}

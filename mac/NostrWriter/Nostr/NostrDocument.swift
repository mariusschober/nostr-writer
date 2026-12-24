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
        let heading = pageController.map(\.text.firstHeading) ?? sessionSnapshot.flatMap { EditorOutline.items(in: $0).first }
        if let title = heading?.title, !title.isEmpty { return title }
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
        let location = nostrLocation, digest = sessionSnapshot?.digestHex ?? ""
        Task { [weak self] in
            guard let services = try? await nostr.services() else { return }
            var status = NostrDocumentStatus()
            if let identity = nostr.active {
                status.article = await services.publisher.article(documentID: id, location: location, digest: digest, identityID: identity.id)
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

    /// The text is in its file first; this only queues another copy.
    func sendEncryptedDraftIfEnabled(_ source: SourceSnapshot) {
        guard let identityID = nostrStatus.draftIdentity, let nostr else { return }
        let metadata = nostrStatus.article?.metadata ?? ArticleMetadata(title: articleTitle)
        Task {
            guard let services = try? await nostr.services() else { return }
            await services.drafts.documentChanged(source, metadata: metadata, identityID: identityID)
        }
    }

    static let whatADraftShows = "Others can see that you are drafting an article, when, and roughly how long it is. Not one word."

    /// One switch: a draft other Nostr apps of the author can go on with, or none.
    @objc func toggleEncryptedDraft(_ sender: Any?) {
        guard let nostr, let snapshot = sessionSnapshot else { return }
        let id = snapshot.documentID.rawValue, location = nostrLocation
        Task {
            do {
                let services = try await nostr.services()
                if let identityID = nostrStatus.draftIdentity {
                    // Off means gone: the relays are asked to forget it too.
                    if !nostr.relays.draftRelays.isEmpty, let identifier = await services.drafts.identifier(documentID: id, identityID: identityID) {
                        try await services.drafts.removeRemoteDraft(identifier: identifier, identityID: identityID)
                    } else { try await services.drafts.disable(documentID: id, identityID: identityID) }
                    nostrStatus.draftIdentity = nil
                    refreshNostr()
                    return
                }
                guard let identity = nostr.active, identity.canSign, !nostr.relays.draftRelays.isEmpty else { offerDraftSetup(); return }
                guard sender == nil || confirmDrafts() else { return }
                try await services.drafts.enable(documentID: id, location: location, identityID: identity.id)
                // Other apps look here for the relays that have the drafts.
                let key = "draftRelaysTold \(identity.id)", relays = nostr.relays.draftRelays.sorted().joined(separator: " ")
                if !nostr.relays.publicURLs.isEmpty, ApplicationEnvironment.defaults.string(forKey: key) != relays {
                    try await services.drafts.publishRelayList(identityID: identity.id, writeRelays: nostr.relays.publicURLs)
                    ApplicationEnvironment.defaults.set(relays, forKey: key)
                }
                nostrStatus.draftIdentity = identity.id
                if let current = sessionSnapshot { sendEncryptedDraftIfEnabled(current) }
                refreshNostr()
            } catch { presentError(error) }
        }
    }

    private func offerDraftSetup() {
        let alert = NSAlert()
        alert.messageText = "Choose where drafts go"
        alert.informativeText = "This needs your name on Nostr and at least one relay for private drafts."
        alert.addButton(withTitle: "Open Settings"); alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { (NSApp.delegate as? AppDelegate)?.showNostrSettings() }
    }

    /// From the menu, where nothing else says what it means.
    private func confirmDrafts() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Also as a draft in other Nostr apps?"
        alert.informativeText = Self.whatADraftShows
        alert.addButton(withTitle: "Turn On"); alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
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

    /// Opens a draft from relays as a text of its own.
    @discardableResult
    static func open(_ draft: RemoteDraft) throws -> WriterDocument {
        try open(Data(draft.content.utf8), name: draft.metadata.title.isEmpty ? nil : draft.metadata.title)
    }
}

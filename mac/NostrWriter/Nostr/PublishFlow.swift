import AppKit
import SwiftUI
import WriterExport
import WriterFoundation
import WriterNostr

/// One pass through publishing: who, what, where, then what each relay said.
@MainActor
final class PublishModel: ObservableObject {
    enum Step: Equatable { case loading, identity, review, delivery(UUID) }

    @Published var step = Step.loading
    @Published var metadata: ArticleMetadata
    @Published var topics = ""
    @Published var publishesDirectly = false
    @Published var chosenRelays: Set<String> = []
    @Published var problem: String?
    @Published private(set) var isPublishing = false
    /// The article this publication revises; nil makes a new one. The sheet says which.
    @Published private(set) var revisedIdentifier: String?
    var isRevision: Bool { revisedIdentifier != nil }

    let center: NostrCenter
    /// Captured once. Later typing can't change what this pass publishes.
    let source: SourceSnapshot
    let location: String?
    let localImages: Int
    var close: () -> Void = {}

    init(center: NostrCenter, source: SourceSnapshot, location: String?, suggestedTitle: String) {
        self.center = center; self.source = source; self.location = location
        metadata = ArticleMetadata(title: suggestedTitle)
        localImages = (try? MarkdownAssetReferences.relativeImagePaths(in: source).count) ?? 0
    }

    var words: Int { source.string.split(whereSeparator: \.isWhitespace).count }

    private var loading: Task<Void, Never>?

    /// Runs once, whoever asks first.
    func load() async {
        if loading == nil { loading = Task { await loadOnce() } }
        await loading?.value
    }

    private func loadOnce() async {
        do {
            _ = try await center.services()
            guard let active = center.active, active.canSign else { step = .identity; return }
            try await prepareReview(for: active)
        } catch { problem = error.localizedDescription; step = .identity }
    }

    func identityReady() async {
        guard let active = center.active, active.canSign else { return }
        do { try await prepareReview(for: active) } catch { problem = error.localizedDescription }
    }

    private func prepareReview(for identity: NostrIdentity) async throws {
        let record = try await center.services().publisher.article(documentID: source.documentID.rawValue, location: location,
                                                                                title: metadata.title, digest: source.digestHex, identityID: identity.id)
        chosenRelays = Set(center.relays.publicRelays)
        if let record {
            revisedIdentifier = record.identifier
            metadata = record.metadata
            chosenRelays = Set(record.relays).intersection(center.relays.publicRelays)
            publishesDirectly = record.publishesDirectly
        }
        topics = metadata.topics.joined(separator: ", ")
        problem = nil
        step = .review
    }

    /// For articles the author chose to publish without this review. Anything
    /// that changed since then brings the review back.
    func publishDirectly(_ record: ArticleRecord) async {
        await load()
        guard step == .review, center.active?.id == record.identityID, publishesDirectly, chosenRelays == Set(record.relays) else { return }
        publish()
    }

    var canPublish: Bool {
        !isPublishing && !chosenRelays.isEmpty && !metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func publish() {
        guard canPublish, let identity = center.active else { return }
        isPublishing = true; problem = nil
        metadata.topics = ArticleMetadata.topics(from: topics)
        let relays = RelaySettings.urls(center.relays.publicRelays.filter(chosenRelays.contains))
        let target = revisedIdentifier.map(NostrPublisher.ArticleTarget.revision) ?? .newArticle
        Task {
            defer { isPublishing = false }
            do {
                let item = try await center.services().publisher.publishArticle(source, location: location, metadata: metadata, relays: relays,
                                                                              identityID: identity.id, target: target, publishesDirectly: publishesDirectly)
                step = .delivery(item.id)
            } catch { problem = error.localizedDescription }
        }
    }
}

struct PublishSheet: View {
    @ObservedObject var model: PublishModel
    @ObservedObject var center: NostrCenter

    var body: some View {
        Group {
            switch model.step {
            case .loading: ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 160)
            case .identity:
                IdentitySetup(center: center, intro: "Your articles are signed with a key only you hold. There is no account to create.",
                              onReady: { Task { await model.identityReady() } }, onCancel: model.close)
            case .review: PublishReview(model: model, center: center)
            case .delivery(let id): DeliveryReport(center: center, id: id, onDone: model.close)
            }
        }
        .padding(24)
        .frame(width: 480)
        .task { await model.load() }
    }
}

private struct PublishReview: View {
    @ObservedObject var model: PublishModel
    @ObservedObject var center: NostrCenter
    @State private var showsDetails = false
    @State private var showsRelays = false
    @SwiftUI.FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Title", text: $model.metadata.title, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(.title, design: .serif, weight: .semibold))
                    .lineLimit(1...3).focused($titleFocused)
                    .accessibilityIdentifier("publish-title")
                Text(subtitle).font(.callout).foregroundStyle(.quiet)
            }
            DisclosureGroup("Summary, topics and cover", isExpanded: $showsDetails) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Summary", text: $model.metadata.summary, axis: .vertical).lineLimit(2...4)
                    TextField("Topics, separated by commas", text: $model.topics)
                    TextField("Cover image address (https)", text: $model.metadata.imageURL)
                }
                .textFieldStyle(.roundedBorder).padding(.top, 8)
            }
            DisclosureGroup(isExpanded: $showsRelays) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(center.relays.publicRelays, id: \.self) { relay in
                        Toggle(RelayName.short(relay), isOn: Binding(
                            get: { model.chosenRelays.contains(relay) },
                            set: { if $0 { model.chosenRelays.insert(relay) } else { model.chosenRelays.remove(relay) }; model.publishesDirectly = false }))
                    }
                    Text("Add or remove relays in Settings.").font(.caption).foregroundStyle(.quiet)
                }
                .padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text(model.chosenRelays.count == 1 ? "To 1 relay" : "To \(model.chosenRelays.count) relays")
            }
            if model.localImages > 0 {
                Label(model.localImages == 1 ? "One image is only on your Mac. Readers won't see it until it has a web address."
                                             : "\(model.localImages) images are only on your Mac. Readers won't see them until they have a web address.",
                      systemImage: "photo.badge.exclamationmark").font(.callout)
            }
            if let problem = model.problem { Problem(text: problem) }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Text("Anyone can read what you publish. Relays may keep copies even if you change your mind.")
                    .font(.callout).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
                Toggle("Skip this step for this article next time", isOn: $model.publishesDirectly)
                HStack {
                    if let identity = center.active { IdentityLabel(identity: identity) }
                    Spacer()
                    Button("Cancel", action: model.close).keyboardShortcut(.cancelAction)
                    Button(model.isRevision ? "Publish Revision" : "Publish", action: model.publish)
                        .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                        .disabled(!model.canPublish).accessibilityIdentifier("publish-confirm")
                }
            }
        }
        .onAppear { titleFocused = model.metadata.title.isEmpty }
        .leavesWordsToTheAuthor()
    }

    private var subtitle: String {
        let words = model.words == 1 ? "1 word" : "\(model.words.formatted()) words"
        return model.isRevision ? "\(words) · replaces the version you published" : "\(words) · a new article"
    }
}

/// What happened, relay by relay, in the words of the relays.
struct DeliveryReport: View {
    @ObservedObject var center: NostrCenter
    let id: UUID
    var onDone: () -> Void

    var body: some View {
        if let item = center.item(id) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    DeliverySymbol(item: item).font(.title2)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(DeliveryText.headline(item)).font(.system(.title2, design: .serif, weight: .semibold))
                            .accessibilityIdentifier("delivery-headline")
                        Text(DeliveryText.detail(item)).font(.callout).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
                    }
                }
                VStack(spacing: 0) {
                    ForEach(item.deliveries, id: \.relay) { delivery in
                        DeliveryRow(center: center, item: item, delivery: delivery)
                        if delivery.relay != item.deliveries.last?.relay { Divider() }
                    }
                }
                HStack {
                    if item.accepted > 0, let links = item.links {
                        Button("Copy Link") { Pasteboard.copy("nostr:" + (links.latest ?? links.exact)) }
                            .help("Always opens the newest version")
                        if links.latest != nil {
                            Button("Copy Link to This Version") { Pasteboard.copy("nostr:" + links.exact) }
                                .help("Opens exactly this version, also after you revise the article")
                        }
                    }
                    if item.accepted == 0, item.isSettled { Button("Try Again") { center.retry(id) } }
                    Spacer()
                    Button("Done", action: onDone).keyboardShortcut(.defaultAction)
                }
            }
        } else {
            VStack(spacing: 16) {
                Text("This is no longer in the outbox.").foregroundStyle(.quiet)
                Button("Done", action: onDone).keyboardShortcut(.defaultAction)
            }.frame(maxWidth: .infinity)
        }
    }
}

struct DeliveryRow: View {
    @ObservedObject var center: NostrCenter
    let item: OutboxItem
    let delivery: OutboxItem.Delivery

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(RelayName.short(delivery.relay))
            Spacer(minLength: 16)
            if delivery.status == .needsLogin, item.identityID == center.active?.id {
                Button("Allow Login") { Task { do { try await center.allowLogin(relay: delivery.relay, retrying: item.id) } catch { NSApp.presentError(error) } } }
                    .controlSize(.small).help("This relay wants to know who is publishing. It will see your public key.")
            }
            Text(DeliveryText.status(delivery, isCancelled: item.isCancelled)).foregroundStyle(.quiet).multilineTextAlignment(.trailing)
            if delivery.status == .waiting, !item.isSettled { ProgressView().controlSize(.mini) }
        }
        .font(.callout).padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}

struct DeliverySymbol: View {
    let item: OutboxItem
    var body: some View {
        switch item.state {
        case .delivered: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Published")
        case .sending: Image(systemName: "paperplane").foregroundStyle(.quiet).accessibilityLabel("Sending")
        case .waitingForKey: Image(systemName: "key").foregroundStyle(.orange).accessibilityLabel("Waiting for your key")
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Not published")
        case .cancelled: Image(systemName: "xmark.circle").foregroundStyle(.quiet).accessibilityLabel("Stopped")
        }
    }
}

enum DeliveryText {
    static func headline(_ item: OutboxItem) -> String {
        switch item.state {
        case .delivered: "Published"
        case .sending: "Publishing…"
        case .waitingForKey: "Waiting for your key"
        case .failed: "Not published yet"
        case .cancelled: item.accepted > 0 ? "Stopped early" : "Stopped"
        }
    }

    static func detail(_ item: OutboxItem) -> String {
        switch item.state {
        case .delivered(let accepted, let total): "Accepted by \(accepted) of \(total) \(total == 1 ? "relay" : "relays")."
        case .sending: "Safe in the outbox. You can close this and keep writing."
        case .waitingForKey(let reason): reason
        case .failed: "No relay accepted it. Your text is unchanged, and it stays in the outbox."
        case .cancelled: item.accepted > 0 ? "\(item.accepted) of \(item.deliveries.count) relays already had it and may keep it." : "Nothing was accepted by a relay."
        }
    }

    static func status(_ delivery: OutboxItem.Delivery, isCancelled: Bool) -> String {
        switch delivery.status {
        case .accepted: "Accepted"
        case .rejected: delivery.message.isEmpty ? "Refused" : "Refused: " + reason(delivery.message)
        case .needsLogin: "Wants to know who you are"
        case .unreachable: "Couldn't reach it"
        case .waiting: isCancelled ? "Not sent" : (delivery.attempts == 0 ? "Sending" : "Trying again")
        }
    }

    /// "blocked: members only" reads better without the machine prefix.
    private static func reason(_ message: String) -> String {
        guard let colon = message.firstIndex(of: ":"), message[..<colon].allSatisfy({ $0.isLetter || $0 == "-" }) else { return message }
        let rest = message[message.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? message : rest
    }
}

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

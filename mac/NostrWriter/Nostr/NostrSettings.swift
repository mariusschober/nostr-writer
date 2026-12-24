import AppKit
import KeyboardShortcuts
import SwiftUI
import WriterFoundation
import WriterNostr

extension KeyboardShortcuts.Name {
    /// No default: a global shortcut is the author's to give.
    static let quickPost = Self("quickPost")
}

/// The author's name on Nostr and the relays, as parts of the page of settings.
struct NostrSettingsView: View {
    @ObservedObject var center: NostrCenter
    @State private var isAdding = false
    @State private var removing: NostrIdentity?
    @State private var problem: String?
    @State private var proposal: (write: [RelayURL], private: [RelayURL])?
    @State private var isSearching = false
    @AppStorage(PublishWords.patternKey) private var pattern = ""
    @AppStorage(NostrCenter.pictureServersKey) private var pictureServers = ""
    @AppStorage("quickPostInMenuBar") private var quickPostInMenuBar = false

    var body: some View {
        Group {
            Section("Your name on Nostr") {
                if center.identities.isEmpty {
                    LabeledContent("Not set up") { Button("Set Up…") { isAdding = true } }
                } else {
                    ForEach(center.identities) { identity in
                        HStack {
                            IdentityLabel(identity: identity)
                            if identity.id == center.active?.id, center.identities.count > 1 { Text("In use").font(.caption).foregroundStyle(.quiet) }
                            Spacer()
                            Menu {
                                if identity.id != center.active?.id { Button("Use This Identity") { run { try await center.activate(identity.id) } } }
                                Button("Copy Public Key") { Pasteboard.copy(identity.npub) }
                                if identity.canSign { Button("Copy Private Key for Backup") { run { Pasteboard.copySecret(try await center.exportSecret(identity.id)) } } }
                                Divider()
                                Button("Remove from This Mac…", role: .destructive) { removing = identity }
                            } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Identity options")
                        }
                    }
                    Button("Add Another…") { isAdding = true }
                }
            }
            .task { _ = try? await center.services() }
            .sheet(isPresented: $isAdding) {
                IdentitySetup(center: center, intro: "Your articles are signed with a key only you hold.", onReady: { isAdding = false }, onCancel: { isAdding = false })
                    .padding(24).frame(width: 480)
            }
            .confirmationDialog("Remove this identity from your Mac?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { identity in
                Button("Remove", role: .destructive) { run { try await center.remove(identity.id) } }
            } message: { identity in
                Text(identity.canSign
                     ? "Its private key is deleted from your Keychain. Without a backup you can't publish as this identity again or read its encrypted drafts. What you published stays public."
                     : "What it published stays public.")
            }
            if center.active != nil {
                Section {
                    RelayListEditor(relays: center.relays.publicRelays) { list in change { $0.publicRelays = list } }
                } header: { Text("Publish to") } footer: { Text("Relays are independent servers. More of them make your writing harder to lose or silence.") }
                Section {
                    RelayListEditor(relays: center.relays.draftRelays) { list in change { $0.draftRelays = list } }
                } header: { Text("Private drafts") } footer: {
                    Text("Drafts are encrypted on your Mac before they leave it, and only for documents where you turn this on. Relays still see when and how much you save.")
                }
                Section {
                    TextField("Links open at", text: $pattern, prompt: Text(PublishWords.pattern))
                    TextField("Pictures go to", text: $pictureServers, prompt: Text("pictures.example.com"))
                } footer: { Text("Links: write {naddr} or {d} where the address belongs, for example on a site of your own. Pictures: used where your name has no public list of picture servers. A picture leaves this Mac only when you publish.") }
                Section {
                    LabeledContent("Relays from your other Nostr apps") {
                        if isSearching { ProgressView().controlSize(.small) } else { Button("Find…", action: find) }
                    }
                    if let proposal { proposalView(proposal) }
                }
            }
            Section("Shortcut for one sentence") {
                KeyboardShortcuts.Recorder("In any app", name: .quickPost)
                Toggle("Show in the menu bar", isOn: $quickPostInMenuBar)
                    .onChange(of: quickPostInMenuBar) { (NSApp.delegate as? AppDelegate)?.quickPost.updateMenuBarItem() }
            }
            if let problem { Problem(text: problem) }
        }
    }

    @ViewBuilder
    private func proposalView(_ proposal: (write: [RelayURL], private: [RelayURL])) -> some View {
        let write = proposal.write.map(\.description).filter { !center.relays.publicRelays.contains($0) }
        let hidden = proposal.private.map(\.description).filter { !center.relays.draftRelays.contains($0) }
        if write.isEmpty && hidden.isEmpty { Text("Nothing new found.").foregroundStyle(.quiet) }
        ForEach(write, id: \.self) { relay in
            LabeledContent(RelayName.short(relay)) { Button("Publish Here") { change { $0.publicRelays.append(relay) } } }
        }
        ForEach(hidden, id: \.self) { relay in
            LabeledContent(RelayName.short(relay)) { Button("Use for Drafts") { change { $0.draftRelays.append(relay) } } }
        }
    }

    private func find() {
        isSearching = true
        Task {
            defer { isSearching = false }
            do { proposal = try await center.proposedRelays() } catch { problem = error.localizedDescription }
        }
    }

    private func change(_ body: @escaping (inout RelaySettings) -> Void) {
        run { var settings = center.relays; body(&settings); try await center.save(settings) }
    }

    private func run(_ body: @escaping @MainActor () async throws -> Void) {
        Task { do { try await body(); problem = nil } catch { problem = error.localizedDescription } }
    }
}

private struct RelayListEditor: View {
    let relays: [String]
    var onChange: ([String]) -> Void
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        ForEach(relays, id: \.self) { relay in
            HStack {
                Text(RelayName.short(relay))
                Spacer()
                Button { onChange(relays.filter { $0 != relay }) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).accessibilityLabel("Remove \(RelayName.short(relay))")
            }
        }
        HStack {
            TextField("Add a relay", text: $text, prompt: Text("relay.example.com")).labelsHidden().onSubmit(add)
            Button("Add", action: add).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        if let problem { Problem(text: problem) }
    }

    private func add() {
        do {
            let relay = try RelaySettings.normalized(text)
            if !relays.contains(relay) { onChange(relays + [relay]) }
            text = ""; problem = nil
        } catch { problem = error.localizedDescription }
    }
}

import AppKit
import SwiftUI
import WriterNostr

struct IdentityLabel: View {
    let identity: NostrIdentity
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: identity.canSign ? "person.crop.circle.fill" : "eye").foregroundStyle(.quiet)
            Text(identity.label.isEmpty ? Self.short(identity.npub) : identity.label).lineLimit(1)
        }
        .font(.callout).help(identity.npub).accessibilityElement(children: .combine)
    }
    static func short(_ npub: String) -> String { npub.count > 20 ? npub.prefix(10) + "…" + npub.suffix(6) : npub }
}

/// Bring a key or make one. Nothing is stored until the author confirms.
struct IdentitySetup: View {
    private enum Choice { case start, paste, create }

    @ObservedObject var center: NostrCenter
    let intro: String
    var onReady: () -> Void
    var onCancel: () -> Void

    @State private var choice = Choice.start
    @State private var text = ""
    @State private var fresh: NostrSecretKey?
    @State private var hasSaved = false
    @State private var isWorking = false
    @State private var problem: String?
    @SwiftUI.FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(headline).font(.system(.title, design: .serif, weight: .semibold))
                Text(explanation).font(.callout).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
            }
            switch choice {
            case .start:
                HStack(spacing: 12) {
                    option("I have a key", "Paste the nsec from another Nostr app.", "key") { choice = .paste; fieldFocused = true }
                    option("Create a new one", "Takes a second. No email, no password.", "sparkles") { fresh = .generate(); choice = .create }
                }
            case .paste:
                VStack(alignment: .leading, spacing: 8) {
                    SecureField("nsec1…", text: $text).textFieldStyle(.roundedBorder).focused($fieldFocused)
                        .accessibilityIdentifier("identity-key").onSubmit(save)
                    if let preview { Text(preview).font(.callout).foregroundStyle(.quiet).textSelection(.enabled) }
                    else if !text.isEmpty { Text("This isn’t a Nostr key yet.").font(.callout).foregroundStyle(.quiet) }
                }
            case .create:
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(IdentityLabel.short(fresh?.publicKey.npub ?? "")).font(.system(.body, design: .monospaced))
                        Spacer()
                        Button("Copy Private Key") { if let fresh { Pasteboard.copySecret(fresh.nsec) } }
                    }
                    Toggle("I saved my private key in a safe place", isOn: $hasSaved).accessibilityIdentifier("identity-saved")
                }
            }
            if let problem { Problem(text: problem) }
            HStack {
                if choice != .start { Button("Back") { choice = .start; text = ""; fresh = nil; hasSaved = false; problem = nil } }
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction).keepsKeyFromScreenSharing()
                if choice != .start {
                    Button("Continue", action: save).keyboardShortcut(.defaultAction).disabled(!canSave || isWorking)
                        .accessibilityIdentifier("identity-continue")
                }
            }
        }
    }

    private var headline: String {
        switch choice {
        case .start: "Publish as yourself"
        case .paste: "Paste your key"
        case .create: "Your new identity"
        }
    }
    private var explanation: String {
        switch choice {
        case .start: intro
        case .paste: "It is kept in your Mac’s Keychain. Nostr Writer uses it only to sign what you publish and to encrypt your drafts."
        case .create: "This key is your identity on Nostr. Nobody can reset it for you, so save it before you continue. Your password manager is a good place."
        }
    }

    private func option(_ title: String, _ detail: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: symbol).font(.title2).foregroundStyle(.tint)
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.quiet).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14).frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12)).contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private enum Entered { case secret(NostrSecretKey), readOnly(NostrPublicKey) }
    private var entered: Entered? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .publicKey(let key)? = try? NIP19.decode(text) { return .readOnly(key) }
        return (try? NostrSecretKey.parse(text)).map(Entered.secret)
    }
    private var preview: String? {
        switch entered {
        case .secret(let key): "You are \(IdentityLabel.short(key.publicKey.npub))"
        case .readOnly(let key): "\(IdentityLabel.short(key.npub)) is a public key. Paste the matching nsec to publish."
        case nil: nil
        }
    }
    private var canSave: Bool {
        switch choice {
        case .start: false
        case .paste: entered != nil
        case .create: hasSaved && fresh != nil
        }
    }

    private func save() {
        guard canSave, !isWorking else { return }
        isWorking = true; problem = nil
        Task {
            defer { isWorking = false }
            do {
                if choice == .create, let fresh { try await center.add(fresh, label: "") }
                else {
                    switch entered {
                    case .secret(let key): try await center.add(key, label: ""); center.lookUpName()
                    case .readOnly(let key): try await center.addReadOnly(key); center.lookUpName()
                    case nil: return
                    }
                }
                text = ""; fresh = nil
                if center.active?.canSign == true { onReady() }
                else { problem = "This identity can only read. Paste its nsec to publish."; choice = .paste }
            } catch { problem = error.localizedDescription }
        }
    }
}

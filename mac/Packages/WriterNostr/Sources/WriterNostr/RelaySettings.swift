import Foundation
import WriterFoundation

/// Relays one identity uses. Public and private lists never mix, and each
/// permission belongs to one list or one relay.
public struct RelaySettings: Codable, Hashable, Sendable {
    /// Where articles and notes go.
    public var publicRelays: [String]
    /// Where encrypted drafts go. Empty until the author chooses.
    public var draftRelays: [String] = []
    /// Relays allowed to learn which identity is connecting (NIP-42).
    public var loginRelays: Set<String> = []

    public init(publicRelays: [String] = RelaySettings.suggested) { self.publicRelays = publicRelays }

    /// Well-known open relays, shown and editable before the first publication.
    public static let suggested = ["wss://relay.damus.io", "wss://nos.lol", "wss://relay.primal.net"]

    /// Only a debug build talks to a relay on the same machine without encryption.
    private static var rules: RelayURLConfiguration {
        #if DEBUG
        .developer
        #else
        .production
        #endif
    }
    public static func urls(_ texts: [String]) -> [RelayURL] { texts.compactMap { try? RelayURL(normalizing: $0, configuration: rules) } }
    public var publicURLs: [RelayURL] { Self.urls(publicRelays) }
    public var draftURLs: [RelayURL] { Self.urls(draftRelays) }

    /// Accepts what people type: `nos.lol` is as good as `wss://nos.lol`.
    public static func normalized(_ text: String) throws -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return try RelayURL(normalizing: text.isEmpty || text.contains("://") ? text : "wss://" + text).description
    }
}

public actor RelaySettingsStore {
    private static let name = "relays.json"
    private let folder: DurableFolder
    private var values: [String: RelaySettings]

    public init(folder: DurableFolder) throws {
        self.folder = folder
        values = try folder.load([String: RelaySettings].self, from: Self.name) ?? [:]
    }

    public func settings(for identityID: UUID) -> RelaySettings { values[identityID.uuidString] ?? RelaySettings() }

    public func save(_ settings: RelaySettings, for identityID: UUID) throws {
        var next = values
        next[identityID.uuidString] = settings
        try folder.save(next, to: Self.name)
        values = next
    }

    /// Answers a relay's challenge only when the author allowed that relay.
    public nonisolated func authenticator(vault: NostrIdentityVault) -> @Sendable (UUID) -> RelayAuthenticator {
        { [self] identityID in
            { relay, challenge in
                guard await self.settings(for: identityID).loginRelays.contains(relay.description),
                      let author = try? await vault.identity(identityID)?.publicKey else { return nil }
                return try? await vault.sign(RelayLists.authentication(author: author, relay: relay, challenge: challenge, now: Clock.now()), as: identityID)
            }
        }
    }
}

/// The public name attached to a key, looked up so people recognize themselves.
public enum NostrProfile {
    public static func name(in events: [NostrEvent]) -> String? {
        guard let newest = ReplaceableOrdering.winner(of: events.filter { $0.kind == 0 }.compactMap(\.replaceable)),
              let event = events.first(where: { $0.id == newest.eventID }),
              let profile = try? StrictJSONParser.parse(event.content.utf8) else { return nil }
        for key in ["display_name", "name"] {
            let name = RelayText.sanitized(profile[key]?.string).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { return String(name.prefix(60)) }
        }
        return nil
    }
}

import Foundation

/// The right to a place the author chose. It ends with its last user.
final class SelectedSourceLease: Sendable {
    let url: URL
    init(acquired url: URL) { self.url = url }
    deinit { url.stopAccessingSecurityScopedResource() }
}

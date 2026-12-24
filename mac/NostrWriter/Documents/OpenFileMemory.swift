import Foundation
import WriterFoundation

/// What others can know of an open text, kept away from the keyboard: it reads
/// the whole text at every save.
final class OpenFileMemory: Sendable {
    private let queue = DispatchQueue(label: "OpenFileMemory", qos: .utility)
    /// Only used on the queue.
    nonisolated(unsafe) private var memory: FileMemory?

    init(opened text: Data) { queue.async { [self] in memory = FileMemory(opened: String(decoding: text, as: UTF8.self)) } }

    /// The page was written to the file.
    func saved(_ text: Data) { queue.async { [self] in memory?.saved(String(decoding: text, as: UTF8.self)) } }

    /// Others have written `theirs`. Returns what belongs on the page.
    func takeIn(_ theirs: Data, page: Data) async -> Data {
        await withCheckedContinuation { done in
            queue.async { [self] in
                let text = memory?.takeIn(String(decoding: theirs, as: UTF8.self), page: String(decoding: page, as: UTF8.self)).text
                done.resume(returning: text.map { Data($0.utf8) } ?? page)
            }
        }
    }
}

/// A version of a file that a cloud drive didn't take and put aside.
struct PutAside: Sendable {
    let bytes: Data
    /// Its words are in the text now.
    let settle: @Sendable () -> Void
}

/// Where such versions come from. Tests bring their own.
struct CloudVersions: Sendable {
    var unresolved: @Sendable (URL) -> [PutAside]
    /// Called once the text that holds all of them is saved.
    var clear: @Sendable (URL) -> Void

    static let system = CloudVersions { url in
        (NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []).compactMap { version in
            guard let bytes = try? Data(contentsOf: version.url), SourceSnapshot.firstInvalidUTF8Offset(in: bytes) == nil else { return nil }
            // The version itself stays on this side of the seam.
            nonisolated(unsafe) let version = version
            return PutAside(bytes: bytes) { version.isResolved = true }
        }
    } clear: { url in
        // Only once none is left that nobody could read.
        guard NSFileVersion.unresolvedConflictVersionsOfItem(at: url)?.isEmpty != false else { return }
        try? NSFileVersion.removeOtherVersionsOfItem(at: url)
    }
}

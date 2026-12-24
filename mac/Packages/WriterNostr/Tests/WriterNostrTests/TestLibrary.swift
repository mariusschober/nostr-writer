import Foundation
@testable import WriterNostr

/// A folder of texts on one Mac, and its page.
actor TestLibrary: SyncedLibrary {
    var texts: [String: SharedText] = [:]
    var isWriting = false, isOneWay = false
    /// The disk isn't there.
    var isPulledOut = false
    private var earlier: [String: Ancestors] = [:]
    private(set) var puts = 0
    func set(_ change: @Sendable (isolated TestLibrary) -> Void) { change(self) }
    func write(_ id: String, _ text: String, name: String? = nil) { if texts[id] == nil { texts[id] = SharedText(id: id, name: name ?? "Text.md", text: text) } else { texts[id]!.text = text; if let name { texts[id]!.name = name } } }
    func numbers() -> [String] { isPulledOut ? [] : texts.keys.sorted() }
    func text(_ id: String) -> SharedText? { isPulledOut ? nil : texts[id] }
    func put(_ version: SyncedVersion, of id: String, over before: SharedText?) -> Bool {
        guard !isWriting, !isPulledOut, texts[id]?.text == before?.text || before == nil && texts[id]?.isInTrash == true else { return false }
        puts += 1
        var side = version.side; side.asideGone = [:]
        texts[id] = SharedText(id: id, name: version.name, text: version.text, side: side, isInTrash: version.isInTrash)
        return true
    }
    func takesIn() -> Bool { !isOneWay }
    func ancestors(of id: String) -> any SyncAncestors { if let one = earlier[id] { return one }; let one = Ancestors(300); earlier[id] = one; return one }
    func card() -> (called: String, drive: String?) { ("Test’s MacBook", isOneWay ? "iCloud Drive" : nil) }
}

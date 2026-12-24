import AppKit
import WriterFoundation
import WriterStorage

enum DocumentConflictError: LocalizedError, Sendable {
    case changedAgain, unavailable
    var errorDescription: String? {
        switch self {
        case .changedAgain: "The file has just been changed by another app. Your text is safe; try again in a moment."
        case .unavailable: "This isn’t possible at the moment. Your text is safe."
        }
    }
}

/// Watches the file for words from other apps and brings them onto the page.
/// Nobody is asked: both versions become one text, and both are kept.
@MainActor
final class DocumentFileLifecycle {
    private weak var document: WriterDocument?
    private let files = CoordinatedSourceFiles()
    private var checkTask: Task<Void, Never>?
    private var putAside: Task<Void, Never>?
    private var needsCheck = false
    private var stopped = false
    private var asked: ContinuousClock.Instant?
    /// Words are waiting until the hands rest.
    private(set) var waitsForRest = false

    var cloud = CloudVersions.system

    init(document: WriterDocument) { self.document = document }

    func scheduleCheck() {
        guard !stopped else { return }
        needsCheck = true
        guard checkTask == nil else { return }
        checkTask = Task { [weak self] in
            guard let self else { return }
            while self.needsCheck, !Task.isCancelled, !self.stopped, self.document?.isLifecycleTransitionActive != true {
                self.needsCheck = false
                _ = await self.check(atOnce: false)
            }
            self.checkTask = nil
        }
    }

    func resumeAfterTransition() { if needsCheck { scheduleCheck() } }

    /// Before the page is saved: doesn't wait for a pause.
    func takeInNow() async -> Bool { await check(atOnce: true) }

    /// True if the page can be saved now.
    func check(atOnce: Bool) async -> Bool {
        guard let document, !stopped else { return false }
        await document.awaitSourceSaves()
        guard !document.isLifecycleTransitionActive else { needsCheck = true; return false }
        guard let url = document.fileURL, document.savedFile != nil else { waitsForRest = false; return true }
        // A long sentence without a pause doesn't keep the file waiting for ever,
        // but a character that is being composed always comes to its end.
        let first = asked ?? .now
        if document.isComposing || !atOnce && !document.isResting && .now - first < .seconds(10) {
            asked = first; waitsForRest = true
            document.waitForRest()
            return false
        }
        asked = nil; waitsForRest = false
        let external: SourceFileRead
        do { external = try await files.read(url, excluding: document) }
        catch SourceFileError.invalidUTF8 { return await setAside(url) }
        catch { return false } // Missing or locked: saving finds a way.
        guard !stopped, document.fileURL == url, let mine = document.session?.snapshot, let base = document.savedFile?.source else { return false }
        guard !document.isSavingSource, !document.isLifecycleTransitionActive else { needsCheck = true; return false }
        // Bytes decide, not when a message came: it may be about our own save.
        // The date is noted all the same, or AppKit would refuse the next save.
        if external.bytes == base.utf8 { document.fileModificationDate = external.modificationDate }
        else if external.bytes == mine.utf8 { document.acknowledge(external) }
        else {
            switch await bringIn(external.bytes, at: url, then: { document.acknowledge(external) }) {
            case .done: if document.needsSaving, !atOnce { Task { await document.saveNow() } }
            case .later: return false
            case .again: needsCheck = true; return atOnce ? await check(atOnce: true) : false
            }
        }
        return true
    }

    private enum Outcome { case done, later, again }

    /// Words from outside become part of the page. Both sides are kept as versions.
    private func bringIn(_ theirs: Data, at url: URL, then: () -> Void) async -> Outcome {
        guard let document, let mine = document.session?.snapshot else { return .later }
        let result = await document.memory(of: mine).takeIn(theirs, page: mine.utf8)
        guard !stopped else { return .later }
        guard document.session?.snapshot.utf8 == mine.utf8, document.fileURL == url else { return .again }
        guard !document.isComposing else { waitsForRest = true; document.waitForRest(); return .later }
        document.keepVersion(.elsewhere)
        if let other = try? SourceSnapshot(documentID: mine.documentID, revision: mine.revision, utf8: theirs) { document.keepVersion(.elsewhere, of: other) }
        let changed = document.takeIn(result, named: "Changes from Another App")
        then()
        document.notice = PageNotice(text: Self.message(changed.count))
        return .done
    }

    /// Of two Macs that wrote, a cloud drive takes one version and puts the other
    /// aside. Its words come in the same way; nobody has to choose.
    func takeInPutAside() async {
        // Opening a text and the drive's own message can come together. One after
        // the other, or both would bring in the same words.
        let before = putAside
        let task = Task { await before?.value; await bringInPutAside() }
        putAside = task
        await task.value
    }

    private func bringInPutAside() async {
        guard let document, !stopped, let url = document.fileURL, document.savedFile != nil else { return }
        let source = cloud, others = await Task.detached { source.unresolved(url) }.value
        guard !others.isEmpty else { return }
        for other in others {
            var outcome = Outcome.again
            for _ in 0..<20 where outcome != .done {
                while document.isComposing, !stopped { try? await Task.sleep(for: .milliseconds(200)) }
                outcome = document.session?.snapshot.utf8 == other.bytes ? .done : await bringIn(other.bytes, at: url) {}
            }
            // What couldn't be taken in stays where the drive put it.
            guard outcome == .done else { return }
        }
        guard await document.saveNow(), !document.needsSaving, document.fileURL == url else { return }
        await Task.detached { others.forEach { $0.settle() }; source.clear(url) }.value
    }

    static func message(_ count: Int) -> String {
        let numbers = ["", "one sentence", "two sentences", "three sentences", "four sentences", "five sentences", "six sentences", "seven sentences", "eight sentences", "nine sentences"]
        guard count > 0 else { return "Nothing is lost. Another app changed this text." }
        return "Nothing is lost. Another app changed \(count < numbers.count ? numbers[count] : "\(count) sentences"), and \(count == 1 ? "it is" : "they are") marked."
    }

    /// The file isn't a text any more. It stays under a name of its own, and the
    /// page is written where it belongs.
    private func setAside(_ url: URL) async -> Bool {
        guard let document else { return false }
        let name = url.deletingPathExtension().lastPathComponent, folder = url.deletingLastPathComponent(), type = url.pathExtension
        func place(_ name: String) -> URL { folder.appending(path: type.isEmpty ? name : "\(name).\(type)") }
        let free = FileName.free("\(name) (from another app)") { FileManager.default.fileExists(atPath: place($0).path) }
        do { try FileManager.default.copyItem(at: url, to: place(free)) } catch { return false }
        guard document.overwrite(url) else { return false }
        document.notice = PageNotice(text: "Your text is safe. Another app wrote something else into its file; that is now “\(free)”.")
        return true
    }

    func stop() { stopped = true; checkTask?.cancel(); checkTask = nil }
}

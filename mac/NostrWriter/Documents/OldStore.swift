import Foundation
import Security
import WriterFoundation
import WriterStorage

/// The encrypted store of earlier builds. Only builds with an entitlement from
/// Apple could open it. What it holds is brought over once; the store itself
/// is never changed or deleted.
enum OldStore {
    private static var accessGroup: String? {
        guard ApplicationEnvironment.testSuite == nil, let task = SecTaskCreateFromSelf(nil) else { return nil }
        func value(_ name: String) -> Any? { SecTaskCopyValueForEntitlement(task, name as CFString, nil) }
        return (value("keychain-access-groups") as? [String])?.first ?? value("com.apple.application-identifier") as? String ?? value("application-identifier") as? String
    }

    private static func exists(in folder: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: "bootstrap.json").path) }

    static func history(in folder: URL) async throws -> HistoryJournal? {
        guard exists(in: folder), let accessGroup else { return nil }
        return try await RecoveryBootstrap().openHistoryJournal(root: folder, service: PrivateData.current.recoveryService, accessGroup: accessGroup)
    }

    /// Folders, pins, settings and texts that were never saved to a file.
    @MainActor
    static func bringOver(to desk: WriterDesk) async {
        guard desk.library.hasOldStore != true, exists(in: desk.folder), let accessGroup,
              let store = try? await RecoveryBootstrap().open(root: desk.folder, service: PrivateData.current.recoveryService, accessGroup: accessGroup) else { return }
        await bringOver(from: store, to: desk)
    }

    @MainActor
    static func bringOver(from store: DocumentStore, to desk: WriterDesk) async {
        guard let records = try? await store.catalogRecords(), let latest = try? await store.allDocumentMetadata() else { return }
        let quickNote = UUID(uuidString: "6E6F7374-7200-4000-8000-717569636B00")!
        var isComplete = true
        for record in records {
            let path = record.location.flatMap(URL.init(string:))?.standardizedFileURL.path
            if record.isFolder == true {
                if record.isVisible, let path, let bookmark = record.bookmark, !desk.library.folders.contains(where: { $0.path == path }) {
                    desk.changeLibrary { $0.folders.append(.init(bookmark: bookmark, path: path)) }
                }
                continue
            }
            var note = desk.note(record.id)
            note.pictures = note.pictures ?? record.managedAssets.flatMap { try? JSONEncoder().encode($0) }
            note.pictureFolder = note.pictureFolder ?? record.assetFolderBookmark
            note.exportOptions = note.exportOptions ?? record.exportOptions
            note.textImport = note.textImport ?? record.textImport.flatMap { try? JSONEncoder().encode($0) }
            note.parent = note.parent ?? record.parentID
            desk.keep(note, for: record.id)
            if record.isVisible, let path, desk.library.texts[record.id.uuidString] == nil {
                desk.changeLibrary {
                    $0.texts[record.id.uuidString] = .init(path: path, bookmark: record.bookmark, title: record.title, openedAt: record.updatedAt, isPinned: record.isPinned, digest: record.savedDigest)
                }
            }
        }
        for entry in latest {
            let id = entry.documentID.rawValue, record = records.first { $0.id == id }
            guard record?.savedDigest != entry.latestDigest || id == quickNote else { continue }
            guard case .complete(let durable)? = try? await store.recover(entry.documentID) else { isComplete = false; continue }
            let text = durable.source.utf8
            guard !text.isEmpty else { continue }
            if id == quickNote {
                if desk.quickNote.isEmpty { desk.quickNote = String(decoding: text, as: UTF8.self) }
                continue
            }
            await desk.versions.keep(text, of: id, reason: .closed, at: record?.updatedAt ?? Date().timeIntervalSince1970)
            // Running twice never makes a second copy.
            let title = (record?.title ?? "text").replacing(/\.(md|txt)$/, with: ""), copies = (try? FileManager.default.contentsOfDirectory(at: desk.home, includingPropertiesForKeys: nil)) ?? []
            guard !copies.contains(where: { $0.lastPathComponent.hasPrefix("Recovered, ") && (try? Data(contentsOf: $0)) == text }) else { continue }
            // Whole before it has its name, and never over another file.
            let place = desk.newPlace(named: FileName.clean("Recovered, \(title)")), half = desk.home.appending(path: ".\(UUID().uuidString)")
            do {
                try text.write(to: half, options: .withoutOverwriting)
                try FileManager.default.moveItem(at: half, to: place)
            } catch { try? FileManager.default.removeItem(at: half); isComplete = false }
        }
        if isComplete { desk.changeLibrary { $0.hasOldStore = true } }
    }
}

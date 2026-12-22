import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WriterExport
import WriterFoundation
import WriterStorage

extension WriterDocument {
    /// The text, its images and nothing private, as an ordinary ZIP.
    @objc func exportArchive(_ sender: Any?) {
        guard let window = windowControllers.first?.window, window.attachedSheet == nil, let source = sessionSnapshot else { return }
        Task {
            let found = await assets.exportImages(for: source)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.zip]; panel.nameFieldStringValue = "\(exportName).zip"
            panel.message = found.missing == 0 ? "The archive holds your text and its images. Your writing history and keys stay on this Mac."
                : "\(found.missing == 1 ? "One image" : "\(found.missing) images") can't be read and won't be in the archive. Your writing history and keys stay on this Mac."
            guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
            do {
                let archive = DocumentArchive(title: exportName, source: source.utf8, images: found.images)
                try await ExportedFile.write(Task.detached { try archive.data() }.value, to: url)
            } catch { presentError(error) }
        }
    }

    /// Everything the app recorded, deleted words included. Always encrypted.
    @objc func exportPrivateHistory(_ sender: Any?) {
        guard let window = windowControllers.first?.window, window.attachedSheet == nil else { return }
        let close = { [weak window] in if let window, let sheet = window.attachedSheet { window.endSheet(sheet) } }
        window.beginSheet(NSWindow(contentViewController: NSHostingController(rootView: PrivateExportSheet(create: { [weak self] in
            guard let self, let export = try await self.privateHistory() else { return nil }
            return try await Task.detached { try PrivateFile.seal(export.archive()) }.value
        }, name: exportName, onClose: close))))
    }

    func privateHistory() async throws -> PrivateHistoryExport? {
        guard let library = recoveryLibrary, let source = sessionSnapshot else { return nil }
        await flushHistoryNow()
        let journal = try await library.historyJournal()
        let records = try await journal.records(documentID: source.documentID).map(\.record)
        guard !records.isEmpty else { return nil }
        return PrivateHistoryExport(title: exportName, source: source, records: records,
                                    gaps: try await journal.gaps(documentID: source.documentID), annotations: annotations)
    }
}

private struct PrivateExportSheet: View {
    let create: () async throws -> (file: Data, key: String)?
    let name: String
    var onClose: () -> Void

    @State private var key: String?
    @State private var isSaved = false
    @State private var isWorking = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Private writing history").font(.system(.title, design: .serif, weight: .semibold))
            if let key {
                Text("The file is saved. This key is the only way to open it, and it is shown only now.")
                Text(key).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: .rect(cornerRadius: 8))
                Button("Copy Key") { Pasteboard.copySecret(key) }
                Text("Keep the key apart from the file. Whoever has both can read everything you wrote and deleted.")
                    .foregroundStyle(.secondary)
                Toggle("I have saved the key", isOn: $isSaved)
            } else {
                Text("This file holds every recorded edit of this text: the words you deleted, the words you added and the times.")
                Text("It is encrypted with a new key that you receive once. If you lose the key, nobody can open the file. Nostr Writer never uploads it.")
                    .foregroundStyle(.secondary)
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            HStack {
                Spacer()
                if key == nil {
                    Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                    Button("Create File…") { Task { await save() } }.keyboardShortcut(.defaultAction).disabled(isWorking)
                } else {
                    Button("Done", action: onClose).keyboardShortcut(.defaultAction).disabled(!isSaved)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true).padding(24).frame(width: 480)
    }

    private func save() async {
        isWorking = true; problem = nil
        defer { isWorking = false }
        do {
            guard let made = try await create() else { problem = "Nothing was recorded for this text yet."; return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.nostrWriterPrivate]; panel.nameFieldStringValue = "\(name).nwprivate"
            guard await panel.begin() == .OK, let url = panel.url else { return }
            try await ExportedFile.write(made.file, to: url)
            key = made.key
        } catch { problem = "The file could not be made: \(error.localizedDescription)" }
    }
}

extension UTType {
    static var nostrWriterPrivate: UTType { UTType(filenameExtension: "nwprivate") ?? .data }
}

/// Opening what the export commands made.
@MainActor
enum ArchiveOpening {
    static func openArchive() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]; panel.title = "Open Document Archive"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    let data = try await CoordinatedSourceFiles().readBinaryInput(url, maximumBytes: 128 * 1024 * 1024)
                    let archive = try await Task.detached { try DocumentArchive(data: data) }.value
                    let place = NSOpenPanel()
                    place.canChooseDirectories = true; place.canChooseFiles = false; place.canCreateDirectories = true
                    place.prompt = "Restore Here"; place.message = "Choose where the folder “\(name(archive))” should go."
                    guard await place.begin() == .OK, let parent = place.url else { return }
                    let file = try restore(archive, into: parent)
                    _ = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: true)
                } catch { NSApp.presentError(error) }
            }
        }
    }

    /// An existing folder is never touched; the new one gets a number instead.
    static func restore(_ archive: DocumentArchive, into parent: URL) throws -> URL {
        let base = name(archive)
        for number in 1...99 {
            let folder = parent.appending(path: number == 1 ? base : "\(base) \(number)", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: folder.path) { continue }
            return try archive.restore(to: folder, name: base)
        }
        throw SourceFileError.alreadyExists
    }

    private static func name(_ archive: DocumentArchive) -> String {
        let clean = String(archive.title.map { "/:\\\n".contains($0) ? "-" : $0 }.prefix(80)).trimmingCharacters(in: .whitespaces)
        return clean.isEmpty || clean.hasPrefix(".") ? "Restored text" : clean
    }

    static func openPrivateHistory() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.nostrWriterPrivate]; panel.title = "Open Private Writing History"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    let data = try await CoordinatedSourceFiles().readBinaryInput(url, maximumBytes: 128 * 1024 * 1024)
                    let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
                    window.title = "Private Writing History"; window.isReleasedWhenClosed = false
                    window.contentViewController = NSHostingController(rootView: PrivateOpenView(file: data, name: url.deletingPathExtension().lastPathComponent, onClose: { [weak window] in window?.close() }))
                    window.center(); window.makeKeyAndOrderFront(nil)
                } catch { NSApp.presentError(error) }
            }
        }
    }
}

private struct PrivateOpenView: View {
    let file: Data
    let name: String
    var onClose: () -> Void
    @State private var key = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Paste the key that belongs to “\(name)”.")
            SecureField("Key", text: $key).textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel("Key")
            Text("The history is then saved as an ordinary ZIP file that anyone with access to it can read.")
                .font(.callout).foregroundStyle(.secondary)
            if let problem { Text(problem).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                Button("Decrypt and Save…") { Task { await open() } }.keyboardShortcut(.defaultAction).disabled(key.isEmpty)
            }
        }
        .fixedSize(horizontal: false, vertical: true).padding(24).frame(width: 440)
    }

    private func open() async {
        do {
            let file = file, key = key
            let archive = try await Task.detached { try PrivateFile.open(file, key: key) }.value
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.zip]; panel.nameFieldStringValue = "\(name) history.zip"
            guard await panel.begin() == .OK, let url = panel.url else { return }
            try await ExportedFile.write(archive, to: url)
            onClose()
        } catch { problem = error.localizedDescription }
    }
}

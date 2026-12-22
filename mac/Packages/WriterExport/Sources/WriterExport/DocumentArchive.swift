import Foundation
import WriterFoundation
import ZIPFoundation

public enum ArchiveError: LocalizedError, Equatable, Sendable {
    case notAnArchive, tooLarge, unsafePath, altered, wrongKey, damaged

    public var errorDescription: String? {
        switch self {
        case .notAnArchive: "This file isn't a Nostr Writer archive."
        case .tooLarge: "This archive is larger than Nostr Writer accepts."
        case .unsafePath: "This archive tries to place files outside its own folder, so it was not opened."
        case .altered: "A file in this archive doesn't match the archive's list. Nothing was restored."
        case .wrongKey: "This key doesn't open this file. Check that you pasted all of it. A file that was changed can't be opened either."
        case .damaged: "This file is incomplete or damaged."
        }
    }
}

/// A document in a form that outlives this app: a plain ZIP with the exact
/// source, its images and a list of what is inside.
public struct DocumentArchive: Equatable, Sendable {
    public var title: String
    public var source: Data
    /// Image bytes by the path the text uses.
    public var images: [String: Data] = [:]
    /// The exported writing record, if the author chose to add it.
    public var writingRecord: Data?

    public init(title: String, source: Data, images: [String: Data] = [:], writingRecord: Data? = nil) {
        self.title = title; self.source = source; self.images = images; self.writingRecord = writingRecord
    }

    private struct Manifest: Codable {
        struct File: Codable { var path: String, bytes: Int, sha256: String }
        var format = "nostr-writer-archive", version = 1
        var title: String
        var created: String
        var files: [File]
    }
    private static let sourceName = "source.md", manifestName = "manifest.json", recordName = "writing-record.html", readMeName = "README.txt"
    private static let reserved: Set<String> = [sourceName, manifestName, recordName, readMeName]

    public func data(createdAt: Date = Date()) throws -> Data {
        var files: [(String, Data)] = [(Self.sourceName, source)]
        for (path, bytes) in images.sorted(by: { $0.key < $1.key }) {
            guard ZipFiles.isSafe(path), !Self.reserved.contains(path.lowercased()) else { throw ArchiveError.unsafePath }
            files.append((path, bytes))
        }
        if let writingRecord { files.append((Self.recordName, writingRecord)) }
        let manifest = Manifest(title: title, created: ISO8601DateFormatter().string(from: createdAt),
                                files: files.map { .init(path: $0.0, bytes: $0.1.count, sha256: SourceSnapshot.sha256($0.1).hex) })
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        files.append((Self.manifestName, try encoder.encode(manifest)))
        let about = """
        This is a document from Nostr Writer.

        source.md is the text itself, in plain Markdown. Any text editor opens it.
        Images are in the folders that the text refers to.
        manifest.json lists every file with its size and SHA-256 checksum.\(writingRecord == nil ? "" : "\nwriting-record.html shows how the text came about. It is not a proof that a human wrote it.")

        """
        files.append((Self.readMeName, Data(about.utf8)))
        return try ZipFiles.pack(files, date: createdAt)
    }

    /// Checks everything before it returns anything.
    public init(data: Data) throws {
        let files = try ZipFiles.unpack(data)
        guard let source = files[Self.sourceName], let list = files[Self.manifestName] else { throw ArchiveError.notAnArchive }
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: list), manifest.format == "nostr-writer-archive", manifest.version == 1 else { throw ArchiveError.notAnArchive }
        guard Set(manifest.files.map(\.path)).count == manifest.files.count,
              Set(manifest.files.map(\.path)) == Set(files.keys).subtracting([Self.manifestName, Self.readMeName]) else { throw ArchiveError.altered }
        for file in manifest.files {
            guard let bytes = files[file.path], bytes.count == file.bytes, SourceSnapshot.sha256(bytes).hex == file.sha256 else { throw ArchiveError.altered }
        }
        guard (try? SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: source)) != nil else { throw ArchiveError.damaged }
        title = manifest.title
        self.source = source
        writingRecord = files[Self.recordName]
        images = files.filter { !Self.reserved.contains($0.key) }
        // Only pictures belong here; anything else has no business on the author's disk.
        guard images.values.allSatisfy({ ImageInfo($0) != nil }) else { throw ArchiveError.altered }
    }

    /// Restores into a new folder, which must not exist yet. Returns the text file.
    public func restore(to folder: URL, name: String) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            for (path, bytes) in images {
                guard ZipFiles.isSafe(path) else { throw ArchiveError.unsafePath }
                let target = path.split(separator: "/").reduce(folder) { $0.appendingPathComponent(String($1)) }
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: target, options: .withoutOverwriting)
            }
            if let writingRecord { try writingRecord.write(to: folder.appendingPathComponent(Self.recordName), options: .withoutOverwriting) }
            let text = folder.appendingPathComponent(name).appendingPathExtension("md")
            try source.write(to: text, options: .withoutOverwriting)
            return text
        } catch {
            // The folder was created a moment ago by this call.
            try? manager.removeItem(at: folder)
            throw error
        }
    }
}

extension Data { var hex: String { map { String(format: "%02x", $0) }.joined() } }

/// ZIP files are untrusted input: sizes, names and kinds are checked first.
enum ZipFiles {
    static let maximumInput = 128 * 1024 * 1024, maximumOutput = 100 * 1024 * 1024 + 9 * 1024 * 1024
    static let maximumEntries = 4096, maximumRatio = 20

    static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 1024, !path.contains("\\"), !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count <= 8 && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 && !$0.contains(":") }
    }

    static func pack(_ files: [(String, Data)], date: Date, compressed: Bool = true) throws -> Data {
        let archive = try Archive(accessMode: .create)
        for (path, data) in files {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), modificationDate: date, compressionMethod: compressed ? .deflate : .none) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        guard let data = archive.data else { throw ArchiveError.damaged }
        return data
    }

    static func unpack(_ data: Data, maximumOutput: Int = maximumOutput, maximumRatio: Int? = nil) throws -> [String: Data] {
        guard data.count <= maximumInput else { throw ArchiveError.tooLarge }
        guard let archive = try? Archive(data: data, accessMode: .read, pathEncoding: nil) else { throw ArchiveError.notAnArchive }
        var result: [String: Data] = [:], names: Set<String> = [], total = 0, count = 0
        for entry in archive {
            try Task.checkCancellation()
            count += 1
            guard count <= maximumEntries else { throw ArchiveError.tooLarge }
            let path = entry.path
            if entry.type == .directory {
                guard isSafe(path.hasSuffix("/") ? String(path.dropLast()) : path) else { throw ArchiveError.unsafePath }
                continue
            }
            // Mac file systems ignore case and compose accents, so names that differ only there collide.
            guard entry.type == .file, isSafe(path), names.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw ArchiveError.unsafePath }
            guard entry.uncompressedSize <= UInt64(maximumOutput - total) else { throw ArchiveError.tooLarge }
            var bytes = Data()
            do {
                // The size in the file's own list can lie, so the real bytes are counted too.
                let checksum = try archive.extract(entry, bufferSize: 64 * 1024) { part in
                    guard total + bytes.count + part.count <= maximumOutput else { throw ArchiveError.tooLarge }
                    bytes.append(part)
                }
                guard checksum == entry.checksum else { throw ArchiveError.damaged }
            } catch let error as ArchiveError { throw error } catch is CancellationError { throw CancellationError() } catch { throw ArchiveError.damaged }
            total += bytes.count
            result[path] = bytes
        }
        guard count > 0 else { throw ArchiveError.notAnArchive }
        // Small files compress very well by nature; only a large result can be an attack.
        if let maximumRatio, total > 1024 * 1024, total > data.count * maximumRatio { throw ArchiveError.tooLarge }
        return result
    }
}

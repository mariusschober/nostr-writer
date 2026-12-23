import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A private folder whose files are either fully the old version or fully the
/// new one, also after a crash or power loss.
public struct DurableFolder: Sendable {
    public let url: URL

    public init(_ url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    public func folder(_ name: String) throws -> DurableFolder { try DurableFolder(url.appending(path: name, directoryHint: .isDirectory)) }

    public func write(_ data: Data, to name: String) throws {
        let temporary = url.appending(path: ".\(name).\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.systemError() }
        do {
            defer { close(descriptor) }
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    let count = Self.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                    if count < 0 { if errno == EINTR { continue }; throw Self.systemError() }
                    offset += count
                }
            }
            try Self.synchronize(descriptor)
            guard rename(temporary.path, url.appending(path: name).path) == 0 else { throw Self.systemError() }
        } catch { unlink(temporary.path); throw error }
        try synchronizeFolder()
    }

    public func read(_ name: String) throws -> Data? {
        do { return try Data(contentsOf: url.appending(path: name)) }
        catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile { return nil }
    }

    public func remove(_ name: String) throws {
        guard unlink(url.appending(path: name).path) == 0 || errno == ENOENT else { throw Self.systemError() }
        try synchronizeFolder()
    }

    public func names(withExtension type: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.path).filter { !$0.hasPrefix(".") && $0.hasSuffix("." + type) }.sorted()
    }

    public func save(_ value: some Encodable, to name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try write(encoder.encode(value), to: name)
    }

    public func load<T: Decodable>(_ type: T.Type, from name: String) throws -> T? {
        try read(name).map { try JSONDecoder().decode(type, from: $0) }
    }

    private func synchronizeFolder() throws {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.systemError() }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw Self.systemError() }
    }

    private static func write(_ descriptor: Int32, _ pointer: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        Darwin.write(descriptor, pointer, count)
        #else
        Glibc.write(descriptor, pointer, count)
        #endif
    }

    private static func synchronize(_ descriptor: Int32) throws {
        #if canImport(Darwin)
        // Plain fsync leaves data in the drive's cache on macOS.
        if fcntl(descriptor, F_FULLFSYNC) == 0 { return }
        #endif
        guard fsync(descriptor) == 0 else { throw systemError() }
    }

    private static func systemError() -> Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

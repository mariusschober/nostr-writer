import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Says that the app is running on a folder, so that a second one leaves it
/// alone. The system lets go of the lock when the process ends, however it ends.
public final class RunningMark: @unchecked Sendable {
    public enum Answer {
        /// The folder is ours. `endedBadly`: the app before didn't come to an orderly end.
        case ours(RunningMark, endedBadly: Bool)
        /// Another process has it.
        case taken(by: Int32?)
    }

    private let url: URL
    private let lock = NSLock()
    private var descriptor: Int32

    private init(_ url: URL, _ descriptor: Int32) { self.url = url; self.descriptor = descriptor }

    /// Nil if the folder can't be written; then there is nothing to share either.
    public static func take(in folder: URL) -> Answer? {
        let url = folder.appending(path: "Running")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for _ in 0..<20 {
            let wasThere = FileManager.default.fileExists(atPath: url.path)
            let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { return nil }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                let isTaken = errno == EWOULDBLOCK
                let holder = isTaken ? (try? String(contentsOf: url, encoding: .utf8)).flatMap { Int32($0) } : nil
                close(descriptor)
                return isTaken ? .taken(by: holder) : nil
            }
            // The one before may have taken its file away in this very moment.
            var held = stat(), there = stat()
            guard fstat(descriptor, &held) == 0, stat(url.path, &there) == 0, held.st_ino == there.st_ino else { close(descriptor); continue }
            let number = Data(String(getpid()).utf8)
            _ = ftruncate(descriptor, 0)
            _ = number.withUnsafeBytes { pwrite(descriptor, $0.baseAddress, $0.count, 0) }
            return .ours(RunningMark(url, descriptor), endedBadly: wasThere)
        }
        return nil
    }

    /// An orderly end.
    public func end() {
        lock.withLock {
            guard descriptor >= 0 else { return }
            unlink(url.path); close(descriptor); descriptor = -1
        }
    }

    deinit { if descriptor >= 0 { close(descriptor) } }
}

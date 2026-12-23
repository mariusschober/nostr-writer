import CoreServices
import Foundation

/// Tells when something changed in a few folders, and where.
final class FolderWatcher: @unchecked Sendable {
    /// Nil if a whole folder has to be looked through again.
    typealias Report = @Sendable ([String]?) -> Void
    private let queue = DispatchQueue(label: "FolderWatcher", qos: .utility)
    private let report: Report
    private var stream: FSEventStreamRef?

    init?(_ folders: [String], report: @escaping Report) {
        self.report = report
        guard !folders.isEmpty else { return nil }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        let heard: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let unclear = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagItemIsDir)
            let isUnclear = (0..<count).contains { flags[$0] & unclear != 0 }
            let changed = unsafeBitCast(paths, to: NSArray.self) as? [String]
            watcher.report(isUnclear ? nil : changed)
        }
        guard let new = FSEventStreamCreate(nil, heard, &context, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, flags) else { return nil }
        stream = new
        FSEventStreamSetDispatchQueue(new, queue)
        FSEventStreamStart(new)
    }

    /// Nothing is reported once this has returned.
    func stop() {
        queue.sync {
            guard let stream else { return }
            FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
            self.stream = nil
        }
    }
}

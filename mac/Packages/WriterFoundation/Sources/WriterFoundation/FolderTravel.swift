import Foundation

/// Some folders travel from Mac to Mac by themselves. A second way for the same
/// files would bring every text twice.
public enum FolderTravel {
    /// The name of what keeps this folder in step already, or nil.
    public static func drive(of folder: URL) -> String? {
        let place = folder.resolvingSymlinksInPath().standardizedFileURL, parts = place.pathComponents
        #if canImport(Darwin)
        if FileManager.default.isUbiquitousItem(at: place) { return "iCloud Drive" }
        #endif
        if parts.contains("Mobile Documents") { return "iCloud Drive" }
        if let at = parts.firstIndex(of: "CloudStorage"), at > 0, parts[at - 1] == "Library", parts.indices.contains(at + 1) {
            // "GoogleDrive-somebody@example.com" and "OneDrive-Personal"
            let name = parts[at + 1].split(separator: "-").first.map(String.init) ?? parts[at + 1]
            return ["GoogleDrive": "Google Drive", "iCloudDrive": "iCloud Drive"][name] ?? name
        }
        var above = place
        for _ in parts {
            if FileManager.default.fileExists(atPath: above.appending(path: ".dropbox").path) { return "Dropbox" }
            above = above.deletingLastPathComponent()
        }
        #if canImport(Darwin)
        if (try? place.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false { return "A server" }
        #endif
        return nil
    }
}

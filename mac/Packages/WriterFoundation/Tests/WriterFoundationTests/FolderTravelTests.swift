import Foundation
import XCTest
@testable import WriterFoundation

final class FolderTravelTests: XCTestCase {
    func testFoldersThatTravelByThemselves() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Travel \(UUID())"); defer { try? FileManager.default.removeItem(at: root) }
        func folder(_ path: String) throws -> URL { let url = root.appending(path: path, directoryHint: .isDirectory); try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true); return url }
        XCTAssertNil(FolderTravel.drive(of: try folder("Documents/Writer")))
        XCTAssertEqual(FolderTravel.drive(of: try folder("Library/CloudStorage/GoogleDrive-a@b.example/Writer")), "Google Drive")
        XCTAssertEqual(FolderTravel.drive(of: try folder("Library/CloudStorage/OneDrive-Personal")), "OneDrive")
        XCTAssertEqual(FolderTravel.drive(of: try folder("Library/Mobile Documents/com~apple~CloudDocs/Writer")), "iCloud Drive")
        let box = try folder("Box/Writer/Essays")
        try Data().write(to: root.appending(path: "Box/.dropbox"))
        XCTAssertEqual(FolderTravel.drive(of: box), "Dropbox")
    }
}

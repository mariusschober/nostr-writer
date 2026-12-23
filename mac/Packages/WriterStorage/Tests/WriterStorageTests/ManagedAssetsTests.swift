import XCTest
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import WriterStorage
import WriterFoundation

@MainActor
final class ManagedAssetsTests: XCTestCase {
    func testImageImportCopiesExactBytesAndNeverOverwritesOrFollowsLinks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nw-assets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source"), destination = root.appendingPathComponent("destination")
        for folder in [source, destination] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
        let pixels = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let data = NSMutableData(), image = try XCTUnwrap(pixels.makeImage())
        let encoder = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, image, nil); XCTAssertTrue(CGImageDestinationFinalize(encoder))
        let bytes = data as Data, original = root.appendingPathComponent("selected.png")
        try bytes.write(to: original)
        let io = ManagedAssets()
        let owned = try await io.importImage(original, documentName: "Café Draft.md", into: source, existing: [])
        XCTAssertEqual(owned.width, 2); XCTAssertEqual(owned.height, 2)
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent(owned.relativePath)), bytes)
        XCTAssertEqual(owned.markdownPath.removingPercentEncoding, owned.relativePath)
        try await io.copy([owned], from: source, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(owned.relativePath)), bytes)
        let neighbor = destination.appendingPathComponent("unrelated.png"), unrelated = Data("unrelated".utf8)
        try unrelated.write(to: neighbor)
        do { try await io.copy([owned], from: source, to: destination); XCTFail("Occupied destination must be refused") }
        catch { XCTAssertEqual(error as? SourceFileError, .alreadyExists) }
        XCTAssertEqual(try Data(contentsOf: neighbor), unrelated)
        let linkRoot = root.appendingPathComponent("symlink-root")
        try FileManager.default.createDirectory(at: linkRoot, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: linkRoot.appendingPathComponent("Pictures"), withDestinationURL: destination)
        do { _ = try await io.importImage(original, documentName: "Linked.md", into: linkRoot, existing: []); XCTFail("Symlink must be refused") }
        catch { XCTAssertEqual(error as? SourceFileError, .invalidLocation) }
        try Data("tampered".utf8).write(to: source.appendingPathComponent(owned.relativePath))
        do { try await io.verify([owned], in: source); XCTFail("Changed bytes must be refused") }
        catch { XCTAssertEqual(error as? SourceFileError, .externalChange) }
        XCTAssertEqual(try Data(contentsOf: original), bytes)
        let invalid = ManagedAsset(id: UUID(), relativePath: "../escape.png", digest: owned.digest, byteCount: 10, width: 1, height: 1)
        XCTAssertThrowsError(try invalid.validate())
        let tooLarge = ManagedAsset(id: UUID(), relativePath: "Valid.assets/test.png", digest: owned.digest, byteCount: 20*1024*1024+1, width: 1, height: 1)
        XCTAssertThrowsError(try tooLarge.validate())
        let tooManyPixels = ManagedAsset(id: UUID(), relativePath: "Valid.assets/test.png", digest: owned.digest, byteCount: 10, width: Int.max, height: 2)
        XCTAssertThrowsError(try tooManyPixels.validate())
        // Pictures of earlier builds stay where they are.
        XCTAssertNoThrow(try ManagedAsset(id: UUID(), relativePath: "Valid.assets/test.png", digest: owned.digest, byteCount: 10, width: 1, height: 1).validate())
        XCTAssertThrowsError(try ManagedAsset(id: UUID(), relativePath: "Pictures/run.command", digest: owned.digest, byteCount: 10, width: 1, height: 1).validate())
    }

    private func picture(_ type: UTType, side: Int = 8) throws -> Data {
        let pixels = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)), data = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { throw XCTSkip("No encoder for \(type)") }
        CGImageDestinationAddImage(encoder, try XCTUnwrap(pixels.makeImage()), nil)
        guard CGImageDestinationFinalize(encoder) else { throw XCTSkip("No encoder for \(type)") }
        return data as Data
    }

    func testPicturesGetNamesOneCanRead() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nw-pictures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let io = ManagedAssets(), png = try picture(.png)
        let first = try await io.importImage(png, named: "old kitchen knife.png", documentName: "Bread.md", into: root, existing: [])
        XCTAssertEqual(first.relativePath, "Pictures/old-kitchen-knife.png")
        let second = try await io.importImage(png, named: "old kitchen knife.png", documentName: "Bread.md", into: root, existing: [first])
        XCTAssertEqual(second.relativePath, "Pictures/old-kitchen-knife-2.png")
        let third = try await io.importImage(try picture(.tiff), named: nil, documentName: "Bread and salt.md", into: root, existing: [first, second])
        XCTAssertEqual(third.relativePath, "Pictures/Bread-and-salt-1.png")
        let gif = try await io.importImage(try picture(.gif), named: "wave.gif", documentName: "Bread.md", into: root, existing: [])
        XCTAssertEqual(gif.relativePath, "Pictures/wave.gif")
        do { _ = try await io.importImage(Data("no picture".utf8), named: "x.png", documentName: "Bread.md", into: root, existing: []); XCTFail("Only pictures") }
        catch { XCTAssertEqual(error as? SourceFileError, .notRegularFile) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Pictures").path).count, 4)
    }

    func testAPhotoOfAPhoneBecomesJPEG() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("nw-heic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let asset = try await ManagedAssets().importImage(try picture(.heic, side: 64), named: "IMG_0001.HEIC", documentName: "Bread.md", into: root, existing: [])
        XCTAssertEqual(asset.relativePath, "Pictures/Bread-1.jpg")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(asset.relativePath)).prefix(2), Data([0xFF, 0xD8]))
    }
}

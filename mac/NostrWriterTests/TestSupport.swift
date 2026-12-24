import AppKit
import CryptoKit
import ObjectiveC
import ImageIO
import UniformTypeIdentifiers
import WriterFoundation
import WriterStorage
import XCTest

struct SyntheticNativeRecoveryKey: RecoveryKeyProviding {
    func loadRecoveryKey() async throws -> SymmetricKey { SymmetricKey(data: Data(repeating: 0x37, count: 32)) }
}

enum TestPicture {
    static func png() throws -> Data {
        let pixels = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bytes = NSMutableData()
        let encoder = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, try XCTUnwrap(pixels.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(encoder))
        return bytes as Data
    }
}

@MainActor
extension WriterDocument {
    /// A document with a page, on a desk of its own.
    static func forTests(_ text: String = "", at url: URL? = nil, desk: WriterDesk) throws -> WriterDocument {
        let document = WriterDocument()
        document.desk = desk; document.fileType = markdown
        if let url { document.fileURL = url }
        try document.read(from: Data(text.utf8), ofType: markdown)
        document.makeWindowControllers()
        document.page.editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        return document
    }

    static func opening(_ url: URL, desk: WriterDesk) throws -> WriterDocument {
        let document = try WriterDocument(contentsOf: url, ofType: markdown)
        document.desk = desk
        document.makeWindowControllers()
        return document
    }

    var page: WriterWindowController { windowControllers.first as! WriterWindowController }

    /// Types as hands do, where the caret is.
    func type(_ text: String) {
        page.editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    /// Puts words at the end as if they had come in this way.
    func put(_ text: String, as origin: EditOrigin) throws {
        let storage = try XCTUnwrap(page.editor.textStorage)
        page.gateway.takeIn(as: origin) { storage.replaceCharacters(in: NSRange(location: storage.length, length: 0), with: text) }
        XCTAssertEqual(sourceBytes, Data(page.editor.string.utf8))
    }

    /// Replaces everything on the page.
    func write(_ text: String) throws {
        page.editor.insertText(text, replacementRange: NSRange(location: 0, length: page.editor.string.utf16.count))
        XCTAssertEqual(sourceBytes, Data(text.utf8))
    }

    /// Asks to close as the red button does.
    func asksToClose() async -> Bool {
        let probe = CloseProbe()
        return await withCheckedContinuation { answer in
            probe.answer = answer
            canClose(withDelegate: probe, shouldClose: #selector(CloseProbe.document(_:shouldClose:contextInfo:)), contextInfo: nil)
        }
    }
}

/// The text of a window, as short as the tests like to say it.
@MainActor
extension WriterWindowController {
    var editor: MarkdownTextView { page.editor }
    var gateway: EditorMutationGateway { page.gateway }
    var text: PageStorage { page.text }
    var look: PageLook { page.look }
    var hands: Hands { page.hands }
    var nextLine: NextLineView { page.nextLine }
}

@MainActor
final class CloseProbe: NSObject {
    var answer: CheckedContinuation<Bool, Never>?
    @objc func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        answer?.resume(returning: shouldClose); answer = nil
        _ = self
    }
}

@MainActor
func waitFor(_ what: String, seconds: Double = 5, file: StaticString = #filePath, line: UInt = #line, _ isTrue: () async -> Bool) async throws {
    for _ in 0..<Int(seconds * 50) {
        if await isTrue() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    XCTFail("Still waiting: \(what)", file: file, line: line)
}

/// The app's own list of file types says that a Markdown file is a `WriterDocument`.
/// A test bundle has no such list, so opening a closed file by its place would fail.
enum TestDocuments {
    private static let installed: Bool = {
        guard let original = class_getInstanceMethod(NSDocumentController.self, #selector(NSDocumentController.documentClass(forType:))),
              let replacement = class_getInstanceMethod(NSDocumentController.self, #selector(NSDocumentController.nw_testDocumentClass(forType:))) else { return false }
        method_exchangeImplementations(original, replacement)
        return true
    }()
    static func use() { precondition(installed, "Markdown files could not be opened in the tests") }
}

private extension NSDocumentController {
    @objc dynamic func nw_testDocumentClass(forType type: String) -> AnyClass? { WriterDocument.self }
}

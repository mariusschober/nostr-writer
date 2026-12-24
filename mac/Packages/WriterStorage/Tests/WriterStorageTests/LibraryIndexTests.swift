import Foundation
import XCTest
@testable import WriterStorage
import WriterFoundation

final class LibraryIndexTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/")
    private var home: URL { root.appendingPathComponent("Texts") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("index-\(UUID())")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    @discardableResult
    private func write(_ words: String, _ name: String, daysAgo: Double = 0) throws -> URL {
        let url = home.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(words.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000 - daysAgo * 86_400)], ofItemAtPath: url.path)
        return url
    }
    private func index() -> LibraryIndex { LibraryIndex(root.appendingPathComponent("Library.sqlite")) }

    func testWhatIsKnownAboutAText() async throws {
        try write("---\ntitle: x\n---\nA first line.\n\n# The *knife* in my kitchen\n\n- She sharpened pencils. It was old.\n\n```\nlet knife = 1\n```\n", "a.md")
        try write("Only words, no heading\n", "sub/deeper/b.TXT", daysAgo: 1)
        try write("x", "Pictures/no.md"); try write("x", ".hidden/no.md"); try write("x", "no.pdf"); try write("x", "Old.assets/no.md"); try write("x", "Book.scriv/no.md")
        try write("", ".c.md.icloud", daysAgo: 2)
        try Data([0x47, 0x72, 0xFC, 0xDF, 0x65]).write(to: home.appendingPathComponent("latin.txt"))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: home.appendingPathComponent("latin.txt").path)
        let index = index(), changes = await index.look(into: [home])
        XCTAssertTrue(changes.isChanged); XCTAssertEqual(changes.missing, [])
        let texts = await index.texts()
        XCTAssertEqual(texts.map(\.title), ["The knife in my kitchen", "Only words, no heading", "c", "latin"])
        XCTAssertEqual(texts.map(\.isHere), [true, true, false, true])
        let found = await index.sentences(with: "pencils")
        XCTAssertEqual(found.map(\.words), ["She sharpened pencils."])
        let letters = Array(try String(contentsOf: home.appendingPathComponent("a.md"), encoding: .utf8).utf16)
        XCTAssertEqual(String(decoding: letters[found[0].place], as: UTF16.self), "She sharpened pencils.")
        let below = await index.texts(in: home.appendingPathComponent("sub"))
        XCTAssertEqual(below.map(\.title), ["Only words, no heading"])
    }

    func testOnlyWhatChangedIsReadAgain() async throws {
        let count = 5_000
        for number in 0..<count { try write("# Text \(number)\n\nWord\(number) stands here.", "f\(number % 10)/t\(number).md", daysAgo: Double(number) / 100 + 1) }
        let index = index()
        await index.look(into: [home])
        var reads = await index.reads
        XCTAssertEqual(reads, count)
        let again = await index.look(into: [home])
        XCTAssertFalse(again.isChanged)
        try write("# Changed\n\nNew words.", "f1/t1.md")
        try FileManager.default.removeItem(at: home.appendingPathComponent("f2/t2.md"))
        try write("# Come\n\nAnother one.", "f3/new.md")
        let changes = await index.look(at: ["f1/t1.md", "f2/t2.md", "f3/new.md"].map { home.appendingPathComponent($0).path }, in: [home])
        XCTAssertTrue(changes.isChanged)
        reads = await index.reads
        XCTAssertEqual(reads, count + 2)
        var texts = await index.texts()
        XCTAssertEqual(texts.count, count); XCTAssertEqual(Set(texts.prefix(2).map(\.title)), ["Changed", "Come"])
        let gone = await index.sentences(with: "Word2 stands")
        XCTAssertFalse(gone.contains { $0.words.hasPrefix("Word2 ") })

        // A folder gets another name.
        try FileManager.default.moveItem(at: home.appendingPathComponent("f4"), to: home.appendingPathComponent("letters"))
        await index.look(at: [home.appendingPathComponent("f4").path, home.appendingPathComponent("letters").path], in: [home])
        texts = await index.texts()
        XCTAssertEqual(texts.count, count); XCTAssertEqual(texts.filter { $0.path.contains("/letters/") }.count, 500)
        // It knows everything again after a start, without reading.
        await index.close()
        let second = self.index()
        let known = await second.texts().count, isChanged = await second.look(into: [home]).isChanged, read = await second.reads
        XCTAssertEqual(known, count); XCTAssertFalse(isChanged); XCTAssertEqual(read, 0)
        // A folder that is away for a while takes nothing with it.
        try FileManager.default.moveItem(at: home, to: root.appendingPathComponent("away"))
        let away = await second.look(into: [home]), still = await second.texts().count
        XCTAssertEqual(away.missing.count, 1); XCTAssertEqual(still, count)
        try FileManager.default.moveItem(at: root.appendingPathComponent("away"), to: home)
    }

    func testFinding() async throws {
        try write("# Grüße aus Zürich\n\nDer Schlüssel lag im Schnee.", "a.md", daysAgo: 3)
        try write("# The knife\n\nNobody gives a child a knife any more. A knifemaker does.", "b.md", daysAgo: 2)
        try write("# Penknives\n\nHer penknife was blunt.", "c.md", daysAgo: 1)
        try write("# The knife\n\nThe same title.", "d.md")
        let index = index()
        await index.look(into: [home])
        func sentences(_ words: String) async -> [String] { await index.sentences(with: words).map(\.words) }
        func titles(_ words: String) async -> [String] { await index.titles(with: words).map { ($0.path as NSString).lastPathComponent } }
        var found = await sentences("knife"); XCTAssertEqual(found, ["The knife", "The knife", "Nobody gives a child a knife any more.", "A knifemaker does.", "Her penknife was blunt."])
        found = await sentences("schlussel"); XCTAssertEqual(found, ["Der Schlüssel lag im Schnee."])
        found = await sentences("GRUSSE"); XCTAssertEqual(found, ["Grüße aus Zürich"])
        found = await sentences("child nobody"); XCTAssertEqual(found.count, 1)
        found = await sentences("child penknife"); XCTAssertEqual(found, [])
        for odd in ["\"", "a\"b OR", "*", "NEAR(", "%", "__", ""] { _ = await sentences(odd) }
        found = await titles("kni"); XCTAssertEqual(found, ["d.md", "b.md", "c.md"])
        found = await titles(""); XCTAssertEqual(found, ["d.md", "c.md", "b.md", "a.md"])
        XCTAssertEqual(Finding.marks("schlussel", in: "Der Schlüssel").count, 1)
    }

    func testAnswersComeAtOnce() async throws {
        let some = "She sharpened the pencil with a kitchen knife, slowly. Nobody looked up while she did it. "
        for number in 0..<2_000 { try write("# Text \(number)\n\n" + String(repeating: some, count: 20) + "Rare\(number) ends it.", "t\(number).md", daysAgo: Double(number)) }
        let index = index()
        await index.look(into: [home])
        for words in ["k", "kn", "knife", "rare1999", "harpen", "no such word"] {
            let start = Date()
            _ = await index.titles(with: words); _ = await index.sentences(with: words)
            let time = Date().timeIntervalSince(start)
            print("FIND \(words) \(Int(time * 1000)) ms")
            XCTAssertLessThan(time, 0.5, words) // The budget of 50 ms holds in Release.
        }
    }

    func testADamagedIndexBuildsItselfAgain() async throws {
        try write("# One\n\nWords.", "a.md")
        try Data("this is no database, and long enough to be read as one".utf8).write(to: root.appendingPathComponent("Library.sqlite"))
        let index = index()
        await index.look(into: [home])
        let texts = await index.texts()
        XCTAssertEqual(texts.map(\.title), ["One"])
        let number = UUID()
        guard TextNumber.write(number, at: home.appendingPathComponent("a.md")) else { return }
        try write("# One more\n\nWords.", "a.md", daysAgo: 1)
        guard TextNumber.write(number, at: home.appendingPathComponent("a.md")) else { return }
        await index.look(into: [home])
        await index.notePublished(number, at: 77)
        try FileManager.default.moveItem(at: home.appendingPathComponent("a.md"), to: home.appendingPathComponent("b.md"))
        await index.look(into: [home])
        let moved = await index.texts()
        XCTAssertEqual(moved.map(\.publishedAt), [77])
        await index.forgetAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Library.sqlite").path))
    }
}

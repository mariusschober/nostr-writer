import os
import AppKit
import WriterFoundation
import WriterStorage
import XCTest

/// A text saves itself, keeps its name and number, takes in what other apps
/// write and comes back after any end. Real documents, real files, no Keychain.
@MainActor
final class FileIsTheNetAppTests: XCTestCase {
    private let suite = "com.mariusschober.nostrwriter.tests.net"
    private var desk: WriterDesk!
    private var place: URL { desk.ownHome }

    override func setUp() async throws {
        PrivateClipboard.use()
        setenv("NW_TEST_DEFAULTS", suite, 1)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        _ = NSApplication.shared
        desk = .forTests()
    }

    override func tearDown() async throws {
        await desk.versions.close()
        try? FileManager.default.removeItem(at: desk.folder)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        unsetenv("NW_TEST_DEFAULTS")
    }

    private func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
    private func text(_ url: URL?) -> String? { url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } }

    // MARK: Saving by itself

    func testAPauseMakesAFileNamedAfterTheFirstLine() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("# On bees / and wasps\n\nThey hum.")
        XCTAssertNil(document.fileURL)
        try await waitFor("the first save") { document.fileURL != nil && !document.needsSaving }
        // AppKit is done a moment before the app has noted the save.
        try await waitFor("the note about its place") { document.notice != nil }
        XCTAssertEqual(files(), ["On bees and wasps.md"])
        XCTAssertEqual(text(document.fileURL), "# On bees / and wasps\n\nThey hum.")
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertEqual(document.notice?.action, "Choose another place")
        XCTAssertEqual(TextNumber.read(at: try XCTUnwrap(document.fileURL)), document.sessionSnapshot?.documentID.rawValue)
        // The number outlives the next save, which replaces the file.
        document.type(" All day.")
        try await waitFor("the second save") { !document.needsSaving }
        XCTAssertEqual(TextNumber.read(at: try XCTUnwrap(document.fileURL)), document.sessionSnapshot?.documentID.rawValue)
        document.close()
    }

    func testTheNameFollowsTheFirstLineUntilTheAuthorGivesOne() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("On bees and wasps\n")
        let first = await document.saveNow()
        XCTAssertTrue(first)
        XCTAssertEqual(files(), ["On bees and wasps.md"])
        document.page.editor.insertText("Notes on", replacementRange: NSRange(location: 0, length: 2))
        document.type("\nMore.")
        document.stepBack()
        try await waitFor("the new name") { self.files() == ["Notes on bees and wasps.md"] }
        try await waitFor("the end of the move") { !document.isLifecycleTransitionActive }
        try await document.move(to: place.appending(path: "Mine.md"))
        document.page.editor.insertText("Other", replacementRange: NSRange(location: 0, length: 5))
        document.stepBack()
        try await waitFor("the save") { !document.needsSaving }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(files(), ["Mine.md"])
        document.close()
    }

    func testClosingAsksNothingAndLosesNothing() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("One last thought before closing")
        let isSafe = await document.asksToClose()
        XCTAssertTrue(isSafe)
        document.close()
        XCTAssertEqual(files(), ["One last thought before closing.md"])

        let empty = try WriterDocument.forTests(desk: desk)
        let mayGo = await empty.asksToClose()
        XCTAssertTrue(mayGo); empty.close()
        XCTAssertEqual(files().count, 1, "An empty page leaves nothing behind")
    }

    func testWordsThatTheirPlaceRefusesAreSafeInTheAppAndComeBack() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("Nowhere to go for this text")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: place.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place.path) }
        let isSaved = await document.saveNow()
        XCTAssertFalse(isSaved)
        XCTAssertEqual(document.notice?.text, "Safe in the app. The file can’t be written at the moment.")
        XCTAssertEqual(desk.memory?.spares().map(\.words), [Data("Nowhere to go for this text".utf8)])
        // Closing doesn't wait for the file: the words are on the disk.
        document.type(", yet")
        let isSafe = await document.asksToClose()
        XCTAssertTrue(isSafe)
        document.close()
        XCTAssertEqual(desk.memory?.spares().map(\.words), [Data("Nowhere to go for this text, yet".utf8)])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place.path)
        await desk.bringBackSpares()
        XCTAssertEqual(files().compactMap { text(place.appending(path: $0)) }, ["Nowhere to go for this text, yet"])
        XCTAssertEqual(desk.memory?.spares().count, 0)
        for document in NSDocumentController.shared.documents { document.close() }
    }

    func testOnlyWordsThatNothingTakesKeepTheWindowOpen() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("Nowhere at all")
        let folders = [place, desk.folder.appending(path: "Spare")]
        try FileManager.default.createDirectory(at: folders[1], withIntermediateDirectories: true)
        for folder in folders { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path) }
        defer { for folder in folders { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) } }
        let isSafe = await document.asksToClose()
        XCTAssertFalse(isSafe)
        XCTAssertEqual(document.notice?.text, "Safe in memory. The file can’t be written at the moment.")
        for folder in folders { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        document.notice?.perform?()
        try await waitFor("the retry") { !document.needsSaving && document.notice?.isProblem != true }
        XCTAssertEqual(desk.memory?.spares().count, 0)
        document.close()
    }

    func testAPlaceThatNeverAnswersHoldsNobodyUp() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("The drive is asleep")
        let patience = WriterDocument.patience
        WriterDocument.patience = 0.3
        defer { WriterDocument.patience = patience }
        document.setLifecycleBusy(true) // As if a move never came back.
        let clock = ContinuousClock.now, isSafe = await document.asksToClose()
        XCTAssertTrue(isSafe)
        XCTAssertLessThan(.now - clock, .seconds(2))
        XCTAssertEqual(desk.memory?.spares().map(\.words), [Data("The drive is asleep".utf8)])
        // It wakes up: the file gets its words and the spare copy goes.
        document.setLifecycleBusy(false)
        try await waitFor("the late answer") { !document.needsSaving && self.desk.memory?.spares().isEmpty == true }
        document.close()
    }

    func testAKeptCopyJoinsWhatAnotherAppWroteMeanwhile() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("The first one. The second one. The third one.")
        let isSaved = await document.saveNow()
        XCTAssertTrue(isSaved)
        let url = try XCTUnwrap(document.fileURL), number = try XCTUnwrap(document.sessionSnapshot).documentID.rawValue, saved = document.sourceBytes
        document.keepVersion(.rest); await desk.settle(); document.close()
        let isKept = await desk.keepSpare(.init(number: number, path: url.path, savedDigest: SourceSnapshot.sha256(saved)), words: Data("The first one here. The second one. The third one.".utf8))
        XCTAssertTrue(isKept)
        try "The first one. The second one. The third one there.".write(to: url, atomically: false, encoding: .utf8)
        // Without the app around it, AppKit doesn't know which class opens a text.
        NSDocumentController.shared.addDocument(try WriterDocument.opening(url, desk: desk))
        await desk.bringBackSpares()
        XCTAssertEqual(text(url), "The first one here. The second one. The third one there.")
        XCTAssertEqual(desk.memory?.spares().count, 0)
        for document in NSDocumentController.shared.documents { document.close() }
    }

    func testTheHandsNeverWaitForAFile() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("A name to come\n\n")
        let isSaved = await document.saveNow()
        XCTAssertTrue(isSaved)
        document.setLifecycleBusy(true)
        XCTAssertTrue(document.page.editor.isEditable)
        for _ in 0..<200 { document.type("x") }
        document.setLifecycleBusy(false)
        XCTAssertTrue(document.sessionSnapshot?.string.hasSuffix(String(repeating: "x", count: 200)) == true)
        document.close()
    }

    func testWritingBelowTheFirstLineDoesNotAskForTheNameAgain() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("On bees\n\n")
        let isSaved = await document.saveNow()
        XCTAssertTrue(isSaved)
        for _ in 0..<100 { document.type("b") }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(document.needsSaving, "no key writes the file")
        document.close()
    }

    func testWordsFromAnotherAppWaitForAComposition() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("One. Two.")
        let isSaved = await document.saveNow()
        XCTAssertTrue(isSaved)
        let url = try XCTUnwrap(document.fileURL), editor = document.page.editor
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try "One here. Two.".write(to: url, atomically: false, encoding: .utf8)
        let isTaken = await document.fileLifecycle.takeInNow()
        XCTAssertFalse(isTaken)
        XCTAssertTrue(editor.hasMarkedText())
        editor.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await waitFor("both") { self.text(url) == "One here. Two.你" }
        document.close()
    }

    func testSavesInARowWriteTheLastWords() async throws {
        let url = place.appending(path: "queued.md"), document = try WriterDocument.forTests("first", desk: desk)
        var done = 0
        for words in ["second\r\n", "latest Cafe\u{301}\r\n"] {
            document.save(to: url, ofType: WriterDocument.markdown, for: .saveOperation) { XCTAssertNil($0); done += 1 }
            try document.write(words)
        }
        document.save(to: url, ofType: WriterDocument.markdown, for: .saveOperation) { XCTAssertNil($0); done += 1 }
        await document.awaitSourceSaves()
        XCTAssertEqual(done, 3)
        XCTAssertEqual(try Data(contentsOf: url), document.sourceBytes)
        XCTAssertFalse(document.needsSaving)
        document.close()
    }

    // MARK: Files that move, come and go

    func testARenameInFinderIsFollowedAndADeletedFileComesBackWithTheNextWords() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("A text that travels a bit")
        _ = await document.saveNow()
        let number = document.sessionSnapshot?.documentID
        // Finder tells every open document where a file went. The app registers what it opens.
        NSFileCoordinator.addFilePresenter(document)
        defer { NSFileCoordinator.removeFilePresenter(document) }
        let first = try XCTUnwrap(document.fileURL), next = place.appending(path: "Travelled.md")
        let mover = NSFileCoordinator()
        await Task.detached {
            var problem: NSError?
            mover.coordinate(writingItemAt: first, options: .forMoving, writingItemAt: next, options: .forReplacing, error: &problem) { old, new in
                try? FileManager.default.moveItem(at: old, to: new); mover.item(at: old, didMoveTo: new)
            }
        }.value
        try await waitFor("the new place") { document.fileURL?.lastPathComponent == "Travelled.md" }
        document.type(".")
        let saved = await document.saveNow()
        XCTAssertTrue(saved)
        XCTAssertEqual(files(), ["Travelled.md"])
        XCTAssertEqual(text(next), "A text that travels a bit.")

        try FileManager.default.removeItem(at: next)
        document.type(" And stays.")
        let again = await document.saveNow()
        XCTAssertTrue(again)
        XCTAssertEqual(text(next), "A text that travels a bit. And stays.")
        XCTAssertEqual(document.sessionSnapshot?.documentID, number)
        document.close()
    }

    func testWhenAFolderDisappearsTheTextGoesOnInTheAppAndBackAgain() async throws {
        let folder = desk.folder.appending(path: "Essays", directoryHint: .isDirectory), away = desk.folder.appending(path: "Away", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let url = folder.appending(path: "Bees.md")
        try Data("They hum.".utf8).write(to: url)
        let document = try WriterDocument.opening(url, desk: desk)
        try FileManager.default.moveItem(at: folder, to: away)
        document.page.editor.setSelectedRange(NSRange(location: 9, length: 0))
        document.type(" All day.")
        let saved = await document.saveNow()
        XCTAssertTrue(saved)
        XCTAssertEqual(files(), ["Bees.md"])
        XCTAssertEqual(document.notice?.text, "Your last sentence is safe. The folder “Essays” is no longer where it was.")
        await document.goBack(into: away)
        XCTAssertEqual(document.fileURL?.standardizedFileURL.path, away.appending(path: "Bees.md").standardizedFileURL.path)
        XCTAssertEqual(text(away.appending(path: "Bees.md")), "They hum. All day.")
        XCTAssertEqual(files(), [])
        document.close()
    }

    func testTheTrashTakesTheTextWithoutAQuestion() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("Not worth keeping, this one")
        let isGone = await document.moveToTrash()
        XCTAssertTrue(isGone)
        XCTAssertEqual(files(), [])
        await desk.settle()
        let number = try XCTUnwrap(document.sessionSnapshot?.documentID.rawValue)
        let last = await desk.versions.lastText(of: number)
        XCTAssertEqual(last, Data("Not worth keeping, this one".utf8))
        XCTAssertNil(desk.place(of: number))
    }

    func testDuplicateAndSaveAsAreTextsOfTheirOwn() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("The first of three texts")
        _ = await document.saveNow()
        let number = document.sessionSnapshot?.documentID, first = document.fileURL
        try await document.save(to: place.appending(path: "Second.md"), ofType: WriterDocument.markdown, for: .saveAsOperation)
        XCTAssertNotEqual(document.sessionSnapshot?.documentID, number)
        XCTAssertEqual(document.derivedFrom?.documentID, number)
        XCTAssertEqual(first.flatMap { TextNumber.read(at: $0) }, number?.rawValue)
        document.close()

        // Finder's Duplicate copies the number too; the file the app knows keeps it.
        let known = try XCTUnwrap(first), copy = place.appending(path: "Copy.md")
        try FileManager.default.copyItem(at: known, to: copy)
        XCTAssertEqual(TextNumber.read(at: copy), number?.rawValue)
        let opened = try WriterDocument.opening(copy, desk: desk)
        XCTAssertNotEqual(opened.sessionSnapshot?.documentID, number)
        opened.close()
    }

    func testAFileWithoutItsNumberIsRecognisedByItsWords() async throws {
        let words = "Bees hum all day. They sleep at night. Nobody knows what they dream about. "
        let document = try WriterDocument.forTests(desk: desk)
        document.type(words)
        _ = await document.asksToClose()
        let number = document.sessionSnapshot?.documentID, url = try XCTUnwrap(document.fileURL)
        document.close(); await desk.settle()
        // Git and mail bring a file back without its attribute.
        try FileManager.default.removeItem(at: url)
        try Data((words + "One more sentence from elsewhere.").utf8).write(to: url)
        let back = try WriterDocument.opening(url, desk: desk)
        await back.awaitNumber()
        XCTAssertEqual(back.sessionSnapshot?.documentID, number)
        back.close(); await desk.settle()
        try FileManager.default.removeItem(at: url)
        try Data("Something else entirely lies here now. It has nothing to do with it.".utf8).write(to: url)
        let other = try WriterDocument.opening(url, desk: desk)
        await other.awaitNumber()
        XCTAssertNotEqual(other.sessionSnapshot?.documentID, number)
        other.close()
    }

    // MARK: Words from other apps

    func testWordsFromAnotherAppJoinTheOpenPage() async throws {
        let long = (1...60).map { "Paragraph \($0) says one thing. Then it says another." }.joined(separator: "\n\n")
        let url = place.appending(path: "shared.md")
        try Data(long.utf8).write(to: url)
        let document = try WriterDocument.opening(url, desk: desk), editor = document.page.editor
        let mine = (long as NSString).range(of: "Paragraph 30 says one thing.")
        editor.setSelectedRange(NSRange(location: NSMaxRange(mine), length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
        document.type(" I add this here.")
        let before = document.sourceBytes, height = editor.height(of: editor.selectedRange().location)
        let theirs = long.replacingOccurrences(of: "Paragraph 2 says one thing.", with: "Paragraph 2 was rewritten elsewhere, at some length and with care.")
        try Data(theirs.utf8).write(to: url)
        let saved = await document.saveNow()
        XCTAssertTrue(saved)
        let joined = theirs.replacingOccurrences(of: "Paragraph 30 says one thing.", with: "Paragraph 30 says one thing. I add this here.")
        XCTAssertEqual(editor.string, joined)
        XCTAssertEqual(text(url), joined)
        XCTAssertEqual((editor.string as NSString).substring(to: editor.selectedRange().location).suffix(5), "here.")
        if let height, let after = editor.height(of: editor.selectedRange().location) { XCTAssertEqual(height, after, accuracy: 1) }
        XCTAssertEqual(document.notice?.text, "Nothing is lost. Another app changed one sentence, and it is marked.")
        let undo = try XCTUnwrap(editor.undoManager)
        undo.undo(); XCTAssertEqual(document.sourceBytes, before)
        undo.redo(); XCTAssertEqual(editor.string, joined)
        document.close()
    }

    /// An editor that read the file an hour ago hasn't deleted what was written since.
    func testWhatAnotherAppNeverSawStays() async throws {
        let url = place.appending(path: "Old readers.md")
        try Data("First sentence. Second sentence.".utf8).write(to: url)
        let document = try WriterDocument.opening(url, desk: desk)
        document.page.editor.setSelectedRange(NSRange(location: 32, length: 0))
        document.type(" Third sentence, written here and saved.")
        var saved = await document.saveNow()
        XCTAssertTrue(saved)
        try Data("First sentence. Second sentence, changed.".utf8).write(to: url)
        saved = await document.saveNow()
        _ = await document.fileLifecycle.takeInNow()
        XCTAssertEqual(document.page.editor.string, "First sentence. Second sentence, changed. Third sentence, written here and saved.")
        document.close()
    }

    /// Of two Macs that wrote, a cloud drive takes one and puts the other aside.
    func testAVersionACloudDrivePutAsideJoinsTheText() async throws {
        let url = place.appending(path: "Two Macs.md")
        try Data("From here.".utf8).write(to: url)
        let document = try WriterDocument.opening(url, desk: desk), settled = OSAllocatedUnfairLock(initialState: 0), cleared = OSAllocatedUnfairLock(initialState: 0)
        document.fileLifecycle.cloud = CloudVersions { _ in
            // A drive no longer offers what is settled.
            settled.withLock { $0 } > 0 ? [] : [PutAside(bytes: Data("From here. From the other Mac.".utf8)) { settled.withLock { $0 += 1 } }]
        }
            clear: { _ in cleared.withLock { $0 += 1 } }
        await document.fileLifecycle.takeInPutAside()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "From here. From the other Mac.")
        XCTAssertEqual(settled.withLock { $0 }, 1); XCTAssertEqual(cleared.withLock { $0 }, 1)
        document.close()
    }

    func testAPageWithoutNewWordsShowsTheOtherVersionByItself() async throws {
        let url = place.appending(path: "clean.md")
        try Data("One.\n".utf8).write(to: url)
        let document = try WriterDocument.opening(url, desk: desk)
        try Data("One.\nTwo.\n".utf8).write(to: url)
        document.presentedItemDidChange()
        try await waitFor("the other version") { document.sourceBytes == Data("One.\nTwo.\n".utf8) }
        XCTAssertFalse(document.needsSaving)
        document.close()
    }

    func testAFileThatIsNoTextAnyMoreIsSetAside() async throws {
        let url = place.appending(path: "odd.md")
        try Data("Words.".utf8).write(to: url)
        let document = try WriterDocument.opening(url, desk: desk)
        try Data([0xff, 0xfe, 0x00]).write(to: url)
        document.page.editor.setSelectedRange(NSRange(location: 0, length: 0))
        document.type("More. ")
        let saved = await document.saveNow()
        XCTAssertTrue(saved)
        XCTAssertEqual(files(), ["odd (from another app).md", "odd.md"])
        XCTAssertEqual(text(url), "More. Words.")
        XCTAssertEqual(try Data(contentsOf: place.appending(path: "odd (from another app).md")), Data([0xff, 0xfe, 0x00]))
        document.close()
    }

    /// Random texts: byte for byte the new one, the same letter before the caret.
    func testAPageTakesAnyTextAndKeepsTheCaret() throws {
        let document = try WriterDocument.forTests("Start.", desk: desk), editor = document.page.editor
        var random = SystemRandomNumberGenerator()
        let pieces = ["Bees hum. ", "Café 😀 ist zu. ", "\n\n", "# Kopf\r\n", "Why? ", "e\u{301}t\u{e9}. ", "- item\n", "👩‍👩‍👧 family. "]
        for _ in 0..<60 {
            let new = (0..<Int.random(in: 0...14, using: &random)).map { _ in pieces.randomElement(using: &random)! }.joined()
            document.takeIn(Data(new.utf8), named: "Test")
            XCTAssertEqual(Data(editor.string.utf8), Data(new.utf8)); XCTAssertEqual(document.sourceBytes, Data(new.utf8))
            let caret = editor.selectedRange().location
            XCTAssertLessThanOrEqual(caret, editor.string.utf16.count)
            // A stay in the middle that survives: words are added in front.
            guard new.utf16.count > 2 else { continue }
            let place = (new as NSString).rangeOfComposedCharacterSequence(at: new.utf16.count / 2).location
            editor.setSelectedRange(NSRange(location: place, length: 0))
            document.takeIn(Data(("A new beginning.\n\n" + new).utf8), named: "Test")
            XCTAssertEqual((editor.string as NSString).substring(from: editor.selectedRange().location), (new as NSString).substring(from: place))
        }
        document.close()
    }

    // MARK: Coming back

    func testCaretVersionsAndSettingsComeBack() async throws {
        let document = try WriterDocument.forTests(desk: desk)
        document.type("One sentence here. Another one there. A third for good measure.")
        document.page.editor.setSelectedRange(NSRange(location: 19, length: 7))
        _ = await document.asksToClose()
        let url = try XCTUnwrap(document.fileURL), number = try XCTUnwrap(document.sessionSnapshot?.documentID.rawValue)
        document.close(); await desk.settle()

        // The next day, with nothing in memory.
        let later = WriterDesk.forTests(desk.folder)
        XCTAssertEqual(later.library.texts[number.uuidString]?.path, url.standardizedFileURL.path)
        let back = try WriterDocument.opening(url, desk: later)
        XCTAssertEqual(back.sessionSnapshot?.documentID.rawValue, number)
        XCTAssertEqual(back.page.editor.selectedRange(), NSRange(location: 19, length: 7))
        back.close()
    }

    func testRevertGoesBackToYesterdayAndCanBeUndone() async throws {
        let url = place.appending(path: "essay.md"), yesterday = Date().timeIntervalSince1970 - 90_000
        try Data("Today's words.".utf8).write(to: url)
        let document = try WriterDocument.opening(url, desk: desk)
        let number = try XCTUnwrap(document.sessionSnapshot?.documentID.rawValue)
        await desk.versions.keep(Data("Yesterday's words.".utf8), of: number, reason: .closed, at: yesterday)
        document.goBackToYesterday(nil)
        try await waitFor("yesterday") { document.sourceBytes == Data("Yesterday's words.".utf8) }
        document.page.editor.undoManager?.undo()
        XCTAssertEqual(document.sourceBytes, Data("Today's words.".utf8))
        document.close()
    }

    /// Everything but earlier versions works on a Mac that refuses every key.
    func testWithoutAnyKeyWritingIsWhole() async throws {
        let desk = WriterDesk.forTests(shelf: MemoryShelf(refuses: true))
        defer { try? FileManager.default.removeItem(at: desk.folder) }
        let document = try WriterDocument.forTests(desk: desk)
        document.type("Written without any key at all")
        let saved = await document.saveNow()
        XCTAssertTrue(saved)
        let url = try XCTUnwrap(document.fileURL)
        try Data("Written without any key at all. Changed elsewhere.".utf8).write(to: url)
        document.type("! ")
        let joined = await document.saveNow()
        XCTAssertTrue(joined)
        try await document.move(to: desk.ownHome.appending(path: "Renamed.md"))
        let picture = desk.folder.appending(path: "input.png")
        try TestPicture.png().write(to: picture)
        try await document.assets.insertImage(picture, grantedFolder: nil)
        XCTAssertEqual(document.assets.records.count, 1)
        desk.quickNote = "A note."
        let isSafe = await document.asksToClose()
        XCTAssertTrue(isSafe)
        XCTAssertNil(document.notice.flatMap { $0.isProblem ? $0 : nil })
        let place = try XCTUnwrap(document.fileURL)
        document.close(); await desk.settle()
        let later = WriterDesk.forTests(desk.folder, shelf: MemoryShelf(refuses: true))
        XCTAssertEqual(later.quickNote, "A note.")
        let back = try WriterDocument.opening(place, desk: later)
        XCTAssertEqual(back.assets.records.count, 1)
        let isGone = await back.moveToTrash()
        XCTAssertTrue(isGone)
        let problem = await desk.versions.problem
        XCTAssertNotNil(problem)
    }

    func testAnotherKeyPutsOldVersionsAsideAndNewOnesWork() async throws {
        let number = UUID()
        await desk.versions.keep(Data("Old.".utf8), of: number, reason: .closed)
        await desk.versions.close()
        let next = WriterDesk.forTests(desk.folder)
        await next.versions.keep(Data("New.".utf8), of: number, reason: .closed)
        let last = await next.versions.lastText(of: number), aside = await next.versions.putAside
        XCTAssertEqual(last, Data("New.".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(aside).path))
        await next.versions.close()
    }

    /// The store of an earlier build is read once and stays as it is.
    func testTextsOfAnEarlierBuildComeOver() async throws {
        let old = desk.folder.appending(path: "old.sqlite")
        let store = try DocumentStore(configuration: .init(databaseURL: old), keyProvider: SyntheticNativeRecoveryKey())
        let source = try SourceSnapshot(documentID: DocumentID(), revision: Revision(0), utf8: Data("Never saved to a file.".utf8))
        _ = try await store.persist(RecoveryBatch(source: source, receipts: []))
        for _ in 0..<2 {
            desk.changeLibrary { $0.hasOldStore = nil }
            await OldStore.bringOver(from: store, to: desk)
        }
        XCTAssertEqual(files().count, 1)
        XCTAssertTrue(try XCTUnwrap(files().first).hasPrefix("Recovered, "))
        XCTAssertEqual(text(place.appending(path: files()[0])), "Never saved to a file.")
        XCTAssertEqual(desk.library.hasOldStore, true)
        guard case .complete = try await store.recover(source.documentID) else { return XCTFail("The old store was changed") }
        try await store.close()
    }

    func testTheSentenceAfterABadEnd() {
        let calendar = Calendar.current, now = Date()
        let today = AppDelegate.afterABadEnd(savedAt: now, calendar: calendar)
        XCTAssertTrue(today.hasPrefix("You are where you were. The app closed by itself at "), today)
        XCTAssertTrue(today.hasSuffix(", and at most your last ten seconds are missing."), today)
        XCTAssertTrue(AppDelegate.afterABadEnd(savedAt: now.addingTimeInterval(-200_000), calendar: calendar).contains("by itself on "))
    }

    // MARK: Killed while typing

    private static let killed = "NW_KILLED"

    /// Twenty programs type and are killed without warning.
    func testKilledWhileTypingAtMostTenSecondsAreMissing() async throws {
        guard ProcessInfo.processInfo.environment[Self.killed] == nil else { throw XCTSkip("This is one of the twenty.") }
        let root = desk.folder.appending(path: "killed", directoryHint: .isDirectory)
        let bundle = Bundle(for: FileIsTheNetAppTests.self).bundlePath, runner = CommandLine.arguments[0]
        // With Xcode's own settings a program would wait for Xcode instead of typing.
        let environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("XCT") }
        var worst = 0.0
        for round in 0..<4 {
            let folders = (0..<5).map { root.appending(path: "\(round)-\($0)", directoryHint: .isDirectory) }
            var programs: [Process] = []
            defer { for program in programs where program.isRunning { kill(program.processIdentifier, SIGKILL) } }
            for folder in folders {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let program = Process()
                program.executableURL = URL(filePath: runner)
                program.arguments = ["-XCTest", "FileIsTheNetAppTests/testTypeUntilKilled", bundle]
                program.environment = environment.merging([Self.killed: folder.path]) { $1 }
                program.standardOutput = FileHandle.nullDevice; program.standardError = FileHandle.nullDevice
                try program.run(); programs.append(program)
            }
            for folder in folders { try await waitFor("the first letter", seconds: 30) { FileManager.default.fileExists(atPath: folder.appending(path: "typed").path) } }
            for (program, folder) in zip(programs, folders) {
                try await Task.sleep(for: .milliseconds(Int.random(in: 300...4_500)))
                XCTAssertTrue(program.isRunning)
                kill(program.processIdentifier, SIGKILL)
                program.waitUntilExit()
                let end = ProcessInfo.processInfo.systemUptime
                // Each line is the moment one more letter was typed.
                let times = try String(contentsOf: folder.appending(path: "typed"), encoding: .utf8).split(separator: "\n").compactMap { Double($0) }
                let home = folder.appending(path: "Documents")
                let saved = ((try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "md" }
                XCTAssertLessThanOrEqual(saved.count, 1)
                let words = try saved.first.map { try Data(contentsOf: $0) } ?? Data()
                XCTAssertEqual(words, Data(Self.letters(words.count).utf8), "The file is whole")
                if words.count < times.count { worst = max(worst, end - times[words.count]) }
            }
        }
        print("KILLED worst=\(worst) s")
        XCTAssertLessThanOrEqual(worst, 11)
        XCTAssertGreaterThan(worst, 0)
    }

    private static func letters(_ count: Int) -> String { String((0..<count).map { "The bees are humming in the garden all day long. "[String.Index(utf16Offset: $0 % 48, in: "The bees are humming in the garden all day long. ")] }) }

    func testTypeUntilKilled() async throws {
        guard let path = ProcessInfo.processInfo.environment[Self.killed] else { throw XCTSkip("Only the test above starts this.") }
        let folder = URL(filePath: path, directoryHint: .isDirectory), document = try WriterDocument.forTests(desk: .forTests(folder))
        FileManager.default.createFile(atPath: folder.appending(path: "typed").path, contents: nil)
        let times = try FileHandle(forWritingTo: folder.appending(path: "typed"))
        let all = Array(Self.letters(4_000))
        for letter in all {
            try times.write(contentsOf: Data("\(ProcessInfo.processInfo.systemUptime)\n".utf8))
            document.type(String(letter))
            // Now and then the hands rest.
            try await Task.sleep(for: .milliseconds(Int.random(in: 0..<40) == 0 ? 2_300 : 12))
        }
    }
}

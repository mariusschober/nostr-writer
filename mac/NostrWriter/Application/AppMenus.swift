import AppKit
import WriterFoundation

@MainActor
enum AppMenus {
    static func make() -> NSMenu {
        let bar = WriterMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem(); item.title = title
            let submenu = NSMenu(title: title); item.submenu = submenu; bar.addItem(item)
            return submenu
        }
        func item(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                  _ modifiers: NSEvent.ModifierFlags = .command) {
            let value = NSMenuItem(title: title, action: action, keyEquivalent: key)
            value.keyEquivalentModifierMask = modifiers; menu.addItem(value)
        }
        let app = menu("Nostr Writer")
        item(app, "About Nostr Writer", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        item(app, "Settings…", #selector(WriterWindowController.togglePageSettings(_:)), ",")
        item(app, "Folder, Versions, Keys and Relays…", #selector(AppDelegate.showSettings(_:)))
        app.addItem(.separator())
        // macOS hosts Services - including translation of the selected passage -
        // in the application menu, but AppKit only populates that submenu if the
        // app supplies the item. This menu bar is built programmatically, so
        // without this the whole Services menu is unreachable and ordinary
        // writing loses it. The submenu is intentionally empty here: the system
        // fills it from the registered service providers.
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let services = NSMenu(title: "Services")
        servicesItem.submenu = services
        NSApp.servicesMenu = services
        app.addItem(servicesItem)
        app.addItem(.separator())
        item(app, "Hide Nostr Writer", #selector(NSApplication.hide(_:)), "h")
        item(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        item(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator()); item(app, "Quit Nostr Writer", #selector(NSApplication.terminate(_:)), "q")
        func submenu(_ menu: NSMenu, _ title: String) -> NSMenu {
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: ""), submenu = NSMenu(title: title)
            holder.submenu = submenu; menu.addItem(holder)
            return submenu
        }
        let file = menu("File")
        item(file, "New", #selector(NSDocumentController.newDocument(_:)), "n")
        item(file, "Open Anything…", #selector(WriterWindowController.openAnything(_:)), "o")
        item(file, "Open File…", #selector(NSDocumentController.openDocument(_:)), "o", [.command, .shift])
        submenu(file, "Open Recent").delegate = RecentTexts.shared
        file.addItem(.separator())
        item(file, "Close", #selector(NSWindow.performClose(_:)), "w")
        item(file, "Save", #selector(NSDocument.save(_:)), "s")
        item(file, "Duplicate", #selector(WriterDocument.duplicateWriting(_:)), "s", [.command, .shift])
        item(file, "Rename…", #selector(WriterWindowController.renameText(_:)))
        item(file, "Move To…", #selector(WriterWindowController.moveText(_:)))
        item(file, "Show in Finder", #selector(WriterDocument.revealInFinder(_:)))
        item(file, "Move to Trash", #selector(WriterDocument.moveSourceToTrash(_:)))
        item(file, "Earlier Versions…", #selector(WriterWindowController.showChanges(_:)))
        item(file, "Go Back to the Version Before Today", #selector(WriterDocument.goBackToYesterday(_:)))
        file.addItem(.separator())
        item(file, "Copies", #selector(WriterWindowController.showCopies(_:)))
        item(file, "I Have a Recovery Sheet…", #selector(WriterWindowController.useRecoverySheet(_:)))
        let incoming = submenu(file, "Import")
        item(incoming, "Text Copy…", #selector(AppDelegate.importTextCopy(_:)))
        item(incoming, "Document Archive…", #selector(AppDelegate.openArchive(_:)))
        item(incoming, "Private History…", #selector(AppDelegate.openPrivateHistory(_:)))
        item(file, "Check Writing Record…", #selector(AppDelegate.checkWritingRecord(_:)))
        let export = submenu(file, "Export")
        item(export, "PDF…", #selector(WriterWindowController.exportPDF(_:)), "e", [.command, .shift])
        item(export, "Word Document…", #selector(WriterWindowController.exportWord(_:)))
        export.addItem(.separator())
        item(export, "Document Archive…", #selector(WriterDocument.exportArchive(_:)))
        item(export, "Writing Record…", #selector(WriterDocument.exportWritingRecord(_:)))
        item(export, "Private Writing History…", #selector(WriterDocument.exportPrivateHistory(_:)))
        item(file, "Show the Pages", #selector(WriterWindowController.showPages(_:)), "p", [.command, .option])
        item(file, "Print…", #selector(WriterWindowController.printPages(_:)), "p")
        let edit = menu("Edit")
        item(edit, "Undo", Selector(("undo:")), "z")
        item(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        item(edit, "Cut", #selector(NSText.cut(_:)), "x")
        item(edit, "Copy", #selector(NSText.copy(_:)), "c")
        item(edit, "Paste", #selector(NSText.paste(_:)), "v")
        item(edit, "Paste Bare Words", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .shift])
        item(edit, "Paste as Quotation", #selector(NSText.paste(_:)), "v", [.command, .option])
        edit.items.last?.tag = MarkdownTextView.asQuotation
        item(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        let find = submenu(edit, "Find")
        for (title, action, key, modifiers) in [("Find…", NSTextFinder.Action.showFindInterface, "f", NSEvent.ModifierFlags.command), ("Find Next", .nextMatch, "g", .command),
                                                ("Find Previous", .previousMatch, "g", [.command, .shift]), ("Replace…", .showReplaceInterface, "f", [.command, .option]),
                                                ("Use Selection for Find", .setSearchString, "e", .command)] {
            item(find, title, #selector(NSResponder.performTextFinderAction(_:)), key, modifiers)
            find.items.last?.tag = action.rawValue
        }
        // AppKit does not add a Spelling submenu to a programmatically built
        // menu bar. Its marks are off while writing; a choice made here is kept.
        edit.addItem(.separator())
        let spelling = NSMenu(title: "Spelling and Grammar")
        let spellingItem = NSMenuItem(title: "Spelling and Grammar", action: nil, keyEquivalent: "")
        spellingItem.submenu = spelling
        item(spelling, "Show Spelling and Grammar", #selector(AppDelegate.showSpellingAndGrammar(_:)), ":")
        item(spelling, "Check Document Now", #selector(NSText.checkSpelling(_:)), ";")
        spelling.addItem(.separator())
        item(spelling, "Check Spelling While Typing", #selector(NSTextView.toggleContinuousSpellChecking(_:)))
        item(spelling, "Check Grammar With Spelling", #selector(NSTextView.toggleGrammarChecking(_:)))
        item(spelling, "Correct Spelling Automatically", #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)))
        edit.addItem(spellingItem)
        func hands(_ menu: NSMenu, _ commands: [HandCommand]) {
            for command in commands {
                item(menu, command.title, #selector(PageController.useHands(_:)), command.key.0, command.key.1)
                menu.items.last?.representedObject = command.rawValue
            }
        }
        let format = menu("Format")
        hands(format, [.bold, .italic, .code, .link])
        format.addItem(.separator())
        hands(format, [.heading1, .heading2, .heading3, .noHeading])
        format.addItem(.separator())
        hands(format, [.bullets, .numbers, .tasks, .quotation])
        format.addItem(.separator())
        hands(format, [.hide])
        item(format, "Insert Picture…", #selector(WriterDocument.insertImage(_:)))
        let sentence = menu("Sentence")
        hands(sentence, [.selectMore])
        sentence.addItem(.separator())
        hands(sentence, [.sentenceOn, .sentenceBack, .paragraphDown, .paragraphUp])
        sentence.addItem(.separator())
        func arrow(_ key: Int) -> String { String(UnicodeScalar(key)!) }
        item(sentence, "Earlier Wording", #selector(WriterWindowController.showEarlierWording(_:)), arrow(NSUpArrowFunctionKey), [.command, .option])
        item(sentence, "Later Wording", #selector(WriterWindowController.showLaterWording(_:)), arrow(NSDownArrowFunctionKey), [.command, .option])
        item(sentence, "In Your Own Words", #selector(WriterWindowController.sayInOwnWords(_:)))
        sentence.addItem(.separator())
        item(sentence, "Set Aside", #selector(PageController.setSelectionAside(_:)), "x", [.command, .option])
        item(sentence, "Passages Set Aside", #selector(WriterWindowController.toggleAside(_:)))
        item(sentence, "Listen", #selector(WriterWindowController.listen(_:)), "l", [.command, .option])
        sentence.addItem(.separator())
        item(sentence, "Leave a Line for Tomorrow…", #selector(PageController.leaveLine(_:)))
        item(sentence, "Mark Where It Came From…", #selector(WriterWindowController.markSource(_:)))
        item(sentence, "Dictate on This Mac", #selector(PageController.toggleDictation(_:)))
        let view = menu("View")
        item(view, "Write", #selector(WriterWindowController.showWrite(_:)), "1")
        item(view, "Revise", #selector(WriterWindowController.showRevise(_:)), "2")
        item(view, "Publish", #selector(WriterWindowController.showPublish(_:)), "3")
        view.addItem(.separator())
        item(view, "Your Texts", #selector(WriterWindowController.toggleDrawer(_:)), "s", [.command, .control])
        view.addItem(.separator())
        let papers = NSMenu(title: "Paper"), paper = NSMenuItem(title: "Paper", action: nil, keyEquivalent: "")
        paper.submenu = papers
        for choice in PaperChoice.allCases {
            item(papers, choice.name, #selector(WriterWindowController.choosePaper(_:)))
            papers.items.last?.representedObject = choice.rawValue
        }
        view.addItem(paper)
        let lights = NSMenu(title: "Light"), light = NSMenuItem(title: "Light", action: nil, keyEquivalent: "")
        light.submenu = lights
        for mode in PageLight.Mode.allCases {
            item(lights, mode.name, #selector(WriterWindowController.chooseLight(_:)))
            lights.items.last?.representedObject = mode.rawValue
        }
        lights.addItem(.separator())
        item(lights, "Next", #selector(WriterWindowController.nextLight(_:)), "d")
        view.addItem(light)
        item(view, "Writing Line Stays in Place", #selector(WriterWindowController.toggleWritingLine(_:)), "t", [.command, .option])
        item(view, "Fresh Ink", #selector(WriterWindowController.toggleFreshInk(_:)))
        view.addItem(.separator())
        item(view, "Larger", #selector(WriterWindowController.makeLarger(_:)), "+")
        item(view, "Smaller", #selector(WriterWindowController.makeSmaller(_:)), "-")
        item(view, "As Set", #selector(WriterWindowController.makeAsSet(_:)), "0")
        view.addItem(.separator())
        item(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])
        let session = menu("Session")
        item(session, "Begin a Session…", #selector(AppDelegate.beginOrEndSession(_:)), "f", [.command, .shift])
        item(session, "End Session", #selector(AppDelegate.endFocusSession(_:)))
        item(session, "Go On with the Session", #selector(AppDelegate.continueFocusSession(_:)))
        session.addItem(.separator())
        for sound in Soundscape.allCases {
            item(session, sound.name, #selector(AppDelegate.toggleSound(_:)))
            session.items.last?.representedObject = sound.rawValue
        }
        item(session, "Mute", #selector(AppDelegate.toggleMute(_:)), "m", [.command, .control])
        let publish = menu("Publish")
        item(publish, "Publish…", #selector(WriterWindowController.showPublish(_:)), "p", [.command, .shift])
        item(publish, "Say One Sentence…", #selector(AppDelegate.showQuickPost(_:)), "n", [.command, .shift])
        item(publish, "What Is Still on Its Way", #selector(WriterWindowController.showOnItsWay(_:)))
        publish.addItem(.separator())
        item(publish, "Also as a Draft in Other Nostr Apps", #selector(WriterDocument.toggleEncryptedDraft(_:)))
        publish.addItem(.separator())
        item(publish, "Copy Link", #selector(WriterWindowController.copyArticleLink(_:)))
        item(publish, "Take It Down…", #selector(WriterWindowController.takeArticleDown(_:)))
        let window = menu("Window"); NSApp.windowsMenu = window
        item(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        item(window, "Zoom", #selector(NSWindow.performZoom(_:)))
        item(window, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        let help = menu("Help"); NSApp.helpMenu = help
        item(help, "Nostr Writer Help", #selector(AppDelegate.showWriterHelp(_:)))
        item(help, "Check for Updates…", #selector(AppDelegate.checkForUpdates(_:)))
        return bar
    }
}

/// A key whose command rests during a session says so, instead of only a beep.
private final class WriterMenu: NSMenu {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Keys reach a menu on the main thread only.
        if let action = Self.action(for: event, in: self), MainActor.assumeIsolated({
            guard let focus = (NSApp.delegate as? AppDelegate)?.focus, focus.isLocked else { return false }
            return focus.saysWhy(action)
        }) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private static func action(for event: NSEvent, in menu: NSMenu) -> Selector? {
        let wanted = event.modifierFlags.intersection([.command, .option, .control, .shift]), key = event.charactersIgnoringModifiers?.lowercased()
        for item in menu.items {
            if let submenu = item.submenu { if let found = action(for: event, in: submenu) { return found } }
            else if !item.keyEquivalent.isEmpty, item.keyEquivalent.lowercased() == key, item.keyEquivalentModifierMask == wanted { return item.action }
        }
        return nil
    }
}

/// The texts opened last, read when somebody looks.
@MainActor
private final class RecentTexts: NSObject, NSMenuDelegate {
    static let shared = RecentTexts()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for url in NSDocumentController.shared.recentDocumentURLs.prefix(12) {
            let item = NSMenuItem(title: url.deletingPathExtension().lastPathComponent, action: #selector(AppDelegate.openRecent(_:)), keyEquivalent: "")
            item.representedObject = url
            menu.addItem(item)
        }
        if menu.items.isEmpty { menu.addItem(NSMenuItem(title: "Nothing yet", action: nil, keyEquivalent: "")) }
    }
}

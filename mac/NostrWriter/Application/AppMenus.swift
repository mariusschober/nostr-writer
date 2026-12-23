import AppKit
import WriterFoundation

@MainActor
enum AppMenus {
    static func make() -> NSMenu {
        let bar = NSMenu()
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
        item(app, "Settings…", #selector(AppDelegate.showSettings(_:)), ",")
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
        let file = menu("File")
        item(file, "New", #selector(NSDocumentController.newDocument(_:)), "n")
        item(file, "Open…", #selector(NSDocumentController.openDocument(_:)), "o")
        item(file, "Import Text Copy…", #selector(AppDelegate.importTextCopy(_:)))
        item(file, "Open Document Archive…", #selector(AppDelegate.openArchive(_:)))
        item(file, "Open Private History…", #selector(AppDelegate.openPrivateHistory(_:)))
        item(file, "Check Writing Record…", #selector(AppDelegate.checkWritingRecord(_:)))
        file.addItem(.separator())
        item(file, "Close", #selector(NSWindow.performClose(_:)), "w")
        item(file, "Save", #selector(NSDocument.save(_:)), "s")
        item(file, "Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift])
        item(file, "Duplicate", #selector(WriterDocument.duplicateWriting(_:)))
        item(file, "Revert to the Version Before Today", #selector(WriterDocument.goBackToYesterday(_:)))
        item(file, "Rename…", Selector(("renameDocument:")))
        item(file, "Move To…", Selector(("moveDocument:")))
        item(file, "Move to Trash", #selector(WriterDocument.moveSourceToTrash(_:)))
        item(file, "Show in Finder", #selector(WriterDocument.revealInFinder(_:)))
        file.addItem(.separator())
        let export = NSMenu(title: "Export")
        let exportItem = NSMenuItem(title: "Export", action: nil, keyEquivalent: "")
        exportItem.submenu = export
        item(export, "PDF…", #selector(WriterWindowController.exportPDF(_:)), "e", [.command, .shift])
        item(export, "Word Document…", #selector(WriterWindowController.exportWord(_:)))
        export.addItem(.separator())
        item(export, "Document Archive…", #selector(WriterDocument.exportArchive(_:)))
        item(export, "Writing Record…", #selector(WriterDocument.exportWritingRecord(_:)))
        item(export, "Private Writing History…", #selector(WriterDocument.exportPrivateHistory(_:)))
        file.addItem(exportItem)
        item(file, "Print…", #selector(WriterWindowController.printPages(_:)), "p")
        let edit = menu("Edit")
        item(edit, "Undo", Selector(("undo:")), "z")
        item(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        item(edit, "Cut", #selector(NSText.cut(_:)), "x")
        item(edit, "Copy", #selector(NSText.copy(_:)), "c")
        item(edit, "Paste", #selector(NSText.paste(_:)), "v")
        item(edit, "Paste Plain Words", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .shift])
        item(edit, "Paste as Quotation", #selector(NSText.paste(_:)), "v", [.command, .option])
        edit.items.last?.tag = MarkdownTextView.asQuotation
        item(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        item(edit, "Find…", #selector(NSTextView.performFindPanelAction(_:)), "f")
        edit.items.last?.tag = NSTextFinder.Action.showFindInterface.rawValue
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
                item(menu, command.title, #selector(WriterWindowController.useHands(_:)), command.key.0, command.key.1)
                menu.items.last?.representedObject = command.rawValue
            }
        }
        let format = menu("Format")
        hands(format, [.bold, .italic, .code, .link])
        format.addItem(.separator())
        hands(format, [.heading1, .heading2, .heading3, .noHeading])
        format.addItem(.separator())
        hands(format, [.quotation, .bullets, .numbers, .tasks])
        format.addItem(.separator())
        hands(format, [.hide])
        item(format, "Insert Picture…", #selector(WriterDocument.insertImage(_:)))
        format.addItem(.separator())
        item(format, "Dictate On This Mac", #selector(WriterWindowController.toggleDictation(_:)))
        let sentence = menu("Sentence")
        hands(sentence, [.selectMore])
        sentence.addItem(.separator())
        hands(sentence, [.sentenceBack, .sentenceOn, .paragraphUp, .paragraphDown])
        sentence.addItem(.separator())
        item(sentence, "Leave a Line for Tomorrow…", #selector(WriterWindowController.leaveLine(_:)))
        let view = menu("View")
        item(view, "Toggle Sidebar", #selector(WriterWindowController.toggleSidebar(_:)), "s", [.command, .control])
        item(view, "Toggle Inspector", #selector(WriterWindowController.toggleInspector(_:)), "i", [.command, .option])
        item(view, "Preview Pages", #selector(WriterWindowController.togglePreview(_:)), "p", [.command, .option])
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
        let publish = NSMenuItem(); publish.title = "Publish"; publish.submenu = publishing(); bar.addItem(publish)
        let focus = menu("Focus")
        item(focus, "Time to Write…", #selector(AppDelegate.startFocusSession(_:)), "f", [.command, .option])
        item(focus, "Continue Session", #selector(AppDelegate.continueFocusSession(_:)))
        item(focus, "End Session", #selector(AppDelegate.endFocusSession(_:)), "e", [.command, .option])
        focus.addItem(.separator())
        for sound in Soundscape.allCases {
            item(focus, sound.name, #selector(AppDelegate.toggleSound(_:)))
            focus.items.last?.representedObject = sound.rawValue
        }
        item(focus, "Mute Sound", #selector(AppDelegate.toggleMute(_:)), "m", [.command, .control])
        let passage = menu("Passage")
        item(passage, "Show Inspector", #selector(WriterWindowController.showPassageInspector(_:)))
        let window = menu("Window"); NSApp.windowsMenu = window
        item(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        item(window, "Zoom", #selector(NSWindow.performZoom(_:)))
        item(window, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        let help = menu("Help"); NSApp.helpMenu = help
        item(help, "Nostr Writer Help", #selector(AppDelegate.showWriterHelp(_:)))
        item(help, "Check for Updates…", #selector(AppDelegate.checkForUpdates(_:)))
        return bar
    }

    /// The same commands in the menu bar and beside the Publish button.
    private static func publishing() -> NSMenu {
        let menu = NSMenu(title: "Publish")
        func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) {
            let value = NSMenuItem(title: title, action: action, keyEquivalent: key)
            value.keyEquivalentModifierMask = modifiers; menu.addItem(value)
        }
        item("Review and Publish…", #selector(WriterWindowController.reviewAndPublish(_:)), "p", [.command, .shift])
        menu.addItem(.separator())
        item("Quick Post…", #selector(AppDelegate.showQuickPost(_:)), "n", [.command, .shift])
        item("Outbox", #selector(AppDelegate.showOutbox(_:)), "o", [.command, .option])
        menu.addItem(.separator())
        item("Keep Encrypted Draft on Relays", #selector(WriterDocument.toggleEncryptedDraft(_:)))
        item("Open Draft from Relays…", #selector(AppDelegate.showRemoteDrafts(_:)))
        item("Remove Encrypted Draft from Relays…", #selector(WriterDocument.removeEncryptedDraft(_:)))
        return menu
    }
}

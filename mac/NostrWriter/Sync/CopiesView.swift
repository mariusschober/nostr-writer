import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WriterFoundation
import WriterNostr
import WriterStorage

/// The page Copies: where every text is, in front of the page one writes on.
@MainActor
final class CopiesController {
    let model: CopiesModel
    let view: NSView

    init(copy: SecondCopy, window: WriterWindowController) {
        model = CopiesModel(copy: copy)
        model.window = window
        let host = NSHostingView.laid(CopiesPage(model: model, copy: copy), label: "Copies")
        host.sizingOptions = []
        view = host
        model.begin()
    }

    func stop() { model.stop() }
}

@MainActor
final class CopiesModel: ObservableObject {
    enum Place: Equatable { case overview, join, tryIt }
    @Published var place = Place.overview
    /// Texts of the folder, also before there is a relay.
    @Published private(set) var count = 0
    @Published var isAdding = false
    @Published var address = ""
    @Published private(set) var suggestions: [String] = []
    @Published private(set) var busyWith: String?
    @Published private(set) var said: String?
    /// A relay that wants to know who is asking.
    @Published private(set) var wantsName: String?

    // A sheet of paper in the author's hand.
    @Published var code = "" { didSet { if code != oldValue { found = nil; proof = nil; problem = nil } } }
    @Published var relays = ""
    @Published private(set) var found: LibraryRestore.Found?
    @Published private(set) var proof: SyncedVersion?
    @Published private(set) var problem: String?
    @Published private(set) var here = 0
    @Published private(set) var isWorking = false
    @Published private(set) var sheetWantsName = false
    @Published var isLooking = false

    let copy: SecondCopy
    weak var window: WriterWindowController?
    private var good: [SyncRelay] = []
    private var work: Task<Void, Never>?

    init(copy: SecondCopy) { self.copy = copy; isAdding = copy.settings.relays.isEmpty }

    func begin() {
        Task {
            copy.desk.keeper.begin()
            await copy.desk.keeper.settle()
            count = await copy.desk.keeper.index.texts(in: copy.desk.home).count
        }
        guard copy.settings.relays.isEmpty, let nostr = (NSApp?.delegate as? AppDelegate)?.nostr, nostr.isInUse else { return }
        Task {
            // The author's own lists come first. Nothing is sent to any of them here.
            guard let own = try? await nostr.proposedRelays() else { return }
            var seen: Set<String> = []
            suggestions = (own.private + own.write).map(\.description).filter { seen.insert($0).inserted }.prefix(6).map(\.self)
        }
    }

    func stop() { work?.cancel(); isLooking = false }

    func enter(_ new: Place) {
        work?.cancel(); isWorking = false; isLooking = false
        place = new; code = ""; found = nil; proof = nil; problem = nil; sheetWantsName = false
        relays = new == .tryIt ? copy.settings.relays.map(\.address).joined(separator: "\n") : ""
    }

    // MARK: Relays

    func add(_ address: String, mayUseName: Bool = false) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard busyWith == nil, !address.isEmpty else { return }
        busyWith = address; said = nil; wantsName = nil
        Task {
            defer { busyWith = nil }
            do {
                let outcome = try await copy.add(address, mayUseName: mayUseName)
                said = CopiesWords.trial(outcome, address)
                switch outcome {
                case .works: self.address = ""; suggestions.removeAll { $0 == address }; isAdding = false
                case .wantsName: if copy.nameLabel() != nil { wantsName = address }
                default: break
                }
            } catch { said = error.localizedDescription }
        }
    }

    func takeOff(_ relay: SyncRelay) {
        let alert = NSAlert()
        alert.messageText = "Take your texts off \(relay.host)?"
        alert.informativeText = "The relay is asked to delete everything it keeps for you, and this Mac stops using it. Your texts here stay. A Mac that still uses the relay puts them there again."
        alert.addButton(withTitle: "Take Them Off").hasDestructiveAction = true; alert.addButton(withTitle: "Cancel")
        ask(alert) { [weak self] in
            guard let self else { return }
            busyWith = relay.address
            Task { let isDone = await self.copy.takeOff(relay); self.busyWith = nil; self.said = isDone ? "\(relay.host) was asked to delete everything, and nothing came back any more." : "\(relay.host) did not do it. Nothing has changed here." }
        }
    }

    private func ask(_ alert: NSAlert, _ then: @escaping @MainActor () -> Void) {
        guard let window = window?.window else { return }
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { then() } }
    }

    // MARK: The sheet

    var sheetPage: RecoverySheetPaper? {
        do { return RecoverySheetPaper(sheet: try copy.sheet(), library: copy.desk.home.lastPathComponent, paper: NSPrintInfo.shared.paperSize) }
        catch { said = error.localizedDescription; return nil }
    }

    func printSheet() {
        guard let page = sheetPage, let window = window?.window else { return }
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        (info.leftMargin, info.rightMargin, info.topMargin, info.bottomMargin) = (0, 0, 0, 0)
        info.isHorizontallyCentered = true; info.isVerticallyCentered = true
        let work = NSPrintOperation(view: page, printInfo: info)
        work.jobTitle = "Recovery sheet"
        printing.onEnd = { [weak self] in self?.copy.wasPrinted() }
        work.runModal(for: window, delegate: printing, didRun: #selector(Printing.ended(_:success:context:)), contextInfo: nil)
    }
    private let printing = Printing()

    func saveSheet() {
        guard let page = sheetPage, let window = window?.window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]; panel.nameFieldStringValue = "Recovery sheet.pdf"
        panel.message = "Whoever finds this file can read your texts. Print it, and then delete it."
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = panel.url, let self else { return }
            do { try page.pdf.write(to: url, options: .atomic); copy.wasPrinted() } catch { said = "The file couldn’t be written: \(error.localizedDescription)" }
        }
    }

    func makeNewKey() {
        let alert = NSAlert()
        alert.messageText = "Make a new key?"
        alert.informativeText = "Everything goes out again under the new key, and your relays are asked to delete the rest. The old sheet opens nothing new. What somebody already copied from a relay, they can still read.\n\nYour other Macs need the new sheet."
        alert.addButton(withTitle: "Make a New Key"); alert.addButton(withTitle: "Cancel")
        ask(alert) { [weak self] in
            guard let self else { return }
            Task { do { try await self.copy.makeNewKey(); self.said = "There is a new key. Print the new sheet." } catch { self.said = error.localizedDescription } }
        }
    }

    // MARK: Typing it in

    /// What is wrong with the code so far, in one sentence.
    var codeProblem: String? {
        let letters = code.filter { !$0.isWhitespace && $0 != "-" }
        guard !letters.isEmpty else { return nil }
        do { _ = try LibraryKey(code: code); return nil }
        catch LibraryKey.CodeProblem.wrongLetters(let places) {
            let wrong = places.compactMap { letters.indices.contains(letters.index(letters.startIndex, offsetBy: $0)) ? "“\(letters[letters.index(letters.startIndex, offsetBy: $0)])”" : nil }
            return "\(wrong.prefix(3).joined(separator: ", ")) can’t occur in a code."
        }
        // Still typing.
        catch LibraryKey.CodeProblem.tooShort { return nil }
        catch { return error.localizedDescription }
    }
    var typedKey: LibraryKey? { try? LibraryKey(code: code) }
    private var typedRelays: [String] { relays.split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap { try? RelaySettings.normalized(String($0)) } }
    var canLook: Bool { typedKey != nil && !typedRelays.isEmpty && !isWorking }

    /// The square on the sheet, from the camera or a picture.
    func read(_ square: String) {
        do {
            let sheet = try RecoverySheet(square: square)
            isLooking = false
            code = sheet.key.groups.joined(separator: " ")
            if !sheet.relays.isEmpty { relays = sheet.relays.joined(separator: "\n") }
            look()
        } catch { problem = "This square isn’t from a recovery sheet." }
    }

    func choosePicture() {
        guard let window = window?.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]; panel.message = "A picture of your recovery sheet"
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = panel.url else { return }
            Task {
                let square = await Task.detached { SquareReader.read(url) }.value
                if let square { self?.read(square) } else { self?.problem = "No square was found in this picture." }
            }
        }
    }

    func look(mayUseName: Bool = false) {
        guard let key = typedKey, canLook else { return }
        if place == .tryIt, (try? copy.key()) != key { problem = "This is another key than the one your texts are closed with now. This sheet opens nothing new. Print a new one."; return }
        let sheet = RecoverySheet(key: key, relays: typedRelays)
        isWorking = true; problem = nil; found = nil; proof = nil; sheetWantsName = false
        work = Task {
            let (all, relays, wantsName) = await copy.look(with: sheet, mayUseName: mayUseName)
            guard !Task.isCancelled else { return }
            let known = Set(await copy.library.numbers())
            guard !Task.isCancelled else { return }
            isWorking = false; good = relays; sheetWantsName = wantsName && copy.nameLabel() != nil
            let texts = all.texts.filter { !$0.version.isInTrash }
            if place == .tryIt {
                // The longest one says most.
                proof = texts.max { $0.version.text.count < $1.version.text.count }?.version
                if proof != nil { copy.wasTried() }
            } else {
                found = all; here = texts.count { known.contains($0.id) }
            }
            if texts.isEmpty { problem = all.problems.isEmpty ? "The code is right, but these relays keep nothing under it." : all.problems.sorted { $0.key < $1.key }.map { "\(SyncRelay(address: $0.key).host): \($0.value)" }.joined(separator: "\n") }
        }
    }

    var foundTexts: Int { found?.texts.count { !$0.version.isInTrash } ?? 0 }

    func join() {
        guard let key = typedKey, found != nil, !isWorking else { return }
        isWorking = true
        work = Task {
            defer { isWorking = false }
            do {
                try await copy.join(RecoverySheet(key: key, relays: good.map(\.address)), good)
                enter(.overview); isAdding = false
                said = "Your texts are coming in. You can go on writing."
            } catch { problem = error.localizedDescription }
        }
    }
}

@MainActor
private final class Printing: NSObject {
    var onEnd: (() -> Void)?
    @objc func ended(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) { if success { onEnd?() } }
}

// MARK: - The page

struct CopiesPage: View {
    @ObservedObject var model: CopiesModel
    @ObservedObject var copy: SecondCopy

    var body: some View {
        GeometryReader { room in
            let side = min(88, max(32, (room.size.width - 1_064) / 2)), isWide = room.size.width >= 980
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    switch model.place {
                    case .overview: overview(isWide: isWide)
                    case .join, .tryIt: SheetEntry(model: model, copy: copy)
                    }
                }
                .frame(maxWidth: 1_064, minHeight: max(0, room.size.height - 36 - 30), alignment: .topLeading)
                .padding(.init(top: 36, leading: side, bottom: 30, trailing: side))
                .frame(maxWidth: .infinity, alignment: room.size.width > 1_240 ? .top : .topLeading)
            }
            .scrollIndicators(.automatic)
        }
        .foregroundStyle(Color(nsColor: WriterColor.ink))
        .background(Color(nsColor: WriterColor.paper))
        .accessibilityElement(children: .contain).accessibilityIdentifier("copies")
    }

    @ViewBuilder
    private func overview(isWide: Bool) -> some View {
        let status = copy.status
        Headline(title: CopiesWords.head(status, isOn: copy.isOn, count: model.count), text: CopiesWords.below(status, isOn: copy.isOn))
        if let said = model.said { Text(said).font(.system(size: 13.5)).foregroundStyle(.quiet).padding(.top, 14).textSelection(.enabled) }
        (isWide ? AnyLayout(HStackLayout(alignment: .top, spacing: 58)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 34))) {
            Column(title: "Your Macs") { macs(status) }
            Column(title: "Your relays") { relays(status) }
            Column(title: "If this Mac is gone") { sheet }
        }
        .padding(.top, 44)
        Spacer(minLength: 40)
        VStack(alignment: .leading, spacing: 0) {
            Hairline()
            Text(CopiesWords.whatARelaySees).font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(.quiet).padding(.top, 16).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Macs

    @ViewBuilder
    private func macs(_ status: SyncStatus) -> some View {
        if let drive = copy.drive {
            Row(title: "This Mac", isWell: true, text: "\(drive) keeps this folder in step. Your relays keep a copy.", actions: copy.isOn ? [.init("Bring back what is missing here") { Task { await copy.bringBackMissing() } }] : [])
        } else {
            Row(title: "This Mac", isWell: true, text: "Plain files in \(home). They open in any other app, with or without this one.")
        }
        ForEach(status.macs.filter { $0.mac != status.mac }, id: \.mac) { mac in
            Row(title: mac.called, isWell: true, text: CopiesWords.mac(mac) + (copy.drive == nil && mac.drive != nil ? " It takes nothing from here. Put this folder there too, or take that one out." : ""))
        }
        let away = status.lost.filter(copy.settings.askedAbout.contains)
        if !away.isEmpty {
            Row(title: "Not in your folder any more", isWell: false, text: "\(CopiesWords.texts(away.count)) \(away.count == 1 ? "is" : "are") still on your relays.", actions: [.init("Bring back") { Task { for id in away { await copy.bringBack(id) } } }])
        }
        if !status.trash.isEmpty {
            Row(title: "In the Trash", text: "They go for good after thirty days. Until then they can come back, on every Mac.") {
                ForEach(status.trash.sorted { $0.value < $1.value }.prefix(6), id: \.key) { id, name in
                    HStack(spacing: 10) {
                        Text("“\(CopiesWords.title(name))”").lineLimit(1)
                        Button("Put back") { Task { await copy.bringBack(id) } }.buttonStyle(.plain).fontWeight(.semibold)
                    }.font(.system(size: 13))
                }
            }
        }
        if !copy.library.leftOut.isEmpty, copy.isOn {
            Row(title: "Only on this Mac", isWell: false, text: "“\(CopiesWords.title(copy.library.leftOut[0]))”\(copy.library.leftOut.count > 1 ? " and \(copy.library.leftOut.count - 1) more" : "") can’t travel under \(copy.library.leftOut.count > 1 ? "their names" : "its name"). A shorter name without unusual signs helps.")
        }
        Row(title: "Join another Mac", text: "With the recovery sheet, typed in or held to its camera.")
        Row(title: "Join this Mac to another one", actions: [.init("I have a recovery sheet") { model.enter(.join) }])
    }

    private var home: String {
        let parts = copy.desk.home.standardizedFileURL.pathComponents.suffix(2).filter { $0 != "/" }
        return parts.joined(separator: ", ")
    }

    // MARK: Relays

    @ViewBuilder
    private func relays(_ status: SyncStatus) -> some View {
        ForEach(copy.settings.relays) { relay in
            if let one = status.relays.first(where: { $0.id == relay.id }) {
                let (text, isWell) = CopiesWords.relay(one, of: status)
                Row(title: relay.host, isWell: isWell, text: text, actions: actions(one), more: more(relay))
            } else {
                Row(title: relay.host, isWell: false, text: copy.isOn ? "Not asked yet." : "The second copy is switched off. What lies there stays there.", more: more(relay))
            }
        }
        if !copy.isOn, !copy.settings.relays.isEmpty { Row(title: "Switched off", actions: [.init("Switch it on") { Task { await copy.switchOn() } }]) }
        else if !copy.settings.relays.isEmpty {
            Row(title: "", actions: [.init(copy.isChecking ? "Checking…" : "Check now") { Task { await copy.checkNow() } }])
        }
        if model.isAdding { adding } else { Row(title: "Add a relay", onTitle: { model.isAdding = true }) }
    }

    private func actions(_ one: SyncStatus.Relay) -> [Row<EmptyView>.Action] {
        guard case .refusing(let why) = one.state else { return [] }
        if CopiesWords.isTooLarge(why), let less = one.relay.size.smaller { return [.init("Send it in smaller pieces") { Task { await copy.change(one.relay) { $0.size = less } } }] }
        if CopiesWords.isAboutPeople(why), let name = copy.nameLabel() { return [.init("Log in as \(name)") { model.add(one.relay.address, mayUseName: true) }] }
        return []
    }

    private func more(_ relay: SyncRelay) -> [Row<EmptyView>.Action] {
        [.init("Stop Using It") { Task { await copy.leave(relay) } }, .init("Take My Texts Off This Relay…") { model.takeOff(relay) }, .init("Copy the Library’s Public Name") { if let name = copy.publicName { Pasteboard.copy(name) } }]
    }

    private var adding: some View {
        VStack(alignment: .leading, spacing: 9) {
            Hairline()
            ForEach(model.suggestions, id: \.self) { address in
                HStack {
                    Text(SyncRelay(address: address).host).font(.system(size: 14))
                    Spacer()
                    Button("Keep my texts there") { model.add(address) }.buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).disabled(model.busyWith != nil)
                }
            }
            HStack(spacing: 10) {
                TextField("Address of a relay", text: $model.address).textFieldStyle(.plain).font(.system(size: 14)).leavesWordsToTheAuthor()
                    .onSubmit { model.add(model.address) }.accessibilityIdentifier("relay-address")
                    .padding(.vertical, 5).overlay(alignment: .bottom) { Hairline() }
            }
            if let busy = model.busyWith { Text("Trying \(SyncRelay(address: busy).host): it is given something, asked for it again, and told to forget it.").font(.system(size: 13)).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true) }
            else { Button("Keep my texts there") { model.add(model.address) }.buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).disabled(model.address.trimmingCharacters(in: .whitespaces).isEmpty).accessibilityIdentifier("relay-add") }
            if let address = model.wantsName, let name = copy.nameLabel() {
                Text("Log in as \(name): this relay will know whose texts these are, and still can’t read them.").font(.system(size: 13)).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
                Button("Log in as \(name)") { model.add(address, mayUseName: true) }.buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
            }
            Text("Is it your own relay? Then let the library in by its public name, and it needs no login of yours.").font(.system(size: 13)).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
            Button("Copy the library’s public name") { if let name = copy.publicName { Pasteboard.copy(name) } }.buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
        }
        .padding(.bottom, 12)
    }

    // MARK: The sheet

    @ViewBuilder
    private var sheet: some View {
        if copy.isKeyMissing {
            Row(title: "The key is missing", isWell: false, text: "Your texts open as always. Only earlier versions and the copies need the key.",
                actions: [.init("Use the recovery sheet") { model.enter(.join) }, .init("Make a new key…") { model.makeNewKey() }])
        } else if let date = copy.settings.printedAt {
            Row(title: "Recovery sheet", isWell: true, text: "Made on \(When.day(Date(timeIntervalSince1970: date), now: Date())). A new Mac, this sheet and one relay bring everything back.",
                actions: [.init("Print it again") { model.printSheet() }], more: sheetMore)
        } else if copy.settings.relays.isEmpty {
            Row(title: "Recovery sheet", text: "One sheet of paper brings everything back. It comes with the first relay.")
        } else {
            Row(title: "Recovery sheet", isWell: copy.settings.triedAt != nil, text: "One sheet of paper brings everything back.",
                actions: [.init("Print…") { model.printSheet() }, .init("Save as PDF…") { model.saveSheet() }] + (copy.shouldOfferSheet ? [.init("Not now") { copy.sheetWasPutOff() }] : []), more: sheetMore)
        }
        if !copy.settings.relays.isEmpty, !copy.isKeyMissing {
            Row(title: "Try it", text: "The app fetches one text with the code from your sheet, and shows it to you. Two minutes, once a year.", actions: [.init("Start") { model.enter(.tryIt) }])
        }
    }

    private var sheetMore: [Row<EmptyView>.Action] { [.init("Save as PDF…") { model.saveSheet() }, .init("The Sheet Is Lost: Make a New Key…") { model.makeNewKey() }] }
}

private struct Headline: View {
    let title: String, text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.custom("Newsreader", fixedSize: 52)).tracking(-0.9).lineSpacing(-2).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            Text(text).font(.custom("Newsreader", fixedSize: 23)).lineSpacing(4).foregroundStyle(.quiet).frame(maxWidth: 780, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Hairline: View { var body: some View { Rectangle().fill(Color(nsColor: WriterColor.line)).frame(height: 1) } }

private struct Column<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 14, weight: .semibold)).frame(height: 20).padding(.bottom, 14).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: 316, alignment: .leading)
    }
}

/// One thing that keeps texts, with a green or an orange dot.
struct Row<Extra: View>: View {
    struct Action: Identifiable {
        let title: String, act: @MainActor () -> Void
        var id: String { title }
        init(_ title: String, _ act: @escaping @MainActor () -> Void) { self.title = title; self.act = act }
    }
    let title: String
    var isWell: Bool?
    var text = ""
    var actions: [Action] = []
    var more: [Action] = []
    var onTitle: (() -> Void)?
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !title.isEmpty { Hairline() }
            VStack(alignment: .leading, spacing: 0) {
                if !title.isEmpty {
                    HStack(spacing: 9) {
                        if let isWell {
                            Circle().fill(isWell ? Color(red: 0.18, green: 0.545, blue: 0.341) : Color(red: 0.851, green: 0.51, blue: 0.169)).frame(width: 8, height: 8)
                                .accessibilityLabel(isWell ? "Well" : "Needs a look")
                        }
                        if let onTitle { Button(title, action: onTitle).buttonStyle(.plain) } else { Text(title) }
                        Spacer(minLength: 0)
                        if !more.isEmpty {
                            Menu { ForEach(more) { one in Button(one.title) { one.act() } } } label: { Image(systemName: "ellipsis").foregroundStyle(.quiet) }
                                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(title)")
                        }
                    }
                    .font(.system(size: 15, weight: .medium)).frame(minHeight: 22)
                }
                VStack(alignment: .leading, spacing: 3) {
                    if !text.isEmpty { Text(text).font(.system(size: 13.5)).lineSpacing(3).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true) }
                    if !actions.isEmpty {
                        FlowRow(spacing: 16, lines: 2) {
                            ForEach(actions) { one in Button(one.title) { one.act() }.buttonStyle(.plain).font(.system(size: 13, weight: .semibold)) }
                        }
                    }
                    extra
                }
                .padding(.leading, isWell == nil ? 0 : 17)
            }
            .padding(.vertical, 12)
        }
        .accessibilityElement(children: .contain)
    }
}

extension Row where Extra == EmptyView {
    init(title: String, isWell: Bool? = nil, text: String = "", actions: [Action] = [], more: [Action] = [], onTitle: (() -> Void)? = nil) {
        self.init(title: title, isWell: isWell, text: text, actions: actions, more: more, onTitle: onTitle) { EmptyView() }
    }
}

/// The code from a sheet of paper, and what it brings back.
private struct SheetEntry: View {
    @ObservedObject var model: CopiesModel
    @ObservedObject var copy: SecondCopy

    var body: some View {
        let isTrial = model.place == .tryIt
        if let proof = model.proof {
            Headline(title: "Your sheet works.", text: "This text came from a relay a moment ago, opened with nothing but the code you gave.")
            VStack(alignment: .leading, spacing: 8) {
                Text(CopiesWords.title(proof.name)).font(.system(size: 15, weight: .semibold))
                Text(String(proof.text.prefix(600))).font(.custom("Newsreader", fixedSize: 18)).lineSpacing(6).lineLimit(9)
            }
            .frame(maxWidth: 680, alignment: .leading).padding(.top, 36)
            Button("Done") { model.enter(.overview) }.buttonStyle(.plain).fontWeight(.semibold).padding(.top, 24).keyboardShortcut(.defaultAction)
        } else {
            Headline(title: isTrial ? "Take your sheet in your hand." : "Your recovery sheet", text: isTrial ? "For a moment the app forgets that it knows the code. Type it from the paper, or hold the paper to the camera." : "Hold the square to the camera, or type the code. Capitals, spaces and line breaks don’t matter.")
            VStack(alignment: .leading, spacing: 18) {
                field("The code", $model.code, height: 92, isCode: true).keepsKeyFromScreenSharing().accessibilityIdentifier("sheet-code")
                if let problem = model.codeProblem { Text(problem).font(.system(size: 13)).foregroundStyle(Color(nsColor: WriterColor.caret)) }
                HStack(spacing: 18) {
                    Button(model.isLooking ? "Close the camera" : "Hold it to the camera") { model.isLooking.toggle() }
                    Button("Choose a picture…") { model.choosePicture() }
                }.buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
                if model.isLooking { CameraView { model.read($0) }.frame(width: 480, height: 300).clipShape(.rect(cornerRadius: 10)) }
                field("Your relays", $model.relays, height: 58, isCode: false).accessibilityIdentifier("sheet-relays")
                if let problem = model.problem { Text(problem).font(.system(size: 13.5)).foregroundStyle(.quiet).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                if model.sheetWantsName, let name = copy.nameLabel() {
                    Button("Log in as \(name): the relay will know whose texts these are") { model.look(mayUseName: true) }.buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
                }
                if model.found != nil, model.foundTexts > 0 {
                    Text("\(CopiesWords.texts(model.foundTexts)) found. \(model.here == 0 ? "None is here yet." : "\(model.here.formatted()) \(model.here == 1 ? "is" : "are") here.")").font(.custom("Newsreader", fixedSize: 23)).padding(.top, 6)
                    Text(copy.isOn ? "What is on this Mac already is joined with them, and nothing is lost. From then on the key of this sheet closes everything." : "What is on this Mac already stays, and goes along with them.").font(.system(size: 13.5)).foregroundStyle(.quiet)
                }
                HStack(spacing: 18) {
                    if model.isWorking { ProgressView().controlSize(.small); Text("Asking your relays…").foregroundStyle(.quiet) }
                    else if model.found != nil, model.foundTexts > 0 { Button("Bring them here") { model.join() }.fontWeight(.semibold).keyboardShortcut(.defaultAction).accessibilityIdentifier("sheet-join") }
                    else { Button(isTrial ? "Fetch one text" : "Look for my texts") { model.look() }.fontWeight(.semibold).disabled(!model.canLook).keyboardShortcut(.defaultAction).accessibilityIdentifier("sheet-look") }
                    Button("Back") { model.enter(.overview) }.foregroundStyle(.quiet)
                }
                .buttonStyle(.plain).font(.system(size: 14)).padding(.top, 6)
            }
            .frame(maxWidth: 560, alignment: .leading).padding(.top, 36)
        }
    }

    private func field(_ label: String, _ text: Binding<String>, height: CGFloat, isCode: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(.quiet)
            TextEditor(text: text).font(.system(size: isCode ? 17 : 14, design: isCode ? .monospaced : .default)).scrollContentBackground(.hidden).leavesWordsToTheAuthor()
                .frame(height: height).padding(8).background(Color(nsColor: WriterColor.raise), in: .rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: WriterColor.line)) }.accessibilityLabel(label)
        }
    }
}

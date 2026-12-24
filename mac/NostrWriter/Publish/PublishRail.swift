import SwiftUI
import UniformTypeIdentifiers
import WriterFoundation
import WriterNostr

/// What belongs to the article and doesn't stand in it, and the one button.
struct PublishRail: View {
    @ObservedObject var model: PublishModel
    @ObservedObject var center: NostrCenter
    @ObservedObject var outside: PublishOutside
    @AppStorage(NostrCenter.pictureServersKey) private var servers = ""
    @State private var isAdding = false
    @State private var topic = ""
    @State private var server = ""
    @State private var showsAll = false
    @State private var asking: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            head
            if showsParts { parts }
            remarks
            if model.mode != .settled || showsParts { foot }
        }
        .frame(width: 224, alignment: .leading)
        .leavesWordsToTheAuthor()
        .accessibilityElement(children: .contain).accessibilityLabel("About this article")
    }

    private var isOver: Bool { model.mode == .settled || model.mode == .sent }
    private var showsParts: Bool { !isOver || showsAll }

    // MARK: At the top

    @ViewBuilder private var head: some View {
        if let item = model.item {
            ArrivalView(center: center, item: item, onCopy: { model.copyLink(asNostr: $0) })
            if !showsAll { WordButton("Topics, picture and relays") { showsAll = true } }
        } else if let question = model.question { ask(question) }
        else if let newer = model.newer {
            said("The relays have a newer version, from \(PublishWords.day(newer.createdAt))", "It didn’t come from here. What you wrote since stays, whatever you choose.")
            choices([("Bring it in", true, { model.bringIn() }), ("Publish mine anyway", false, { model.publishMineAnyway() })])
        } else if let published = model.published {
            if model.mode == .settled {
                said("Published \(PublishWords.on(published.publishedAt))", foundOnAll)
                HStack(spacing: 14) {
                    LinkButton { model.copyLink(asNostr: $0) }
                    if let link = model.link, let url = URL(string: link) { WordButton("Open") { LinkQuestion.ask(url, in: NSApp.keyWindow) } }
                }.padding(.top, -12)
                if !showsAll { WordButton("Topics, picture and relays") { showsAll = true } }
            } else {
                said("This revises the article you published \(PublishWords.on(published.publishedAt))",
                     ["Same address, so every link to it keeps working.", model.look?.newest == nil ? nil : outside.changes].compactMap { $0 }.joined(separator: " "))
            }
            if showsParts { places(published) }
        }
    }

    private var foundOnAll: String {
        guard let look = model.look else { return "" }
        let have = look.answers.count { if case .found = $0.answer { true } else { false } }
        return have == 0 ? "No relay gives it back at the moment." : "Found on \(PublishWords.relays(have, of: look.answers.count))."
    }

    private func said(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 15 * Around.scale, weight: .semibold)).foregroundStyle(Color(nsColor: WriterColor.ink)).lineSpacing(3)
            if !text.isEmpty { Text(text).font(.system(size: 13 * Around.scale)).foregroundStyle(.quiet).lineSpacing(3) }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func choices(_ all: [(String, Bool, () -> Void)]) -> some View {
        VStack(alignment: .leading, spacing: 6) { ForEach(all, id: \.0) { WordButton($0.0, isStrong: $0.1, act: $0.2) } }.padding(.top, -10)
    }

    @ViewBuilder private func ask(_ question: PublishModel.Question) -> some View {
        switch question {
        case .likely(let one):
            said("Is this the article you published \(PublishWords.on(one.publishedAt))?", "“\(one.title)” has many of the same sentences.")
            choices([("This is a revision of it", true, { model.isRevision(of: one) }), ("It is a new one", false, { model.isNewOne() })])
        case .taken(let address, let one):
            said("You already have an article at this address" + (one.map { ", from \(PublishWords.day($0.publishedAt))" } ?? ""), address)
            choices((one.map { one in [("This is a revision of it", true, { model.isRevision(of: one) })] } ?? []) + [("It is a new one", one == nil, { model.isNewOne() })])
        }
    }

    private func group(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.system(size: 12.5 * Around.scale)).foregroundStyle(.quiet)
            content()
        }.accessibilityElement(children: .contain).accessibilityLabel(name)
    }
    private func value(_ text: String, _ colour: NSColor = WriterColor.ink) -> some View { Text(text).font(.system(size: 14 * Around.scale)).foregroundStyle(Color(nsColor: colour)).lineSpacing(3) }

    @ViewBuilder private func places(_ published: ArticleNote.Published) -> some View {
        group("Address") { value(published.identifier).textSelection(.enabled) }
        if let look = model.look {
            group("Was found on") {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(look.answers, id: \.relay.description) { relay, answer in
                        switch answer {
                        case .found(let one):
                            let isOld = one.createdAt < look.newest?.createdAt ?? 0
                            value(isOld ? "\(RelayName.short(relay.description)) has an older version" : "\(RelayName.short(relay.description)), \(PublishWords.day(one.createdAt))", isOld ? WriterColor.ember : WriterColor.ink)
                        case .nothing: value("\(RelayName.short(relay.description)) doesn’t have it", WriterColor.quiet)
                        case .silent: value("\(RelayName.short(relay.description)) didn’t answer", WriterColor.quiet)
                        }
                    }
                }
            }
        } else if model.stage == .looking { value("Asking the relays…", WriterColor.quiet) }
    }

    // MARK: What belongs to it

    @ViewBuilder private var parts: some View {
        group("Topics") {
            Flow(spacing: 6) {
                ForEach(model.text.topics, id: \.self) { topic in Chip(topic: topic, onRemove: model.text.topicsInText.contains(topic) ? nil : { model.remove(topic: topic) }) }
                if isAdding {
                    RailField("topic", text: $topic, onDone: { if !topic.isEmpty { model.add(topic: topic) }; let goesOn = !topic.isEmpty; topic = ""; isAdding = goesOn }, onLeave: { topic = ""; isAdding = false })
                        .frame(width: 96)
                } else { WordButton("Add") { isAdding = true }.frame(height: 26).accessibilityLabel("Add a topic") }
            }
        }
        group("Picture") { PicturePlace(model: model) }
        if !model.text.people.isEmpty {
            group("People") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.text.people, id: \.name) { one in
                        PersonLine(model: model, mention: one, isOpen: Binding(get: { asking == one.name }, set: { asking = $0 ? one.name : nil }))
                    }
                }
            }
        }
        if model.author != nil {
            group("Goes to") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(center.relays.publicRelays, id: \.self) { relay in
                        let isOut = model.isLeftOut(relay)
                        Button { model.toggle(relay) } label: {
                            Text(RelayName.short(relay)).font(.system(size: 14 * Around.scale)).strikethrough(isOut).foregroundStyle(Color(nsColor: isOut ? WriterColor.rest : WriterColor.ink)).frame(height: 18).contentShape(.rect)
                        }
                        .buttonStyle(.plain).help(isOut ? "Click to send it there again" : "Click to leave it out")
                        .accessibilityValue(isOut ? "Left out" : "Goes there")
                    }
                    if center.relays.publicRelays.isEmpty { WordButton("Choose relays", isStrong: true) { outside.showNames() } }
                }
            }
            if model.needsServer || (!model.text.waitingPictures.isEmpty && !servers.isEmpty) {
                group("Pictures go to") {
                    if model.needsServer {
                        RailField("pictures.example.com", text: $server, onDone: { model.use(server: server) }, onLeave: {})
                    } else { value(RelayName.short(servers).replacingOccurrences(of: "https://", with: "")) }
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Toggle(isOn: Binding(get: { outside.isDraft }, set: { _ in outside.toggleDraft() })) {
                    Text("Also as a draft in other Nostr apps").font(.system(size: 13 * Around.scale)).foregroundStyle(Color(nsColor: WriterColor.ink)).fixedSize(horizontal: false, vertical: true)
                }.toggleStyle(.switch).controlSize(.mini)
                Text(WriterDocument.whatADraftShows).font(.system(size: 12.5 * Around.scale)).foregroundStyle(.quiet).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Remarks and the button

    @ViewBuilder private var remarks: some View {
        let remarks = model.remarks.prefix(3)
        if !remarks.isEmpty, model.item == nil {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(remarks), id: \.text) { one in
                    Button { one.words.map(outside.showInText) } label: {
                        Text(one.text).font(.system(size: 13 * Around.scale)).lineSpacing(3).foregroundStyle(Color(nsColor: WriterColor.ember)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }.buttonStyle(SteadyButton()).disabled(one.words == nil).help(one.words == nil ? "" : "Show it in the text")
                }
                if model.needsFolder { WordButton("Allow access to the pictures…", isStrong: true) { model.allowPictures() } }
            }
        }
    }

    private var title: String {
        switch model.stage {
        case .sending: ""
        default: model.mode == .nameless ? "Choose a name first" : model.published == nil ? "Publish" : "Publish the revision"
        }
    }

    @ViewBuilder private var foot: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(Color(nsColor: WriterColor.line)).frame(height: 1).padding(.bottom, 6)
            if case .sending(let words) = model.stage {
                Text(words).font(.system(size: 14 * Around.scale, weight: .semibold)).foregroundStyle(Color(nsColor: WriterColor.ink)).frame(height: 40).accessibilityIdentifier("publish-on-its-way")
            } else if model.mode != .sent {
                let isReady = model.mode == .nameless || model.canPublish
                Button { model.mode == .nameless ? outside.showNames() : model.publish() } label: {
                    Text(model.problem != nil && model.canPublish ? "Try again" : title).font(.system(size: 14 * Around.scale, weight: .semibold)).foregroundStyle(Color(nsColor: isReady ? WriterColor.paper : WriterColor.quiet))
                        .frame(width: 224, height: 40).background(Color(nsColor: isReady ? WriterColor.ink : WriterColor.line), in: .rect(cornerRadius: 9)).contentShape(.rect)
                }
                .buttonStyle(SteadyButton()).disabled(!isReady).keyboardShortcut(.return, modifiers: .command).accessibilityIdentifier("publish-button")
            }
            if let problem = model.problem {
                Text(problem).font(.system(size: 13 * Around.scale)).foregroundStyle(Color(nsColor: WriterColor.ember)).lineSpacing(3).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("problem")
            } else if model.mode != .sent {
                Text("You can revise it at any time. Copies that others have made stay as they are.").font(.system(size: 13 * Around.scale)).foregroundStyle(.quiet).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            if model.published != nil, model.mode == .revision { WordButton("Publish as a new article instead") { model.isNewOne() } }
            if model.asNew, model.note.article(of: model.author?.hex ?? "") != nil { WordButton("It is a revision after all") { model.isRevisionAfterAll() } }
        }
    }
}

/// The plain style fades whatever is switched off, also the words that say why.
struct SteadyButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? 0.75 : 1) }
}

/// What the rail needs from around it.
@MainActor
final class PublishOutside: ObservableObject {
    @Published var changes: String?
    @Published var isDraft = false
    var toggleDraft: () -> Void = {}, showNames: () -> Void = {}, showInText: (String) -> Void = { _ in }
}

/// What the relays said, one after the other.
struct ArrivalView: View {
    @ObservedObject var center: NostrCenter
    let item: OutboxItem
    var verb = "Published"
    var onCopy: ((Bool) -> Void)?

    var body: some View {
        // Asked for as it is now, not as it was when the page opened.
        let item = center.item(item.id) ?? item, said = PublishWords.arrival(item, verb: verb)
        VStack(alignment: .leading, spacing: 6) {
            Text(said.title).font(.system(size: 15 * Around.scale, weight: .semibold)).foregroundStyle(Color(nsColor: said.isWell ? WriterColor.ink : WriterColor.ember)).accessibilityIdentifier("publish-arrival")
            if !said.text.isEmpty { Text(said.text).font(.system(size: 13 * Around.scale)).foregroundStyle(.quiet).lineSpacing(3) }
            HStack(spacing: 14) {
                if said.isOut, let onCopy { LinkButton(act: onCopy) }
                if let relay = said.relay { WordButton("Log in as \(center.active?.label ?? "")".trimmingCharacters(in: .whitespaces) + (center.active?.label.isEmpty == false ? "" : " yourself"), isStrong: true) { Task { try? await center.allowLogin(relay: relay, retrying: item.id) } } }
                if !said.isOut, item.isSettled { WordButton("Try again", isStrong: true) { center.tryNow(item.id) } }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .onChange(of: said.title) { _, new in
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: new, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }
}

struct LinkButton: View {
    let act: (Bool) -> Void
    @State private var isCopied = false
    init(act: @escaping (Bool) -> Void) { self.act = act }
    var body: some View {
        WordButton(isCopied ? "Copied" : "Copy link", isStrong: true) {
            act(NSEvent.modifierFlags.contains(.option))
            isCopied = true
            Task { try? await Task.sleep(for: .seconds(1.6)); isCopied = false }
        }.help("With ⌥ as a nostr: link")
    }
}

/// A line to write on, as quiet as what stands around it.
private struct RailField: View {
    let prompt: String
    @Binding var text: String
    let onDone: () -> Void, onLeave: () -> Void
    @SwiftUI.FocusState private var hasKeys: Bool
    init(_ prompt: String, text: Binding<String>, onDone: @escaping () -> Void, onLeave: @escaping () -> Void) { self.prompt = prompt; _text = text; self.onDone = onDone; self.onLeave = onLeave }
    var body: some View {
        TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 13 * Around.scale)).focused($hasKeys).padding(.horizontal, 10).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 13).strokeBorder(Color(nsColor: WriterColor.line)))
            .onSubmit { onDone(); DispatchQueue.main.async { hasKeys = true } }.onExitCommand(perform: onLeave).onAppear { hasKeys = true }
    }
}

private struct Chip: View {
    let topic: String
    let onRemove: (() -> Void)?
    @State private var isNear = false
    var body: some View {
        HStack(spacing: 5) {
            Text(topic).lineLimit(1)
            if let onRemove, isNear { Button(action: onRemove) { Image(systemName: "xmark").font(.system(size: 9 * Around.scale, weight: .semibold)).contentShape(.rect) }.buttonStyle(.plain).foregroundStyle(.quiet).accessibilityLabel("Remove \(topic)") }
        }
        .font(.system(size: 13 * Around.scale)).foregroundStyle(Color(nsColor: WriterColor.ink)).padding(.horizontal, 10).frame(height: 26)
        .background(Color(nsColor: WriterColor.mark), in: .capsule)
        .onHover { isNear = $0 }
        .accessibilityElement(children: .ignore).accessibilityLabel(topic).accessibilityActions { if let onRemove { Button("Remove", action: onRemove) } }
        .help(onRemove == nil ? "It stands in the text as #\(topic)" : "")
    }
}

private struct PicturePlace: View {
    @ObservedObject var model: PublishModel
    @State private var isOver = false
    @State private var isNear = false

    var body: some View {
        Group {
            if let image = model.coverImage {
                Image(nsImage: image).resizable().scaledToFill().frame(width: 224, height: 126).clipShape(.rect(cornerRadius: 8))
                    .overlay(alignment: .topTrailing) {
                        if isNear { Button { model.removeCover() } label: { Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(Color(nsColor: WriterColor.paper), Color(nsColor: WriterColor.ink)).font(.system(size: 16 * Around.scale)).padding(6) }.buttonStyle(.plain).accessibilityLabel("Remove the picture") }
                    }
                    .onHover { isNear = $0 }.accessibilityLabel("Picture of the article")
            } else {
                Button(action: choose) {
                    Text("Choose one, or drop it here").font(.system(size: 14 * Around.scale)).foregroundStyle(Color(nsColor: isOver ? WriterColor.ink : WriterColor.quiet)).frame(width: 224, height: isOver ? 60 : 22, alignment: .leading).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityIdentifier("publish-picture")
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL, UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else { return false }
            model.setCover(.file(url)); return true
        } isTargeted: { isOver = $0 }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .gif, .webP, .heic]; panel.prompt = "Choose"
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { if $0 == .OK, let url = panel.url { model.setCover(.file(url)) } }
    }
}

/// "@tomas, who is it?" asked here and never while writing.
private struct PersonLine: View {
    @ObservedObject var model: PublishModel
    let mention: PublicText.Mention
    @Binding var isOpen: Bool
    @State private var typed = ""
    @State private var found: PublicText.Person?
    @State private var isLooking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { isOpen.toggle(); if isOpen { model.lookUpPeople() } } label: {
                (Text("@\(mention.name)").foregroundStyle(Color(nsColor: WriterColor.ink)) + Text(mention.person.map { ", \($0.name.flatMap { $0 == mention.name ? nil : $0 } ?? String($0.key.prefix(8)))" } ?? ", who is it?").foregroundStyle(Color(nsColor: WriterColor.quiet)))
                    .font(.system(size: 14 * Around.scale)).contentShape(.rect)
            }.buttonStyle(.plain)
            if isOpen {
                RailField("name, npub or address", text: $typed, onDone: take, onLeave: { isOpen = false })
                if let known = PublishModel.known(mention.name), mention.person == nil, typed.isEmpty { row(known.name ?? mention.name, "as before") { settle(known) } }
                ForEach(People.matches(typed.isEmpty ? mention.name : typed, in: model.people), id: \.key) { person in
                    row(person.name ?? String(person.key.npub.prefix(12)), person.address ?? "") { settle(.init(key: person.key.hex, relay: person.relay, name: person.name)) }
                }
                if isLooking { Text("Looking…").font(.system(size: 12.5 * Around.scale)).foregroundStyle(.quiet) }
                if mention.person != nil { WordButton("Nobody, leave the letters") { model.disconnect(mention.name); isOpen = false } }
            }
        }
    }

    private func row(_ name: String, _ aside: String, act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 6) { Text(name).foregroundStyle(Color(nsColor: WriterColor.ink)); Text(aside).foregroundStyle(.quiet) }.font(.system(size: 13 * Around.scale)).lineLimit(1).frame(height: 20).contentShape(.rect)
        }.buttonStyle(.plain)
    }
    private func settle(_ person: PublicText.Person) { model.connect(mention.name, to: person); isOpen = false; typed = "" }
    private func take() {
        if let first = People.matches(typed, in: model.people).first, !typed.contains("@") || People.person(from: typed) == nil && first.address == typed { settle(.init(key: first.key.hex, relay: first.relay, name: first.name)); return }
        isLooking = true
        Task {
            let person = await model.find(typed)
            isLooking = false
            if let person { settle(person) } else { model.problem = "Nobody was found at “\(typed)”." }
        }
    }
}

/// Lays its parts in rows, as wide as there is room.
private struct Flow: Layout {
    var spacing: CGFloat = 6
    private func places(_ width: CGFloat, _ views: Subviews) -> (places: [CGPoint], size: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, most: CGFloat = 0, places: [CGPoint] = []
        for view in views {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            places.append(CGPoint(x: x, y: y)); x += size.width + spacing; row = max(row, size.height); most = max(most, x - spacing)
        }
        return (places, CGSize(width: most, height: y + row))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { places(proposal.width ?? 224, subviews).size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = min(224, bounds.width)
        for (view, place) in zip(subviews, places(max(width, proposal.width ?? width), subviews).places) {
            let size = view.sizeThatFits(.unspecified)
            view.place(at: CGPoint(x: bounds.minX + place.x, y: bounds.minY + place.y), proposal: ProposedViewSize(width: min(size.width, 224), height: size.height))
        }
    }
}

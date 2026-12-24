import AppKit
import SwiftUI
import WriterFoundation

@MainActor
private final class HelpModel: ObservableObject {
    @Published var page = HelpPage.all[0]
    @Published var asked = "" {
        didSet { if !found.contains(page), let first = found.first { page = first } }
    }
    var found: [HelpPage] { HelpPage.all.filter { $0.matches(asked) } }
}

/// The pages stand in the margin, the one that is read lies beside them.
private struct HelpView: View {
    @ObservedObject var model: HelpModel

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                TextField("Search Help", text: $model.asked).textFieldStyle(.plain).font(.system(size: 15)).foregroundStyle(Color(nsColor: WriterColor.ink))
                    .padding(.bottom, 7).overlay(alignment: .bottom) { Rectangle().fill(Color(nsColor: WriterColor.line)).frame(height: 1) }
                    .accessibilityIdentifier("help-search").padding(.bottom, 16)
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(model.found) { page in ChosenWord(title: page.title, isChosen: page == model.page) { model.page = page } }
                        if model.found.isEmpty { Text("No page has these words.").font(.system(size: 14)).foregroundStyle(.quiet) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 24)
                }
                .scrollIndicators(.never)
            }
            .frame(width: 190).padding(.top, 56).padding(.leading, 32)
            .accessibilityElement(children: .contain).accessibilityLabel("Pages")
            ScrollView { words(of: model.page).padding(.init(top: 52, leading: 64, bottom: 64, trailing: 64)) }
                .frame(width: 640).id(model.page)
                .accessibilityElement(children: .contain).accessibilityLabel(model.page.title)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: WriterColor.paper))
        .ignoresSafeArea()
    }

    private func words(of page: HelpPage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(page.title).font(Font(WriterFace.reader(32, weight: 480))).padding(.bottom, 10).accessibilityAddTraits(.isHeader)
            ForEach(page.paragraphs, id: \.self) { paragraph in Text(Self.set(paragraph)).lineSpacing(6) }
        }
        .foregroundStyle(Color(nsColor: WriterColor.ink)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Markdown as the readers' face shows it.
    private static func set(_ paragraph: String) -> AttributedString {
        var words = (try? AttributedString(markdown: paragraph, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(paragraph)
        for run in words.runs {
            let how = run.inlinePresentationIntent ?? []
            let font = how.contains(.code) ? WriterFace.recursive.font(.init(size: 15, isCode: true))
                : WriterFace.reader(18, weight: how.contains(.stronglyEmphasized) ? 600 : 400, isItalic: how.contains(.emphasized))
            words[run.range].font = Font(font)
            words[run.range].inlinePresentationIntent = nil
        }
        return words
    }
}

@MainActor
final class HelpWindowController: NSWindowController {
    private let model = HelpModel()

    init() {
        let size = NSSize(width: 862, height: 620)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Nostr Writer Help"
        window.titleVisibility = .hidden; window.titlebarAppearsTransparent = true
        window.backgroundColor = WriterColor.paper
        window.isRestorable = false
        let host = NSHostingController(rootView: HelpView(model: model))
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(size)
        window.contentMinSize = NSSize(width: size.width, height: 400)
        super.init(window: window)
        window.center()
    }
    required init?(coder: NSCoder) { nil }

    func show(_ page: HelpPage?) {
        if let page { model.asked = ""; model.page = page }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

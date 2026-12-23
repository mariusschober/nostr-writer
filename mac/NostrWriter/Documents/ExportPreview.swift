import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import WriterExport
import WriterFoundation
import WriterStorage

/// Shows the pages of one frozen version of the text. Exporting and printing
/// use the same bytes that are on screen.
@MainActor
final class ExportPreviewModel: ObservableObject {
    @Published var options = ExportJob.Options() {
        didSet { if options != oldValue, hasLoaded { save(); scheduleRender() } }
    }
    @Published private(set) var pages: PDFDocument?
    @Published private(set) var warnings: [String] = []
    @Published private(set) var isRendering = false
    @Published private(set) var isStale = false
    @Published private(set) var canAllowImages = false
    @Published var problem: String?
    private(set) var job: ExportJob?
    private(set) var pdf: Data?

    private weak var document: WriterDocument?
    private var rendering: Task<Void, Never>?
    private var hasLoaded = false

    init(document: WriterDocument) { self.document = document }

    var suggestedTitle: String { document?.articleTitle ?? "" }
    var revision: UInt64? { job?.source.revision.rawValue }
    var fileName: String { document?.exportName ?? "Untitled" }

    /// Loads this document's own settings once, then typesets.
    func start() {
        guard let document, let library = document.recoveryLibrary, let id = document.sessionSnapshot?.documentID else { return render() }
        rendering = Task { [weak self] in
            await document.awaitRecoveryAttachment()
            let saved = try? await library.exportOptions(id)
            guard let self, !Task.isCancelled else { return }
            if let saved { self.options = saved }
            self.hasLoaded = true
            self.render()
        }
    }

    func sourceChanged(to snapshot: SourceSnapshot?) {
        guard let job, let snapshot, !snapshot.hasIdenticalBytes(to: job.source) else { return }
        isStale = true
        scheduleRender()
    }

    private func scheduleRender() {
        rendering?.cancel()
        isRendering = true
        rendering = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.render()
        }
    }

    func render() {
        guard let document, let source = document.sessionSnapshot else { return }
        rendering?.cancel()
        isRendering = true
        let options = options, assets = document.assets
        rendering = Task { [weak self] in
            let found = await assets.exportImages(for: source)
            let work = Task.detached(priority: .userInitiated) {
                let job = ExportJob(source: source, options: options, images: found.images)
                return (job, try PDFExport.render(job))
            }
            do {
                let (job, result) = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                guard let self, !Task.isCancelled else { return }
                self.job = job; self.pdf = result.data
                self.pages = PDFDocument(data: result.data)
                self.warnings = result.warnings
                self.canAllowImages = found.needsFolder
                self.isStale = document.sessionSnapshot?.hasIdenticalBytes(to: source) == false
                self.isRendering = false
            } catch is CancellationError {
                // Whoever cancelled has either started again or closed the preview.
            } catch {
                guard let self else { return }
                self.isRendering = false
                self.problem = "The pages could not be made. Your text is unchanged."
            }
        }
    }

    func cancel() {
        rendering?.cancel()
        isRendering = false
    }

    func allowImages() {
        guard let document, let source = document.sessionSnapshot else { return }
        Task {
            if (try? await document.assets.allowImages(for: source)) != nil { render() }
        }
    }

    private func save() {
        guard let library = document?.recoveryLibrary, let id = document?.sessionSnapshot?.documentID else { return }
        let options = options
        Task { try? await library.recordExportOptions(options, for: id) }
    }

    /// Waits until the pages on screen belong to the current text.
    func settled() async -> Bool {
        while isRendering || rendering != nil && job == nil {
            let current = rendering
            await current?.value
            if current == rendering, !isRendering { break }
        }
        return job != nil && pdf != nil && !isStale
    }

    func wordFile() async throws -> Data {
        guard let job else { throw CocoaError(.fileWriteUnknown) }
        return try await Task.detached(priority: .userInitiated) { try WordExport.data(for: job) }.value
    }
}

struct ExportPreviewView: View {
    @ObservedObject var model: ExportPreviewModel
    var onClose: () -> Void
    var onExport: (ExportFormat) -> Void
    var onPrint: () -> Void
    @State private var showsOptions = false
    @State private var showsWarnings = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { onClose() } label: { Label("Back to Writing", systemImage: "chevron.left") }
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("preview-close")
                Spacer(minLength: 0)
                Picker("Style", selection: $model.options.template) {
                    Text("Editorial").tag(ExportJob.Template.editorial)
                    Text("Manuscript").tag(ExportJob.Template.manuscript)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().accessibilityIdentifier("preview-template")
                Picker("Paper", selection: $model.options.paper) {
                    Text("A4").tag(ExportJob.Paper.a4)
                    Text("US Letter").tag(ExportJob.Paper.letter)
                }
                .labelsHidden().fixedSize().accessibilityIdentifier("preview-paper")
                Button { showsOptions.toggle() } label: { Label("Title and Header", systemImage: "textformat.size.larger") }
                    .labelStyle(.iconOnly).help("Title and header")
                    .popover(isPresented: $showsOptions, arrowEdge: .bottom) { options }
                Spacer(minLength: 0)
                Button(action: onPrint) { Label("Print", systemImage: "printer") }.labelStyle(.iconOnly).help("Print")
                    .disabled(!isReady)
                Menu("Export") {
                    ForEach(ExportFormat.allCases) { format in Button(format.menuTitle) { onExport(format) } }
                }
                .fixedSize().disabled(!isReady).accessibilityIdentifier("preview-export")
            }
            .controlSize(.large).padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            HStack(spacing: 0) {
                if let pages = model.pages, pages.pageCount > 1 {
                    PageList(document: pages).frame(width: 128)
                    Divider()
                }
                PagesView(document: model.pages).accessibilityIdentifier("preview-pages")
            }
            .overlay { if model.pages == nil, model.isRendering { ProgressView("Setting the pages…") } }
            Divider()
            HStack(spacing: 12) {
                Text(status).foregroundStyle(.quiet).accessibilityIdentifier("preview-status")
                if model.isRendering {
                    ProgressView().controlSize(.small)
                    Button("Stop") { model.cancel() }.buttonStyle(.link)
                } else if model.isStale {
                    Button("Refresh") { model.render() }.buttonStyle(.link)
                }
                Spacer()
                if !model.warnings.isEmpty {
                    Button { showsWarnings.toggle() } label: {
                        Label(model.warnings.count == 1 ? "1 note about this export" : "\(model.warnings.count) notes about this export", systemImage: "info.circle")
                    }
                    .buttonStyle(.link)
                    .popover(isPresented: $showsWarnings, arrowEdge: .top) { warnings }
                }
            }
            .font(.callout).padding(.horizontal, 16).padding(.vertical, 8)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("Export", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK") {}
        } message: { Text(model.problem ?? "") }
    }

    private var isReady: Bool { model.pages != nil && !model.isRendering && !model.isStale }

    private var status: String {
        guard let pages = model.pages else { return model.isRendering ? "Setting the pages…" : "No pages yet" }
        let count = pages.pageCount == 1 ? "1 page" : "\(pages.pageCount) pages"
        let version = model.revision.map { " · version \($0) of your text" } ?? ""
        return count + version + (model.isStale ? " · your text has changed since" : "")
    }

    private var options: some View {
        Form {
            Toggle("Print a title above the text", isOn: Binding(get: { model.options.showsTitle }, set: { shows in
                if shows, model.options.title.isEmpty { model.options.title = model.suggestedTitle }
                model.options.showsTitle = shows
            }))
            TextField("Title", text: $model.options.title, prompt: Text(model.suggestedTitle))
            TextField("Author", text: $model.options.author, prompt: Text("Optional"))
            Toggle("Repeat the title on later pages", isOn: $model.options.showsRunningHeader)
            Text("A heading in your text stays where it is. Turn the title off if it says the same.")
                .font(.callout).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
        }
        .padding(18).frame(width: 340)
        .leavesWordsToTheAuthor()
    }

    private var warnings: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.warnings, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            if model.canAllowImages { Button("Allow Access to Images…") { showsWarnings = false; model.allowImages() } }
        }
        .padding(18).frame(width: 320, alignment: .leading)
    }
}

/// The large pages. A new rendering keeps the reader's place.
private struct PagesView: NSViewRepresentable {
    let document: PDFDocument?

    func makeNSView(context: Context) -> PDFView {
        let view = PreviewPages()
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .underPageBackgroundColor
        view.setAccessibilityLabel("Page preview")
        PagesView.current = view
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        guard view.document !== document else { return }
        let index = view.currentPage.flatMap { view.document?.index(for: $0) }
        view.document = document
        view.needsLayout = true
        if let index, let document, let page = document.page(at: min(index, document.pageCount - 1)) { view.go(to: page) }
        PagesView.current = view
    }
    /// The thumbnails beside the pages follow and steer this view.
    static weak var current: PDFView?
}

/// Opens at the top of the first page, at a size like paper in the hand, and
/// fits the pages to the window until the reader zooms.
private final class PreviewPages: PDFView {
    private var fittedScale: CGFloat?
    private var hasShownTop = false

    override func layout() {
        super.layout()
        guard document != nil, bounds.width > 100, scaleFactorForSizeToFit > 0 else { return }
        let fitting = min(scaleFactorForSizeToFit, 1.35)
        // A scale other than the last fitted one is the reader's own choice.
        if fittedScale.map({ abs($0 - scaleFactor) < 0.001 }) ?? true, fittedScale != fitting {
            scaleFactor = fitting
            fittedScale = scaleFactor
        }
        guard !hasShownTop, let first = document?.page(at: 0) else { return }
        hasShownTop = true
        // After this pass, when the pages have their final places.
        DispatchQueue.main.async { [weak self] in
            self?.go(to: PDFDestination(page: first, at: NSPoint(x: 0, y: first.bounds(for: .cropBox).maxY)))
        }
    }
}

private struct PageList: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFThumbnailView {
        let view = PDFThumbnailView()
        view.thumbnailSize = NSSize(width: 84, height: 112); view.maximumNumberOfColumns = 1
        view.backgroundColor = .windowBackgroundColor
        view.setAccessibilityLabel("Page thumbnails")
        return view
    }
    func updateNSView(_ view: PDFThumbnailView, context: Context) {
        DispatchQueue.main.async { if view.pdfView !== PagesView.current { view.pdfView = PagesView.current } }
    }
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case pdf, word
    var id: String { rawValue }
    var menuTitle: String { self == .pdf ? "PDF…" : "Word Document…" }
    var type: UTType { self == .pdf ? .pdf : UTType(filenameExtension: "docx") ?? .data }
}

/// Puts the preview over the writing area and handles what it can do.
@MainActor
final class ExportPreviewController {
    let model: ExportPreviewModel
    private let hosting: NSHostingView<ExportPreviewView>
    private weak var window: NSWindow?

    init(document: WriterDocument, window: NSWindow, onClose: @escaping () -> Void) {
        let model = ExportPreviewModel(document: document)
        self.model = model
        self.window = window
        hosting = NSHostingView(rootView: ExportPreviewView(model: model, onClose: onClose, onExport: { _ in }, onPrint: {}))
        hosting.rootView = ExportPreviewView(model: model, onClose: onClose,
            onExport: { [weak self] in self?.export($0) }, onPrint: { [weak self] in self?.printPages() })
        hosting.setAccessibilityLabel("Preview and export")
    }

    func show(in root: NSView) {
        hosting.translatesAutoresizingMaskIntoConstraints = false
        // The window's own minimum decides the size, never the preview.
        hosting.sizingOptions = []
        root.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: root.leadingAnchor), hosting.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor), hosting.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        window?.makeFirstResponder(hosting)
        model.start()
    }

    func remove() {
        model.cancel()
        hosting.removeFromSuperview()
    }

    func export(_ format: ExportFormat) {
        Task {
            guard let window, await model.settled(), let pdf = model.pdf else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [format.type]
            panel.nameFieldStringValue = "\(model.fileName).\(format == .pdf ? "pdf" : "docx")"
            if format == .word { panel.message = "Word and Pages may break the pages in other places than this preview." }
            guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return }
            do {
                // The preview can't change under an open sheet, so both files hold the version on screen.
                let data = format == .pdf ? pdf : try await model.wordFile()
                try await ExportedFile.write(data, to: url)
            } catch is CancellationError {
            } catch { model.problem = "The file could not be saved: \(error.localizedDescription) Your text is unchanged. You can try again." }
        }
    }

    func printPages() {
        Task {
            guard let window, await model.settled(), let pages = model.pages else { return }
            let info = NSPrintInfo.shared.copy() as! NSPrintInfo
            info.paperSize = pages.page(at: 0)?.bounds(for: .mediaBox).size ?? model.options.paper.size
            info.topMargin = 0; info.bottomMargin = 0; info.leftMargin = 0; info.rightMargin = 0
            guard let operation = pages.printOperation(for: info, scalingMode: .pageScaleNone, autoRotate: true) else { return }
            operation.jobTitle = model.fileName
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        }
    }
}

enum ExportedFile {
    /// Writes beside the destination first, so a failure leaves nothing half done.
    static func write(_ data: Data, to url: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            var failure: NSError?, result: Result<Void, Error> = .success(())
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &failure) { target in
                result = Result { try data.write(to: target, options: .atomic) }
            }
            if let failure { throw failure }
            try result.get()
        }.value
    }
}

extension WriterDocument {
    /// A file name without anything a file system could trip over.
    var exportName: String {
        let title = fileURL?.deletingPathExtension().lastPathComponent ?? articleTitle
        let clean = String(title.map { "/:\\\n".contains($0) ? "-" : $0 }.prefix(80)).trimmingCharacters(in: .whitespaces)
        return clean.isEmpty || clean.hasPrefix(".") ? "Untitled" : clean
    }
}

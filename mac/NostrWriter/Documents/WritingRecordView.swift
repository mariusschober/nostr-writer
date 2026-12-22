import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WriterFoundation

extension WriterDocument {
    @objc func exportWritingRecord(_ sender: Any?) {
        guard let window = windowControllers.first?.window, window.attachedSheet == nil else { return }
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: WritingRecordSheet(
            load: { [weak self] in try await self?.writingRecord() },
            onExport: { [weak self] record in self?.save(record, over: window) },
            onClose: { [weak window] in if let window, let sheet = window.attachedSheet { window.endSheet(sheet) } })))
        window.beginSheet(sheet)
    }

    private func save(_ record: WritingRecord, over window: NSWindow) {
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        let name = record.title.map { "/:\\".contains($0) ? "-" : String($0) }.joined().prefix(80)
        panel.nameFieldStringValue = "\(name) writing record.html"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try record.html().write(to: url, options: .atomic) } catch { self?.presentError(error) }
        }
    }
}

/// Shows exactly what the exported file will say before anything is written.
struct WritingRecordSheet: View {
    let load: () async throws -> WritingRecord?
    var onExport: (WritingRecord) -> Void
    var onClose: () -> Void

    private enum Phase { case loading, none, ready(WritingRecord), failed }
    @State private var phase = Phase.loading

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Writing record").font(.system(.title, design: .serif, weight: .semibold))
            switch phase {
            case .loading: ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
            case .none:
                Text("Nothing was recorded for this text yet. Turn on writing history in Settings, and the record builds up as you write.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case .failed:
                Text("The writing history can't be read right now. Your text is not affected.").foregroundStyle(.secondary)
            case .ready(let record): WritingRecordSummary(record: record)
            }
            HStack {
                Spacer()
                Button(isReady ? "Cancel" : "Done", action: onClose).keyboardShortcut(.cancelAction)
                if case .ready(let record) = phase {
                    Button("Export…") { onExport(record) }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24).frame(width: 500)
        .task {
            do { phase = if let record = try await load() { .ready(record) } else { .none } } catch { phase = .failed }
        }
    }

    private var isReady: Bool { if case .ready = phase { true } else { false } }
}

struct WritingRecordSummary: View {
    let record: WritingRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(record.summary).fixedSize(horizontal: false, vertical: true)
            GeometryReader { space in
                HStack(spacing: 0) {
                    ForEach(parts, id: \.self) { source in color(source).frame(width: space.size.width * record.share(source)) }
                }
            }
            .frame(height: 12).clipShape(.capsule).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(parts, id: \.self) { source in
                    HStack(spacing: 8) {
                        Circle().fill(color(source)).frame(width: 9, height: 9)
                        Text("\((record.composition[source] ?? 0).formatted()) characters \(source.label)")
                    }.font(.callout).accessibilityElement(children: .combine)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(record.notes, id: \.self) { Text($0) }
                Text("The file lists your sessions with their times. It doesn't contain your text or anything you deleted, and it doesn't prove that a human wrote it.")
            }
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var parts: [WritingRecord.Source] { WritingRecord.Source.allCases.filter { (record.composition[$0] ?? 0) > 0 } }

    private func color(_ source: WritingRecord.Source) -> Color {
        switch source {
        case .typed: Color(red: 0.18, green: 0.44, blue: 0.38)
        case .dictated: Color(red: 0.42, green: 0.66, blue: 0.58)
        case .pasted: Color(red: 0.77, green: 0.38, blue: 0.18)
        case .systemAssistance: Color(red: 0.85, green: 0.64, blue: 0.25)
        case .commands: Color(red: 0.55, green: 0.52, blue: 0.47)
        case .loaded: Color(red: 0.48, green: 0.42, blue: 0.69)
        case .unknown: Color(red: 0.71, green: 0.69, blue: 0.65)
        case .beforeRecording: Color(red: 0.83, green: 0.81, blue: 0.76)
        }
    }
}

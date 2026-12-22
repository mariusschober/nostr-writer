import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WriterFoundation
import WriterNostr

extension WriterDocument {
    @objc func exportWritingRecord(_ sender: Any?) {
        guard let window = windowControllers.first?.window, window.attachedSheet == nil else { return }
        let sheet = NSWindow(contentViewController: NSHostingController(rootView: WritingRecordSheet(
            load: { [weak self] in try await self?.writingRecord() },
            signer: nostr?.active.flatMap { $0.canSign ? $0 : nil },
            onExport: { [weak self] record, signer in self?.save(record, as: signer, over: window) },
            onClose: { [weak window] in if let window, let sheet = window.attachedSheet { window.endSheet(sheet) } })))
        window.beginSheet(sheet)
    }

    private func save(_ record: WritingRecord, as signer: NostrIdentity?, over window: NSWindow) {
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        let name = record.title.map { "/:\\".contains($0) ? "-" : String($0) }.joined().prefix(80)
        panel.nameFieldStringValue = "\(name) writing record.html"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    var file = try record.html()
                    if let signer, let nostr = self?.nostr { file = try await SignedRecord.html(record, as: signer, vault: nostr.services().vault) }
                    try await ExportedFile.write(file, to: url)
                } catch { self?.presentError(error) }
            }
        }
    }
}

extension ArchiveOpening {
    /// Says whether a record is signed and whether it belongs to the text in front.
    static func checkRecord() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]; panel.title = "Check Writing Record"
        let source = (NSDocumentController.shared.currentDocument as? WriterDocument)?.sessionSnapshot
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let values = try url.resourceValues(forKeys: [.fileSizeKey])
                guard (values.fileSize ?? 0) <= 16 << 20 else { throw ContractError.unsupported("This file is not a writing record.") }
                let (record, verdict) = try SignedRecord.check(Data(contentsOf: url))
                let alert = NSAlert()
                alert.messageText = switch verdict {
                case .signed: "The signature is valid"
                case .unsigned: "This record isn't signed"
                case .invalid: "The signature doesn't fit this record"
                }
                var lines = [record.summary]
                switch verdict {
                case .signed(let npub): lines.append("Signed by \(npub). Compare it with the author's public key. The signature shows who stands behind the record, not that a human wrote the text.")
                case .unsigned: lines.append("Anyone could have made or changed this file.")
                case .invalid: lines.append("The record was changed after signing, or the signature comes from somewhere else. Don't rely on it."); alert.alertStyle = .warning
                }
                if let source { lines.append(record.describes(source) ? "It belongs to exactly the text in the front window." : "It doesn't belong to the text in the front window as it stands now.") }
                alert.informativeText = lines.joined(separator: "\n\n")
                alert.runModal()
            } catch { NSApp.presentError(error) }
        }
    }
}

/// Shows exactly what the exported file will say before anything is written.
struct WritingRecordSheet: View {
    let load: () async throws -> WritingRecord?
    /// The identity that may sign the record, if there is one.
    let signer: NostrIdentity?
    var onExport: (WritingRecord, NostrIdentity?) -> Void
    var onClose: () -> Void

    private enum Phase { case loading, none, ready(WritingRecord), failed }
    @State private var phase = Phase.loading
    @State private var signs = false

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
            case .ready(let record):
                WritingRecordSummary(record: record)
                if let signer {
                    Toggle(isOn: $signs) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) { Text("Sign it as"); IdentityLabel(identity: signer) }
                            Text("Shows that you stand behind this record. Nothing is published.").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityIdentifier("record-sign")
                }
            }
            HStack {
                Spacer()
                Button(isReady ? "Cancel" : "Done", action: onClose).keyboardShortcut(.cancelAction)
                if case .ready(let record) = phase {
                    Button("Export…") { onExport(record, signs ? signer : nil) }.keyboardShortcut(.defaultAction)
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

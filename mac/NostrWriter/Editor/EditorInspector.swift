import SwiftUI
import WriterFoundation

/// Observable projection of the document's local-observation state for the
/// passage inspector. It shows what the app actually observed — origins, gaps,
/// and annotations — never a human score.
@MainActor
final class EditorInspectorModel: ObservableObject {
    struct AnnotationRow: Identifiable {
        let id: UUID
        let title: String
        let detail: String
        let isStale: Bool
    }

    @Published var recording = "Recording off"
    @Published var recordingDetail = "No detailed history is being stored."
    @Published var summary = ""
    @Published var gaps = ""
    @Published var notice = ""
    @Published var dictation = "Off"
    @Published var annotations: [AnnotationRow] = []
    @Published var selectedText = ""
    @Published var annotationKind: AnnotationKind = .quotation
    @Published var annotationDescription = ""
    @Published var annotationURL = ""
    @Published var canAnnotate = false
    @Published var isPaused = false
    @Published var canPause = false

    var onMarkSource: ((AnnotationKind, String, String?) -> Void)?
    var onDeleteHistory: (() -> Void)?
    var onTogglePause: (() -> Void)?
    var onRemoveAnnotation: ((UUID) -> Void)?
    var onToggleDictation: (() -> Void)?
    var onExportRecord: (() -> Void)?
}

/// The passage inspector: recording state, source annotations bound to exact
/// ranges and honest capture gaps.
struct EditorInspectorView: View {
    @ObservedObject var model: EditorInspectorModel

    var body: some View {
        Form {
            Section("Writing History") {
                Text(model.recording).font(.headline)
                Text(model.recordingDetail).font(.caption).foregroundStyle(.quiet)
                if !model.summary.isEmpty {
                    Text(model.summary).font(.caption).foregroundStyle(.quiet)
                }
                if !model.gaps.isEmpty {
                    Text(model.gaps).font(.caption).foregroundStyle(.quiet)
                }
                HStack {
                    Button(model.isPaused ? "Resume" : "Pause") { model.onTogglePause?() }.disabled(!model.canPause)
                    Spacer()
                    Button("Delete…", role: .destructive) { model.onDeleteHistory?() }
                }
            }

            Section("Dictation") {
                Text(model.dictation).font(.caption).foregroundStyle(.quiet)
                Button("Dictate On This Mac") { model.onToggleDictation?() }
            }

            Section("Selected Passage") {
                Text(model.selectedText.isEmpty ? "Select words that are not your own to say where they come from." : model.selectedText)
                    .font(.caption)
                    .foregroundStyle(model.selectedText.isEmpty ? Color.quiet : .primary)
                    .lineLimit(6)
                Picker("Category", selection: $model.annotationKind) {
                    Text("Quotation").tag(AnnotationKind.quotation)
                    Text("Citation").tag(AnnotationKind.citation)
                    Text("Assisted").tag(AnnotationKind.assisted)
                    Text("Imported").tag(AnnotationKind.imported)
                }
                .pickerStyle(.menu)
                TextField("Source", text: $model.annotationDescription)
                TextField("Link (optional)", text: $model.annotationURL)
                Button("Mark as From Elsewhere") {
                    let url = model.annotationURL.trimmingCharacters(in: .whitespaces)
                    model.onMarkSource?(model.annotationKind, model.annotationDescription,
                                        url.isEmpty ? nil : url)
                }
                .disabled(!model.canAnnotate || model.annotationDescription.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            Section("Marked Passages") {
                if model.annotations.isEmpty {
                    Text("Nothing marked yet.").font(.caption).foregroundStyle(.quiet)
                } else {
                    ForEach(model.annotations) { row in
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title).font(.caption).bold()
                                Text(row.detail).font(.caption).foregroundStyle(.quiet)
                                if row.isStale {
                                    Text("Needs review: the marked wording changed.")
                                        .font(.caption).foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            Button {
                                model.onRemoveAnnotation?(row.id)
                            } label: {
                                Image(systemName: "xmark.circle")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }

            Section("Writing Record") {
                Text("Shows how this text came about: what was typed, pasted, dictated and revised, and when.")
                    .font(.caption).foregroundStyle(.quiet)
                Button("Writing Record…") { model.onExportRecord?() }
            }

            if !model.notice.isEmpty { Text(model.notice).font(.callout).foregroundStyle(.quiet) }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden)
        .leavesWordsToTheAuthor()
    }
}

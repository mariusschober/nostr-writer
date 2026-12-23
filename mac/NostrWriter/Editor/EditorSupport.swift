import AppKit
import WriterFoundation

/// Inserts visible Markdown syntax for a selection through the mutation
/// gateway, so the change is recorded with a formatting cause rather than
/// direct physical typing. Only the inserted syntax characters are added; the
/// rest of the source stays exact.
@MainActor
enum EditorCommands {
    enum Formatting: String, CaseIterable {
        case bold, italic, inlineCode, heading, blockquote, bulletList, link

        var title: String {
            switch self {
            case .bold: "Bold"
            case .italic: "Italic"
            case .inlineCode: "Inline Code"
            case .heading: "Heading"
            case .blockquote: "Block Quote"
            case .bulletList: "Bulleted List"
            case .link: "Link"
            }
        }
    }

    /// Wraps or prefixes the current selection with visible Markdown syntax.
    static func apply(_ formatting: Formatting, to editor: MarkdownTextView, gateway: EditorMutationGateway) {
        let selection = editor.selectedRange()
        let text = editor.string as NSString
        let selected = selection.length > 0 ? text.substring(with: selection) : ""
        let insertion: String
        switch formatting {
        case .bold: insertion = "**\(selected.isEmpty ? "bold text" : selected)**"
        case .italic: insertion = "_\(selected.isEmpty ? "italic text" : selected)_"
        case .inlineCode: insertion = "`\(selected.isEmpty ? "code" : selected)`"
        case .heading: insertion = "## \(selected.isEmpty ? "Heading" : selected)"
        case .blockquote: insertion = "> \(selected.isEmpty ? "Quote" : selected)"
        case .bulletList: insertion = "- \(selected.isEmpty ? "Item" : selected)"
        case .link: insertion = "[\(selected.isEmpty ? "link text" : selected)](https://)"
        }
        let range = selection.length > 0 ? selection : NSRange(location: selection.location, length: 0)
        gateway.performProgrammatic(origin: .formatting) {
            editor.insertText(insertion, replacementRange: range)
        }
    }
}

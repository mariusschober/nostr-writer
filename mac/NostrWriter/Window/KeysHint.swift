import AppKit
import SwiftUI

/// The keys that fit where the hands are, while ⌘ is held for a second.
struct KeysCard: View {
    let keys: [(String, String)]

    var body: some View {
        let half = (keys.count + 1) / 2
        HStack(alignment: .top, spacing: 40) { column(keys.prefix(half)); column(keys.dropFirst(half)) }
            .padding(.horizontal, 26).padding(.vertical, 20)
            .background(Color(nsColor: WriterColor.raise), in: .rect(cornerRadius: 12))
            .shadow(color: Color(nsColor: WriterColor.shade).opacity(0.08), radius: 3, y: 2)
            .shadow(color: Color(nsColor: WriterColor.shade).opacity(0.16), radius: 16, y: 10)
            .padding(36)
            .accessibilityHidden(true)
    }

    private func column(_ keys: ArraySlice<(String, String)>) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
            ForEach(Array(keys), id: \.0) { key, words in
                GridRow {
                    Text(key).fontWeight(.semibold).foregroundStyle(Color(nsColor: WriterColor.ink))
                    Text(words).foregroundStyle(.quiet)
                }
            }
        }
        .font(.system(size: 13 * Around.scale)).fixedSize()
    }

    static let places = [("⌘1 ⌘2 ⌘3", "Write, Revise, Publish"), ("⌘O", "Open anything, do anything")]
    static let words = [("⌘B ⌘I", "Bold, italic, and off again"), ("⌘K", "Link"), ("⌘/", "Hide from readers"), ("⇧⌘↩", "Select the sentence, then more"), ("⌥⌘B", "Quotation on and off"),
                        ("⌃⌘→ ⌃⌘←", "Move the sentence on or back"), ("⌃⌘1 ⌃⌘2 ⌃⌘3", "Heading, ⌃⌘0 for none")]
    static let list = [("⇥ ⇧⇥", "List item in and out"), ("⌃⌘↓ ⌃⌘↑", "Move the item"), ("⌥⌘B", "Quotation on and off"), ("⌘B ⌘I", "Bold, italic, and off again"), ("⌘K", "Link")]
    static let sentence = [("⌃⌘→ ⌃⌘←", "Move it on or back"), ("⌃⌘↓ ⌃⌘↑", "Move the paragraph"), ("⇧⌘↩", "Select it, then more"), ("⌘D", "Light on the sentence"),
                           ("⌥⌘T", "Writing line stays in place"), ("⌃⌘S", "Your texts, in the margin"), ("⌘,", "How the page looks"), ("⌘+ ⌘− ⌘0", "Larger, smaller, as set")]
}

/// Notices that ⌘ alone is held. It watches only while its window is in front.
@MainActor
final class HeldKey {
    var onHold: (() -> Void)?, onRelease: (() -> Void)?
    private var monitor: Any?
    private var waiting: Task<Void, Never>?
    private var isShown = false

    func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.saw(event.type == .flagsChanged && event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command) }
            return event
        }
    }

    func rest() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        saw(false)
    }

    private func saw(_ isHeld: Bool) {
        waiting?.cancel(); waiting = nil
        if isShown { isShown = false; onRelease?() }
        guard isHeld else { return }
        waiting = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(1))) != nil, let self else { return }
            isShown = true
            onHold?()
        }
    }
}

import AppKit
import SwiftUI
import WriterFoundation
import WriterNostr

struct OutboxView: View {
    @ObservedObject var center: NostrCenter
    @State private var selection: UUID?

    var body: some View {
        Group {
            if center.publications.isEmpty {
                ContentUnavailableView("Nothing published yet", systemImage: "paperplane", description: Text("Articles and notes appear here on their way to relays."))
            } else {
                List(center.publications, selection: $selection) { item in
                    DisclosureGroup(isExpanded: Binding(get: { selection == item.id }, set: { selection = $0 ? item.id : nil })) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(item.deliveries, id: \.relay) { DeliveryRow(center: center, item: item, delivery: $0) }
                            actions(item).padding(.vertical, 8)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            DeliverySymbol(item: item)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title.isEmpty ? "Untitled" : item.title).lineLimit(1)
                                Text(caption(item)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .tag(item.id)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if center.unreadableCount > 0 {
                Text("\(center.unreadableCount) saved \(center.unreadableCount == 1 ? "item" : "items") can't be read by this version. Nothing was deleted.")
                    .font(.caption).foregroundStyle(.secondary).padding(10)
            }
        }
        .frame(minWidth: 440, minHeight: 300)
        .task { _ = try? await center.services() }
    }

    private func caption(_ item: OutboxItem) -> String {
        let kind = item.purpose == .note ? "Note" : "Article"
        return "\(kind) · \(item.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(DeliveryText.detail(item))"
    }

    @ViewBuilder
    private func actions(_ item: OutboxItem) -> some View {
        HStack {
            if item.accepted > 0, let links = item.links { Button("Copy Link") { Pasteboard.copy("nostr:" + (links.latest ?? links.exact)) } }
            if item.isSettled, item.accepted < item.deliveries.count { Button("Try Again") { center.retry(item.id) } }
            if !item.isSettled { Button("Stop Trying") { center.cancel(item.id) } }
            Spacer()
            if item.isSettled {
                Button("Remove from List") { center.forget(item.id) }.help("What relays accepted stays public.")
            }
        }
        .controlSize(.small)
    }
}

@MainActor
final class OutboxWindowController: NSWindowController {
    init(center: NostrCenter) {
        let window = NSWindow(contentViewController: NSHostingController(rootView: OutboxView(center: center)))
        window.title = "Outbox"
        window.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        window.setContentSize(NSSize(width: 520, height: 420))
        window.setFrameAutosaveName("Outbox")
        super.init(window: window)
    }
    required init?(coder: NSCoder) { nil }
}

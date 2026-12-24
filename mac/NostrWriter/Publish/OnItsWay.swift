import SwiftUI
import WriterNostr

/// What hasn't reached every relay it was meant for, and what to do about it.
struct OnItsWay: View {
    @ObservedObject var center: NostrCenter
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("What is still on its way").font(.system(size: 15 * Around.scale, weight: .semibold)).foregroundStyle(Color(nsColor: WriterColor.ink)).accessibilityAddTraits(.isHeader)
            if center.onTheirWay.isEmpty { quiet("Nothing. Everything you published has arrived.") }
            ViewThatFits(in: .vertical) {
                list
                ScrollView(.vertical, showsIndicators: false) { list }
            }.frame(maxHeight: 420)
            if center.unreadableCount > 0 { quiet("\(center.unreadableCount) saved \(center.unreadableCount == 1 ? "item" : "items") can’t be read by this version. Nothing was deleted.") }
            HStack { Spacer(); Button("Done", action: onClose).keyboardShortcut(.cancelAction) }
        }
        .padding(28).frame(width: 520, alignment: .leading)
        .background(Color(nsColor: WriterColor.raise), in: .rect(cornerRadius: 16))
        .shadow(color: Color(nsColor: WriterColor.shade).opacity(0.20), radius: 30, y: 26)
        .task { _ = try? await center.services() }
        .accessibilityElement(children: .contain).accessibilityIdentifier("on-its-way")
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(center.onTheirWay) { item in
                let said = PublishWords.arrival(item, verb: Self.verb(item))
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.name(item)).font(.system(size: 14 * Around.scale, weight: .semibold)).foregroundStyle(Color(nsColor: WriterColor.ink)).lineLimit(1)
                    quiet([said.title + ".", said.text].filter { !$0.isEmpty }.joined(separator: " "))
                    HStack(spacing: 14) {
                        if let relay = said.relay { WordButton("Log in there", isStrong: true) { Task { try? await center.allowLogin(relay: relay, retrying: item.id) } } }
                        WordButton("Try now", isStrong: said.relay == nil) { center.tryNow(item.id) }
                        WordButton("Leave it") { center.cancel(item.id) }
                    }.padding(.top, 2)
                }.accessibilityElement(children: .contain)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func quiet(_ words: String) -> some View { Text(words).font(.system(size: 13 * Around.scale)).foregroundStyle(.quiet).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }

    static func name(_ item: OutboxItem) -> String {
        switch item.purpose {
        case .deletion: "Taking down “\(item.title)”"
        case .note, .comment: "“\((item.title.isEmpty ? String((item.event?.content ?? "A sentence").prefix(60)) : item.title))”"
        default: item.title.isEmpty ? "Untitled" : item.title
        }
    }
    static func verb(_ item: OutboxItem) -> String { switch item.purpose { case .note: "Said"; case .comment: "Answered"; case .deletion: "Asked"; default: "Published" } }

    /// One line at the lower edge, once something has waited for an hour.
    static func late(_ items: [OutboxItem], now: Date = Date()) -> String {
        let late = items.filter { now.timeIntervalSince($0.createdAt) > 3_600 && !$0.isCancelled && $0.deliveries.contains { $0.status == .waiting || $0.status == .unreachable } }
        guard let first = late.first else { return "" }
        if late.count > 1 { return "\(late.count) things are still on their way" }
        let relays = first.deliveries.filter { $0.status == .waiting || $0.status == .unreachable }.map(\.relay)
        return "\(name(first)) is still on its way to \(PublishWords.names(relays))"
    }
}

import AppKit
import SwiftUI
import WriterFoundation

/// How the page looks and behaves, beside the sentence it changes.
struct PageSettings: View {
    @ObservedObject private var preferences = WritePreferences.shared
    var onMore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            choice("Paper", [PaperChoice.day, .lamp, .night, .mac], { $0.name }, \.paper)
            choice("Face", WriterFace.allCases, { $0.name }, \.face)
            slider("Size", "\(Int(preferences.shownSize))", Binding(get: { preferences.shownSize }, set: { preferences.size = $0.rounded() }), WritePreferences.sizes)
            slider("Line", "\(preferences.measure) characters", Binding(get: { Double(preferences.measure) }, set: { preferences.measure = Int($0.rounded()) }),
                   Double(WritePreferences.measures.lowerBound)...Double(WritePreferences.measures.upperBound))
            choice("Fresh ink", [true, false], { $0 ? "On" : "Off" }, \.hasFreshInk)
            choice("Light", PageLight.Mode.allCases, { $0.name }, \.light)
            choice("Writing line stays in place", [true, false], { $0 ? "On" : "Off" }, \.keepsWritingLine)
            choice("Quotes", [true, false], { $0 ? "By language" : "As typed" }, \.setsQuotes)
            Button("Folder, versions, keys and relays", action: onMore).buttonStyle(.plain).font(.system(size: 13 * Around.scale)).foregroundStyle(Color(nsColor: WriterColor.ink))
                .underline(color: Color(nsColor: WriterColor.line)).padding(.top, 4).accessibilityIdentifier("settings-more")
        }
        .frame(width: 224, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityLabel("How the page looks")
    }

    private func choice<Value: Hashable>(_ label: String, _ values: [Value], _ name: @escaping (Value) -> String, _ path: ReferenceWritableKeyPath<WritePreferences, Value>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 12.5 * Around.scale)).foregroundStyle(.quiet).frame(height: 18)
            FlowRow(spacing: 13, lines: 2) {
                ForEach(values, id: \.self) { value in
                    ChosenWord(title: name(value), isChosen: preferences[keyPath: path] == value) { preferences[keyPath: path] = value }
                        .accessibilityLabel("\(label): \(name(value))")
                }
            }
        }
    }

    private func slider(_ label: String, _ value: String, _ place: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(label).foregroundStyle(.quiet); Spacer(); Text(value).fontWeight(.semibold).foregroundStyle(Color(nsColor: WriterColor.ink)).monospacedDigit() }
                .font(.system(size: 12.5 * Around.scale)).frame(height: 18).accessibilityHidden(true)
            PaperSlider(value: place, range: range).accessibilityElement().accessibilityLabel(label).accessibilityValue(value)
                .accessibilityAdjustableAction { direction in
                    place.wrappedValue = min(range.upperBound, max(range.lowerBound, place.wrappedValue + (direction == .increment ? 1 : -1)))
                }
        }
    }
}

/// A word one can choose. The chosen one is strong and underlined in the colour of the caret.
struct ChosenWord: View {
    let title: String, isChosen: Bool
    var size: CGFloat = 14
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: size * Around.scale, weight: isChosen ? .semibold : .regular))
                .foregroundStyle(Color(nsColor: isChosen ? WriterColor.ink : WriterColor.quiet)).frame(height: 24)
                .overlay(alignment: .bottom) { Rectangle().fill(isChosen ? Color(nsColor: WriterColor.caret) : .clear).frame(height: 1.5).offset(y: 1.5) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

private struct PaperSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        GeometryReader { room in
            let width = room.size.width, part = (value - range.lowerBound) / (range.upperBound - range.lowerBound), ink = Color(nsColor: WriterColor.ink)
            ZStack(alignment: .leading) {
                Capsule().fill(Color(nsColor: WriterColor.line)).frame(height: 2)
                Capsule().fill(ink).frame(width: width * part, height: 2)
                Circle().fill(Color(nsColor: WriterColor.raise)).overlay { Circle().strokeBorder(ink, lineWidth: 1.5) }.frame(width: 14, height: 14).offset(x: width * part - 7)
            }
            .frame(height: 18).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { value = range.lowerBound + min(1, max(0, $0.location.x / width)) * (range.upperBound - range.lowerBound) })
        }
        .frame(height: 18)
        .focusable().onMoveCommand { direction in
            switch direction {
            case .left, .down: value = max(range.lowerBound, value - 1)
            case .right, .up: value = min(range.upperBound, value + 1)
            default: break
            }
        }
    }
}

/// Words in a row that go on below when there is no more room.
struct FlowRow: Layout {
    var spacing: CGFloat, lines: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let places = arrange(subviews, proposal.width ?? .infinity)
        return CGSize(width: places.map { $0.maxX }.max() ?? 0, height: places.map { $0.maxY }.max() ?? 0)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, arrange(subviews, bounds.width)) { view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: .unspecified) }
    }
    private func arrange(_ subviews: Subviews, _ width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += height + lines; height = 0 }
            defer { x += size.width + spacing; height = max(height, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

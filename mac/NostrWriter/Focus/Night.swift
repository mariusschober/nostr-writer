import AppKit
import SwiftUI

/// The night around the keyhole. It is the same in every paper.
enum Night {
    static let violet = colour(0x8B5CF6), coral = colour(0xFF7A59), amber = colour(0xFFC46B)
    static let cream = colour(0xF7F0E3), cream2 = colour(0xCFC6DA), quiet = colour(0xB7ACC8), ink = colour(0x1B1433), ember = colour(0xFFB27A)
    static let sky = [colour(0x35295B), colour(0x1B1433), colour(0x0F0A1F)], stops: [Double] = [0, 0.52, 1]

    private static func colour(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    /// Where a gradient of 168 degrees begins and ends in a room of this size.
    static func ends(in size: CGSize) -> (start: CGPoint, end: CGPoint) {
        guard size.width > 0, size.height > 0 else { return (.zero, CGPoint(x: 0, y: 1)) }
        let angle = 168 * Double.pi / 180, x = sin(angle), y = -cos(angle), half = (abs(size.width * x) + abs(size.height * y)) / 2
        return (CGPoint(x: 0.5 - half * x / size.width, y: 0.5 - half * y / size.height), CGPoint(x: 0.5 + half * x / size.width, y: 0.5 + half * y / size.height))
    }
}

/// The keyhole of the icon, in units of 62 × 100 with its round part around (31, 31).
enum Keyhole {
    static let middle = CGPoint(x: 31, y: 31)

    /// `unit` points for each unit, with the middle of the round part at `place`.
    static func body(at place: CGPoint, unit: CGFloat) -> CGPath { path(radius: 31, shoulder: (46, 58), foot: (54, 100), at: place, unit: unit) }
    static func hole(at place: CGPoint, unit: CGFloat) -> CGPath { path(radius: 28.8, shoulder: (44.2, 57), foot: (51.6, 97.8), at: place, unit: unit) }

    private static func path(radius: CGFloat, shoulder: (CGFloat, CGFloat), foot: (CGFloat, CGFloat), at place: CGPoint, unit: CGFloat) -> CGPath {
        let path = CGMutablePath()
        // Down the right side, along the foot, up the left side and round.
        let angle = atan2(shoulder.1 - middle.y, shoulder.0 - middle.x), end = CGPoint(x: middle.x + radius * cos(angle), y: middle.y + radius * sin(angle))
        path.move(to: end)
        path.addLine(to: CGPoint(x: foot.0, y: foot.1))
        path.addLine(to: CGPoint(x: 62 - foot.0, y: foot.1))
        path.addLine(to: CGPoint(x: 62 - end.x, y: end.y))
        path.addArc(center: middle, radius: radius, startAngle: .pi - angle, endAngle: angle + 2 * .pi, clockwise: false)
        path.closeSubpath()
        var move = CGAffineTransform(translationX: place.x, y: place.y).scaledBy(x: unit, y: unit).translatedBy(x: -middle.x, y: -middle.y)
        return path.copy(using: &move) ?? path
    }
}

/// What lies on the other displays during a locked session.
struct OtherDisplay: View {
    var body: some View {
        GeometryReader { room in
            let ends = Night.ends(in: room.size)
            ZStack {
                LinearGradient(stops: zip(Night.sky, Night.stops).map { .init(color: Color(nsColor: $0), location: $1) }, startPoint: UnitPoint(x: ends.start.x, y: ends.start.y), endPoint: UnitPoint(x: ends.end.x, y: ends.end.y))
                VStack(spacing: 26) {
                    Path(Keyhole.body(at: CGPoint(x: 31, y: 31), unit: 1)).fill(LinearGradient(colors: [Night.amber, Night.coral, Night.violet].map { Color(nsColor: $0) }, startPoint: .top, endPoint: .bottom))
                        .frame(width: 62, height: 100).accessibilityHidden(true)
                    Text("Your page is on the other display.").font(.system(size: 15)).foregroundStyle(Color(nsColor: Night.cream2))
                }
            }
        }
        .ignoresSafeArea()
    }
}

import SwiftUI
import UIKit

/// A title's name under its poster, in glass: a "D" lying on its back, its flat side along the poster's bottom edge and
/// its belly hanging below. The glass starts a little way up behind the poster, so the poster's rounded corners stand in
/// it and the two are one piece.
struct PosterNameplate: View {
    let name: String

    typealias Layout = PosterNameplateLayout

    var body: some View {
        let lines = Layout.lines(name)
        VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                Text(line)
                    .frame(maxWidth: Layout.lineWidths[index])
                    .frame(height: Layout.lineHeight)
            }
        }
        .font(Font(Layout.font))
        .foregroundStyle(.white)
        .lineLimit(1)
        .padding(.top, lines.count == 1 ? Layout.oneLineTop : Layout.twoLinesTop)
        .frame(width: Layout.width, height: Layout.depth, alignment: .top)
        .padding(.top, Layout.tuck)
        .glassEffect(.clear, in: PosterNameplateShape(shoulder: Layout.tuck + Layout.shoulder))
    }
}

/// A "D" turned a quarter clockwise: flat along the top, its sides straight down for `shoulder`, then one round belly.
nonisolated struct PosterNameplateShape: Shape {
    let shoulder: CGFloat

    /// How round the belly is: 0.552 is half an ellipse, and a little more is the fuller bowl of a letter.
    private static let fullness: CGFloat = 0.6

    func path(in rect: CGRect) -> Path {
        let turn = rect.minY + min(shoulder, rect.height)
        let reach = CGSize(width: rect.width / 2 * Self.fullness, height: (rect.maxY - turn) * Self.fullness)
        var path = Path()
        path.move(to: rect.origin)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: turn))
        path.addCurve(
            to: CGPoint(x: rect.midX, y: rect.maxY),
            control1: CGPoint(x: rect.maxX, y: turn + reach.height),
            control2: CGPoint(x: rect.midX + reach.width, y: rect.maxY)
        )
        path.addCurve(
            to: CGPoint(x: rect.minX, y: turn),
            control1: CGPoint(x: rect.midX - reach.width, y: rect.maxY),
            control2: CGPoint(x: rect.minX, y: turn + reach.height)
        )
        path.closeSubpath()
        return path
    }
}

/// The nameplate's numbers, and how a name breaks into its lines.
nonisolated enum PosterNameplateLayout {
    /// As wide as the poster it hangs from.
    static let width = PosterSlot.carousel.size.width
    /// How far it hangs below the poster, and how far up behind the poster it starts.
    static let depth: CGFloat = 46
    static let tuck: CGFloat = 12
    /// Its sides go on straight down for this much below the poster.
    static let shoulder: CGFloat = 4

    static let lineHeight: CGFloat = 13
    static let oneLineTop: CGFloat = 12
    static let twoLinesTop: CGFloat = 7
    /// The belly closes as it goes down, so the second line has less room than the first.
    static let lineWidths: [CGFloat] = [84, 68]

    // Read-only once made.
    nonisolated(unsafe) static let font = UIFont.systemFont(ofSize: 11, weight: .bold)

    /// The name in one or two lines: as many words as fit on the first, and the rest on the second, which ends in "…"
    /// when they don't.
    static func lines(_ name: String) -> [String] {
        func fits(_ text: String) -> Bool {
            (text as NSString).size(withAttributes: [.font: font]).width <= lineWidths[0]
        }
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        var count = min(words.count, 1)
        while count < words.count, fits(words[0 ... count].joined(separator: " ")) { count += 1 }
        return [words.prefix(count), words.dropFirst(count)].map { $0.joined(separator: " ") }.filter { !$0.isEmpty }
    }
}

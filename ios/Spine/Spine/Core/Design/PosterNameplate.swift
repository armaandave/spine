import SwiftUI
import UIKit

/// A poster standing in the glass that holds its name.
struct NamedPoster<Poster: View>: View {
    let name: String
    /// A second, quieter thing to say, such as how much of a season you've watched.
    var note: String?
    @ViewBuilder let poster: Poster

    var body: some View {
        VStack(spacing: -PosterNameplateLayout.tuck) {
            poster
                // The glass starts behind it, and shows through a poster that hasn't loaded.
                .background(
                    SpinePalette.pageBackground,
                    in: RoundedRectangle(cornerRadius: PosterSlot.carousel.cornerRadius, style: .continuous).inset(by: 1)
                )
                .zIndex(1)
            PosterNameplate(name: name, note: note)
        }
    }
}

/// A title's name under its poster, in glass: a "D" lying on its back, its flat side along the poster's bottom edge and
/// its belly hanging below. The glass starts a little way up behind the poster, so the poster's rounded corners stand in
/// it and the two are one piece.
private struct PosterNameplate: View {
    let name: String
    let note: String?

    typealias Layout = PosterNameplateLayout

    var body: some View {
        let fitted = Layout.fit(name, note: note)
        let rooms = Layout.rooms(lines: fitted.lines.count)
        VStack(spacing: 0) {
            ForEach(Array(zip(fitted.lines, rooms).enumerated()), id: \.offset) { _, line in
                let (text, room) = line
                Text(text.words)
                    .font(.system(size: Layout.fontSize * fitted.scale, weight: text.isNote ? .semibold : .bold))
                    .foregroundStyle(.white.opacity(text.isNote ? 0.62 : 1))
                    .lineLimit(1)
                    .frame(maxWidth: room)
                    .frame(height: Layout.lineHeight)
            }
        }
        .frame(width: Layout.width, height: Layout.nameHeight)
        .padding(.top, Layout.tuck)
        .padding(.bottom, Layout.depth - Layout.nameHeight)
        .glassEffect(.clear, in: PosterNameplateShape(shoulder: Layout.tuck + Layout.shoulder))
        // The page is always dark; light glass would wash out the white text.
        .environment(\.colorScheme, .dark)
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

/// The nameplate's numbers, and how a name is set in it.
nonisolated enum PosterNameplateLayout {
    /// As wide as the poster it hangs from.
    static let width = PosterSlot.carousel.size.width
    /// How far it hangs below the poster, and how far up behind the poster it starts.
    static let depth: CGFloat = 52
    static let tuck: CGFloat = 12
    /// Its sides go on straight down for this much below the poster.
    static let shoulder: CGFloat = 4
    /// The name is in the middle of this much of it, a little above the belly's end.
    static let nameHeight: CGFloat = 43

    static let fontSize: CGFloat = 11
    static let lineHeight: CGFloat = 12.5
    private static let scales: [CGFloat] = [1, 0.95, 0.9]

    /// How wide each line can be when there are that many. The belly closes as it goes down.
    static func rooms(lines: Int) -> [CGFloat] {
        switch lines {
        case ...1: [86]
        case 2: [88, 78]
        default: [90, 84, 70]
        }
    }

    struct Line: Equatable {
        var words: String
        var isNote = false
    }

    /// The name whole, and the note under it on lines of its own, as big as they fit, in as few lines as they can be.
    /// What's too long even for three small lines ends in "…".
    static func fit(_ name: String, note: String? = nil) -> (lines: [Line], scale: CGFloat) {
        let parts = [Part(name, isNote: false), note.map { Part($0, isNote: true) }].compactMap(\.self)

        /// As many words on each line as fit, and the rest on the last. The name leaves a line for the note.
        func broken(_ rooms: [CGFloat]) -> (lines: [Line], fits: Bool) {
            var lines: [Line] = []
            var fits = true
            for (index, part) in parts.enumerated() {
                let last = rooms.count - (parts.count - index)
                var next = 0
                while next < part.words.count {
                    let room = rooms[lines.count]
                    let first = next
                    var width = part.widths[first]
                    next += 1
                    while next < part.words.count, lines.count == last || width + part.space + part.widths[next] <= room {
                        width += part.space + part.widths[next]
                        next += 1
                    }
                    lines.append(Line(words: part.words[first ..< next].joined(separator: " "), isNote: part.isNote))
                    fits = fits && width <= room
                }
            }
            return (lines, fits)
        }

        for scale in scales {
            for count in parts.count ... 3 {
                let set = broken(rooms(lines: count).map { ($0 - 1) / scale })
                // In fewer lines than it was measured for, it has less room than it was measured for.
                if set.fits, set.lines.count == count { return (set.lines, scale) }
            }
        }
        let smallest = scales[scales.count - 1]
        return (broken(rooms(lines: 3).map { ($0 - 1) / smallest }).lines, smallest)
    }

    /// The name's or the note's words, each measured once at full size.
    private struct Part {
        let words: [String]
        let widths: [CGFloat]
        let space: CGFloat
        let isNote: Bool

        init(_ text: String, isNote: Bool) {
            let font = UIFont.systemFont(ofSize: fontSize, weight: isNote ? .semibold : .bold)
            func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
            // "9 of 10 · E4 not watched" never starts a line with its dot.
            words = text.replacingOccurrences(of: " ·", with: "\u{A0}·").split(separator: " ").map(String.init)
            widths = words.map(width)
            space = width(" ")
            self.isNote = isNote
        }
    }
}

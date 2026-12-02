import CoreGraphics
import Foundation
import SketchedSpine
import SwiftUI

/// One hairline: a single cubic from `start` to `end`, in one of the four looks the lines cycle through.
nonisolated struct HomeLine: Equatable {
    var start: CGPoint
    var control1: CGPoint
    var control2: CGPoint
    var end: CGPoint
    var width: CGFloat
    var opacity: Double

    var path: Path {
        Path { path in
            path.move(to: start)
            path.addCurve(to: end, control1: control1, control2: control2)
        }
    }
}

/// The four looks (width, opacity) every line cycles through, so no two neighbors match.
nonisolated enum HomeLineStyle {
    static let looks: [(width: CGFloat, opacity: Double)] = [(0.6, 0.60), (0.8, 0.70), (0.5, 0.50), (0.7, 0.60)]

    static func look(_ index: Int) -> (width: CGFloat, opacity: Double) {
        looks[((index % looks.count) + looks.count) % looks.count]
    }
}

/// The hairlines from the cord to one post's rail (or Up next's plate): two or three cubics, each leaving the cord and
/// landing on the rail's left edge, drawn from the post's id and title. A pure port of the design's `branch()`; nothing
/// else branches.
nonisolated enum FeedBranch {
    /// Where the lines start (just right of the cord) and end (just left of the poster), in the page's x.
    static let startX: CGFloat = HomeSectionSpec.cordX + 2
    static let endX: CGFloat = HomeSectionSpec.contentLeft - 1

    /// The lines for post `id` titled `title` whose poster is `posterHeight` tall and centered `centerY` down the row.
    static func lines(
        id: Int, title: String, centerY: CGFloat, posterHeight: CGFloat,
        startX x0: CGFloat = startX, endX x1: CGFloat = endX
    ) -> [HomeLine] {
        var random = FiberRandom(seed: FiberRandom.hash("\(id)|\(title)"))
        let count = random.next() < 0.5 ? 2 : 3
        var starts: [Double] = []
        var ends: [Double] = []
        let yc = Double(centerY)
        let bh = Double(posterHeight)
        for i in 0 ..< count {
            let spread = Double(i) - Double(count - 1) / 2
            starts.append(yc + spread * (3 + random.next() * 3) + (random.next() - 0.5) * 2)
            ends.append(yc + spread * (bh * 0.07 + random.next() * bh * 0.05) + (random.next() - 0.5) * 3)
        }
        starts.sort()
        ends.sort()
        // At most one crossing: with a 60 % chance, one neighboring pair of ends trades places.
        if random.next() < 0.6 {
            let pair = Int((random.next() * Double(count - 1)).rounded(.down))
            ends.swapAt(pair, pair + 1)
        }
        return starts.indices.map { index in
            let length = Double(x1 - x0)
            let along = 0.42 + random.next() * 0.16
            let bowStart = (random.next() - 0.5) * 5
            let bowEnd = (random.next() - 0.5) * 5
            let look = HomeLineStyle.look(index)
            return HomeLine(
                start: point(Double(x0), starts[index]),
                control1: point(Double(x0) + length * along, starts[index] + bowStart),
                control2: point(Double(x1) - length * along, ends[index] + bowEnd),
                end: point(Double(x1), ends[index]),
                width: look.width,
                opacity: look.opacity
            )
        }
    }

    /// JavaScript's `Math.round(v * 10) / 10`, the design's one-decimal coordinates.
    private static func point(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: round1(x), y: round1(y))
    }

    private static func round1(_ value: Double) -> CGFloat {
        CGFloat(((value * 10) + 0.5).rounded(.down) / 10)
    }
}

/// The lines that grow out of the mark's three prongs: three from each wing to the posters of one side of the closed
/// row, and the cord from the tail.
nonisolated enum HomeLineGeometry {
    /// The wing's lines leave at these angles (radians, y down), the left one fanning in from the left and the right
    /// one mirrored, each a cubic with control lengths 0.42 of the straight distance and a vertical landing.
    static let leftAngles: [Double] = [2.35, 2.23, 2.11]
    static let rightAngles: [Double] = [0.80, 0.92, 1.04]
    static let controlShare: CGFloat = 0.42

    /// How far inside the mark a strand starts, so it comes out from under the prong with no visible start.
    static let insideMark: CGFloat = 2.5

    /// A cubic leaving `from` at `angle` and arriving at `to` heading straight down. It starts `insideMark` inside the
    /// mark, behind the prong. `taut` (0 to 1) takes the bow out of it: at 1 it is a straight line.
    static func wingLine(
        from: CGPoint, angle: Double, to: CGPoint, index: Int, taut: CGFloat = 0, inside insideMark: CGFloat = HomeLineGeometry.insideMark
    ) -> HomeLine {
        let length = hypot(to.x - from.x, to.y - from.y) * controlShare
        let look = HomeLineStyle.look(index)
        let direction = CGPoint(x: CGFloat(cos(angle)), y: CGFloat(sin(angle)))
        let start = CGPoint(x: from.x - direction.x * insideMark, y: from.y - direction.y * insideMark)
        let bowed1 = CGPoint(x: from.x + direction.x * length, y: from.y + direction.y * length)
        let bowed2 = CGPoint(x: to.x, y: to.y - length)
        let straight1 = CGPoint(x: start.x + (to.x - start.x) / 3, y: start.y + (to.y - start.y) / 3)
        let straight2 = CGPoint(x: start.x + (to.x - start.x) * 2 / 3, y: start.y + (to.y - start.y) * 2 / 3)
        func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * taut, y: a.y + (b.y - a.y) * taut)
        }
        return HomeLine(
            start: start,
            control1: mix(bowed1, straight1),
            control2: mix(bowed2, straight2),
            end: to,
            width: look.width,
            opacity: look.opacity
        )
    }

    /// The lines from a wing to the tops of the posters whose landing points are `landings`.
    static func wingLines(from wing: CGPoint, toLandings landings: [CGPoint], left: Bool, taut: CGFloat = 0) -> [HomeLine] {
        landings.prefix(3).enumerated().map { index, landing in
            wingLine(from: wing, angle: (left ? leftAngles : rightAngles)[index], to: landing, index: index, taut: taut)
        }
    }
}

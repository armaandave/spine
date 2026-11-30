import CoreGraphics
import Foundation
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

/// The design's seeded random numbers (`round-3/FIBER.js` `rng`, a mulberry32 started from `seed * 2654435761`), so a
/// post draws the same lines on every launch and every phone.
nonisolated struct FiberRandom {
    private var state: UInt32

    init(seed: UInt32) {
        // JavaScript multiplies in doubles, then keeps the low 32 bits of the integer that results.
        let product = Double(seed) * 2_654_435_761.0
        state = UInt32(truncatingIfNeeded: UInt64(product))
    }

    mutating func next() -> Double {
        state = state &+ 0x6D2B_79F5
        var t = state
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return Double(t ^ (t >> 14)) / 4_294_967_296.0
    }

    /// The design's string hash: h = 7, then h = h * 31 + each UTF-16 unit, kept to 32 bits.
    static func hash(_ text: String) -> UInt32 {
        text.utf16.reduce(into: UInt32(7)) { $0 = $0 &* 31 &+ UInt32($1) }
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

    /// The cord's four lanes' offsets from its middle, in points.
    static let lanes: [CGFloat] = [-2.4, -0.8, 0.8, 2.4]
    /// The S-bend's control reaches, as shares of its height: longer at the top, so it keeps to the middle while it passes
    /// In progress's heading and its small caps (even "Find something" on a 375 pt phone, with 6 pt to spare), shorter at
    /// the bottom. Its turns are about 28 pt round at the top and 13 pt at the bottom at 430 pt.
    static let bendTopReach: CGFloat = 0.66
    static let bendBottomReach: CGFloat = 0.44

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

    /// One lane of the cord as a path: out of the tail (from `insideMark` inside it) in one gentle S into the page's middle
    /// lane, straight down between the two groups of posters to `bendStart`, one long soft S-bend to the left edge
    /// (vertical at both ends), then straight down to `endY`.
    static func cordPath(lane index: Int, tail: CGPoint, centerX: CGFloat, bendStart: CGFloat, bendEnd: CGFloat, endY: CGFloat)
        -> Path {
        let lane = lanes[index]
        let x = centerX + lane
        let edge = HomeSectionSpec.cordX + lane
        let start = CGPoint(x: tail.x, y: tail.y - insideMark)
        let settled = tail.y + settleLength
        // The reaches are shares of the bend's height, so the S keeps its shape at any height; with these two it only
        // ever runs down, never back up.
        let height = max(bendEnd - bendStart, 0)
        let topReach = height * bendTopReach
        let bottomReach = height * bendBottomReach
        return Path { path in
            path.move(to: start)
            path.addCurve(
                to: CGPoint(x: x, y: settled),
                control1: CGPoint(x: start.x, y: start.y + (settled - start.y) * 0.5),
                control2: CGPoint(x: x, y: settled - (settled - start.y) * 0.5)
            )
            path.addLine(to: CGPoint(x: x, y: bendStart))
            path.addCurve(
                to: CGPoint(x: edge, y: bendEnd),
                control1: CGPoint(x: x, y: bendStart + topReach),
                control2: CGPoint(x: edge, y: bendEnd - bottomReach)
            )
            path.addLine(to: CGPoint(x: edge, y: endY))
        }
    }

    /// The cord's upper stretch alone, for a tile that is opening: out of the tail in one gentle S into the page's middle
    /// lane (shorter if `endY` is nearer than the S would reach), then straight down to `endY`.
    static func cordUpperPath(lane index: Int, tail: CGPoint, centerX: CGFloat, endY: CGFloat, inside: CGFloat) -> Path {
        let x = centerX + lanes[index]
        let start = CGPoint(x: tail.x, y: tail.y - inside)
        let settled = max(min(tail.y + settleLength, endY), start.y + 1)
        return Path { path in
            path.move(to: start)
            path.addCurve(
                to: CGPoint(x: x, y: settled),
                control1: CGPoint(x: start.x, y: start.y + (settled - start.y) * 0.5),
                control2: CGPoint(x: x, y: settled - (settled - start.y) * 0.5)
            )
            if endY > settled { path.addLine(to: CGPoint(x: x, y: endY)) }
        }
    }

    /// The cord's lower stretch alone: from the middle lane at `bendStart`, one long soft S-bend to the left edge, then
    /// straight down to `endY` (the same bend as `cordPath`'s).
    static func cordLowerPath(
        lane index: Int, centerX: CGFloat, bendStart: CGFloat, bendEnd: CGFloat, endY: CGFloat
    ) -> Path {
        let lane = lanes[index]
        let x = centerX + lane
        let edge = HomeSectionSpec.cordX + lane
        let height = max(bendEnd - bendStart, 0)
        return Path { path in
            path.move(to: CGPoint(x: x, y: bendStart))
            path.addCurve(
                to: CGPoint(x: edge, y: bendEnd),
                control1: CGPoint(x: x, y: bendStart + height * bendTopReach),
                control2: CGPoint(x: edge, y: bendEnd - height * bendBottomReach)
            )
            path.addLine(to: CGPoint(x: edge, y: endY))
        }
    }

    /// How far below the tail's tip the cord has settled into the page's middle.
    static let settleLength: CGFloat = 70

    /// The cord's lanes through the feed: straight down the left edge over `height`.
    static func laneX(_ index: Int) -> CGFloat {
        HomeSectionSpec.cordX + lanes[index]
    }
}

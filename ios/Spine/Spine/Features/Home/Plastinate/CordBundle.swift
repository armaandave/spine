import CoreGraphics
import Foundation
import SwiftUI

/// The main cord as a fibre bundle (round 7, "Fibre bundle"): nine hair-fine fibres that run together down one centre line
/// (out of the mark's tail, one soft S into the page's middle, straight down between the two groups of posters, one long
/// soft S-bend to the left edge, then straight down it through the whole feed), each at its own offset along the line's
/// normal. The bundle is wide between the inner posters and narrows through the bend; it loosens and gathers as it goes,
/// each fibre drifts on two slow sines of its own, and three neighbouring pairs trade places now and then without ever
/// crossing anything else.
///
/// Everything is a pure function of arc length. The waves and the swaps run on a *phase*, which is anchored at the bottom
/// of the page top (`anchor` at its bottom edge, counting up the feed with the page's y), so the feed's rows, each drawn in
/// its own small canvas, pick the bundle up exactly where the top lets it go, and the next row where this one ends.
nonisolated enum CordBundle {
    static let count = 9
    /// The phase at the bottom edge of the page top, which is the top edge of the feed's first row.
    static let anchor: CGFloat = 4000
    /// How far apart the line's samples are, in points of arc (and of y, down the feed).
    static let step: CGFloat = 8
    static let tau = CGFloat.pi * 2

    /// What a fibre keeps all the way down: its place across the bundle, its stroke, and its two slow sines.
    struct Fibre {
        var base: CGFloat
        var width: CGFloat
        var opacity: Double
        var period: CGFloat
        var phase: CGFloat
        var period2: CGFloat
        var phase2: CGFloat
        /// The fibre it trades places with, and whether this is the pair's first.
        var partner: (index: Int, first: Bool)?
    }

    /// Where a pair trades places, in phase: every 250 to 490 points, each swap over 70 points.
    static let pairs: [(a: Int, b: Int)] = [(0, 1), (3, 4), (6, 7)]
    static let swapLength: CGFloat = 70

    /// The seeded table, so the bundle is the same on every launch: the swaps' places, the fibres' strokes and drifts.
    private static let table: (fibres: [Fibre], crossings: [[CGFloat]], waveShift: CGFloat) = {
        var random = FiberRandom(seed: 11)
        func next() -> CGFloat { CGFloat(random.next()) }
        // 120 swaps a pair is more than 40 000 points of cord.
        let crossings: [[CGFloat]] = pairs.map { _ in
            var place = 110 + next() * 200
            return (0 ..< 120).map { _ in
                defer { place += 250 + next() * 240 }
                return place
            }
        }
        let bases = (0 ..< count).map { -1 + 2 * CGFloat($0) / CGFloat(count - 1) + (next() - 0.5) * 0.08 }
        let shift = next() * tau
        let fibres = (0 ..< count).map { index -> Fibre in
            let pair = pairs.firstIndex { $0.a == index || $0.b == index }
            var partner: (index: Int, first: Bool)?
            if let pair {
                partner = pairs[pair].a == index ? (pairs[pair].b, true) : (pairs[pair].a, false)
            }
            return Fibre(
                base: bases[index],
                width: 0.38 + next() * 0.42,
                opacity: Double(0.34 + next() * 0.46),
                period: 150 + next() * 140,
                phase: next() * tau,
                period2: 240 + next() * 200,
                phase2: next() * tau,
                partner: partner
            )
        }
        return (fibres, crossings, shift)
    }()

    static var fibres: [Fibre] { table.fibres }

    // MARK: Pure parts

    /// Cosine-eased keyframes: `value` between the keys' own, held at the first and the last.
    static func keyframes(_ value: CGFloat, _ keys: [(at: CGFloat, value: CGFloat)]) -> CGFloat {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if value <= first.at { return first.value }
        for index in 1 ..< keys.count where value <= keys[index].at {
            let a = keys[index - 1], b = keys[index]
            let t = (value - a.at) / max(b.at - a.at, 1e-6)
            return a.value + (b.value - a.value) * (0.5 - 0.5 * cos(.pi * t))
        }
        return last.value
    }

    static func smoothstep(_ t: CGFloat) -> CGFloat {
        let c = min(max(t, 0), 1)
        return c * c * (3 - 2 * c)
    }

    /// How wide the bundle is: its half-width at `s` points of arc from the tail, given where the bend starts and ends.
    /// With the tile closed it is 2.2 at the tail, 7.4 between the posters (about 14.8 across, in the 24 pt between the inner
    /// ones), narrowing through the bend to 3.3 a little past it. With a tile open (`open` 1) the bundle starts at the bottom
    /// edge of the glass instead: narrow (2), opening out, then the same bend and the same calm strand down the feed.
    struct Band {
        var bendStart: CGFloat
        var bendEnd: CGFloat
        /// 0 with the tile closed, 1 with it open.
        var open: CGFloat = 0

        static let rest: CGFloat = 3.3

        var closedKeys: [(at: CGFloat, value: CGFloat)] {
            [(0, 2.2), (46, 7.4), (bendStart - 6, 7.4), (bendStart + (bendEnd - bendStart) * 0.55, 4.6), (bendEnd + 34, Self.rest)]
        }

        var openKeys: [(at: CGFloat, value: CGFloat)] {
            let length = bendEnd - bendStart
            return [(0, 2), (min(40, length * 0.2), 6.4), (length * 0.55, 4.6), (length + 34, Self.rest)]
        }

        func half(_ s: CGFloat) -> CGFloat {
            let closed = CordBundle.keyframes(s, closedKeys)
            guard open > 0 else { return closed }
            let opened = CordBundle.keyframes(s - bendStart, openKeys)
            return closed + (opened - closed) * open
        }
    }

    /// Where fibre `index` sits across the bundle at `phase`, before the bundle's width: from -1 to 1. A pair trades places
    /// (each fibre goes to the other's base) over `swapLength` at each of its swaps; every other fibre keeps its base.
    static func place(fibre index: Int, phase: CGFloat) -> CGFloat {
        let fibre = table.fibres[index]
        guard let partner = fibre.partner, let pair = pairs.firstIndex(where: { $0.a == index || $0.b == index }) else {
            return fibre.base
        }
        let swaps = table.crossings[pair]
        // The swaps that are over (their window has passed), and the one under way.
        var low = 0, high = swaps.count
        while low < high {
            let mid = (low + high) / 2
            if swaps[mid] + swapLength / 2 <= phase { low = mid + 1 } else { high = mid }
        }
        var progress = CGFloat(low)
        if low < swaps.count { progress += smoothstep((phase - swaps[low]) / swapLength + 0.5) }
        let m = progress.truncatingRemainder(dividingBy: 2)
        let travelled = m <= 1 ? m : 2 - m
        let other = table.fibres[partner.index].base
        return fibre.base + (other - fibre.base) * travelled
    }

    /// Fibre `index`'s offset from the centre line at `phase`, when the bundle's half-width is `half`: its place across the
    /// bundle, the bundle loosening and gathering as it goes, and the fibre's own two slow sines.
    static func offset(fibre index: Int, phase: CGFloat, half: CGFloat) -> CGFloat {
        let fibre = table.fibres[index]
        let g = 0.72 + 0.28 * sin(phase / 300 * tau + table.waveShift)
        return half * g * place(fibre: index, phase: phase)
            + half * 0.07 * sin(phase / fibre.period * tau + fibre.phase)
            + half * 0.05 * sin(phase / fibre.period2 * tau + fibre.phase2)
    }

    // MARK: The centre line

    /// The cord's centre line, sampled every `step` points of arc, each with its normal (positive offset is to the right).
    struct Line {
        var points: [CGPoint]
        var normals: [CGPoint]
        var arcs: [CGFloat]
        /// The arc where the bend starts and ends.
        var bendStart: CGFloat
        var bendEnd: CGFloat
        /// What is added to an arc to get its phase: `anchor` at the page top's bottom edge.
        var phaseShift: CGFloat
    }

    /// The line from `start` (just inside the mark's tail): one gentle S into the page's middle `centerX`, straight down to
    /// `bendStart`, one long soft S-bend to `edgeX`, ending at `bendEnd`, then straight down `edgeX` past `endY` (which is the
    /// page top's bottom edge, where the phase is `anchor`).
    static func line(
        start: CGPoint, tailY: CGFloat, centerX: CGFloat, edgeX: CGFloat, bendStart: CGFloat, bendEnd: CGFloat, endY: CGFloat
    ) -> Line {
        var raw: [CGPoint] = [start]
        func add(_ point: CGPoint) { raw.append(point) }
        let settled = max(min(tailY + HomeLineGeometry.settleLength, bendStart), start.y + 1)
        let s0 = start, s1 = CGPoint(x: start.x, y: start.y + (settled - start.y) * 0.5)
        let s2 = CGPoint(x: centerX, y: settled - (settled - start.y) * 0.5), s3 = CGPoint(x: centerX, y: settled)
        for index in 1 ... 24 {
            add(cubic(s0, s1, s2, s3, CGFloat(index) / 24))
        }
        var y = settled + 2
        while y < bendStart {
            add(CGPoint(x: centerX, y: y))
            y += 2
        }
        let height = max(bendEnd - bendStart, 0)
        let b0 = CGPoint(x: centerX, y: bendStart)
        let b1 = CGPoint(x: centerX, y: bendStart + height * HomeLineGeometry.bendTopReach)
        let b2 = CGPoint(x: edgeX, y: bendEnd - height * HomeLineGeometry.bendBottomReach), b3 = CGPoint(x: edgeX, y: bendEnd)
        let bendFirst = raw.count
        for index in 0 ... 80 {
            add(cubic(b0, b1, b2, b3, CGFloat(index) / 80))
        }
        let bendLast = raw.count - 1
        y = bendEnd + 2
        // A little past the end, so the last samples have a neighbour on both sides.
        while y <= max(endY, bendEnd) + 2 * step {
            add(CGPoint(x: edgeX, y: y))
            y += 2
        }
        var cumulative: [CGFloat] = [0]
        for index in 1 ..< raw.count {
            cumulative.append(cumulative[index - 1] + hypot(raw[index].x - raw[index - 1].x, raw[index].y - raw[index - 1].y))
        }
        let total = cumulative[cumulative.count - 1]
        var points: [CGPoint] = [], arcs: [CGFloat] = []
        var cursor = 1
        var s: CGFloat = 0
        while s <= total {
            while cursor < raw.count - 1, cumulative[cursor] < s { cursor += 1 }
            let span = max(cumulative[cursor] - cumulative[cursor - 1], 1e-6)
            let t = (s - cumulative[cursor - 1]) / span
            points.append(CGPoint(
                x: raw[cursor - 1].x + (raw[cursor].x - raw[cursor - 1].x) * t,
                y: raw[cursor - 1].y + (raw[cursor].y - raw[cursor - 1].y) * t
            ))
            arcs.append(s)
            s += step
        }
        let normals = points.indices.map { index -> CGPoint in
            let a = points[max(index - 1, 0)], b = points[min(index + 1, points.count - 1)]
            let length = max(hypot(b.x - a.x, b.y - a.y), 1e-6)
            return CGPoint(x: (b.y - a.y) / length, y: -(b.x - a.x) / length)
        }
        // The arc at `endY`: the line is straight down from the bend's end.
        let arcAtEnd = cumulative[bendLast] + max(endY - bendEnd, 0)
        return Line(
            points: points, normals: normals, arcs: arcs,
            bendStart: cumulative[bendFirst], bendEnd: cumulative[bendLast], phaseShift: anchor - arcAtEnd
        )
    }

    private static func cubic(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, _ t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(
            x: u * u * u * a.x + 3 * u * u * t * b.x + 3 * u * t * t * c.x + t * t * t * d.x,
            y: u * u * u * a.y + 3 * u * u * t * b.y + 3 * u * t * t * c.y + t * t * t * d.y
        )
    }

    /// Fibre `index`'s points along `line`.
    static func points(fibre index: Int, line: Line, band: Band) -> [CGPoint] {
        line.points.indices.map { i in
            let s = line.arcs[i]
            let o = offset(fibre: index, phase: s + line.phaseShift, half: band.half(s))
            return CGPoint(x: line.points[i].x + line.normals[i].x * o, y: line.points[i].y + line.normals[i].y * o)
        }
    }

    /// The nine fibres of the page top as paths.
    static func paths(line: Line, band: Band) -> [Path] {
        (0 ..< count).map { smooth(points(fibre: $0, line: line, band: band)) }
    }

    /// The nine fibres down the feed's left edge through one row: `top` is the row's top (points under the page top's bottom
    /// edge) and `height` its height. The samples sit on the feed's own grid (every `step` points of y from the page top's
    /// bottom edge), a sample beyond each end, so two rows that meet draw the same curve through their meeting and the top's
    /// bundle runs on into the first row.
    static func rowPaths(top: CGFloat, height: CGFloat) -> [Path] {
        rowPoints(top: top, height: height).map { smooth($0) }
    }

    /// The points `rowPaths` goes through, a list for each fibre: the samples' x and their y in the row.
    static func rowPoints(top: CGFloat, height: CGFloat) -> [[CGPoint]] {
        let first = floor((top - step) / step), last = ceil((top + height + step) / step)
        let grid = Array(stride(from: first, through: last, by: 1))
        return (0 ..< count).map { index in
            grid.map { k in
                let y = k * step
                let o = offset(fibre: index, phase: anchor + y, half: Band.rest)
                return CGPoint(x: HomeSectionSpec.cordX + o, y: y - top)
            }
        }
    }

    /// A smooth path through `points` (Catmull-Rom turned into cubic Béziers), as the design draws it.
    static func smooth(_ points: [CGPoint]) -> Path {
        Path { path in
            guard points.count > 1 else { return }
            path.move(to: points[0])
            for index in 0 ..< points.count - 1 {
                let p0 = index > 0 ? points[index - 1] : points[index]
                let p1 = points[index], p2 = points[index + 1]
                let p3 = index + 2 < points.count ? points[index + 2] : p2
                path.addCurve(
                    to: p2,
                    control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                    control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                )
            }
        }
    }
}

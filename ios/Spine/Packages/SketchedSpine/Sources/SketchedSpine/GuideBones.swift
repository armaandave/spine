import CoreGraphics
import Foundation
import SwiftUI

/// One vertebra of the Guide's spine, drawn once at a reference size and then only placed, turned and scaled.
///
/// It is Home's spine (`HomeSpine`: the same anatomy and the same seeded numbers per bone, so no two are alike), only huge:
/// a bell of a body, waisted and about as tall as it is wide (a bone's pitch is Home's, 1.95 half-widths), a short wing
/// high on each side, and the drop below it, gone over in loose pencil passes that overlap and overshoot, and a few searching
/// strokes round it. It is drawn in line only (the nine fibres, the life of it, are the spine's own and run through it), so a
/// bone is mostly dark inside. Every stroke is a thin ribbon that swells in the middle and tails off at both ends, the way a
/// pencil line does, so a bone scales up with no stroke turning to a vector rule.
final class GuideBoneArt: @unchecked Sendable {
    struct Layer {
        var path: Path
        var opacity: Double
    }

    let index: Int
    /// The bone's numbers at the reference size: they decide how the fibres run through it.
    let bone: HomeSpine.Bone
    /// The bone's outline, closed.
    let body: Path
    let layers: [Layer]
    /// The outline's rough width and length.
    let extent: CGSize
    /// How far to either side of its middle anything of the bone is drawn (wings, pencil and all), whichever side is further:
    /// at the size it is drawn for.
    let reach: CGFloat

    init(index: Int) {
        // Drawn at the size it has when the spine is at rest, so a stroke is the width it looks.
        let R = CGFloat(GuideSpineLayout.artHalf(index))
        var b = HomeSpine.bone(index, a: 0, p: CGFloat(GuideSpineLayout.pitchPerHalf) * R, half: R)
        // Home's wings, a little less far apart in how far they reach and a little slimmer, so that no wing is a handle.
        b.rL = 1.5 + (b.rL - 1.5) * 0.6
        b.rR = 1.5 + (b.rR - 1.5) * 0.6
        b.tL *= 0.85
        b.tR *= 0.85
        bone = b
        self.index = index
        let W = b.W
        let h = b.h
        // How loose the pencil is: round 8's mid bones (6 across) used 1.1, and a bigger bone is drawn looser (the wander and
        // the spurs grow with its size, a little less than in proportion, or it would look as steady as a ruler's).
        let scaleUp = Double(R) / 6
        let k = CGFloat(1.65 * scaleUp.squareRoot())
        // How heavy the pencil presses: a bone nearer the viewer is drawn a little bolder, never in proportion.
        let wk = CGFloat(1.4 * pow(scaleUp, 0.4))
        // How far a stroke runs on past its end: the spurs that make a pencil outline a pencil's. Short ones: a long one
        // is a grey needle across the bone.
        let spur = 0.6 * k
        var random = HomeSpine.Stream(seed: b.seed)
        let dense = HomeSpine.loop(HomeSpine.outline(b, &random), 8).map { HomeSpine.tilted($0, b) }
        var bodyPath = Path()
        bodyPath.move(to: dense[0])
        for p in dense.dropFirst() { bodyPath.addLine(to: p) }
        bodyPath.closeSubpath()
        body = bodyPath
        var minX = CGFloat.infinity, maxX = -CGFloat.infinity, minY = CGFloat.infinity, maxY = -CGFloat.infinity
        for p in dense {
            minX = min(minX, p.x); maxX = max(maxX, p.x); minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        extent = CGSize(width: maxX - minX, height: maxY - minY)

        var noise = HomeSpine.Stream(seed: b.seed &+ 7919)
        func r(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { lo + (hi - lo) * noise.next() }

        // 1. The outline: Home's loose passes (one to every 4.5 points of half-width, five at least, so a big bone is as
        //    broken up as a small one), each gone over a second time down its middle (heavier on the side away from the
        //    light), and the drop in two strokes.
        let passes = HomeSpine.Strokes(
            count: max(5, Int((Double(R) / 4.5).rounded())), overlap: 0.07, overshoot: 1.6, wander: 0.4, offset: 0.9, skip: 0
        )
        var strokes = Self.pencil(dense, &random, passes, k, spur: spur)
        for line in HomeSpine.drop(b, &random, k) { strokes.append(line.map { HomeSpine.tilted($0, b) }) }
        var lineBase = Path()
        var lineCore = Path()
        var lineShade = Path()
        for line in strokes {
            Self.ribbon(into: &lineBase, line, width: 0.40 * wk * r(0.85, 1.15))
            let m = line.count
            let lower = Int(Double(m) * 0.16), upper = min(Int((Double(m) * 0.84).rounded(.up)), m)
            guard upper - lower >= 3 else { continue }
            let core = Array(line[lower ..< upper])
            let across = line.reduce(0) { $0 + $1.x } / CGFloat(m)
            let along = line.reduce(0) { $0 + $1.y } / CGFloat(m)
            if across > 0.12 * W || along > 0.3 * h {
                Self.ribbon(into: &lineShade, core, width: 0.80 * wk * r(0.9, 1.2))
            } else {
                Self.ribbon(into: &lineCore, core, width: 0.56 * wk * r(0.9, 1.1))
            }
        }
        var out: [Layer] = [
            Layer(path: lineBase, opacity: 0.78),
            Layer(path: lineCore, opacity: 0.66),
            Layer(path: lineShade, opacity: 0.94),
        ]

        // 2. A second, searching pass: looser, further off the line, half of it left out.
        let searching = HomeSpine.Strokes(count: 4, overlap: 0.02, overshoot: 2.4, wander: 0.55, offset: 1.9, skip: 0.4)
        var search = Path()
        for line in Self.pencil(dense, &random, searching, k, spur: spur) {
            Self.ribbon(into: &search, line, width: 0.34 * wk * r(0.8, 1.1))
        }
        out.append(Layer(path: search, opacity: 0.4))

        layers = out
        var painted = bodyPath.boundingRect
        for layer in out { painted = painted.union(layer.path.boundingRect) }
        reach = max(-painted.minX, painted.maxX)
    }

    /// Round 8's pencil (Home's spine drew its bones with it): a closed outline split into a few strokes that overlap,
    /// wander off the line and overshoot their ends; `spur` is what the overshoot is scaled by (`k` scales the rest).
    static func pencil(_ dense: [CGPoint], _ random: inout HomeSpine.Stream, _ o: HomeSpine.Strokes, _ k: CGFloat, spur: CGFloat) -> [[CGPoint]] {
        let n = dense.count
        let tau = CGFloat.pi * 2
        let r0 = random.next()
        var cuts: [CGFloat] = []
        for j in 0 ..< o.count {
            let jitter = (random.next() - 0.5) * 0.5 / CGFloat(o.count)
            cuts.append((r0 + CGFloat(j) / CGFloat(o.count) + jitter + 1).truncatingRemainder(dividingBy: 1))
        }
        cuts.sort()
        func extend(_ p: CGPoint, from q: CGPoint, by length: CGFloat) -> CGPoint {
            var l = hypot(p.x - q.x, p.y - q.y)
            if l == 0 { l = 1 }
            return CGPoint(x: p.x + (p.x - q.x) / l * length, y: p.y + (p.y - q.y) / l * length)
        }
        func round(_ v: CGFloat) -> Int { Int((v + 0.5).rounded(.down)) }
        var out: [[CGPoint]] = []
        for j in 0 ..< o.count {
            if o.skip > 0, random.next() < o.skip { continue }
            let i0 = round((cuts[j] - o.overlap * random.next()) * CGFloat(n))
            let next = j + 1 < o.count ? cuts[j + 1] : cuts[0] + 1
            let i1 = round((next + o.overlap * random.next()) * CGFloat(n))
            let amp = o.wander * k * (0.5 + random.next())
            let ph1 = random.next() * tau
            let ph2 = random.next() * tau
            let off0 = (random.next() - 0.5) * o.offset * k
            var points: [CGPoint] = []
            if i1 >= i0 {
                points.reserveCapacity(i1 - i0 + 3)
                for i in i0 ... i1 {
                    let ii = ((i % n) + n) % n
                    let a = dense[(ii - 1 + n) % n]
                    let c = dense[(ii + 1) % n]
                    var l = hypot(c.x - a.x, c.y - a.y)
                    if l == 0 { l = 1 }
                    let t = CGFloat(i - i0) / CGFloat(max(1, i1 - i0))
                    let d = off0 + amp * (0.6 * sin(tau * 1.3 * t + ph1) + 0.4 * sin(tau * 2.7 * t + ph2))
                    points.append(CGPoint(x: dense[ii].x + (c.y - a.y) / l * d, y: dense[ii].y - (c.x - a.x) / l * d))
                }
            }
            if points.count > 3 {
                let first = extend(points[0], from: points[2], by: o.overshoot * spur * (0.4 + random.next()))
                points.insert(first, at: 0)
                let last = extend(points[points.count - 1], from: points[points.count - 3], by: o.overshoot * spur * (0.4 + random.next()))
                points.append(last)
            }
            out.append(points)
        }
        return out
    }

    /// The nine fibres through this bone and `beyond` of a pitch into the discs either side of it, as Home runs them: gathered
    /// at each disc, open inside the bone, and a little thicker for a bigger bone. In the bone's own coordinates (y down the
    /// bone, 0 at its middle), for a bone with bones just like it either side.
    func fibres(beyond: CGFloat, width: CGFloat) -> [(path: Path, opacity: Double)] {
        var before = bone, after = bone
        before.a -= bone.p; before.c -= bone.p
        after.a += bone.p; after.c += bone.p
        let bones = [before, bone, after]
        var lines = [[CGPoint]](repeating: [], count: HomeSpine.fibres.count)
        var cursor = 0
        var s = bone.a - beyond * bone.p
        while s <= bone.a + bone.p * (1 + beyond) {
            let g = HomeSpine.spread(at: s, bones: bones, cursor: &cursor)
            for j in HomeSpine.fibres.indices {
                lines[j].append(CGPoint(x: HomeSpine.offset(fibre: j, spread: g, phase: s), y: s - bone.c))
            }
            s += 2
        }
        return HomeSpine.fibres.enumerated().map { j, fibre in
            var path = Path()
            let count = lines[j].count
            Self.ribbon(into: &path, lines[j]) { Self.swell(width * fibre.width, at: CGFloat($0) / CGFloat(count - 1), ends: 0.3, power: 0.5) }
            return (path, Double(min(1, fibre.opacity * GuideSpineLayout.fibreGain)))
        }
    }

    // MARK: Drawing helpers

    /// The one ribbon every stroke is made with: a polygon along `points` that goes out down their left and back up their
    /// right, `half(i)` from them at point `i`. A bend never folds it: where the line turns tighter than the ribbon is wide
    /// (the inside of a hook, a kink between two samples) the ribbon is only as wide as the bend lets it be, so its edge has
    /// no loop there. A loop is a notch cut out of the stroke, and a row of them is a zipper down one side of it.
    static func ribbon(into path: inout Path, _ points: [CGPoint], half: (Int) -> CGFloat) {
        let n = points.count
        guard n >= 2 else { return }
        // Each step's direction and length; a step of no length keeps the direction of the one before it (or, at the start,
        // of the first that has some).
        var direction = [CGPoint](repeating: CGPoint(x: 1, y: 0), count: n - 1)
        var length = [CGFloat](repeating: 0, count: n - 1)
        for i in 0 ..< n - 1 {
            let dx = points[i + 1].x - points[i].x, dy = points[i + 1].y - points[i].y
            length[i] = hypot(dx, dy)
            if length[i] > 1e-9 {
                direction[i] = CGPoint(x: dx / length[i], y: dy / length[i])
            } else if i > 0 {
                direction[i] = direction[i - 1]
            }
        }
        if let first = length.firstIndex(where: { $0 > 1e-9 }) {
            for i in 0 ..< first { direction[i] = direction[first] }
        }
        var left: [CGPoint] = []
        var right: [CGPoint] = []
        left.reserveCapacity(n)
        right.reserveCapacity(n)
        for i in 0 ..< n {
            let before = direction[max(i - 1, 0)], after = direction[min(i, n - 2)]
            // The turn here, as the cosine `c` of its angle. The offset goes along the bisector of the two normals, a
            // `1 / cos(turn / 2)` times as far so the ribbon keeps its width round the corner (never more than twice, so
            // a very sharp corner is cut off and not spiked).
            let c = before.x * after.x + before.y * after.y
            var nx = -(before.y + after.y), ny = before.x + after.x
            let m = hypot(nx, ny)
            if m < 1e-6 {
                nx = -before.y
                ny = before.x
            } else {
                nx /= m
                ny /= m
            }
            let miter = min((2 / max(1 + c, 1e-6)).squareRoot(), 2)
            // The inside of the bend reaches along the line by `half * tan(turn / 2)`; it must stay short of the middle of
            // the shorter step either side, or it crosses the offset of its neighbour.
            var h = half(i)
            let tanHalf = ((1 - c) / max(1 + c, 1e-6)).squareRoot()
            if tanHalf > 1e-6 {
                var room = CGFloat.infinity
                if i > 0, length[i - 1] > 1e-9 { room = min(room, 0.45 * length[i - 1]) }
                if i < n - 1, length[i] > 1e-9 { room = min(room, 0.45 * length[i]) }
                h = min(h, room / tanHalf)
            }
            h *= miter
            left.append(CGPoint(x: points[i].x + nx * h, y: points[i].y + ny * h))
            right.append(CGPoint(x: points[i].x - nx * h, y: points[i].y - ny * h))
        }
        path.move(to: left[0])
        for p in left.dropFirst() { path.addLine(to: p) }
        for p in right.reversed() { path.addLine(to: p) }
        path.closeSubpath()
    }

    /// Half of a stroke's `width`, a fraction `t` of the way along it: it swells in the middle and tails off to `ends` of it
    /// at both ends, the way a pencil line does.
    static func swell(_ width: CGFloat, at t: CGFloat, ends: CGFloat, power: CGFloat) -> CGFloat {
        0.5 * width * (ends + (1 - ends) * pow(CGFloat(sin(Double.pi * Double(t))), power))
    }

    /// A thin ribbon along `points` that swells in the middle (by the length along it) and tails off to `ends` of `width`.
    static func ribbon(into path: inout Path, _ points: [CGPoint], width: CGFloat, ends: CGFloat = 0.3) {
        var along: [CGFloat] = [0]
        for i in points.indices.dropFirst() {
            along.append(along[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y))
        }
        let total = max(along[along.count - 1], 1e-6)
        ribbon(into: &path, points) { swell(width, at: along[$0] / total, ends: ends, power: 0.55) }
    }

    /// An open Catmull-Rom curve through `points`, `k` samples per segment.
    static func smoothed(_ points: [CGPoint], _ k: Int) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var out: [CGPoint] = []
        for i in 0 ..< points.count - 1 {
            let p0 = V2(points[max(i - 1, 0)]), p1 = V2(points[i]), p2 = V2(points[i + 1])
            let p3 = V2(points[min(i + 2, points.count - 1)])
            for j in 0 ..< k { out.append(catmullRom(p0, p1, p2, p3, Double(j) / Double(k)).cg) }
        }
        out.append(points[points.count - 1])
        return out
    }
}

/// The bones drawn so far, by number: a bone is drawn the first time the spine reaches it and kept while it is near the
/// screen, so sliding the spine through never draws one twice.
@MainActor
final class GuideBoneCache {
    private var arts: [Int: GuideBoneArt] = [:]

    func art(_ index: Int) -> GuideBoneArt {
        if let kept = arts[index] { return kept }
        let made = GuideBoneArt(index: index)
        arts[index] = made
        return made
    }

    func keep(_ range: ClosedRange<Int>) {
        guard arts.count > 40 else { return }
        for key in arts.keys where key < range.lowerBound - 6 || key > range.upperBound + 6 { arts[key] = nil }
    }
}

import CoreGraphics
import Foundation
import SwiftUI

/// One vertebra of the Guide's spine, drawn once at a reference size and then only placed, turned and scaled.
///
/// It is the same hand as Home's spine (`HomeSpine`: the same anatomy, the same seeded numbers per bone, so no two are
/// alike), but drawn for a bone that is ten times bigger: its outline gone over in loose pencil passes that overlap and
/// overshoot, a second searching pass, hatching down the side away from the light (and crossed where it is darkest), the
/// ridge of each wing, the laminae and facets, an endplate, a bright edge on the light side, and a faint dark body so the
/// fibres run behind it. Every stroke is a thin ribbon that swells in the middle and tails off at both ends, the way a
/// pencil line does, so a bone scales up with no stroke turning to a vector rule.
final class GuideBoneArt: @unchecked Sendable {
    struct Layer {
        var path: Path
        var opacity: Double
        /// The bright edge on the light side, which is warmer than the rest of the pencil.
        var isEdge = false
    }

    let index: Int
    /// The bone's numbers at the reference size: they decide how the fibres run through it.
    let bone: HomeSpine.Bone
    /// The dark body that hides what runs behind it.
    let body: Path
    let layers: [Layer]
    /// The outline's rough width and length, for placing the wings' strands.
    let extent: CGSize
    /// How far to either side of its middle anything of the bone is drawn (wings, pencil and all), whichever side is further:
    /// at the size it is drawn for.
    let reach: CGFloat

    init(index: Int) {
        // Drawn at the size it has when the spine is at rest, so a stroke is the width it looks.
        let R = CGFloat(GuideSpineLayout.artHalf(index))
        var b = HomeSpine.bone(index, a: 0, p: CGFloat(GuideSpineLayout.pitchPerHalf) * R, half: R)
        // At this size the wings are the bone's reach: longer and a little heavier than Home's.
        b.rL *= 1.1; b.rR *= 1.1; b.tL *= 1.12; b.tR *= 1.12
        bone = b
        self.index = index
        let W = b.W
        let h = b.h
        // How loose the pencil is: Home's mid bones (6 across) use 1.1; a bigger bone's hand is steadier, not looser.
        let scaleUp = Double(R) / 6
        let k = CGFloat(1.1 * scaleUp.squareRoot())
        // How heavy the pencil presses: a bone nearer the viewer is drawn a little bolder, never in proportion.
        let wk = CGFloat(pow(scaleUp, 0.4))
        var random = HomeSpine.Stream(seed: b.seed)
        let dense = HomeSpine.loop(HomeSpine.outline(b, &random), 5).map { HomeSpine.tilted($0, b) }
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

        // 1. The outline: Home's five loose passes, each gone over a second time down its middle (heavier on the side
        //    away from the light), and the drop in two strokes.
        var strokes = HomeSpine.pencil(dense, &random, HomeSpine.Loose.outline, k)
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
            Layer(path: lineBase, opacity: 0.74),
            Layer(path: lineCore, opacity: 0.6),
            Layer(path: lineShade, opacity: 0.92),
        ]

        // 2. A second, searching pass: looser, further off the line, half of it left out.
        let searching = HomeSpine.Strokes(count: 4, overlap: 0.02, overshoot: 2.4, wander: 0.55, offset: 1.9, skip: 0.4)
        var search = Path()
        for line in HomeSpine.pencil(dense, &random, searching, k) {
            Self.ribbon(into: &search, line, width: 0.34 * wk * r(0.8, 1.1))
        }
        out.append(Layer(path: search, opacity: 0.44))

        // 3. Inside the bone: each wing's ridge, the laminae that rise to the drop, the facets on its shoulders and its
        //    lower endplate.
        var detail = Path()
        func tilt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { HomeSpine.tilted(CGPoint(x: x, y: y), b) }
        func curve(_ pts: [CGPoint], _ width: CGFloat) {
            Self.ribbon(into: &detail, Self.smoothed(pts, 5), width: width * 0.8 * wk)
        }
        for (side, reach, ut, th) in [(CGFloat(-1), b.rL, b.uL, b.tL), (1, b.rR, b.uR, b.tR)] {
            let y0 = ut * h
            curve([
                tilt(side * 1.02 * W, y0 + r(-0.01, 0.02) * h),
                tilt(side * (1.0 + (reach - 1.0) * 0.5) * W, y0 + r(-0.01, 0.015) * h),
                tilt(side * (reach - 0.2) * W, y0 + th * 0.12 * h * r(0.6, 1.2)),
            ], 0.5)
            // The shoulder facet: a short arc where the body meets the wing.
            let sx = side * 0.8 * W
            let sy = -0.4 * h
            curve([tilt(sx - side * 0.14 * W, sy + 0.04 * h), tilt(sx, sy - 0.015 * h), tilt(sx + side * 0.1 * W, sy + 0.05 * h)], 0.45)
            // A lamina: from the foot of the drop out toward the shoulder.
            curve([
                tilt(b.dLean * 0.2 * W, -0.1 * h), tilt(side * 0.3 * W, -0.27 * h * r(0.9, 1.1)),
                tilt(side * 0.58 * W, -0.34 * h * r(0.9, 1.05)),
            ], 0.42)
        }
        // The endplate: the lower edge's inner line.
        let ey = 0.41 * h
        curve([tilt(-0.62 * W, ey - 0.02 * h), tilt(-0.2 * W, ey + 0.03 * h), tilt(0.25 * W, ey + 0.032 * h), tilt(0.64 * W, ey - 0.015 * h)], 0.5)
        out.append(Layer(path: detail, opacity: 0.6))

        // 4. Hatching down the side away from the light (light from the upper left), crossed where it is darkest.
        let light = CGPoint(x: 0.5, y: 0.86)
        let polygon = dense
        let reachDot = polygon.map { $0.x * light.x + $0.y * light.y }.max() ?? 1
        func shade(_ p: CGPoint) -> CGFloat { (p.x * light.x + p.y * light.y) / reachDot }
        func hatchPass(angle: CGFloat, spacing: CGFloat, from threshold: CGFloat, width: CGFloat, skip: Double) -> Path {
            let hsLocal = spacing * 0.6
            var result = Path()
            let dir = CGPoint(x: cos(angle), y: -sin(angle))
            let nrm = CGPoint(x: -dir.y, y: dir.x)
            let offs = polygon.map { $0.x * nrm.x + $0.y * nrm.y }
            var c = (offs.min() ?? 0) + r(0.2, 1.0) * spacing
            let top = offs.max() ?? 0
            while c < top {
                defer { c += spacing * r(0.75, 1.3) }
                if Double(noise.next()) < skip { continue }
                // Where the line crosses the outline.
                var hits: [CGFloat] = []
                for i in polygon.indices {
                    let a = polygon[i], d = polygon[(i + 1) % polygon.count]
                    let da = a.x * nrm.x + a.y * nrm.y - c, db = d.x * nrm.x + d.y * nrm.y - c
                    if da * db < 0 {
                        let t = da / (da - db)
                        let p = CGPoint(x: a.x + (d.x - a.x) * t, y: a.y + (d.y - a.y) * t)
                        hits.append(p.x * dir.x + p.y * dir.y)
                    }
                }
                hits.sort()
                var i = 0
                while i + 1 < hits.count {
                    let lo = hits[i], hi = hits[i + 1]
                    i += 2
                    // The part of it that is in the shade.
                    var first: CGFloat?, last: CGFloat?
                    let steps = 14
                    for step in 0 ... steps {
                        let l = lo + (hi - lo) * CGFloat(step) / CGFloat(steps)
                        let p = CGPoint(x: dir.x * l + nrm.x * c, y: dir.y * l + nrm.y * c)
                        if shade(p) > threshold {
                            if first == nil { first = l }
                            last = l
                        }
                    }
                    guard var l0 = first, var l1 = last, l1 - l0 > 1.3 * hsLocal else { continue }
                    let len = l1 - l0
                    l0 += len * r(0, 0.14)
                    l1 -= len * r(0, 0.2)
                    let bow = r(-0.5, 0.5) * k
                    let a = CGPoint(x: dir.x * l0 + nrm.x * c, y: dir.y * l0 + nrm.y * c)
                    let e = CGPoint(x: dir.x * l1 + nrm.x * c, y: dir.y * l1 + nrm.y * c)
                    let m = CGPoint(x: (a.x + e.x) / 2 + nrm.x * bow, y: (a.y + e.y) / 2 + nrm.y * bow)
                    Self.ribbon(into: &result, Self.smoothed([a, m, e], 4), width: width * r(0.8, 1.2), ends: 0.12)
                }
            }
            return result
        }
        let hs = 1.1 + 0.055 * R
        let hatch = hatchPass(angle: 1.02, spacing: hs, from: r(-0.02, 0.16), width: 0.32 * wk, skip: 0.07)
        let cross = hatchPass(angle: -0.66, spacing: 2.0 * hs, from: 0.5, width: 0.28 * wk, skip: 0.2)
        out.append(Layer(path: hatch, opacity: 0.6))
        out.append(Layer(path: cross, opacity: 0.46))

        // 5. A bright edge on the light side: two short strokes close inside the left edge and along the top of the left wing.
        var edge = Path()
        Self.ribbon(into: &edge, Self.smoothed([
            tilt(-0.9 * W, -0.36 * h), tilt(-0.95 * W, -0.05 * h), tilt(-0.88 * W, 0.3 * h),
        ], 5), width: 0.5 * wk, ends: 0.1)
        Self.ribbon(into: &edge, Self.smoothed([
            tilt(-1.1 * W, b.uL * h - 0.08 * h), tilt(-(1 + (b.rL - 1) * 0.55) * W, b.uL * h - b.tL * 0.4 * h),
            tilt(-(b.rL - 0.12) * W, b.uL * h - 0.02 * h),
        ], 5), width: 0.42 * wk, ends: 0.1)
        out.append(Layer(path: edge, opacity: 0.9, isEdge: true))
        layers = out
        var painted = bodyPath.boundingRect
        for layer in out { painted = painted.union(layer.path.boundingRect) }
        reach = max(-painted.minX, painted.maxX)
    }

    // MARK: Drawing helpers

    /// The one ribbon every stroke is made with: a polygon along `points` that goes out down their left and back up their
    /// right, `half(i)` from them at point `i`.
    static func ribbon(into path: inout Path, _ points: [CGPoint], half: (Int) -> CGFloat) {
        let n = points.count
        guard n >= 2 else { return }
        var left: [CGPoint] = []
        var right: [CGPoint] = []
        left.reserveCapacity(n)
        right.reserveCapacity(n)
        for i in 0 ..< n {
            let a = points[max(i - 1, 0)], b = points[min(i + 1, n - 1)]
            var dx = b.x - a.x, dy = b.y - a.y
            let l = max(hypot(dx, dy), 1e-6)
            dx /= l
            dy /= l
            let h = half(i)
            left.append(CGPoint(x: points[i].x - dy * h, y: points[i].y + dx * h))
            right.append(CGPoint(x: points[i].x + dy * h, y: points[i].y - dx * h))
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

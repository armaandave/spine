import CoreGraphics
import Foundation
import SwiftUI

/// The spine's centre line: the simulated nodes, smoothed and resampled every `step` points of arc, from the neck joint
/// (arc 0) up the screen. Asking for an arc below 0 carries on straight down into the head, past the last arc straight on.
struct GuideCurve {
    static let step = 2.0
    private(set) var points: [V2] = []
    /// Unit tangents pointing up the spine (toward larger arcs).
    private(set) var tangents: [V2] = []

    init(nodes: [V2]) {
        guard nodes.count > 1 else {
            points = [nodes.first ?? .zero, (nodes.first ?? .zero) + V2(0, -Self.step)]
            tangents = [V2(0, -1), V2(0, -1)]
            return
        }
        // Catmull-Rom through the nodes, eight samples a segment, then resampled evenly along the arc.
        var dense: [V2] = []
        dense.reserveCapacity(nodes.count * 8)
        for i in 0 ..< nodes.count - 1 {
            let p0 = nodes[max(i - 1, 0)], p1 = nodes[i], p2 = nodes[i + 1], p3 = nodes[min(i + 2, nodes.count - 1)]
            for j in 0 ..< 8 {
                dense.append(catmullRom(p0, p1, p2, p3, Double(j) / 8))
            }
        }
        dense.append(nodes[nodes.count - 1])
        var out: [V2] = [dense[0]]
        var carried = 0.0
        for i in 1 ..< dense.count {
            var a = dense[i - 1]
            let b = dense[i]
            var segment = (b - a).length
            guard segment > 1e-9 else { continue }
            while carried + segment >= Self.step {
                let t = (Self.step - carried) / segment
                a = lerp(a, b, t)
                out.append(a)
                segment = (b - a).length
                carried = 0
            }
            carried += segment
        }
        points = out
        tangents = out.indices.map { i in
            let a = out[max(i - 1, 0)], b = out[min(i + 1, out.count - 1)]
            let d = b - a
            let l = max(d.length, 1e-9)
            return d / l
        }
        if points.count < 2 {
            points = [nodes[0], nodes[0] + V2(0, -Self.step)]
            tangents = [V2(0, -1), V2(0, -1)]
        }
    }

    var length: Double { Double(points.count - 1) * Self.step }

    func point(_ d: Double) -> V2 {
        if d <= 0 { return points[0] - tangents[0] * (-d) }
        let f = d / Self.step
        if f >= Double(points.count - 1) { return points[points.count - 1] + tangents[points.count - 1] * (d - length) }
        let i = Int(f)
        return lerp(points[i], points[i + 1], f - Double(i))
    }

    /// The unit tangent pointing up the spine.
    func tangent(_ d: Double) -> V2 {
        if d <= 0 { return tangents[0] }
        let f = d / Self.step
        if f >= Double(points.count - 1) { return tangents[points.count - 1] }
        let i = Int(f)
        let t = lerp(tangents[i], tangents[i + 1], f - Double(i))
        let l = max(t.length, 1e-9)
        return t / l
    }
}

/// How the spine is dressed: the bones grow as they come up the screen (it comes toward you), each drawn by hand and
/// each its own, with the nine fibres of Home's spine running through and behind them.
struct GuideSpineLayout {
    /// The bone's half-width at the neck, and how far up (in head heights of 90 pt) it takes to grow by a factor of e.
    static let neckHalf = 19.0
    static let growth = 180.0
    /// A bone's pitch is this many half-widths: Home's (`HomeSpine.pitch(half:)`), so a bone is as tall as Home's is wide.
    static let pitchPerHalf = 1.95
    /// Bones counted from the neck up: this many would fit in all if they grew without end.
    static var bonesInAll: Double { growth / (pitchPerHalf * neckHalf) }
    /// They stop growing at this many times the neck's half-width (far above the top of the screen at the usual place).
    static let cap = 3.2
    /// The line coordinate the fibres' phase is counted from.
    static let origin = 4000.0

    /// The size a bone's pencil is drawn for, as a half-width: the size it has at rest on the usual stage (402 wide, a head of
    /// 90 points), where bone `k` is centred half a bone up from `k` whole bones less the way the bones rest toward the head.
    /// The bones that come up as the spine slides (the person climbing back) are all the biggest size, because every bone past
    /// the easing is, and a bone drawn for a size it never has would be all hair.
    static func artHalf(_ index: Int) -> Double {
        let law = Law(u: 1, plateau: plateau(width: 402))
        return law.half(at: law.arc(ofBone: Double(min(max(index, 0), 3)) + 0.5 - GuideEngine.restSlide))
    }

    /// Where bone `k` starts, in bones from the neck: its number, give or take a little of Home's (a third of it: the bones
    /// of so big a spine are more alike in length, or the small ones would stand apart as gaps).
    static func boundary(_ k: Int) -> Double {
        Double(k) + 0.35 * Double(HomeSpine.boundary(k) - CGFloat(k))
    }

    /// The nine fibres are Home's, with their lines this many times as thick and as bright: a drawing so much bigger would
    /// lose them at Home's own weight, and they are the life of it.
    static let fibreWidth = 2.4
    static let fibreGain = 1.3
    /// How far apart along the spine the points of a fibre's line are. Home's fibres turn sharply where a bone's numbers
    /// change (a wing's reach, the drop they part round, the widest point of its opening): at Home's size those turns are a
    /// pixel across, at this one they are corners. So the widest point is rounded off over this share of a bone's length
    /// (`HomeSpine.spread`), the wing's bump is wider, and a few passes of a three-point average round what is left (the two
    /// ends of a line stay where they are).
    static let fibreStep = 2.0
    static let fibreRounding = 0.3
    static let fibreSoftening = 3

    /// How much wider, than Home's, the bump the outer fibres make toward a wing is on this spine, and how much of a bone's
    /// length from either end of it takes to bring the bump in (Home's is cut off at the bone's end, so the outer fibres
    /// step there).
    static let wingBumpWidening = 2.5
    static let wingBumpEase = 0.3

    /// The bump the outer fibres make toward `bone`'s wing at `s` (Home's, wider, and eased in from the bone's two ends).
    static func wingBump(at s: CGFloat, bone b: HomeSpine.Bone) -> CGFloat {
        let wingAt = 0.5 * (b.uL + b.uR)
        let x = (s - (b.c + wingAt * b.h)) / (0.17 * b.h * CGFloat(wingBumpWidening))
        let inside = min(s - (b.c - b.h / 2), (b.c + b.h / 2) - s)
        guard inside > 0 else { return 0 }
        return 0.3 * b.W * exp(-x * x) * HomeSpine.smoothstep(inside / (CGFloat(wingBumpEase) * b.h))
    }

    /// `line` with its corners rounded: `passes` of one quarter of the point before, half of this one and a quarter of the
    /// one after, the two ends fixed.
    static func soften(_ line: inout [CGPoint], passes: Int) {
        guard line.count > 2, passes > 0 else { return }
        var from = line
        var to = line
        for _ in 0 ..< passes {
            for i in 1 ..< from.count - 1 {
                to[i] = CGPoint(
                    x: 0.25 * from[i - 1].x + 0.5 * from[i].x + 0.25 * from[i + 1].x,
                    y: 0.25 * from[i - 1].y + 0.5 * from[i].y + 0.25 * from[i + 1].y
                )
            }
            swap(&from, &to)
        }
        line = from
    }

    /// How strong the spine is at the screen's top edge, as a share of its strength at the head's crown: it dims toward the
    /// top (so the clock stays readable) and runs on off the screen.
    static let topStrength = 0.5

    /// The strength of the spine at height `y`: 1 from the crown down, `topStrength` at `top`.
    static func strength(at y: Double, top: Double, crown: Double) -> Double {
        1 - (1 - topStrength) * clamp01((crown - y) / max(crown - top, 40))
    }

    /// Where a bone that rests `a` along the spine from the neck is when the head has dipped `shift` points (down): the neck
    /// goes the whole way with him, the bones near it nearly so, and the ones higher up take less and less of it, so a dip
    /// runs up the spine as a ripple and is not one block moving. Monotone for any dip a head makes.
    static func carried(_ a: Double, dip shift: Double, u: Double) -> Double {
        a + shift * (1 - exp(-max(a, 0) / (150 * u)))
    }

    // MARK: The spine on a screen of a given width

    /// Nothing of the spine goes further than this share of the stage's width from its centre line (77 pt on a 402 wide
    /// stage, 72 on 375): the clock and the signal sit just outside it.
    static let reachShare = 0.192
    /// What of that is kept back for his sway and the bones' turn (9.6 pt on 402), so that the whole spine, swaying while he
    /// thinks, stays inside it.
    static let swayShare = 0.024
    /// How far a bone's side processes reach, as a multiple of its half-width, for a typical bone (the longest are 2.4).
    static let wingReach = 1.75
    /// No bone is drawn bigger than about this many times the size its pencil was drawn for: past it the line work is
    /// coarse next to the neck's.
    static let maxScale = 1.6
    /// A bone keeps its size outright up to this share of what it is allowed (of its reach, of its scale), and eases into
    /// the rest.
    static let knee = 0.8

    /// How far from its own middle a bone may reach on a stage this wide.
    static func reachCap(width: Double) -> Double { (reachShare - swayShare) * width }

    /// How big, in half-width, the bones grow to on a stage this wide: where the law of size stops.
    static func plateau(width: Double) -> Double { reachCap(width: width) / wingReach }

    /// How much of its size a bone keeps when its reach (at the size it is drawn) or its drawing scale is what it is: all
    /// of it up to `knee` of what is allowed, then easing (a tanh that leaves the line with no corner) so that however
    /// big it would have been, it ends up inside the limit.
    static func fit(reach: Double, scale: Double, reachCap: Double) -> Double {
        let x = max(reach / max(reachCap, 1), scale / maxScale)
        guard x > knee else { return 1 }
        return (knee + (1 - knee) * tanh((x - knee) / (1 - knee))) / x
    }

    /// How the bones grow up the spine for a head of scale `u` on a stage whose bones stop at half-width `plateau`: a size
    /// grows by e every `growth * u` points of arc until it has done 70% of the way to the plateau, then a parabola that is
    /// tangent to it there and to the plateau at its far end, so the taper eases onto the plateau with no corner, and then
    /// the plateau.
    struct Law {
        let u: Double
        /// The neck's half-width, the growth length, the plateau and where the easing starts.
        let h0: Double, G: Double, P: Double, h1: Double
        /// The easing: from bone coordinate `b1` to `b2`, `half = P - A (b2 - b)^2`; the arcs at the two ends.
        let b1: Double, b2: Double, A: Double, arc1: Double, arc2: Double
        private let q = GuideSpineLayout.pitchPerHalf

        init(u: Double, plateau: Double) {
            self.u = u
            h0 = neckHalf * u
            G = growth * u
            // Never above the cap, never so close to the neck that there is nothing to ease.
            P = min(max(plateau, 1.05 * h0), cap * h0)
            h1 = h0 + 0.7 * (P - h0)
            b1 = bonesInAll * (1 - h0 / h1)
            let kappa = q * h1 * h1 / G
            let span = 2 * (P - h1) / kappa
            b2 = b1 + span
            A = kappa / (2 * span)
            arc1 = G * log(h1 / h0)
            arc2 = arc1 + q * span * (2 * P + h1) / 3
        }

        /// Arc above the neck at which bone coordinate `b` falls.
        func arc(ofBone b: Double) -> Double {
            if b <= 0 { return b * h0 }
            if b <= b1 { return -G * log(1 - b / GuideSpineLayout.bonesInAll) }
            if b <= b2 {
                let y = b2 - b
                return arc2 - q * (P * y - A * y * y * y / 3)
            }
            return arc2 + q * P * (b - b2)
        }

        /// The half-width of a bone at arc `d` above the neck joint.
        func half(at d: Double) -> Double {
            if d <= arc1 { return h0 * exp(max(d, -40 * u) / G) }
            if d >= arc2 { return P }
            // On the easing: solve P y - A y^3 / 3 = (arc2 - d) / q, concave and rising in y, so Newton from the left never
            // overshoots.
            let want = (arc2 - d) / q
            var y = want / P
            for _ in 0 ..< 6 {
                let f = P * y - A * y * y * y / 3 - want
                y -= f / max(P - A * y * y, 1e-9)
            }
            let t = min(max(y, 0), b2 - b1)
            return P - A * t * t
        }
    }

    @MainActor
    static func layout(
        curve: GuideCurve, u: Double, slide: Double, dipShift: Double = 0, cache: GuideBoneCache, top: Double, crown: Double,
        twist: (Double) -> Double, fibreSlide: Double, widen: Double, width: Double = 402
    ) -> SpineDraw {
        var draw = SpineDraw()
        // How the bones grow on a stage this wide, and how far from its own middle any of them may reach.
        let law = Law(u: u, plateau: plateau(width: width))
        let limit = reachCap(width: width)
        // The bones on the screen: from the one hidden at the neck up to the one past the top.
        var k = Int(slide.rounded(.down)) - 2
        var boundaries: [(index: Int, near: Double, far: Double)] = []
        let farthest = curve.length
        var tries = 0
        while true {
            let near = carried(law.arc(ofBone: boundary(k) - slide), dip: dipShift, u: u)
            let far = carried(law.arc(ofBone: boundary(k + 1) - slide), dip: dipShift, u: u)
            if far > near, far >= -0.5 * (far - near), near <= farthest { boundaries.append((k, near, far)) }
            tries += 1
            // On up until a bone starts above the screen's top edge: the spine runs off it, never ends on it.
            if near > farthest || curve.point(near).y < top - 40 || boundaries.count > 40 || tries > 200 { break }
            k += 1
        }
        guard !boundaries.isEmpty else { return draw }
        cache.keep((boundaries.first!.index) ... (boundaries.last!.index))

        // The size each bone is drawn at: what its slot on the line calls for, eased down where that would put any of it past
        // the reach this stage allows, or make its pencil coarse.
        let drawn: [Double] = boundaries.map { entry in
            let art = cache.art(entry.index)
            let scale = (entry.far - entry.near) / art.bone.p
            return scale * fit(reach: Double(art.reach) * scale, scale: scale, reachCap: limit)
        }

        // The bones as the fibres see them: the line coordinate grows toward the head.
        var forFibres: [HomeSpine.Bone] = []
        for (at, entry) in boundaries.enumerated().reversed() {
            let art = cache.art(entry.index)
            let p = entry.far - entry.near
            let s = drawn[at]
            var b = art.bone
            b.a = origin - entry.far
            b.p = p
            b.c = b.a + p / 2
            b.W = art.bone.W * s
            b.h = art.bone.h * s
            b.g = art.bone.g * s
            forFibres.append(b)
        }
        // The fibres, as ribbons that grow with the bones they run through.
        let lowest = -0.15 * 90 * u
        let topArc = min(farthest, (boundaries.last?.far ?? farthest))
        var lines = [[CGPoint]](repeating: [], count: HomeSpine.fibres.count)
        var cursor = 0
        var d = topArc
        var widthAt: [CGFloat] = []
        while d >= lowest {
            let s = origin - d
            var g = HomeSpine.spread(at: s, bones: forFibres, cursor: &cursor, rounding: fibreRounding)
            g.wb = wingBump(at: s, bone: forFibres[cursor])
            let p = curve.point(d)
            let t = curve.tangent(d)
            // The normal to the right, going down the spine (toward the head).
            let n = V2(-t.y, t.x)
            for j in HomeSpine.fibres.indices {
                let v = Double(HomeSpine.offset(fibre: j, spread: g, phase: CGFloat(s + fibreSlide))) * widen
                lines[j].append((p + n * v).cg)
            }
            widthAt.append(CGFloat(0.8 + 0.5 * (law.half(at: d) / u / neckHalf - 1)))
            d -= fibreStep
        }
        for j in lines.indices { soften(&lines[j], passes: fibreSoftening) }
        for (j, fibre) in HomeSpine.fibres.enumerated() {
            let pts = lines[j]
            var path = Path()
            let w = Double(fibre.width) * fibreWidth
            GuideBoneArt.ribbon(into: &path, pts) {
                GuideBoneArt.swell(CGFloat(w) * widthAt[$0], at: CGFloat($0) / CGFloat(pts.count - 1), ends: 0.3, power: 0.5)
            }
            draw.fibres.append(RibbonDraw(path: path, opacity: min(1, Double(fibre.opacity) * fibreGain)))
        }
        draw.fibreLines = lines
        draw.fibreTop = topArc
        draw.fibreStep = fibreStep

        // The bones, each placed along the line, turned to it.
        for (at, entry) in boundaries.enumerated() {
            let art = cache.art(entry.index)
            let p = entry.far - entry.near
            let mid = (entry.far + entry.near) / 2
            let c = curve.point(mid)
            let tu = curve.tangent(mid)
            // The bone's y points toward the head: against the tangent.
            let down = V2(-tu.x, -tu.y)
            let rotation = atan2(-down.x, down.y)
            let scale = drawn[at]
            // A bone wholly above the screen is not drawn; every other one is drawn whole.
            guard c.y + 0.6 * Double(art.extent.height) * scale + 0.5 * p > top else { continue }
            draw.bones.append(BoneDraw(
                art: art, center: c.cg, rotation: rotation, scale: scale, widthScale: cos(twist(mid)),
                alpha: strength(at: c.y, top: top, crown: crown)
            ))
        }
        draw.crown = crown
        draw.topStrength = topStrength
        return draw
    }
}

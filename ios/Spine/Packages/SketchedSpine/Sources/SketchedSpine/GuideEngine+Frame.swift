import CoreGraphics
import Foundation
import SwiftUI

/// An arm's centre line, smoothed through its nodes and sampled twice a segment, with the unit normal at each sample and
/// how far along (0...1) it is.
struct ArmCurve {
    var p: [V2] = []
    var normal: [V2] = []
    var tangent: [V2] = []
    var s: [Double] = []
    var length = 0.0

    init(nodes: [V2]) {
        let n = nodes.count
        guard n >= 2 else { return }
        p.reserveCapacity(2 * n)
        for i in 0 ..< (n - 1) {
            let p0 = nodes[max(i - 1, 0)], p1 = nodes[i], p2 = nodes[i + 1], p3 = nodes[min(i + 2, n - 1)]
            p.append(p1)
            p.append(catmullRom(p0, p1, p2, p3, 0.5))
        }
        p.append(nodes[n - 1])
        var acc = [0.0]
        for i in 1 ..< p.count { acc.append(acc[i - 1] + (p[i] - p[i - 1]).length) }
        length = max(acc.last ?? 1, 1e-6)
        s = acc.map { $0 / length }
        for i in p.indices {
            let a = p[max(i - 1, 0)], b = p[min(i + 1, p.count - 1)]
            let d = b - a
            let l = max(d.length, 1e-9)
            let t = d / l
            tangent.append(t)
            normal.append(V2(-t.y, t.x))
        }
    }
}

extension GuideEngine {
    /// The spine's centre line as it is drawn: the simulated nodes with the coil wound on (it dies away toward the top, so
    /// the life is in the lower half), then held to a cone about straight above the neck, like something heavy.
    func spineNodes(_ k: Kin) -> [V2] {
        var pts = k.nodes
        let H = k.height
        let lambda = max(0.5, k.coilWave) * H
        let amp = k.coil * 0.16 * H
        for i in pts.indices {
            let arc = abs(pts[i].y - k.pivot.y)
            pts[i].x += amp * ramp(arc, 0.1 * H, 0.9 * H) * (1 - 0.75 * ramp(arc, 0.5 * H, 1.5 * H)) * sin(tau * arc / lambda - k.coilPhase)
        }
        return Self.weigh(pts, height: H)
    }

    /// Held (softly) to what something heavy would do. Each point's sideways offset from straight above the neck stays inside
    /// a cone, and is never more than `topReach` points wide, so the spine leaves the top edge within that of straight above
    /// him; and no stretch of it leans more than `leanSlope` from upright in the upper half of what shows. The lower half,
    /// where the coil and the head's own swing are, keeps its life.
    static func weigh(_ pts: [V2], height H: Double) -> [V2] {
        guard let neck = pts.first else { return pts }
        let shown = max(neck.y, H)
        var out = pts
        var prevX = neck.x, prevY = neck.y
        for i in pts.indices.dropFirst() {
            let rise = neck.y - pts[i].y
            guard rise > 0 else { continue }
            let slope = leanSlope + 0.5 * (1 - ramp(rise, 0.45 * shown, 0.8 * shown))
            let allowed = min(coneSlope * rise, topReach)
            var x = neck.x + allowed * tanh((pts[i].x - neck.x) / max(allowed, 1e-6))
            let step = slope * max(abs(prevY - pts[i].y), 0.5)
            x = prevX + step * tanh((x - prevX) / step)
            out[i].x = x
            prevX = x
            prevY = pts[i].y
        }
        return out
    }

    func buildFrame(_ k: Kin) -> GuideFrame {
        var f = GuideFrame()
        // Nothing shows before the first step, which is when the entrance begins.
        guard placed, hasAppeared, k.nodes.count > 1 else {
            f.head.alpha = 0
            return f
        }
        let H = k.height
        let u = H / 90
        f.head = HeadFrame(pivot: k.pivot.cg, roll: k.roll, height: H, reveal: k.reveal, alpha: k.alpha, lift: -k.lift)
        f.eye = EyeFrame(
            gaze: k.gaze, open: k.open, narrow: k.narrow, intensity: k.intensity, size: k.size, tint: k.tint, flare: k.flare,
            ripple: k.ripple, sweep: k.sweep
        )
        let carry = max(signalCarry(), 1)
        f.eye.carried = k.signals.filter { $0.d <= 0 }.map { V2(clamp01(-$0.d / carry), $0.strength * ($0.heard ? 0.6 : 1)) }

        // The spine, with its coil wound on, and held to what something heavy would do.
        let curve = GuideCurve(nodes: spineNodes(k))
        let lambda = max(0.5, k.coilWave) * H
        let c = cos(k.roll), s = sin(k.roll)
        func toStage(_ m: V2) -> V2 {
            let local = V2(0, (0.5 - HeadFrame.inset) * H) + m * H
            return k.pivot + V2(c * local.x - s * local.y, s * local.x + c * local.y)
        }
        let thinkAmp = 0.9 * k.coil
        f.spine = GuideSpineLayout.layout(
            curve: curve, u: u, slide: k.slide, dipShift: k.dipShift, cache: boneCache, top: 0, crown: toStage(V2(0, -0.5)).y,
            twist: { d in thinkAmp * sin(tau * d / lambda - k.coilPhase + .pi / 2) }, fibreSlide: k.flow,
            widen: 1 + 0.35 * k.think, width: stage.width
        )
        f.spine.alpha = k.spineAlpha
        f.spine.pulseTint = k.tint
        if k.light > 0.004 {
            f.light = LightFrame(pivot: (k.pivot - V2(0, k.lift)).cg, height: H, strength: k.light)
        }
        if k.farStrength > 0.004 {
            _ = farBody.prepare(now: manual)
            f.far = farBody.place(slide: k.far, time: k.time, strength: k.farStrength * (1 + 0.3 * k.think), around: k.pivot - V2(0, 0.6 * H))
        }
        for signal in k.signals {
            guard signal.d > 0 else { continue }
            // A typed letter's light is a smaller one. Its head is the end that leads: the lowest point going down, the highest
            // going up.
            let length = (signal.heard ? 20 : 30) * u
            var pts: [CGPoint] = []
            for j in 0 ... 6 {
                let behind = length * Double(6 - j) / 6
                pts.append(spinePoint(signal.up ? signal.d - behind : signal.d + behind, strand: signal.strand, on: f.spine, curve: curve))
            }
            // The light dims with the spine toward the top edge.
            let fade = GuideSpineLayout.strength(at: pts[3].y, top: 0, crown: f.spine.crown)
            var path = Path()
            path.move(to: pts[0])
            for p in pts.dropFirst() { path.addLine(to: p) }
            f.spine.pulses.append(PulseDraw(
                path: path, from: pts[0], to: pts[6], strength: signal.strength * fade, scale: signal.heard ? 0.85 : 1
            ))
        }

        // A check's light on its way from the button to his eye.
        let accept = k.accept
        if accept.flightStrength > 0.004 {
            var trail = Path()
            trail.move(to: accept.trail.cg)
            trail.addLine(to: accept.flight.cg)
            f.flight = FlightDraw(
                trail: trail, from: accept.trail.cg, to: accept.flight.cg, strength: accept.flightStrength, size: accept.flightSize,
                tint: Self.acceptGreen
            )
        }

        // The arms, with their fingertips on top.
        for arm in k.arms where arm.weight > 0.01 && arm.nodes.count > 3 {
            addArm(arm, u: u, k: k, into: &f)
        }
        for hanger in k.hangers { addHanger(hanger, u: u, time: k.time, into: &f) }
        return f
    }

    /// Where a light at arc `arc` above the neck is, running along fibre `strand` (or the centre line, for a negative one).
    private func spinePoint(_ arc: Double, strand: Int, on spine: SpineDraw, curve: GuideCurve) -> CGPoint {
        guard strand >= 0, strand < spine.fibreLines.count else { return curve.point(arc).cg }
        let line = spine.fibreLines[strand]
        let at = (spine.fibreTop - arc) / spine.fibreStep
        guard line.count > 1, at >= 0, at <= Double(line.count - 1) else { return curve.point(arc).cg }
        let i = min(Int(at), line.count - 2)
        let t = at - Double(i)
        return CGPoint(x: line[i].x + (line[i + 1].x - line[i].x) * t, y: line[i].y + (line[i + 1].y - line[i].y) * t)
    }

    private func hash(_ seed: UInt64, _ i: Int) -> Double {
        unitHash(seed &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(truncatingIfNeeded: i) &* 0xBF58_476D_1CE4_E5B9)
    }

    /// An arm as its strands: a cord near the head that braids and loosens, and splays at the end, where, if it holds
    /// something, the last of it laps over the thing's top edge (in front of it).
    private func addArm(_ arm: ArmKin, u: Double, k: Kin, into f: inout GuideFrame) {
        let curve = ArmCurve(nodes: arm.nodes)
        guard curve.p.count > 3 else { return }
        let M = 5
        let count = curve.p.count
        let held = arm.held
        let weight = sqrt(clamp01(arm.weight))
        let time = k.time
        let seedPhase = Double(arm.seed % 997) * 0.113
        let cordHalf = 0.95 * u
        let midHalf = (1.7 + 2.3 * (1 - held)) * u
        let endHalf = (held > 0.5 ? 5.5 + 2.5 * arm.scale : 7.5) * u
        // Hanging free, the fingers curl in toward him at their ends, the middle ones most.
        let side: Double = arm.port == .right ? 1 : (arm.port == .left ? -1 : 0)
        let curlReach = (1 - held) * 8 * u
        // The tail is narrow (a head's width in thirteen): its arms start as a tight cord, so every strand leaves from inside it.
        let rootHalf = (arm.port == .tail ? 0.7 : 3.0) * u
        let widthBase = 1.05 * (0.7 + 0.3 * u)
        var ends: [(point: V2, direction: V2, j: Int, kappa: Double, width: Double, alpha: Double)] = []
        var lines: [[V2]] = []
        // Where the strands end the grip is on or off (not a switch), so a strand never changes its end's brightness in a step.
        let grip = smooth((held - 0.35) / 0.3)
        for j in 0 ..< M {
            let hj = hash(arm.seed, j)
            let kappa = -1 + 2 * (Double(j) + 0.5 + 0.35 * (hj - 0.5)) / Double(M)
            var line: [V2] = []
            line.reserveCapacity(count)
            for i in 0 ..< count {
                let s = curve.s[i]
                let mid = exp(-pow((s - 0.5) / 0.26, 2))
                let splay = smooth((s - 0.76) / 0.24)
                let root = 1 - smooth(s / 0.15)
                let env = cordHalf + (midHalf - cordHalf) * mid + (endHalf - cordHalf) * splay + rootHalf * root
                let braid = 0.55 * cordHalf * sin(tau * (3.0 * s + Double(j) / Double(M)) + 0.6 * time) * (1 - splay) * (1 - root)
                let wob = noiseA.at(time * 0.45 + seedPhase + Double(j) * 3.7 + s * 2.3)
                    * (0.30 * midHalf * mid + 0.22 * endHalf * splay * (1 - 0.5 * held))
                let hook = smooth((s - 0.74) / 0.26)
                let curl = curlReach * hook * hook * (1 - 0.3 * abs(kappa))
                line.append(curve.p[i] + curve.normal[i] * (kappa * env + braid + wob) + V2(-side * curl, -0.4 * abs(side) * curl))
            }
            var path = Path()
            path.move(to: line[0].cg)
            for i in 1 ..< (count - 1) {
                let m = (line[i] + line[i + 1]) / 2
                path.addQuadCurve(to: m.cg, control: line[i].cg)
            }
            path.addLine(to: line[count - 1].cg)
            let alpha = (0.62 + 0.38 * hash(arm.seed &+ 11, j)) * weight
            let endAlpha = (0.3 + 0.65 * grip) * alpha
            let width = widthBase * (0.7 + 0.6 * hash(arm.seed &+ 23, j))
            f.strands.append(StrandDraw(
                path: path, width: width, from: line[0].cg, to: line[count - 1].cg, startAlpha: 0.72 * alpha, endAlpha: endAlpha, halo: 0
            ))
            ends.append((line[count - 1], curve.tangent[count - 1], j, kappa, width, endAlpha))
            lines.append(line)
        }

        // A check's light runs down the strands of an arm that holds something, and stays in the fingertips.
        let accept = k.accept
        if held > 0.3, accept.thread > 0.01, accept.head > 0.001 {
            let green = Self.acceptGreen
            let a = accept.thread * weight
            for j in 0 ..< M {
                let part = slice(lines[j], along: curve.s, from: accept.tail, to: accept.head)
                guard part.count > 1 else { continue }
                var path = Path()
                path.move(to: part[0].cg)
                for i in 1 ..< (part.count - 1) {
                    path.addQuadCurve(to: ((part[i] + part[i + 1]) / 2).cg, control: part[i].cg)
                }
                path.addLine(to: part[part.count - 1].cg)
                f.strands.append(StrandDraw(
                    path: path, width: ends[j].width * 1.5 + 0.3 * u, from: part[0].cg, to: part[part.count - 1].cg,
                    startAlpha: 0, endAlpha: min(1, 0.95 * a), halo: 0, tint: green, bloom: 0.3 * a
                ))
            }
            if accept.head < 0.999 {
                let lead = slice(lines[M / 2], along: curve.s, from: accept.head, to: accept.head)
                if let point = lead.last {
                    f.glints.append(GlintDraw(point: point.cg, radius: 7 * u, strength: a, tint: green))
                }
            }
        }

        // The fingertips: each strand carries on past the grip, fanned over the thing's face, in front of it.
        guard held > 0.35 else { return }
        let lap = held * arm.item
        guard lap > 0.04 else { return }
        for e in ends {
            let hj = hash(arm.seed &+ 41, e.j)
            let down = V2(0, 1)
            var direction = e.direction * 0.45 + down * 0.55
            direction = direction / max(direction.length, 1e-6)
            let beta = e.kappa * 0.55 + (hj - 0.5) * 0.25
            let cb = cos(beta), sb = sin(beta)
            direction = V2(cb * direction.x - sb * direction.y, sb * direction.x + cb * direction.y)
            // The fingers grip the top edge: they carry on a few points over it, never far over the face, and thin to a hair.
            let length = (3.0 + 2.5 * hj) * u * min(1, 0.35 + arm.scale * 0.65)
            let side = V2(-direction.y, direction.x)
            // It starts where its strand ends, as wide and as bright, so the two are one line; the shade under it begins a little
            // way along, so it never draws a dark edge across the join.
            let start = e.point
            let tipPoint = e.point + direction * length + side * ((hash(arm.seed &+ 53, e.j) - 0.5) * 1.2 * u)
            let control = e.point + direction * (length * 0.5) + side * ((hj - 0.5) * 2.0 * u)
            // A fingertip: a hair that thins to nothing, with a soft shade under it, lying on the thing's face.
            var along: [V2] = []
            for q in 0 ... 7 {
                let t = Double(q) / 7
                let m = 1 - t
                along.append(start * (m * m) + control * (2 * m * t) + tipPoint * (t * t))
            }
            let fade = smooth(lap / 0.25)
            let end = widthBase * 0.25
            let shape = taper(along, from: e.width, to: end)
            f.tips.append(StrandDraw(
                path: shape, width: 0, from: start.cg, to: tipPoint.cg,
                startAlpha: e.alpha * fade, endAlpha: 0.58 * e.alpha * fade, halo: 0.3 * lap * weight, filled: true,
                shade: taper(Array(along.dropFirst(2)), from: lerp(e.width, end, 2.0 / 7), to: end)
            ))
            // A check's light stays in them, and sinks into the thing when it is saved.
            let glow = accept.glow * fade
            if glow > 0.01 {
                let sunk = V2(0, 1) * (accept.sink * 5 * u)
                var lit = shape
                if accept.sink > 0 { lit = lit.applying(CGAffineTransform(translationX: sunk.x, y: sunk.y)) }
                f.tips.append(StrandDraw(
                    path: lit, width: 0, from: (start + sunk).cg, to: (tipPoint + sunk).cg, startAlpha: min(1, glow), endAlpha: min(1, 0.7 * glow),
                    halo: 0, filled: true, tint: Self.acceptGreen
                ))
                f.tipGlints.append(GlintDraw(
                    point: (start + (tipPoint - start) * 0.3 + sunk).cg, radius: (4.5 + 3 * glow) * u, strength: 0.7 * glow,
                    tint: Self.acceptGreen
                ))
            }
        }
    }
}

private let tau = 2 * Double.pi

/// The part of a polyline whose points lie at `along` (0...1, rising) between `a` and `b`, ends cut exactly.
private func slice(_ line: [V2], along s: [Double], from a: Double, to b: Double) -> [V2] {
    func at(_ x: Double) -> V2 {
        guard let hi = s.firstIndex(where: { $0 >= x }) else { return line[line.count - 1] }
        guard hi > 0 else { return line[0] }
        let span = max(s[hi] - s[hi - 1], 1e-9)
        return lerp(line[hi - 1], line[hi], (x - s[hi - 1]) / span)
    }
    var out = [at(a)]
    for i in line.indices where s[i] > a && s[i] < b { out.append(line[i]) }
    out.append(at(b))
    return out
}

/// A polygon around `points` whose width runs from `w0` at the first to `w1` at the last.
private func taper(_ points: [V2], from w0: Double, to w1: Double) -> Path {
    var path = Path()
    GuideBoneArt.ribbon(into: &path, points.map(\.cg)) { CGFloat(0.5 * lerp(w0, w1, Double($0) / Double(points.count - 1))) }
    return path
}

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
    func buildFrame(_ k: Kin) -> GuideFrame {
        var f = GuideFrame()
        f.time = k.time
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
            ripple: k.ripple, trail: k.trail
        )

        // The spine, with its coil wound on.
        var pts = k.nodes
        let lambda = max(0.5, k.coilWave) * H
        let amp = k.coil * 0.16 * H
        for i in pts.indices {
            let arc = abs(pts[i].y - k.pivot.y)
            pts[i].x += amp * ramp(arc, 0.1 * H, 0.9 * H) * sin(tau * arc / lambda - k.coilPhase)
        }
        let curve = GuideCurve(nodes: pts)
        let c = cos(k.roll), s = sin(k.roll)
        func toStage(_ m: V2) -> V2 {
            let local = V2(0, (0.5 - HeadFrame.inset) * H) + m * H
            return k.pivot + V2(c * local.x - s * local.y, s * local.x + c * local.y)
        }
        let eye = toStage(V2(mark.openingCenter))
        let thinkAmp = 0.9 * k.coil
        f.spine = GuideSpineLayout.layout(
            curve: curve, u: u, slide: k.slide, cache: boneCache, top: 0, crown: toStage(V2(0, -0.5)).y,
            twist: { d in thinkAmp * sin(tau * d / lambda - k.coilPhase + .pi / 2) }, eye: eye, fibreSlide: k.flow,
            widen: 1 + 0.35 * k.think
        )
        f.spine.alpha = k.spineAlpha
        f.spine.pulseTint = k.tint
        if k.light > 0.004 {
            f.light = LightFrame(pivot: (k.pivot - V2(0, k.lift)).cg, height: H, strength: k.light)
        }
        if k.farStrength > 0.004, let image = farBody.prepare(now: manual) {
            f.far = FarDraw(image: image, slide: k.far, strength: GuideFarBody.strength * k.farStrength * (1 + 0.3 * k.think))
        }
        for signal in k.signals {
            let length = 30 * u
            var pts: [CGPoint] = []
            for j in 0 ... 6 { pts.append(curve.point(signal.x + length * Double(6 - j) / 6).cg) }
            // The head end is the lowest point; the light dims with the spine toward the top edge.
            let fade = GuideSpineLayout.strength(at: pts[3].y, top: 0, crown: f.spine.crown)
            guard signal.x > 0 else { continue }
            var path = Path()
            path.move(to: pts[0])
            for p in pts.dropFirst() { path.addLine(to: p) }
            f.spine.pulses.append(PulseDraw(path: path, from: pts[0], to: pts[6], strength: signal.y * fade))
        }

        // The arms, with their fingertips on top.
        for arm in k.arms where arm.weight > 0.01 && arm.nodes.count > 3 {
            addArm(arm, u: u, k: k, into: &f)
        }
        return f
    }

    private func hash(_ seed: UInt64, _ i: Int) -> Double {
        var z = seed &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(truncatingIfNeeded: i) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(UInt64(1) << 53)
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
        let rootHalf = 3.0 * u
        let widthBase = 1.05 * (0.7 + 0.3 * u)
        var ends: [(point: V2, direction: V2, j: Int, kappa: Double)] = []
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
            let endAlpha = held > 0.5 ? 0.95 : 0.3
            f.strands.append(StrandDraw(
                path: path, width: widthBase * (0.7 + 0.6 * hash(arm.seed &+ 23, j)), from: line[0].cg, to: line[count - 1].cg,
                startAlpha: 0.72 * alpha, endAlpha: endAlpha * alpha, halo: 0
            ))
            ends.append((line[count - 1], curve.tangent[count - 1], j, kappa))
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
            let length = (10 + 13 * hj) * u * min(1, 0.35 + arm.scale * 0.65)
            let side = V2(-direction.y, direction.x)
            let start = e.point - e.direction * (1.2 * u)
            let tipPoint = e.point + direction * length + side * ((hash(arm.seed &+ 53, e.j) - 0.5) * 3.0 * u)
            let control = e.point + direction * (length * 0.5) + side * ((hj - 0.5) * 6 * u)
            // A fingertip: a hair that thins to nothing, with a soft shade under it, lying on the thing's face.
            var along: [V2] = []
            for q in 0 ... 7 {
                let t = Double(q) / 7
                let m = 1 - t
                along.append(start * (m * m) + control * (2 * m * t) + tipPoint * (t * t))
            }
            let a = lap * weight
            f.tips.append(StrandDraw(
                path: taper(along, from: widthBase * 1.05, to: widthBase * 0.25), width: 0, from: start.cg, to: tipPoint.cg,
                startAlpha: 0.95 * a, endAlpha: 0.55 * a, halo: 0.3 * a, filled: true
            ))
        }
    }
}

private let tau = 2 * Double.pi

/// A polygon around `points` whose width runs from `w0` at the first to `w1` at the last.
private func taper(_ points: [V2], from w0: Double, to w1: Double) -> Path {
    let n = points.count
    var left: [CGPoint] = [], right: [CGPoint] = []
    for i in 0 ..< n {
        let a = points[max(i - 1, 0)], b = points[min(i + 1, n - 1)]
        let d = b - a
        let l = max(d.length, 1e-9)
        let normal = V2(-d.y, d.x) / l
        let half = 0.5 * lerp(w0, w1, Double(i) / Double(n - 1))
        left.append((points[i] + normal * half).cg)
        right.append((points[i] - normal * half).cg)
    }
    var path = Path()
    path.move(to: left[0])
    for p in left.dropFirst() { path.addLine(to: p) }
    for p in right.reversed() { path.addLine(to: p) }
    path.closeSubpath()
    return path
}

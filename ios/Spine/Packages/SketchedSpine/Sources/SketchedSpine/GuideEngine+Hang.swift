import CoreGraphics
import Foundation
import SwiftUI

/// One of the two short strands that hang a held thing from the one above it.
struct Hanger {
    var child: String
    var parent: String
    /// 0: the left one, 1: the right one.
    var side: Int
    var rope: Rope
    var alpha = 0.0
}

struct HangerKin {
    var nodes: [V2]
    var alpha: Double
    var seed: UInt64
}

/// Things that hang from other things: his strands hold only the top card of a stack; the ones under it hang from the one
/// above by two short strands, drawn like his arms but quieter, that follow both as they move.
extension GuideEngine {
    static let hangerNodes = 8

    /// The index of the thing `hold` hangs from, when it hangs from one that he holds: not itself, and not in a ring of things
    /// that hang from each other (his strands hold those, as any other).
    func hangParent(of hold: Guide.Hold) -> Int? {
        guard let parent = hold.hangsFrom, parent != hold.id, let index = holds.firstIndex(where: { $0.hold.id == parent }) else {
            return nil
        }
        var seen: Set<String> = [hold.id]
        var next: String? = parent
        while let id = next {
            if !seen.insert(id).inserted { return nil }
            next = holds.first(where: { $0.hold.id == id })?.hold.hangsFrom
        }
        return index
    }

    /// His strands do not hold a thing that hangs from one he is letting go of; they hold it.
    func isHung(_ hold: HoldState) -> Bool {
        guard let parent = hangParent(of: hold.hold) else { return false }
        return !holds[parent].leaving
    }

    /// Where on a thing (unit) its two strands are: its first and last grips, or, with only one, either side of it.
    static func hangUnits(of hold: Guide.Hold) -> [V2] {
        let grips = hold.grips.map { V2(Double($0.x), Double($0.y)) }
        if grips.count >= 2, let first = grips.first, let last = grips.last { return [first, last] }
        let g = grips.first ?? V2(0.5, 0)
        return [V2(clamp(g.x - 0.2, 0.08, 0.92), g.y), V2(clamp(g.x + 0.2, 0.08, 0.92), g.y)]
    }

    /// Both ends of one of the two strands from `parent` to `child`: a little inside the cards, so no end is ever seen.
    private static func hangEnds(child c: HoldState, parent p: HoldState, side: Int) -> (start: V2, end: V2) {
        let cu = hangUnits(of: c.hold)[side]
        let restX = Double(c.hold.rest.minX) + cu.x * Double(c.hold.rest.width)
        let pu = V2(
            clamp((restX - Double(p.hold.rest.minX)) / max(Double(p.hold.rest.width), 1), 0.08, 0.92),
            1 - 3 / max(Double(p.hold.rest.height), 1)
        )
        return (p.stagePoint(pu), c.stagePoint(V2(cu.x, cu.y + 3 / max(Double(c.hold.rest.height), 1))))
    }

    /// Where a strand between two stacked things starts and ends.
    func ends(_ hanger: Hanger) -> (start: V2, end: V2)? {
        guard let child = holds.first(where: { $0.hold.id == hanger.child }),
              let parent = holds.first(where: { $0.hold.id == hanger.parent })
        else { return nil }
        return Self.hangEnds(child: child, parent: parent, side: hanger.side)
    }

    private static func stableSeed(_ text: String) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 { h = (h ^ UInt64(byte)) &* 0x0000_0100_0000_01B3 }
        return h
    }

    func stepHangers(_ dt: Double) {
        guard placed else { return }
        var wanted: [(child: String, parent: String, side: Int)] = []
        for h in holds where !h.gone {
            if let p = hangParent(of: h.hold) {
                wanted.append((h.hold.id, holds[p].hold.id, 0))
                wanted.append((h.hold.id, holds[p].hold.id, 1))
            }
        }
        if wanted.isEmpty, hangers.isEmpty { return }
        hangers.removeAll { h in !wanted.contains { $0.child == h.child && $0.parent == h.parent && $0.side == h.side } }
        let u = height.x / 90
        let windAmp = 90.0 * swayDial.x * u
        for w in wanted {
            guard let ci = holds.firstIndex(where: { $0.hold.id == w.child }), let pi = holds.firstIndex(where: { $0.hold.id == w.parent })
            else { continue }
            let c = holds[ci], p = holds[pi]
            let (from, tip) = Self.hangEnds(child: c, parent: p, side: w.side)
            let exit = V2(-sin(p.angle.x), cos(p.angle.x))
            let land = V2(-sin(c.angle.x), cos(c.angle.x))
            let index: Int
            if let at = hangers.firstIndex(where: { $0.child == w.child && $0.parent == w.parent && $0.side == w.side }) {
                index = at
            } else {
                var rope = Rope(
                    port: .tail, seed: Self.stableSeed(w.child) &+ UInt64(w.side) &* 7919, isBase: false, count: Self.hangerNodes
                )
                rope.lay(from: from, exit: exit, to: tip, land: land)
                hangers.append(Hanger(child: w.child, parent: w.parent, side: w.side, rope: rope))
                index = hangers.count - 1
            }
            hangers[index].alpha = min(p.opacity, c.opacity)
            if reduceMotion {
                hangers[index].rope.lay(from: from, exit: exit, to: tip, land: land)
            } else {
                hangers[index].rope.step(
                    from: from, exit: exit, to: tip, land: land, pinned: true, u: u, dt: dt, time: time, noise: noiseC,
                    windAmp: windAmp, loose: 0.9
                )
            }
        }
    }

    func hangerKins() -> [HangerKin] {
        hangers.map { HangerKin(nodes: $0.rope.nodes, alpha: $0.alpha, seed: $0.rope.seed) }
    }

    /// A hanger as strands: three hairs close together, thin and quiet, from the thing above to the one below.
    func addHanger(_ h: HangerKin, u: Double, time: Double, into f: inout GuideFrame) {
        let curve = ArmCurve(nodes: h.nodes)
        guard curve.p.count > 3, h.alpha > 0.01 else { return }
        let count = curve.p.count
        let seedPhase = Double(h.seed % 997) * 0.113
        let widthBase = 0.9 * (0.7 + 0.3 * u)
        for j in 0 ..< 3 {
            let kappa = Double(j - 1) * 0.8
            var line: [V2] = []
            line.reserveCapacity(count)
            for i in 0 ..< count {
                let s = curve.s[i]
                let spread = (1.0 + 0.5 * sin(.pi * s)) * u
                let wob = noiseA.at(time * 0.4 + seedPhase + Double(j) * 3.1 + s * 2.1) * 0.35 * u * sin(.pi * s)
                line.append(curve.p[i] + curve.normal[i] * (kappa * spread + wob))
            }
            var path = Path()
            path.move(to: line[0].cg)
            for i in 1 ..< (count - 1) {
                let m = (line[i] + line[i + 1]) / 2
                path.addQuadCurve(to: m.cg, control: line[i].cg)
            }
            path.addLine(to: line[count - 1].cg)
            let alpha = (0.42 + 0.2 * unitHash(h.seed &+ UInt64(j))) * h.alpha
            f.strands.append(StrandDraw(
                path: path, width: widthBase * (0.75 + 0.35 * unitHash(h.seed &+ UInt64(10 + j))), from: line[0].cg,
                to: line[count - 1].cg, startAlpha: alpha, endAlpha: alpha, halo: 0
            ))
        }
    }
}

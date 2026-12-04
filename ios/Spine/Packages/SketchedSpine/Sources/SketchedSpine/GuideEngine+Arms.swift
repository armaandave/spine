import CoreGraphics
import Foundation
import SwiftUI

/// One arm: a rope of sixteen nodes from a port in the head (a wing, or the tail) to what it holds, or, holding nothing,
/// to wherever the mood hangs it. Every node chases a point on a curve from port to tip with its own spring, so the arm
/// trails, whips and settles instead of being a drawn curve; a stretch limit keeps it from reaching farther than it is
/// long.
struct Rope {
    var port: ArmPort
    var seed: UInt64
    /// The two wings' arms are always there; the tail's come and go with what is held.
    var isBase: Bool
    /// Where along the tail an extra arm starts, in mark units.
    var shift = 0.0
    var nodes: [V2]
    var velocities: [V2]
    var targets: [V2]
    var weight = 0.0
    var held = 0.0
    var item = 1.0
    var scale = 1.0
    var bias = 0.0
    var holdID: String?
    var gripIndex = 0
    /// While it is drawn back into him after letting go of what was handed over (`Guide.Hold.handsOver`): the arm as it was at
    /// that moment, each node taken from its port. Empty at every other time.
    var letGoFrom: [V2] = []

    init(port: ArmPort, seed: UInt64, isBase: Bool, count: Int) {
        self.port = port
        self.seed = seed
        self.isBase = isBase
        nodes = [V2](repeating: .zero, count: count)
        velocities = [V2](repeating: .zero, count: count)
        targets = [V2](repeating: .zero, count: count)
    }

    /// Lay the arm along its curve at once, nothing moving.
    mutating func lay(from p0: V2, exit: V2, to tip: V2, land: V2) {
        let n = nodes.count
        let chord = max((tip - p0).length, 8)
        let c1 = p0 + exit * (0.42 * chord)
        let c2 = tip - land * (0.42 * chord)
        for i in 0 ..< n {
            nodes[i] = bezier(p0, c1, c2, tip, Double(i) / Double(n - 1))
            velocities[i] = .zero
        }
    }

    /// Lays the arm along the first `part` (0...1) of the way it had when it let go, from where its port is now. Its end goes
    /// back along the arm's own way, so nothing swings, curls, or sweeps across what is in front of it.
    mutating func draw(back part: Double, from p0: V2) {
        let n = nodes.count
        for i in 0 ..< n {
            let at = Double(i) * part
            let j = min(Int(at), n - 2)
            let f = at - Double(j)
            nodes[i] = p0 + letGoFrom[j] + (letGoFrom[j + 1] - letGoFrom[j]) * f
            velocities[i] = .zero
        }
    }

    /// Something else has moved both of its ends, and it is taken along: each node as far as its place between them has gone.
    /// Nothing of it trails, and whatever it was doing it goes on doing.
    mutating func carry(start: V2, end: V2) {
        let n = nodes.count
        for i in 0 ..< n {
            let f = Double(i) / Double(n - 1)
            nodes[i] += start * (1 - f) + end * f
        }
    }

    /// One step: the nodes chase the curve from `p0` (leaving along `exit`) to `tip` (arriving along `land`).
    mutating func step(
        from p0: V2, exit: V2, to tip: V2, land: V2, pinned: Bool, u: Double, dt: Double, time: Double,
        noise: GuideNoise, windAmp: Double, loose: Double
    ) {
        let n = nodes.count
        let chord = max((tip - p0).length, 8 * u)
        let share = 0.42 * chord
        let c1 = p0 + exit * share
        let c2 = tip - land * share
        var length = 0.0
        var previous = p0
        targets[0] = p0
        for i in 1 ..< n {
            let q = bezier(p0, c1, c2, tip, Double(i) / Double(n - 1))
            targets[i] = q
            length += (q - previous).length
            previous = q
        }
        let maxLength = length / Double(n - 1) * 1.07
        let last = pinned ? n - 2 : n - 1
        let seedPhase = Double(seed % 997) * 0.113
        for i in 1 ... last {
            let f = Double(i) / Double(n - 1)
            let w: Double = (pinned ? 16 - 8 * sin(.pi * f) : 15 - 8 * f) * loose
            let z = pinned ? 0.45 : 0.38
            let gust = windAmp * sin(.pi * f) * (pinned ? 0.85 : 1)
            let wind = V2(
                noise.at(time * 0.55 + seedPhase + f * 1.9),
                0.3 * noise.at(time * 0.43 + seedPhase * 1.7 + f * 1.3 + 40)
            ) * gust
            let a = (targets[i] - nodes[i]) * (w * w) - velocities[i] * (2 * z * w) + wind
            velocities[i] += a * dt
            nodes[i] += velocities[i] * dt
        }
        nodes[0] = p0
        velocities[0] = .zero
        if pinned {
            nodes[n - 1] = tip
            velocities[n - 1] = .zero
        }
        // It cannot be pulled longer than it is.
        for _ in 0 ..< 2 {
            for i in 0 ..< (n - 1) {
                let d = nodes[i + 1] - nodes[i]
                let l = d.length
                guard l > maxLength else { continue }
                let correction = d * ((l - maxLength) / l)
                let wa: Double = i == 0 ? 0 : 1
                let wb: Double = (pinned && i + 1 == n - 1) ? 0 : 1
                let sum = wa + wb
                guard sum > 0 else { continue }
                nodes[i] += correction * (wa / sum)
                nodes[i + 1] -= correction * (wb / sum)
            }
        }
    }
}

/// One thing he holds: where it is (springs on its offset, angle and scale from where it hangs), and what stage of
/// arriving or leaving it is in.
struct HoldState {
    enum Phase { case entering, held, leaving }

    var hold: Guide.Hold
    var phase = Phase.entering
    var clock = 0.0
    var delay = 0.0
    var leaveClock = 0.0
    var offset: Spring2
    var angle = Spring(0)
    var scale = Spring(0.4)
    var opacity = 0.0
    /// The stage point the thing's anchor starts from when it is brought out, and goes back to.
    var tuck: V2
    var tuckAngle = 0.0
    var settled = false
    var gone = false
    /// Until when (on its own clock) it counts as moving after a change of place it follows, so the strands that hold it are
    /// drawn every frame for as long as that goes on.
    var followUntil = 0.0
    /// Where on the thing (unit) it hangs from: the middle of its grips.
    var anchorUnit: V2
    /// It was let go of because it has been handed over (`Guide.Hold.handsOver`): it stays where it is drawn, and the strand
    /// that held it is drawn back into him over `drawnBack` seconds, which is also about how long it is kept.
    var handedOver = false

    /// It was let go of and hangs from a thing he keeps: it is not taken back under him, across that one, but fades where it is.
    var fadesInPlace = false

    /// How long the strand of a thing handed over takes to be drawn back into him.
    static let drawnBack = 0.25

    var leaving: Bool { phase == .leaving }

    init(hold: Guide.Hold, tuck: V2, delay: Double, tuckAngle: Double, reduce: Bool) {
        self.hold = hold
        self.tuck = tuck
        self.delay = delay
        self.tuckAngle = tuckAngle
        let n = Double(max(hold.grips.count, 1))
        anchorUnit = V2(
            hold.grips.reduce(0) { $0 + Double($1.x) } / n, hold.grips.reduce(0) { $0 + Double($1.y) } / n
        )
        offset = Spring2(.zero)
        let a = anchorStage
        if reduce {
            offset = Spring2(.zero)
            angle = Spring(0)
            scale = Spring(1)
        } else {
            offset = Spring2(tuck - a)
            angle = Spring(tuckAngle)
            scale = Spring(0.4)
        }
    }

    var anchorStage: V2 {
        V2(
            Double(hold.rest.minX) + anchorUnit.x * Double(hold.rest.width),
            Double(hold.rest.minY) + anchorUnit.y * Double(hold.rest.height)
        )
    }

    /// Where grip `index` is now: on the thing, turned and scaled about the anchor, then moved.
    func gripStage(_ index: Int) -> V2 {
        let g = hold.grips[min(max(index, 0), hold.grips.count - 1)]
        return stagePoint(V2(Double(g.x), Double(g.y)))
    }

    /// Where the point `unit` of the thing (0...1 across and down it) is now: turned and scaled about the anchor, then moved.
    func stagePoint(_ unit: V2) -> V2 {
        let p = V2(
            Double(hold.rest.minX) + unit.x * Double(hold.rest.width),
            Double(hold.rest.minY) + unit.y * Double(hold.rest.height)
        )
        let a = anchorStage
        let d = (p - a) * scale.x
        let c = cos(angle.x), s = sin(angle.x)
        return a + V2(c * d.x - s * d.y, s * d.x + c * d.y) + offset.x
    }

    mutating func snapToRest() {
        offset.set(.zero)
        angle.set(0)
        scale.set(1)
        if phase != .leaving { opacity = max(opacity, phase == .held ? 1 : opacity) }
    }

    mutating func beginLeaving(tuckAngle: Double, handedOver: Bool = false) {
        guard phase != .leaving else { return }
        phase = .leaving
        leaveClock = 0
        self.tuckAngle = tuckAngle
        self.handedOver = handedOver
        settled = false
    }

    /// The stage changed what it knows of this thing (its place, say): it stays where it is and glides to the new place, or,
    /// with Reduce Motion, is at the new place at once. Returns how far its offset grew to keep it where it was.
    mutating func update(_ new: Guide.Hold, reduce: Bool) -> V2 {
        let before = anchorStage
        // A thing whose place has changed is moving again, so its view ticks from the first frame it is laid out at the new place.
        if hold != new { settled = false }
        hold = new
        let n = Double(max(new.grips.count, 1))
        anchorUnit = V2(
            new.grips.reduce(0) { $0 + Double($1.x) } / n, new.grips.reduce(0) { $0 + Double($1.y) } / n
        )
        // A thing that follows is moved by something else: it is where it is told, and nothing is sprung.
        let shift = reduce || new.follows ? .zero : before - anchorStage
        if new.follows { followUntil = clock + 0.25 }
        offset.x += shift
        if phase == .leaving {
            phase = .held
            handedOver = false
            fadesInPlace = false
            settled = false
        }
        return shift
    }

    private mutating func swing(to target: Double, ax: Double, dt: Double, omega: Double = 6.3, zeta: Double = 0.32) {
        let a = -omega * omega * (angle.x - target) - 2 * zeta * omega * angle.v + 0.0016 * ax
        angle.v += a * dt
        angle.x += angle.v * dt
        angle.x = clamp(angle.x, -0.45, 0.45)
    }

    mutating func step(dt: Double, reduce: Bool, lift: Double) {
        clock += dt
        let tuckOffset = tuck - anchorStage
        let velocityBefore = offset.v
        settled = false
        switch phase {
        case .entering where reduce:
            opacity = min(1, opacity + dt / 0.3)
            offset.set(.zero); angle.set(0); scale.set(1)
            if opacity >= 1 { phase = .held }
        case .entering where clock < delay - 0.09:
            // Waiting its turn, folded under him.
            offset.set(tuckOffset); angle.set(tuckAngle); scale.set(0.4)
        case .entering where clock < delay:
            // The whip draws back: the hidden thing is pulled up toward him, and the arm with it.
            offset.step(to: tuckOffset + V2(0, -lift), omega: 22, zeta: 0.7, dt: dt)
            scale.set(0.4); angle.set(tuckAngle)
        case .entering, .held:
            offset.step(to: .zero, omega: 12, zeta: 0.66, dt: dt)
            scale.step(to: 1, omega: 11, zeta: 0.7, dt: dt)
            let ax = (offset.v.x - velocityBefore.x) / dt
            swing(to: 0, ax: ax, dt: dt)
            if phase == .entering {
                if clock > delay + 0.012 { opacity = min(1, opacity + dt / 0.1) }
                if clock > delay + 0.3 { phase = .held }
            } else if opacity < 1 {
                opacity = min(1, opacity + dt / 0.1)
            }
            if phase == .held, opacity >= 1, clock >= followUntil, offset.x.length < 0.03, offset.v.length < 0.06,
               abs(angle.x) < 3e-4, abs(angle.v) < 2e-3, abs(scale.x - 1) < 5e-4, abs(scale.v) < 2e-3 {
                offset.set(.zero); angle.set(0); scale.set(1)
                settled = true
            }
        case .leaving where handedOver:
            // Its place is where another thing takes over: it does not tuck, turn or fade, it carries on to the place it was
            // being carried to, and it is gone once the strand that held it is back in him.
            leaveClock += dt
            if reduce {
                offset.set(.zero); angle.set(0); scale.set(1)
            } else {
                offset.step(to: .zero, omega: 12, zeta: 0.66, dt: dt)
                scale.step(to: 1, omega: 11, zeta: 0.7, dt: dt)
                swing(to: 0, ax: (offset.v.x - velocityBefore.x) / dt, dt: dt)
            }
            if leaveClock > Self.drawnBack + 0.05 { gone = true }
        case .leaving:
            leaveClock += dt
            if reduce || fadesInPlace {
                opacity -= dt / 0.2
            } else {
                offset.step(to: tuckOffset, omega: 17, zeta: 0.9, dt: dt)
                scale.step(to: 0.4, omega: 17, zeta: 0.9, dt: dt)
                swing(to: tuckAngle, ax: 0, dt: dt, omega: 14, zeta: 0.8)
                if leaveClock > 0.04 { opacity -= dt / 0.2 }
            }
            if opacity <= 0 || leaveClock > 0.34 { gone = true }
        }
        if phase == .held, reduce, opacity >= 1, clock >= followUntil { settled = true }
    }

    func pose() -> Guide.Pose {
        Guide.Pose(
            offset: CGSize(width: offset.x.x, height: offset.x.y), angle: .radians(angle.x), scale: CGFloat(scale.x),
            opacity: opacity, anchor: UnitPoint(x: anchorUnit.x, y: anchorUnit.y), isLeaving: leaving
        )
    }
}

extension GuideEngine {
    // MARK: The head's own space

    @inline(__always)
    func headPoint(_ m: V2) -> V2 {
        let H = height.x
        let local = V2(0, (0.5 - HeadFrame.inset) * H) + m * H
        let c = cos(roll.x), s = sin(roll.x)
        return pivotOut + V2(c * local.x - s * local.y, s * local.x + c * local.y)
    }

    @inline(__always)
    func headDirection(_ d: V2) -> V2 {
        let c = cos(roll.x), s = sin(roll.x)
        return V2(c * d.x - s * d.y, s * d.x + c * d.y)
    }

    /// Where an arm leaves the head, and the way it leaves.
    func portOf(_ rope: Rope) -> (point: V2, exit: V2) {
        switch rope.port {
        case .left:
            return (headPoint(V2(mark.leftPort)), headDirection(V2(cos(2.23), sin(2.23))))
        case .right:
            return (headPoint(V2(mark.rightPort)), headDirection(V2(cos(0.92), sin(0.92))))
        case .tail:
            return (headPoint(V2(mark.tailRoot) + V2(rope.shift, 0)), headDirection(V2(0, 1)))
        }
    }

    // MARK: Arms

    func resetArms() {
        ropes = [
            Rope(port: .left, seed: 101, isBase: true, count: Self.armNodes),
            Rope(port: .right, seed: 202, isBase: true, count: Self.armNodes),
        ]
        for r in ropes.indices {
            let (p0, exit) = portOf(ropes[r])
            let (tip, land) = idleTip(ropes[r], p0: p0)
            ropes[r].lay(from: p0, exit: exit, to: tip, land: land)
            ropes[r].weight = 1
        }
    }

    /// Where an arm that holds nothing hangs its tip, and which way it arrives.
    func idleTip(_ rope: Rope, p0: V2) -> (tip: V2, land: V2) {
        let H = height.x
        let side: Double = rope.port == .right ? 1 : (rope.port == .left ? -1 : 0)
        let seed = Double(rope.seed % 100) * 0.37
        // A spare arm (the tail's) with nothing to hold is drawn back in under him, not hung out.
        if !rope.isBase { return (p0 + V2(0, 0.14 * H), V2(0, 1)) }
        let hang = p0 + V2(side * 0.07 * H, 0.98 * H)
        switch spec.arms {
        case .hang:
            // A puppet's: the arm leaves outward, falls, and the forearm comes in, so the hands hang nearer him than his
            // wings are (and the fingers, drawn with the arm, curl in a little more).
            return (p0 + V2(-side * 0.01 * H, H), V2(-side * 0.3, 1))
        case .ready:
            return (p0 + V2(side * 0.46 * H, 0.70 * H), V2(-side * 0.3, 1))
        case .knit:
            let c = headPoint(V2(mark.tailPort)) + V2(0, 0.30 * H)
            let sgn = -side
            // With Reduce Motion the hands simply rest joined in front of him.
            let ph = reduceMotion ? (rope.port == .left ? 0 : Double.pi) : knitPhase + (rope.port == .left ? 0 : 1.1)
            return (c + V2(sgn * 0.27 * H * sin(ph), 0.06 * H * cos(2 * ph)), V2(0, 1))
        case .gesture:
            if reduceMotion { return (hang, V2(side * 0.10, 1)) }
            let g = V2(noiseA.fbm(time * 0.7 + seed), noiseB.fbm(time * 0.6 + seed + 5))
            let lift = V2(side * 0.10 * H, -0.12 * H) * pulseLevel
            return (hang + V2(g.x * 0.14 * H, g.y * 0.08 * H) + lift, V2(side * 0.10, 1))
        }
    }

    func stepArms(_ dt: Double) {
        guard placed else { return }
        let H = height.x
        let u = H / 90
        knitPhase += dt * (6.4 + 1.6 * ramp(thinkT, 3, 9))
        var appear = 1.0
        if appearT >= 0 {
            appear = reduceMotion ? pow(smooth(appearT / 0.55), 2) : (entrance == .full ? ramp(appearT, 0.55, 1.0) : ramp(appearT, 0.1, 0.3))
        }
        let windAmp = 380.0 * swayDial.x * u
        for r in ropes.indices {
            let (p0, exit) = portOf(ropes[r])
            var tip = V2.zero
            var land = V2(0, 1)
            var pinned = false
            var flying = false
            let holdIndex = ropes[r].holdID.flatMap { id in holds.firstIndex { $0.hold.id == id } }
            if let hi = holdIndex, holds[hi].handedOver, !ropes[r].isBase {
                // What it held has been handed over: it lets go and is drawn back up into him. (A wing that was left with
                // nothing goes to where it hangs, as it does for anything else it lets go of.)
                drawBack(r, from: p0, clock: holds[hi].leaveClock, dt: dt)
                continue
            }
            if !ropes[r].letGoFrom.isEmpty { ropes[r].letGoFrom = [] }
            if let hi = holdIndex, !holds[hi].handedOver {
                let hs = holds[hi]
                tip = hs.gripStage(ropes[r].gripIndex)
                tip.x += ropes[r].bias * 3.2 * u
                pinned = true
                // The fingertips follow what it holds, and, once it is gone, fade out on what it last was.
                ropes[r].item = hs.opacity
                ropes[r].scale = hs.scale.x
                flying = hs.phase != .held
            } else {
                (tip, land) = idleTip(ropes[r], p0: p0)
            }
            let wantHeld = pinned && ropes[r].item > 0.25 ? 1.0 : 0.0
            ropes[r].held += (wantHeld - ropes[r].held) * min(1, dt * 12)
            var weightTarget = 0.0
            if ropes[r].isBase { weightTarget = appear }
            if pinned { weightTarget = max(weightTarget, 1) }
            ropes[r].weight += (weightTarget - ropes[r].weight) * min(1, dt / (weightTarget > 0 || ropes[r].isBase ? 0.09 : 0.04))
            guard ropes[r].weight > 0.002 || pinned else {
                ropes[r].lay(from: p0, exit: exit, to: tip, land: land)
                continue
            }
            if reduceMotion {
                // No flights: an arm is always exactly on its curve, and it fades in with what it holds.
                ropes[r].lay(from: p0, exit: exit, to: tip, land: land)
                continue
            }
            ropes[r].step(
                from: p0, exit: exit, to: tip, land: land, pinned: pinned, u: u, dt: dt, time: time, noise: noiseC,
                windAmp: windAmp, loose: flying ? 0.8 : 1
            )
        }
        ropes.removeAll { !$0.isBase && $0.holdID == nil && $0.weight < 0.01 }
    }

    /// A spare arm whose thing has been handed over (`Guide.Hold.handsOver`) lets go: its fingers open (it holds nothing),
    /// and, `clock` seconds after, it is drawn straight back up into him along the way it had, the last of it fading as it
    /// goes in. Nothing moves it but this: no tuck, no swing, nothing to curl it. With Reduce Motion it stays where it is and
    /// fades.
    private func drawBack(_ r: Int, from p0: V2, clock: Double, dt: Double) {
        if ropes[r].letGoFrom.isEmpty { ropes[r].letGoFrom = ropes[r].nodes.map { $0 - p0 } }
        let done = clamp01(clock / HoldState.drawnBack)
        let fadeFrom = reduceMotion ? 0.0 : 0.6
        ropes[r].draw(back: reduceMotion ? 1 : 1 - smooth(done), from: p0)
        ropes[r].weight = min(ropes[r].weight, 1 - smooth((done - fadeFrom) / (1 - fadeFrom)))
        ropes[r].held += (0 - ropes[r].held) * min(1, dt * 12)
        // The fingertips lift off with the fingers, not at the step where they stop being drawn.
        ropes[r].item = max(0, ropes[r].item - dt / 0.08)
        if done >= 1 {
            ropes[r].holdID = nil
            ropes[r].letGoFrom = []
            ropes[r].weight = 0
        }
    }

    // MARK: What he holds

    func hold(_ given: [Guide.Hold]) {
        if given == activeHolds { return }
        activeHolds = given
        // A thing that has been handed over is let go of the moment it says so, though the stage may list it for a moment
        // longer (its view is still there, under what took its place). It is never taken for something new.
        let list = given.filter { !$0.handsOver }
        let handedOver = Set(given.filter(\.handsOver).map(\.id))
        let ids = Set(list.map(\.id))
        var kept = ids
        for i in holds.indices where !ids.contains(holds[i].hold.id) && !holds[i].leaving {
            holds[i].beginLeaving(tuckAngle: rng.range(-0.3, 0.3), handedOver: handedOver.contains(holds[i].hold.id))
            if let above = holds[i].hold.hangsFrom, kept.contains(above) {
                holds[i].fadesInPlace = true
                kept.insert(holds[i].hold.id)
            }
        }
        var order: [String] = []
        var fresh = 0
        /// What he has in his hands, and what joins it.
        var inHand = Set(holds.filter { $0.phase == .held }.map(\.hold.id))
        defer {
            // He winds up and throws: up as the arms draw back, then forward and down as they let go.
            if fresh > 0, !reduceMotion {
                dip.v -= 1.5
                kicks.append((time + 0.06, 3.4))
            }
        }
        for h in list {
            order.append(h.id)
            if let i = holds.firstIndex(where: { $0.hold.id == h.id }) {
                let shift = holds[i].update(h, reduce: reduceMotion)
                if shift != .zero {
                    // The last two steps, which pose() draws a blend of, still have it where it was: move them with it.
                    prevKin.shiftHold(h.id, by: shift)
                    kin.shiftHold(h.id, by: shift)
                    blended = nil
                    cached = nil
                }
            } else if let above = h.hangsFrom, inHand.contains(above), let from = holds.first(where: { $0.hold.id == above }) {
                // One more for a stack he holds: it drops out from under the one it hangs from, not from him and across them all.
                var joined = HoldState(hold: h, tuck: from.stagePoint(V2(0.5, 1)), delay: 0, tuckAngle: 0, reduce: reduceMotion)
                joined.scale.set(1)
                holds.append(joined)
                inHand.insert(h.id)
            } else {
                let spread = (Double(fresh) - Double(list.count - 1) / 2) * 0.10 * height.x
                let tuck = headPoint(V2(mark.tailPort)) + V2(spread, 0.22 * height.x)
                holds.append(HoldState(
                    hold: h, tuck: tuck, delay: 0.06 + 0.07 * Double(fresh), tuckAngle: rng.range(-0.25, 0.25),
                    reduce: reduceMotion
                ))
                fresh += 1
            }
        }
        for h in holds where h.leaving && !order.contains(h.hold.id) { order.append(h.hold.id) }
        holdOrder = order
        assignGrips()
    }

    /// He and what he holds are moved by something else, a frame at a time: his arms, and the strands between stacked things, are
    /// taken along with their ends.
    func carry(centre: V2, height h: Double, holds list: [Guide.Hold]?) {
        let sway = pivotOut - pivot.x
        let arms = ropes
        let armEnds = arms.map(ends)
        let hangerEnds = hangers.map(ends)
        place(centre: centre, height: h, animated: false)
        // A place leaves out how he sways, which is not a way his arms have gone.
        pivotOut = pivot.x + sway
        if let list { hold(list) }
        for r in arms.indices where ropes[r].holdID == arms[r].holdID && ropes[r].gripIndex == arms[r].gripIndex {
            guard let before = armEnds[r], let now = ends(ropes[r]) else { continue }
            ropes[r].carry(start: now.start - before.start, end: now.end - before.end)
        }
        for s in hangers.indices {
            guard let before = hangerEnds[s], let now = ends(hangers[s]) else { continue }
            hangers[s].rope.carry(start: now.start - before.start, end: now.end - before.end)
        }
        // What is drawn is what the last two steps left, and this frame's are done.
        kin = makeKin()
        prevKin = kin
        blended = nil
        cached = nil
    }

    /// Where an arm that holds something leaves him, and where it holds it.
    private func ends(_ rope: Rope) -> (start: V2, end: V2)? {
        guard let held = holds.first(where: { $0.hold.id == rope.holdID }), !held.leaving else { return nil }
        return (portOf(rope).point, held.gripStage(rope.gripIndex))
    }

    /// Which arm holds which grip: the leftmost with the left wing, the rightmost with the right, the ones between with the
    /// tail; one grip alone is held by both wings.
    func assignGrips() {
        struct Grip { var id: String; var index: Int; var x: Double }
        var grips: [Grip] = []
        for h in holds where !h.leaving && !isHung(h) {
            for (i, g) in h.hold.grips.enumerated() {
                grips.append(Grip(id: h.hold.id, index: i, x: Double(h.hold.rest.minX + g.x * h.hold.rest.width)))
            }
        }
        grips.sort { $0.x < $1.x }
        let leavingIDs = Set(holds.filter(\.leaving).map(\.hold.id))
        for r in ropes.indices {
            if let id = ropes[r].holdID, leavingIDs.contains(id) { continue }
            ropes[r].holdID = nil
            ropes[r].bias = 0
        }
        func give(_ r: Int, _ g: Grip, bias: Double = 0) {
            ropes[r].holdID = g.id
            ropes[r].gripIndex = g.index
            ropes[r].bias = bias
        }
        guard !grips.isEmpty else { return }
        if grips.count == 1 {
            give(0, grips[0], bias: -1)
            give(1, grips[0], bias: 1)
            return
        }
        give(0, grips[0])
        give(1, grips[grips.count - 1])
        if grips.count > 2 {
            for j in 1 ..< (grips.count - 1) {
                let r = 2 + (j - 1)
                while ropes.count <= r {
                    let k = ropes.count - 2
                    var rope = Rope(port: .tail, seed: UInt64(300 + 17 * k), isBase: false, count: Self.armNodes)
                    rope.shift = k % 2 == 0 ? 0 : (k % 4 == 1 ? 0.012 : -0.012)
                    let (p0, exit) = portOf(rope)
                    rope.lay(from: p0, exit: exit, to: p0 + V2(0, 12), land: V2(0, 1))
                    ropes.append(rope)
                }
                give(r, grips[j])
            }
        }
    }

    func stepHolds(_ dt: Double) {
        guard !holds.isEmpty else { return }
        let lift = 0.18 * height.x
        var removed = false
        var i = 0
        while i < holds.count {
            holds[i].step(dt: dt, reduce: reduceMotion, lift: lift)
            if holds[i].gone {
                let id = holds[i].hold.id
                holds.remove(at: i)
                holdOrder.removeAll { $0 == id }
                removed = true
            } else {
                i += 1
            }
        }
        if removed {
            for r in ropes.indices {
                if let id = ropes[r].holdID, !holds.contains(where: { $0.hold.id == id }) { ropes[r].holdID = nil }
            }
        }
    }

    // MARK: Poses

    func pose(_ id: String) -> Guide.Pose {
        if let h = currentBlend().holds.first(where: { $0.id == id }) {
            return Guide.Pose(
                offset: CGSize(width: h.offset.x, height: h.offset.y), angle: .radians(h.angle), scale: CGFloat(h.scale),
                opacity: h.opacity, anchor: UnitPoint(x: h.unit.x, y: h.unit.y), isLeaving: h.leaving
            )
        }
        if let h = holds.first(where: { $0.hold.id == id }) { return h.pose() }
        return .gone
    }
}

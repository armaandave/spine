import CoreGraphics
import Foundation

/// A light on the spine. Thinking's come down toward his head, faster as they near it; a typed letter's (`heard`) come down
/// faster still, along a strand of their own; a deleted one's go the other way, from his eye up and off the top.
struct Signal {
    /// How far above the neck it is (below 0: on its way through his head, to the eye).
    var d: Double
    var strength: Double
    /// How fast it goes, as a multiple of a thinking light's.
    var speed = 1.0
    /// Which of the nine fibres it runs along (-1: the spine's centre line).
    var strand = -1
    var heard = false
    var up = false
}

struct SignalKin {
    var d: Double
    var strength: Double
    var strand: Int
    var heard: Bool
    var up: Bool
}

/// The spine as a long taut string, hung from far above the top of the screen to the neck: a damped wave medium whose two
/// ends are held (the neck follows the head, the top follows the head's x slowly), so a push at the head runs up the
/// spine, comes back, and dies; the wind along it keeps idle from ever being still. The coil is added on top when the
/// frame is built.
extension GuideEngine {
    /// How fast a wave runs along the chain, squared, in nodes a second: one crosses the whole spine in about half a second.
    static let waveKappa = 5500.0
    /// Viscous damping between neighbours: ripples die at once, the long swing lasts.
    static let waveNu = 22.0
    static let waveDamp = 1.1
    /// Where the bones rest along the spine: a little toward the head, so the nearest one comes out from behind the crown.
    nonisolated static let restSlide = 0.3
    /// The spine is heavy: in the upper half of what shows it never leans more than `leanSlope` (rise over run), it stays within
    /// a cone of `coneSlope` about straight above the neck, and at the screen's top edge it is never more than `topReach`
    /// points to the side of it.
    static let leanReach = 0.1
    static let leanSlope = 0.21
    static let coneSlope = 0.3
    static let topReach = 14.0

    func spineTop() -> Double { min(-60, pivotOut.y - 140) }

    func resetSpine() {
        let n = Self.nodeCount
        spineX = [Double](repeating: pivotOut.x, count: n)
        spineV = [Double](repeating: 0, count: n)
        spineA = [Double](repeating: 0, count: n)
        nodes = [V2](repeating: .zero, count: n)
        let topY = spineTop()
        for i in 0 ..< n {
            nodes[i] = V2(pivotOut.x, lerp(pivotOut.y, topY, Double(i) / Double(n - 1)))
        }
    }

    /// How far a light has to go on from the top of his head to reach his eye (it carries on through the bone, as warmth).
    func signalCarry() -> Double { (0.5 - HeadFrame.inset + Double(mark.openingCenter.y)) * height.x }

    /// Lights come down the spine toward his head while he thinks (never with Reduce Motion), faster as they near it; each one
    /// is carried on through his head to the eye, and where it arrives the eye flickers.
    func stepSignals(_ dt: Double) {
        if mood == .thinking, !reduceMotion, thinkDial.x > 0.04, time >= nextSignal, appearT < 0 {
            let escalate = ramp(thinkT, 3.0, 9.0)
            // The first ones start in the clear, below the fade, so the first of them is seen at once.
            let reach = max(60, pivotOut.y - 4)
            signals.append(Signal(d: reach * (thinkT < 1 ? rng.range(0.45, 0.65) : rng.range(0.5, 1)), strength: rng.range(0.7, 1)))
            nextSignal = time + rng.range(0.3, 0.62) / (1 + 0.7 * escalate)
        }
        guard !signals.isEmpty else { return }
        let reach = max(60, pivotOut.y - 4)
        let carry = signalCarry()
        var i = 0
        while i < signals.count {
            let near = 1 - clamp01(signals[i].d / reach)
            if signals[i].up {
                // A deleted letter's light leaves the eye fast, slows as it climbs, and is gone off the top.
                signals[i].d += (170 + 130 * near) * signals[i].speed * dt
                if signals[i].d > reach * 1.05 { signals.remove(at: i) } else { i += 1 }
                continue
            }
            signals[i].d -= (120 + 170 * near) * signals[i].speed * dt
            if signals[i].d <= -carry {
                // A letter's is a small thing to the eye: it only stirs it.
                pulseLevel = max(pulseLevel, (signals[i].heard ? 0.14 : 0.5) * signals[i].strength)
                signals.remove(at: i)
            } else {
                i += 1
            }
        }
    }

    /// How many typed lights may be alive at once, and how much brighter he is for words coming.
    static let hearCap = 6
    static let hearBrightness = 0.1

    /// He hears a letter typed (or deleted): a little brighter, and, unless Reduce Motion is on, a small light on one of the
    /// spine's strands. The rain of fast typing is as many as `hearCap` of them at once, started from different heights at
    /// different speeds so that they arrive one after another and never together.
    func hear(deleted: Bool) {
        guard placed, hasAppeared, appearT < 0 else { return }
        hearGlow = min(1, hearGlow + (deleted ? 0.12 : 0.2))
        guard !reduceMotion, signals.filter(\.heard).count < Self.hearCap else { return }
        let strand = Int(rng.next() * Double(HomeSpine.fibres.count)) % max(HomeSpine.fibres.count, 1)
        if deleted {
            signals.append(Signal(
                d: -signalCarry(), strength: rng.range(0.55, 0.8), speed: rng.range(0.85, 1.2), strand: strand, heard: true, up: true
            ))
            return
        }
        let reach = max(60, pivotOut.y - 4)
        // Not on top of one that is already on its way: the new one starts where its arrival will not be at the same moment.
        var d = reach * rng.range(0.5, 1.0)
        for _ in 0 ..< 4 {
            if signals.allSatisfy({ $0.up || abs($0.d - d) > 0.1 * reach }) { break }
            d = reach * rng.range(0.5, 1.0)
        }
        signals.append(Signal(d: d, strength: rng.range(0.6, 0.95), speed: rng.range(1.7, 2.5), strand: strand, heard: true))
    }

    func stepSpine(_ dt: Double) {
        let n = Self.nodeCount
        let H = height.x
        let sway = swayDial.x
        let topY = spineTop()
        let topX = anchorX.x
        // The ends are held.
        spineX[0] = pivotOut.x
        spineV[0] = pivotVelocity.x
        spineX[n - 1] = topX
        spineV[n - 1] = anchorX.v
        let kappa = Self.waveKappa, nu = Self.waveNu, damp = Self.waveDamp
        // The wind: slow lumps of sideways push that travel down the spine.
        let windAmp = 150.0 * sway * (H / 90)
        for i in 1 ..< (n - 1) {
            let f = Double(i) / Double(n - 1)
            let lap = spineX[i + 1] - 2 * spineX[i] + spineX[i - 1]
            let lapV = spineV[i + 1] - 2 * spineV[i] + spineV[i - 1]
            let wind = noiseC.fbm(time * 0.32 - f * 2.4) * pow(sin(.pi * f), 0.7) * windAmp
            spineA[i] = kappa * lap + nu * lapV - damp * spineV[i] + wind
        }
        for i in 1 ..< (n - 1) {
            spineV[i] += spineA[i] * dt
            spineX[i] += spineV[i] * dt
        }
        for i in 0 ..< n {
            nodes[i] = V2(spineX[i], lerp(pivotOut.y, topY, Double(i) / Double(n - 1)))
        }
        // The bones slide back to where they belong; the coil and the fibres turn.
        slide.step(to: Self.restSlide, omega: 2.6, zeta: 0.85, dt: dt)
        coilPhase += rateDial.x * dt
        flowPhase += dt * (1.2 + 15 * thinkDial.x)
    }

    /// The far body is for the dark of his thinking and nothing else: it comes up over `riseSeconds` once he has been thinking
    /// for `thinkingDelay`, never with anything in his hands (the stage is not empty then) and never at rest, and goes in
    /// `fallSeconds` the moment he stops, or is switched off. It slides slowly (a bone's length in about twelve seconds)
    /// and, while he thinks, about four times as fast, as if he were moving his weight in the dark. With Reduce Motion it
    /// comes and goes the same and does not move.
    func stepFarBody(_ dt: Double) {
        let thinking = showsFarBody && mood == .thinking && (appearT < 0 || appearT > 0.9)
        // The bones' images are made as soon as he starts to think, so they are there when the body comes up.
        if thinking { _ = farBody.prepare(now: manual) }
        let wanted = thinking && thinkT >= GuideFarBody.thinkingDelay && holds.isEmpty
        farFade = clamp01(farFade + (wanted ? dt / GuideFarBody.riseSeconds : -dt / GuideFarBody.fallSeconds))
        if !reduceMotion { farSlide += farBody.idleRate * (1 + 3.5 * thinkDial.x) * dt }
    }
}

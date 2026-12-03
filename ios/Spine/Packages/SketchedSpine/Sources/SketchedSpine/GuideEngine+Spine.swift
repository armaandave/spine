import CoreGraphics
import Foundation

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
            signals.append((d: reach * (thinkT < 1 ? rng.range(0.45, 0.65) : rng.range(0.5, 1)), strength: rng.range(0.7, 1)))
            nextSignal = time + rng.range(0.3, 0.62) / (1 + 0.7 * escalate)
        }
        guard !signals.isEmpty else { return }
        let reach = max(60, pivotOut.y - 4)
        let carry = signalCarry()
        var i = 0
        while i < signals.count {
            let near = 1 - clamp01(signals[i].d / reach)
            signals[i].d -= (120 + 170 * near) * dt
            if signals[i].d <= -carry {
                pulseLevel = max(pulseLevel, 0.5 * signals[i].strength)
                signals.remove(at: i)
            } else {
                i += 1
            }
        }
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

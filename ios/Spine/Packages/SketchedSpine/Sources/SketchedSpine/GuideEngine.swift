import CoreGraphics
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

typealias V3 = SIMD3<Double>

/// What a mood asks of the body. Every number eases toward it (`GuideEngine.stepDials`), so he never snaps between moods.
struct MoodSpec {
    enum Arms { case hang, ready, knit, gesture }

    var open = 1.0
    var intensity = 0.72
    var size = 1.0
    var narrow = 0.0
    /// Head roll in radians, how far he leans down (in heads) and the head's scale.
    var tilt = 0.0
    var lean = 0.0
    var scale = 1.0
    /// The spine's coil: how far it winds (heads), how fast it turns (radians a second) and how long one turn is (heads).
    var coil = 0.25
    var coilRate = 0.3
    var coilWave = 3.2
    var orbit = 0.0
    var sway = 1.0
    var glance = 1.0
    var tint = V3(1.0, 0.80, 0.42)
    var arms = Arms.hang
    var think = 0.0

    static func of(_ mood: Guide.Mood) -> MoodSpec {
        var s = MoodSpec()
        switch mood {
        case .resting:
            break
        case .listening:
            s.intensity = 0.95; s.size = 1.12; s.lean = -0.014; s.scale = 1.03; s.coil = 0.18; s.sway = 0.6
            s.glance = 0.3; s.arms = .ready
        case .thinking:
            s.open = 0.84; s.intensity = 0.9; s.size = 0.95; s.narrow = 0.12; s.tilt = 0.05; s.lean = 0.02; s.scale = 0.985
            s.coil = 0.8; s.coilRate = 0.6; s.coilWave = 1.25; s.orbit = 1; s.sway = 0.5; s.arms = .knit; s.think = 1
            s.tint = V3(1.0, 0.74, 0.34)
        case .speaking:
            s.intensity = 0.95; s.size = 1.05; s.scale = 1.02; s.coil = 0.3; s.sway = 0.8; s.glance = 0.5; s.arms = .gesture
        case .offering:
            s.intensity = 0.9; s.lean = 0.01; s.coil = 0.2; s.sway = 0.7; s.glance = 0.6; s.arms = .gesture
        case .waiting:
            s.open = 0.95; s.intensity = 0.85; s.size = 1.05; s.tilt = 0.03; s.lean = 0.025; s.scale = 1.045; s.coil = 0.1
            s.sway = 0.35; s.glance = 0.3; s.arms = .gesture
        case .pleased:
            s.open = 0.92; s.narrow = 0.1; s.intensity = 0.95; s.size = 1.02; s.coil = 0.3
        case .puzzled:
            s.open = 0.6; s.narrow = 0.4; s.intensity = 0.7; s.tilt = 0.27; s.lean = 0.01; s.coil = 0.15; s.sway = 0.6
        }
        return s
    }
}

/// One frame of everything that moves, copied out of the simulation: two of these (the last two steps) are blended to
/// draw, so a frame between steps is smooth at any refresh rate.
struct Kin {
    var time = 0.0
    var pivot = V2(201, 125)
    var roll = 0.0
    var height = 90.0
    var reveal = 1.0
    var alpha = 1.0
    var spineAlpha = 1.0
    var gaze = V2.zero
    var open = 1.0
    var narrow = 0.0
    var intensity = 0.7
    var size = 1.0
    var tint = V3(1, 0.8, 0.42)
    var flare = 0.0
    var ripple = 0.0
    var coil = 0.0
    var coilPhase = 0.0
    var coilWave = 3.2
    var slide = 0.0
    /// How far (points, down) the head has dipped from where the spine hangs it: the bones up the spine take less of it.
    var dipShift = 0.0
    var flow = 0.0
    var think = 0.0
    /// The far body: how far its strip has slid, and how much of it shows.
    var far = 0.0
    var farStrength = 0.0
    /// The entrance: how far above his place he is (points, 0 or negative), and how bright the light waiting at his place is.
    var lift = 0.0
    var light = 0.0
    var nodes: [V2] = []
    var arms: [ArmKin] = []
    var holds: [HoldKin] = []
    /// How fast the light is moving in the opening (opening units a second), which stretches it along its way.
    var sweep = V2.zero
    /// The lights running along the spine.
    var signals: [SignalKin] = []
    /// The green check's light: its flight, its thread down the arms and the glow in his fingertips.
    var accept = AcceptKin()
    /// The short strands that hang one held thing from another.
    var hangers: [HangerKin] = []

    /// Move the thing held as `id` by `shift`.
    mutating func shiftHold(_ id: String, by shift: V2) {
        if let i = holds.firstIndex(where: { $0.id == id }) { holds[i].offset += shift }
    }

    static func blend(_ a: Kin, _ b: Kin, _ t: Double) -> Kin {
        var k = b
        k.time = lerp(a.time, b.time, t)
        k.pivot = lerp(a.pivot, b.pivot, t)
        k.roll = lerp(a.roll, b.roll, t)
        k.height = lerp(a.height, b.height, t)
        k.reveal = lerp(a.reveal, b.reveal, t)
        k.alpha = lerp(a.alpha, b.alpha, t)
        k.spineAlpha = lerp(a.spineAlpha, b.spineAlpha, t)
        k.gaze = lerp(a.gaze, b.gaze, t)
        k.open = lerp(a.open, b.open, t)
        k.narrow = lerp(a.narrow, b.narrow, t)
        k.intensity = lerp(a.intensity, b.intensity, t)
        k.size = lerp(a.size, b.size, t)
        k.tint = a.tint + (b.tint - a.tint) * t
        k.flare = lerp(a.flare, b.flare, t)
        k.ripple = b.ripple
        k.sweep = lerp(a.sweep, b.sweep, t)
        k.coil = lerp(a.coil, b.coil, t)
        k.coilPhase = lerp(a.coilPhase, b.coilPhase, t)
        k.coilWave = lerp(a.coilWave, b.coilWave, t)
        k.slide = lerp(a.slide, b.slide, t)
        k.dipShift = lerp(a.dipShift, b.dipShift, t)
        k.flow = lerp(a.flow, b.flow, t)
        k.think = lerp(a.think, b.think, t)
        k.far = lerp(a.far, b.far, t)
        k.farStrength = lerp(a.farStrength, b.farStrength, t)
        k.lift = lerp(a.lift, b.lift, t)
        k.light = lerp(a.light, b.light, t)
        k.accept = AcceptKin.blend(a.accept, b.accept, t)
        if a.hangers.count == b.hangers.count {
            for h in k.hangers.indices {
                let x = a.hangers[h], y = b.hangers[h]
                guard x.nodes.count == y.nodes.count else { continue }
                for i in k.hangers[h].nodes.indices { k.hangers[h].nodes[i] = lerp(x.nodes[i], y.nodes[i], t) }
                k.hangers[h].alpha = lerp(x.alpha, y.alpha, t)
            }
        }
        if a.nodes.count == b.nodes.count {
            for i in k.nodes.indices { k.nodes[i] = lerp(a.nodes[i], b.nodes[i], t) }
        }
        if a.arms.count == b.arms.count {
            for r in k.arms.indices {
                let x = a.arms[r], y = b.arms[r]
                guard x.nodes.count == y.nodes.count else { continue }
                for i in k.arms[r].nodes.indices { k.arms[r].nodes[i] = lerp(x.nodes[i], y.nodes[i], t) }
                k.arms[r].weight = lerp(x.weight, y.weight, t)
                k.arms[r].held = lerp(x.held, y.held, t)
                k.arms[r].item = lerp(x.item, y.item, t)
                k.arms[r].scale = lerp(x.scale, y.scale, t)
            }
        }
        if a.holds.count == b.holds.count {
            for i in k.holds.indices where a.holds[i].id == b.holds[i].id {
                let x = a.holds[i], y = b.holds[i]
                k.holds[i].offset = lerp(x.offset, y.offset, t)
                k.holds[i].angle = lerp(x.angle, y.angle, t)
                k.holds[i].scale = lerp(x.scale, y.scale, t)
                k.holds[i].opacity = lerp(x.opacity, y.opacity, t)
            }
        }
        return k
    }
}

struct HoldKin {
    var id: String
    var offset: V2
    var angle: Double
    var scale: Double
    var opacity: Double
    /// Where on the thing (unit) it hangs from.
    var unit: V2
    var leaving: Bool
}

enum ArmPort: Sendable { case left, right, tail }

struct ArmKin {
    var nodes: [V2] = []
    var weight = 0.0
    /// 0...1: how much it grips something, and that thing's opacity and scale (the fingertips follow both).
    var held = 0.0
    var item = 1.0
    var scale = 1.0
    var port = ArmPort.left
    var seed: UInt64 = 0
    /// -1...1: which side of a grip it lands on when two arms hold one place.
    var bias = 0.0
}

/// The simulation and everything that is drawn from it. Time moves in fixed steps of 1/240 s whatever the screen's
/// refresh rate, so he behaves the same at 60 and 120 Hz, and a long pause (the tab was off screen) only costs a capped
/// catch-up.
@MainActor
final class GuideEngine {
    static let dt = 1.0 / 240
    /// The longest stretch one call may catch up on.
    static let longest = 0.1
    /// And while he is arriving (or something is coming out into his hands): a late frame must not make him skip, so after a
    /// hitch he carries on from where he was, by about a frame and a half at 60 Hz, never by the length of the hitch.
    static let longestWhileArriving = 0.04
    static let nodeCount = 40
    static let armNodes = 16

    let mark: GuideMark
    let boneCache = GuideBoneCache()

    // Inputs, copied from the Guide before every tick.
    var mood: Guide.Mood = .resting {
        didSet { if mood != oldValue { moodChanged(from: oldValue) } }
    }
    var reduceMotion = false {
        didSet { if reduceMotion != oldValue { motionChanged() } }
    }
    var climb = 0.0
    var sendPoint: V2?
    var showsFarBody = true
    var manual = false
    var stage = CGSize(width: 402, height: 874)

    // The clock.
    var time = 0.0
    var accumulator = 0.0
    var lastDate: Date?
    var cached: GuideFrame?
    var prevKin = Kin()
    var kin = Kin()
    var blendT = 1.0
    var blended: Kin?

    var rng = GuideRandom(seed: 0x5EED_0001)
    let noiseA = GuideNoise(seed: 31)
    let noiseB = GuideNoise(seed: 97)
    let noiseC = GuideNoise(seed: 211)

    // Where he is.
    var placed = false
    var targetCentre = V2(201, 170)
    var targetHeight = 90.0
    var pivot = Spring2(V2(201, 125))
    var height = Spring(90)
    var roll = Spring(0)
    var dip = Spring(0)
    var leanX = Spring(0)
    var entranceY = Spring(0)
    var drift = V2.zero
    var breath = 0.0
    var breathPhase = 0.0
    var pivotOut = V2(201, 125)
    var pivotVelocity = V2.zero
    var shakeT = -1.0
    var hasAppeared = false
    /// How long his entrance has waited for the warm-up (`GuideWarmup`), in his own seconds.
    var waitedForWarmup = 0.0
    var appearT = -1.0
    var greetT = -1.0
    /// How he comes in: the first time in a process, the light and then he is lowered into it; after that, quickly.
    static var sessionHasEntered = false
    enum Entrance {
        case full, short

        /// How long the light has the dark to itself before he is let go, how long the spring takes to come up to its full
        /// stiffness (so the first of the drop is soft, like a hand letting go), the spring he is let down on, and how long
        /// the whole arrival lasts.
        var delay: Double { self == .full ? 0.2 : 0 }
        var ramp: Double { self == .full ? 0.2 : 0.05 }
        var omega: Double { self == .full ? 10 : 22 }
        var zeta: Double { self == .full ? 0.72 : 0.7 }
        var span: Double { self == .full ? 1.1 : 0.35 }
    }
    var entrance = Entrance.full
    var entranceLag = Spring(0)

    // Mood dials.
    var spec = MoodSpec()
    var openDial = Dial(1)
    var intensityDial = Dial(0.72)
    var sizeDial = Dial(1)
    var narrowDial = Dial(0)
    var tiltDial = Dial(0)
    var leanDial = Dial(0)
    var scaleDial = Dial(1)
    var coilDial = Dial(0.25)
    var rateDial = Dial(0.3)
    var waveDial = Dial(3.2)
    var orbitDial = Dial(0)
    var swayDial = Dial(1)
    var thinkDial = Dial(0)
    var tintDial = [Dial(1), Dial(0.8), Dial(0.42)]
    var thinkT = 0.0

    // The eye.
    var gaze = Spring2(.zero)
    var gazeTarget = V2.zero
    var lookPoint: V2?
    var blinkT = -1.0
    var nextBlink = 2.2
    var nextGlance = 1.4
    var waitingStep = 0
    /// How far (in heads) and which way the head leans after what it looks at while it waits.
    var gazeLean = 0.0
    var nextWaitingStep = 0.0
    /// What he looks at between orders: how many glances since one at what he holds, and since one at the person; when he last
    /// looked at each thing he holds, and what the last look of the wait was.
    var glancesSinceHeld = 0
    var glancesSincePerson = 0
    var heldLooks: [String: Double] = [:]
    var lastWaitingLook = 0
    /// Being touched: the light keeps its look at the person until then; the times of the last few pokes (three quick ones
    /// get a longer look and a slow blink); which way the last one went; how fast a blink runs (a slow one is slower).
    var pokeLookUntil = -1.0
    var pokeGaze = V2.zero
    var pokeTimes: [Double] = []
    var lastPokeKind = -1
    var slowBlinkAt = -1.0
    var blinkSpeed = 1.0
    var flare = 0.0
    var rippleT = -1.0
    var sparkTint = V3(0.5, 1, 0.6)
    var sparkAmount = 0.0
    var pulseLevel = 0.0
    var nextPulse = 0.5
    /// Thinking's gaze: the light darts to a spot in the opening, dwells, darts to another.
    var scanAngle = 0.0
    var scanRadius = 0.7
    var nextScan = 0.0
    /// The lights on the spine: thinking's come down it into his head, and each one that arrives flickers the eye; a typed
    /// letter's come down faster, and a deleted one's go back up.
    var signals: [Signal] = []
    var nextSignal = 0.0
    /// How much he has heard of what is being typed (0...1), and fades: a little brighter while words come.
    var hearGlow = 0.0
    /// The green check being taken, and until when what it did for a save stays quiet about any other green (`spark`, `.pleased`).
    var accept: AcceptState?
    var acceptQuietUntil = -1.0
    /// The short strands that hang one held thing from another.
    var hangers: [Hanger] = []

    // The spine.
    var spineX: [Double] = []
    var spineV: [Double] = []
    var spineA: [Double] = []
    var nodes: [V2] = []
    var anchorX = Spring(201)
    var pivotYLag = Spring(125)
    var slide = Spring(GuideEngine.restSlide)
    var coilPhase = 0.0
    var flowPhase = 0.0

    // The rest of his body, far behind.
    var farBody = GuideFarBody()
    var farSlide = 0.0
    /// How far it has come up: 0 gone, 1 all there (it only shows while he thinks, see `stepFarBody`).
    var farFade = 0.0

    // The arms and what they hold.
    var ropes: [Rope] = []
    var holds: [HoldState] = []
    var holdOrder: [String] = []
    var knitPhase = 0.0
    var activeHolds: [Guide.Hold] = []
    /// Nudges still to come: when, and how hard the head is knocked down (a velocity).
    var kicks: [(at: Double, dv: Double)] = []

    init(mark: GuideMark) {
        self.mark = mark
        spec = MoodSpec.of(.resting)
        resetSpine()
        resetArms()
    }

    // MARK: Orders

    func place(centre: V2, height h: Double, animated: Bool) {
        guard centre.isFinite, h.isFinite, h > 1 else { return }
        targetCentre = centre
        targetHeight = h
        let rest = restPivot()
        if !placed {
            placed = true
            pivot.set(rest)
            height.set(h)
            pivotYLag.set(rest.y)
            anchorX.set(rest.x)
            pivotOut = rest
            resetSpine()
            resetArms()
            return
        }
        // Before anything has been seen (the first step, or the first tenth of a second of the light) a new place is just
        // where he is going to be: the stage's first layouts settle in the first moments, and he must not slide there.
        let unseen = !hasAppeared || (appearT >= 0 && appearT < 0.1)
        if !animated || reduceMotion || unseen {
            pivot.set(rest)
            height.set(h)
            pivotYLag.set(rest.y)
            anchorX.set(rest.x)
            pivotOut = rest
            resetSpine()
            if hasAppeared, appearT >= 0, !reduceMotion {
                let travel = entranceTravel(entrance)
                if appearT < entrance.delay {
                    entranceY.set(-travel)
                    entranceLag.set(-travel)
                }
            }
        }
    }

    func restPivot() -> V2 {
        V2(targetCentre.x, targetCentre.y - (0.5 - HeadFrame.inset) * targetHeight)
    }

    func look(at point: V2?) {
        lookPoint = point
        if point == nil { nextGlance = time + 0.2 }
    }

    func take(from point: V2) {
        lookPoint = nil
        gazeTarget = gazeToward(point)
        flare = 1
        rippleT = 0
        if !reduceMotion {
            dip.v += 0.9
            leanX.v += clamp((point.x - pivot.x.x) / 500, -1, 1) * 0.35
        }
        nextGlance = time + 1.6
    }

    func shake() {
        shakeT = 0
    }

    func spark(_ color: Color) {
        // A check being taken has its own green: that is the burst, and another one on top of it would be two.
        guard !isQuietAboutGreen else { return }
        let c = Self.rgb(color)
        sparkTint = V3(c.0, c.1, c.2)
        sparkAmount = 1
        flare = max(flare, 0.8)
        rippleT = 0
    }

    func fire(strength: Double) {
        pulseLevel = max(pulseLevel, strength)
        if rng.chance(0.42) { dip.v += rng.range(0.5, 1.0) }
    }

    static func rgb(_ color: Color) -> (Double, Double, Double) {
        #if canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Double(r), Double(g), Double(b))
        #else
        let c = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.green
        return (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
        #endif
    }

    private func moodChanged(from old: Guide.Mood) {
        spec = MoodSpec.of(mood)
        gazeLean = 0
        switch mood {
        case .pleased:
            // The face only, if a check's light has just done the burst.
            guard !isQuietAboutGreen else { break }
            sparkTint = V3(0.5, 1.0, 0.62)
            sparkAmount = 1
            flare = max(flare, 0.7)
            dip.v += 2.8
            rippleT = 0
        case .listening:
            dip.v -= 0.6
        case .thinking:
            thinkT = 0
            flare = max(flare, 0.35)
            nextScan = time + 0.04
            nextSignal = time + 0.08
        case .waiting:
            waitingStep = 0
            lastWaitingLook = 0
            nextWaitingStep = time + 0.2
        default:
            break
        }
    }

    private func motionChanged() {
        if reduceMotion {
            for i in holds.indices { holds[i].snapToRest() }
        }
    }

    // MARK: The clock

    /// Advance the simulation by `seconds` of fixed steps.
    func advance(by seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        accumulator += min(seconds, 5)
        if placed, !hasAppeared {
            // What he is drawn with is drawn once, off screen, before he appears, so no part of his arrival pays for the first
            // time it is drawn; his entrance waits for that, never for long. With the clock in hand there is nothing to wait for.
            if !manual, !GuideWarmup.isWarm, waitedForWarmup < GuideWarmup.longestWait {
                waitedForWarmup += seconds
            } else {
                startEntrance(Self.sessionHasEntered ? .short : .full)
            }
        }
        var stepsLeft = 1300
        while accumulator >= Self.dt, stepsLeft > 0 {
            accumulator -= Self.dt
            stepsLeft -= 1
            // Only the last two steps are ever drawn.
            let needsKin = accumulator < 2 * Self.dt
            if needsKin { prevKin = kin }
            step()
            if needsKin { kin = makeKin() }
        }
        if stepsLeft == 0 { accumulator = 0 }
        blendT = accumulator / Self.dt
        cached = nil
        blended = nil
    }

    /// Bring the simulation to `date` (a view's timeline date). Views of one display frame share one advance.
    func advance(to date: Date) {
        if manual { return }
        guard let last = lastDate else {
            lastDate = date
            advance(by: 1.0 / 60)
            return
        }
        var gap = date.timeIntervalSince(last)
        // An earlier date comes from a view whose timeline is paused (a thing at rest, redrawn), and moves nothing. Only a
        // phone whose clock was set back is behind for real: carry on from the new time.
        if gap < 0, last.timeIntervalSinceNow > 1 { lastDate = date }
        // The same display frame, seen by another view.
        if gap < 0.002 { return }
        if gap > 1.0 {
            // The views stopped (the tab was off screen): he comes in again, briefly, and looks at you.
            if hasAppeared {
                greetT = 0
                startEntrance(.short)
            }
            gap = 1.0 / 60
        }
        let arriving = appearT >= 0 || holds.contains { $0.phase == .entering }
        advance(by: min(gap, arriving ? Self.longestWhileArriving : Self.longest))
        lastDate = date
    }

    func frame(at date: Date) -> GuideFrame {
        advance(to: date)
        return currentFrame()
    }

    func currentBlend() -> Kin {
        if let blended { return blended }
        if kin.nodes.isEmpty { kin = makeKin(); prevKin = kin }
        let b = Kin.blend(prevKin, kin, blendT)
        blended = b
        return b
    }

    func currentFrame() -> GuideFrame {
        if let cached { return cached }
        let built = buildFrame(currentBlend())
        cached = built
        return built
    }

    var isCalm: Bool {
        guard appearT < 0, shakeT < 0, holds.allSatisfy(\.settled), flare < 0.02, pulseLevel < 0.02, rippleT < 0, greetT < 0,
            time >= pokeLookUntil, accept == nil, signals.isEmpty, hearGlow < 0.02
        else { return false }
        switch mood {
        case .resting, .waiting, .puzzled, .listening: return true
        default: return false
        }
    }

    var heldIDs: [String] { holdOrder }
    var movingIDs: Set<String> { Set(holds.filter { !$0.settled }.map(\.hold.id)) }

    // MARK: One step

    private func step() {
        let dt = Self.dt
        time += dt
        stepBehaviour(dt)
        stepDials(dt)
        stepHead(dt)
        stepEye(dt)
        stepSpine(dt)
        stepFarBody(dt)
        stepHolds(dt)
        stepAccept(dt)
        stepArms(dt)
        stepHangers(dt)
    }

    // MARK: Behaviour: what he does between orders

    private func startEntrance(_ kind: Entrance) {
        hasAppeared = true
        appearT = 0
        entrance = kind
        Self.sessionHasEntered = true
        guard !reduceMotion else { return }
        // The full one starts wholly above the top edge, so he is lowered in past it with his spine after him; the short one
        // only a little above his place.
        let travel = entranceTravel(kind)
        entranceY.set(-travel)
        entranceLag.set(-travel)
        openDial.x = kind == .full ? 0 : 0.4
        intensityDial.x = 0
        flare = 0
        gazeTarget = V2(0, 0.1)
        gaze.set(gazeTarget)
        for r in ropes.indices { ropes[r].weight = 0 }
    }

    /// How far above his place he starts: the full one wholly above the top edge, the short one a little.
    private func entranceTravel(_ kind: Entrance) -> Double {
        kind == .full ? restPivot().y + 0.97 * targetHeight + 12 : 0.8 * targetHeight
    }

    private func stepBehaviour(_ dt: Double) {
        // Blinks, now and then, never on a beat.
        if blinkT >= 0 {
            blinkT += dt * blinkSpeed
            if blinkT > 0.22 {
                blinkT = -1
                blinkSpeed = 1
            }
        } else if slowBlinkAt >= 0, time >= slowBlinkAt {
            slowBlinkAt = -1
            blinkT = 0
            blinkSpeed = 0.3
            nextBlink = time + rng.range(3, 5)
        } else if time >= nextBlink, appearT < 0 || appearT > 0.6 {
            blinkT = 0
            nextBlink = time + (rng.chance(0.22) ? 0.34 : rng.range(2.4, 6.8))
        }

        if time < pokeLookUntil {
            gazeTarget = pokeGaze
        } else if let point = lookPoint {
            gazeTarget = gazeToward(point)
        } else if mood == .waiting {
            if time >= nextWaitingStep { waitingGlance() }
        } else if mood == .thinking {
            // The light darts about the opening as if reading, and dwells longer the longer he works.
            let escalate = ramp(thinkT, 3.0, 9.0)
            if time >= nextScan {
                scanAngle += rng.range(1.7, 4.4) * (rng.chance(0.5) ? 1 : -1)
                scanRadius = rng.range(0.5, 0.85)
                nextScan = time + rng.range(0.22, 0.6) * (1 + 0.8 * escalate)
            }
            gazeTarget = V2(cos(scanAngle) * 0.8, sin(scanAngle) * 0.66) * scanRadius * orbitDial.x
        } else if mood == .listening {
            gazeTarget = V2(0.12 * noiseA.at(time * 0.5), 0.42 + 0.1 * noiseB.at(time * 0.6))
        } else if mood == .puzzled {
            gazeTarget = V2(-0.42 + 0.08 * noiseA.at(time * 0.4), -0.1 + 0.08 * noiseB.at(time * 0.5))
        } else if mood == .pleased {
            gazeTarget = V2(0.06 * noiseA.at(time * 0.6), -0.05)
        } else if time >= nextGlance {
            glance(spec.glance)
        }
        if mood == .thinking { thinkT += dt } else { thinkT = 0 }
        stepSignals(dt)

        // Speech: little pulses at word-like intervals, a longer breath now and then.
        if mood == .speaking, time >= nextPulse {
            fire(strength: rng.range(0.45, 1))
            var gap = rng.range(0.1, 0.27)
            if rng.chance(0.2) { gap += rng.range(0.35, 0.8) }
            nextPulse = time + gap
        }
        if !kicks.isEmpty, let i = kicks.firstIndex(where: { time >= $0.at }) {
            dip.v += kicks[i].dv
            kicks.remove(at: i)
            if kicks.isEmpty, mood == .offering, time >= pokeLookUntil { gazeTarget = V2(gaze.x.x * 0.3, 0.55) }
        }
        pulseLevel *= exp(-dt / 0.11)
        hearGlow *= exp(-dt / 1.1)
        flare *= exp(-dt / 0.3)
        if rippleT >= 0 {
            rippleT += dt / 0.6
            if rippleT >= 1 { rippleT = -1 }
        }
        sparkAmount *= exp(-dt / 0.9)
        if shakeT >= 0 {
            shakeT += dt
            if shakeT > 1.1 { shakeT = -1 }
        }
        if greetT >= 0 {
            let before = greetT
            greetT += dt
            if before == 0 {
                gazeTarget = V2(0, 0.3)
                blinkT = 0
                dip.v -= 0.5
                nextGlance = time + 1.8
            }
            if greetT > 0.9 { greetT = -1 }
        }

        // The entrance: dark, the eye opens, then he is lowered out of the top and looks at you.
        if appearT >= 0 {
            let before = appearT
            appearT += dt
            let t = appearT
            if reduceMotion {
                if t > 0.7 { appearT = -1 }
            } else if entrance == .full {
                if before < 0.55, t >= 0.55 { gazeTarget = V2(-0.5, 0.15) }
                if before < 0.82, t >= 0.82 { gazeTarget = V2(0, 0.35); blinkT = 0; nextGlance = time + 1.8 }
                if t > entrance.span { appearT = -1 }
            } else {
                if before < 0.15, t >= 0.15 { gazeTarget = V2(0, 0.3); nextGlance = time + 1.2 }
                if t > entrance.span { appearT = -1 }
            }
        }
    }

    /// Where in the opening the light sits to look at `point` (stage space).
    func gazeToward(_ point: V2) -> V2 {
        let eye = pivot.x + V2(0, (0.5 - HeadFrame.inset + Double(mark.openingCenter.y)) * height.x)
        let d = point - eye
        let l = max(d.length, 1e-6)
        let strength = min(1, l / (2.4 * height.x))
        return d / l * (0.35 + 0.65 * strength)
    }

    // MARK: Dials: the mood's targets, eased

    private func stepDials(_ dt: Double) {
        let s = spec
        let w = 8.0
        openDial.step(to: s.open, omega: w, dt: dt)
        intensityDial.step(to: s.intensity, omega: w, dt: dt)
        sizeDial.step(to: s.size, omega: w, dt: dt)
        narrowDial.step(to: s.narrow, omega: w, dt: dt)
        tiltDial.step(to: s.tilt, omega: 3.6, dt: dt)
        leanDial.step(to: s.lean, omega: 5, dt: dt)
        scaleDial.step(to: s.scale, omega: 5, dt: dt)
        let escalate = mood == .thinking ? ramp(thinkT, 3.0, 9.0) : 0
        coilDial.step(to: reduceMotion ? 0 : s.coil * (1 + 0.1 * escalate), omega: 2.2, dt: dt)
        rateDial.step(to: s.coilRate * (1 - 0.3 * escalate), omega: 2.5, dt: dt)
        waveDial.step(to: s.coilWave * (1 - 0.22 * escalate), omega: 2.2, dt: dt)
        orbitDial.step(to: s.orbit, omega: 10, dt: dt)
        swayDial.step(to: reduceMotion ? 0 : s.sway, omega: 3, dt: dt)
        thinkDial.step(to: s.think, omega: 3.2, dt: dt)
        for i in 0 ..< 3 { tintDial[i].step(to: s.tint[i], omega: 6, dt: dt) }
    }

    // MARK: The head

    private func stepHead(_ dt: Double) {
        let sway = swayDial.x
        let H = height.x
        // He breathes at an uneven pace.
        breathPhase += dt * (2 * .pi / 4.6) * (1 + 0.25 * noiseA.at(time * 0.06))
        breath = sin(breathPhase) * sway
        drift = V2(noiseA.fbm(time * 0.13 + 4) * 0.055, noiseB.fbm(time * 0.11 + 9) * 0.03) * H * sway

        var restTarget = restPivot()
        restTarget.x += leanX.x * H
        restTarget.y += leanDial.x * H
        let heightTarget = targetHeight * scaleDial.x * (1 + 0.007 * breath)
        if reduceMotion {
            pivot.set(restTarget)
            height.set(heightTarget)
        } else {
            pivot.step(to: restTarget, omega: 7, zeta: 0.6, dt: dt)
            height.step(to: heightTarget, omega: 8, zeta: 0.7, dt: dt)
        }
        pivotYLag.step(to: pivot.x.y, omega: 3.2, zeta: 0.9, dt: dt)
        anchorX.step(to: pivot.x.x, omega: 2.0, zeta: 0.85, dt: dt)
        // Heavy: the top never lets the spine lean far from straight above his neck, however far or fast he moves.
        let reach = Self.leanReach * max(pivot.x.y - spineTop(), 120)
        let held = clamp(anchorX.x, pivot.x.x - reach, pivot.x.x + reach)
        if held != anchorX.x {
            anchorX.x = held
            anchorX.v = pivot.v.x
        }
        if reduceMotion {
            leanX.set(0)
            dip.set(0)
        } else {
            leanX.step(to: lookLean(), omega: 4, zeta: 0.8, dt: dt)
            dip.step(to: 0, omega: 15, zeta: 0.34, dt: dt)
        }

        // The entrance's lowering: parked while the light has the dark to itself, then let down on a springy line that
        // overshoots a little; his spine trails behind him on a looser one.
        let parked = appearT >= 0 && !reduceMotion && appearT < entrance.delay
        if !parked {
            let grip = appearT >= 0 ? smooth((appearT - entrance.delay) / entrance.ramp) : 1
            entranceY.step(to: 0, omega: entrance.omega * grip.squareRoot(), zeta: entrance.zeta, dt: dt)
        }
        if reduceMotion { entranceY.set(0) }
        if reduceMotion { entranceLag.set(0) } else if !parked { entranceLag.step(to: entranceY.x, omega: 6.5, zeta: 0.85, dt: dt) }

        var out = pivot.x + V2(0, entranceY.x) + drift + V2(0, dip.x * H + 0.5 * breath * (H / 90))
        if shakeT >= 0, !reduceMotion { out.x += sin(2 * .pi * Self.shakeRate * shakeT) * 0.075 * H * exp(-shakeT / 0.3) }
        let previous = pivotOut
        pivotOut = out
        let velocity = (out - previous) / dt
        let accel = (velocity.x - pivotVelocity.x) / dt
        pivotVelocity = velocity

        // The head hangs from its neck: a pendulum that lags the neck's sideways acceleration.
        var tilt = tiltDial.x
        if mood == .waiting, lookPoint == nil, !reduceMotion { tilt += 1.4 * gazeLean }
        tilt += 0.02 * sway * noiseA.fbm(time * 0.17 + 21)
        let omega = 5.0, zeta = 0.3
        let a = -omega * omega * (roll.x - tilt) - 2 * zeta * omega * roll.v + 0.14 * accel / max(H, 1)
        roll.v += a * dt
        roll.x += roll.v * dt
        roll.x = clamp(roll.x, -0.4, 0.4)
        if reduceMotion { roll.x = tilt; roll.v = 0 }
    }

    private func lookLean() -> Double {
        guard let p = lookPoint else { return gazeLean }
        return clamp((p.x - pivot.x.x) / 500, -1, 1) * 0.02
    }

    // MARK: The eye

    private func stepEye(_ dt: Double) {
        var target = gazeTarget
        if shakeT >= 0 { target.x += sin(2 * .pi * Self.shakeRate * shakeT) * 0.5 * exp(-shakeT / 0.34) }
        target = V2(clamp(target.x, -1, 1), clamp(target.y, -1, 1))
        gaze.step(to: target, omega: 36, zeta: 0.85, dt: dt)
        gaze.x = V2(clamp(gaze.x.x, -1.15, 1.15), clamp(gaze.x.y, -1.15, 1.15))
    }

    // MARK: Kinematics out

    func eyeBlink() -> Double {
        guard blinkT >= 0 else { return 0 }
        let t = blinkT
        return t < 0.055 ? t / 0.055 : max(0, 1 - (t - 0.055) / 0.14)
    }

    /// How fast the head shakes `no`, in turns a second.
    static let shakeRate = 3.6

    /// The turn of the head that goes with a shake: laid over the pendulum, which is too slow to follow it.
    var shakeRoll: Double {
        guard shakeT >= 0 else { return 0 }
        return 0.11 * sin(2 * .pi * Self.shakeRate * shakeT - 0.5) * exp(-shakeT / 0.34)
    }

    func makeKin() -> Kin {
        var k = Kin()
        k.time = time
        k.pivot = pivotOut
        k.roll = roll.x + (reduceMotion ? 0 : shakeRoll)
        k.height = height.x
        k.alpha = 1
        k.reveal = 1
        k.spineAlpha = 1
        if appearT >= 0 {
            let t = appearT
            if reduceMotion {
                k.alpha = smooth(t / (entrance == .full ? 0.55 : 0.2))
                k.spineAlpha = k.alpha
            } else if entrance == .full {
                // The light finds him as he comes down into it: what it has not reached stays dark, and he comes up evenly
                // as he arrives.
                k.reveal = ramp(1 - clamp01(max(0, -entranceY.x) / (1.3 * max(height.x, 1))), 0.3, 1)
                k.spineAlpha = ramp(t, 0.22, 0.5)
            } else {
                k.reveal = ramp(t, 0, 0.2)
                k.spineAlpha = ramp(t, 0, 0.15)
            }
        }
        k.lift = reduceMotion ? 0 : entranceY.x
        k.gaze = gaze.x
        let blink = eyeBlink()
        var open = openDial.x * (1 - 0.97 * blink)
        var intensity = intensityDial.x * (1 + 0.05 * breath) + 0.4 * pulseLevel + Self.hearBrightness * smooth(hearGlow)
        if appearT >= 0, !reduceMotion {
            let t = appearT
            let on = entrance == .full ? smooth((t - 0.03) / 0.27) : smooth(t / 0.1)
            open = min(open, on)
            // The light shines at the place he is being lowered to from the first; his own eye takes it over as he arrives.
            let near = 1 - clamp01(max(0, -entranceY.x) / (0.55 * max(height.x, 1)))
            intensity = min(intensity, 0.9 * on * near + 0.05)
            k.light = 0.9 * on * (1 - near)
        } else if appearT >= 0 {
            intensity *= k.alpha
        }
        intensity += 0.03 * noiseB.at(time * 3.1)
        k.open = open
        k.narrow = narrowDial.x
        k.intensity = max(0, intensity)
        k.size = sizeDial.x * (1 + 0.1 * pulseLevel)
        let moodTint = V3(tintDial[0].x, tintDial[1].x, tintDial[2].x)
        k.tint = moodTint + (sparkTint - moodTint) * clamp01(sparkAmount)
        k.flare = clamp01(flare)
        k.ripple = rippleT
        k.coil = coilDial.x
        k.coilPhase = coilPhase
        k.coilWave = waveDial.x
        let climbed = climb.isFinite ? clamp(climb, -1e6, 1e6) : 0
        k.slide = slide.x + climbed / 22 + (pivotYLag.x - pivot.x.y) / (17 * max(height.x / 90, 0.3)) * 0.85
            + 0.5 * (entranceLag.x - entranceY.x) / (17 * max(height.x / 90, 0.3))
        k.dipShift = dip.x * height.x
        k.flow = flowPhase
        k.think = thinkDial.x
        k.far = farSlide
        k.farStrength = smooth(farFade)
        k.nodes = nodes
        k.arms = ropes.map { r in
            var a = ArmKin()
            a.nodes = r.nodes
            a.weight = r.weight
            a.held = r.held
            a.item = r.item
            a.scale = r.scale
            a.port = r.port
            a.seed = r.seed
            a.bias = r.bias
            return a
        }
        k.holds = holds.map { h in
            HoldKin(
                id: h.hold.id, offset: h.offset.x, angle: h.angle.x, scale: h.scale.x, opacity: h.opacity, unit: h.anchorUnit,
                leaving: h.leaving
            )
        }
        k.sweep = gaze.v
        k.signals = signals.map { SignalKin(d: $0.d, strength: $0.strength, strand: $0.strand, heard: $0.heard, up: $0.up) }
        k.accept = acceptKin()
        k.hangers = hangerKins()
        return k
    }
}

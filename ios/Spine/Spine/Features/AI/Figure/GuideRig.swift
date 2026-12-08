import CoreGraphics
import Foundation
import QuartzCore

/// One eased number. `period` is how long it takes to settle, `zeta` its damping: 1 settles with no overshoot, 0.5 overshoots a
/// little, 0.3 rings. Stepped on a fixed clock so what it does does not depend on the frame rate.
struct GuideSpring {
    var x: CGFloat
    var v: CGFloat = 0
    var target: CGFloat
    var period: CGFloat
    var zeta: CGFloat

    init(_ x: CGFloat = 0, period: CGFloat = 0.5, zeta: CGFloat = 1) {
        self.x = x
        target = x
        self.period = period
        self.zeta = zeta
    }

    mutating func set(_ target: CGFloat, period: CGFloat? = nil, zeta: CGFloat? = nil) {
        self.target = target
        if let period { self.period = period }
        if let zeta { self.zeta = zeta }
    }

    /// The step is semi-implicit Euler, which is stable only while the spring's rate times the step stays small, so a quick
    /// spring (a short period, or a damped one) is taken in as many smaller steps as that needs.
    mutating func step(_ dt: CGFloat) {
        let w = 2 * .pi / max(period, 0.001)
        let parts = max(1, Int((w * dt / Self.stableStep).rounded(.up)))
        let h = dt / CGFloat(parts)
        for _ in 0 ..< parts {
            v += (w * w * (target - x) - 2 * zeta * w * v) * h
            x += v * h
        }
    }

    /// The largest rate-times-step the integrator keeps bounded, with room to spare (it fails at about 0.8 for zeta 1).
    static let stableStep: CGFloat = 0.4

    /// Close enough to where it is going that nothing could tell.
    var isSettled: Bool { abs(target - x) < 0.01 && abs(v) < 0.05 }

    /// Lands on its target, for a spring that has settled: so nothing is left a hair off when the clock stops.
    mutating func snap() {
        x = target
        v = 0
    }
}

/// What a mood is: sixteen numbers, each of which eases toward the mood's value, so changing mood is never a cut. The drawing is
/// a pure function of the clock, these and the gestures.
enum GuideDial: Int, CaseIterable {
    /// Points the body sits lower (leaning toward the field below him).
    case lean
    /// A steady head tilt in degrees, clockwise on screen, and the amplitude of the slow side-to-side tilt.
    case tiltBias, tiltAmp
    /// Points the body slides sideways with the tilt.
    case shiftAmp
    /// Where the eye's light rests, -1 to 1 (x right, y down), as a share of its travel.
    case gazeX, gazeY
    /// The eye's drift while pondering, a quarter-turn behind the tilt.
    case drift
    /// The eye's reading scan (left, dwell, right, dwell), its small bob and the points the body leans after it.
    case scan, scanBob, scanLean
    /// How far the strands' middles bow, slow and fast. Their ends never move.
    case swaySlow, swayFast
    /// The eye light's steady level, 0 to 1, and the size of its breathing.
    case glow, glowBreath
    /// Breathing of the body's height, as a scale (0.01 is 1 percent).
    case breath
    /// How long loose strands hang, as a share of their rest length.
    case hang

    /// The value of every dial in a mood. Presenting and pleased rest at the resting dials plus a little light: their motion is
    /// the gestures. Resting, presenting and pleased have no breathing or sway, so the clock can stop at rest.
    static func table(for mood: GuideMood) -> [CGFloat] {
        var d = [CGFloat](repeating: 0, count: allCases.count)
        func set(_ dial: GuideDial, _ value: CGFloat) { d[dial.rawValue] = value }
        set(.glow, 0.45)
        set(.hang, 1)
        switch mood {
        case .resting: break
        case .listening:
            set(.lean, 3.5); set(.gazeY, 0.65); set(.glow, 0.62); set(.glowBreath, 0.05); set(.breath, 0.010)
            set(.swaySlow, 2)
        case .thinking:
            set(.tiltAmp, 5.5); set(.shiftAmp, 2.2); set(.drift, 0.6); set(.gazeY, -0.4); set(.glow, 0.55)
            set(.glowBreath, 0.05); set(.swaySlow, 2.5)
        case .working:
            set(.gazeY, 0.7); set(.glow, 0.55); set(.glowBreath, 0.06); set(.swaySlow, 1)
        case .presenting:
            set(.glow, 0.6)
        case .pleased:
            set(.glow, 0.7)
        case .puzzled:
            set(.tiltBias, -8); set(.tiltAmp, 1.6); set(.gazeY, -0.3); set(.glow, 0.32); set(.glowBreath, 0.05)
            set(.hang, 0.8); set(.swaySlow, 3.5)
        }
        return d
    }
}

/// The free-running oscillators' periods in seconds. They are constants: only their amplitudes (the dials) ever change, so the
/// clock never jumps.
enum GuideOscillator {
    static let tilt: Double = 4.0
    static let scan: Double = 3.2
    static let glow: Double = 2.8
    static let breath: Double = 2.4
    static let swaySlow: Double = 3.0
    static let swayFast: Double = 1.4
}

/// What a held thing looks like to the strands: the kind of hold, which decides what a working moment does.
enum GuideHold {
    case empty, card, row
}

/// The body at one moment, from the clock, the dials and the gestures. With Reduce Motion on only the eye's light is left.
struct GuideBody {
    var bx: CGFloat = 0
    var by: CGFloat = 0
    /// Radians, clockwise.
    var rot: CGFloat = 0
    var sx: CGFloat = 1
    var sy: CGFloat = 1
    var ex: CGFloat = 0
    var ey: CGFloat = 0
    var glow: CGFloat = 0
    var lid: CGFloat = 0
    var spark: CGFloat = 0
    var swaySlow: CGFloat = 0
    var swayFast: CGFloat = 0
    var hang: CGFloat = 1
}

/// One strand of a thing held, from a point of the mark's outline to where it ends on the thing.
struct GuideStrandPart {
    /// -1 the left wing, 0 the tail, 1 the right wing: which way it leaves, and how it sways.
    var share: CGFloat
    /// Where it starts, in the logo's own units.
    var logo: CGPoint
    /// How far its first stretch leans out from straight down, per unit of `share`.
    var lean: Double
    /// Where it ends along the thing's top edge, as a share of the width from the middle.
    var along: CGFloat
    var width: CGFloat
    var opacity: Double
    var isWing: Bool
}

/// The strands of one thing, drawn out of the mark when it is taken and back into it when it is let go.
struct GuideStrandState {
    let id: String
    /// Which of the sway and trail phases its first part uses: fixed when the strand is made, so another strand leaving never
    /// changes how this one moves.
    var phase = 0
    var grip: GuideGrip
    var parts: [GuideStrandPart]
    var reach = GuideSpring(0, period: 0.4, zeta: 1)
    var isLeaving = false
    /// A pull on its middle, so a looking-through of a row shows which strand he is on.
    var tug = GuideSpring(0, period: 0.26, zeta: 0.5)
}

/// All the state of the figure at one moment: the eased dials, the one-shot gestures, the springs of what trails him, the
/// strands, and a small queue of things a gesture schedules for later. It is stepped on its own clock, only while something
/// moves, and the drawing reads it. A plain class, not observed: the canvas that draws it asks for a redraw on its own.
final class GuideRig {
    // MARK: The clock

    var t: Double = 0
    private var last: Double?
    private static let substep: Double = 1.0 / 120

    // MARK: Mood

    var mood: GuideMood = .resting
    private(set) var hold: GuideHold = .empty
    var reduce = false
    private var dials: [GuideSpring]
    /// How fast a dial eases toward its mood: slow enough that no change of mood is ever read as a cut.
    static let dialPeriod: CGFloat = 0.7

    // MARK: Gestures, added to what the dials give

    /// Lift and dip (points, negative is up), tilt (degrees), squash and stretch, where the light looks, a flare of light.
    private var gBy = GuideSpring(period: 0.3, zeta: 0.6)
    private var gRot = GuideSpring(period: 0.3, zeta: 0.6)
    private var gSy = GuideSpring(1, period: 0.2, zeta: 0.6)
    private var gEx = GuideSpring(period: 0.25, zeta: 0.9)
    private var gEy = GuideSpring(period: 0.25, zeta: 0.9)
    private var gGlow = GuideSpring(period: 0.3, zeta: 1)
    /// 0 open, 1 shut.
    private var lid = GuideSpring(period: 0.1, zeta: 1)
    /// The green of "saved", 0 to 1, and when its ring and twinkle started.
    private var spark = GuideSpring(period: 0.3, zeta: 1)
    private var sparkAt: Double = -10
    /// How far the strands reach down past where they rest, points, and how far empty hands are offered (0 to 1).
    private var drop = GuideSpring(period: 0.5, zeta: 0.9)
    private var open = GuideSpring(period: 0.45, zeta: 0.6)
    /// His light coming up when he first arrives: it multiplies the eye's level.
    private var awake = GuideSpring(1, period: 0.8, zeta: 1)

    // MARK: What trails him

    /// The middles of the strands trail the body (overlapping action): three loose pendulums that follow it, a little different
    /// from one another.
    private var lagX = [GuideSpring](repeating: GuideSpring(period: 0.62, zeta: 0.42), count: 3)
    private var lagY = [GuideSpring](repeating: GuideSpring(period: 0.62, zeta: 0.42), count: 3)
    /// The ends of the strands while his hands are empty, and how far they are drawn out of the mark.
    private var looseX = [GuideSpring](repeating: GuideSpring(period: 0.5, zeta: 0.35), count: 3)
    private var looseY = [GuideSpring](repeating: GuideSpring(period: 0.5, zeta: 0.35), count: 3)
    private(set) var looseIsPlaced = false
    private(set) var looseReach = GuideSpring(0, period: 0.4, zeta: 1)

    private(set) var strands: [GuideStrandState] = []
    private var nextPhase = 0
    /// Counts the moods entered: a loop that a mood started stops at its next tick once the mood has changed, so coming back to
    /// the same mood never leaves two loops running.
    private var loopGen = 0
    /// Where the mark is, which the loose ends hang from.
    private var mark: CGRect = .zero

    private var queue: [(at: Double, action: (GuideRig) -> Void)] = []

    init() {
        dials = GuideDial.table(for: .resting).map { GuideSpring($0, period: Self.dialPeriod, zeta: 1) }
        awake = GuideSpring(1, period: 0.8, zeta: 1)
    }

    // MARK: Reading

    /// Nothing is moving and nothing is scheduled: the clock can stop. Moods with an oscillator never settle.
    var isSettled: Bool {
        guard queue.isEmpty, mood == .resting || mood == .presenting || mood == .pleased else { return false }
        if dials.contains(where: { !$0.isSettled }) { return false }
        let singles = [gBy, gRot, gSy, gEx, gEy, gGlow, lid, spark, drop, open, awake, looseReach]
        if singles.contains(where: { !$0.isSettled }) { return false }
        if strands.contains(where: { !$0.reach.isSettled || !$0.tug.isSettled || $0.isLeaving }) { return false }
        if lagX.contains(where: { !$0.isSettled }) || lagY.contains(where: { !$0.isSettled }) { return false }
        if looseX.contains(where: { !$0.isSettled }) || looseY.contains(where: { !$0.isSettled }) { return false }
        return true
    }

    /// Lands every spring on its target, so that when the clock stops nothing is left a hair off.
    func snapToRest() {
        for i in dials.indices { dials[i].snap() }
        gBy.snap(); gRot.snap(); gSy.snap(); gEx.snap(); gEy.snap(); gGlow.snap(); lid.snap(); spark.snap()
        drop.snap(); open.snap(); awake.snap(); looseReach.snap()
        for i in 0 ..< 3 { lagX[i].snap(); lagY[i].snap(); looseX[i].snap(); looseY[i].snap() }
        for i in strands.indices { strands[i].reach.snap(); strands[i].tug.snap() }
    }

    var isSparking: Bool { sparkAt > t - 0.85 }
    var sparkTime: Double { sparkAt }
    /// Whether the strands may reach down past the stage's rest (a fetch is on).
    var isReaching: Bool { drop.x > 1 || drop.target > 1 }
    var openness: CGFloat { reduce ? 0 : open.x }
    var dropped: CGFloat { reduce ? 0 : drop.x }

    // MARK: Mood

    private func dial(_ d: GuideDial) -> CGFloat { dials[d.rawValue].x }

    func setMood(_ next: GuideMood, hold: GuideHold) {
        self.hold = hold
        guard next != mood else { return }
        let previous = mood
        mood = next
        loopGen += 1
        for (i, v) in GuideDial.table(for: next).enumerated() { dials[i].set(v) }
        enter(next, from: previous)
    }

    /// The one-shot beat a mood begins with. Replayed by `replay()`, so a second answer in a row still gets its nod.
    private func enter(_ next: GuideMood, from previous: GuideMood) {
        switch next {
        case .resting: break
        case .listening: perk()
        case .thinking: thinkingBlinks(loopGen)
        case .working: fetchLoop(loopGen)
        case .presenting: present()
        case .pleased: pleasedHop()
        case .puzzled: puzzled()
        }
    }

    func replay() {
        switch mood {
        case .presenting: present()
        case .pleased: pleasedHop()
        case .puzzled: puzzled()
        case .listening: perk()
        default: break
        }
    }

    /// His empty hands are already out, as they are when the figure is first drawn.
    func startLoose() {
        looseReach = GuideSpring(1, period: 0.4, zeta: 1)
    }

    // MARK: The arrival

    /// He has not arrived: the light is out until he does.
    func setAwake(_ isAwake: Bool, delay: Double) {
        if isAwake {
            after(delay) { $0.awake.set(1, period: 0.9, zeta: 1) }
        } else {
            awake.x = 0
            awake.v = 0
            awake.target = 0
        }
    }

    // MARK: Strands

    /// A set of held things changed: new ones are drawn out of the mark (after a beat, so the old ones are on their way home
    /// first), and ones let go of are drawn back in.
    func regrip(_ grips: [GuideGrip]) {
        let ids = Set(grips.map(\.id))
        for i in strands.indices where !ids.contains(strands[i].id) && !strands[i].isLeaving {
            strands[i].isLeaving = true
            strands[i].reach.set(0, period: 0.16, zeta: 1)
            // With Reduce Motion a strand simply goes: it is not drawn back into the mark.
            if reduce { strands[i].reach.snap() }
        }
        for grip in grips where !strands.contains(where: { $0.id == grip.id && !$0.isLeaving }) {
            var state = GuideStrandState(id: grip.id, grip: grip, parts: Self.parts(for: grip.shape))
            state.phase = nextPhase
            nextPhase += state.parts.count
            // With Reduce Motion a strand simply appears, at its full reach.
            state.reach = GuideSpring(reduce ? 1 : 0, period: 0.38, zeta: 1)
            strands.append(state)
            let id = grip.id
            after(reduce ? 0 : 0.12) { rig in
                if let i = rig.strands.firstIndex(where: { $0.id == id && !$0.isLeaving }) { rig.strands[i].reach.set(1) }
            }
        }
        // His empty hands hang loose, and are let out once nothing else is drawn out of him.
        let isEmpty = grips.isEmpty
        looseReach.period = isEmpty ? 0.4 : 0.16
        if isEmpty {
            after(reduce ? 0 : 0.25) { rig in
                if rig.strands.allSatisfy(\.isLeaving) {
                    rig.looseReach.set(1)
                    if rig.reduce { rig.looseReach.snap() }
                }
            }
        } else {
            looseReach.set(0)
            if reduce { looseReach.snap() }
        }
        hold = grips.first.map { if case .card = $0.shape { GuideHold.card } else { GuideHold.row } } ?? .empty
    }

    private static func parts(for shape: GuideGrip.Shape) -> [GuideStrandPart] {
        switch shape {
        case let .poster(slot):
            let share = min(max(slot, -1), 1)
            return [GuideStrandPart(
                share: share, logo: OpenPose.originLogo(share: share), lean: OpenPose.lean, along: 0, width: 0.8,
                opacity: 0.7, isWing: false
            )]
        case .card:
            // The wings', then the tail's on top.
            return [-1, 1, 0].map { side in
                GuideStrandPart(
                    share: side, logo: OpenPose.originLogo(share: side), lean: 1.15, along: side * 0.43,
                    width: side == 0 ? 1.05 : 0.9, opacity: side == 0 ? 0.85 : 0.75, isWing: side != 0
                )
            }
        }
    }

    /// The strands' current things, from the pose: the place each is held at, which a keyboard or a page moves on every frame.
    func place(_ grips: [GuideGrip], mark: CGRect) {
        self.mark = mark
        for grip in grips {
            guard let i = strands.firstIndex(where: { $0.id == grip.id && !$0.isLeaving }) else { continue }
            // A poster that slides along the row (a carousel opening) takes its strand's start along the mark with it.
            if strands[i].grip.shape != grip.shape { strands[i].parts = Self.parts(for: grip.shape) }
            strands[i].grip = grip
        }
    }

    // MARK: Queue

    func after(_ seconds: Double, _ action: @escaping (GuideRig) -> Void) {
        let entry = (at: t + seconds, action: action)
        let index = queue.firstIndex(where: { $0.at > entry.at }) ?? queue.endIndex
        queue.insert(entry, at: index)
    }

    // MARK: Stepping

    /// Brings the clock to now, in fixed steps. The first call after a stop only starts the clock: nothing jumps.
    func advance(to now: Double = CACurrentMediaTime()) {
        guard let last else {
            self.last = now
            return
        }
        self.last = now
        var remaining = min(max(now - last, 0), 0.1)
        while remaining > 1e-9 {
            let h = min(remaining, Self.substep)
            step(h)
            remaining -= h
        }
    }

    /// The clock stopped: the next call to `advance` starts it again from there.
    func pause() {
        guard last != nil else { return }
        last = nil
        snapToRest()
    }

    private func step(_ dt: Double) {
        while let first = queue.first, first.at <= t + 1e-9 {
            queue.removeFirst()
            first.action(self)
        }
        let h = CGFloat(dt)
        for i in dials.indices { dials[i].step(h) }
        gBy.step(h); gRot.step(h); gSy.step(h); gEx.step(h); gEy.step(h); gGlow.step(h)
        lid.step(h); spark.step(h); drop.step(h); open.step(h); awake.step(h); looseReach.step(h)
        for i in strands.indices { strands[i].reach.step(h); strands[i].tug.step(h) }
        let body = body()
        for i in 0 ..< 3 {
            lagX[i].set(body.bx); lagY[i].set(body.by)
            lagX[i].step(h); lagY[i].step(h)
        }
        stepLoose(h, body: body)
        t += dt
        strands.removeAll { $0.isLeaving && $0.reach.x < 0.004 }
    }

    // MARK: The body

    private static func sine(_ t: Double, _ period: Double, _ phase: Double = 0) -> CGFloat {
        CGFloat(sin(2 * .pi * t / period + phase))
    }

    /// The body from the clock, the dials and the gestures.
    func body() -> GuideBody {
        var b = GuideBody()
        let tilt = Self.sine(t, GuideOscillator.tilt)
        // The scan is a clipped sine, so the light glides across and dwells at each end.
        let scan = max(-1, min(1, 1.6 * Self.sine(t, GuideOscillator.scan)))
        b.glow = (dial(.glow) + dial(.glowBreath) * Self.sine(t, GuideOscillator.glow) + gGlow.x) * awake.x
        b.spark = spark.x
        if reduce { return b }
        b.rot = (dial(.tiltBias) + dial(.tiltAmp) * tilt + gRot.x) * .pi / 180
        b.bx = dial(.shiftAmp) * tilt - dial(.scanLean) * scan
        b.by = dial(.lean) + gBy.x
        b.sy = gSy.x * (1 + dial(.breath) * Self.sine(t, GuideOscillator.breath))
        b.sx = 1 + (1 - b.sy) * 0.5
        b.ex = dial(.gazeX) + dial(.drift) * Self.sine(t, GuideOscillator.tilt, -1.2) + dial(.scan) * scan + gEx.x
        b.ey = dial(.gazeY) + 0.2 * dial(.drift) * Self.sine(t, GuideOscillator.tilt / 2, .pi / 2)
            + dial(.scanBob) * Self.sine(t, GuideOscillator.scan / 2) + gEy.x
        b.lid = lid.x
        b.swaySlow = dial(.swaySlow)
        b.swayFast = dial(.swayFast)
        b.hang = dial(.hang)
        return b
    }

    /// How far the middle of strand `index` trails the body: it follows the body on a spring instead of with it.
    func trail(_ index: Int, body: GuideBody) -> CGPoint {
        if reduce { return .zero }
        let i = index % 3
        return CGPoint(x: lagX[i].x - body.bx, y: lagY[i].x - body.by)
    }

    func sway(_ index: Int, body b: GuideBody) -> CGFloat {
        let s = Double(index % 3)
        return b.swaySlow * Self.sine(t, GuideOscillator.swaySlow, -1.3 * s)
            + b.swayFast * Self.sine(t, GuideOscillator.swayFast, -2.1 * s)
    }

    // MARK: Loose strands

    private static let wingLength: CGFloat = 84
    private static let tailLength: CGFloat = 102

    /// Where a loose strand's end wants to be, from its start: below it, hanging a little outward (the wings) or straight (the
    /// tail). Open hands lift and spread; a reach adds the drop and spreads the wings around whatever they held.
    func looseRest(_ s: Int, from start: CGPoint, body: GuideBody) -> CGPoint {
        let share = CGFloat(s - 1)
        let wing = abs(share)
        let length = (wing > 0 ? Self.wingLength : Self.tailLength) * body.hang
        let o = openness, dr = dropped
        let dx = share * (26 + 16 * o) + share * 38 * min(1, dr / 120) + (wing == 0 ? 4 : 0)
        let dy = length - 30 * o * (wing > 0 ? 1 : 0.5) + dr
        return CGPoint(x: start.x + dx, y: start.y + dy)
    }

    /// The start of each of the three strands of empty hands (left wing, tail, right wing) as the body has it now.
    func looseStarts(body: GuideBody, mark: CGRect, lift: CGFloat) -> [(point: CGPoint, angle: Double)] {
        let frame = GuideFrame(body: body, mark: mark, lift: lift)
        return [-1, 0, 1].map { share in
            let logo = OpenPose.originLogo(share: CGFloat(share))
            return (frame.apply(GuideFrame.markPoint(logo, in: mark)), .pi / 2 - Double(share) * 1.15 + Double(body.rot))
        }
    }

    private func stepLoose(_ h: CGFloat, body: GuideBody) {
        guard mark != .zero else { return }
        let starts = looseStarts(body: body, mark: mark, lift: 0)
        for s in 0 ..< 3 {
            let rest = looseRest(s, from: starts[s].point, body: body)
            if !looseIsPlaced || reduce {
                looseX[s] = GuideSpring(rest.x, period: 0.5, zeta: 0.35)
                looseY[s] = GuideSpring(rest.y, period: 0.5, zeta: 0.35)
            }
            looseX[s].set(rest.x); looseY[s].set(rest.y)
            looseX[s].step(h); looseY[s].step(h)
        }
        looseIsPlaced = true
    }

    func looseEnd(_ s: Int) -> CGPoint { CGPoint(x: looseX[s].x, y: looseY[s].x) }

    // MARK: Eye

    var eyeLevel: CGFloat { max(0, min(1, body().glow)) }

    // MARK: Gestures

    /// A blink: the eye's light closes in 0.08 s and opens again 0.1 s later.
    func blink() {
        lid.set(1, period: 0.1, zeta: 1)
        after(0.09) { $0.lid.set(0, period: 0.12, zeta: 1) }
    }

    /// A glance: the light slides to (x, y) and comes back after `hold` seconds.
    func glance(_ x: CGFloat, _ y: CGFloat = 0, hold: Double = 0.8) {
        gEx.set(x, period: 0.26, zeta: 0.9)
        gEy.set(y, period: 0.26, zeta: 0.9)
        after(hold) { r in
            r.gEx.set(0, period: 0.32, zeta: 0.9)
            r.gEy.set(0, period: 0.32, zeta: 0.9)
        }
    }

    /// Something caught his attention: a tiny stretch up that settles at once.
    func perk() {
        gSy.set(1.025, period: 0.14, zeta: 0.8)
        gBy.set(-1.5, period: 0.14, zeta: 0.8)
        after(0.14) { r in
            r.gSy.set(1, period: 0.3, zeta: 0.55)
            r.gBy.set(0, period: 0.3, zeta: 0.55)
        }
    }

    /// The beat after he has put something into place: he dips 4.5 pt and shortens 3.5 percent, looks down at it, then comes
    /// back up with a hair of overshoot and the light flares a little.
    func nod() {
        gBy.set(4.5, period: 0.22, zeta: 0.7)
        gSy.set(0.965, period: 0.2, zeta: 0.7)
        gEy.set(0.7, period: 0.22, zeta: 0.9)
        after(0.22) { r in
            r.gBy.set(0, period: 0.36, zeta: 0.5)
            r.gSy.set(1, period: 0.3, zeta: 0.5)
            r.gEy.set(0, period: 0.4, zeta: 0.9)
            r.gGlow.set(0.22, period: 0.2, zeta: 1)
        }
        after(0.7) { $0.gGlow.set(0, period: 0.5, zeta: 1) }
    }

    /// The answer is in his hands: the thing has moved first, and he follows with a nod. With empty hands they open first.
    func present() {
        if hold == .empty {
            open.set(1, period: 0.45, zeta: 0.6)
            after(0.25) { $0.nod() }
            after(0.75) { $0.open.set(0, period: 0.6, zeta: 0.8) }
        } else {
            after(0.32) { $0.nod() }
        }
    }

    /// Squash 10 percent, spring up 17 pt stretched 7 percent, land with a bounce and a 7 percent squash, settle. The green
    /// spark starts as he leaves the ground, a ring and a twinkle in the eye, and fades over a second.
    func pleasedHop() {
        gSy.set(0.90, period: 0.14, zeta: 1)
        gBy.set(2.5, period: 0.14, zeta: 1)
        after(0.14) { r in
            r.gBy.set(-17, period: 0.24, zeta: 0.8)
            r.gSy.set(1.07, period: 0.16, zeta: 0.8)
            r.spark.set(1, period: 0.12, zeta: 1)
            r.sparkAt = r.t
            r.gGlow.set(0.4, period: 0.15, zeta: 1)
        }
        after(0.38) { r in
            r.gBy.set(0, period: 0.34, zeta: 0.38)
            r.gSy.set(0.93, period: 0.12, zeta: 0.9)
        }
        after(0.52) { $0.gSy.set(1, period: 0.3, zeta: 0.5) }
        after(1.0) { r in
            r.spark.set(0, period: 0.5, zeta: 1)
            r.gGlow.set(0, period: 0.5, zeta: 1)
        }
    }

    /// "Hm?": a small lift, the head tilts (the dial), the light looks up and sweeps left, then right, then left again more
    /// gently, with two quick blinks. Never droops, never darkens below 0.32.
    func puzzled() {
        gBy.set(-3, period: 0.16, zeta: 1)
        after(0.16) { $0.gBy.set(0, period: 0.3, zeta: 0.6) }
        after(0.1) { $0.gEx.set(-0.7, period: 0.22, zeta: 0.9) }
        after(0.8) { $0.gEx.set(0.7, period: 0.3, zeta: 0.9) }
        after(1.45) { $0.blink() }
        after(1.65) { $0.blink() }
        after(1.9) { $0.gEx.set(-0.3, period: 0.35, zeta: 0.9) }
        after(2.6) { $0.gEx.set(0, period: 0.4, zeta: 0.9) }
    }

    /// A tap on him: a tiny startled hop, a flinch of the head and a blink.
    func poke() {
        gBy.set(-5, period: 0.12, zeta: 0.7)
        gSy.set(1.045, period: 0.12, zeta: 0.7)
        gRot.set(reduce ? 0 : 5, period: 0.14, zeta: 0.6)
        gGlow.set(0.25, period: 0.12, zeta: 1)
        blink()
        after(0.14) { r in
            r.gBy.set(0, period: 0.34, zeta: 0.45)
            r.gSy.set(1, period: 0.3, zeta: 0.5)
            r.gRot.set(0, period: 0.4, zeta: 0.5)
        }
        after(0.35) { $0.gGlow.set(0, period: 0.4, zeta: 1) }
    }

    /// Thinking is slow: a blink now and then, so a long wait does not look frozen.
    private func thinkingBlinks(_ gen: Int) {
        after(3.4) { $0.loopGen == gen ? $0.blink() : () }
        after(5.6) { $0.loopGen == gen ? $0.blink() : () }
        after(6.4) { $0.loopGen == gen ? $0.thinkingBlinks(gen) : () }
    }

    /// While a tool runs he fetches again and again.
    private func fetchLoop(_ gen: Int) {
        guard loopGen == gen else { return }
        if hold == .row { shuffle() } else { fetch() }
        after(2.4) { $0.fetchLoop(gen) }
    }

    /// A reach: with a card in hand the wings let go and reach down off the stage around it, with empty hands all three. An
    /// anticipation, the reach, a tug at the bottom, the return with a little overshoot, and the light flares as they come
    /// back ("got it").
    private func fetch() {
        gBy.set(-3, period: 0.18, zeta: 1)
        gSy.set(1.035, period: 0.18, zeta: 1)
        after(0.2) { r in
            r.drop.set(420, period: 0.5, zeta: 0.9)
            r.gBy.set(2, period: 0.25, zeta: 0.8)
            r.gSy.set(0.98, period: 0.25, zeta: 0.8)
        }
        after(1.0) { $0.gBy.set(3.2, period: 0.12, zeta: 0.8) }
        after(1.12) { $0.gBy.set(1, period: 0.2, zeta: 0.7) }
        after(1.35) { r in
            r.drop.set(0, period: 0.55, zeta: 0.72)
            r.gBy.set(-2.5, period: 0.3, zeta: 0.7)
            r.gSy.set(1.02, period: 0.3, zeta: 0.7)
            r.gEy.set(-0.3, period: 0.3, zeta: 0.9)
            r.gGlow.set(0.4, period: 0.2, zeta: 1)
        }
        after(1.75) { r in
            r.gBy.set(0, period: 0.35, zeta: 0.5)
            r.gSy.set(1, period: 0.35, zeta: 0.5)
            r.gEy.set(0, period: 0.4, zeta: 0.9)
            r.gGlow.set(0, period: 0.5, zeta: 1)
        }
    }

    /// A row's working: he looks through the posters. His light follows each one in turn, left to right and back, and the
    /// strand to it is pulled. The posters stay where the stage has them.
    private func shuffle() {
        let order = strands.filter { !$0.isLeaving }.sorted { ($0.parts.first?.share ?? 0) < ($1.parts.first?.share ?? 0) }
        let ids = order.map(\.id)
        gBy.set(-1.5, period: 0.2, zeta: 1)
        for pass in 0 ..< 2 {
            for i in ids.indices {
                let k = pass == 0 ? i : ids.count - 1 - i
                let id = ids[k]
                let at = 0.2 + Double(pass) * 0.75 + 0.16 * Double(i)
                after(at) { r in
                    guard let j = r.strands.firstIndex(where: { $0.id == id }) else { return }
                    let share = r.strands[j].parts.first?.share ?? 0
                    r.strands[j].tug.set(9, period: 0.26, zeta: 0.5)
                    r.gEx.set(share * 0.7, period: 0.2, zeta: 0.9)
                    r.gEy.set(-0.15, period: 0.2, zeta: 0.9)
                }
                after(at + 0.3) { r in
                    if let j = r.strands.firstIndex(where: { $0.id == id }) { r.strands[j].tug.set(0, period: 0.32, zeta: 0.55) }
                }
            }
        }
        after(1.75) { r in
            r.gEx.set(0, period: 0.3, zeta: 0.9)
            r.gEy.set(0, period: 0.3, zeta: 0.9)
            r.gBy.set(0, period: 0.3, zeta: 0.6)
            r.gGlow.set(0.3, period: 0.2, zeta: 1)
        }
        after(2.1) { $0.gGlow.set(0, period: 0.5, zeta: 1) }
    }
}

/// How the body has moved the mark: squash about its foot, tilt about the eye, then the slide and the float.
struct GuideFrame {
    let transform: CGAffineTransform
    let mark: CGRect
    /// The eye's middle in the mark's rest place, and in the logo's own units.
    static let eyeLogo = CGPoint(x: 0, y: 528)

    init(body: GuideBody, mark: CGRect, lift: CGFloat) {
        let eye = Self.markPoint(Self.eyeLogo, in: mark)
        let foot = CGPoint(x: mark.midX, y: mark.maxY)
        var m = CGAffineTransform.identity
        m = m.translatedBy(x: body.bx, y: body.by + lift)
        m = m.translatedBy(x: eye.x, y: eye.y).rotated(by: body.rot).translatedBy(x: -eye.x, y: -eye.y)
        m = m.translatedBy(x: foot.x, y: foot.y).scaledBy(x: body.sx, y: body.sy).translatedBy(x: -foot.x, y: -foot.y)
        transform = m
        self.mark = mark
    }

    func apply(_ point: CGPoint) -> CGPoint { point.applying(transform) }

    /// A point of the logo, in its own units, on the mark placed at `mark`.
    static func markPoint(_ logo: CGPoint, in mark: CGRect) -> CGPoint {
        let k = mark.width / OpenPose.logoBox.width
        return CGPoint(x: mark.midX + logo.x * k, y: mark.minY + (logo.y - OpenPose.logoBox.minY) * k)
    }
}

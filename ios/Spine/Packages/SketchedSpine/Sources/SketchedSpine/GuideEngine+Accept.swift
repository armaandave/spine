import CoreGraphics
import Foundation

/// A green check that was tapped, from the tap to the end of what came of it.
struct AcceptState {
    /// Where the check was tapped, in the stage's space.
    var from: V2
    /// Seconds since the tap.
    var t = 0.0
    /// The light has reached his eye.
    var arrived = false
    /// How the save went, once it is known.
    var answer: Bool?
    /// Seconds since the ending began (-1: not yet; it waits for the light to be in his hands, and for the answer).
    var endT = -1.0
}

/// What is drawn of a check being taken, at one step.
struct AcceptKin {
    /// The light on its way from the check: where it is and where it was a moment ago (its trail), how strong it is (0: not
    /// flying) and how big.
    var flight = V2.zero
    var trail = V2.zero
    var flightStrength = 0.0
    var flightSize = 1.0
    /// The thread of light running down the arms: where its head and its tail are along an arm (0 at the wing, 1 at the
    /// fingertips), and how strong it is.
    var head = 0.0
    var tail = 0.0
    var thread = 0.0
    /// How alive his fingertips are, and how far the light has sunk into what he holds (0...1).
    var glow = 0.0
    var sink = 0.0

    static func blend(_ a: AcceptKin, _ b: AcceptKin, _ t: Double) -> AcceptKin {
        var k = b
        // A light that was not flying a step ago did not come from nowhere: it is where it starts.
        if a.flightStrength > 0, b.flightStrength > 0 {
            k.flight = lerp(a.flight, b.flight, t)
            k.trail = lerp(a.trail, b.trail, t)
        } else if b.flightStrength <= 0 {
            k.flight = a.flight
            k.trail = a.trail
        }
        k.flightStrength = lerp(a.flightStrength, b.flightStrength, t)
        k.flightSize = lerp(a.flightSize, b.flightSize, t)
        k.head = lerp(a.head, b.head, t)
        k.tail = lerp(a.tail, b.tail, t)
        k.thread = lerp(a.thread, b.thread, t)
        k.glow = lerp(a.glow, b.glow, t)
        k.sink = lerp(a.sink, b.sink, t)
        return k
    }
}

/// A green check: a light leaves it, flies to his eye the way the person's words do, the eye takes it, and it runs down the
/// arms that hold something and stays in his fingertips until the save is answered.
extension GuideEngine {
    /// The light's flight, and its run down the arms (the two make `Guide.acceptDuration`).
    static let acceptFlight = 0.25
    static let acceptRun = Guide.acceptDuration - acceptFlight
    /// What the answer takes: the light sinking into what he holds, or going out.
    static let acceptSink = 0.55
    static let acceptOut = 0.28
    /// The light's colour: the app's green, brightened.
    static let acceptGreen = V3(0.30, 0.92, 0.52)
    /// How far a saved thing is lifted (points, at most) before it settles back.
    static let acceptLift = 6.0

    /// A check's light is the green burst while it is taken and for a moment after a save: another green one would double it.
    var isQuietAboutGreen: Bool { accept != nil || time < acceptQuietUntil }

    var isAccepting: Bool { accept != nil }

    func accept(from point: V2) {
        guard point.isFinite else { return }
        // One at a time: a second tap on the same check changes nothing.
        if let a = accept, a.endT < 0 { return }
        accept = AcceptState(from: point)
        lookPoint = nil
        cached = nil
        blended = nil
    }

    func acceptEnded(saved: Bool) {
        if accept == nil {
            // A save no check was taken for here: the same ending, from his hands as they are.
            guard saved else { shake(); return }
            var a = AcceptState(from: pivotOut)
            a.t = Guide.acceptDuration - 0.15
            a.arrived = true
            accept = a
        }
        guard accept?.answer == nil else { return }
        accept?.answer = saved
    }

    /// Where along the flight the light is at `seconds` after the tap: the words' own way, slowing into the end.
    static func acceptProgress(_ seconds: Double) -> Double { smooth(seconds / acceptFlight) }

    /// The words' path: straight up in height while the sideways part comes late, so the light lifts and then curves in to
    /// his eye.
    func acceptPoint(_ progress: Double, from: V2) -> V2 {
        let eye = eyeStage()
        return V2(from.x + (eye.x - from.x) * progress * progress, from.y + (eye.y - from.y) * progress)
    }

    /// Where his light is in the stage's space.
    func eyeStage() -> V2 {
        let c = V2(mark.openingCenter)
        return headPoint(V2(
            c.x + gaze.x.x * 0.40 * Double(mark.openingHalf.width), c.y + gaze.x.y * 0.32 * Double(mark.openingHalf.height)
        ))
    }

    func stepAccept(_ dt: Double) {
        guard var a = accept else { return }
        a.t += dt
        if !reduceMotion, !a.arrived {
            // He watches it come.
            gazeTarget = gazeToward(acceptPoint(Self.acceptProgress(a.t), from: a.from))
            nextGlance = max(nextGlance, time + 1.2)
        }
        if !a.arrived, a.t >= (reduceMotion ? 0.12 : Self.acceptFlight) {
            a.arrived = true
            takeLight(from: a.from)
        }
        if let saved = a.answer, a.endT < 0, a.t >= Guide.acceptDuration {
            a.endT = 0
            if saved { liftWhatHeHolds() } else { shake() }
        }
        if a.endT >= 0 {
            a.endT += dt
            if a.endT > (a.answer == true ? Self.acceptSink : Self.acceptOut) {
                // What it did for a save is over; no other green burst for a while after it.
                if a.answer == true { acceptQuietUntil = time + 2.5 }
                accept = nil
                return
            }
        }
        accept = a
    }

    /// The eye takes the light: the words' own flare, in green.
    private func takeLight(from point: V2) {
        sparkTint = Self.acceptGreen
        sparkAmount = 1
        flare = max(flare, reduceMotion ? 0.7 : 1)
        rippleT = 0
        if !reduceMotion {
            dip.v += 0.9
            leanX.v += clamp((point.x - pivot.x.x) / 500, -1, 1) * 0.35
        }
    }

    /// What he holds is lifted a little and let settle again on a soft spring while the light sinks into it.
    private func liftWhatHeHolds() {
        guard !reduceMotion else { return }
        let v = Self.impulse(peak: Self.acceptLift, omega: 12, zeta: 0.66)
        for i in holds.indices where !holds[i].leaving {
            holds[i].offset.v.y -= v
            holds[i].settled = false
        }
    }

    /// The speed that sends a spring (at rest, `omega` and `zeta`) as far as `peak` before it comes back: the first top of
    /// `x(t) = v / wd * exp(-zeta omega t) sin(wd t)` is at `atan(wd / (zeta omega)) / wd`, and is worth `v / omega * exp(...)`.
    static func impulse(peak: Double, omega: Double, zeta: Double) -> Double {
        let damped = omega * (1 - zeta * zeta).squareRoot()
        let at = atan(damped / (zeta * omega)) / damped
        return peak * omega / exp(-zeta * omega * at)
    }

    func acceptKin() -> AcceptKin {
        guard let a = accept else { return AcceptKin() }
        var k = AcceptKin()
        let flight = Self.acceptFlight, run = Self.acceptRun
        // How far into its ending, 0...1 (it begins when the light is in his hands and the answer is in).
        let ending = a.endT < 0 ? 0 : clamp01(a.endT / (a.answer == true ? Self.acceptSink : Self.acceptOut))
        let saved = a.answer == true
        if reduceMotion {
            // No flight and no run: his hands glow, and fade when it is over.
            k.glow = smooth(a.t / 0.25) * (1 - smooth(ending))
            return k
        }
        if a.t < flight {
            let p = Self.acceptProgress(a.t)
            k.flight = acceptPoint(p, from: a.from)
            k.trail = acceptPoint(Self.acceptProgress(max(0, a.t - 0.045)), from: a.from)
            // It keeps its strength until it is close, then is taken in.
            let taken = clamp01((p - 0.82) / 0.18)
            k.flightStrength = 1 - taken * taken
            k.flightSize = 1 - 0.35 * p
        }
        let ran = clamp01((a.t - flight) / run)
        let travel = smooth(ran)
        k.head = travel
        // The tail follows the head; when the head is in the fingertips the thread settles into them.
        k.tail = max(0, travel - 0.4) + 0.3 * smooth((ran - 0.7) / 0.3)
        let arrived = smooth((ran - 0.6) / 0.4)
        let breathing = a.t > Self.acceptFlight + run ? 0.88 + 0.12 * sin(.pi * 2 * (a.t - flight - run) / 1.9) : 1
        k.glow = arrived * breathing
        k.thread = a.t >= flight ? 1 - 0.55 * arrived : 0
        if saved {
            // The light goes into the thing: it swells as it goes, and sinks.
            k.glow *= (1 + 0.45 * sin(.pi * clamp01(ending * 3))) * (1 - smooth((ending - 0.1) / 0.9))
            k.sink = ending
            k.thread *= 1 - smooth(ending * 3)
        } else if a.answer != nil {
            k.glow *= 1 - smooth(ending)
            k.thread *= 1 - smooth(ending * 1.5)
        }
        return k
    }
}

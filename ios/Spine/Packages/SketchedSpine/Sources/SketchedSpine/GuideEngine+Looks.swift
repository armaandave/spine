import CoreGraphics
import Foundation

/// Where he looks between orders, and what he does when he is touched.
extension GuideEngine {
    /// What a look of the wait goes to.
    enum WaitingLook: Int {
        case held, send, person, about
    }

    // MARK: Glances

    /// A glance between orders. While he holds something, every third or so goes to it (the one he has looked at least
    /// lately), and now and then he looks straight at the person; the rest wander about his opening, as they always did.
    func glance(_ rate: Double) {
        let holding = holds.contains { !$0.leaving }
        let heldChance = holding ? [0.0, 0.4, 0.75, 1.0][min(glancesSinceHeld, 3)] : 0
        let personChance = glancesSincePerson < 2 ? 0.0 : (glancesSincePerson >= 9 ? 1.0 : 0.11)
        gazeLean = 0
        if rng.chance(heldChance), lookAtHeld() {
            glancesSinceHeld = 0
            glancesSincePerson += 1
            nextGlance = time + rng.range(1.4, 3.6) / max(rate, 0.1)
        } else if rng.chance(personChance) {
            lookAtPerson()
            glancesSincePerson = 0
            glancesSinceHeld += 1
            nextGlance = time + rng.range(1.8, 3.4) / max(rate, 0.1)
        } else {
            lookAbout()
            glancesSinceHeld += 1
            glancesSincePerson += 1
            nextGlance = time + rng.range(1.2, 4.6) / max(rate, 0.1)
        }
    }

    /// The light goes to a place on one of the things he holds, the one he has looked at least lately, and the head leans a
    /// hair after it. False when he holds nothing.
    @discardableResult
    func lookAtHeld() -> Bool {
        let live = holds.filter { !$0.leaving }
        guard !live.isEmpty else { return false }
        var best = live[0], bestKey = Double.infinity
        for h in live {
            // Never looked at counts as long ago, and a little chance shuffles the ones that are nearly level.
            let key = (heldLooks[h.hold.id] ?? time - 1000) + rng.range(0, 3)
            if key < bestKey {
                best = h
                bestKey = key
            }
        }
        heldLooks[best.hold.id] = time
        let r = best.hold.rest
        let point = V2(r.minX + r.width * rng.range(0.25, 0.75), r.minY + r.height * rng.range(0.2, 0.6))
        gazeTarget = gazeToward(point)
        gazeLean = clamp((point.x - pivot.x.x) / (0.45 * stage.width), -1, 1) * 0.02
        return true
    }

    /// Straight at the person: the light settles in the middle of the opening, a little low, and he blinks as it lands.
    func lookAtPerson() {
        gazeTarget = V2(rng.range(-0.06, 0.06), rng.range(0.3, 0.42))
        gazeLean = 0
        if blinkT < 0 { nextBlink = min(nextBlink, time + rng.range(0.3, 0.6)) }
    }

    /// Somewhere about the opening.
    func lookAbout() {
        let r = rng.next()
        if r < 0.36 {
            gazeTarget = V2(rng.range(-0.35, 0.35), rng.range(-0.2, 0.3))
        } else if r < 0.58 {
            gazeTarget = V2(rng.range(-0.1, 0.1), rng.range(0.25, 0.45))
        } else if r < 0.84 {
            gazeTarget = V2((rng.chance(0.5) ? -1 : 1) * rng.range(0.55, 1), rng.range(-0.25, 0.45))
        } else {
            gazeTarget = V2(rng.range(-0.5, 0.5), rng.range(-0.7, -0.3))
        }
    }

    /// The wait for the check: the card, then the send button, three times over so it is clear what he waits for. After that
    /// he watches the card and the button by turns, never the same way twice running, now and then the person, now and then
    /// somewhere else, so a minute of it never repeats.
    func waitingGlance() {
        waitingStep += 1
        let send = sendPoint ?? V2(stage.width - 42, stage.height - 120)
        let across = clamp((send.x - pivot.x.x) / (0.45 * stage.width), -1, 1)
        var look: WaitingLook
        if waitingStep <= 6 {
            look = waitingStep % 2 == 1 ? .held : .send
        } else {
            repeat {
                let r = rng.next()
                look = r < 0.36 ? .held : (r < 0.6 ? .send : (r < 0.78 ? .person : .about))
            } while look.rawValue == lastWaitingLook
        }
        lastWaitingLook = look.rawValue
        gazeLean = 0
        var dwell: Double
        switch look {
        case .held:
            if !lookAtHeld() {
                gazeTarget = V2(-0.1, 0.78)
                gazeLean = -0.012
            }
            dwell = waitingStep <= 6 ? rng.range(1.3, 2.0) : rng.range(1.2, 3.2)
        case .send:
            gazeTarget = V2(0.85 * across, 0.5)
            gazeLean = 0.04 * across
            dwell = waitingStep <= 6 ? rng.range(0.9, 1.4) : rng.range(0.8, 1.8)
        case .person:
            lookAtPerson()
            dwell = rng.range(1.6, 3.2)
        case .about:
            lookAbout()
            dwell = rng.range(0.8, 2.0)
        }
        nextWaitingStep = time + dwell
    }

    // MARK: Being touched

    /// A tap on him: the light looks up at the person, he leans back a little and settles (about half a second), and it is
    /// never quite the same twice running. Three in quick succession and he looks at them a good while longer, and blinks,
    /// slowly. No words. With Reduce Motion only the light answers.
    func poke() {
        guard hasAppeared, appearT < 0 || appearT > 0.5 else { return }
        pokeTimes.removeAll { time - $0 > 2.6 }
        pokeTimes.append(time)
        let often = pokeTimes.count >= 3
        // Four ways of being startled, and never the one he just did.
        var kind = Int(rng.range(0, 4)) % 4
        if kind == lastPokeKind { kind = (kind + 1 + Int(rng.range(0, 3)) % 3) % 4 }
        lastPokeKind = kind
        let ways: [(look: V2, dip: Double, roll: Double, flare: Double)] = [
            (V2(0.00, -0.42), -1.0, 0.16, 0.45),
            (V2(0.14, -0.52), -0.8, -0.18, 0.35),
            (V2(-0.16, -0.36), -1.2, 0.10, 0.55),
            (V2(0.06, -0.58), -0.9, -0.12, 0.40),
        ]
        let way = ways[kind]
        let jitter = rng.range(0.85, 1.15)
        pokeGaze = way.look + V2(rng.range(-0.05, 0.05), rng.range(-0.05, 0.05))
        pokeLookUntil = time + (often ? 2.4 : rng.range(0.9, 1.2))
        nextGlance = max(nextGlance, pokeLookUntil + 0.6)
        nextWaitingStep = max(nextWaitingStep, pokeLookUntil + 0.4)
        nextScan = max(nextScan, pokeLookUntil)
        gazeLean = 0
        gazeTarget = pokeGaze
        flare = max(flare, way.flare * jitter)
        if !reduceMotion {
            dip.v += way.dip * jitter
            roll.v += way.roll * jitter
            if kind == 3 { kicks.append((time + 0.2, 0.5)) }
        }
        if often {
            slowBlinkAt = time + 0.55
            nextBlink = max(nextBlink, slowBlinkAt + 0.9)
            pokeTimes.removeAll()
        }
    }
}

import SwiftUI
import XCTest
@testable import SketchedSpine

/// What he does with a green check being taken, with words being typed, and with a stack of things: each rule once. The
/// simulation runs on a manual clock, so every run is the same.
@MainActor
final class GuideAcceptTests: XCTestCase {
    private let head = CGPoint(x: 201, y: 170)
    private let button = CGPoint(x: 330, y: 760)
    private let card = Guide.Hold(
        id: "card", rest: CGRect(x: 36, y: 330, width: 330, height: 190),
        grips: [CGPoint(x: 0.12, y: 0), CGPoint(x: 0.88, y: 0)]
    )

    private func makeGuide(reduceMotion: Bool = false) -> Guide {
        GuideEngine.sessionHasEntered = true
        let g = Guide(mark: { rect in TestMark().path(in: rect) })
        g.isManual = true
        g.reduceMotion = reduceMotion
        g.place(head: head, height: 90, animated: false)
        g.mood = .offering
        g.hold([card])
        g.advance(by: 4)
        return g
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(Double(a.x - b.x), Double(a.y - b.y)) }

    private func frame(_ g: Guide) -> GuideFrame { g.engine.currentFrame() }

    private func lit(_ list: [StrandDraw]) -> [StrandDraw] { list.filter { $0.tint != nil } }

    // MARK: A check taken

    func testTheLightFliesFromTheCheckToHisEyeThenTheEyeTakesItAndItRunsDownTheArmsThatHoldSomething() {
        let g = makeGuide()
        XCTAssertTrue(lit(frame(g).strands + frame(g).tips).isEmpty)
        g.accept(from: button)
        XCTAssertTrue(g.isAccepting, "the front layer shows from the tap, even with nothing held")
        g.advance(by: 0.004)
        let start = frame(g).flight
        XCTAssertNotNil(start)
        XCTAssertLessThan(distance(start?.to ?? .zero, button), 4, "it leaves the check")

        g.advance(by: 0.12)
        let eye = g.engine.eyeStage()
        let mid = frame(g).flight
        XCTAssertNotNil(mid)
        let at = mid?.to ?? .zero
        XCTAssertLessThan(Double(at.y), Double(button.y) - 100, "it lifts first, as the words do")
        XCTAssertGreaterThan(distance(at, eye.cg), 30, "and is still on its way")
        XCTAssertTrue(lit(frame(g).strands).isEmpty, "nothing runs down the arms before the eye has it")

        g.advance(by: 0.14)
        XCTAssertNil(frame(g).flight, "it is in the eye a quarter of a second after the tap")
        XCTAssertGreaterThan(frame(g).eye.flare, 0.6, "which flares")
        XCTAssertGreaterThan(frame(g).eye.tint.y, frame(g).eye.tint.x + 0.3, "green")

        g.advance(by: 0.08)
        XCTAssertEqual(lit(frame(g).strands).count, 10, "all five strands of both arms that hold something carry it")
        g.advance(by: Guide.acceptDuration)
        XCTAssertEqual(lit(frame(g).tips).count, 10, "and it is in every fingertip")
        XCTAssertFalse(frame(g).tipGlints.isEmpty)
        // It stays, breathing, for as long as the save takes.
        var least = 1.0, most = 0.0
        for _ in 0 ..< 240 {
            g.advance(by: 1.0 / 60)
            let glow = frame(g).tipGlints.map(\.strength).max() ?? 0
            least = min(least, glow)
            most = max(most, glow)
        }
        XCTAssertGreaterThan(least, 0.35, "still alive after four seconds")
        XCTAssertGreaterThan(most - least, 0.02, "gently")
    }

    func testASavedCheckLiftsWhatHeHoldsAboutSixPointsAndLetsItSettleWhileTheLightSinksIn() {
        let g = makeGuide()
        g.accept(from: button)
        g.acceptEnded(saved: true)
        // The answer came before the light was in his hands: nothing lifts until it is.
        g.advance(by: Guide.acceptDuration - 0.05)
        XCTAssertEqual(g.pose("card").offset.height, 0, accuracy: 1e-6)
        var highest = 0.0
        var settled = false
        for _ in 0 ..< 240 {
            g.advance(by: 1.0 / 120)
            highest = min(highest, g.pose("card").offset.height)
            if g.engine.movingIDs.isEmpty { settled = true }
        }
        XCTAssertEqual(highest, -6, accuracy: 1.0, "up about six points")
        XCTAssertTrue(settled, "and back, at rest")
        XCTAssertEqual(g.pose("card").offset.height, 0, accuracy: 0.05)
        XCTAssertFalse(g.engine.isAccepting)
        XCTAssertTrue(lit(frame(g).tips).isEmpty, "the light is in the thing")
    }

    func testACheckThatWasNotSavedPutsTheLightOutAndHeShakesHisHead() {
        let g = makeGuide()
        g.accept(from: button)
        // A slow answer: the light has been breathing in his hands for seconds.
        g.advance(by: 3)
        XCTAssertGreaterThan(frame(g).tipGlints.map(\.strength).max() ?? 0, 0.3)
        g.acceptEnded(saved: false)
        g.advance(by: 0.02)
        XCTAssertGreaterThanOrEqual(g.engine.shakeT, 0, "no")
        for _ in 0 ..< 80 { g.advance(by: 1.0 / 120) }
        XCTAssertTrue(lit(frame(g).tips).isEmpty, "the light is out")
        XCTAssertEqual(g.pose("card").offset.height, 0, accuracy: 1e-6, "and nothing was lifted")
        XCTAssertFalse(g.engine.isAccepting)
    }

    func testWithReduceMotionThereIsNoFlightAndHisHandsGlowAndFade() {
        let g = makeGuide(reduceMotion: true)
        g.accept(from: button)
        var flew = false
        for _ in 0 ..< 60 {
            g.advance(by: 1.0 / 120)
            if frame(g).flight != nil || !lit(frame(g).strands).isEmpty { flew = true }
        }
        XCTAssertFalse(flew, "no light flies and none runs")
        XCTAssertEqual(lit(frame(g).tips).count, 10, "his hands glow")
        g.acceptEnded(saved: true)
        g.advance(by: 1)
        XCTAssertTrue(lit(frame(g).tips).isEmpty, "and fade")
        XCTAssertEqual(g.pose("card").offset, .zero, "nothing is lifted")
    }

    func testACheckLightIsTheGreenBurstSoNoSecondOneDoublesIt() {
        let g = makeGuide()
        g.accept(from: button)
        g.advance(by: 0.4)
        let before = g.engine.sparkAmount
        g.spark(.green)
        g.mood = .pleased
        XCTAssertEqual(g.engine.sparkAmount, before, accuracy: 1e-12, "the stage's own green burst stays quiet while a check is taken")
        g.acceptEnded(saved: true)
        g.advance(by: 1.0)
        let after = g.engine.sparkAmount
        g.mood = .offering
        g.mood = .pleased
        XCTAssertEqual(g.engine.sparkAmount, after, accuracy: 1e-12, "and for a moment after it was saved")
        g.advance(by: 4)
        g.mood = .resting
        g.spark(.green)
        XCTAssertEqual(g.engine.sparkAmount, 1, accuracy: 1e-12, "later, a burst is a burst again")
    }

    // MARK: Words being typed

    func testEachLetterIsOneSmallLightDownTheSpineIntoHisEyeAndADeleteSendsOneBackUp() {
        let g = makeGuide()
        g.mood = .listening
        g.advance(by: 2)
        g.hear(deleted: false)
        XCTAssertEqual(g.engine.signals.count, 1)
        XCTAssertTrue(g.engine.signals[0].heard)
        XCTAssertFalse(g.engine.signals[0].up)
        let start = g.engine.signals[0].d
        g.advance(by: 0.1)
        XCTAssertLessThan(g.engine.signals[0].d, start - 20, "it comes down")
        var arrived = 0.1
        while !g.engine.signals.isEmpty, arrived < 2 {
            g.advance(by: 1.0 / 120)
            arrived += 1.0 / 120
        }
        XCTAssertLessThan(arrived, 0.8, "into his eye, quickly")
        XCTAssertGreaterThan(g.engine.pulseLevel, 0, "which stirs it, a little")
        XCTAssertLessThan(g.engine.pulseLevel, 0.15)

        g.hear(deleted: true)
        XCTAssertTrue(g.engine.signals[0].up)
        XCTAssertEqual(g.engine.signals[0].d, -g.engine.signalCarry(), accuracy: 1e-9, "it leaves from the eye")
        g.advance(by: 0.04)
        XCTAssertFalse(frame(g).eye.carried.isEmpty, "up through his head")
        var top = 0.0
        for _ in 0 ..< 240 {
            g.advance(by: 1.0 / 120)
            if let s = g.engine.signals.first { top = max(top, s.d) }
        }
        XCTAssertGreaterThan(top, 40, "up the spine")
        XCTAssertTrue(g.engine.signals.isEmpty, "and off the top")
    }

    func testFastTypingIsRainAndNotAStrobe() {
        let g = makeGuide()
        g.mood = .listening
        g.advance(by: 2)
        var alive = 0
        var arrivals: [Double] = []
        var before = 0
        for i in 0 ..< 480 {
            // Twelve letters a second for four seconds.
            if i % 10 == 0 { g.hear(deleted: false) }
            g.advance(by: 1.0 / 120)
            alive = max(alive, g.engine.signals.count)
            if g.engine.signals.count < before { arrivals.append(g.engine.time) }
            before = g.engine.signals.count
        }
        XCTAssertLessThanOrEqual(alive, GuideEngine.hearCap, "only so many at once")
        XCTAssertGreaterThan(arrivals.count, 20, "but a steady fall of them")
        // No two arrive at the same moment, so the eye never flashes with a whole handful of them.
        var together = 0
        for (a, b) in zip(arrivals, arrivals.dropFirst()) where b - a < 0.004 { together += 1 }
        XCTAssertLessThan(Double(together), 0.1 * Double(arrivals.count))
        for p in frame(g).spine.pulses { XCTAssertLessThan(p.strength, 0.9) }
    }

    func testHearingWordsBrightensHimASmidgeAndOnlyThatWithReduceMotion() {
        for reduce in [false, true] {
            let g = makeGuide(reduceMotion: reduce)
            g.mood = .listening
            g.advance(by: 3)
            let quiet = frame(g).eye.intensity
            for _ in 0 ..< 8 {
                g.hear(deleted: false)
                g.advance(by: 0.05)
            }
            XCTAssertGreaterThan(frame(g).eye.intensity, quiet + 0.03, "a little brighter")
            XCTAssertLessThan(frame(g).eye.intensity, quiet + 0.2, "never much")
            if reduce { XCTAssertTrue(g.engine.signals.isEmpty, "and no lights") }
            g.advance(by: 4)
            XCTAssertEqual(frame(g).eye.intensity, quiet, accuracy: 0.06, "it fades when the words stop")
        }
    }

    // MARK: Things moved by something else

    func testAThingThatFollowsIsHeldWhereItIsToldAtOnceAndOneThatDoesNotIsDisplacedAndSprungBack() {
        func poster(_ x: Double, follows: Bool) -> Guide.Hold {
            Guide.Hold(id: "p", rest: CGRect(x: x, y: 330, width: 112, height: 168), follows: follows)
        }
        for follows in [false, true] {
            let g = makeGuide()
            g.hold([poster(100, follows: follows)])
            g.advance(by: 3)
            var displaced = 0.0, apart = 0.0
            // A swipe: six points to the side every frame.
            for i in 1 ... 30 {
                let x = 100 + Double(i) * 6
                g.hold([poster(x, follows: follows)])
                g.advance(by: 1.0 / 60)
                displaced = max(displaced, abs(g.pose("p").offset.width))
                for rope in g.engine.ropes where rope.holdID == "p" {
                    let tip = rope.nodes[rope.nodes.count - 1]
                    apart = max(apart, abs(tip.x - (x + 56 + rope.bias * 3.2 * g.engine.height.x / 90)))
                }
                XCTAssertFalse(g.engine.isCalm, "its strands are drawn every frame while it is moved")
            }
            if follows {
                XCTAssertEqual(displaced, 0, accuracy: 1e-6, "it is drawn where it is told")
                XCTAssertLessThan(apart, 1.0, "and his strands are on it, not behind it")
            } else {
                XCTAssertGreaterThan(displaced, 10, "a thing that is not moved by anything else glides from where it was")
            }
            g.advance(by: follows ? 0.5 : 4)
            XCTAssertTrue(g.engine.movingIDs.isEmpty, "at rest again a moment after the last change")
        }
    }

    /// The keyboard's ride, a frame at a time: he and the card go up by different ways, and down again.
    func testCarriedWithWhatHeHoldsHisArmsKeepTheirShapeAndItIsAllDrawnInThatFrame() {
        func card(_ y: Double) -> Guide.Hold {
            Guide.Hold(
                id: "card", rest: CGRect(x: 16, y: y, width: 370, height: 130),
                grips: [CGPoint(x: 0.1, y: 0), CGPoint(x: 0.9, y: 0)], follows: true
            )
        }
        let g = makeGuide()
        g.place(head: CGPoint(x: 201, y: 240), height: 110, animated: false)
        g.hold([card(384)])
        g.advance(by: 3)
        for goesUp in [true, false] {
            for i in 1 ... 20 {
                let x = Double(i) / 60 * 2 * .pi / 0.25
                let along = 1 - (1 + x) * exp(-x)
                let way = goesUp ? along : 1 - along
                let top = 384 - 167 * way
                g.advance(by: 1.0 / 60)
                g.carry(head: CGPoint(x: 201, y: 240 - 130 * way), height: 110 - 20 * way, holds: [card(top)])

                let drawn = g.engine.currentBlend()
                XCTAssertEqual(drawn.pivot.y, g.engine.restPivot().y, accuracy: 6, "he is there, but for how he breathes")
                for arm in drawn.arms {
                    XCTAssertEqual(arm.nodes.last?.y ?? 0, top, accuracy: 0.01, "his hands are on its edge")
                    XCTAssertLessThan(arm.nodes.map(\.y).max() ?? .infinity, top + 1, "no part of an arm hangs across it")
                }
            }
        }
    }

    func testCarriedToWhereHeIsNothingOfHimMoves() {
        let g = makeGuide()
        g.carry(head: head, height: 90, holds: [card])
        let before = g.engine.ropes.map(\.nodes)
        for _ in 0 ..< 60 { g.carry(head: head, height: 90, holds: [card]) }
        for (now, then) in zip(g.engine.ropes.map(\.nodes), before) {
            for (a, b) in zip(now, then) { XCTAssertEqual((a - b).length, 0, accuracy: 1e-6, "how he sways does not add up") }
        }
    }

    // MARK: Stacked things

    func testOneMoreForAStackHeHoldsDropsOutFromUnderTheOneItHangsFromAndOneLessFadesWhereItHangs() {
        let g = makeGuide()
        let top = Guide.Hold(id: "top", rest: CGRect(x: 36, y: 330, width: 330, height: 80), grips: [CGPoint(x: 0.12, y: 0), CGPoint(x: 0.88, y: 0)])
        let middle = Guide.Hold(id: "middle", rest: CGRect(x: 36, y: 418, width: 330, height: 80), hangsFrom: "top")
        let last = Guide.Hold(id: "last", rest: CGRect(x: 36, y: 506, width: 330, height: 80), hangsFrom: "middle")
        g.hold([top])
        g.advance(by: 3)

        g.hold([top, middle, last])
        for _ in 0 ..< 120 {
            let middleTop = middle.rest.minY + g.pose("middle").offset.height
            XCTAssertGreaterThan(middleTop, top.rest.maxY - 1, "never across the top one")
            XCTAssertGreaterThan(last.rest.minY + g.pose("last").offset.height, middleTop + middle.rest.height - 1, "nor the next across that")
            g.advance(by: 1.0 / 120)
        }
        g.advance(by: 2)
        XCTAssertEqual(g.pose("last").opacity, 1)

        g.hold([top])
        g.advance(by: 0.1)
        for id in ["middle", "last"] {
            XCTAssertEqual(g.pose(id).offset, .zero)
            XCTAssertEqual(g.pose(id).scale, 1)
            XCTAssertLessThan(g.pose(id).opacity, 0.7)
        }
        g.advance(by: 0.3)
        XCTAssertEqual(g.engine.heldIDs, ["top"])
    }

    func testOnlyTheTopOfAStackIsGrippedAndTheOnesUnderItHangFromTheOneAboveByTwoShortStrands() {
        let g = makeGuide()
        func stack(_ hanging: Bool) -> [Guide.Hold] {
            [
                Guide.Hold(id: "top", rest: CGRect(x: 36, y: 330, width: 330, height: 110), grips: [CGPoint(x: 0.12, y: 0), CGPoint(x: 0.88, y: 0)]),
                Guide.Hold(id: "middle", rest: CGRect(x: 36, y: 452, width: 330, height: 110), hangsFrom: hanging ? "top" : nil),
                Guide.Hold(id: "last", rest: CGRect(x: 36, y: 574, width: 330, height: 110), hangsFrom: hanging ? "middle" : nil),
            ]
        }
        g.hold(stack(true))
        g.advance(by: 3)
        let gripped = Set(g.engine.ropes.compactMap(\.holdID))
        XCTAssertEqual(gripped, ["top"], "his strands hold the top one only")
        XCTAssertEqual(g.engine.hangers.count, 4, "two short strands under each of the two that hang")
        for hanger in g.engine.hangers {
            let first = hanger.rope.nodes.first ?? .zero, last = hanger.rope.nodes.last ?? .zero
            XCTAssertLessThan((last - first).length, 40, "short")
            XCTAssertGreaterThan(last.y, first.y, "from above, down")
        }
        // They follow the things as they move.
        g.hold(stack(true).map { Guide.Hold(id: $0.id, rest: $0.rest.offsetBy(dx: 0, dy: 30), grips: $0.grips, hangsFrom: $0.hangsFrom) })
        g.advance(by: 4)
        for hanger in g.engine.hangers { XCTAssertGreaterThan(hanger.rope.nodes.first?.y ?? 0, 450, "with them") }

        // The default is as it was: without `hangsFrom` he holds each, and nothing hangs.
        g.hold(stack(false))
        g.advance(by: 3)
        XCTAssertEqual(Set(g.engine.ropes.compactMap(\.holdID)), ["top", "middle", "last"])
        XCTAssertTrue(g.engine.hangers.isEmpty)
        // A thing that hangs from one he does not hold is held like any other.
        g.hold([Guide.Hold(id: "orphan", rest: card.rest, grips: card.grips, hangsFrom: "nothing")])
        g.advance(by: 3)
        XCTAssertEqual(Set(g.engine.ropes.compactMap(\.holdID)), ["orphan"])
        XCTAssertTrue(g.engine.hangers.isEmpty)
    }
}

import SwiftUI
import XCTest
@testable import SketchedSpine

/// The Guide's pure parts: how his body settles, what a long gap does, how a let-go thing goes away, and what Reduce Motion
/// takes out. The simulation runs on a manual clock, so every run is the same.
@MainActor
final class GuideTests: XCTestCase {
    private let head = CGPoint(x: 201, y: 170)
    private let card = Guide.Hold(
        id: "card", rest: CGRect(x: 36, y: 330, width: 330, height: 190),
        grips: [CGPoint(x: 0.12, y: 0), CGPoint(x: 0.88, y: 0)]
    )
    private let posters = [
        Guide.Hold(id: "a", rest: CGRect(x: 24, y: 360, width: 112, height: 168)),
        Guide.Hold(id: "b", rest: CGRect(x: 145, y: 330, width: 112, height: 168)),
        Guide.Hold(id: "c", rest: CGRect(x: 266, y: 360, width: 112, height: 168)),
    ]

    /// `firstInSession` is whether this is the first time the tab opens in this process (the long arrival) or a later one
    /// (the short one).
    private func makeGuide(reduceMotion: Bool = false, firstInSession: Bool = true) -> Guide {
        GuideEngine.sessionHasEntered = !firstInSession
        let g = Guide(mark: { rect in TestMark().path(in: rect) })
        g.isManual = true
        g.reduceMotion = reduceMotion
        g.place(head: head, height: 90, animated: false)
        return g
    }

    /// Where the neck joint rests for a head centred at `head`.
    private func restPivot(height: Double = 90) -> V2 {
        V2(Double(head.x), Double(head.y) - (0.5 - HeadFrame.inset) * height)
    }

    private func assertFinite(_ g: Guide, _ note: String, file: StaticString = #filePath, line: UInt = #line) {
        let f = g.engine.currentFrame()
        XCTAssertTrue(f.head.pivot.x.isFinite && f.head.pivot.y.isFinite && f.head.roll.isFinite, "head \(note)", file: file, line: line)
        XCTAssertTrue(f.head.height.isFinite && f.head.height > 1, "height \(note)", file: file, line: line)
        for b in f.spine.bones {
            XCTAssertTrue(
                b.center.x.isFinite && b.center.y.isFinite && b.rotation.isFinite && b.scale.isFinite && b.scale > 0, "bone \(note)",
                file: file, line: line
            )
        }
        for s in f.strands + f.tips {
            let box = s.path.boundingRect
            XCTAssertTrue(
                box.minX.isFinite && box.maxX.isFinite && box.minY.isFinite && box.maxY.isFinite, "strand \(note)", file: file, line: line
            )
        }
        for p in g.engine.nodes { XCTAssertTrue(p.isFinite, "spine \(note)", file: file, line: line) }
        for r in g.engine.ropes { for p in r.nodes { XCTAssertTrue(p.isFinite, "arm \(note)", file: file, line: line) } }
        for id in g.heldIDs + posters.map(\.id) + ["card"] {
            let pose = g.pose(id)
            XCTAssertTrue(
                pose.offset.width.isFinite && pose.offset.height.isFinite && pose.scale.isFinite && pose.opacity.isFinite,
                "pose \(note)", file: file, line: line
            )
        }
    }

    // MARK: Settling

    func testHeadSettlesAtItsPlaceAfterTravelling() {
        let g = makeGuide()
        g.place(head: CGPoint(x: 261, y: 220), height: 70, animated: true)
        g.advance(by: 12)
        let rest = V2(261, 220 - (0.5 - HeadFrame.inset) * 70)
        // He breathes and drifts a little, so "at rest" is within a few points of the place, never far.
        XCTAssertLessThan((g.engine.pivotOut - rest).length, 7)
        XCTAssertEqual(g.engine.height.x, 70, accuracy: 1.5)
    }

    func testHeadHangsStillWithReduceMotionWhateverHeIsAskedToDo() {
        let g = makeGuide(reduceMotion: true)
        // A mood may lean him a little (a pose, eased in), but no gesture moves his head and nothing sways.
        for mood in [Guide.Mood.resting, .waiting, .thinking, .speaking, .listening, .offering, .pleased, .puzzled] {
            g.mood = mood
            g.advance(by: 4)
            let settledPivot = g.engine.pivotOut
            let settledRoll = g.engine.currentFrame().head.roll
            g.shake()
            g.take(from: CGPoint(x: 350, y: 800))
            for _ in 0 ..< 240 {
                g.advance(by: 1.0 / 60)
                XCTAssertEqual((g.engine.pivotOut - settledPivot).length, 0, accuracy: 0.01, "\(mood)")
                XCTAssertEqual(g.engine.currentFrame().head.roll, settledRoll, accuracy: 1e-3, "\(mood)")
            }
        }
        g.mood = .resting
        g.advance(by: 8)
        XCTAssertEqual((g.engine.pivotOut - restPivot()).length, 0, accuracy: 0.01)
        XCTAssertEqual(g.engine.currentFrame().head.roll, 0, accuracy: 1e-6)
    }

    func testHeldThingIsThereFromTheStartAndSettlesAtItsRestRect() {
        let g = makeGuide()
        g.mood = .offering
        g.hold([card])
        g.advance(by: 0.25)
        XCTAssertGreaterThan(g.pose("card").opacity, 0.5, "it is there, tappable, from the start")
        g.advance(by: 3.75)
        let pose = g.pose("card")
        XCTAssertEqual(pose.offset.width, 0, accuracy: 0.05)
        XCTAssertEqual(pose.offset.height, 0, accuracy: 0.05)
        XCTAssertEqual(pose.angle.radians, 0, accuracy: 0.001)
        XCTAssertEqual(pose.scale, 1, accuracy: 0.001)
        XCTAssertEqual(pose.opacity, 1, accuracy: 0.001)
        XCTAssertFalse(pose.isLeaving)
        XCTAssertTrue(g.engine.movingIDs.isEmpty, "a settled thing needs no ticking")
    }

    func testAThingWhosePlaceChangesIsMovingAtOnceAndGlidesFromWhereItWas() {
        let g = makeGuide()
        g.mood = .offering
        g.hold([card])
        g.advance(by: 4)
        XCTAssertTrue(g.engine.movingIDs.isEmpty)

        let moved = Guide.Hold(id: "card", rest: card.rest.offsetBy(dx: 0, dy: -90), grips: card.grips)
        g.hold([moved])

        XCTAssertEqual(g.engine.movingIDs, ["card"], "its view has to tick from the first frame it is laid out at the new place")
        XCTAssertEqual(g.pose("card").offset.height, 90, accuracy: 1e-6, "in the frame it is told, it is drawn where it was")
        g.advance(by: 1.0 / 60)
        XCTAssertEqual(g.pose("card").offset.height, 90, accuracy: 10, "it is still about where it was")
        g.advance(by: 4)
        XCTAssertEqual(g.pose("card").offset.height, 0, accuracy: 0.05)
        XCTAssertTrue(g.engine.movingIDs.isEmpty)
    }

    func testWithReduceMotionAThingWhosePlaceChangesIsAtItsNewPlaceAtOnce() {
        let g = makeGuide(reduceMotion: true)
        g.hold([card])
        g.advance(by: 2)
        XCTAssertTrue(g.engine.movingIDs.isEmpty)

        g.hold([Guide.Hold(id: "card", rest: card.rest.offsetBy(dx: 30, dy: -90), grips: card.grips)])
        XCTAssertEqual(g.pose("card").offset, .zero, "no glide: it is there in the frame it is told")
        g.advance(by: 1.0 / 60)
        XCTAssertEqual(g.pose("card").offset, .zero)
        let state = g.engine.holds[0]
        for rope in g.engine.ropes where rope.holdID == "card" {
            XCTAssertLessThan((rope.nodes[rope.nodes.count - 1] - state.gripStage(rope.gripIndex)).length, 1e-6, "and so are his hands")
        }
        g.advance(by: 1.0 / 60)
        XCTAssertTrue(g.engine.movingIDs.isEmpty, "its view may stop ticking: nothing is left to glide")
    }

    func testTheStrandsMeetTheThingsGrips() {
        let g = makeGuide()
        g.hold([card])
        g.advance(by: 4)
        let holdsCard = g.engine.ropes.filter { $0.holdID == "card" }
        XCTAssertEqual(holdsCard.count, 2, "a wide card is held by two arms")
        let state = g.engine.holds[0]
        for rope in holdsCard {
            let grip = state.gripStage(rope.gripIndex)
            XCTAssertLessThan((rope.nodes[rope.nodes.count - 1] - grip).length, 6)
        }
    }

    // MARK: Letting go

    func testALetGoThingGoesAwayQuickly() {
        let g = makeGuide()
        g.hold([card])
        g.advance(by: 3)
        g.hold([])
        g.advance(by: 0.1)
        XCTAssertTrue(g.pose("card").isLeaving, "it takes no taps once he has let go")
        XCTAssertEqual(g.engine.heldIDs, ["card"], "the stage keeps its view while it leaves")
        g.advance(by: 0.3)
        XCTAssertEqual(g.pose("card").opacity, 0, accuracy: 1e-9)
        XCTAssertTrue(g.engine.heldIDs.isEmpty)
        XCTAssertTrue(g.engine.holds.isEmpty)
        XCTAssertTrue(g.engine.ropes.filter { !$0.isBase && $0.holdID == nil }.allSatisfy { $0.weight < 0.01 })
    }

    func testAPutAwayThingTakesItsFingertipsWithIt() {
        let g = makeGuide()
        g.hold([card])
        g.advance(by: 3)
        XCTAssertFalse(g.engine.currentFrame().tips.isEmpty)
        g.hold([])
        var gone = false
        for _ in 0 ..< 240 {
            g.advance(by: 1.0 / 240)
            let tips = g.engine.currentFrame().tips.count
            if tips == 0 { gone = true } else { XCTAssertFalse(gone, "the fingertips do not flash back once he has put it away") }
        }
        XCTAssertTrue(gone)
    }

    func testAThingTakenBackWhileLeavingStays() {
        let g = makeGuide()
        g.hold([card])
        g.advance(by: 3)
        g.hold([])
        g.advance(by: 0.05)
        g.hold([card])
        g.advance(by: 3)
        XCTAssertFalse(g.pose("card").isLeaving)
        XCTAssertEqual(g.pose("card").opacity, 1, accuracy: 0.001)
    }

    func testNewThingsReplaceOldOnesWithoutWaiting() {
        let g = makeGuide()
        g.hold(posters)
        g.advance(by: 3)
        g.hold([card])
        g.advance(by: 0.35)
        XCTAssertGreaterThan(g.pose("card").opacity, 0.5)
        for p in posters { XCTAssertEqual(g.pose(p.id).opacity, 0, accuracy: 1e-9, p.id) }
    }

    func testAThingHeIsNotHoldingIsNowhere() {
        let g = makeGuide()
        XCTAssertEqual(g.pose("nothing"), .gone)
    }

    // MARK: Staying finite

    func testNothingBlowsUpAfterLongGapsAndHardOrders() {
        let g = makeGuide()
        let moods: [Guide.Mood] = [.thinking, .speaking, .offering, .waiting, .pleased, .puzzled, .listening, .resting]
        for (i, mood) in moods.enumerated() {
            g.mood = mood
            g.hold(i % 2 == 0 ? posters : [card])
            g.advance(by: 1e9)
            assertFinite(g, "after a huge gap in \(mood)")
            g.advance(by: 0.0001)
            g.advance(by: 3600)
            g.shake()
            g.spark(.green)
            g.take(from: CGPoint(x: 9999, y: -9999))
            g.look(at: CGPoint(x: -5000, y: 12000))
            g.climb = CGFloat(i) * 4000
            g.place(head: CGPoint(x: 9e3, y: -9e3), height: 4000, animated: true)
            g.advance(by: 2)
            g.place(head: head, height: 0.0001, animated: true)
            g.place(head: CGPoint(x: CGFloat.nan, y: 1), height: 90, animated: true)
            g.place(head: head, height: 90, animated: true)
            g.advance(by: 2)
            assertFinite(g, "after hard orders in \(mood)")
        }
        g.advance(by: .infinity)
        g.advance(by: .nan)
        g.advance(by: -3)
        assertFinite(g, "after nonsense durations")
    }

    func testAHugeGapIsCappedNotSimulatedInFull() {
        let g = makeGuide()
        let before = g.engine.time
        g.advance(by: 100_000)
        XCTAssertLessThanOrEqual(g.engine.time - before, 5.01, "a pause is a few seconds of simulation at most")
    }

    func testTheWhipsAreBounded() {
        let g = makeGuide()
        g.mood = .offering
        for _ in 0 ..< 30 {
            g.hold(posters)
            g.advance(by: 0.2)
            g.hold([card])
            g.advance(by: 0.2)
            g.shake()
            g.advance(by: 0.3)
        }
        let f = g.engine.currentFrame()
        XCTAssertLessThan(abs(f.head.roll), 0.5)
        XCTAssertLessThan(abs(f.head.pivot.x - 201), 80)
        XCTAssertLessThan(abs(f.head.pivot.y - restPivot().y), 80)
    }

    // MARK: The views' clock (what a TimelineView feeds him)

    private func realClockGuide() -> Guide {
        GuideEngine.sessionHasEntered = false
        let g = Guide(mark: { rect in TestMark().path(in: rect) })
        g.place(head: head, height: 90, animated: false)
        return g
    }

    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    func testTheViewsClockGivesTheSameAt60And120Hertz() {
        func run(_ rate: Double) -> Guide {
            let g = realClockGuide()
            g.mood = .thinking
            g.hold(posters)
            for i in 0 ... Int(3 * rate) { _ = g.tick(t0.addingTimeInterval(Double(i) / rate)) }
            return g
        }
        let a = run(60), b = run(120)
        XCTAssertLessThan((a.engine.pivotOut - b.engine.pivotOut).length, 0.6)
        for i in stride(from: 0, to: a.engine.nodes.count, by: 6) {
            XCTAssertLessThan((a.engine.nodes[i] - b.engine.nodes[i]).length, 1.5, "spine node \(i)")
        }
        XCTAssertEqual(a.pose("b").offset.height, b.pose("b").offset.height, accuracy: 0.6)
    }

    func testTwoViewsInOneDisplayFrameShareOneStep() {
        let g = realClockGuide()
        _ = g.tick(t0)
        _ = g.tick(t0.addingTimeInterval(1.0 / 60))
        let time = g.engine.time
        // GuideFront and a GuideHeld asking in the same display frame (the timeline dates differ by microseconds at most).
        _ = g.tick(t0.addingTimeInterval(1.0 / 60))
        _ = g.tick(t0.addingTimeInterval(1.0 / 60 + 0.0005))
        XCTAssertEqual(g.engine.time, time, accuracy: 1e-12)
    }

    func testAThingAtRestAskingWithAnOldDateNeverMovesHimBack() {
        let g = realClockGuide()
        g.hold([card])
        for i in 0 ..< 300 { _ = g.tick(t0.addingTimeInterval(Double(i) / 60)) }
        XCTAssertLessThan(g.engine.appearT, 0, "he has arrived")
        let before = g.engine.time
        // Its timeline is paused, so a redraw of the view asks with the date it paused at.
        _ = g.pose(card.id, at: t0.addingTimeInterval(2))
        _ = g.tick(t0.addingTimeInterval(5))
        XCTAssertLessThan(g.engine.appearT, 0, "he doesn't come in again")
        XCTAssertEqual(g.engine.time - before, 1.0 / 60, accuracy: 0.01)
    }

    func testAClockSetBackDoesNotFreezeHimUntilItCatchesUp() {
        let g = realClockGuide()
        let ahead = Date.now.addingTimeInterval(3600)
        for i in 0 ..< 60 { _ = g.tick(ahead.addingTimeInterval(Double(i) / 60)) }
        let before = g.engine.time
        let back = Date.now
        for i in 0 ..< 60 { _ = g.tick(back.addingTimeInterval(Double(i) / 60)) }
        XCTAssertGreaterThan(g.engine.time - before, 0.5, "he carries on from the new time at once")
    }

    func testAnOrderIsNotUndoneByAnEarlierFrameBeingPublished() async throws {
        let g = realClockGuide()
        g.hold(posters)
        // Settled, with the news of it not yet delivered to the views (it is handed over after the frame that made it).
        for i in 0 ... 180 { _ = g.tick(t0.addingTimeInterval(Double(i) / 60)) }
        g.hold([card])
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(g.heldIDs, g.engine.heldIDs)
        XCTAssertEqual(g.movingIDs, g.engine.movingIDs)
    }

    func testALongPauseIsAGreetingNotAJump() {
        let g = realClockGuide()
        for i in 0 ..< 300 { _ = g.tick(t0.addingTimeInterval(Double(i) / 60)) }
        let before = g.engine.time
        // The tab sat in the background for ten minutes.
        _ = g.tick(t0.addingTimeInterval(5 + 600))
        XCTAssertLessThan(g.engine.time - before, 0.1)
        XCTAssertGreaterThanOrEqual(g.engine.greetT, 0)
        XCTAssertGreaterThanOrEqual(g.engine.appearT, 0, "he comes in again")
        XCTAssertEqual(g.engine.entrance, .short, "briefly")
        assertFinite(g, "after ten minutes away")
        // And it carries on from there.
        for i in 1 ... 120 { _ = g.tick(t0.addingTimeInterval(605 + Double(i) / 60)) }
        assertFinite(g, "after returning")
    }

    // MARK: Reduce Motion

    func testReduceMotionFadesThingsInPlace() {
        let g = makeGuide(reduceMotion: true)
        g.hold([card])
        g.advance(by: 0.05)
        let early = g.pose("card")
        XCTAssertEqual(early.offset, .zero)
        XCTAssertEqual(early.angle.radians, 0, accuracy: 1e-9)
        XCTAssertEqual(early.scale, 1, accuracy: 1e-9)
        XCTAssertGreaterThan(early.opacity, 0)
        XCTAssertLessThan(early.opacity, 1)
        g.advance(by: 0.5)
        XCTAssertEqual(g.pose("card").opacity, 1, accuracy: 1e-9)
        g.hold([])
        g.advance(by: 0.5)
        XCTAssertEqual(g.pose("card").opacity, 0, accuracy: 1e-9)
    }

    func testReduceMotionStillMovesTheEye() {
        let g = makeGuide(reduceMotion: true)
        g.advance(by: 2)
        let rest = g.engine.currentFrame().eye
        g.spark(.green)
        g.mood = .puzzled
        g.advance(by: 1)
        let now = g.engine.currentFrame().eye
        XCTAssertGreaterThan(abs(now.narrow - rest.narrow), 0.1, "the eye still narrows")
        XCTAssertGreaterThan(abs(now.tint.x - rest.tint.x) + abs(now.tint.z - rest.tint.z), 0.05, "and still takes a colour")
    }

    // MARK: The entrance

    func testTheFirstArrivalIsALightAloneThenHeIsLoweredIntoItAndOvershootsALittle() {
        let g = makeGuide()
        XCTAssertEqual(g.engine.currentFrame().head.alpha, 0, "nothing shows before the first step")
        g.advance(by: 0.15)
        let first = g.engine.currentFrame()
        XCTAssertNotNil(first.light, "the light is there first, where his eye will be")
        XCTAssertLessThan(first.head.reveal, 0.05, "and nothing of him is lit")
        XCTAssertLessThan(g.engine.pivotOut.y + 90, 0, "he is still wholly above the top edge")
        XCTAssertGreaterThan(first.head.lift, 150)
        var peak = -Double.infinity
        for _ in 0 ..< 190 {
            g.advance(by: 0.005)
            peak = max(peak, g.engine.entranceY.x)
        }
        XCTAssertGreaterThan(peak, 0, "he overshoots his place...")
        XCTAssertLessThan(peak, 0.2 * 90, "...a little")
        XCTAssertEqual(g.engine.entranceY.x, 0, accuracy: 1, "and has settled inside 1.1 s")
        g.advance(by: 0.1)
        XCTAssertLessThan(g.engine.appearT, 0, "the whole arrival is over by then")
        XCTAssertNil(g.engine.currentFrame().light)
        XCTAssertEqual(g.engine.currentFrame().head.reveal, 1, accuracy: 1e-9)
    }

    func testTheFirstArrivalIsOncePerSessionAndALaterOneIsShort() {
        let first = makeGuide()
        first.advance(by: 0.01)
        XCTAssertEqual(first.engine.entrance, .full)
        XCTAssertTrue(GuideEngine.sessionHasEntered)
        let second = Guide(mark: { rect in TestMark().path(in: rect) })
        second.isManual = true
        second.place(head: head, height: 90, animated: false)
        second.advance(by: 0.01)
        XCTAssertEqual(second.engine.entrance, .short)
        XCTAssertLessThan(second.engine.entranceY.x, 0, "he drops in from above")
        second.advance(by: 0.4)
        XCTAssertLessThan(second.engine.appearT, 0, "inside about 0.35 s")
        XCTAssertEqual(second.engine.entranceY.x, 0, accuracy: 0.6)
        XCTAssertEqual(second.engine.currentFrame().head.alpha, 1, accuracy: 1e-9)
    }

    func testWithReduceMotionHeArrivesWhereHeStandsAndFadesIn() {
        let g = makeGuide(reduceMotion: true)
        g.advance(by: 0.2)
        var f = g.engine.currentFrame()
        XCTAssertNil(f.light)
        XCTAssertEqual(f.head.lift, 0)
        XCTAssertEqual(g.engine.entranceY.x, 0, "he is not let down from anywhere")
        XCTAssertGreaterThan(f.head.alpha, 0)
        XCTAssertLessThan(f.head.alpha, 1)
        g.advance(by: 1)
        f = g.engine.currentFrame()
        XCTAssertEqual(f.head.alpha, 1, accuracy: 1e-9)
    }

    // MARK: The spine

    func testTheSpineRunsOffTheTopEdgeAndOnlyDimsOnTheWay() {
        let g = makeGuide()
        g.advance(by: 3)
        let f = g.engine.currentFrame()
        let tops = f.spine.bones.map(\.center.y).sorted()
        XCTAssertGreaterThan(tops.count, 3)
        XCTAssertLessThan(tops[0], 45, "a bone reaches the top edge, so the spine never ends in view")
        let crown = f.spine.crown
        XCTAssertEqual(GuideSpineLayout.strength(at: crown, top: 0, crown: crown), 1, accuracy: 1e-9)
        XCTAssertEqual(GuideSpineLayout.strength(at: 0, top: 0, crown: crown), GuideSpineLayout.topStrength, accuracy: 1e-9)
        var last = 1.0
        for y in stride(from: crown, through: -40, by: -5) {
            let k = GuideSpineLayout.strength(at: y, top: 0, crown: crown)
            XCTAssertLessThanOrEqual(k, last + 1e-12)
            XCTAssertGreaterThanOrEqual(k, GuideSpineLayout.topStrength - 1e-12)
            last = k
        }
    }

    /// How the displayed spine meets the top edge: how far to the side of straight above the neck it crosses, and the biggest
    /// lean (degrees from upright) of any stretch in the upper fifth of what shows and above.
    private func spineAtTopEdge(_ g: Guide) -> (dx: Double, lean: Double) {
        let pts = g.engine.spineNodes(g.engine.currentBlend())
        let neck = pts[0]
        var dx = 0.0, lean = 0.0
        for j in 1 ..< pts.count {
            let a = pts[j - 1], b = pts[j]
            if a.y > 0, b.y <= 0 { dx = a.x + (b.x - a.x) * (a.y / max(a.y - b.y, 1e-9)) - neck.x }
            if (a.y + b.y) / 2 < 0.2 * neck.y, b.y > -40 { lean = max(lean, abs(atan2(b.x - a.x, a.y - b.y)) * 180 / .pi) }
        }
        return (dx, lean)
    }

    private func watchTopEdge(_ g: Guide, seconds: Double, worst: inout (dx: Double, lean: Double)) {
        for _ in 0 ..< Int(seconds * 60) {
            g.advance(by: 1.0 / 60)
            let s = spineAtTopEdge(g)
            worst = (max(worst.dx, abs(s.dx)), max(worst.lean, s.lean))
        }
    }

    /// Where the spine leaves the screen it is within the reach the layout allows any of it of straight above his neck, and
    /// none of it lies over.
    private func assertTopEdgeHolds(_ worst: (dx: Double, lean: Double)) {
        XCTAssertLessThanOrEqual(worst.dx, GuideSpineLayout.reachCap(width: 402), "the top leaves the screen near the middle")
        XCTAssertLessThanOrEqual(worst.lean, 30, "and its bones never lie over")
    }

    func testTheSpineBendsLikeSomethingHeavyWhateverHeDoes() {
        let g = makeGuide()
        g.advance(by: 6)
        var worst = (dx: 0.0, lean: 0.0)
        g.place(head: CGPoint(x: 90, y: 170), height: 90, animated: true)
        watchTopEdge(g, seconds: 3, worst: &worst)
        g.place(head: head, height: 90, animated: true)
        watchTopEdge(g, seconds: 3, worst: &worst)
        g.shake()
        watchTopEdge(g, seconds: 3, worst: &worst)
        g.mood = .thinking
        watchTopEdge(g, seconds: 8, worst: &worst)
        g.mood = .offering
        g.hold(posters)
        watchTopEdge(g, seconds: 4, worst: &worst)
        assertTopEdgeHolds(worst)
    }

    func testTheStagesFirstLayoutsMoveHimBeforeHeIsSeenWithoutAGlide() {
        GuideEngine.sessionHasEntered = false
        let g = Guide(mark: { rect in TestMark().path(in: rect) })
        g.isManual = true
        g.place(head: CGPoint(x: 135, y: 170), height: 90, animated: false)
        g.advance(by: 0.05)
        g.place(head: head, height: 90, animated: true)
        g.advance(by: 0.05)
        XCTAssertEqual(g.engine.pivotOut.x, Double(head.x), accuracy: 3, "unseen, he is where he will be, not on his way there")
    }

    // MARK: The far body

    func testTheFarBodyShowsOnlyWhileHeThinksComingUpAfterAShortWhileAndGoingAtOnce() {
        let g = makeGuide()
        g.advance(by: 6)
        XCTAssertNil(g.engine.currentFrame().far, "never at rest")
        XCTAssertTrue(g.engine.farBody.pieces.isEmpty, "its bones are not even made until he thinks")
        g.mood = .thinking
        g.advance(by: GuideFarBody.thinkingDelay - 0.1)
        XCTAssertNil(g.engine.currentFrame().far, "not until he has thought for a moment")
        XCTAssertEqual(g.engine.farBody.pieces.count, GuideFarBody.count, "made by then, so it can come up at once")
        // Up over `riseSeconds`: on its way half-way through, there at the end of it.
        g.advance(by: 0.1 + GuideFarBody.riseSeconds / 2)
        let half = g.engine.currentFrame().far?.strength ?? 0
        XCTAssertGreaterThan(half, 0)
        g.advance(by: GuideFarBody.riseSeconds / 2 + 0.05)
        let full = g.engine.currentFrame().far?.strength ?? 0
        XCTAssertGreaterThan(full, half)
        XCTAssertGreaterThan(full, 0.9 * GuideFarBody.Shape.chosen.strength)
        XCTAssertLessThanOrEqual(full, 1.3 * GuideFarBody.Shape.chosen.strength + 1e-9)
        // The same few images, moved: it is drawn once.
        for bone in g.engine.currentFrame().far?.bones ?? [] {
            XCTAssertTrue(g.engine.farBody.pieces.contains { $0.image === bone.piece.image })
        }
        g.advance(by: 3)
        XCTAssertNotNil(g.engine.currentFrame().far, "and it stays while he thinks")
        // Gone in a third of a second from the moment he stops.
        g.mood = .resting
        g.advance(by: GuideFarBody.fallSeconds / 2)
        let going = g.engine.currentFrame().far?.strength ?? 0
        XCTAssertGreaterThan(going, 0)
        XCTAssertLessThan(going, full)
        g.advance(by: GuideFarBody.fallSeconds / 2 + 0.05)
        XCTAssertNil(g.engine.currentFrame().far)
    }

    func testTheFarBodyNeverShowsWithAnythingHeldOrWhenSwitchedOff() {
        let g = makeGuide()
        g.advance(by: 6)
        g.hold(posters)
        g.mood = .thinking
        g.advance(by: 6)
        XCTAssertNil(g.engine.currentFrame().far, "never with anything held")
        g.hold([])
        g.advance(by: 6)
        XCTAssertTrue(g.engine.holds.isEmpty)
        XCTAssertNotNil(g.engine.currentFrame().far, "once his hands are empty and he is still thinking, it comes up")
        g.hold(posters)
        g.advance(by: GuideFarBody.fallSeconds + 0.1)
        XCTAssertNil(g.engine.currentFrame().far, "and goes the moment he takes something up")
        let off = makeGuide()
        off.showsFarBody = false
        off.advance(by: 6)
        off.mood = .thinking
        off.advance(by: 6)
        XCTAssertNil(off.engine.currentFrame().far)
        XCTAssertTrue(off.engine.farBody.pieces.isEmpty, "switched off, its bones are never made")
        let late = makeGuide()
        late.advance(by: 6)
        late.mood = .thinking
        late.advance(by: 4)
        XCTAssertNotNil(late.engine.currentFrame().far)
        late.showsFarBody = false
        late.advance(by: GuideFarBody.fallSeconds + 0.1)
        XCTAssertNil(late.engine.currentFrame().far, "switched off while it shows, it goes as it does when he stops")
    }

    func testTheFarBodySlidesFasterWhileHeThinks() {
        let g = makeGuide()
        g.advance(by: 4)
        let a = g.engine.farSlide
        g.advance(by: 1)
        let idle = g.engine.farSlide - a
        XCTAssertGreaterThan(idle, 0, "it goes on while he idles, though it is not shown then")
        g.mood = .thinking
        g.advance(by: 5)
        let b = g.engine.farSlide
        g.advance(by: 1)
        XCTAssertGreaterThan(g.engine.farSlide - b, idle)
        XCTAssertEqual(g.engine.currentFrame().far?.slide ?? 0, g.engine.farSlide, accuracy: 1e-9)
    }

    func testTheFarBodyStandsStillWithReduceMotionButStillComesAndGoes() {
        let g = makeGuide(reduceMotion: true)
        g.advance(by: 4)
        g.mood = .thinking
        g.advance(by: 3)
        let a = g.engine.currentFrame().far
        XCTAssertNotNil(a)
        g.advance(by: 3)
        XCTAssertEqual(g.engine.currentFrame().far?.slide, a?.slide)
        g.mood = .resting
        g.advance(by: GuideFarBody.fallSeconds + 0.1)
        XCTAssertNil(g.engine.currentFrame().far)
    }

    func testTheFarBodyComesRoundFromTheTopRightBehindHimAndLeavesOnTheLeft() throws {
        let far = GuideFarBody()
        XCTAssertEqual(far.prepare(now: true).count, GuideFarBody.count)
        let draw = try XCTUnwrap(far.place(slide: 10, time: 0, strength: 1, around: V2(201, 100)))
        XCTAssertTrue(draw.bones.contains { $0.center.x > 300 && $0.center.y < 110 }, "it enters at the top right")
        XCTAssertTrue(draw.bones.contains { abs($0.center.x - 201) < 70 && $0.center.y < 200 }, "it passes behind him")
        XCTAssertTrue(draw.bones.contains { $0.center.x < 60 && $0.center.y > 180 && $0.center.y < 420 }, "it leaves on the left, about a third down")
        // Every bone is on the curve, and the bones go down it one after another.
        var last = -Double.infinity
        for bone in draw.bones.sorted(by: { $0.center.x > $1.center.x }) {
            XCTAssertGreaterThan(bone.center.y, last - 120, "the body runs one way")
            last = bone.center.y
        }
    }

    func testTheFarBodyIsNotShownWhenOneOfItsBonesCannotBeMade() throws {
        // A bone's image is not made when it would come out 8 px or less across: size the bones so that is true of some of
        // them, not all. (With no blur there is no padding round a bone, so its image is as big as the bone is, fibres and all.)
        var shape = GuideFarBody.Shape.chosen
        shape.blur = -1.17
        let s = shape.times * GuideFarBody.reference
        let shorter = (0 ..< GuideFarBody.count).compactMap { k in
            GuideFarBody.piece(GuideBoneArt(index: GuideFarBody.firstBone + k), shape)
        }.map { Double(min($0.size.width, $0.size.height)) / s }.sorted()
        XCTAssertEqual(shorter.count, GuideFarBody.count)
        XCTAssertLessThan(shorter.first ?? 0, shorter.last ?? 0, "the bones are not all of one size")
        shape.times = 8 / shorter[GuideFarBody.count / 2] / GuideFarBody.reference
        let far = GuideFarBody(shape: shape)
        let made = far.prepare(now: true).count
        XCTAssertGreaterThan(made, 0)
        XCTAssertLessThan(made, GuideFarBody.count)
        XCTAssertNil(far.place(slide: 10, time: 0, strength: 1, around: V2(201, 100)))
    }

    func testTheFarBodyPatternRepeatsAfterItsPeriodSoSlidingNeverEnds() throws {
        let far = GuideFarBody()
        _ = far.prepare(now: true)
        let a = try XCTUnwrap(far.place(slide: 123.4, time: 5, strength: 1, around: V2(201, 100)))
        let b = try XCTUnwrap(far.place(slide: 123.4 + far.period, time: 5, strength: 1, around: V2(201, 100)))
        XCTAssertEqual(a.bones.count, b.bones.count)
        for (x, y) in zip(a.bones, b.bones) {
            XCTAssertEqual(x.center.x, y.center.x, accuracy: 1e-6)
            XCTAssertEqual(x.center.y, y.center.y, accuracy: 1e-6)
            XCTAssertTrue(x.piece.image === y.piece.image)
        }
    }

    /// The strongest light (alpha) of a far-body image in its rows `rows` (row 0 is its top).
    private func strongestLight(_ image: CGImage, rows: Range<Int>) -> Int {
        let bytes = [UInt8](image.dataProvider?.data as Data? ?? Data())
        return rows.flatMap { y in (0 ..< image.width).map { Int(bytes[4 * (y * image.width + $0) + 3]) } }.max() ?? 0
    }

    func testTheFarBodysBonesAreSmallAndLitFromTheTopAndItsBlurKeepsTheLightItIsGiven() throws {
        for piece in GuideFarBody().prepare(now: true) {
            XCTAssertLessThan(piece.image.width, 600, "nine of them are kept")
            let third = piece.image.height / 3
            XCTAssertGreaterThan(
                strongestLight(piece.image, rows: 0 ..< third), strongestLight(piece.image, rows: 2 * third ..< piece.image.height),
                "the light is on their upper edges"
            )
        }
        // A gaussian blur keeps the light it is given and spreads it evenly.
        var plane = [Float](repeating: 0, count: 21 * 21)
        plane[10 * 21 + 10] = 1
        let soft = GuideFarBody.blur(plane, 21, 21, sigma: 2)
        XCTAssertEqual(soft.reduce(0, +), 1, accuracy: 1e-3)
        XCTAssertEqual(soft[10 * 21 + 8], soft[10 * 21 + 12], accuracy: 1e-6)
        XCTAssertEqual(soft[8 * 21 + 10], soft[12 * 21 + 10], accuracy: 1e-6)
        XCTAssertGreaterThan(soft[10 * 21 + 10], soft[10 * 21 + 8])
    }

    // MARK: Thinking

    func testThinkingSendsLightsDownTheSpineThatDieAtTheHead() {
        let g = makeGuide()
        g.advance(by: 3)
        g.mood = .thinking
        var most = 0, carriedMost = 0
        for _ in 0 ..< 600 {
            g.advance(by: 1.0 / 60)
            most = max(most, g.engine.signals.count)
            let carried = g.engine.currentFrame().eye.carried
            carriedMost = max(carriedMost, carried.count)
            for c in carried { XCTAssertTrue((0 ... 1).contains(c.x), "a light on its way through the bone is between its top and the eye") }
        }
        XCTAssertGreaterThan(most, 0)
        XCTAssertLessThan(most, 6)
        XCTAssertGreaterThan(carriedMost, 0, "a light that reaches his head is carried on through it to the eye")
        g.mood = .resting
        g.advance(by: 3)
        XCTAssertTrue(g.engine.signals.isEmpty)
    }

    // MARK: Looking, long holds and being touched

    /// Counts the glances of a long stretch and which kind each was, by watching the two counters the engine keeps.
    private func glanceKinds(_ g: Guide, seconds: Double) -> (held: Int, person: Int, all: Int) {
        var held = 0, person = 0, all = 0
        var next = g.engine.nextGlance
        for _ in 0 ..< Int(seconds * 60) {
            g.advance(by: 1.0 / 60)
            if g.engine.nextGlance != next {
                next = g.engine.nextGlance
                all += 1
                if g.engine.glancesSinceHeld == 0 { held += 1 }
                if g.engine.glancesSincePerson == 0 { person += 1 }
            }
        }
        return (held, person, all)
    }

    func testSomeGlancesGoToWhatHeHoldsAndNowAndThenAtThePerson() {
        let g = makeGuide()
        g.mood = .offering
        g.hold(posters)
        g.advance(by: 3)
        let holding = glanceKinds(g, seconds: 600)
        XCTAssertGreaterThan(holding.all, 80)
        XCTAssertGreaterThan(holding.held, 0, "some of his glances go to what he holds...")
        XCTAssertLessThan(holding.held, holding.all / 2, "...and not most of them")
        XCTAssertGreaterThan(holding.person, 0, "now and then he looks straight at the person")
        XCTAssertLessThan(holding.person, holding.all / 2)
        // Holding nothing, none goes to a held thing.
        let free = makeGuide()
        free.advance(by: 3)
        let looking = glanceKinds(free, seconds: 300)
        XCTAssertEqual(looking.held, 0)
        XCTAssertTrue(free.engine.heldLooks.isEmpty)
    }

    func testHeLooksAtEveryThingHeHoldsInTurn() {
        let g = makeGuide()
        g.mood = .offering
        g.hold(posters)
        _ = glanceKinds(g, seconds: 240)
        XCTAssertEqual(Set(g.engine.heldLooks.keys), Set(posters.map(\.id)))
        let latest = g.engine.heldLooks.values.max() ?? 0
        for time in g.engine.heldLooks.values { XCTAssertGreaterThan(time, latest - 120, "none of them is forgotten") }
    }

    func testAMinuteOfWaitingForTheCheckNeverRepeats() {
        let g = makeGuide()
        g.mood = .waiting
        g.hold([card])
        var looks: [Int] = []
        var step = g.engine.waitingStep
        for _ in 0 ..< 60 * 180 {
            g.advance(by: 1.0 / 60)
            if g.engine.waitingStep != step {
                step = g.engine.waitingStep
                looks.append(g.engine.lastWaitingLook)
            }
        }
        XCTAssertGreaterThan(looks.count, 40)
        // The first three round trips are the card and the button by turns, so it is plain what he waits for.
        XCTAssertEqual(Array(looks.prefix(6)), [0, 1, 0, 1, 0, 1])
        let after = Array(looks.dropFirst(6))
        for (a, b) in zip(after, after.dropFirst()) { XCTAssertNotEqual(a, b, "never the same look twice running") }
        XCTAssertGreaterThanOrEqual(Set(after).count, 4, "the card, the button, the person and about the room")
    }

    func testWhatHeHoldsStaysWhereItIsForAMinute() {
        for items in [[card], posters, posters + [Guide.Hold(id: "d", rest: CGRect(x: 302, y: 370, width: 86, height: 129))]] {
            for mood in [Guide.Mood.offering, .waiting] {
                let g = makeGuide()
                g.mood = mood
                g.hold(items)
                g.advance(by: 3)
                for second in 0 ..< 60 {
                    g.advance(by: 1)
                    for item in items {
                        let pose = g.pose(item.id)
                        XCTAssertLessThan(hypot(pose.offset.width, pose.offset.height), 1.5, "\(item.id) at \(second) s")
                        XCTAssertLessThan(abs(pose.angle.radians), 0.3 * .pi / 180, "\(item.id) at \(second) s")
                    }
                }
            }
        }
    }

    func testBeingTouchedMakesTheLightLookUpAndHeLeansBackAndSettlesInHalfASecond() {
        let g = makeGuide()
        g.advance(by: 6)
        var kinds: [Int] = []
        for _ in 0 ..< 8 {
            g.poke()
            kinds.append(g.engine.lastPokeKind)
            XCTAssertLessThan(g.engine.gazeTarget.y, -0.3, "the light looks up at them")
            var highest = 0.0
            for _ in 0 ..< 30 {
                g.advance(by: 1.0 / 60)
                highest = max(highest, -g.engine.dip.x * g.engine.height.x)
            }
            XCTAssertGreaterThan(highest, 0.5, "he leans back")
            XCTAssertLessThan(highest, 0.1 * 90, "a little")
            XCTAssertEqual(g.engine.dip.x * g.engine.height.x, 0, accuracy: 1, "and has settled after half a second")
            g.advance(by: 3)
        }
        for (a, b) in zip(kinds, kinds.dropFirst()) { XCTAssertNotEqual(a, b, "never the same twice running") }
        XCTAssertGreaterThanOrEqual(Set(kinds).count, 3)
    }

    func testThreeQuickTouchesGetALongerLookAndASlowBlink() {
        let g = makeGuide()
        g.advance(by: 6)
        g.poke()
        let single = g.engine.pokeLookUntil - g.engine.time
        g.advance(by: 4)
        for _ in 0 ..< 3 {
            g.poke()
            g.advance(by: 0.4)
        }
        let long = g.engine.pokeLookUntil - g.engine.time
        XCTAssertGreaterThan(long, single, "a longer look")
        var slowest = 1.0, blinked = 0.0
        for _ in 0 ..< 240 {
            g.advance(by: 1.0 / 60)
            if g.engine.blinkT >= 0 { slowest = min(slowest, g.engine.blinkSpeed) }
            blinked = max(blinked, g.engine.eyeBlink())
        }
        XCTAssertLessThan(slowest, 1, "a blink that takes its time")
        XCTAssertGreaterThan(blinked, 0.5)
    }

    func testBeingTouchedWithReduceMotionOnlyMovesTheLight() {
        let g = makeGuide(reduceMotion: true)
        g.advance(by: 6)
        let still = g.engine.pivotOut
        for _ in 0 ..< 6 {
            g.poke()
            XCTAssertLessThan(g.engine.gazeTarget.y, -0.3)
            for _ in 0 ..< 60 {
                g.advance(by: 1.0 / 60)
                XCTAssertEqual((g.engine.pivotOut - still).length, 0, accuracy: 0.01)
                XCTAssertEqual(g.engine.currentFrame().head.roll, 0, accuracy: 1e-6)
            }
        }
    }

    func testADipRunsUpTheSpineAsARippleAndNotAsOneBlock() {
        let u = 1.0
        XCTAssertEqual(GuideSpineLayout.carried(0, dip: 6, u: u), 0, accuracy: 1e-12, "the neck goes the whole way with him")
        XCTAssertEqual(GuideSpineLayout.carried(5000, dip: 6, u: u), 5006, accuracy: 1e-6, "the top does not move")
        XCTAssertEqual(GuideSpineLayout.carried(120, dip: 0, u: u), 120, accuracy: 1e-12)
        for dip in [-9.0, -3, 3, 9] {
            var last = -Double.infinity
            for a in stride(from: 0.0, through: 900, by: 3) {
                let c = GuideSpineLayout.carried(a, dip: dip, u: u)
                XCTAssertGreaterThan(c, last, "bones never cross")
                last = c
            }
        }
    }

    func testEachFingertipStartsWhereItsStrandEndsAndAsBright() {
        let g = makeGuide()
        g.mood = .offering
        g.hold([card])
        g.advance(by: 4)
        let f = g.engine.currentFrame()
        XCTAssertFalse(f.tips.isEmpty)
        for tip in f.tips {
            let strand = f.strands.first { $0.to == tip.from }
            XCTAssertNotNil(strand, "a tip carries on from the end of one of the strands")
            XCTAssertEqual(tip.startAlpha, strand?.endAlpha ?? -1, accuracy: 1e-9, "as bright as the strand is there")
        }
    }

    // MARK: Bones and numbers

    func testEveryBoneIsItsOwnAndRedrawingGivesTheSame() {
        let a = GuideBoneArt(index: 3), again = GuideBoneArt(index: 3), next = GuideBoneArt(index: 4)
        XCTAssertEqual(a.body, again.body)
        XCTAssertNotEqual(a.body.boundingRect.size, next.body.boundingRect.size)
    }

    func testABonesPencilIsDrawnForTheSizeItRestsAt() {
        // Bone k rests half a bone up from where k whole bones fit, less the way the bones rest toward the head, on the law of
        // size for the usual stage.
        let law = GuideSpineLayout.Law(u: 1, plateau: GuideSpineLayout.plateau(width: 402))
        for k in 0 ... 3 {
            let at = law.arc(ofBone: Double(k) + 0.5 - GuideEngine.restSlide)
            XCTAssertEqual(GuideSpineLayout.artHalf(k), law.half(at: at), accuracy: 1e-9, "bone \(k)")
        }
        XCTAssertLessThan(GuideSpineLayout.artHalf(0), GuideSpineLayout.artHalf(3), "the bones nearer the viewer are bigger")
        // The bones that come up as the spine slides are all the size the biggest at rest has (every bone past the easing is
        // the same size), never a size it never has.
        for index in [4, 5, 6, 7, 12] {
            XCTAssertEqual(GuideSpineLayout.artHalf(index), GuideSpineLayout.artHalf(3), "bone \(index)")
        }
        XCTAssertEqual(GuideSpineLayout.artHalf(-2), GuideSpineLayout.artHalf(0))
    }

    // MARK: The spine on a stage of a given width

    func testTheSizeOfBonesGrowsByEEveryGrowthLengthUntilItEasesOntoItsPlateauWithNoCorner() {
        for u in [0.8, 1.0, 95.0 / 90, 4.0 / 3] {
            for width in [320.0, 375, 402, 440] {
                let plateau = GuideSpineLayout.plateau(width: width)
                let law = GuideSpineLayout.Law(u: u, plateau: plateau)
                let note = "u \(u) width \(width)"
                XCTAssertGreaterThanOrEqual(law.P, 1.05 * law.h0, note)
                XCTAssertLessThanOrEqual(law.P, GuideSpineLayout.cap * law.h0 + 1e-9, note)
                // A size grows by e every `growth * u` points of arc on the way up, ...
                for d in stride(from: -30.0, through: law.arc1, by: 7.0) {
                    let size = GuideSpineLayout.neckHalf * u * exp(d / (GuideSpineLayout.growth * u))
                    XCTAssertEqual(law.half(at: d), size, accuracy: 1e-9, note)
                }
                // ... then it eases onto the plateau and stays on it.
                XCTAssertEqual(law.half(at: law.arc2), law.P, accuracy: 1e-9, note)
                XCTAssertEqual(law.half(at: law.arc2 + 500), law.P, accuracy: 1e-12, note)
                var last = 0.0
                for d in stride(from: -30.0, through: law.arc2 + 100, by: 0.5) {
                    let h = law.half(at: d)
                    XCTAssertGreaterThanOrEqual(h, last - 1e-9, "\(note) arc \(d)")
                    XCTAssertLessThanOrEqual(h, law.P + 1e-9, "\(note) arc \(d)")
                    last = h
                }
                // No corner: the size and its slope go on across both ends of the easing.
                let e = 1e-4
                for d in [law.arc1, law.arc2] {
                    XCTAssertEqual(law.half(at: d - e), law.half(at: d + e), accuracy: 1e-3, note)
                    let before = (law.half(at: d) - law.half(at: d - 2 * e)) / (2 * e)
                    let after = (law.half(at: d + 2 * e) - law.half(at: d)) / (2 * e)
                    XCTAssertEqual(before, after, accuracy: 2e-3, "\(note) slope at arc \(d)")
                }
                // The arc never stalls or jumps, and above the neck a bone's pitch is its half-width times Home's ratio (the arc
                // is the sum of them), whichever piece of the law it is on.
                var previous = law.arc(ofBone: -2)
                for b in stride(from: -2.0, through: 14.0, by: 0.05) {
                    let arc = law.arc(ofBone: b)
                    XCTAssertGreaterThan(arc, previous - 1e-12, "\(note) bone \(b)")
                    previous = arc
                    guard b >= 0.01 else { continue }
                    let slope = (law.arc(ofBone: b + 1e-4) - law.arc(ofBone: b - 1e-4)) / 2e-4
                    let want = GuideSpineLayout.pitchPerHalf * law.half(at: arc)
                    XCTAssertEqual(slope, want, accuracy: 2e-3 * max(want, 1), "\(note) bone \(b)")
                }
            }
        }
    }

    func testABoneKeepsItsSizeInsideWhatIsAllowedAndNeverEndsUpPastIt() {
        let cap = GuideSpineLayout.reachCap(width: 402)
        XCTAssertEqual(GuideSpineLayout.fit(reach: 0.5 * cap, scale: 0.5 * GuideSpineLayout.maxScale, reachCap: cap), 1)
        XCTAssertEqual(GuideSpineLayout.fit(reach: GuideSpineLayout.knee * cap, scale: 1, reachCap: cap), 1)
        var lastReach = 0.0, lastScale = 0.0
        for i in 0 ... 400 {
            let x = Double(i) / 100
            let byReach = GuideSpineLayout.fit(reach: x * cap, scale: 1, reachCap: cap)
            let byScale = GuideSpineLayout.fit(reach: 10, scale: x * GuideSpineLayout.maxScale, reachCap: cap)
            XCTAssertLessThanOrEqual(byReach, 1)
            XCTAssertGreaterThan(byReach, 0)
            XCTAssertLessThan(x * cap * byReach, cap, "a reach of \(x) caps never ends past one")
            XCTAssertLessThan(x * GuideSpineLayout.maxScale * byScale, GuideSpineLayout.maxScale, "nor a scale of \(x) caps")
            // The bigger it would be, the bigger it is: easing, never a step.
            XCTAssertGreaterThanOrEqual(x * cap * byReach, lastReach - 1e-9)
            XCTAssertGreaterThanOrEqual(x * GuideSpineLayout.maxScale * byScale, lastScale - 1e-9)
            lastReach = x * cap * byReach
            lastScale = x * GuideSpineLayout.maxScale * byScale
        }
        XCTAssertLessThan(GuideSpineLayout.fit(reach: 3 * cap, scale: 1, reachCap: cap), 0.4)
    }

    /// How far from the stage's centre line anything of the spine is drawn (the bones' real paths, wings and pencil, and the
    /// fibres) while a head `height` tall with its crown `crown` from the top idles and then thinks, and his biggest bone's
    /// drawing scale.
    private func spineReach(width: Double, height: Double, crown: Double, thinking: Bool) -> (reach: Double, scale: Double) {
        GuideEngine.sessionHasEntered = true
        let g = Guide(mark: { rect in TestMark().path(in: rect) })
        g.isManual = true
        g.showsFarBody = false
        g.stageSize = CGSize(width: width, height: 874)
        g.place(head: CGPoint(x: width / 2, y: crown + height / 2), height: CGFloat(height), animated: false)
        g.advance(by: 4)
        if thinking { g.mood = .thinking }
        var worst = 0.0, biggest = 0.0
        for _ in 0 ..< (thinking ? 70 : 10) {
            g.advance(by: 0.1)
            let spine = g.engine.currentFrame().spine
            for b in spine.bones {
                let place = CGAffineTransform(translationX: b.center.x, y: b.center.y).rotated(by: b.rotation)
                    .scaledBy(x: b.scale * b.widthScale, y: b.scale)
                var box = b.art.body.applying(place).boundingRect
                for layer in b.art.layers { box = box.union(layer.path.applying(place).boundingRect) }
                guard box.maxY > 0, box.minY < 874 else { continue }
                biggest = max(biggest, b.scale)
                worst = max(worst, width / 2 - box.minX, box.maxX - width / 2)
            }
            for r in spine.fibres { worst = max(worst, width / 2 - r.path.boundingRect.minX, r.path.boundingRect.maxX - width / 2) }
        }
        return (worst, biggest)
    }

    func testNothingOfTheSpineGoesPastTheCapFromHisCentreWhateverHisSizeAndPlaceAndWhileHeThinks() {
        var widest = [402.0: 0.0, 375.0: 0.0]
        for width in [402.0, 375.0] {
            let cap = GuideSpineLayout.reachShare * width
            for height in [72.0, 95, 120] {
                for crown in [70.0, 105, 190, 230] {
                    for thinking in [false, true] {
                        let r = spineReach(width: width, height: height, crown: crown, thinking: thinking)
                        let note = "width \(width) head \(height) crown \(crown) \(thinking ? "thinking" : "at rest")"
                        XCTAssertLessThanOrEqual(r.reach, cap, note)
                        XCTAssertLessThanOrEqual(r.scale, GuideSpineLayout.maxScale + 1e-9, "no bone is drawn coarse: \(note)")
                        widest[width] = max(widest[width] ?? 0, r.reach)
                    }
                }
            }
        }
        // The cap goes with the width: a narrower stage keeps the spine narrower.
        XCTAssertLessThan(widest[375] ?? 0, widest[402] ?? 0)
    }

    func testATallSpineFromALowHeadStillDraws() {
        let g = makeGuide()
        g.place(head: CGPoint(x: 201, y: 760), height: 90, animated: false)
        g.advance(by: 3)
        let f = g.engine.currentFrame()
        XCTAssertGreaterThan(f.spine.bones.count, 3)
        XCTAssertLessThanOrEqual(f.spine.bones.count, 42)
    }

    func testSpringsConvergeAndDialsDoNotOvershoot() {
        var s = Spring(0)
        for _ in 0 ..< 2400 { s.step(to: 10, omega: 8, zeta: 0.4, dt: 1.0 / 240) }
        XCTAssertEqual(s.x, 10, accuracy: 1e-3)
        var d = Dial(0)
        var most = 0.0
        for _ in 0 ..< 2400 {
            d.step(to: 1, omega: 8, dt: 1.0 / 240)
            most = max(most, d.x)
        }
        XCTAssertLessThanOrEqual(most, 1.0 + 1e-9)
        XCTAssertEqual(d.x, 1, accuracy: 1e-3)
    }

    func testTheCurvesPassThroughTheirPoints() {
        let p0 = V2(0, 0), p1 = V2(1, 2), p2 = V2(3, 1), p3 = V2(4, 4)
        XCTAssertEqual((catmullRom(p0, p1, p2, p3, 0) - p1).length, 0, accuracy: 1e-12)
        XCTAssertEqual((catmullRom(p0, p1, p2, p3, 1) - p2).length, 0, accuracy: 1e-12)
        XCTAssertEqual((bezier(p0, p1, p2, p3, 0) - p0).length, 0, accuracy: 1e-12)
        XCTAssertEqual((bezier(p0, p1, p2, p3, 1) - p3).length, 0, accuracy: 1e-12)
    }

    func testARibbonHugsItsLineAndSwellsInTheMiddle() {
        let line = (0 ... 20).map { CGPoint(x: Double($0), y: 0) }
        var path = Path()
        GuideBoneArt.ribbon(into: &path, line, width: 4, ends: 0.25)
        let box = path.boundingRect
        XCTAssertEqual(box.minX, 0, accuracy: 1e-9)
        XCTAssertEqual(box.maxX, 20, accuracy: 1e-9)
        XCTAssertEqual(box.height, 4, accuracy: 1e-9, "as wide as asked in the middle")
        XCTAssertEqual(GuideBoneArt.swell(4, at: 0, ends: 0.25, power: 0.5), 0.5, accuracy: 1e-6, "and `ends` of it at both ends")
        XCTAssertEqual(GuideBoneArt.swell(4, at: 1, ends: 0.25, power: 0.5), 0.5, accuracy: 1e-6)
    }

    func testTheMarkIsReadFromItsPath() {
        let m = GuideMark(shape: { rect in TestMark().path(in: rect) })
        XCTAssertGreaterThan(m.openingHalf.width, 0.1)
        XCTAssertLessThan(m.leftPort.x, 0)
        XCTAssertGreaterThan(m.rightPort.x, 0)
        XCTAssertGreaterThan(m.tailPort.y, m.rightPort.y)
        XCTAssertLessThan(m.openingCenter.y, m.tailPort.y)
    }
}

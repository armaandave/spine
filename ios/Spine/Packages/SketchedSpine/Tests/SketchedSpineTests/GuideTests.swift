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
            g.nod()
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

    func testHeldThingSettlesAtItsRestRect() {
        let g = makeGuide()
        g.mood = .offering
        g.hold([card])
        g.advance(by: 4)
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
        g.advance(by: 1.0 / 60)
        XCTAssertEqual(g.pose("card").offset.height, 90, accuracy: 10, "it is still about where it was")
        g.advance(by: 4)
        XCTAssertEqual(g.pose("card").offset.height, 0, accuracy: 0.05)
        XCTAssertTrue(g.engine.movingIDs.isEmpty)
    }

    func testArrivalIsVisibleAtOnceAndSettlesWithinASecond() {
        let g = makeGuide()
        g.hold(posters)
        g.advance(by: 0.25)
        XCTAssertGreaterThan(g.pose("b").opacity, 0.5, "the things are there, tappable, from the start")
        g.advance(by: 0.75)
        for p in posters {
            let pose = g.pose(p.id)
            XCTAssertLessThan(hypot(pose.offset.width, pose.offset.height), 3, p.id)
            XCTAssertEqual(pose.opacity, 1, accuracy: 0.001)
        }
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
            g.nod()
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

    // MARK: Refresh rate

    func testItIsTheSameAt60And120Hertz() {
        func run(_ rate: Double) -> Guide {
            let g = makeGuide()
            g.mood = .thinking
            g.hold(posters)
            let steps = Int(3 * rate)
            for _ in 0 ..< steps { g.advance(by: 1 / rate) }
            return g
        }
        let a = run(60), b = run(120)
        XCTAssertLessThan((a.engine.pivotOut - b.engine.pivotOut).length, 0.6)
        for i in stride(from: 0, to: a.engine.nodes.count, by: 6) {
            XCTAssertLessThan((a.engine.nodes[i] - b.engine.nodes[i]).length, 1.5, "spine node \(i)")
        }
        XCTAssertEqual(a.pose("b").offset.height, b.pose("b").offset.height, accuracy: 0.6)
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

    func testNothingShowsBeforeTheFirstStepThenHeAppears() {
        let g = makeGuide()
        XCTAssertEqual(g.engine.currentFrame().head.alpha, 0)
        g.advance(by: 2.2)
        XCTAssertEqual(g.engine.currentFrame().head.alpha, 1, accuracy: 1e-9)
        XCTAssertEqual(g.engine.currentFrame().head.reveal, 1, accuracy: 1e-9)
    }

    func testTheFirstArrivalIsALightAloneThenHeIsLoweredIntoItAndOvershootsALittle() {
        let g = makeGuide()
        g.advance(by: 0.15)
        let first = g.engine.currentFrame()
        XCTAssertNotNil(first.light, "the light is there first, where his eye will be")
        XCTAssertLessThan(first.head.reveal, 0.05, "and nothing of him is lit")
        XCTAssertLessThan(g.engine.pivotOut.y + 90, 0, "he is still wholly above the top edge")
        XCTAssertGreaterThan(first.head.lift, 150)
        var peak = -Double.infinity
        var arrived: Double?
        var t = 0.15
        while t < 1.1 {
            g.advance(by: 0.005)
            t += 0.005
            let y = g.engine.entranceY.x
            peak = max(peak, y)
            if arrived == nil, y >= 0 { arrived = t }
        }
        XCTAssertGreaterThan(arrived ?? 0, 0.4, "the light has the dark to itself for a moment")
        XCTAssertLessThan(arrived ?? 9, 0.8)
        XCTAssertGreaterThan(peak, 2, "he overshoots his place...")
        XCTAssertLessThan(peak, 0.2 * 90, "...a little")
        XCTAssertEqual(g.engine.entranceY.x, 0, accuracy: 1, "and has settled inside 1.1 s")
        g.advance(by: 0.1)
        XCTAssertLessThan(g.engine.appearT, 0, "the whole arrival is over by then")
        XCTAssertNil(g.engine.currentFrame().light)
        XCTAssertEqual(g.engine.currentFrame().head.reveal, 1, accuracy: 1e-9)
    }

    func testALaterArrivalInTheSessionIsShort() {
        let g = makeGuide(firstInSession: false)
        g.advance(by: 0.01)
        XCTAssertEqual(g.engine.entrance, .short)
        XCTAssertLessThan(g.engine.entranceY.x, -30, "he drops a short way")
        XCTAssertGreaterThan(g.engine.entranceY.x, -0.9 * 90)
        g.advance(by: 0.4)
        XCTAssertLessThan(g.engine.appearT, 0, "inside about 0.35 s")
        XCTAssertEqual(g.engine.entranceY.x, 0, accuracy: 0.6)
        XCTAssertEqual(g.engine.currentFrame().head.alpha, 1, accuracy: 1e-9)
    }

    func testTheFirstArrivalIsOncePerSession() {
        let first = makeGuide()
        first.advance(by: 0.01)
        XCTAssertEqual(first.engine.entrance, .full)
        XCTAssertTrue(GuideEngine.sessionHasEntered)
        let second = Guide(mark: { rect in TestMark().path(in: rect) })
        second.isManual = true
        second.place(head: head, height: 90, animated: false)
        second.advance(by: 0.01)
        XCTAssertEqual(second.engine.entrance, .short)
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
        XCTAssertGreaterThanOrEqual(GuideSpineLayout.topStrength, 0.45)
        XCTAssertLessThanOrEqual(GuideSpineLayout.topStrength, 0.55)
        var last = 1.0
        for y in stride(from: crown, through: -40, by: -5) {
            let k = GuideSpineLayout.strength(at: y, top: 0, crown: crown)
            XCTAssertLessThanOrEqual(k, last + 1e-12)
            XCTAssertGreaterThanOrEqual(k, GuideSpineLayout.topStrength - 1e-12)
            last = k
        }
    }

    // MARK: The far body

    func testTheFarBodyIsOneImageMovedAsALayerAndGoesWhenSwitchedOff() {
        let g = makeGuide()
        XCTAssertTrue(g.showsFarBody)
        g.advance(by: 4)
        let a = g.engine.currentFrame().far
        XCTAssertNotNil(a)
        g.advance(by: 2)
        let b = g.engine.currentFrame().far
        XCTAssertTrue(a?.image === b?.image, "it is drawn once")
        // A bone's length in about 12 s while he idles.
        XCTAssertEqual((b?.slide ?? 0) - (a?.slide ?? 0), GuideFarBody.idleRate * 2, accuracy: 0.5)
        XCTAssertEqual(GuideFarBody.idleRate * 12, GuideFarBody.pitch, accuracy: 1e-9)
        // Faster while he thinks.
        g.mood = .thinking
        g.advance(by: 5)
        let c = g.engine.currentFrame().far?.slide ?? 0
        g.advance(by: 1)
        let d = g.engine.currentFrame().far?.slide ?? 0
        XCTAssertGreaterThan(d - c, 3 * GuideFarBody.idleRate)
        g.showsFarBody = false
        g.advance(by: 5)
        g.advance(by: 5)
        XCTAssertNil(g.engine.currentFrame().far)
    }

    func testTheFarBodyStandsStillWithReduceMotion() {
        let g = makeGuide(reduceMotion: true)
        g.advance(by: 4)
        let a = g.engine.currentFrame().far?.slide
        g.advance(by: 3)
        XCTAssertEqual(g.engine.currentFrame().far?.slide, a)
    }

    func testTheFarBodyStripJoinsUpWithItself() throws {
        let image = try XCTUnwrap(GuideFarBody.render())
        let w = image.width, h = image.height
        XCTAssertEqual(h % 2, 0)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { raw in
            let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            ctx?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        // Two turns of the same body: what is one turn down is what is here, so sliding it along never meets a seam.
        let half = w * (h / 2) * 4
        var worst = 0
        for i in 0 ..< half { worst = max(worst, abs(Int(bytes[i]) - Int(bytes[half + i]))) }
        XCTAssertLessThanOrEqual(worst, 2)
        XCTAssertTrue(bytes.contains { $0 > 40 }, "and it is not empty")
    }

    // MARK: Thinking

    func testThinkingSendsLightsDownTheSpineThatDieAtTheHead() {
        let g = makeGuide()
        g.advance(by: 3)
        g.mood = .thinking
        var most = 0
        for _ in 0 ..< 600 {
            g.advance(by: 1.0 / 60)
            most = max(most, g.engine.signals.count)
        }
        XCTAssertGreaterThan(most, 0)
        XCTAssertLessThan(most, 6)
        g.mood = .resting
        g.advance(by: 3)
        XCTAssertTrue(g.engine.signals.isEmpty)
    }

    // MARK: Bones and numbers

    func testEveryBoneIsItsOwnAndRedrawingGivesTheSame() {
        let a = GuideBoneArt(index: 3), again = GuideBoneArt(index: 3), next = GuideBoneArt(index: 4)
        XCTAssertEqual(a.body, again.body)
        XCTAssertNotEqual(a.body.boundingRect.size, next.body.boundingRect.size)
        XCTAssertGreaterThan(a.layers.count, 6)
    }

    func testBonesGrowUpTheScreenThenStopGrowingAndTheArcNeverStalls() {
        var last = -Double.infinity
        for k in 0 ..< 400 {
            let arc = GuideSpineLayout.arc(ofBone: Double(k) * 0.5, u: 1)
            XCTAssertGreaterThan(arc, last, "bone coordinate \(Double(k) * 0.5)")
            last = arc
        }
        XCTAssertGreaterThan(GuideSpineLayout.restHalf(3), GuideSpineLayout.restHalf(0))
        let top = GuideSpineLayout.half(at: 5000, u: 1)
        XCTAssertEqual(top, GuideSpineLayout.neckHalf * GuideSpineLayout.cap, accuracy: 1e-9)
        // The law is continuous where the cap starts.
        let atCap = GuideSpineLayout.capBone
        XCTAssertEqual(
            GuideSpineLayout.arc(ofBone: atCap - 1e-6, u: 1), GuideSpineLayout.arc(ofBone: atCap + 1e-6, u: 1), accuracy: 0.01
        )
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

    func testCatmullRomPassesThroughItsPoints() {
        let p0 = V2(0, 0), p1 = V2(1, 2), p2 = V2(3, 1), p3 = V2(4, 4)
        XCTAssertEqual((catmullRom(p0, p1, p2, p3, 0) - p1).length, 0, accuracy: 1e-12)
        XCTAssertEqual((catmullRom(p0, p1, p2, p3, 1) - p2).length, 0, accuracy: 1e-12)
    }

    func testTheMarkIsReadFromItsPath() {
        let m = GuideMark(shape: { rect in TestMark().path(in: rect) })
        XCTAssertLessThan(m.crown.y, -0.4)
        XCTAssertGreaterThan(m.openingHalf.width, 0.1)
        XCTAssertLessThan(m.leftPort.x, 0)
        XCTAssertGreaterThan(m.rightPort.x, 0)
        XCTAssertGreaterThan(m.tailTip.y, m.rightTip.y)
    }
}

import SwiftUI
import XCTest
@testable import SketchedSpine

/// How he arrives on a real clock (the other tests run a manual one): his entrance waits for the warm-up, never for long,
/// and a late frame never makes him skip.
@MainActor
final class GuideArrivalTests: XCTestCase {
    private var wasWarm = false

    override func setUp() async throws {
        wasWarm = GuideWarmup.isWarm
    }

    override func tearDown() async throws {
        GuideWarmup.isWarm = wasWarm
    }

    /// A placed engine on a real clock, and the dates its views would tick with.
    private func placed() -> (engine: GuideEngine, date: Date) {
        GuideEngine.sessionHasEntered = false
        let engine = GuideEngine(mark: GuideMark(shape: { TestMark().path(in: $0) }))
        engine.place(centre: V2(201, 170), height: 90, animated: false)
        return (engine, Date(timeIntervalSinceReferenceDate: 1000))
    }

    private func tick(_ engine: GuideEngine, _ date: inout Date, by seconds: Double = 1.0 / 60) {
        date += seconds
        engine.advance(to: date)
    }

    func testHisEntranceWaitsForTheWarmUpAndStartsAsSoonAsItIsDone() {
        GuideWarmup.isWarm = false
        let (engine, start) = placed()
        var date = start
        engine.advance(to: date)
        for _ in 0 ..< 30 { tick(engine, &date) }
        XCTAssertFalse(engine.hasAppeared, "half a second in, the drawing is not yet warm, so he waits in the dark")
        GuideWarmup.isWarm = true
        tick(engine, &date)
        XCTAssertTrue(engine.hasAppeared, "and comes in on the next frame once it is")
    }

    func testHisEntranceNeverWaitsForTheWarmUpForLong() {
        GuideWarmup.isWarm = false
        let (engine, start) = placed()
        var date = start
        engine.advance(to: date)
        for _ in 0 ..< Int((GuideWarmup.longestWait + 0.2) * 60) { tick(engine, &date) }
        XCTAssertTrue(engine.hasAppeared, "a warm-up that never finishes holds him back a second, no more")
    }

    func testAfterAHitchDuringHisArrivalHeCarriesOnFromWhereHeWasInsteadOfSkipping() {
        GuideWarmup.isWarm = true
        let (engine, start) = placed()
        var date = start
        engine.advance(to: date)
        for _ in 0 ..< 20 { tick(engine, &date) }
        let before = engine.appearT
        XCTAssertGreaterThan(before, 0.2, "he is part way down")
        // A frame half a second late.
        tick(engine, &date, by: 0.5)
        XCTAssertGreaterThan(engine.appearT, before, "he still moves")
        XCTAssertLessThan(engine.appearT - before, 0.05, "but only by a frame or two of his own time, not by the length of the hitch")
    }

    func testOnceHeHasArrivedALateFrameStillCatchesUpAsBefore() {
        GuideWarmup.isWarm = true
        let (engine, start) = placed()
        var date = start
        engine.advance(to: date)
        for _ in 0 ..< 400 { tick(engine, &date) }
        XCTAssertLessThan(engine.appearT, 0, "he is in")
        let before = engine.time
        tick(engine, &date, by: 0.5)
        XCTAssertEqual(engine.time - before, GuideEngine.longest, accuracy: 0.01)
    }
}

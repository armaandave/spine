import SwiftUI
import XCTest
@testable import SketchedSpine

/// A thing he carried to a place that now belongs to another (the poster he picked, brought to the card that answers it):
/// when it is handed over he lets go of it at once and his strand is drawn straight back up into him, while anything let go
/// of any other way goes back under him as ever. The simulation runs on a manual clock, so every run is the same.
@MainActor
final class GuideHandOverTests: XCTestCase {
    private let head = CGPoint(x: 201, y: 170)
    /// A card held by its two top corners, with the place of its own poster at its left.
    private let card = Guide.Hold(
        id: "card", rest: CGRect(x: 14, y: 340, width: 374, height: 100),
        grips: [CGPoint(x: 0.12, y: 0), CGPoint(x: 0.88, y: 0)]
    )

    /// The poster in the middle of the room, where he keeps it while the answer is worked out, and in the card's place for it
    /// (whose top centre lies between the card's corners, so a spare arm, not a wing, carries it).
    private func poster(inCard: Bool, handsOver: Bool = false) -> Guide.Hold {
        Guide.Hold(
            id: "poster", rest: inCard ? CGRect(x: 40, y: 352, width: 46, height: 69) : CGRect(x: 151, y: 330, width: 100, height: 150),
            handsOver: handsOver
        )
    }

    /// He holds the poster in the card's place and the card by its corners, everything settled.
    private func carrying(reduceMotion: Bool = false) -> Guide {
        GuideEngine.sessionHasEntered = true
        let g = Guide(mark: { rect in TestMark().path(in: rect) })
        g.isManual = true
        g.reduceMotion = reduceMotion
        g.place(head: head, height: 90, animated: false)
        g.mood = .offering
        g.hold([poster(inCard: false)])
        g.advance(by: 2)
        g.hold([poster(inCard: true), card])
        g.advance(by: 1)
        return g
    }

    private func carrier(_ g: Guide) -> Rope? { g.engine.ropes.first { $0.holdID == "poster" } }

    private func length(_ nodes: [V2]) -> Double {
        zip(nodes, nodes.dropFirst()).reduce(0) { $0 + ($1.1 - $1.0).length }
    }

    /// How far `point` is from the line through `line`.
    private func gap(from point: V2, to line: [V2]) -> Double {
        var best = Double.infinity
        for i in 0 ..< (line.count - 1) {
            let a = line[i], ab = line[i + 1] - line[i]
            let along = ab.length > 1e-9 ? clamp01(((point - a).x * ab.x + (point - a).y * ab.y) / (ab.length * ab.length)) : 0
            best = min(best, (point - (a + ab * along)).length)
        }
        return best
    }

    // MARK: The strand

    func testTheStrandThatCarriedAHandedOverThingIsDrawnStraightBackUpIntoHimInAQuarterOfASecond() throws {
        let g = carrying()
        let carried = try XCTUnwrap(carrier(g), "a spare arm carries the poster, the wings the card")
        XCTAssertFalse(carried.isBase)
        let way = carried.nodes.map { $0 - g.engine.portOf(carried).point }

        // The stage still lists it (its view is there a moment longer), now saying it has been handed over.
        g.hold([poster(inCard: true, handsOver: true), card])
        var goneAt: Double?
        var longest = length(carried.nodes)
        var strayed = 0.0
        for step in 1 ... 90 {
            g.advance(by: 1.0 / 240)
            guard let rope = carrier(g) else {
                goneAt = Double(step) / 240
                break
            }
            let port = g.engine.portOf(rope).point
            for node in rope.nodes { strayed = max(strayed, gap(from: node - port, to: way)) }
            let now = length(rope.nodes)
            XCTAssertLessThanOrEqual(now, longest + 0.01, "it only ever gets shorter")
            longest = now
            if step == 24 { XCTAssertLessThan(rope.held, 0.35, "the fingers have opened by a tenth of a second") }
        }
        XCTAssertLessThan(strayed, 0.6, "its end goes back along the way the strand had: nothing swings, curls or sweeps")
        let at = try XCTUnwrap(goneAt, "it is back in him")
        XCTAssertGreaterThan(at, 0.2)
        XCTAssertLessThanOrEqual(at, 0.27, "in about a quarter of a second")
        XCTAssertEqual(g.engine.ropes.count, 2, "only the wings are left, still holding the card")
        XCTAssertTrue(g.engine.ropes.allSatisfy { $0.holdID == "card" && $0.weight > 0.99 })
    }

    func testWithReduceMotionTheStrandOfAHandedOverThingStaysWhereItIsAndFades() throws {
        let g = carrying(reduceMotion: true)
        let carried = try XCTUnwrap(carrier(g))
        let way = carried.nodes.map { $0 - g.engine.portOf(carried).point }

        g.hold([poster(inCard: true, handsOver: true), card])
        g.advance(by: 0.1)
        let rope = try XCTUnwrap(carrier(g), "still there a tenth of a second in")
        let port = g.engine.portOf(rope).point
        XCTAssertLessThan(rope.nodes.map { gap(from: $0 - port, to: way) }.max() ?? 0, 0.6, "not drawn in: no flight")
        XCTAssertLessThan(rope.weight, 0.9)
        XCTAssertGreaterThan(rope.weight, 0.05, "it is fading")
        g.advance(by: 0.2)
        XCTAssertNil(carrier(g), "and gone")
    }

    // MARK: The thing

    func testAHandedOverThingStaysWhereItIsAndWhole() {
        let g = carrying()
        let before = g.pose("poster")
        XCTAssertEqual(before.opacity, 1)
        g.hold([poster(inCard: true, handsOver: true), card])
        for _ in 0 ..< 60 {
            g.advance(by: 1.0 / 240)
            let pose = g.pose("poster")
            XCTAssertEqual(pose.opacity, 1, "it does not fade: its view stays under what took its place")
            XCTAssertEqual(Double(pose.scale), 1, accuracy: 0.005, "it does not shrink")
            // It still sways a little as it settles from being carried (under 2 degrees); going back under him turns it
            // by up to 17.
            XCTAssertLessThan(abs(pose.angle.radians), 0.05, "it does not turn")
            XCTAssertLessThan(hypot(pose.offset.width, pose.offset.height), 0.5, "it does not go back under him")
            XCTAssertTrue(pose.isLeaving, "and takes no taps")
        }
        g.advance(by: 0.2)
        XCTAssertEqual(g.pose("poster"), .gone, "it is off his stage once its strand is in")
    }

    func testAThingLetGoOfAnyOtherWayStillGoesBackUnderHim() {
        let g = carrying()
        g.hold([card])
        g.advance(by: 0.1)
        let pose = g.pose("poster")
        XCTAssertLessThan(Double(pose.scale), 0.9, "it draws in as it goes")
        XCTAssertLessThan(Double(pose.offset.height), -10, "and up toward him")
        XCTAssertEqual(carrier(g)?.holdID, "poster", "while his strand still holds it")
    }

    func testAHandedOverThingThatTheStageStillListsIsNeverTakenForANewOne() {
        let g = carrying()
        g.hold([poster(inCard: true, handsOver: true), card])
        g.advance(by: 0.5)
        XCTAssertEqual(g.pose("poster"), .gone)
        // Listed again (the order changes, so it is looked at again): it was handed over, it is not brought out afresh.
        g.hold([card, poster(inCard: true, handsOver: true)])
        g.advance(by: 0.5)
        XCTAssertEqual(g.pose("poster"), .gone)
        XCTAssertEqual(g.heldIDs, ["card"])
        XCTAssertEqual(g.engine.ropes.count, 2)
    }
}

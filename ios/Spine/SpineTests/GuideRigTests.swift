import XCTest
@testable import Spine

/// The figure's springs and strands: what keeps them stable and what keeps one strand's motion its own.
@MainActor
final class GuideRigTests: XCTestCase {
    private func grip(_ id: String, slot: CGFloat) -> GuideGrip {
        GuideGrip(id: id, rect: CGRect(x: 100 + slot * 60, y: 300, width: 60, height: 90), shape: .poster(slot: slot))
    }

    func testAQuickSpringStaysBoundedAndSettles() {
        var spring = GuideSpring(0, period: 0.06, zeta: 1)
        spring.set(1)
        for _ in 0 ..< 600 { spring.step(1.0 / 120) }
        XCTAssertTrue(spring.x.isFinite)
        XCTAssertEqual(spring.x, 1, accuracy: 0.01)
        XCTAssertTrue(spring.isSettled)
    }

    func testWithReduceMotionStrandsAppearAndLeaveAtOnce() {
        let rig = GuideRig()
        rig.reduce = true
        rig.regrip([grip("a", slot: -1), grip("b", slot: 1)])
        XCTAssertEqual(rig.strands.map(\.reach.x), [1, 1])
        rig.regrip([])
        XCTAssertEqual(rig.strands.map(\.reach.x), [0, 0])
        for i in 0 ..< 240 { rig.advance(to: Double(i) / 60) }
        XCTAssertTrue(rig.strands.isEmpty)
        XCTAssertTrue(rig.looseReach.x.isFinite)
    }

    func testAStrandKeepsItsPhaseWhenAnotherOneLeaves() {
        let rig = GuideRig()
        rig.regrip([grip("a", slot: -1), grip("b", slot: 0), grip("c", slot: 1)])
        let before = rig.strands.map(\.phase)
        XCTAssertEqual(Set(before).count, 3)
        rig.regrip([grip("b", slot: 0), grip("c", slot: 1)])
        for i in 0 ..< 300 { rig.advance(to: Double(i) / 60) }
        XCTAssertEqual(rig.strands.map(\.id), ["b", "c"])
        XCTAssertEqual(rig.strands.map(\.phase), Array(before[1...]))
    }

    func testEmptyHandsAreNotPlacedUntilTheFirstStep() {
        let rig = GuideRig()
        rig.startLoose()
        XCTAssertFalse(rig.looseIsPlaced)
        rig.place([], mark: CGRect(x: 150, y: 20, width: 100, height: 100))
        rig.advance(to: 0)
        XCTAssertFalse(rig.looseIsPlaced)
        rig.advance(to: 0.05)
        XCTAssertTrue(rig.looseIsPlaced)
    }
}

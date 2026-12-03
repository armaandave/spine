import SwiftUI
import XCTest
@testable import SketchedSpine

/// The spine's lines at the size he is drawn: a stroke never folds on a bend, a corner is rounded, and the bump toward a wing
/// has no step in it.
@MainActor
final class GuideSpineShapeTests: XCTestCase {
    /// The two edges of a ribbon, each in the order of the line it runs along.
    private func edges(of points: [CGPoint], half: CGFloat) -> (left: [CGPoint], right: [CGPoint]) {
        var path = Path()
        GuideBoneArt.ribbon(into: &path, points) { _ in half }
        var polygon: [CGPoint] = []
        path.forEach { element in
            switch element {
            case let .move(to: p), let .line(to: p): polygon.append(p)
            default: break
            }
        }
        let n = points.count
        XCTAssertEqual(polygon.count, 2 * n)
        return (Array(polygon[0 ..< n]), Array(polygon[n ..< 2 * n].reversed()))
    }

    /// How many steps of either edge run against the line they follow: a fold, a notch cut out of the stroke.
    private func backwardSteps(_ points: [CGPoint], half: CGFloat) -> Int {
        let (left, right) = edges(of: points, half: half)
        var count = 0
        for i in 0 ..< points.count - 1 {
            let step = CGPoint(x: points[i + 1].x - points[i].x, y: points[i + 1].y - points[i].y)
            for edge in [left, right] {
                let along = (edge[i + 1].x - edge[i].x) * step.x + (edge[i + 1].y - edge[i].y) * step.y
                if along < -1e-6 { count += 1 }
            }
        }
        return count
    }

    func testAStrokeNeverFoldsBackOnItselfAroundAHookOrAKink() {
        // A hairpin and a curl, each tighter than the stroke is wide, and a zigzag a stroke's width apart.
        let hairpin = [CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 2), CGPoint(x: 0, y: 2)]
        let curl = (0 ... 8).map { CGPoint(x: 1.5 * cos(Double($0) * .pi / 4), y: 1.5 * sin(Double($0) * .pi / 4)) }
        let zigzag = (0 ..< 12).map { CGPoint(x: Double($0) * 2, y: $0 % 2 == 0 ? 0 : 3) }
        for (name, line) in [("hairpin", hairpin), ("curl", curl), ("zigzag", zigzag)] {
            XCTAssertEqual(backwardSteps(line, half: 3), 0, name)
        }
    }

    func testAStrokeKeepsItsFullWidthWhereTheLineIsStraightAndSurvivesPointsOnTopOfEachOther() {
        let straight = (0 ..< 6).map { CGPoint(x: Double($0) * 3, y: 5) }
        let (left, right) = edges(of: straight, half: 2)
        for i in straight.indices {
            XCTAssertEqual(left[i].y, 7, accuracy: 1e-6)
            XCTAssertEqual(right[i].y, 3, accuracy: 1e-6)
        }
        let doubled = [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 0), CGPoint(x: 5, y: 0)]
        let (l, r) = edges(of: doubled, half: 1)
        for p in l + r { XCTAssertTrue(p.x.isFinite && p.y.isFinite) }
    }

    /// The sharpest turn at any point of `line`, in degrees.
    private func sharpestTurn(_ line: [CGPoint]) -> Double {
        var sharpest = 0.0
        for i in 1 ..< line.count - 1 {
            let a = line[i - 1], b = line[i], c = line[i + 1]
            let cross = Double((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x))
            let dot = Double((b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y))
            sharpest = max(sharpest, abs(atan2(cross, dot)) * 180 / .pi)
        }
        return sharpest
    }

    func testSofteningRoundsACornerOffAndLeavesAStraightLineAndBothEndsWhereTheyAre() {
        var zigzag = (0 ..< 9).map { CGPoint(x: Double($0) * 2, y: $0 % 2 == 0 ? 0 : 2) }
        let ends = (zigzag.first!, zigzag.last!)
        let before = sharpestTurn(zigzag)
        GuideSpineLayout.soften(&zigzag, passes: GuideSpineLayout.fibreSoftening)
        XCTAssertLessThan(sharpestTurn(zigzag), 0.5 * before, "a corner is rounded")
        XCTAssertEqual(zigzag.first!, ends.0)
        XCTAssertEqual(zigzag.last!, ends.1)

        var straight = (0 ..< 9).map { CGPoint(x: Double($0) * 2, y: Double($0)) }
        let original = straight
        GuideSpineLayout.soften(&straight, passes: GuideSpineLayout.fibreSoftening)
        for (p, q) in zip(straight, original) {
            XCTAssertEqual(p.x, q.x, accuracy: 1e-9)
            XCTAssertEqual(p.y, q.y, accuracy: 1e-9)
        }
    }

    func testTheBumpTowardAWingEasesInFromBothEndsOfItsBoneSoTheOuterFibresNeverStepThere() {
        for index in stride(from: -40, to: 200, by: 7) {
            let b = GuideBoneArt(index: index).bone
            let inset = 0.001 * b.h
            let top = GuideSpineLayout.wingBump(at: b.c - b.h / 2 + inset, bone: b)
            let bottom = GuideSpineLayout.wingBump(at: b.c + b.h / 2 - inset, bone: b)
            XCTAssertLessThan(top, 0.01 * b.W, "bone \(index), at its top")
            XCTAssertLessThan(bottom, 0.01 * b.W, "bone \(index), at its bottom")
        }
    }

    func testTheSmoothMinimumIsTheMinimumAwayFromWhereTheTwoTradeOverAndRoundsThatOffAcrossItsWidth() {
        XCTAssertEqual(HomeSpine.smoothMin(1, 5, 2), 1, accuracy: 1e-12)
        XCTAssertEqual(HomeSpine.smoothMin(5, 1, 2), 1, accuracy: 1e-12)
        XCTAssertEqual(HomeSpine.smoothMin(3, 3, 2), 2.5, accuracy: 1e-12, "a quarter of the width below where they meet")
        // Never below the true minimum by more than that, and it has no step anywhere.
        var last = HomeSpine.smoothMin(0, 10, 2)
        for i in 1 ... 100 {
            let a = CGFloat(i) * 0.1
            let v = HomeSpine.smoothMin(a, 10 - a, 2)
            XCTAssertGreaterThanOrEqual(v, min(a, 10 - a) - 0.5 - 1e-9)
            XCTAssertLessThan(abs(v - last), 0.11)
            last = v
        }
    }
}

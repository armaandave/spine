import SketchedSpine
import SwiftUI
import XCTest
@testable import Spine

/// The hairlines from the cord to a post's poster, ported from the design's `branch()`: the same post draws the same
/// lines on every launch and every phone. The expected numbers come from running the design's own JavaScript.
final class FeedBranchTests: XCTestCase {
    private func numbers(_ lines: [HomeLine]) -> [[Double]] {
        lines.map { line in
            [line.start.x, line.start.y, line.control1.x, line.control1.y, line.control2.x, line.control2.y, line.end.x, line.end.y]
                .map { Double($0) }
        }
    }

    func testTheStringHashIsTheDesigns() {
        XCTAssertEqual(FiberRandom.hash("1|Sinners"), 1_077_986_814)
        XCTAssertEqual(FiberRandom.hash("987654321|The Bear"), 459_127_665)
        XCTAssertEqual(FiberRandom.hash("3|Ünïcode ★"), 1_387_985_919, "UTF-16 units, kept to 32 bits")
    }

    func testTheLinesAreExactlyWhatTheDesignDraws() {
        let cases: [(Int, String, CGFloat, CGFloat, [[Double]])] = [
            (1, "Sinners", 48, 96, [
                [30, 43.8, 41.8, 43.2, 41.2, 46.7, 53, 47.7],
                [30, 47.4, 39.8, 48, 43.2, 40.8, 53, 40],
                [30, 52.6, 43, 53, 40, 59.8, 53, 60.1],
            ]),
            (2, "Little Secrets", 48, 96, [
                [30, 43.1, 43.1, 44.6, 39.9, 37.3, 53, 37.6],
                [30, 48, 43.2, 46, 39.8, 49, 53, 47.8],
                [30, 51.2, 41.4, 49.1, 41.6, 54.7, 53, 55.4],
            ]),
            (12345, "Severance", 40, 84, [
                [30, 36.3, 40.5, 37.3, 42.5, 40.2, 53, 41],
                [30, 40.4, 39.8, 41.8, 43.2, 32.8, 53, 30.9],
                [30, 45.1, 42.9, 46.2, 40.1, 44.5, 53, 45.7],
            ]),
            (987_654_321, "The Bear", 32, 64, [
                [30, 28.7, 43.2, 29.2, 39.8, 37.6, 53, 35.6],
                [30, 34.8, 41.7, 33, 41.3, 30.4, 53, 28.7],
            ]),
        ]
        for (id, title, center, height, expected) in cases {
            let lines = FeedBranch.lines(id: id, title: title, centerY: center, posterHeight: height)
            let got = numbers(lines)
            XCTAssertEqual(got.count, expected.count, "\(title)")
            for (line, want) in zip(got, expected) {
                for (a, b) in zip(line, want) { XCTAssertEqual(a, b, accuracy: 0.0001, "\(title)") }
            }
        }
    }

    func testTheSamePostDrawsTheSameLinesAndAnotherDrawsOthers() {
        let first = FeedBranch.lines(id: 7, title: "Dune", centerY: 48, posterHeight: 96)
        XCTAssertEqual(first, FeedBranch.lines(id: 7, title: "Dune", centerY: 48, posterHeight: 96))
        XCTAssertNotEqual(first, FeedBranch.lines(id: 8, title: "Dune", centerY: 48, posterHeight: 96))
    }

    func testEveryPostHasTwoOrThreeLinesAndEveryPointStaysInTheGapBetweenTheCordAndThePoster() {
        var counts = Set<Int>()
        for id in 1 ... 300 {
            let lines = FeedBranch.lines(id: id, title: "Title \(id)", centerY: 48, posterHeight: 96)
            counts.insert(lines.count)
            XCTAssertTrue([2, 3].contains(lines.count), "post \(id)")
            for line in lines {
                for point in [line.start, line.control1, line.control2, line.end] {
                    XCTAssertGreaterThanOrEqual(point.x, FeedBranch.startX, "post \(id)")
                    XCTAssertLessThanOrEqual(point.x, FeedBranch.endX, "post \(id)")
                    XCTAssertTrue((0 ... 96).contains(point.y), "post \(id) stays on its own row")
                }
                XCTAssertEqual(line.start.x, FeedBranch.startX)
                XCTAssertEqual(line.end.x, FeedBranch.endX)
            }
        }
        XCTAssertEqual(counts, [2, 3], "both happen")
    }

    func testALineToARailOnlyAFewPointsAwayKeepsItsLandingsTogether() {
        // The rail's left edge is 14 pt from the cord: with the spread based on 30 pt the ends stay within a few points of
        // each other, where the poster's own height would spread them past 15.
        let spread = FeedBranch.lines(id: 9, title: "Hamnet", centerY: 60, posterHeight: 30, startX: 30, endX: 44)
        let tall = FeedBranch.lines(id: 9, title: "Hamnet", centerY: 60, posterHeight: 96, startX: 30, endX: 44)
        func range(_ lines: [HomeLine]) -> CGFloat { (lines.map(\.end.y).max() ?? 0) - (lines.map(\.end.y).min() ?? 0) }
        XCTAssertLessThan(range(spread), range(tall))
        for line in spread {
            XCTAssertEqual(line.start.x, 30)
            XCTAssertEqual(line.end.x, 44)
            XCTAssertTrue((50 ... 70).contains(line.end.y))
        }
    }

    func testTheLinesCycleThroughTheFourLooks() {
        XCTAssertEqual(HomeLineStyle.look(0).width, 0.6)
        XCTAssertEqual(HomeLineStyle.look(1).opacity, 0.70)
        XCTAssertEqual(HomeLineStyle.look(2).width, 0.5)
        XCTAssertEqual(HomeLineStyle.look(3).opacity, 0.60)
        XCTAssertEqual(HomeLineStyle.look(4).width, 0.6)
    }

    func testTheWingLinesLeaveTheirWingAndLandStraightDownOnTheirPosters() {
        let layout = HomeHeaderLayout(width: 430, topInset: 0)
        func landings(_ xs: [CGFloat]) -> [CGPoint] { xs.map { CGPoint(x: $0, y: layout.rowTop) } }
        let lines = HomeLineGeometry.wingLines(
            from: layout.leftWing, toLandings: landings([44, 110, 176, 999]), left: true
        )
        XCTAssertEqual(lines.count, 3, "only the first three")
        for (line, x) in zip(lines, [44.0, 110, 176]) {
            // It starts a few points inside the mark, behind the prong, on the way the strand leaves it.
            XCTAssertEqual(hypot(line.start.x - layout.leftWing.x, line.start.y - layout.leftWing.y), HomeLineGeometry.insideMark, accuracy: 0.001)
            XCTAssertEqual(line.end, CGPoint(x: x, y: layout.rowTop))
            XCTAssertEqual(line.control2.x, line.end.x, "arrives vertically")
            XCTAssertLessThan(line.control2.y, line.end.y)
            XCTAssertLessThan(line.control1.x, line.start.x, "the left wing's lines fan out to the left")
        }
        let right = HomeLineGeometry.wingLines(
            from: layout.rightWing, toLandings: landings([256, 322]), left: false
        )
        XCTAssertEqual(right.count, 2, "fewer titles, fewer lines")
        XCTAssertGreaterThan(right[0].control1.x, right[0].start.x)
    }

    func testAPulledStrandIsTautAtFullPullAndBowedAtRest() {
        let from = CGPoint(x: 189, y: 301)
        let to = CGPoint(x: 100, y: 454)
        let slack = HomeLineGeometry.wingLine(from: from, angle: 2.35, to: to, index: 0, taut: 0)
        let taut = HomeLineGeometry.wingLine(from: from, angle: 2.35, to: to, index: 0, taut: 1)
        func bow(_ line: HomeLine) -> CGFloat {
            // How far the controls sit from the chord (the line from start to end).
            func away(_ p: CGPoint) -> CGFloat {
                let dx = line.end.x - line.start.x, dy = line.end.y - line.start.y
                return abs((p.x - line.start.x) * dy - (p.y - line.start.y) * dx) / hypot(dx, dy)
            }
            return away(line.control1) + away(line.control2)
        }
        XCTAssertGreaterThan(bow(slack), 20)
        XCTAssertEqual(bow(taut), 0, accuracy: 0.001)
        XCTAssertEqual(taut.end, slack.end, "tied to the same poster")
        let half = HomeLineGeometry.wingLine(from: from, angle: 2.35, to: to, index: 0, taut: 0.5)
        XCTAssertEqual(bow(half), bow(slack) / 2, accuracy: 1.5)
    }

    func testTheCordBendsOnceFromBetweenThePostersToTheLeftEdge() {
        let layout = HomeHeaderLayout(width: 430, topInset: 0)
        let start = CGPoint(x: layout.tail.x, y: layout.tail.y - 2.5)
        let line = HomeSpine.line(
            start: start, tailY: layout.tail.y, centerX: layout.centerX, edgeX: HomeSectionSpec.cordX,
            bendStart: 587, bendEnd: 681, endY: 1500
        )
        XCTAssertEqual(line.points[0], start)
        let xs = line.points.map(\.x)
        XCTAssertEqual(xs.min() ?? 0, min(HomeSectionSpec.cordX, layout.tail.x), accuracy: 0.01)
        XCTAssertEqual(xs.max() ?? 0, max(layout.tail.x, layout.centerX), accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(line.points.last?.y ?? 0, 1500)
        XCTAssertEqual(line.points.last?.x ?? 0, HomeSectionSpec.cordX, accuracy: 0.01)
        // It is straight down the middle at the bend's start, and straight down the left edge at its end.
        func point(atArc arc: CGFloat) -> CGPoint {
            line.points[Int((arc / HomeSpine.step).rounded())]
        }
        XCTAssertEqual(point(atArc: line.bendStart).x, layout.centerX, accuracy: 0.5)
        XCTAssertEqual(point(atArc: line.bendStart).y, 587, accuracy: 4)
        XCTAssertEqual(point(atArc: line.bendEnd).x, HomeSectionSpec.cordX, accuracy: 0.5)
        XCTAssertEqual(point(atArc: line.bendEnd).y, 681, accuracy: 4)
        // It never runs back up.
        for (a, b) in zip(line.points, line.points.dropFirst()) { XCTAssertGreaterThanOrEqual(b.y, a.y) }
        // It leaves the middle just under the posters, 4 pt above the headings (137 pt under the row's top), and reaches the
        // left edge level with the next section's top (the row is 183 pt tall, then 44 pt).
        XCTAssertEqual(HomeSectionSpec.bendStart(rowTop: 454), 587)
        XCTAssertEqual(HomeSectionSpec.bendEnd(rowTop: 454), 681)
    }
}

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

    func testThePullPosesReelTheOuterPostersInBehindTheMiddleAndLiftTheGroup() {
        let width: CGFloat = 398
        func pose(_ slot: Int, _ side: CGFloat, count: Int = 3, _ p: CGFloat) -> TileGeometry.PullPose {
            TileGeometry.pullPose(slot: slot, side: side, count: count, progress: p, contentWidth: width)
        }
        // At rest nothing has moved.
        for slot in 0 ... 2 {
            XCTAssertEqual(pose(slot, -1, 0), TileGeometry.PullPose(dx: 0, dy: 0, scale: 1, dim: 0))
        }
        // Fully pulled: the whole group is 10 pt up, the middle poster is as it was, and the two outer ones sit behind it.
        let middle = HomeDesign.Metric.fan(index: 1, side: -1, contentWidth: width)
        for slot in [0, 2] {
            let outer = HomeDesign.Metric.fan(index: slot, side: -1, contentWidth: width)
            let full = pose(slot, -1, 1)
            XCTAssertEqual(outer.x + full.dx, middle.x, accuracy: 0.0001)
            XCTAssertEqual(full.dy, -10)
            XCTAssertEqual(full.scale, TileGeometry.foldScale, accuracy: 0.0001)
            XCTAssertEqual(full.dim, Double(TileGeometry.foldDim), accuracy: 0.0001)
        }
        XCTAssertEqual(pose(1, -1, 1), TileGeometry.PullPose(dx: 0, dy: -10, scale: 1, dim: 0))
        // Halfway is halfway, on both sides, and a poster in a group of one only lifts.
        XCTAssertEqual(pose(0, 1, 0.5).dy, -5)
        XCTAssertEqual(pose(0, 1, 0.5).scale, 1 - (1 - TileGeometry.foldScale) / 2, accuracy: 0.0001)
        XCTAssertEqual(pose(0, -1, count: 1, 1), TileGeometry.PullPose(dx: 0, dy: -10, scale: 1, dim: 0))
        // Out of range progress is held.
        XCTAssertEqual(pose(0, -1, 7), pose(0, -1, 1))
        XCTAssertEqual(pose(0, -1, -3), pose(0, -1, 0))
    }

    func testTheCordBendsOnceFromBetweenThePostersToTheLeftEdge() {
        let layout = HomeHeaderLayout(width: 430, topInset: 0)
        for lane in HomeLineGeometry.lanes.indices {
            let path = HomeLineGeometry.cordPath(
                lane: lane, tail: layout.tail, centerX: layout.centerX, bendStart: 612, bendEnd: 716, endY: 1500
            )
            let box = path.boundingRect
            XCTAssertEqual(box.minX, min(HomeLineGeometry.laneX(lane), layout.tail.x), accuracy: 0.01)
            XCTAssertEqual(
                box.maxX, max(layout.tail.x, layout.centerX + HomeLineGeometry.lanes[lane]), accuracy: 0.01
            )
            XCTAssertEqual(box.maxY, 1500, accuracy: 0.01)
            XCTAssertEqual(path.currentPoint?.x ?? 0, HomeLineGeometry.laneX(lane), accuracy: 0.01)
        }
        // With no Up next the bend is shorter and still never doubles back.
        XCTAssertEqual(HomeSectionSpec.bendEnd(rowBottom: 594), 694, "24 above the next section, 124 under the row")
    }
}

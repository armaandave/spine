import XCTest
@testable import Spine

/// "Word rises": the pose of Home's top at every moment of a tile opening (`OpenPose`).
final class OpenPoseTests: XCTestCase {
    private let layout = HomeHeaderLayout(width: 430, topInset: 62)
    private let accuracy: CGFloat = 0.001

    // MARK: Header

    func testTheHeaderIsAtRestAtZeroAndGoesToTheTopLeftAtOne() {
        let rest = OpenPose.header(p: 0, layout: layout)
        XCTAssertEqual(rest.scale, 1)
        XCTAssertEqual(rest.wordLeft, layout.hLeft, accuracy: accuracy)
        XCTAssertEqual(rest.wordTop, layout.wordTop, accuracy: accuracy)
        XCTAssertEqual(rest.dateTop, layout.dateTop, accuracy: accuracy)
        XCTAssertEqual(rest.height, layout.restHeight, accuracy: accuracy)

        let open = OpenPose.header(p: 1, layout: layout)
        XCTAssertEqual(open.scale, 0.42, accuracy: accuracy)
        // The word's ink starts at the page's margin.
        XCTAssertEqual(open.wordLeft + HomeHeaderLayout.hInk.minX * 0.42, 16, accuracy: accuracy)
        // The design's screen places, turned into the page's by the status bar's height: the date well under the island.
        XCTAssertEqual(open.dateTop + 62, 76, accuracy: accuracy)
        XCTAssertEqual(open.wordTop + 62, 96, accuracy: accuracy)
        XCTAssertGreaterThan(open.dateTop + 62, 62 + 8, "clear of the status bar and the Dynamic Island")
        XCTAssertEqual(open.height + 62, 128, accuracy: accuracy, "the open tile starts 128 pt down the screen")
    }

    func testAPointOfTheWordTravelsWithItAndTheMarkStaysInsideTheWord() {
        let tip = layout.tail
        XCTAssertEqual(OpenPose.mapped(tip, header: OpenPose.header(p: 0, layout: layout), layout: layout).x, tip.x, accuracy: accuracy)
        let open = OpenPose.header(p: 1, layout: layout)
        let mapped = OpenPose.mapped(tip, header: open, layout: layout)
        // The tail is still under the mark, in the top-left word, clear of the date above.
        XCTAssertGreaterThan(mapped.y, open.wordTop)
        XCTAssertLessThan(mapped.x, 16 + HomeHeaderLayout.inkSpan * 0.42 + 1)
        XCTAssertGreaterThan(mapped.y, open.dateTop + HomeHeaderLayout.dateLine)
    }

    func testTheHeaderOnlyEverMovesOneWay() {
        var last = OpenPose.header(p: 0, layout: layout)
        for p in stride(from: CGFloat(0.05), through: 1, by: 0.05) {
            let now = OpenPose.header(p: p, layout: layout)
            XCTAssertLessThanOrEqual(now.scale, last.scale)
            XCTAssertLessThanOrEqual(now.wordTop, last.wordTop)
            XCTAssertLessThanOrEqual(now.wordLeft, last.wordLeft)
            XCTAssertLessThanOrEqual(now.height, last.height)
            last = now
        }
    }

    func testTheSectionGrowsFromTheClosedRowToTheOpenTile() {
        XCTAssertEqual(OpenPose.sectionHeight(p: 0), 140)
        XCTAssertEqual(OpenPose.sectionHeight(p: 1), 410)
        XCTAssertEqual(OpenPose.pageShift(p: 0, layout: layout), 0, accuracy: accuracy)
    }

    func testHeadingsLeaveFastAndTheOpenTitleComesInLate() {
        XCTAssertEqual(OpenPose.headingOpacity(0), 1)
        XCTAssertEqual(OpenPose.headingOpacity(0.5), 0, accuracy: 0.0001)
        XCTAssertEqual(OpenPose.chromeOpacity(0.5), 0)
        XCTAssertEqual(OpenPose.chromeOpacity(0.9), 1, accuracy: 0.0001)
    }

    // MARK: Carousel

    func testTheCarouselPlacesPostersByTheirDistanceFromTheMiddle() {
        let cx = layout.centerX
        XCTAssertEqual(OpenPose.x(d: 0, centerX: cx), cx)
        XCTAssertEqual(OpenPose.x(d: 1, centerX: cx), cx + 128)
        XCTAssertEqual(OpenPose.x(d: -1, centerX: cx), cx - 128)
        XCTAssertEqual(OpenPose.x(d: 2, centerX: cx), cx + 128 + 82)
        XCTAssertEqual(OpenPose.x(d: 9, centerX: cx), OpenPose.x(d: 3.4, centerX: cx), "no further than 3.4 places")
        XCTAssertEqual(OpenPose.scale(d: 0), 1)
        XCTAssertEqual(OpenPose.scale(d: 1), 1 / 1.26, accuracy: accuracy)
        XCTAssertEqual(OpenPose.dim(d: 0), 0)
        XCTAssertEqual(OpenPose.dim(d: 3), 0.5)
        XCTAssertEqual(OpenPose.opacity(d: 2.5), 1)
        XCTAssertEqual(OpenPose.opacity(d: 3.4), 0, accuracy: 0.0001)
    }

    func testTheCenteredPostersFootIs378OnScreen() {
        let top = OpenPose.openTop(d: 0, layout: layout)
        XCTAssertEqual(top.y + 62 + 180, 378, accuracy: accuracy)
        let side = OpenPose.openTop(d: 1, layout: layout)
        XCTAssertEqual(side.y + 62 + 180 * OpenPose.scale(d: 1), 378, accuracy: accuracy, "all feet on one line")
    }

    func testAPosterIsInTheClosedRowAtZeroAndInTheCarouselAtOne() {
        let closed = OpenPose.Closed(top: CGPoint(x: 60, y: 331), scale: 0.46, opacity: 1)
        let wing = CGPoint(x: 150, y: 40)
        for d: CGFloat in [-2, 0, 1, 4] {
            let start = OpenPose.poster(p: 0, d: d, active: true, closed: closed, wing: wing, layout: layout)
            XCTAssertEqual(start.top, closed.top)
            XCTAssertEqual(start.scale, closed.scale, accuracy: accuracy)
            XCTAssertEqual(start.dim, 0)
            let end = OpenPose.poster(p: 1, d: d, active: true, closed: closed, wing: wing, layout: layout)
            XCTAssertEqual(end.top.x, OpenPose.openTop(d: d, layout: layout).x, accuracy: accuracy)
            XCTAssertEqual(end.top.y, OpenPose.openTop(d: d, layout: layout).y, accuracy: accuracy)
            XCTAssertEqual(end.opacity, OpenPose.opacity(d: d), accuracy: 0.0001)
        }
    }

    func testTheCenteredPosterSetsOutFirst() {
        let closed = OpenPose.Closed(top: CGPoint(x: 60, y: 331), scale: 0.46, opacity: 1)
        let wing = CGPoint(x: 150, y: 40)
        let centered = OpenPose.poster(p: 0.2, d: 0, active: true, closed: closed, wing: wing, layout: layout)
        let far = OpenPose.poster(p: 0.2, d: 3, active: true, closed: closed, wing: wing, layout: layout)
        XCTAssertGreaterThan(centered.along, far.along)
    }

    func testThePostersOfTheOtherTileAreReeledIntoItsWingAndFade() {
        let closed = OpenPose.Closed(top: CGPoint(x: 300, y: 331), scale: 0.46, opacity: 1)
        let wing = CGPoint(x: 250, y: 40)
        let end = OpenPose.poster(p: 1, d: 0, active: false, closed: closed, wing: wing, layout: layout)
        XCTAssertEqual(end.top, wing)
        XCTAssertEqual(end.scale, 0.1, accuracy: accuracy)
        XCTAssertEqual(end.opacity, 0, accuracy: 0.0001)
        let start = OpenPose.poster(p: 0, d: 0, active: false, closed: closed, wing: wing, layout: layout)
        XCTAssertEqual(start.top, closed.top)
        XCTAssertEqual(start.opacity, 1)
    }

    // MARK: Strands

    func testAStrandLeavesTheTailForTheCenteredPosterAndSlidesToAWingForTheOthers() {
        let tail = CGPoint(x: 200, y: 100), left = CGPoint(x: 150, y: 80), right = CGPoint(x: 250, y: 80)
        let center = OpenPose.origin(d: 0, tail: tail, leftWing: left, rightWing: right)
        XCTAssertEqual(center.point, tail)
        XCTAssertEqual(center.angle, Double.pi / 2, accuracy: 0.0001)
        let farRight = OpenPose.origin(d: 3, tail: tail, leftWing: left, rightWing: right)
        XCTAssertEqual(farRight.point, right)
        XCTAssertEqual(farRight.angle, Double.pi / 2 - 0.78, accuracy: 0.0001)
        let farLeft = OpenPose.origin(d: -3, tail: tail, leftWing: left, rightWing: right)
        XCTAssertEqual(farLeft.point, left)
        let half = OpenPose.origin(d: 0.4, tail: tail, leftWing: left, rightWing: right)
        XCTAssertEqual(half.point.x, 225, accuracy: accuracy)
    }

    func testAnOpenStrandLandsOnItsPostersTopAndArrivesStraightDown() {
        let end = CGPoint(x: 215, y: 136)
        let line = OpenPose.cubic(from: CGPoint(x: 200, y: 40), angle: Double.pi / 2, to: end, inside: 0)
        XCTAssertEqual(line.end, end)
        XCTAssertEqual(line.control2.x, end.x, accuracy: accuracy)
        XCTAssertLessThan(line.control2.y, end.y)
    }

    func testAStrandIsItsClosedOneAtZeroAndItsOpenOneAtOne() {
        let closed = HomeLine(
            start: CGPoint(x: 1, y: 2), control1: CGPoint(x: 3, y: 4), control2: CGPoint(x: 5, y: 6),
            end: CGPoint(x: 7, y: 8), width: 0.6, opacity: 0.6
        )
        let end = CGPoint(x: 215, y: 136)
        let tail = CGPoint(x: 200, y: 40), wings = (CGPoint(x: 150, y: 30), CGPoint(x: 250, y: 30))
        let atZero = OpenPose.carouselStrand(
            d: 0, along: 0, closed: closed, closedOpacity: 0.6, end: end,
            tail: tail, leftWing: wings.0, rightWing: wings.1, inside: 2.5
        )
        XCTAssertEqual(atZero, closed)
        let atOne = OpenPose.carouselStrand(
            d: 0, along: 1, closed: closed, closedOpacity: 0.6, end: end,
            tail: tail, leftWing: wings.0, rightWing: wings.1, inside: 2.5
        )
        XCTAssertEqual(atOne.end, end)
        XCTAssertEqual(atOne.opacity, 0.85, accuracy: 0.0001)
        let reeled = OpenPose.reeledStrand(along: 1, closed: closed, wing: wings.0)
        XCTAssertEqual(reeled.end, wings.0)
        XCTAssertEqual(reeled.opacity, 0, accuracy: 0.0001)
    }

    func testTheCordEndsAtTheBendClosedAndAtTheCenteredPostersTopOpen() {
        let bend: CGFloat = 420
        XCTAssertEqual(OpenPose.cordEnd(p: 0, bendStart: bend, layout: layout), bend, accuracy: accuracy)
        XCTAssertEqual(
            OpenPose.cordEnd(p: 1, bendStart: bend, layout: layout), OpenPose.openTop(d: 0, layout: layout).y,
            accuracy: accuracy
        )
    }
}

import SwiftUI
import XCTest
@testable import Spine

/// "Word rises": the pose of Home's top at every moment of a tile opening (`OpenPose`).
final class OpenPoseTests: XCTestCase {
    private let layout = HomeHeaderLayout(width: 430, topInset: 62)
    private let accuracy: CGFloat = 0.001

    // MARK: Header

    func testTheMarkIsAtRestAtZeroAndRisesGrownAndCenteredAtOne() {
        let rest = OpenPose.header(p: 0, layout: layout)
        XCTAssertEqual(rest.markRect, layout.markRect)
        XCTAssertEqual(rest.scale, 1)
        XCTAssertEqual(rest.height, layout.restHeight, accuracy: accuracy)

        let open = OpenPose.header(p: 1, layout: layout)
        XCTAssertEqual(open.scale, 0.76, accuracy: accuracy)
        XCTAssertEqual(open.markRect.midX, layout.centerX, accuracy: accuracy, "centered on the page")
        XCTAssertEqual(open.markRect.height, 50, accuracy: 1, "about 50 pt tall at 430, where it is 66 in the word")
        // The design's screen places, turned into the page's by the status bar's height: well under the island.
        XCTAssertEqual(open.markRect.minY + 62, 80, accuracy: accuracy)
        XCTAssertEqual(open.height + 62, 148, accuracy: accuracy, "the open tile starts 148 pt down the screen")
        XCTAssertLessThan(open.markRect.maxY + 62, 148 - 10, "room for the strands above the posters")
    }

    func testThePointsOfTheWordTravelWithTheMark() {
        let tip = layout.tail
        XCTAssertEqual(OpenPose.mapped(tip, header: OpenPose.header(p: 0, layout: layout), layout: layout).x, tip.x, accuracy: accuracy)
        let open = OpenPose.header(p: 1, layout: layout)
        let mapped = OpenPose.mapped(tip, header: open, layout: layout)
        XCTAssertEqual(mapped.x, layout.centerX, accuracy: accuracy, "the tail is the middle of the mark")
        XCTAssertEqual(
            mapped.y, open.markRect.minY + (tip.y - layout.markRect.minY) * 0.76, accuracy: accuracy
        )
    }

    func testTheHeaderOnlyEverMovesOneWay() {
        var last = OpenPose.header(p: 0, layout: layout)
        for p in stride(from: CGFloat(0.05), through: 1, by: 0.05) {
            let now = OpenPose.header(p: p, layout: layout)
            XCTAssertGreaterThanOrEqual(now.scale, 0)
            XCTAssertLessThanOrEqual(now.markRect.minY, last.markRect.minY)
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

    func testTheCenteredPostersFootIs398OnScreen() {
        let top = OpenPose.openTop(d: 0, layout: layout)
        XCTAssertEqual(top.y + 62 + 180, 398, accuracy: accuracy)
        let side = OpenPose.openTop(d: 1, layout: layout)
        XCTAssertEqual(side.y + 62 + 180 * OpenPose.scale(d: 1), 398, accuracy: accuracy, "all feet on one line")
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

    // MARK: Strands

    func testStrandsLeaveFromThePointsOfTheMarksOwnOutline() {
        // The contour comes from the mark's real path: a start nudged into the mark is inside it, and one nudged out is not.
        let outline = HomeMarkShape().path(in: MarkContour.box)
        for step in 2 ... 98 {
            let share = CGFloat(step) / 100
            let contour = MarkContour.at(share)
            let normal = CGPoint(x: CGFloat(cos(contour.angle)), y: CGFloat(sin(contour.angle)))
            let inside = CGPoint(x: contour.point.x - 0.6 * normal.x, y: contour.point.y - 0.6 * normal.y)
            let outside = CGPoint(x: contour.point.x + 0.6 * normal.x, y: contour.point.y + 0.6 * normal.y)
            XCTAssertTrue(outline.contains(inside, eoFill: true), "share \(share) is on the outline, its normal pointing out")
            XCTAssertFalse(outline.contains(outside, eoFill: true), "share \(share)")
        }
    }

    func testTheCenteredPostersStrandLeavesFromTheTailsTipAndTheOthersGoRoundTowardTheWings() {
        let header = OpenPose.header(p: 1, layout: layout)
        let center = OpenPose.origin(d: 0, header: header)
        XCTAssertEqual(center.point.x, layout.centerX, accuracy: 0.5)
        XCTAssertEqual(center.angle, Double.pi / 2, accuracy: 0.05, "straight down from the tail's tip")
        XCTAssertEqual(center.point.y, OpenPose.markPoint(CGPoint(x: 0, y: 875), header: header).y, accuracy: 0.5)
        let tipLeft = OpenPose.origin(d: -3, header: header)
        let tipRight = OpenPose.origin(d: 3, header: header)
        XCTAssertEqual(tipLeft.point.x, header.markRect.midX - 349.25 * header.markRect.width / 710, accuracy: 1)
        XCTAssertEqual(tipRight.point.x, header.markRect.midX + 349.25 * header.markRect.width / 710, accuracy: 1)
        XCTAssertEqual(OpenPose.origin(d: 9, header: header).point, tipRight.point, "no further than the wing's tip")
    }

    func testTheStartsMoveAlongTheContourWithThePostersOffsetAndNeverJump() {
        let header = OpenPose.header(p: 1, layout: layout)
        var last = OpenPose.origin(d: -3, header: header).point
        var travelled: CGFloat = 0
        let k = header.markRect.width / 710
        for step in -29 ... 30 {
            let point = OpenPose.origin(d: CGFloat(step) / 10, header: header).point
            // Left to right across the mark (a little slack: the tail's sides lean in a hair).
            XCTAssertGreaterThanOrEqual(point.x - last.x, -1.5 * k, "d \(Double(step) / 10)")
            // A tenth of a place moves the start a short way along the edge, never from one prong to another.
            XCTAssertLessThan(hypot(point.x - last.x, point.y - last.y), 40 * k, "d \(Double(step) / 10)")
            travelled += hypot(point.x - last.x, point.y - last.y)
            last = point
        }
        XCTAssertGreaterThan(travelled, 600 * k, "the whole underside, wing to wing")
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
        let header = OpenPose.header(p: 1, layout: layout)
        let atZero = OpenPose.carouselStrand(
            d: 0, along: 0, closed: closed, closedOpacity: 0.6, end: end, header: header, inside: 2.5
        )
        XCTAssertEqual(atZero, closed)
        let atOne = OpenPose.carouselStrand(
            d: 0, along: 1, closed: closed, closedOpacity: 0.6, end: end, header: header, inside: 2.5
        )
        XCTAssertEqual(atOne.end, end)
        XCTAssertEqual(atOne.opacity, 0.85, accuracy: 0.0001)
        let wing = CGPoint(x: 150, y: 30)
        let reeled = OpenPose.reeledStrand(along: 1, closed: closed, wing: wing)
        XCTAssertEqual(reeled.end, wing)
        XCTAssertEqual(reeled.opacity, 0, accuracy: 0.0001)
    }

    // MARK: The cord

    func testTheBendStartsUnderTheRowClosedAndAtTheGlassesBottomEdgeOpen() {
        let closed = HomeSectionSpec.bendStart(rowTop: layout.rowTop)
        for tile in HomeTileID.allCases {
            XCTAssertEqual(OpenPose.bendStart(p: 0, tile: tile, layout: layout), closed, accuracy: accuracy)
            let open = OpenPose.bendStart(p: 1, tile: tile, layout: layout)
            XCTAssertEqual(
                open, OpenPose.header(p: 1, layout: layout).height + OpenPose.panelBottomLocal(tile: tile), accuracy: accuracy,
                "starts exactly at the bottom edge of the rail or the buttons"
            )
            // And never above it, at any moment of the open.
            for p in stride(from: CGFloat(0), through: 1, by: 0.1) {
                let glass = OpenPose.header(p: p, layout: layout).height + OpenPose.panelBottomLocal(tile: tile)
                let start = OpenPose.bendStart(p: p, tile: tile, layout: layout)
                XCTAssertGreaterThanOrEqual(start, closed + OpenPose.pageShift(p: p, layout: layout) - accuracy)
                XCTAssertLessThanOrEqual(start, max(glass, closed + OpenPose.pageShift(p: p, layout: layout)) + accuracy)
            }
        }
        XCTAssertEqual(OpenPose.panelBottomLocal(tile: .inProgress), 268 + 78 + 36)
        XCTAssertEqual(OpenPose.panelBottomLocal(tile: .trending), 410 - 16)
    }

    func testTheCordAboveTheBendFadesAsTheTileOpensAndIsAllThereClosed() {
        XCTAssertEqual(OpenPose.cordAbove(p: 0), 1)
        XCTAssertEqual(OpenPose.cordAbove(p: 1), 0)
        var last = 1.0
        for p in stride(from: CGFloat(0), through: 1, by: 0.05) {
            XCTAssertLessThanOrEqual(OpenPose.cordAbove(p: p), last)
            last = OpenPose.cordAbove(p: p)
        }
    }
}

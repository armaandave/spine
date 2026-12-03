import XCTest
@testable import Spine

/// The closed row's pull: six posters reeled into the word's prongs along their own strands, in a ripple from the cord
/// outward. Pure geometry: the delays, the windows, where on its strand each poster is, and that the strand is cut at
/// exactly the poster's top center.
final class ClosedRowPullTests: XCTestCase {
    private let layout = HomeHeaderLayout(width: 430, topInset: 62)
    private let contentWidth: CGFloat = 398
    private let accuracy: CGFloat = 0.0001

    private func poster(_ tile: Int, _ slot: Int, _ p: CGFloat) -> ClosedRowPull.Poster {
        ClosedRowPull.poster(tile: tile, slot: slot, progress: p, layout: layout, contentWidth: contentWidth)
    }

    func testThePullFinishesAsTheClosedRowLeavesTheScreen() {
        // The row's bottom reaches the top of Home's content, under the status bar: no empty band is left above what
        // comes next.
        XCTAssertEqual(ClosedRowPull.span(layout: layout), layout.rowTop + TileGeometry.closedHeight, accuracy: accuracy)
        XCTAssertGreaterThan(
            ClosedRowPull.span(layout: layout), layout.leftWing.y + layout.topInset, "longer than the word leaving the screen"
        )
        XCTAssertEqual(ClosedRowPull.progress(scroll: 0, layout: layout), 0)
        XCTAssertEqual(ClosedRowPull.progress(scroll: ClosedRowPull.span(layout: layout), layout: layout), 1)
        // Eased in: halfway down the span the pull is only about a third done, so the posters stay near the page early on.
        XCTAssertEqual(
            ClosedRowPull.progress(scroll: ClosedRowPull.span(layout: layout) / 2, layout: layout), pow(0.5, 1.5), accuracy: accuracy
        )
        XCTAssertEqual(ClosedRowPull.progress(scroll: -80, layout: layout), 0, "pulled past the top")
        XCTAssertEqual(ClosedRowPull.progress(scroll: 5000, layout: layout), 1)
        // It follows the layout, not a constant.
        XCTAssertNotEqual(
            ClosedRowPull.span(layout: HomeHeaderLayout(width: 430, topInset: 47)), ClosedRowPull.span(layout: layout)
        )
    }

    /// An open tile mounts every one of its titles (up to ten), and each of them evaluates its pull. Only the first three
    /// hang on strands; the rest must come back unmoved and not index past the three strands' angles (which crashed the app
    /// the moment a poster was tapped).
    func testPostersPastTheThirdSlotAreNeverMovedAndDoNotCrash() {
        for tile in 0 ... 1 {
            for slot in 3 ... 9 {
                for p in [CGFloat(0), 0.5, 1] {
                    let pose = poster(tile, slot, p)
                    XCTAssertEqual(pose.scale, 1)
                    XCTAssertEqual(pose.opacity, 1)
                    XCTAssertEqual(pose.offset, .zero)
                }
            }
        }
        XCTAssertEqual(poster(0, -1, 0.7).offset, .zero)
    }

    func testThePostersLeaveInARippleFromTheCordOutwardAlternatingSides() {
        // left-inner, right-inner, left-middle, right-middle, left-outer, right-outer
        let order: [(tile: Int, slot: Int)] = [(0, 0), (1, 0), (0, 1), (1, 1), (0, 2), (1, 2)]
        let delays = order.map { ClosedRowPull.delay(tile: $0.tile, slot: $0.slot) }
        for (got, want) in zip(delays, [0, 0.07, 0.14, 0.21, 0.28, 0.35]) { XCTAssertEqual(got, CGFloat(want), accuracy: 0.00001) }
        // The last one's window ends exactly at the end of the scroll.
        XCTAssertEqual(delays.last! + ClosedRowPull.window, 1, accuracy: accuracy)
    }

    func testEachPostersWindowIs65PercentOfTheScrollEasedInAndOut() {
        for (tile, slot) in [(0, 2), (1, 2), (0, 0)] {
            let delay = ClosedRowPull.delay(tile: tile, slot: slot)
            XCTAssertEqual(ClosedRowPull.local(0, tile: tile, slot: slot), 0)
            XCTAssertEqual(ClosedRowPull.local(delay, tile: tile, slot: slot), 0, accuracy: accuracy)
            XCTAssertEqual(ClosedRowPull.local(delay + 0.65, tile: tile, slot: slot), 1, accuracy: accuracy)
            XCTAssertEqual(ClosedRowPull.local(1, tile: tile, slot: slot), 1, accuracy: accuracy)
            // Halfway through its window it is halfway, and the ease is slow at both ends.
            XCTAssertEqual(ClosedRowPull.local(delay + 0.325, tile: tile, slot: slot), 0.5, accuracy: accuracy)
            XCTAssertLessThan(ClosedRowPull.local(delay + 0.065, tile: tile, slot: slot), 0.065 / 0.65)
            XCTAssertGreaterThan(ClosedRowPull.local(delay + 0.585, tile: tile, slot: slot), 1 - 0.065 / 0.65)
        }
        // At a third of the way the inner posters are well under way and the outer right one has not started.
        XCTAssertGreaterThan(ClosedRowPull.local(0.33, tile: 0, slot: 0), 0.3)
        XCTAssertEqual(ClosedRowPull.local(0.33, tile: 1, slot: 2), 0)
    }

    func testAPosterIsAtItsPlaceAtRestAndAtTheEndNearTheProngSmallAndGone() {
        for tile in 0 ... 1 {
            for slot in 0 ... 2 {
                let rest = poster(tile, slot, 0)
                XCTAssertEqual(rest.t, 0)
                XCTAssertEqual(rest.along, 1)
                XCTAssertEqual(rest.scale, 1)
                XCTAssertEqual(rest.opacity, 1)
                XCTAssertEqual(rest.offset, .zero)
                XCTAssertEqual(rest.top, rest.rest)
                // Its top center is the end of its strand: the strand lands on it.
                XCTAssertEqual(rest.strand.end, rest.rest)
                let end = poster(tile, slot, 1)
                XCTAssertEqual(end.along, ClosedRowPull.endAlong, accuracy: accuracy)
                XCTAssertEqual(end.scale, 0.2, accuracy: accuracy)
                XCTAssertEqual(end.opacity, 0, accuracy: accuracy)
                // Near the prong: much closer to it than to where it started.
                let prong = tile == 0 ? layout.leftWing : layout.rightWing
                XCTAssertLessThan(hypot(end.top.x - prong.x, end.top.y - prong.y), 0.2 * hypot(rest.top.x - prong.x, rest.top.y - prong.y))
            }
        }
    }

    func testThePostersTopCenterIsExactlyWhereItsStrandIsCut() {
        for tile in 0 ... 1 {
            for slot in 0 ... 2 {
                for p in stride(from: CGFloat(0), through: 1, by: 0.05) {
                    let pose = poster(tile, slot, p)
                    XCTAssertEqual(pose.top, pose.strand.end, "tile \(tile) slot \(slot) p \(p)")
                    // The cut strand is the first part of the whole one: the same cubic evaluated at `along`.
                    let full = pose.full
                    let s = pose.along
                    func at(_ s: CGFloat) -> CGPoint {
                        let m = 1 - s
                        return CGPoint(
                            x: m * m * m * full.start.x + 3 * m * m * s * full.control1.x + 3 * m * s * s * full.control2.x + s * s * s * full.end.x,
                            y: m * m * m * full.start.y + 3 * m * m * s * full.control1.y + 3 * m * s * s * full.control2.y + s * s * s * full.end.y
                        )
                    }
                    XCTAssertEqual(pose.top.x, at(s).x, accuracy: 0.001)
                    XCTAssertEqual(pose.top.y, at(s).y, accuracy: 0.001)
                    XCTAssertEqual(pose.strand.start, full.start)
                }
            }
        }
    }

    func testEveryPostersWayIsMonotonicAndReversible() {
        for tile in 0 ... 1 {
            for slot in 0 ... 2 {
                var lastAlong: CGFloat = 1, lastScale: CGFloat = 1, lastOpacity = 1.0
                for p in stride(from: CGFloat(0), through: 1, by: 0.01) {
                    let pose = poster(tile, slot, p)
                    XCTAssertLessThanOrEqual(pose.along, lastAlong + 0.00001)
                    XCTAssertLessThanOrEqual(pose.scale, lastScale + 0.00001)
                    XCTAssertLessThanOrEqual(pose.opacity, lastOpacity + 0.00001)
                    lastAlong = pose.along; lastScale = pose.scale; lastOpacity = pose.opacity
                    // The same progress is the same pose, so scrolling back reverses it exactly.
                    XCTAssertEqual(pose, poster(tile, slot, p))
                }
            }
        }
    }

    func testAPosterIsFullyThereUntilThreeQuartersOfItsWayThenFadesToNothing() {
        let delay = ClosedRowPull.delay(tile: 0, slot: 2)
        // Find the progress where its own t is 0.75 and 1.
        func at(_ t: CGFloat) -> ClosedRowPull.Poster {
            var lo: CGFloat = delay, hi: CGFloat = delay + 0.65
            for _ in 0 ..< 60 {
                let mid = (lo + hi) / 2
                if ClosedRowPull.local(mid, tile: 0, slot: 2) < t { lo = mid } else { hi = mid }
            }
            return poster(0, 2, (lo + hi) / 2)
        }
        XCTAssertEqual(at(0.74).opacity, 1)
        XCTAssertEqual(at(0.75).opacity, 1, accuracy: 0.01)
        XCTAssertEqual(at(0.875).opacity, 0.5, accuracy: 0.02)
        XCTAssertEqual(at(0.999).opacity, 0, accuracy: 0.01)
    }

    func testTheStrandsStraightenAsTheyTighten() {
        func bow(_ pose: ClosedRowPull.Poster) -> CGFloat {
            let line = pose.full
            let dx = line.end.x - line.start.x, dy = line.end.y - line.start.y
            func away(_ p: CGPoint) -> CGFloat { abs((p.x - line.start.x) * dy - (p.y - line.start.y) * dx) / hypot(dx, dy) }
            return away(line.control1) + away(line.control2)
        }
        XCTAssertGreaterThan(bow(poster(0, 0, 0)), 20)
        XCTAssertEqual(bow(poster(0, 0, 1)), 0, accuracy: 0.001)
        XCTAssertLessThan(bow(poster(0, 0, 0.6)), bow(poster(0, 0, 0.3)))
    }

    func testTheHeadingsLeaveRightBehindTheLastPosterAndAreGoneBeforeTheyReachTheClock() {
        for layout in [HomeHeaderLayout(width: 375, topInset: 47), HomeHeaderLayout(width: 402, topInset: 62), HomeHeaderLayout(width: 430, topInset: 59)] {
            let contentWidth = layout.width - 2 * HomeDesign.Metric.pageMargin
            var last = ClosedRowPull.heading(scroll: 0, layout: layout)
            XCTAssertEqual(last.lift, 0)
            XCTAssertEqual(last.opacity, 1)
            for scroll in stride(from: CGFloat(0), through: ClosedRowPull.span(layout: layout), by: 1) {
                let heading = ClosedRowPull.heading(scroll: scroll, layout: layout)
                XCTAssertGreaterThanOrEqual(heading.lift, last.lift)
                XCTAssertLessThanOrEqual(heading.opacity, last.opacity)
                last = heading
                // Where things are below the status bar's bottom, where the clock is.
                let progress = ClosedRowPull.progress(scroll: scroll, layout: layout)
                let lowestPoster = (0 ... 1).flatMap { tile in (0 ... 2).map { slot in
                    let pose = ClosedRowPull.poster(
                        tile: tile, slot: slot, progress: progress, layout: layout, contentWidth: contentWidth
                    )
                    return pose.top.y + HomeDesign.Metric.stripPoster.height * pose.scale - scroll
                } }.max() ?? 0
                if lowestPoster > 30 { XCTAssertGreaterThan(heading.opacity, 0.9, "still under its posters at \(scroll)") }
                let top = layout.rowTop + TileGeometry.titleClosedTop - scroll - heading.lift
                if top <= 0 { XCTAssertLessThan(heading.opacity, 0.05, "behind the clock at \(scroll)") }
            }
            XCTAssertEqual(last.opacity, 0)
        }
    }
}

import SketchedSpine
import XCTest
@testable import Spine

/// The mark held at the top of the screen as Home scrolls (`MarkLock`): where it is and how big at every scroll, how the
/// spine's bend takes it, and how fast the closed row's posters are reeled into it once it is held. Pure geometry.
final class MarkLockTests: XCTestCase {
    private let accuracy: CGFloat = 0.0001
    private let layouts = [
        HomeHeaderLayout(width: 375, topInset: 47), HomeHeaderLayout(width: 402, topInset: 62),
        HomeHeaderLayout(width: 440, topInset: 62),
    ]

    /// From the mark's top to its tail's point, in the word.
    private func height(_ layout: HomeHeaderLayout) -> CGFloat {
        layout.tail.y - layout.markRect.minY
    }

    /// The scroll from which it is all the way held.
    private func heldFrom(_ layout: HomeHeaderLayout) -> CGFloat {
        layout.markRect.minY - MarkLock.topGap + MarkLock.settle + height(layout) * (1 - MarkLock.scale)
    }

    /// The scroll at which its tail, held, reaches the place the spine's bend starts.
    private func bendReached(_ layout: HomeHeaderLayout) -> CGFloat {
        HomeSectionSpec.bendStart(rowTop: layout.rowTop) - MarkLock.topGap - height(layout) * MarkLock.scale
    }

    /// The mark's box and its tail's point on the screen (y down from the top of Home's content).
    private func onScreen(_ scroll: CGFloat, _ layout: HomeHeaderLayout) -> (box: CGRect, tail: CGPoint) {
        guard let pose = MarkLock.pose(scroll: scroll, layout: layout) else {
            return (layout.markRect.offsetBy(dx: 0, dy: -scroll), CGPoint(x: layout.tail.x, y: layout.tail.y - scroll))
        }
        return (pose.markRect(layout: layout).offsetBy(dx: 0, dy: -scroll), CGPoint(x: pose.tail.x, y: pose.tail.y - scroll))
    }

    func testItHasDockedAndSettledBeforeThePageStopsCountingItsScroll() {
        for layout in layouts {
            let pose = MarkLock.pose(scroll: HomeTopArtSpec.scrollCap, layout: layout)
            XCTAssertEqual(pose?.docked, true, "\(layout.width) pt wide")
            XCTAssertEqual(pose?.tilt, 0, "\(layout.width) pt wide")
        }
    }

    func testItScrollsAwayWithTheWordUntilItNearsTheTopOfTheScreen() {
        for layout in layouts {
            let lands = layout.markRect.minY - MarkLock.topGap - MarkLock.settle
            XCTAssertGreaterThan(lands, 100)
            for scroll in stride(from: CGFloat(0), through: lands, by: 4) {
                XCTAssertNil(MarkLock.pose(scroll: scroll, layout: layout), "\(layout.width) pt wide, \(scroll) down")
            }
            XCTAssertNotNil(MarkLock.pose(scroll: lands + 0.5, layout: layout))
        }
    }

    func testHeldItStaysJustUnderTheStatusBarSmallerAndInTheMiddle() {
        for layout in layouts {
            XCTAssertLessThan(heldFrom(layout) + 40, bendReached(layout), "held for a while")
            for scroll in stride(from: heldFrom(layout), through: bendReached(layout), by: 3) {
                let pose = MarkLock.pose(scroll: scroll, layout: layout)
                let box = onScreen(scroll, layout).box
                let at = "\(layout.width) pt wide, \(scroll) down"
                XCTAssertEqual(box.minY, MarkLock.topGap, accuracy: accuracy, at)
                XCTAssertEqual(box.midX, layout.centerX, accuracy: accuracy, at)
                XCTAssertEqual(box.height, layout.markRect.height * MarkLock.scale, accuracy: accuracy, at)
                XCTAssertEqual(pose?.held ?? 0, 1, accuracy: accuracy, at)
                XCTAssertEqual(pose?.ride ?? 1, 0, accuracy: accuracy, at)
            }
        }
    }

    /// It never jumps, never moves back down the screen and never faster than the page, and its tail is never higher in the
    /// page than in the word: the spine that hangs from it would come away from it. Its top doesn't dip as it shrinks toward
    /// its tail either, until the bend takes it (then it gets smaller about its tail, which stays put on the spine).
    func testItLandsRidesAndDocksSmoothlyAndNeverPullsAwayFromItsSpine() {
        let step: CGFloat = 0.25
        for layout in layouts {
            var last = onScreen(0, layout)
            var lastScale: CGFloat = 1
            for scroll in stride(from: step, through: 1200, by: step) {
                let now = onScreen(scroll, layout)
                let scale = MarkLock.pose(scroll: scroll, layout: layout)?.scale ?? 1
                let at = "\(layout.width) pt wide, \(scroll) down"
                XCTAssertLessThanOrEqual(now.tail.y, last.tail.y + accuracy, at)
                XCTAssertGreaterThanOrEqual(now.tail.y, last.tail.y - step - accuracy, at)
                if scroll <= bendReached(layout) {
                    XCTAssertLessThanOrEqual(now.box.minY, last.box.minY + accuracy, at)
                    XCTAssertGreaterThanOrEqual(now.box.minY, last.box.minY - step - accuracy, at)
                    XCTAssertLessThan(abs(now.tail.x - last.tail.x), step, at)
                } else {
                    // Riding the bend it goes across as fast as the bend does, never back.
                    XCTAssertLessThanOrEqual(now.tail.x, last.tail.x + accuracy, at)
                    XCTAssertLessThan(last.tail.x - now.tail.x, 5 * step, at)
                }
                XCTAssertLessThanOrEqual(scale, lastScale + accuracy, at)
                XCTAssertLessThan(lastScale - scale, 0.005, at)
                XCTAssertGreaterThanOrEqual(now.tail.y + scroll, layout.tail.y - accuracy, at)
                last = now
                lastScale = scale
            }
        }
    }

    /// Where the spine's line is `y` down the page, across.
    private func x(of line: HomeSpine.Line, atY y: CGFloat) -> CGFloat {
        let points = line.points
        guard let index = points.firstIndex(where: { $0.y >= y }), index > 0 else { return points.first?.x ?? 0 }
        let a = points[index - 1]
        let b = points[index]
        return a.x + (b.x - a.x) * (y - a.y) / max(b.y - a.y, 1e-6)
    }

    /// Once the spine's bend reaches it, its tail stays on the spine as the bend carries it to the left edge, and it gets
    /// smaller as the spine gets narrower there; then it is held over the left edge at the feed's size, however far the page
    /// goes on.
    func testTheSpinesBendCarriesItToTheLeftEdgeWhereItStays() {
        for layout in layouts {
            let bendStart = HomeSectionSpec.bendStart(rowTop: layout.rowTop)
            let bendEnd = HomeSectionSpec.bendEnd(rowTop: layout.rowTop)
            let line = HomeSpine.line(
                start: CGPoint(x: layout.centerX, y: bendStart - 100), tailY: bendStart - 97.5, centerX: layout.centerX,
                edgeX: HomeSectionSpec.cordX, bendStart: bendStart, bendEnd: bendEnd, endY: bendEnd + 100
            )
            let docks = bendEnd - MarkLock.topGap - height(layout) * MarkLock.scale
            var rode = false
            for scroll in stride(from: heldFrom(layout), through: 4000, by: 1) {
                guard let pose = MarkLock.pose(scroll: scroll, layout: layout) else {
                    XCTFail("held from \(heldFrom(layout))")
                    continue
                }
                let at = "\(layout.width) pt wide, \(scroll) down"
                XCTAssertEqual(pose.tail.y - scroll, MarkLock.topGap + height(layout) * MarkLock.scale, accuracy: accuracy, at)
                if pose.tail.y < bendEnd + 50 {
                    XCTAssertEqual(pose.tail.x, x(of: line, atY: pose.tail.y), accuracy: 0.5, "on the spine, \(at)")
                }
                if scroll <= bendReached(layout) {
                    XCTAssertEqual(pose.ride, 0, accuracy: accuracy, at)
                    XCTAssertEqual(pose.scale, MarkLock.scale, accuracy: accuracy, at)
                } else if scroll < docks {
                    XCTAssertFalse(pose.docked, at)
                    XCTAssertEqual(pose.headerOpacity, 1, at)
                    XCTAssertGreaterThanOrEqual(pose.scale, MarkLock.feedScale - accuracy, at)
                    XCTAssertLessThanOrEqual(pose.scale, MarkLock.scale + accuracy, at)
                    if (0.2 ... 0.8).contains(pose.ride) { rode = true }
                } else {
                    XCTAssertTrue(pose.docked, at)
                    XCTAssertEqual(pose.headerOpacity, 0, at)
                    XCTAssertEqual(pose.tail.x, HomeSectionSpec.cordX, accuracy: accuracy, at)
                    XCTAssertEqual(pose.scale, MarkLock.feedScale, accuracy: accuracy, at)
                }
            }
            XCTAssertTrue(rode, "it rides the bend over a stretch of scroll")
        }
    }

    /// Riding the bend it leans with the spine, its tail toward the left edge, then comes back upright, swinging no more
    /// than a hair past, and is exactly upright before the bend and a little way down the edge, smoothly all the way.
    func testItLeansWithTheBendAndSettlesUprightJustPastIt() {
        for layout in layouts {
            let bend = HomeSectionSpec.bendEnd(rowTop: layout.rowTop) - HomeSectionSpec.bendStart(rowTop: layout.rowTop)
            let settled = bendReached(layout) + bend + MarkLock.tiltSettle
            var most: CGFloat = 0
            var least: CGFloat = 0
            var last: CGFloat = 0
            for scroll in stride(from: heldFrom(layout), through: settled + 200, by: 0.5) {
                let tilt = MarkLock.pose(scroll: scroll, layout: layout)?.tilt ?? .nan
                let at = "\(layout.width) pt wide, \(scroll) down"
                if scroll <= bendReached(layout) || scroll >= settled {
                    XCTAssertEqual(tilt, 0, accuracy: 1e-9, at)
                }
                XCTAssertLessThan(abs(tilt - last), 0.02, "no jump, \(at)")
                most = max(most, tilt)
                least = min(least, tilt)
                last = tilt
            }
            XCTAssertGreaterThan(most, 0.05, "it leans toward the left edge, \(layout.width) pt wide")
            XCTAssertGreaterThan(least, -most / 4, "it swings back only a hair past upright, \(layout.width) pt wide")
        }
    }

    /// Docked, the spine is gone at its tail's tip, and the page and the feed's rows hand it over to the mark's own drawing
    /// under the stretch where its bones get smaller.
    func testDockedItTakesTheSpineInAtItsTailsTip() {
        for layout in layouts {
            let docks = HomeSectionSpec.bendEnd(rowTop: layout.rowTop) - MarkLock.topGap - height(layout) * MarkLock.scale
            guard let pose = MarkLock.pose(scroll: docks + 200, layout: layout) else { return XCTFail() }
            let tailOnScreen = pose.tail.y - (docks + 200) + layout.topInset
            let tip = MarkLock.dockedTip(layout: layout)
            XCTAssertEqual(tip, tailOnScreen + HomeSpineTop.tailLift * MarkLock.feedScale, accuracy: accuracy)
            let intake = MarkLock.intake(markScale: MarkLock.feedScale)
            XCTAssertGreaterThan(MarkLock.dockedCut(layout: layout), tip + intake.zone, "under the smaller bones")
            XCTAssertLessThan(MarkLock.dockedCut(layout: layout), tip + intake.zone + 20)
        }
    }

    /// Held, the posters are reeled in faster than the page's own pull: never slower than that pull, never back out, and no
    /// jump. The last is in just before the row's headings start to leave, and not long before.
    func testTheRowsPostersAreAllInJustBeforeItsHeadingsLeave() {
        for layout in layouts {
            let contentWidth = layout.width - 2 * HomeDesign.Metric.pageMargin
            let end = MarkLock.reelEnd(layout: layout)
            XCTAssertLessThan(end, ClosedRowPull.headingStart(layout: layout))
            XCTAssertGreaterThan(end, ClosedRowPull.headingStart(layout: layout) - 10)
            var last: CGFloat = 0
            for scroll in stride(from: CGFloat(0), through: 700, by: 0.5) {
                let pose = MarkLock.pose(scroll: scroll, layout: layout)
                let progress = MarkLock.rowProgress(scroll: scroll, layout: layout, pose: pose)
                let pull = ClosedRowPull.progress(scroll: scroll, layout: layout)
                let at = "\(layout.width) pt wide, \(scroll) down"
                XCTAssertGreaterThanOrEqual(progress, pull - accuracy, at)
                XCTAssertGreaterThanOrEqual(progress, last - accuracy, at)
                XCTAssertLessThan(progress - last, 0.02, at)
                if pose == nil { XCTAssertEqual(progress, pull, accuracy: accuracy, at) }
                last = progress
                let shown = (0 ... 1).flatMap { tile in
                    (0 ... 2).map { slot in
                        ClosedRowPull.poster(
                            tile: tile, slot: slot, progress: progress, layout: layout, contentWidth: contentWidth,
                            wings: pose?.wings(layout: layout)
                        ).opacity
                    }
                }
                if scroll >= end { XCTAssertEqual(shown.max() ?? 1, 0, accuracy: accuracy, at) }
                if scroll <= end - 30 { XCTAssertGreaterThan(shown.max() ?? 0, 0, "still coming in, \(at)") }
            }
        }
    }

    /// Caught under the held wings, a poster's strand lands no higher than just under them, goes with the row while the row
    /// is well below that, and lets go as the catch does.
    func testThePostersAreCaughtUnderTheHeldWings() {
        let line: CGFloat = 100
        XCTAssertEqual(MarkLock.caught(160, line: nil), 160)
        XCTAssertEqual(MarkLock.caught(160, line: line), 160, accuracy: accuracy, "well below it, with the row")
        XCTAssertEqual(MarkLock.caught(60, line: line), line, accuracy: accuracy, "the row gone up past it, kept on it")
        XCTAssertEqual(MarkLock.caught(60, line: line, weight: 0), 60, "let go")
        var last = MarkLock.caught(40, line: line)
        for y in stride(from: CGFloat(40.5), through: 200, by: 0.5) {
            let now = MarkLock.caught(y, line: line)
            XCTAssertGreaterThanOrEqual(now, line - accuracy)
            XCTAssertGreaterThanOrEqual(now, last - accuracy, "no jump back, \(y)")
            XCTAssertLessThanOrEqual(now - last, 0.5 + accuracy, "never faster than the row, \(y)")
            last = now
        }
    }

    /// "H" and "me" are just the word until the mark starts to settle. Then they go with it and are drawn into it: smaller
    /// and fainter with every point of scroll, never a jump, ending in its body, gone before the closed row reaches its
    /// wings (where the posters are caught).
    func testTheWordIsDrawnIntoTheMarkBeforeThePostersAre() {
        for layout in layouts {
            let start = layout.markRect.minY - MarkLock.topGap - MarkLock.settle
            let end = start + MarkLock.wordIntake
            let at = "\(layout.width) pt wide"
            for scroll in stride(from: CGFloat(0), through: start, by: 4) {
                let letters = MarkLock.letters(scroll: scroll, layout: layout)
                XCTAssertEqual(letters.h, MarkLock.Letter(), at)
                XCTAssertEqual(letters.me, MarkLock.Letter(), at)
            }
            var last = MarkLock.letters(scroll: start, layout: layout)
            for scroll in stride(from: start + 0.5, through: end + 100, by: 0.5) {
                let now = MarkLock.letters(scroll: scroll, layout: layout)
                for (before, after) in [(last.h, now.h), (last.me, now.me)] {
                    XCTAssertLessThanOrEqual(after.opacity, before.opacity + accuracy, "\(at), \(scroll) down")
                    XCTAssertLessThanOrEqual(after.scale, before.scale + accuracy, "\(at), \(scroll) down")
                    let moved = hypot(after.offset.width - before.offset.width, after.offset.height - before.offset.height)
                    XCTAssertLessThan(moved, 2, "\(at), \(scroll) down")
                }
                last = now
            }
            let gone = MarkLock.letters(scroll: end, layout: layout)
            XCTAssertEqual(gone.h.opacity, 0, accuracy: accuracy, at)
            XCTAssertEqual(gone.me.opacity, 0, accuracy: accuracy, at)
            // Their middles end in the held mark.
            guard let pose = MarkLock.pose(scroll: end, layout: layout) else { return XCTFail(at) }
            let box = pose.markRect(layout: layout)
            let middleY = layout.wordTop + HomePlastinate.Text.wordSize / 2
            let middles = [
                (layout.hLeft + HomeHeaderLayout.hBoxWidth / 2, gone.h),
                (layout.meLeft + HomeHeaderLayout.meInk.advance / 2, gone.me),
            ]
            for (x, letter) in middles {
                let middle = CGPoint(x: x + letter.offset.width, y: middleY + letter.offset.height)
                XCTAssertTrue(box.contains(middle), "\(at): \(middle) in \(box)")
            }
            // The closed row reaches the held wings later.
            let wingBelowTail = (layout.leftWing.y - layout.tail.y) * MarkLock.scale
            let rowReached = layout.rowTop - MarkLock.rowInGap - MarkLock.topGap - height(layout) * MarkLock.scale - wingBelowTail
            XCTAssertLessThan(end, rowReached, at)
        }
    }

    /// Held, a strand goes with what it holds: a poster's fades with the poster, so no stub is left hanging from the mark, and
    /// one to what an empty tile offers is gone by the time the row reaches it.
    func testItsStrandsGoWithWhatTheyHoldOnceItIsHeld() {
        let layout = layouts[1]
        XCTAssertEqual(MarkLock.strandOpacity(poster: 0.3, pulled: true, pose: nil, layout: layout), 1)
        XCTAssertEqual(MarkLock.strandOpacity(poster: 1, pulled: false, pose: nil, layout: layout), 1)
        let held = MarkLock.pose(scroll: heldFrom(layout), layout: layout)
        XCTAssertEqual(MarkLock.strandOpacity(poster: 0.3, pulled: true, pose: held, layout: layout), 0.3, accuracy: 0.0001)
        let wingBelowTail = (layout.leftWing.y - layout.tail.y) * MarkLock.scale
        let rowReached = layout.rowTop - MarkLock.rowInGap - MarkLock.topGap - height(layout) * MarkLock.scale - wingBelowTail
        let reached = MarkLock.pose(scroll: rowReached, layout: layout)
        XCTAssertEqual(MarkLock.strandOpacity(poster: 1, pulled: false, pose: reached, layout: layout), 0, accuracy: 0.0001)
    }
}

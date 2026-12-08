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
            XCTAssertLessThan(heldFrom(layout) + 40, bendReached(layout) - MarkLock.letGo, "held for a while")
            for scroll in stride(from: heldFrom(layout), through: bendReached(layout) - MarkLock.letGo, by: 3) {
                let pose = MarkLock.pose(scroll: scroll, layout: layout)
                let box = onScreen(scroll, layout).box
                let at = "\(layout.width) pt wide, \(scroll) down"
                XCTAssertEqual(box.minY, MarkLock.topGap, accuracy: accuracy, at)
                XCTAssertEqual(box.midX, layout.centerX, accuracy: accuracy, at)
                XCTAssertEqual(box.height, layout.markRect.height * MarkLock.scale, accuracy: accuracy, at)
                XCTAssertEqual(pose?.held ?? 0, 1, accuracy: accuracy, at)
                XCTAssertEqual(pose?.opacity ?? 0, 1, accuracy: accuracy, at)
            }
        }
    }

    /// It never jumps, never moves back down the screen (not even its top as it shrinks toward its tail) and never faster
    /// than the page, and its tail is never higher in the page than in the word: the spine that hangs from it would come
    /// away from it.
    func testItLandsAndLeavesSmoothlyAndNeverPullsAwayFromItsSpine() {
        let step: CGFloat = 0.25
        for layout in layouts {
            var last = onScreen(0, layout)
            var lastScale: CGFloat = 1
            for scroll in stride(from: step, through: 700, by: step) {
                let now = onScreen(scroll, layout)
                let scale = MarkLock.pose(scroll: scroll, layout: layout)?.scale ?? 1
                let at = "\(layout.width) pt wide, \(scroll) down"
                for (before, after) in [(last.box.minY, now.box.minY), (last.tail.y, now.tail.y)] {
                    XCTAssertLessThanOrEqual(after, before + accuracy, at)
                    XCTAssertGreaterThanOrEqual(after, before - step - accuracy, at)
                }
                XCTAssertLessThan(abs(now.tail.x - last.tail.x), step, at)
                XCTAssertLessThanOrEqual(scale, lastScale + accuracy, at)
                XCTAssertLessThan(lastScale - scale, 0.005, at)
                XCTAssertGreaterThanOrEqual(now.tail.y + scroll, layout.tail.y - accuracy, at)
                last = now
                lastScale = scale
            }
        }
    }

    func testTheSpinesBendCarriesItOffWithThePageAndItFadesOut() {
        for layout in layouts {
            let bend = HomeSectionSpec.bendStart(rowTop: layout.rowTop)
            for scroll in stride(from: CGFloat(0), through: 700, by: 1) {
                guard let pose = MarkLock.pose(scroll: scroll, layout: layout) else { continue }
                let at = "\(layout.width) pt wide, \(scroll) down"
                XCTAssertLessThanOrEqual(pose.tail.y, bend + accuracy, at)
                if scroll <= bendReached(layout) { XCTAssertEqual(pose.opacity, 1, accuracy: accuracy, at) }
                if scroll >= bendReached(layout) + MarkLock.letGo { XCTAssertEqual(pose.tail.y, bend, accuracy: accuracy, at) }
                if scroll >= bendReached(layout) + MarkLock.fade { XCTAssertEqual(pose.opacity, 0, accuracy: accuracy, at) }
            }
        }
    }

    /// Held, the posters are reeled in faster than the page's own pull, so the last is in before their row reaches its wings:
    /// never slower than that pull, never back out, and no jump.
    func testTheRowsPostersAreAllInBeforeTheirRowReachesTheHeldMark() {
        for layout in layouts {
            let contentWidth = layout.width - 2 * HomeDesign.Metric.pageMargin
            var last: CGFloat = 0
            var reached = false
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
                // The row's top, where the strands land, has come up to the held wings.
                guard let pose, layout.rowTop - pose.wings(layout: layout).left.y <= MarkLock.rowInGap else { continue }
                reached = true
                for tile in 0 ... 1 {
                    for slot in 0 ... 2 {
                        let poster = ClosedRowPull.poster(
                            tile: tile, slot: slot, progress: progress, layout: layout, contentWidth: contentWidth,
                            wings: pose.wings(layout: layout)
                        )
                        XCTAssertEqual(poster.opacity, 0, accuracy: accuracy, "\(tile), \(slot), \(at)")
                    }
                }
            }
            XCTAssertTrue(reached)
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

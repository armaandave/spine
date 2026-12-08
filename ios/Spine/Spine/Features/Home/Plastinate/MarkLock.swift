import CoreGraphics
import Foundation
import SketchedSpine

/// The mark held at the top of the screen as Home scrolls, the way a profile holds its picture, but only the mark, on
/// nothing. It rides up with the word until it nears the top of the screen, then settles there, smaller and in the page's
/// middle, while "H" and "me" scroll on under the status bar. Held, it takes in what hangs from it as the page comes
/// up to it: the closed row's posters, reeled into its wings faster so the last is in before their row reaches it, and its
/// own spine, whose bones slide up into its tail getting smaller (`HomeSpine.Intake`). When the spine's bend reaches it, the
/// bend carries it off with the page and it fades out, as the spine turns left for Up next and the feed.
///
/// All of it is one pure function of the scroll offset, so it follows the finger and runs back exactly. Places are the
/// page's (x across the screen, y down from the top of Home's content), as in `HomeHeaderLayout`.
nonisolated enum MarkLock {
    /// The held mark's size, as a share of its size in the word, and how far its top is under the status bar: its body is
    /// level with the bell.
    static let scale: CGFloat = 0.72
    static let topGap: CGFloat = 8
    /// Half the scroll over which its top (and then its tail) settles at the top, and half the scroll over which the bend
    /// takes it.
    static let settle: CGFloat = 28
    static let letGo: CGFloat = 20
    /// The scroll from the bend taking it to its being gone.
    static let fade: CGFloat = 44
    /// How far under the held wings the closed row's top (where the strands land) is when its last poster is in.
    static let rowInGap: CGFloat = 6
    /// How far under the tail's tip the spine's bones start to get smaller, at the word's size (`HomeSpine.Intake`).
    static let intakeZone: CGFloat = 40

    /// Where the mark is.
    struct Pose: Equatable {
        /// Where the tail's point (`HomeHeaderLayout.tail`) is, and the mark's size as a share of its size in the word.
        var tail: CGPoint
        var scale: CGFloat
        /// 0 riding up with the word, 1 settled at the top.
        var held: CGFloat
        /// 1 until the bend takes it, then down to 0.
        var opacity: CGFloat

        /// The mark's box: the word's, scaled about the tail's point.
        func markRect(layout: HomeHeaderLayout) -> CGRect {
            let rest = layout.markRect
            return CGRect(
                x: tail.x - (layout.tail.x - rest.minX) * scale,
                y: tail.y - (layout.tail.y - rest.minY) * scale,
                width: rest.width * scale,
                height: rest.height * scale
            )
        }

        /// A point of the mark in the word (a prong's tip) where this has it.
        func mapped(_ point: CGPoint, layout: HomeHeaderLayout) -> CGPoint {
            CGPoint(x: tail.x + (point.x - layout.tail.x) * scale, y: tail.y + (point.y - layout.tail.y) * scale)
        }

        func wings(layout: HomeHeaderLayout) -> (left: CGPoint, right: CGPoint) {
            (mapped(layout.leftWing, layout: layout), mapped(layout.rightWing, layout: layout))
        }
    }

    /// Where the mark is with the page scrolled `scroll` down, or nil while it is in the word.
    ///
    /// Its top and its tail each slow down onto the line it is held on instead of stopping dead, the top first, and between
    /// them it gets smaller: so its top never dips back down the screen as it shrinks, and its tail is never higher in the
    /// page than in the word (the spine that hangs from it would come away from it).
    static func pose(scroll: CGFloat, layout: HomeHeaderLayout) -> Pose? {
        let anchor = layout.tail
        let height = anchor.y - layout.markRect.minY
        // How far under where they are held its top and its tail still are, riding up with the page.
        let topBelow = layout.markRect.minY - (scroll + topGap)
        guard topBelow < settle else { return nil }
        let tailBelow = topBelow + height * (1 - scale)
        let top = scroll + topGap + smoothMax0(topBelow, settle)
        let y = scroll + topGap + height * scale + smoothMax0(tailBelow, settle)
        let size = (y - top) / height
        let held = (1 - size) / (1 - scale)
        // It goes no lower in the page than where the spine's bend starts: from there the bend carries it with the page.
        let bend = HomeSectionSpec.bendStart(rowTop: layout.rowTop)
        let room = bend - y
        return Pose(
            tail: CGPoint(x: anchor.x + (layout.centerX - anchor.x) * held, y: bend - smoothMax0(room, letGo)),
            scale: size,
            held: held,
            opacity: 1 - smoothstep(-room / fade)
        )
    }

    /// The closed row's pull (`ClosedRowPull.progress`) with the mark at `pose`: as the row comes up to the held wings its
    /// posters are reeled in faster, from the pull's own pace, so the last is in when the row's top is `rowInGap` under them.
    static func rowProgress(scroll: CGFloat, layout: HomeHeaderLayout, pose: Pose?) -> CGFloat {
        let base = ClosedRowPull.progress(scroll: scroll, layout: layout)
        guard let pose else { return base }
        let restGap = layout.rowTop - layout.leftWing.y
        let gap = layout.rowTop - pose.mapped(layout.leftWing, layout: layout).y
        let closing = min(max((restGap - gap) / (restGap - rowInGap), 0), 1)
        return base + (1 - base) * pow(closing, 1.5)
    }

    /// How much of a strand from the mark at `pose` is drawn: one to a poster fades with it as it is reeled into the held
    /// mark; one to what an empty tile offers (which is not reeled in) fades as the row comes up to the mark, before it
    /// would bend back up to it.
    static func strandOpacity(poster: Double, pulled: Bool, pose: Pose?, layout: HomeHeaderLayout) -> Double {
        guard let pose else { return 1 }
        if pulled { return 1 + (poster - 1) * Double(pose.held) }
        let restGap = layout.rowTop - layout.leftWing.y
        let gap = layout.rowTop - pose.mapped(layout.leftWing, layout: layout).y
        return Double(smoothstep((gap - rowInGap) / (restGap - rowInGap)))
    }

    /// Where the spine is taken in by a held mark `markScale` of its size in the word: at its tail's tip (an arc of the
    /// spine's line, which starts inside the tail), the bones getting smaller over a stretch as much smaller than the word's
    /// as the mark is.
    static func intake(markScale: CGFloat) -> HomeSpine.Intake {
        HomeSpine.Intake(
            tip: (HomeLineGeometry.insideMark + HomeSpineTop.tailLift) * markScale,
            zone: intakeZone * markScale
        )
    }

    // MARK: Pure parts

    static func smoothstep(_ t: CGFloat) -> CGFloat {
        let c = min(max(t, 0), 1)
        return c * c * (3 - 2 * c)
    }

    /// `max(x, 0)`, with its corner rounded off across `k` on each side, so what follows it eases in and out.
    static func smoothMax0(_ x: CGFloat, _ k: CGFloat) -> CGFloat {
        if x >= k { return x }
        if x <= -k { return 0 }
        return (x + k) * (x + k) / (4 * k)
    }
}

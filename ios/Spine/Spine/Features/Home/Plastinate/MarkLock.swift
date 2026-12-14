import CoreGraphics
import Foundation
import SketchedSpine

/// The mark held at the top of the screen as Home scrolls, the way a profile holds its picture, but only the mark, on
/// nothing. It rides up with the word until it nears the top of the screen, then settles there, smaller and in the page's
/// middle, while "H" and "me" scroll on under the status bar. Held, it takes in what hangs from it as the page comes
/// up to it: the closed row's posters, caught under its wings as their row reaches them and reeled in one after another,
/// the last just before the row's headings leave; and its own spine, whose strands are drawn up into its tail getting
/// smaller (`HomeSpine.Intake`). When the spine's bend reaches it, it rides the bend: its tail stays on the spine as the bend
/// carries it to the left edge, leaning with it and coming back upright as it straightens (`tilt`), and it gets smaller
/// as the spine gets narrower there. Over the straight stretch down the
/// left edge it is docked: held there, over the feed, for as far as the page goes, taking in the feed's spine. Docked, the
/// screen draws it (`HomeHeldMark`), since the page top it is drawn in scrolls away.
///
/// All of it is one pure function of the scroll offset, so it follows the finger and runs back exactly. Places are the
/// page's (x across the screen, y down from the top of Home's content), as in `HomeHeaderLayout`.
nonisolated enum MarkLock {
    /// The held mark's size, as a share of its size in the word, and how far its top is under the status bar: its body is
    /// level with the bell.
    static let scale: CGFloat = 0.72
    static let topGap: CGFloat = 8
    /// Its size over the feed, where the spine is narrower (5 pt to the page top's 7.4): its wings stay left of the posts.
    static let feedScale: CGFloat = 0.5
    /// Half the scroll over which its top (and then its tail) settles at the top.
    static let settle: CGFloat = 28
    /// How far under the held wings the closed row's top (where the strands land) is kept, once the row reaches them: the
    /// posters are caught there, and the scroll over which that catch eases in.
    static let rowInGap: CGFloat = 6
    static let catchSoftness: CGFloat = 18
    /// The last poster is in this far (of scroll) before the closed row's headings start to leave (`ClosedRowPull.heading`).
    static let reelLead: CGFloat = 4
    /// How far under the tail's tip the spine's bones start to get smaller, at the word's size (`HomeSpine.Intake`).
    static let intakeZone: CGFloat = 40
    /// Docked, how far past where its bones get smaller the held drawing of the spine runs before the page's own takes over.
    static let cutRoom: CGFloat = 10

    /// Where the mark is.
    struct Pose: Equatable {
        /// Where the tail's point (`HomeHeaderLayout.tail`) is, and the mark's size as a share of its size in the word.
        var tail: CGPoint
        var scale: CGFloat
        /// 0 riding up with the word, 1 settled at the top.
        var held: CGFloat
        /// 0 until the spine's bend reaches it, then how far it has ridden the bend to the left edge, to 1.
        var ride: CGFloat = 0
        /// How far it is turned about its tail's point (radians, clockwise) as it rides the bend (`MarkLock.tilt`).
        var tilt: CGFloat = 0

        /// It has ridden the whole bend and is held over the straight stretch down the left edge: the screen draws it.
        var docked: Bool { ride >= 1 }
        /// How much of it the header draws: all of it, until it is docked.
        var headerOpacity: CGFloat { docked ? 0 : 1 }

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
    /// page than in the word (the spine that hangs from it would come away from it). Once its tail meets the spine's bend
    /// it stays on the spine: it is where the bend crosses the line it is held on, smaller the further left.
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
        let edgeX = HomeSectionSpec.cordX
        let point = HomeSpine.bendPoint(
            y: y, centerX: layout.centerX, edgeX: edgeX, bendStart: HomeSectionSpec.bendStart(rowTop: layout.rowTop),
            bendEnd: HomeSectionSpec.bendEnd(rowTop: layout.rowTop)
        )
        let ride = min(max((layout.centerX - point.x) / (layout.centerX - edgeX), 0), 1)
        return Pose(
            // Settling, it slides from the word's tail to the page's middle, where the spine runs.
            tail: CGPoint(x: point.x + (anchor.x - layout.centerX) * (1 - held), y: y),
            scale: size + (feedScale - size) * ride,
            held: held,
            ride: ride,
            tilt: tilt(tailY: y, layout: layout)
        )
    }

    // MARK: The bend

    /// Riding the bend, it turns about its tail's point with the spine it hangs from, by this share of the spine's own
    /// turn, and follows it on a spring a little late (its stiffness and damping, per point of scroll): it leans into the
    /// bend, comes back upright as the spine straightens down the left edge, swings a hair past and settles, all within
    /// `tiltSettle` of scroll past the bend's end.
    static let tiltShare: CGFloat = 0.32
    static let tiltStiffness: CGFloat = 0.14
    static let tiltDamping: CGFloat = 0.45
    static let tiltSettle: CGFloat = 40
    /// The last stretch of `tiltSettle` over which what is left of the swing is let go of, so it ends exactly upright.
    static let tiltLetGo: CGFloat = 16

    /// How far it is turned (radians, clockwise: its tail toward the left edge) with its tail `y` down the page: none
    /// above the bend or once it has settled. The spring runs from the bend's start to `y` each time, so it is a pure
    /// function of the scroll and runs back exactly.
    static func tilt(tailY y: CGFloat, layout: HomeHeaderLayout) -> CGFloat {
        let start = HomeSectionSpec.bendStart(rowTop: layout.rowTop)
        let end = HomeSectionSpec.bendEnd(rowTop: layout.rowTop)
        let rest = end + tiltSettle
        guard y > start, y < rest else { return 0 }
        var angle: CGFloat = 0
        var speed: CGFloat = 0
        func follow(_ turn: CGFloat, over step: CGFloat) {
            let pull = tiltStiffness * tiltStiffness * (tiltShare * turn - angle) - 2 * tiltDamping * tiltStiffness * speed
            speed += pull * step
            angle += speed * step
        }
        let bend = HomeSpine.bendPoints(
            centerX: layout.centerX, edgeX: HomeSectionSpec.cordX, bendStart: start, bendEnd: end, count: 96
        )
        for (a, b) in zip(bend, bend.dropFirst()) where a.y < y {
            // The spine's turn from straight down here: toward the left edge as it goes down.
            follow(atan2(a.x - b.x, b.y - a.y), over: min(b.y, y) - a.y)
        }
        // Down the left edge the spine is straight.
        var at = end
        while at < y {
            follow(0, over: min(1, y - at))
            at += 1
        }
        return angle * smoothstep((rest - y) / tiltLetGo)
    }

    // MARK: The word

    /// Over this much scroll from where the mark starts to settle, "H" and "me" are drawn into it.
    static let wordIntake: CGFloat = 110
    /// Drawn in, each letter is this much smaller and this blurred (points, at its own size) at the end, and fully there
    /// until this share of the way.
    static let letterShrink: CGFloat = 0.75
    static let letterBlur: CGFloat = 6
    static let letterFadeFrom: CGFloat = 0.3

    /// One of the word's letters ("H" or "me") as the mark is held: moved, scaled about its own middle, blurred and faded.
    struct Letter: Equatable {
        var offset: CGSize = .zero
        var scale: CGFloat = 1
        var blur: CGFloat = 0
        var opacity: Double = 1
    }

    /// "H" and "me" with the page scrolled `scroll` down: they go with the mark as it settles at the top, smaller, as if
    /// still its word, and are drawn into it on the way, getting smaller, blurred and fainter the nearer they get, gone
    /// before the closed row's posters reach its wings. Before the mark starts to settle they are just the word.
    static func letters(scroll: CGFloat, layout: HomeHeaderLayout) -> (h: Letter, me: Letter) {
        guard let pose = pose(scroll: scroll, layout: layout) else { return (Letter(), Letter()) }
        let start = layout.markRect.minY - topGap - settle
        let t = min(max((scroll - start) / wordIntake, 0), 1)
        // In slowly, then faster: taken in.
        let pull = t * t
        let fade = smoothstep((t - letterFadeFrom) / (1 - letterFadeFrom))
        // The mark's body, where the letters go.
        let body = CGPoint(
            x: layout.markRect.midX,
            y: layout.baseline - (HomeHeaderLayout.logoBaseline - HomeHeaderLayout.logoBodyTop) * layout.unit / 2
        )
        let into = pose.mapped(body, layout: layout)
        func letter(_ middle: CGPoint) -> Letter {
            let settled = pose.mapped(middle, layout: layout)
            let at = CGPoint(x: settled.x + (into.x - settled.x) * pull, y: settled.y + (into.y - settled.y) * pull)
            return Letter(
                offset: CGSize(width: at.x - middle.x, height: at.y - middle.y),
                scale: pose.scale * (1 - letterShrink * pull),
                blur: letterBlur * pull,
                opacity: Double(1 - fade)
            )
        }
        let middleY = layout.wordTop + HomePlastinate.Text.wordSize / 2
        let h = CGPoint(x: layout.hLeft + HomeHeaderLayout.hBoxWidth / 2, y: middleY)
        let me = CGPoint(x: layout.meLeft + HomeHeaderLayout.meInk.advance / 2, y: middleY)
        return (letter(h), letter(me))
    }

    // MARK: The closed row

    /// The scroll at which the last poster is in: just before the closed row's headings start to leave.
    static func reelEnd(layout: HomeHeaderLayout) -> CGFloat {
        ClosedRowPull.headingStart(layout: layout) - reelLead
    }

    /// How far the closed row's top is under the held left wing (negative once the page has carried it above them).
    private static func rowGap(_ pose: Pose, layout: HomeHeaderLayout) -> CGFloat {
        layout.rowTop - pose.mapped(layout.leftWing, layout: layout).y
    }

    /// The closed row's pull (`ClosedRowPull.progress`) with the mark at `pose`: from the page's own slow pace as the row
    /// rides up, it is reeled in faster as the row comes up to the held wings, so the last poster is in at `reelEnd`.
    static func rowProgress(scroll: CGFloat, layout: HomeHeaderLayout, pose: Pose?) -> CGFloat {
        let base = ClosedRowPull.progress(scroll: scroll, layout: layout)
        guard let pose else { return base }
        let restGap = layout.rowTop - layout.leftWing.y
        let endGap = Self.pose(scroll: reelEnd(layout: layout), layout: layout).map { rowGap($0, layout: layout) } ?? rowInGap
        let closing = min(max((restGap - rowGap(pose, layout: layout)) / max(restGap - endGap, 1), 0), 1)
        return base + (1 - base) * pow(closing, 1.5)
    }

    /// The page's y the closed row's strands land no higher than, with the mark at `pose`: just under its wings, where the
    /// posters are caught as their row reaches them.
    static func catchLine(pose: Pose, layout: HomeHeaderLayout) -> CGFloat {
        pose.mapped(layout.leftWing, layout: layout).y + rowInGap
    }

    /// Where a strand landing at `y` (the closed row's top) lands with the posters caught at `line`: with the page until the
    /// row nears the line, then easing onto it and kept there. `weight` lets go of the catch (an opening tile).
    static func caught(_ y: CGFloat, line: CGFloat?, weight: CGFloat = 1) -> CGFloat {
        guard let line, weight > 0 else { return y }
        let kept = line + smoothMax0(y - line, catchSoftness)
        return y + (kept - y) * weight
    }

    /// How much of a strand from the mark at `pose` is drawn: one to a poster fades with it as it is reeled into the held
    /// mark; one to what an empty tile offers (which is not reeled in) fades as the row comes up to the mark, before it
    /// would bend back up to it.
    static func strandOpacity(poster: Double, pulled: Bool, pose: Pose?, layout: HomeHeaderLayout) -> Double {
        guard let pose else { return 1 }
        if pulled { return 1 + (poster - 1) * Double(pose.held) }
        let restGap = layout.rowTop - layout.leftWing.y
        return Double(smoothstep((rowGap(pose, layout: layout) - rowInGap) / (restGap - rowInGap)))
    }

    // MARK: The spine

    /// Where the spine is taken in by a held mark `markScale` of its size in the word: at its tail's tip (an arc of the
    /// spine's line, which starts inside the tail), the bones getting smaller over a stretch as much smaller than the word's
    /// as the mark is.
    static func intake(markScale: CGFloat) -> HomeSpine.Intake {
        HomeSpine.Intake(
            tip: (HomeLineGeometry.insideMark + HomeSpineTop.tailLift) * markScale,
            zone: intakeZone * markScale
        )
    }

    /// Docked, where on the screen (y down from its very top) the spine is gone, and the line under which the page and the
    /// feed's rows draw it as it is: above it the held mark's own drawing (`HomeHeldMark`) takes it in.
    static func dockedTip(layout: HomeHeaderLayout) -> CGFloat {
        let height = layout.tail.y - layout.markRect.minY
        return layout.topInset + topGap + height * scale + HomeSpineTop.tailLift * feedScale
    }

    static func dockedCut(layout: HomeHeaderLayout) -> CGFloat {
        dockedTip(layout: layout) + intakeZone * feedScale + cutRoom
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

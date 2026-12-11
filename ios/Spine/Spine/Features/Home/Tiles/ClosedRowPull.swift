import CoreGraphics
import Foundation
import SwiftUI

/// The closed row's pull: as the page scrolls, the six posters are reeled up into the word's prongs along their own
/// strands, one after another in a ripple from the cord outward, alternating sides. Everything about it is one pure
/// function of the scroll progress, so a poster's pose and its strand's trim are computed together and cannot drift apart.
///
/// - Progress `p` runs 0 to 1 over the scroll that takes the closed row's bottom (the small caps under its headings) to
///   the top of Home's content, just under the status bar, eased in: slow at first, faster as the row nears the top. The
///   posters keep the top of the screen filled until the row itself has gone: the inner ones are mostly into the prongs
///   as the word reaches the top of the screen, the outer ones are pulled off the top as the row follows, and the
///   headings go right behind them (`heading`).
/// - Each poster starts after its own delay (the inner one of the left group at 0, then the inner one of the right group
///   at 0.07, the left group's middle at 0.14, and so on out to the right group's outer one at 0.35) and takes 0.65 of
///   `p`, eased in and out: no springs, no overshoot.
/// - On its strand (the cubic from the prong to the top of the poster) its top center travels from the poster's end
///   (s = 1) to near the prong (s = 0.08) while it shrinks to 0.2 of its size about its top center and fades out over the
///   last quarter. The strand is the cubic from the prong to that point, so it shortens as the poster is pulled, and it
///   straightens as it tightens.
nonisolated enum ClosedRowPull {
    /// How much of `p` each poster's own pull takes, and how much later each next poster starts.
    static let window: CGFloat = 0.65
    static let step: CGFloat = 0.07
    /// Where on its strand a poster's top center is at the end (the start is 1, the poster's own place).
    static let endAlong: CGFloat = 0.08
    static let endScale: CGFloat = 0.2
    /// A poster is fully there until this share of its pull, and gone at the end of it.
    static let fadeFrom: CGFloat = 0.75
    /// `p` is the scroll's share of the span raised to this: the posters leave their places slowly while the row is low
    /// on the screen and are reeled in faster as it nears the top, so they never get far ahead of the page.
    static let easeIn: CGFloat = 1.5
    /// How far the page scrolls (points) for the pull to finish: until the closed row's bottom reaches the top of Home's
    /// content (the status bar's bottom), so the last poster goes just as the row leaves the screen.
    static func span(layout: HomeHeaderLayout) -> CGFloat {
        max(layout.rowTop + TileGeometry.closedHeight, 1)
    }

    static func progress(scroll: CGFloat, layout: HomeHeaderLayout) -> CGFloat {
        pow(min(max(scroll / span(layout: layout), 0), 1), easeIn)
    }

    /// When the poster at `slot` (its place from the middle outward: 0 to 2) of `tile` (0 left, 1 right) starts: the ripple
    /// goes from the cord outward and alternates sides, so the left group's inner poster is first and the right group's outer
    /// last.
    static func delay(tile: Int, slot: Int) -> CGFloat {
        (CGFloat(slot) * 2 + CGFloat(tile)) * step
    }

    /// The poster's own progress, 0 to 1, from the scroll's `p`.
    static func local(_ p: CGFloat, tile: Int, slot: Int) -> CGFloat {
        let x = min(max((p - delay(tile: tile, slot: slot)) / window, 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// One poster at progress `p`.
    struct Poster: Equatable {
        /// Its own progress, 0 to 1.
        var t: CGFloat
        /// How far along its strand its top center is, 1 at rest.
        var along: CGFloat
        /// Where its top center is, and how much of its size it is.
        var top: CGPoint
        var scale: CGFloat
        var opacity: Double
        /// The strand from the prong to its top center, and the whole strand it is cut from.
        var strand: HomeLine
        var full: HomeLine
        /// Where the poster's top center is at rest.
        var rest: CGPoint

        /// How far its top center has moved from its place at rest.
        var offset: CGSize { CGSize(width: top.x - rest.x, height: top.y - rest.y) }
    }

    /// Where the strand to the poster at `slot` of `tile` ends at rest: the top center of the poster, in the page's
    /// coordinates (the page's x, the content's y).
    static func landing(tile: Int, slot: Int, layout: HomeHeaderLayout, contentWidth: CGFloat) -> CGPoint {
        let fan = HomeDesign.Metric.fan(index: slot, side: TileGeometry.side(tile: tile), contentWidth: contentWidth)
        return CGPoint(x: HomeDesign.Metric.pageMargin + fan.x + fan.width / 2, y: layout.rowTop)
    }

    /// `wings` are where the prongs are if not at rest (an open tile's header has taken them up and made them smaller, and
    /// `inside` with them). `catchLine` is the page's y the strand lands no higher than, once a held mark has caught the row
    /// under its wings (`MarkLock.caught`), `catchWeight` of the way.
    static func poster(
        tile: Int, slot: Int, progress p: CGFloat, layout: HomeHeaderLayout, contentWidth: CGFloat,
        wings: (left: CGPoint, right: CGPoint)? = nil, inside: CGFloat = HomeLineGeometry.insideMark,
        catchLine: CGFloat? = nil, catchWeight: CGFloat = 1
    ) -> Poster {
        // Only the three posters of the closed row hang on strands. A tile that opens mounts all of its titles, and the
        // ones past the third have no strand and nothing to be pulled by: they are never moved.
        guard (0 ... 2).contains(slot) else {
            let rest = CGPoint(x: HomeDesign.Metric.pageMargin, y: layout.rowTop)
            let line = HomeLine(start: rest, control1: rest, control2: rest, end: rest, width: 0, opacity: 0)
            return Poster(t: 0, along: 1, top: rest, scale: 1, opacity: 1, strand: line, full: line, rest: rest)
        }
        let t = local(p, tile: tile, slot: slot)
        let rest = landing(tile: tile, slot: slot, layout: layout, contentWidth: contentWidth)
        // Caught under the held wings, the poster stays there while the page goes on up, and is reeled in from there.
        let held = CGPoint(x: rest.x, y: MarkLock.caught(rest.y, line: catchLine, weight: catchWeight))
        let left = tile == 0
        let full = HomeLineGeometry.wingLine(
            from: left ? (wings?.left ?? layout.leftWing) : (wings?.right ?? layout.rightWing),
            // The angles run from the group's outer edge in: the left group's inner poster is its last.
            angle: (left ? HomeLineGeometry.leftAngles : HomeLineGeometry.rightAngles)[left ? 2 - slot : slot],
            to: held,
            index: slot,
            taut: t,
            inside: inside
        )
        let along = 1 - (1 - endAlong) * t
        let strand = trimmed(full, to: along)
        let fade = t <= fadeFrom ? 1 : max(0, 1 - (t - fadeFrom) / (1 - fadeFrom))
        return Poster(
            t: t, along: along, top: strand.end, scale: 1 - (1 - endScale) * t, opacity: Double(fade),
            strand: strand, full: full, rest: rest
        )
    }

    // MARK: The headings

    /// How far a heading's top is below the top of Home's content (the status bar's bottom) when it starts to leave, as the
    /// last posters reach the status bar, and how far the page scrolls until it is gone.
    static let headingLeavesAt: CGFloat = 112
    static let headingTravel: CGFloat = 72
    /// How far ahead of the page a heading has run by then: enough to take it to the status bar, never behind the clock.
    static let headingLift: CGFloat = 48
    /// A heading is fully there until this share of its way out, and gone at the end of it.
    static let headingFadeFrom: CGFloat = 0.3

    /// The scroll at which the headings start to leave.
    static func headingStart(layout: HomeHeaderLayout) -> CGFloat {
        layout.rowTop + TileGeometry.titleClosedTop - headingLeavesAt
    }

    /// The closed row's headings (with their counts) at `scroll`: they follow the last posters off the top, slowly at first
    /// and then faster than the page, fading as they go, so nothing is left to slide behind the clock.
    static func heading(scroll: CGFloat, layout: HomeHeaderLayout) -> (lift: CGFloat, opacity: Double) {
        let t = min(max((scroll - headingStart(layout: layout)) / headingTravel, 0), 1)
        let fade = min(max((t - headingFadeFrom) / (1 - headingFadeFrom), 0), 1)
        return (headingLift * t * t, Double(1 - fade * fade * (3 - 2 * fade)))
    }

    /// The part of `line`'s cubic from its start to the point `s` of the way along it (de Casteljau).
    static func trimmed(_ line: HomeLine, to s: CGFloat) -> HomeLine {
        func lerp(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * s, y: a.y + (b.y - a.y) * s)
        }
        let p01 = lerp(line.start, line.control1)
        let p12 = lerp(line.control1, line.control2)
        let p23 = lerp(line.control2, line.end)
        let p012 = lerp(p01, p12)
        let p123 = lerp(p12, p23)
        let p0123 = lerp(p012, p123)
        var cut = line
        cut.control1 = p01
        cut.control2 = p012
        cut.end = p0123
        return cut
    }
}

/// Sends a closed tile's heading off the top right behind its posters as the page scrolls (`ClosedRowPull.heading`): only
/// an offset and an opacity. Under Reduce Motion the posters stay in their row, and the heading scrolls away with them.
struct HeadingPull: ViewModifier {
    let glow: HomeGlowModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let layout = HomeHeaderLayout(width: glow.screenWidth, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        let pull = ClosedRowPull.heading(scroll: reduceMotion ? 0 : glow.scrollOffset, layout: layout)
        content
            .offset(y: -pull.lift)
            .opacity(pull.opacity)
    }
}

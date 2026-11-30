import CoreGraphics
import Foundation

/// The closed row's pull: as the page scrolls, the six posters are reeled up into the word's prongs along their own
/// strands, one after another in a ripple from the cord outward, alternating sides. Everything about it is one pure
/// function of the scroll progress, so a poster's pose and its strand's trim are computed together and cannot drift apart.
///
/// - Progress `p` runs 0 to 1 over the scroll that takes the closed row's bottom (the small caps under its headings) to
///   the top of Home's content, just under the status bar. The posters keep the top of the screen filled until the row
///   itself has gone: the first goes into its prong as the word reaches the top of the screen, the last as the row
///   leaves, and by then Up next is near the top, so the pull never leaves an empty band there.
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
    /// How far the page scrolls (points) for the pull to finish: until the closed row's bottom reaches the top of Home's
    /// content (the status bar's bottom), so the last poster goes just as the row leaves the screen.
    static func span(layout: HomeHeaderLayout) -> CGFloat {
        max(layout.rowTop + TileGeometry.closedHeight, 1)
    }

    static func progress(scroll: CGFloat, layout: HomeHeaderLayout) -> CGFloat {
        min(max(scroll / span(layout: layout), 0), 1)
    }

    /// When the poster at `slot` (0 to 2, left to right) of `tile` (0 left, 1 right) starts: the ripple goes from the
    /// cord outward and alternates sides, so the left group's inner poster is first and the right group's outer last.
    static func delay(tile: Int, slot: Int) -> CGFloat {
        let fromCord = tile == 0 ? 2 - slot : slot
        return (CGFloat(fromCord) * 2 + CGFloat(tile)) * step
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

    static func poster(
        tile: Int, slot: Int, progress p: CGFloat, layout: HomeHeaderLayout, contentWidth: CGFloat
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
        let left = tile == 0
        let full = HomeLineGeometry.wingLine(
            from: left ? layout.leftWing : layout.rightWing,
            angle: (left ? HomeLineGeometry.leftAngles : HomeLineGeometry.rightAngles)[slot],
            to: rest,
            index: slot,
            taut: t
        )
        let along = 1 - (1 - endAlong) * t
        let strand = trimmed(full, to: along)
        return Poster(
            t: t, along: along, top: strand.end, scale: 1 - (1 - endScale) * t, opacity: Double(fade(t)),
            strand: strand, full: full, rest: rest
        )
    }

    /// How much of a poster is left at its own progress `t`: all of it until `fadeFrom`, nothing at the end.
    static func fade(_ t: CGFloat) -> CGFloat {
        t <= fadeFrom ? 1 : max(0, 1 - (t - fadeFrom) / (1 - fadeFrom))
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

    /// The slot of a group's last poster to go: its outer one (the left group's left, the right group's right).
    static func lastSlot(tile: Int) -> Int {
        tile == 0 ? 0 : 2
    }

    /// How much of a tile's heading and count is left: they go with the group's last poster, fading as it fades, so the
    /// heading stays under its posters until they are all but gone.
    static func headingOpacity(progress p: CGFloat, tile: Int) -> Double {
        Double(fade(local(p, tile: tile, slot: lastSlot(tile: tile))))
    }
}

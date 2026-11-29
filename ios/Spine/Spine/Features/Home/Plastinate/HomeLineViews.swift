import SwiftUI

/// The mark's color, shared with the strands that leave it: the header writes the color the mark is drawn in, the lines
/// read it.
@MainActor
@Observable
final class HomeHeaderTintModel {
    var color: Color = .white
}

/// The lines that grow out of the mark's three prongs, over the whole of Home's top: three from the left wing to the
/// first three In progress posters, three from the right wing to the first three Trending ones, and the tail's cord,
/// which settles into the page's middle, runs down between the two groups, bends once to the left edge and carries on
/// down it to the end of the top (the feed's rows carry it on from there, `FeedRowLines`).
///
/// They are drawn behind the word and the mark (this is the page top's background), each starting a few points inside
/// its prong so it comes out from under the mark, in the mark's own color and easing to ivory over its first stretch.
/// As the row scrolls toward the top the strands pull: their ends stay tied to the posters' top centers while the posters
/// are reeled in (`TileGeometry.pullPose`, the same function the posters move by), and the strands straighten as they go
/// taut.
///
/// It is drawn into one `Canvas` that is only a background of the page top, so it never takes part in layout: it reads the
/// posters' places from the same numbers the row lays them out with, and the page's width, so the lines land on the
/// posters at every width. It fades out while a tile is open and back as it closes.
struct HomeTopLines: View {
    let model: HomeTilesModel
    let state: HomeTilesState
    let glow: HomeGlowModel
    let tint: HomeHeaderTintModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LaunchHandoff.self) private var launch: LaunchHandoff?

    var body: some View {
        let width = glow.screenWidth
        let layout = HomeHeaderLayout(width: width, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        let contentWidth = width - 2 * HomeDesign.Metric.pageMargin
        let open = state.open != nil
        // The strands come in after the launch logo has landed as the mark, not before it (they hang from it).
        let hidden = launch?.hidesHeaderLogo ?? false
        let progress: CGFloat = open || reduceMotion ? 0 : ClosedRowPull.progress(scroll: glow.scrollOffset, layout: layout)
        let wings = Self.wingStrands(layout: layout, model: model, contentWidth: contentWidth, progress: progress)
        let rowBottom = layout.rowTop + TileGeometry.closedHeight
        let bendStart = HomeSectionSpec.bendStart(rowBottom: rowBottom)
        let bendEnd = HomeSectionSpec.bendEnd(rowBottom: rowBottom)
        let markColor = tint.color
        Canvas { context, size in
            for strand in wings {
                HomeStrand.stroke(
                    strand.line, fadeTo: strand.fadeTo, tint: markColor, in: &context
                )
            }
            for lane in HomeLineGeometry.lanes.indices {
                let look = HomeLineStyle.look(lane)
                let path = HomeLineGeometry.cordPath(
                    lane: lane, tail: layout.tail, centerX: layout.centerX,
                    bendStart: bendStart, bendEnd: bendEnd, endY: size.height
                )
                let start = CGPoint(x: layout.tail.x, y: layout.tail.y - HomeLineGeometry.insideMark)
                HomeStrand.stroke(
                    path, from: start, to: CGPoint(x: start.x, y: start.y + HomeStrand.cordFadeLength),
                    tint: markColor, width: look.width, opacity: look.opacity, in: &context
                )
            }
        }
        .opacity(open || hidden ? 0 : 1)
        .animation(HomeDesign.Motion.glowCrossfade(reduceMotion: reduceMotion), value: open)
        .animation(hidden ? nil : .easeOut(duration: 0.6), value: hidden)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// A wing's strand as drawn: the part of its cubic from the prong to the poster's current top center, and the point its
    /// tint-to-ivory gradient runs to (a share of the whole strand, so the color stays put as the strand shortens).
    struct WingStrand: Equatable {
        var line: HomeLine
        var fadeTo: CGPoint
    }

    /// The wing strands for the posters as they are at `progress` of the pull (fewer for a tile with fewer titles; one to
    /// the glyph of a tile that offers something, which is not pulled).
    static func wingStrands(layout: HomeHeaderLayout, model: HomeTilesModel, contentWidth: CGFloat, progress: CGFloat)
        -> [WingStrand] {
        var strands: [WingStrand] = []
        for tile in HomeTileID.allCases {
            let count: Int
            let pulled: Bool
            switch model.shownFace(for: tile) {
            case .items:
                count = min(model.posters(for: tile).count, 3)
                pulled = true
            case .offer:
                count = 1
                pulled = false
            case .loading, .message:
                count = 0
                pulled = false
            }
            for slot in 0 ..< count {
                let pull = ClosedRowPull.poster(
                    tile: tile.index, slot: slot, progress: pulled ? progress : 0, layout: layout, contentWidth: contentWidth
                )
                // A strand that has been pulled all the way in (its poster gone) is no longer drawn past the prong.
                let rest = pull.full.end
                let start = pull.full.start
                let fadeTo = CGPoint(
                    x: start.x + (rest.x - start.x) * HomeStrand.wingFadeShare,
                    y: start.y + (rest.y - start.y) * HomeStrand.wingFadeShare
                )
                strands.append(WingStrand(line: pull.strand, fadeTo: fadeTo))
            }
        }
        return strands
    }
}

/// How a strand that leaves the mark is stroked: a gradient along its own direction that starts as the mark's color and
/// eases to ivory, then ivory the rest of the way.
enum HomeStrand {
    /// A wing's strand has turned ivory this share of the way along it.
    static let wingFadeShare: CGFloat = 0.38
    /// The cord has turned ivory this far (in points) below the tail.
    static let cordFadeLength: CGFloat = 70

    /// The gradient's stops from `tint` (nearly opaque, as the mark is) to ivory at `opacity`, eased.
    static func gradient(tint: Color, opacity: Double) -> Gradient {
        let steps = 6
        let from = rgb(tint)
        let to = rgb(HomePlastinate.Ink.ivory)
        let startOpacity = max(opacity, 0.9)
        let stops = (0 ... steps).map { step -> Gradient.Stop in
            let t = Double(step) / Double(steps)
            let eased = t * t * (3 - 2 * t)
            let color = Color(
                red: from.0 + (to.0 - from.0) * eased,
                green: from.1 + (to.1 - from.1) * eased,
                blue: from.2 + (to.2 - from.2) * eased,
                opacity: startOpacity + (opacity - startOpacity) * eased
            )
            return Gradient.Stop(color: color, location: t)
        }
        return Gradient(stops: stops)
    }

    private static func rgb(_ color: Color) -> (Double, Double, Double) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Double(r), Double(g), Double(b))
    }

    static func stroke(_ line: HomeLine, fadeTo: CGPoint, tint: Color, in context: inout GraphicsContext) {
        stroke(line.path, from: line.start, to: fadeTo, tint: tint, width: line.width, opacity: line.opacity, in: &context)
    }

    static func stroke(
        _ path: Path, from: CGPoint, to: CGPoint, tint: Color, width: CGFloat, opacity: Double,
        in context: inout GraphicsContext
    ) {
        context.stroke(
            path,
            with: .linearGradient(gradient(tint: tint, opacity: opacity), startPoint: from, endPoint: to),
            lineWidth: width
        )
    }
}

/// The cord's four lanes down the left edge through one feed row, and that row's post's branch to its poster: a tiny
/// `Canvas` per row. The rows carry their own spacing, so the lanes of one row meet the next one's with no gap, and
/// the cord runs on to the last row's end, where the lines simply stop.
struct FeedRowLines: View {
    let branch: [HomeLine]

    init(branch: [HomeLine] = []) {
        self.branch = branch
    }

    var body: some View {
        let branch = branch
        Canvas { context, size in
            for lane in HomeLineGeometry.lanes.indices {
                let look = HomeLineStyle.look(lane)
                let x = HomeLineGeometry.laneX(lane)
                var path = Path()
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: .color(HomePlastinate.Ink.ivory.opacity(look.opacity)), lineWidth: look.width)
            }
            for line in branch {
                context.stroke(line.path, with: .color(HomePlastinate.Ink.ivory.opacity(line.opacity)), lineWidth: line.width)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

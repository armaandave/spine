import SketchedSpine
import SwiftUI

/// The mark's color, shared with the strands that leave it: the header writes the color the mark is drawn in, the lines
/// read it.
@MainActor
@Observable
final class HomeHeaderTintModel {
    var color: Color = .white
}

/// The lines over the whole of Home's top: three from the mark's left wing to the first three In progress posters, three
/// from its right wing to the first three Trending ones, and the spine, which starts just under In progress's heading and
/// runs straight down the left edge to the end of the top (the feed's rows carry it on from there, `FeedRowLines`).
/// Nothing leaves the mark's tail.
///
/// They are drawn behind the word and the mark (this is the page top's background). Each strand starts a few points inside
/// its prong so it comes out from under the mark, in the mark's own color and easing to ivory over its first stretch.
/// As the row scrolls toward the top the strands pull: their ends stay tied to the posters' top centers while the posters
/// are reeled in (`TileGeometry.pullPose`, the same function the posters move by), and the strands straighten as they go
/// taut.
///
/// While a tile opens they stay attached (`OpenPose`): the header's prongs rise and shrink with the word, the open tile's
/// posters (up to ten) each hang on a strand that leaves the mark along its prongs by how far the poster is from the
/// center and the other tile's strands shorten into its wing, while the spine moves down with the page. The carousel's
/// position is read here, as it scrolls, so a swipe re-ties the strands with no snapping.
///
/// It is drawn into one `Canvas` that is only a background of the page top, so it never takes part in layout: it reads the
/// posters' places from the same numbers the row lays them out with, and the page's width, so the lines land on the
/// posters at every width.
struct HomeTopLines: View {
    let model: HomeTilesModel
    let state: HomeTilesState
    let glow: HomeGlowModel
    let tint: HomeHeaderTintModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LaunchHandoff.self) private var launch: LaunchHandoff?

    var body: some View {
        let open = state.open != nil
        // The strands come in after the launch logo has landed as the mark, not before it (they hang from it).
        let hidden = launch?.hidesHeaderLogo ?? false
        OpenLines(
            p: open ? 1 : 0, model: model, state: state, glow: glow, markColor: tint.color, reduceMotion: reduceMotion
        )
        .animation(TileMotion.openProgress(swiped: state.swipeOpenedTile != nil, reduceMotion: reduceMotion), value: open)
        .opacity(hidden ? 0 : 1)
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

/// The strands and the spine at open progress `p`, drawn into one Canvas. `p` is its animated data, so the lines are
/// worked out again on every frame of an open or a close, from the same numbers the header and the posters use.
private struct OpenLines: View, Animatable {
    var p: CGFloat
    let model: HomeTilesModel
    let state: HomeTilesState
    let glow: HomeGlowModel
    let markColor: Color
    let reduceMotion: Bool

    var animatableData: CGFloat {
        get { p }
        set { p = newValue }
    }

    /// A strand as the Canvas draws it: its cubic, the point where its color has gone to ivory (a share of the whole
    /// strand, so the color stays put as a pulled strand shortens), and how much of the mark's color its far end keeps
    /// (the centered poster's strand takes on half the color).
    private struct Drawn {
        var line: HomeLine
        var fadeTo: CGPoint
        var restTint: CGFloat = 0
    }

    private func fadePoint(from start: CGPoint, to end: CGPoint) -> CGPoint {
        CGPoint(
            x: start.x + (end.x - start.x) * HomeStrand.wingFadeShare,
            y: start.y + (end.y - start.y) * HomeStrand.wingFadeShare
        )
    }

    var body: some View {
        let width = glow.screenWidth
        let layout = HomeHeaderLayout(width: width, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        let contentWidth = width - 2 * HomeDesign.Metric.pageMargin
        let header = OpenPose.header(p: p, layout: layout)
        let leftWing = OpenPose.mapped(layout.leftWing, header: header, layout: layout)
        let rightWing = OpenPose.mapped(layout.rightWing, header: header, layout: layout)
        let inside = HomeLineGeometry.insideMark * header.scale
        // The closed row's scroll pull, let go of as the tile opens (the posters' own pull does the same, `PosterPull`).
        let scrollProgress: CGFloat = reduceMotion ? 0 : ClosedRowPull.progress(scroll: glow.scrollOffset, layout: layout)
        let pull = scrollProgress * (1 - p)
        // The tile that is open, or that is still closing: its posters and the place of the carousel.
        let active = state.open ?? state.mounted
        let position = CGFloat(state.scrollPosition ?? Double(state.focusIndex ?? 0))
        // A swipe that opened the tile carries its closed row with the finger (`PosterOpenPose`), and the strands' ends. Only
        // once it is open: until then the row hasn't moved, and the scroll position may be the last open's.
        let follow: CGFloat = if let open = state.open, state.swipeOpenedTile == open {
            (CGFloat(state.restIndex(open)) - position) * TileGeometry.step
        } else {
            0
        }
        let drawn = strands(
            layout: layout, contentWidth: contentWidth, pull: pull, header: header, wings: (leftWing, rightWing),
            inside: inside, active: active, position: position, follow: follow
        )
        // Where the spine starts: just under In progress's heading, moved down with the page as a tile opens.
        let cordTop = OpenPose.cordTop(p: p, tile: active, layout: layout)
        let markColor = markColor
        Canvas { context, size in
            for strand in drawn {
                HomeStrand.stroke(
                    strand.line, fadeTo: strand.fadeTo, tint: markColor, restTint: strand.restTint, in: &context
                )
            }
            // The spine, straight down the left edge to the page top's bottom edge, where the feed's rows (`FeedRowLines`)
            // take it on.
            let spine = HomeSpineTop.layers(length: size.height - cordTop)
            HomeStrand.strokeSpine(spine, top: cordTop, bottom: size.height, in: &context)
        }
    }

    // MARK: Strands

    private func strands(
        layout: HomeHeaderLayout, contentWidth: CGFloat, pull: CGFloat, header: OpenPose.Header,
        wings: (left: CGPoint, right: CGPoint), inside: CGFloat, active: HomeTileID?, position: CGFloat, follow: CGFloat
    ) -> [Drawn] {
        var out: [Drawn] = []
        for tile in HomeTileID.allCases {
            let posters = model.posters(for: tile)
            let isActive = tile == active
            let count: Int
            let pulled: Bool
            switch model.shownFace(for: tile) {
            case .items:
                count = isActive ? posters.count : min(posters.count, 3)
                pulled = true
            case .offer:
                count = 1
                pulled = false
            case .loading, .message:
                count = 0
                pulled = false
            }
            let wing = tile == .inProgress ? wings.left : wings.right
            // The farthest first, so the centered strand is drawn last, on top.
            let order = Array(0 ..< count).sorted { abs(CGFloat($0) - position) > abs(CGFloat($1) - position) }
            let rest = state.restIndex(tile)
            for slot in order {
                // The place of the closed row this title is in (the open tile's titles beyond the row share the outermost).
                let role = isActive ? TileGeometry.fanRole(index: slot, rest: rest, count: posters.count) : nil
                let closedSlot = min(role?.slot ?? slot, 2)
                let inRow = role.map { $0 != .hidden } ?? true
                let ride = ClosedRowPull.poster(
                    tile: tile.index, slot: closedSlot, progress: pulled ? pull : 0, layout: layout,
                    contentWidth: contentWidth, wings: wings, inside: inside
                )
                let closed = ride.strand
                let closedOpacity = inRow ? closed.opacity : 0
                if isActive, posters.indices.contains(slot) {
                    let carried = closed.movingEnd(by: follow)
                    let full = ride.full.movingEnd(by: follow)
                    let d = CGFloat(slot) - position
                    let along = OpenPose.posterProgress(p, delay: OpenPose.delay(distance: d))
                    // A square cover sits in the middle of its 120 x 180 frame: the strand ties to the cover's top.
                    let artHeight = TilePosterArt.size(for: posters[slot].media).height
                    let clamped = min(max(d, -OpenPose.reach), OpenPose.reach)
                    var end = OpenPose.openTop(d: d, layout: layout)
                    end.y += (OpenPose.posterFrame.height - artHeight) / 2 * OpenPose.scale(d: clamped)
                    let line = OpenPose.carouselStrand(
                        d: d, along: along, closed: carried, closedOpacity: closedOpacity, end: end,
                        header: header, inside: inside
                    )
                    let fadeTo = OpenPose.mix(
                        fadePoint(from: full.start, to: full.end), fadePoint(from: line.start, to: line.end), along
                    )
                    out.append(Drawn(line: line, fadeTo: fadeTo, restTint: 0.5 * max(0, 1 - abs(clamped)) * along))
                } else if slot <= 2 {
                    let along = OpenPose.posterProgress(p, delay: OpenPose.reelDelay)
                    var line = closed
                    if p > 0 { line = OpenPose.reeledStrand(along: along, closed: closed, wing: wing) }
                    out.append(Drawn(line: line, fadeTo: fadePoint(from: ride.full.start, to: ride.full.end)))
                }
            }
        }
        return out
    }
}

/// How a strand that leaves the mark is stroked: a gradient along its own direction that starts as the mark's color and
/// eases to ivory, then ivory the rest of the way.
enum HomeStrand {
    /// A wing's strand has turned ivory this share of the way along it.
    static let wingFadeShare: CGFloat = 0.38

    /// The gradient's stops from `tint` (nearly opaque, as the mark is) to ivory at `opacity`, eased. `restTint` is how much
    /// of the tint the far end keeps (0 to 1): the centered poster's strand ends halfway between ivory and the mark's color.
    static func gradient(tint: Color, opacity: Double, restTint: CGFloat = 0, alphaScale: Double = 1) -> Gradient {
        let steps = 6
        let from = rgb(tint)
        let ivory = rgb(HomePlastinate.Ink.ivory)
        let keep = Double(restTint)
        let to = (
            ivory.0 + (from.0 - ivory.0) * keep, ivory.1 + (from.1 - ivory.1) * keep, ivory.2 + (from.2 - ivory.2) * keep
        )
        let startOpacity = max(opacity, 0.9)
        let stops = (0 ... steps).map { step -> Gradient.Stop in
            let t = Double(step) / Double(steps)
            let eased = t * t * (3 - 2 * t)
            let color = Color(
                red: from.0 + (to.0 - from.0) * eased,
                green: from.1 + (to.1 - from.1) * eased,
                blue: from.2 + (to.2 - from.2) * eased,
                opacity: (startOpacity + (opacity - startOpacity) * eased) * alphaScale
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

    /// The page top's spine, its drawing starting at `top` (where the spine starts) and cut at `bottom` (the page top's
    /// bottom edge, where the feed's rows take it on): ivory, as it is down the feed.
    static func strokeSpine(
        _ layers: [HomeSpineTop.Layer], top: CGFloat, bottom: CGFloat, in context: inout GraphicsContext
    ) {
        var spine = context
        spine.clip(to: Path(CGRect(x: -10000, y: -10000, width: 20000, height: bottom + 10000)))
        spine.translateBy(x: 0, y: top)
        for layer in layers {
            spine.stroke(
                layer.path, with: .color(HomePlastinate.Ink.ivory.opacity(layer.opacity)),
                style: StrokeStyle(lineWidth: layer.width, lineCap: .round, lineJoin: .round)
            )
        }
    }

    static func stroke(
        _ line: HomeLine, fadeTo: CGPoint, tint: Color, restTint: CGFloat = 0, in context: inout GraphicsContext
    ) {
        guard line.opacity > 0.002 else { return }
        stroke(
            line.path, from: line.start, to: fadeTo, tint: tint, width: line.width, opacity: line.opacity,
            restTint: restTint, in: &context
        )
    }

    static func stroke(
        _ path: Path, from: CGPoint, to: CGPoint, tint: Color, width: CGFloat, opacity: Double, restTint: CGFloat = 0,
        in context: inout GraphicsContext
    ) {
        context.stroke(
            path,
            with: .linearGradient(
                gradient(tint: tint, opacity: opacity, restTint: restTint), startPoint: from, endPoint: to
            ),
            lineWidth: width
        )
    }
}

/// The spine down the left edge through one feed row, and that row's post's branch to its poster: a tiny `Canvas` per row.
/// `top` is where the row starts under the page top's bottom edge and `height` is the row's: the bones and fibres are
/// worked out from that place (`HomeSpine.row`), so they carry on from the page top and from row to row with no seam. The
/// rows carry their own spacing, and the spine runs on to the last row (`ends`), where it ends on a whole bone.
struct FeedRowLines: View {
    let top: CGFloat
    let height: CGFloat
    let ends: Bool
    let branch: [HomeLine]

    init(top: CGFloat = 0, height: CGFloat, ends: Bool = false, branch: [HomeLine] = []) {
        self.top = top
        self.height = height
        self.ends = ends
        self.branch = branch
    }

    var body: some View {
        let branch = branch
        let spine = HomeSpine.row(top: top, height: height, x: HomeSectionSpec.cordX, ends: ends).layers.map {
            HomeSpineTop.Layer(path: Path($0.path), width: $0.width, opacity: Double($0.opacity))
        }
        Canvas { context, size in
            // Each row draws only its own stretch: the bones it shares with the rows around it are drawn whole by each, and
            // cut at the seam.
            var drawing = context
            drawing.clip(to: Path(CGRect(origin: .zero, size: size)))
            for layer in spine {
                drawing.stroke(
                    layer.path, with: .color(HomePlastinate.Ink.ivory.opacity(layer.opacity)),
                    style: StrokeStyle(lineWidth: layer.width, lineCap: .round, lineJoin: .round)
                )
            }
            for line in branch {
                context.stroke(line.path, with: .color(HomePlastinate.Ink.ivory.opacity(line.opacity)), lineWidth: line.width)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The page top's spine as paths, from where it starts (y 0), kept for as long as it is as long: the page top is drawn
/// again on every frame of a scroll's pull and of a tile opening, and the spine only moves with the page through them.
nonisolated enum HomeSpineTop {
    /// One of the spine's layers: its strokes as one path, their width and opacity.
    struct Layer {
        var path: Path
        var width: CGFloat
        var opacity: Double
    }

    /// The spine `length` long, down to the page top's bottom edge.
    static func layers(length: CGFloat) -> [Layer] {
        if let kept = memo.layers(for: length) { return kept }
        let drawing = HomeSpine.top(length: length, x: HomeSectionSpec.cordX)
        let layers = drawing.layers.map { Layer(path: Path($0.path), width: $0.width, opacity: Double($0.opacity)) }
        memo.keep(layers, for: length)
        return layers
    }

    private static let memo = Memo()

    /// The last spine drawn, behind a lock (a canvas may draw off the main thread).
    private final class Memo: @unchecked Sendable {
        private let lock = NSLock()
        private var key: CGFloat?
        private var layers: [Layer] = []

        func layers(for key: CGFloat) -> [Layer]? {
            lock.lock()
            defer { lock.unlock() }
            return self.key == key ? layers : nil
        }

        func keep(_ layers: [Layer], for key: CGFloat) {
            lock.lock()
            defer { lock.unlock() }
            self.key = key
            self.layers = layers
        }
    }
}

private extension HomeLine {
    /// The line with its end, and the end's handle, moved sideways by `dx`: the strand of a poster that has been carried
    /// along.
    func movingEnd(by dx: CGFloat) -> HomeLine {
        guard dx != 0 else { return self }
        var line = self
        line.end.x += dx
        line.control2.x += dx
        return line
    }
}

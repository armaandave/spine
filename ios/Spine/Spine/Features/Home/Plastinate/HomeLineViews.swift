import SketchedSpine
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
/// While a tile opens they stay attached (`OpenPose`): the header's prongs rise and shrink with the word, the open tile's
/// posters (up to ten) each hang on a strand that leaves the mark along its prongs by how far the poster is from the
/// center and the other tile's strands shorten into its wing. Only the cord lets go: down to the end of its bend it slides off
/// the left of the screen, and comes back as the tile closes; its straight down the left edge stays, and runs off the screen
/// there too. The carousel's position is read here, as it scrolls, so a swipe re-ties the strands with no snapping.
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

/// The strands and the cord at open progress `p`, drawn into one Canvas. `p` is its animated data, so the lines are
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
        let scroll: CGFloat = reduceMotion ? 0 : glow.scrollOffset
        // The mark held at the top of the screen as the page scrolls (`MarkLock`), let go of as a tile opens.
        let lock = MarkLock.pose(scroll: scroll, layout: layout)
        let header = OpenPose.header(p: p, layout: layout, lock: lock)
        let leftWing = OpenPose.mapped(layout.leftWing, header: header, layout: layout)
        let rightWing = OpenPose.mapped(layout.rightWing, header: header, layout: layout)
        let inside = HomeLineGeometry.insideMark * header.scale
        // The closed row's scroll pull, let go of as the tile opens (the posters' own pull does the same, `PosterPull`).
        let scrollProgress = MarkLock.rowProgress(scroll: scroll, layout: layout, pose: lock)
        let pull = scrollProgress * (1 - p)
        // The tile that is open, or that is still closing: its posters and the place of the carousel.
        let active = state.open ?? state.mounted
        let position = CGFloat(state.scrollPosition ?? Double(state.focusIndex ?? 0))
        // A swipe that opened the tile carries its closed row with the finger (`PosterOpenPose`), and the strands' ends. Only
        // once it is open: until then the row hasn't moved, and the scroll position may be the last open's.
        let follow: CGFloat = if let open = state.open, state.swipeOpenedTile == open {
            TileGeometry.places(tile: open.index, from: Double(position), to: Double(state.restIndex(open)))
                * TileGeometry.step
        } else {
            0
        }
        let drawn = strands(
            layout: layout, contentWidth: contentWidth, pull: pull, header: header, wings: (leftWing, rightWing),
            inside: inside, active: active, position: position, follow: follow, lock: lock
        )
        let open = state.open != nil
        LinesCanvas(q: open ? 1 : 0, p: p, strands: drawn, layout: layout, markColor: markColor, lock: lock)
            .animation(
                TileMotion.spineFlight(opening: open, swiped: state.swipeOpenedTile != nil, reduceMotion: reduceMotion),
                value: open
            )
    }

    /// The Canvas itself: `q`, the cord's own progress off the screen, is its animated data.
    private struct LinesCanvas: View, Animatable {
        var q: CGFloat
        let p: CGFloat
        let strands: [Drawn]
        let layout: HomeHeaderLayout
        let markColor: Color
        let lock: MarkLock.Pose?

        var animatableData: CGFloat {
            get { q }
            set { q = newValue }
        }

        var body: some View {
            // Docked over the feed, the screen draws the mark and takes in the spine (`HomeHeldMark`): the page top draws its
            // spine as it is at rest, and only under the line where that drawing hands over to it.
            let docked = p == 0 && (lock?.docked ?? false)
            Canvas { context, size in
                for strand in strands {
                    HomeStrand.stroke(
                        strand.line, fadeTo: strand.fadeTo, tint: markColor, restTint: strand.restTint, in: &context
                    )
                }
                // The cord: the spine down one centre line from the tail to the bend and on down the left edge to the page top's
                // bottom edge, where the feed's rows (`FeedRowLines`) take it on.
                let spine = HomeSpineTop.Key(p: p, q: q, layout: layout, height: size.height, lock: docked ? nil : lock)
                HomeStrand.strokeSpine(HomeSpineTop.layers(spine), along: spine.track, tint: markColor, in: &context)
            }
            .modifier(SpineCut(cut: docked ? MarkLock.dockedCut(layout: layout) : nil))
        }
    }

    // MARK: Strands

    private func strands(
        layout: HomeHeaderLayout, contentWidth: CGFloat, pull: CGFloat, header: OpenPose.Header,
        wings: (left: CGPoint, right: CGPoint), inside: CGFloat, active: HomeTileID?, position: CGFloat, follow: CGFloat,
        lock: MarkLock.Pose?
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
                // Only a poster is caught under the held wings: what an empty tile offers goes on up with the page.
                let ride = ClosedRowPull.poster(
                    tile: tile.index, slot: closedSlot, progress: pulled ? pull : 0, layout: layout,
                    contentWidth: contentWidth, wings: wings, inside: inside,
                    catchLine: pulled ? lock.map { MarkLock.catchLine(pose: $0, layout: layout) } : nil, catchWeight: 1 - p
                )
                var closed = ride.strand
                closed.opacity *= MarkLock.strandOpacity(poster: ride.opacity, pulled: pulled, pose: lock, layout: layout)
                let closedOpacity = inRow ? closed.opacity : 0
                if isActive, posters.indices.contains(slot) {
                    let carried = closed.movingEnd(by: follow)
                    let full = ride.full.movingEnd(by: follow)
                    // How many places right of the middle it sits: In progress's row runs right to left.
                    let d = TileGeometry.places(tile: tile.index, from: Double(position), to: Double(slot))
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
    /// The spine has turned ivory this far (in points) above the bend, and no less far than `spineIvoryWithin` from its start:
    /// a mark held at the top of the screen (`MarkLock`) shortens the spine down to the bend.
    static let spineIvoryAboveBend: CGFloat = 16
    static let spineIvoryWithin: CGFloat = 56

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

    /// The spine of the page top, down to the end of `track` (the page top's bottom edge, where the feed's rows take it on):
    /// every layer in one gradient down the page, the mark's color at the tail easing to ivory (half way by 45 % of the way) a
    /// little above the bend, or `track.ivoryWithin` under the tail once that is nearer.
    static func strokeSpine(
        _ layers: [HomeSpineTop.Layer], along track: HomeSpineTop.Track, tint: Color, in context: inout GraphicsContext
    ) {
        let start = track.start
        strokeSpine(
            layers, from: start, ivoryAt: max(track.bendStart - spineIvoryAboveBend, start.y + track.ivoryWithin),
            clipBelow: track.endY, tint: tint, in: &context
        )
    }

    /// The spine's layers in one gradient down the page from `start` (the mark's color) to ivory at `ivoryAt` (a y), none
    /// of it drawn under `clipBelow`.
    static func strokeSpine(
        _ layers: [HomeSpineTop.Layer], from start: CGPoint, ivoryAt: CGFloat, clipBelow: CGFloat, tint: Color,
        in context: inout GraphicsContext
    ) {
        let from = rgb(tint)
        let ivory = rgb(HomePlastinate.Ink.ivory)
        let half = (from.0 + (ivory.0 - from.0) * 0.55, from.1 + (ivory.1 - from.1) * 0.55, from.2 + (ivory.2 - from.2) * 0.55)
        func color(_ rgb: (Double, Double, Double)) -> Color {
            Color(red: rgb.0, green: rgb.1, blue: rgb.2)
        }
        let shading = GraphicsContext.Shading.linearGradient(
            Gradient(stops: [
                Gradient.Stop(color: color(from), location: 0),
                Gradient.Stop(color: color(half), location: 0.45),
                Gradient.Stop(color: color(ivory), location: 1),
            ]),
            startPoint: start,
            endPoint: CGPoint(x: start.x, y: ivoryAt)
        )
        var spine = context
        spine.clip(to: Path(CGRect(x: -10000, y: -10000, width: 20000, height: clipBelow + 10000)))
        for layer in layers {
            var drawing = spine
            drawing.opacity = layer.opacity
            drawing.stroke(
                layer.path, with: shading, style: StrokeStyle(lineWidth: layer.width, lineCap: .round, lineJoin: .round)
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
/// `top` is where the row starts under the page top's bottom edge and `height` is the row's: the bones and strands are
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

    /// Where a mark docked over the feed takes the spine in: none of this row's spine is drawn above it, and its branch has
    /// faded out by the time it gets there (`SpineBranchFade`).
    @Environment(\.homeSpineCut) private var cut

    var body: some View {
        let branch = branch
        let spine = HomeSpine.row(top: top, height: height, x: HomeSectionSpec.cordX, ends: ends).layers.map {
            HomeSpineTop.Layer(path: Path($0.path), width: $0.width, opacity: Double($0.opacity))
        }
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                // Each row draws only its own stretch: its strands run a point past each edge, just as the rows around it
                // draw them there, and are cut at the seam.
                var drawing = context
                drawing.clip(to: Path(CGRect(origin: .zero, size: size)))
                for layer in spine {
                    drawing.stroke(
                        layer.path, with: .color(HomePlastinate.Ink.ivory.opacity(layer.opacity)),
                        style: StrokeStyle(lineWidth: layer.width, lineCap: .round, lineJoin: .round)
                    )
                }
            }
            .modifier(SpineCut(cut: cut))
            Canvas { context, _ in
                for line in branch {
                    context.stroke(
                        line.path, with: .color(HomePlastinate.Ink.ivory.opacity(line.opacity)), lineWidth: line.width
                    )
                }
            }
            .modifier(SpineBranchFade(y: branch.first?.start.y ?? 0))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A branch off the spine, `y` down from the top of its view, fades out as it comes up to where a mark docked over the feed
/// takes the spine in (`homeSpineCut`), so none of it is left hanging beside the mark.
struct SpineBranchFade: ViewModifier {
    let y: CGFloat
    @Environment(\.homeSpineCut) private var cut

    /// The branch fades out over this much of the way up to the cut.
    static let distance: CGFloat = 16

    func body(content: Content) -> some View {
        let cut = cut
        let y = y
        let distance = Self.distance
        content.visualEffect { effect, proxy in
            let fade = cut.map { MarkLock.smoothstep((proxy.frame(in: .global).minY + y - $0) / distance) } ?? 1
            return effect.opacity(Double(fade))
        }
    }
}

extension EnvironmentValues {
    /// Where (a y down from the very top of the screen) a mark docked over the feed takes the spine in (`MarkLock.dockedCut`):
    /// the page top and the feed's rows draw none of their spine above it (`SpineCut`), the held mark's own drawing does
    /// (`HomeHeldMark`). Nil while no mark can be docked: a tile is open, or Reduce Motion is on.
    @Entry var homeSpineCut: CGFloat? = nil
}

/// Tells the feed's rows where a mark docked over the feed takes the spine in (`homeSpineCut`). Only this reads the tiles'
/// state and the screen's size for it, so a tile that opens runs nothing else again.
struct HomeSpineCutScope: ViewModifier {
    let glow: HomeGlowModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let layout = HomeHeaderLayout(width: glow.screenWidth, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        content.environment(\.homeSpineCut, reduceMotion || glow.isOpen ? nil : MarkLock.dockedCut(layout: layout))
    }
}

/// Hides what is drawn above `cut` (a y down from the very top of the screen), wherever the page has scrolled it. Worked out
/// as the page is drawn, from where the view is on the screen, so a scroll moves the line without drawing anything again.
struct SpineCut: ViewModifier {
    let cut: CGFloat?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let cut {
            content.mask(alignment: .top) {
                Rectangle()
                    .visualEffect { effect, proxy in
                        effect.offset(y: max(0, cut - proxy.frame(in: .global).minY))
                    }
            }
        } else {
            content
        }
    }
}

/// The page top's spine as paths, kept for as long as nothing it is drawn from changes: the page top is drawn again on
/// every frame of a scroll's pull, and its spine is the same all through it.
nonisolated enum HomeSpineTop {
    /// The tail's tip is this far under the point the cord leaves the mark from (`HomeHeaderLayout.tail`'s lift).
    static let tailLift: CGFloat = 3

    /// One of the spine's layers: its strokes as one path, their width and opacity.
    struct Layer {
        var path: Path
        var width: CGFloat
        var opacity: Double
    }

    /// The line the spine runs along (`HomeSpine.line`) at open progress `p` and its own `q`, in a page top `height` tall: from
    /// the mark's tail, where the header has taken it (or where it is held as the page scrolls, `lock`), to the bend, where the
    /// page has moved it and the spine is pulled off the screen, and straight down the left edge.
    struct Track: Equatable {
        var start: CGPoint
        var tailY: CGFloat
        var centerX: CGFloat
        var bendStart: CGFloat
        var bendEnd: CGFloat
        var endY: CGFloat
        var pull: CGVector
        /// The mark's size, as a share of its size in the word.
        var markScale: CGFloat
        /// How much of the line, from `lineStart`, a mark riding the bend has taken in: the line starts there.
        var from: CGFloat = 0
        var lineStart: CGPoint
        /// How far under the tail the spine has turned ivory: nearer as a mark riding the bend gets smaller, so it is ivory
        /// where the bones are whole by the time the mark is docked (`HomeHeldMark` draws it so from there).
        var ivoryWithin: CGFloat = HomeStrand.spineIvoryWithin

        init(p: CGFloat, q: CGFloat, layout: HomeHeaderLayout, height: CGFloat, lock: MarkLock.Pose? = nil) {
            let header = OpenPose.header(p: p, layout: layout, lock: lock)
            let tail = OpenPose.mapped(layout.tail, header: header, layout: layout)
            let shift = OpenPose.pageShift(p: p, layout: layout)
            let inside = HomeLineGeometry.insideMark * header.scale
            start = CGPoint(x: tail.x, y: tail.y - inside)
            lineStart = start
            tailY = tail.y
            centerX = layout.centerX
            bendStart = HomeSectionSpec.bendStart(rowTop: layout.rowTop) + shift
            bendEnd = HomeSectionSpec.bendEnd(rowTop: layout.rowTop) + shift
            endY = height
            pull = OpenPose.spinePull(q)
            markScale = header.scale
            // Riding the bend, the mark's tail is on the spine: the line is the held one's (straight down the middle to the
            // bend), with all of it above the tail taken in.
            if let lock, lock.ride > 0, p == 0, q == 0 {
                lineStart = CGPoint(x: centerX, y: bendStart - 8)
                tailY = lineStart.y
                from = max(line.arc(atY: lock.tail.y) - inside, 0)
                let tip = MarkLock.intake(markScale: header.scale)
                ivoryWithin += (tip.tip + tip.zone - ivoryWithin) * lock.ride
            }
        }

        var line: HomeSpine.Line {
            HomeSpine.line(
                start: lineStart, tailY: tailY, centerX: centerX, edgeX: HomeSectionSpec.cordX, bendStart: bendStart,
                bendEnd: bendEnd, endY: endY, pull: pull
            ).dropping(from)
        }
    }

    /// What the page top's spine is drawn from: its line with the tile closed, which its bones are made for, the line that
    /// carries them now, how far off the screen it is, and where a mark held at the top of the screen takes it in.
    struct Key: Equatable {
        var rest: Track
        var track: Track
        var q: CGFloat
        var intake: HomeSpine.Intake?

        init(p: CGFloat, q: CGFloat, layout: HomeHeaderLayout, height: CGFloat, lock: MarkLock.Pose? = nil) {
            // With a tile opened while another is still closing, SwiftUI adds the two animations up, to more than 1.
            let q = OpenPose.clamp(q)
            rest = Track(p: 0, q: 0, layout: layout, height: height - OpenPose.pageShift(p: p, layout: layout))
            let track = Track(p: p, q: q, layout: layout, height: height, lock: lock)
            self.track = track
            self.q = q
            intake = lock == nil ? nil : MarkLock.intake(markScale: track.markScale)
        }
    }

    /// The page top's spine at rest in a page top `height` tall: its line, and the envelope its bones are made for.
    static func rest(layout: HomeHeaderLayout, height: CGFloat) -> (line: HomeSpine.Line, envelope: HomeSpine.Envelope) {
        envelope(of: Track(p: 0, q: 0, layout: layout, height: height).line)
    }

    private static func envelope(of rest: HomeSpine.Line) -> (line: HomeSpine.Line, envelope: HomeSpine.Envelope) {
        let envelope = HomeSpine.Envelope(
            tip: HomeLineGeometry.insideMark + tailLift, bendStart: rest.bendStart, bendEnd: rest.bendEnd, end: rest.end
        )
        return (rest, envelope)
    }

    static func layers(_ key: Key) -> [Layer] {
        if let kept = memo.layers(for: key) { return kept }
        let (rest, envelope) = envelope(of: key.rest.line)
        let drawing = HomeSpine.top(
            line: key.track.line, envelope: envelope, reel: OpenPose.spineReel(key.q) * rest.bendEnd,
            whip: OpenPose.spineWhip(key.q), intake: key.intake
        )
        let layers = drawing.layers.map { Layer(path: Path($0.path), width: $0.width, opacity: Double($0.opacity)) }
        memo.keep(layers, for: key)
        return layers
    }

    private static let memo = Memo()

    /// The last spine drawn, behind a lock (a canvas may draw off the main thread).
    private final class Memo: @unchecked Sendable {
        private let lock = NSLock()
        private var key: Key?
        private var layers: [Layer] = []

        func layers(for key: Key) -> [Layer]? {
            lock.lock()
            defer { lock.unlock() }
            return self.key == key ? layers : nil
        }

        func keep(_ layers: [Layer], for key: Key) {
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

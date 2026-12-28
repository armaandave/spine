import Nuke
import SwiftUI

/// What a tile poster asks the image pipeline for. The fan and the carousel are the same views, so the request is
/// the same: one decode at 120 x 180 (a square album at 120 x 120), shared by both.
enum TilePosterArt {
    /// The closed row's progress pill against the one on Profile's In progress posters, as the posters are: 84 to 70.
    static let badgeScale = HomeDesign.Metric.stripPoster.width / PosterSlot.profileRail.size.width

    static func size(for media: MediaSummary) -> CGSize {
        PosterSlot.homeCarousel.artworkSize(mediaType: media.ref.mediaType, orientation: media.posterOrientation)
    }

    static func request(for media: MediaSummary) -> ImageRequest? {
        media.artworkRequest(slot: .homeCarousel)
    }

    /// Warms the posters at `indexes` of `posters`, at low priority.
    static func prefetch(_ posters: [TilePoster], at indexes: some Sequence<Int>) {
        let requests = indexes.compactMap { index -> ImageRequest? in
            posters.indices.contains(index) ? request(for: posters[index].media) : nil
        }
        ArtworkPrefetch.prefetch(requests)
    }
}

/// What a tile waits for before its titles first show: the strip's three posters, so they arrive together instead of
/// one by one over placeholders.
enum TileReveal {
    /// The longest a tile waits. Whatever is still loading then fills in on its own.
    static let longestWait: Duration = .seconds(1)

    /// The strip's posters when it rests on `rest`: what the closed row draws.
    static func requests(for posters: [TilePoster], rest: Int) -> [ImageRequest] {
        guard !posters.isEmpty else { return [] }
        let fan = TileGeometry.fanSlots(rest: rest, count: posters.count)
        let shown = [fan.front, fan.second, fan.third].compactMap { $0 }
        return shown.compactMap { TilePosterArt.request(for: posters[$0].media) }
    }

    /// Loads `requests` into the image cache and returns once they are all in, or after `longest`, whichever is
    /// first. Loads still running then carry on. (A task group can't be the race: it waits for all its children, and
    /// a child awaiting the loads can't be cancelled.)
    static func warm(
        _ requests: [ImageRequest],
        longest: Duration = longestWait,
        load: @escaping @Sendable (ImageRequest) async -> Void = { _ = try? await ImagePipeline.shared.image(for: $0) }
    ) async {
        guard !requests.isEmpty else { return }
        let gate = RevealGate()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            gate.continuation = continuation
            Task { @MainActor in
                await withTaskGroup(of: Void.self) { group in
                    for request in requests {
                        group.addTask { await load(request) }
                    }
                }
                gate.open()
            }
            Task { @MainActor in
                try? await Task.sleep(for: longest)
                gate.open()
            }
        }
    }
}

/// Lets the first of the loads and the wait end `TileReveal.warm`, once.
private final class RevealGate {
    var continuation: CheckedContinuation<Void, Never>?

    func open() {
        continuation?.resume()
        continuation = nil
    }
}

/// What a poster looks like at its size, apart from where it is: its rounded corners, its hairline ring and its baked shadow.
/// The corner radius is divided by the scale on every frame so the poster reads that size at every size, and the ring is
/// drawn as the bone ring of the closed row or the carousel's white one by how far the radius is from the closed row's. The
/// shadow comes with it, so nothing is a live effect.
struct PosterLook: ViewModifier {
    /// The poster's scale (a nominal one while it is in flight: the radius and the ring only need it roughly).
    var scale: CGFloat
    /// The corner radius it reads as on screen.
    var onScreenRadius: CGFloat
    /// The poster's art, which may be smaller than its 120 x 180 slot (a square album).
    let artSize: CGSize

    func body(content: Content) -> some View {
        let radius = TileGeometry.cornerRadius(onScreenRadius, forScale: scale)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let closedShare = Double(min(max((HomeDesign.Metric.posterRadius - onScreenRadius)
            / (HomeDesign.Metric.posterRadius - HomeDesign.Metric.stripCorner), 0), 1))
        content
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(TileStyle.posterRing(closedShare: closedShare), lineWidth: 0.5 / max(scale, 0.01))
            }
            .background {
                BakedShadowView(size: artSize)
            }
    }
}

/// Where a poster is, at open progress `p` (`OpenPose.poster`): in the closed row, riding to its place in the open
/// carousel, or (the other tile's) reeled into its wing prong. The carousel is the real scroll view, so how far the
/// poster is from the middle is read in the render pass (`visualEffect`'s proxy, which lays nothing out and invalidates
/// no body), and the poster is moved from its natural place in the scroll content to the place the design gives it for
/// that distance: a swipe moves the posters continuously, with no state in between. Its animated data is `p`.
struct PosterOpenPose: ViewModifier, Animatable {
    var p: CGFloat
    /// What the render pass needs, all plain numbers.
    nonisolated struct Spec: Sendable {
        var tile: HomeTileID
        /// Its place from the focused title, until the scroll view can say where it is.
        var fallback: CGFloat
        /// Its tile is the open one (or is closing).
        var active: Bool
        var contentWidth: CGFloat
        var layout: HomeHeaderLayout
        var closed: OpenPose.Closed
        /// How much of its 120 x 180 frame the art leaves above itself: a square album sits in the middle.
        var lift: CGFloat
        /// While a swipe opens its tile (`HomeTilesState.swipeOpenedTile`), its place from the title the tile rests on.
        /// The swipe moves the closed row too, so the posters are under the finger from the start as they fly out of it.
        var followFrom: CGFloat?

        /// The poster `d` places from the middle at progress `p`, and where in the tile it is (its top center), in the
        /// tile's own coordinates.
        func pose(p: CGFloat, d: CGFloat) -> (poster: OpenPose.Poster, local: CGPoint) {
            let header = OpenPose.header(p: p, layout: layout)
            let wing = OpenPose.mapped(
                tile == .inProgress ? layout.leftWing : layout.rightWing, header: header, layout: layout
            )
            var closed = closed
            // How far the swipe has moved the row from the rest title: the row is `d` from the middle, `followFrom` at rest.
            if let followFrom { closed.top.x += (d - followFrom) * TileGeometry.step }
            let poster = OpenPose.poster(p: p, d: d, active: active, closed: closed, wing: wing, layout: layout)
            let local = CGPoint(x: poster.top.x - HomeDesign.Metric.pageMargin, y: poster.top.y - header.height)
            return (poster, local)
        }
    }

    let spec: Spec
    /// The art's size, for the look.
    let artSize: CGSize
    /// The closed row's scroll pull, drawn inside the slot so it never moves the space the distance is measured in.
    let pull: PosterPull

    var animatableData: CGFloat {
        get { p }
        set { p = newValue }
    }

    /// How many places from the middle of what the carousel shows this view's center is: the carousel's visible bounds in
    /// the poster's own space. Fallback until it is measured.
    nonisolated static func distance(_ proxy: GeometryProxy, fallback: CGFloat) -> CGFloat {
        guard let visible = proxy.bounds(of: .scrollView(axis: .horizontal)) else { return fallback }
        return (proxy.size.width / 2 - visible.midX) / TileGeometry.step
    }

    func body(content: Content) -> some View {
        let spec = spec
        let p = p
        let share = OpenPose.posterProgress(p, delay: 0)
        content
            .overlay {
                // The dark of a poster that is not the middle one: a plain black layer, drawn clear until it is needed.
                Color.black
                    .visualEffect { layer, proxy in
                        let d = Self.distance(proxy, fallback: spec.fallback)
                        return layer.opacity(spec.pose(p: p, d: d).poster.dim)
                    }
                    .allowsHitTesting(false)
            }
            .modifier(PosterLook(
                scale: OpenPose.lerp(spec.closed.scale, 1, share),
                onScreenRadius: OpenPose.lerp(HomeDesign.Metric.stripCorner, HomeDesign.Metric.posterRadius, share),
                artSize: artSize
            ))
            .modifier(pull)
            .frame(width: TileGeometry.posterSize.width, height: TileGeometry.posterSize.height)
            .visualEffect { view, proxy in
                let d = Self.distance(proxy, fallback: spec.fallback)
                let (poster, local) = spec.pose(p: p, d: d)
                let naturalX = spec.contentWidth / 2 + d * TileGeometry.step
                // Square art is top-aligned with its neighbors in the closed row, and in its own place in the middle of
                // its frame once open.
                let lift = spec.lift * poster.scale * (1 - poster.along)
                return view
                    .scaleEffect(max(poster.scale, 0.01), anchor: .top)
                    .offset(x: local.x - naturalX, y: local.y - TileGeometry.top - lift)
                    .opacity(poster.opacity)
            }
    }
}

/// Reels a closed tile's posters up into the word's prongs along their own strands as the page scrolls
/// (`ClosedRowPull`): each moves along its strand toward the prong, shrinking toward its top center (where its strand is
/// tied) and fading out over the last of its way, starting after its own delay in a ripple from the cord outward. The
/// strands are drawn from the same function (`HomeTopLines`). Only transforms and an opacity: nothing is laid out again.
///
/// It is drawn inside the poster's slot, under the open pose (`PosterOpenPose`), which then scales the slot to the closed
/// row's size: so the poster shrinks about its own top center, and its offset is divided by that scale. Outside the slot,
/// its scale and offset would also move the space the open pose measures the carousel in, and the poster slid sideways off
/// its strand as it shrank.
///
/// Its `gain` is 1 on a closed tile and 0 on an open one (and under Reduce Motion), and animates with the pose, so a
/// tile that closes onto a scrolled page reels back out as it lands. At 0 it reads no scroll.
struct PosterPull: ViewModifier, Animatable {
    var gain: CGFloat
    let glow: HomeGlowModel
    let tile: Int
    let slot: Int
    let contentWidth: CGFloat
    /// The poster's scale in the closed row, which the open pose draws its slot at.
    let rowScale: CGFloat

    var animatableData: CGFloat {
        get { gain }
        set { gain = newValue }
    }

    func body(content: Content) -> some View {
        let layout = HomeHeaderLayout(width: glow.screenWidth, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        let scroll: CGFloat = gain == 0 ? 0 : glow.scrollOffset
        // Into the mark where it is: held at the top of the screen once the page has scrolled far enough (`MarkLock`).
        let lock = MarkLock.pose(scroll: scroll, layout: layout)
        let progress = gain * MarkLock.rowProgress(scroll: scroll, layout: layout, pose: lock)
        let pull = ClosedRowPull.poster(
            tile: tile, slot: slot, progress: progress, layout: layout, contentWidth: contentWidth,
            wings: lock?.wings(layout: layout), inside: HomeLineGeometry.insideMark * (lock?.scale ?? 1),
            catchLine: lock.map { MarkLock.catchLine(pose: $0, layout: layout) }, catchWeight: gain
        )
        let rowScale = max(rowScale, 0.01)
        content
            .scaleEffect(pull.scale, anchor: .top)
            .offset(x: pull.offset.width / rowScale, y: pull.offset.height / rowScale)
            .opacity(pull.opacity)
    }
}

/// Folds an open tile's other posters in behind the focused one as the page scrolls, the closed fold for the carousel:
/// each slides along the row toward the focused poster's center, shrinks and darkens by the same numbers, and unfolds
/// as you scroll back. How far a poster sits from the center is read in the render pass (`visualEffect`), so a swipe
/// that changes the focus mid-fold moves nothing suddenly: the poster in the middle is the one that stays.
///
/// Its `gain` is 1 on an open tile and 0 on a closed one, and animates with the pose; at 0 it reads no scroll.
struct PosterOpenFold: ViewModifier, Animatable {
    var gain: CGFloat
    let glow: HomeGlowModel

    var animatableData: CGFloat {
        get { gain }
        set { gain = newValue }
    }

    func body(content: Content) -> some View {
        let progress = gain == 0
            ? 0
            : gain * TileGeometry.openFoldProgress(scroll: glow.scrollOffset, rowBottom: glow.openRowBottom)
        content.visualEffect { content, proxy in
            // One chain whatever the progress (the closure has a single return type); at 0 every step below is the
            // identity, and nothing is measured.
            // How far this poster's center is from the middle of what the carousel shows, in poster steps: the
            // carousel's visible bounds in the poster's own space. Its frame in the scroll view's space was measured
            // from the content's leading margin, which put the focused poster most of a step off center, so it slid
            // aside instead of staying while its neighbors folded in behind it.
            let slots: CGFloat
            if progress > 0, let visible = proxy.bounds(of: .scrollView(axis: .horizontal)) {
                slots = (proxy.size.width / 2 - visible.midX) / TileGeometry.step
            } else {
                slots = 0
            }
            let weight = TileGeometry.openFoldWeight(slotsFromFocus: slots) * progress
            return content
                .brightness(Double(-TileGeometry.foldDim * weight))
                .scaleEffect(1 - (1 - TileGeometry.foldScale) * weight)
                .offset(x: TileGeometry.openFoldOffset(slotsFromFocus: slots, progress: progress))
                .opacity(TileGeometry.openFoldOpacity(slotsFromFocus: slots, progress: progress))
        }
    }
}

/// The closed row's progress pills leave as its headings do when a tile opens, where the panel under the posters says the
/// same, and come back as it closes. The row's outermost poster runs off the screen, where a wide pill would leave a sliver
/// at the edge, so it has none. Its animated data is the open progress.
private struct ClosedRowFade: ViewModifier, Animatable {
    var p: CGFloat

    var animatableData: CGFloat {
        get { p }
        set { p = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(OpenPose.headingOpacity(p))
    }
}

/// A button that adds no highlight of its own: a poster dims by pose, never by being pressed.
private struct PosterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// One poster. Which pose it takes, and how it gets there, depends on whether its tile is opening, closing or only
/// moving its focus: a flight is the close's curve played the other way, a change of focus is the soft 0.45 s, a dim is 0.35 s.
private struct TilePosterCell: View {
    let poster: TilePoster
    let index: Int
    let count: Int
    let tile: HomeTileID
    let contentWidth: CGFloat
    let state: HomeTilesState
    let glow: HomeGlowModel
    /// Your state for the title, for its hold menu; nil while it isn't known yet. Read only for the focused poster.
    let holdState: () -> UserMediaState??
    /// Where its closed row stands.
    let closedRow: TileClosedRow
    let onTap: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let anyOpen = state.open != nil
        let isOpen = state.open == tile
        let focus = state.focusIndex ?? 0
        let rest = state.restIndex(tile)
        let role = TileGeometry.fanRole(index: index, rest: rest, count: count)
        let isFocused = isOpen && focus == index
        let media = poster.media
        let layout = HomeHeaderLayout(width: glow.screenWidth, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        // Where it is in the closed row, in the page's coordinates: the fan's place for its role.
        let fan = closedRow.fan(
            index: index, rest: rest, count: count, side: TileGeometry.side(tile: tile.index), contentWidth: contentWidth
        )
        let closed = OpenPose.Closed(
            top: CGPoint(x: HomeDesign.Metric.pageMargin + fan.x + fan.width / 2, y: layout.rowTop + fan.y),
            scale: fan.width / TileGeometry.posterSize.width,
            opacity: fan.opacity,
            dim: 1 - fan.brightness
        )
        let art = TilePosterArt.size(for: media)
        let hold: UserMediaState?? = isFocused ? holdState() : nil
        Button(action: onTap) {
            MediaArtwork(
                url: media.displayPosterURL,
                title: media.displayTitle,
                slot: .homeCarousel,
                mediaType: media.ref.mediaType,
                orientation: media.posterOrientation,
                // Dark, not the media type's colors, while a poster is still loading.
                placeholderFill: TileStyle.artBase
            )
            // Only the middle poster of an open tile: tapping a side poster slides it to the middle.
            .posterHoldMenu(media, viewer: hold ?? nil, isEnabled: hold != nil)
            .overlay(alignment: .bottom) {
                if let badge = poster.badge {
                    // Laid out at its size on screen in the closed row, so its text is drawn at that size too.
                    PosterBadgeLabel(text: badge, scale: TilePosterArt.badgeScale)
                        .lineLimit(1)
                        .padding(5 * TilePosterArt.badgeScale)
                        .scaleEffect(1 / closed.scale, anchor: .bottom)
                        .modifier(ClosedRowFade(p: anyOpen || !(role == .front || role == .second) ? 1 : 0))
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(PosterButtonStyle())
        .modifier(PosterOpenPose(
            p: anyOpen ? 1 : 0,
            spec: PosterOpenPose.Spec(
                tile: tile,
                fallback: TileGeometry.places(tile: tile.index, from: Double(focus), to: Double(index)),
                active: isOpen || (!anyOpen && state.isFullyMounted(tile)),
                contentWidth: contentWidth,
                layout: layout,
                closed: closed,
                lift: (TileGeometry.posterSize.height - art.height) / 2,
                followFrom: state.swipeOpenedTile == tile
                    ? TileGeometry.places(tile: tile.index, from: Double(rest), to: Double(index)) : nil
            ),
            artSize: art,
            pull: PosterPull(
                gain: anyOpen || reduceMotion || role == .hidden ? 0 : 1, glow: glow, tile: tile.index, slot: role.slot,
                contentWidth: contentWidth, rowScale: closed.scale
            )
        ))
        .modifier(PosterOpenFold(gain: isOpen ? 1 : 0, glow: glow))
        // Everything that moves as a tile opens or closes runs on the one sweep of progress, so the poster, its strand and
        // the header always agree.
        .animation(TileMotion.openProgress(swiped: state.swipeOpenedTile != nil, reduceMotion: reduceMotion), value: anyOpen)
        .zIndex(isOpen ? 20 - Double(abs(index - focus)) : fan.z)
        .accessibilityHidden(true)
    }
}

/// The poster number the carousel last reported. A plain box: changing it redraws nothing, so a scroll never
/// touches observable state.
private final class RestingIndex {
    var value = 0
}

/// Marks a poster as what its title page opens out of, when the carousel is told where.
private struct TilePosterZoomSource: ViewModifier {
    let source: (id: String, namespace: Namespace.ID)?

    func body(content: Content) -> some View {
        if let source {
            content.matchedTransitionSource(id: source.id, in: source.namespace)
        } else {
            content
        }
    }
}

/// A tile's posters in one horizontal scroll view, so they follow the finger exactly. Closed, the same posters sit in
/// the fan and the view cannot be scrolled or touched; open, they spring into a row that snaps one poster at a time.
/// A swipe on the closed row opens the tile and moves this row with the finger (`TileSwipeDrive`). In progress's row runs
/// right to left (`TileGeometry.isMirrored`): it holds its posters backwards, the first title last.
///
/// The tile reports only a whole poster number: `onScrollGeometryChange` turns the offset into the nearest poster's
/// index and acts when that number changes. No offset is stored anywhere.
struct TileCarousel: View {
    let tile: HomeTileID
    let posters: [TilePoster]
    let state: HomeTilesState
    let glow: HomeGlowModel
    let contentWidth: CGFloat
    /// Moves this row for a swipe from the closed row; it is handed the row's scroll view here.
    let swipeDrive: TileSwipeDrive
    /// The focused poster was tapped: open its title.
    let onOpenTitle: (TilePoster) -> Void
    /// Your state for a poster's title, for its hold menu; nil while it isn't known yet (a Trending title loading).
    var holdState: (TilePoster) -> UserMediaState?? = { $0.media.userState }
    /// Where the closed row's posters stand: Home's rows are beside the seam.
    var closedRow: TileClosedRow = .seam
    /// What VoiceOver calls the carousel, when it isn't the tile's own name.
    var label: String?
    /// The carousel's height: the open tile's, unless there is less room under the posters than Home's tile has.
    var height = HomeDesign.Metric.tileOpenHeight
    /// False where the closed row reaches into the safe area. SwiftUI makes a scroll view there taller, and when its height
    /// changes puts the row back on the title it last settled on itself. A swipe from the closed row moves the row without
    /// telling it (`TileSwipeDrive`), so the row would jump as the tile closes.
    var settlesClosed = true
    /// Where a page opened from a poster zooms out of: the poster's own id in a namespace, or nil where no page opens with a zoom.
    var zoomSource: ((TilePoster) -> (id: String, namespace: Namespace.ID)?)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focusTicks = 0
    @State private var resting = RestingIndex()

    var body: some View {
        let isOpen = state.open == tile
        let count = posters.count
        let rest = state.restIndex(tile)
        let tileIndex = tile.index
        let mirrored = TileGeometry.isMirrored(tile: tileIndex)
        // Left to right in the row: a mirrored row holds its list backwards.
        let row = mirrored ? Array(posters.enumerated().reversed()) : Array(posters.enumerated())
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: TileGeometry.spacing) {
                    ForEach(row, id: \.element.id) { index, poster in
                        if TileGeometry.isMounted(
                            index: index, rest: rest, count: count, allMounted: state.isFullyMounted(tile)
                        ) {
                            TilePosterCell(
                                poster: poster,
                                index: index,
                                count: count,
                                tile: tile,
                                contentWidth: contentWidth,
                                state: state,
                                glow: glow,
                                holdState: { holdState(poster) },
                                closedRow: closedRow,
                                onTap: { tapped(poster, proxy: proxy) }
                            )
                            .modifier(TilePosterZoomSource(source: zoomSource?(poster)))
                        } else {
                            // The same size as a poster, so the ones that are mounted keep their natural places.
                            Color.clear
                                .frame(width: TileGeometry.posterSize.width, height: TileGeometry.posterSize.height)
                        }
                    }
                }
                .background(alignment: .topLeading) {
                    TileScrollViewProbe(drive: swipeDrive)
                        .frame(width: 1, height: 1)
                }
                // Off while a swipe from the closed row moves the row: the swipe settles it on a poster itself.
                .scrollTargetLayout(isEnabled: state.swipeDrivenTile != tile && (isOpen || settlesClosed))
                .padding(.top, TileGeometry.top)
            }
            .contentMargins(.horizontal, TileGeometry.carouselPadding(contentWidth: contentWidth), for: .scrollContent)
            // It starts on the first title, which a mirrored row holds at its right end.
            .defaultScrollAnchor(mirrored ? .trailing : .leading, for: .initialOffset)
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .scrollDisabled(!isOpen)
            .onScrollPhaseChange { _, phase in
                let moving = phase.isScrolling
                if state.isCarouselMoving != moving { state.isCarouselMoving = moving }
                // Taking hold of the row as it glides from a swipe stops the glide: the row is the finger's again.
                if phase == .interacting, isSwiped { state.finishSwipe() }
            }
            .onScrollGeometryChange(for: Int.self) { geometry in
                let place = TileGeometry.focusIndex(
                    scrollX: geometry.contentOffset.x + geometry.contentInsets.leading,
                    count: count
                )
                return TileGeometry.place(tile: tileIndex, index: place, count: count)
            } action: { _, index in
                focusChanged(to: index)
            }
            // The fractional offset, for the In progress panel to follow the finger. Written here and read nowhere
            // in this view, so a scroll frame redraws the panel and nothing else.
            .onScrollGeometryChange(for: Double.self) { geometry in
                let place = TileGeometry.scrollPosition(
                    scrollX: geometry.contentOffset.x + geometry.contentInsets.leading,
                    count: count
                )
                let raw = TileGeometry.place(tile: tileIndex, position: place, count: count)
                // 1/512 of a poster: 0.26 pt, below one pixel.
                return (raw * 512).rounded() / 512
            } action: { _, position in
                guard state.open == tile else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { state.scrollPosition = position }
            }
            .onAppear {
                if rest > 0 { placeAtRest(proxy: proxy) }
            }
            .onChange(of: isOpen) { _, nowOpen in
                // An open starts on the title that was tapped (the focus). Closing does not scroll it: the posters fly home
                // from where they are, and the carousel goes back to the rest title once they have landed.
                if nowOpen { placeAtFocus(proxy: proxy) }
            }
            .onChange(of: state.isFullyMounted(tile)) { _, mounted in
                if !mounted { placeAtRest(proxy: proxy) }
            }
            .onChange(of: state.focusID) { _, _ in
                syncScroll(proxy: proxy)
            }
            // A reload while a swipe moved the row waited for it to settle.
            .onChange(of: state.swipeDrivenTile == tile) { _, swiped in
                if !swiped { syncScroll(proxy: proxy) }
            }
            .onChange(of: posters.map(\.id)) { _, _ in
                syncScroll(proxy: proxy)
                placeAtRest(proxy: proxy)
            }
            .onChange(of: rest) { _, _ in
                placeAtRest(proxy: proxy)
            }
            .frame(
                width: contentWidth,
                height: height,
                alignment: .topLeading
            )
            .allowsHitTesting(isOpen)
            .sensoryFeedback(.selection, trigger: focusTicks)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label ?? tile.title)
            .accessibilityValue(accessibilityValue)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(by: 1, proxy: proxy)
                case .decrement: step(by: -1, proxy: proxy)
                @unknown default: break
                }
            }
            .accessibilityAction {
                if let focused = focusedPoster { onOpenTitle(focused) }
            }
            .accessibilityIdentifier("home.tile.carousel")
            .accessibilityHidden(!isOpen)
        }
    }

    // MARK: Focus

    /// A swipe from the closed row is moving this carousel (`TileSwipeDrive`): nothing else places it meanwhile. Read
    /// only in actions, never in the body.
    private var isSwiped: Bool {
        state.swipeDrivenTile == tile
    }

    private var focusedPoster: TilePoster? {
        guard let focusID = state.focusID else { return nil }
        return posters.first { $0.id == focusID }
    }

    /// "Poster 2 of 5, Severance": what VoiceOver reads for the carousel as it adjusts.
    private var accessibilityValue: String {
        guard let index = state.focusIndex, posters.indices.contains(index) else { return "" }
        return "Poster \(index + 1) of \(posters.count), \(posters[index].media.displayTitle)"
    }

    /// A reload moved the focused title to another place, or moved the focus to a neighbor: put the carousel on it
    /// again, at once. A scroll the person made has already told `resting`, so it does nothing then.
    private func syncScroll(proxy: ScrollViewProxy) {
        guard !isSwiped, state.open == tile, let focusID = state.focusID, let index = state.focusIndex,
              index != resting.value else { return }
        resting.value = index
        proxy.scrollTo(focusID, anchor: .center)
    }

    /// A tile that is not open sits scrolled to the title it rests on (the fan is drawn from there), and a tile that is
    /// about to open starts there. At once, and not at all when it is already so.
    private func placeAtRest(proxy: ScrollViewProxy) {
        guard !isSwiped, let id = state.restID(tile) else { return }
        // While open, the focus rules; the rest place only matters again once the tile has closed and its posters have
        // flown home.
        if state.open == tile, state.focusID != id { return }
        if state.open == nil, state.isFullyMounted(tile) { return }
        resting.value = state.restIndex(tile)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(id, anchor: .center)
        }
    }

    /// An open starts on the focused title, at once: the posters are in the closed row then, so nothing is seen to move.
    private func placeAtFocus(proxy: ScrollViewProxy) {
        guard !isSwiped else { return }
        guard let id = state.focusID, let index = state.focusIndex else { return placeAtRest(proxy: proxy) }
        resting.value = index
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(id, anchor: .center)
        }
    }

    private func focusChanged(to index: Int) {
        guard state.open == tile, posters.indices.contains(index) else { return }
        resting.value = index
        guard state.focus(posters[index].id) else { return }
        focusTicks += 1
        // The glow and the posters on either side are about to be asked for.
        HomeGlow.prefetch(HomeGlow.neighbors(of: index, in: posters.map(\.media)))
        TilePosterArt.prefetch(posters, at: max(0, index - 2) ... min(posters.count - 1, index + 2))
    }

    private func tapped(_ poster: TilePoster, proxy: ScrollViewProxy) {
        guard state.open == tile else { return }
        if poster.id == state.focusID {
            onOpenTitle(poster)
        } else {
            // A tap while the row still glides from a swipe takes it from there.
            if isSwiped { state.finishSwipe() }
            withAnimation(HomeDesign.Motion.transform(reduceMotion: reduceMotion)) {
                proxy.scrollTo(poster.id, anchor: .center)
            }
        }
    }

    private func step(by delta: Int, proxy: ScrollViewProxy) {
        guard let index = state.focusIndex else { return }
        let target = min(max(index + delta, 0), posters.count - 1)
        guard target != index else { return }
        if isSwiped { state.finishSwipe() }
        withAnimation(HomeDesign.Motion.transform(reduceMotion: reduceMotion)) {
            proxy.scrollTo(posters[target].id, anchor: .center)
        }
    }
}

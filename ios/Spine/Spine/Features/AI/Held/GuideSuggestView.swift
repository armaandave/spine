import SwiftUI

/// The suggestions he holds out: three posters side by side, as wide as the room lets them be, and no more than those
/// three. A tap on one zooms into the carousel Home's Trending opens into (the same views, poses and haptics),
/// under which stands Home's own line for a title nobody you follow has logged: its kind and year. His reason for each is said
/// by him, in his line. The poster in the middle opens its title. Close, or VoiceOver's escape, goes back to the row, which
/// stands on the poster the carousel ended on. Every poster he can see hangs from its own strand, in the row and in the
/// carousel, and the strands follow the posters as the tile opens and as it is swiped, as Home's do. A swipe along the closed
/// row opens nothing: only a tap does.
struct GuideSuggestView: View {
    let suggestions: [GuideSuggestion]
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open
    @Environment(\.guideGate) private var gate
    @Environment(\.guideZoom) private var zoom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: HomeTilesModel
    @State private var state: HomeTilesState
    @State private var glow: HomeGlowModel
    /// Moves the carousel for a swipe in the open carousel.
    @State private var swipeDrive = TileSwipeDrive()
    @State private var openTicks = 0
    /// His reason for each title, by the title's key.
    private let notes: [String: String]

    init(suggestions: [GuideSuggestion], context: GuideOfferContext) {
        self.suggestions = suggestions
        self.context = context
        let model = HomeTilesModel()
        var seen = Set<String>()
        var notes: [String: String] = [:]
        model.trending = suggestions.compactMap { suggestion in
            let key = FeedEntries.titleKey(for: suggestion.media.ref)
            guard seen.insert(key).inserted else { return nil }
            if let why = suggestion.why, !why.isEmpty { notes[key] = why }
            return TrendingTitle(
                key: key, media: suggestion.media, people: [], includesYou: false, averageRating: nil, lastDay: nil
            )
        }
        let state = HomeTilesState()
        state.sync(model.ids(for: .trending), for: .trending)
        // Every poster is mounted, so the one that peeks is there to be seen and the others have a place to fly from.
        state.mount(.trending)
        let glow = HomeGlowModel()
        // The poses are made for a page with a margin each side of the tiles, which this room has too.
        glow.screenWidth = context.area.width + 2 * HomeDesign.Metric.pageMargin
        _model = State(initialValue: model)
        _state = State(initialValue: state)
        _glow = State(initialValue: glow)
        self.notes = notes
    }

    var body: some View {
        let plan = GuideSuggestPlan.make(area: context.area, count: model.trendingPosters.count)
        let isOpen = state.open != nil
        let id = "\(context.turnID)-suggest"
        let closedScale = plan.closedScale(small: context.small)
        let openScale = plan.scale(open: true)
        let scale = isOpen ? openScale : closedScale
        // The poster the open carousel is on, for his line, which follows it.
        let front = isOpen
            ? state.focusID.flatMap { model.trendingTitle(id: $0) }.map {
                GuideCarouselFront(mediaID: "\($0.media.id)", isMoving: state.isCarouselMoving)
            }
            : nil
        let height = isOpen ? (GuideSuggestPlan.tileHeight - plan.anchor.y) * openScale : plan.poster.height * closedScale
        let sweep = TileMotion.openProgress(swiped: false, reduceMotion: reduceMotion)
        ZStack(alignment: .topLeading) {
            if plan.count > 0 {
                // The line the posters hang from is the frame's top edge, closed and open, so opening is a zoom downward from
                // where the strands end. The tile is scaled about that line and its own top, with the close button, stands
                // above the frame.
                tile(plan: plan, isOpen: isOpen)
                    .frame(width: plan.width, height: GuideSuggestPlan.tileHeight, alignment: .topLeading)
                    .scaleEffect(scale, anchor: UnitPoint(x: 0.5, y: plan.anchor.y / GuideSuggestPlan.tileHeight))
                    .offset(y: -plan.anchor.y)
                    .animation(sweep, value: isOpen)
                // His strands tie to each poster he can see, and move with the carousel on the tile's own sweep.
                GuideSuggestGrips(
                    p: isOpen ? 1 : 0, plan: plan, strands: strands, id: id, closedScale: closedScale, openScale: openScale
                )
                .animation(sweep, value: isOpen)
            }
        }
        .frame(width: context.area.width, height: height, alignment: .topLeading)
        .animation(sweep, value: isOpen)
        // The tiles are dark art whatever the phone is set to.
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.impact(weight: .light), trigger: openTicks)
        .preference(key: GuideFrontKey.self, value: front)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) {
            if isOpen { close() }
        }
        .task(id: state.open) {
            // A tile that has closed keeps all its posters mounted until they have flown home; then every poster stays
            // mounted, as the row's last one peeks.
            guard state.open == nil else { return }
            try? await Task.sleep(for: TileMotion.unmountDelay)
            if !Task.isCancelled {
                state.finishClosing()
                state.mount(.trending)
            }
        }
    }

    // MARK: The tile

    /// Home's Trending tile without the rail: the carousel, its title block and, open, the close button.
    private func tile(plan: GuideSuggestPlan, isOpen: Bool) -> some View {
        let posters = model.trendingPosters
        let layout = HomeHeaderLayout(width: glow.screenWidth, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        return ZStack(alignment: .topLeading) {
            TileCarousel(
                tile: .trending,
                posters: posters,
                state: state,
                glow: glow,
                contentWidth: plan.width,
                swipeDrive: swipeDrive,
                onOpenTitle: { open(.title($0.media.ref)) },
                closedRow: plan.carouselRow(layout: layout),
                label: "Suggestions",
                height: GuideSuggestPlan.tileHeight,
                // The closed row hangs down behind his box, which is the stage's bottom safe area.
                settlesClosed: false,
                // The title page opens out of the poster that was tapped.
                zoomSource: { poster in zoom.map { (GuideDestination.title(poster.media.ref).id, $0) } }
            )
            .modifier(HeaderTerm(p: isOpen ? 1 : 0, layout: layout))
            closedButtons(plan: plan, posters: posters)
            if isOpen, let id = state.focusID, let title = model.trendingTitle(id: id) {
                TrendingPanel(
                    title: title,
                    detail: detail(for: title),
                    neighbors: [],
                    store: nil,
                    actions: HomeTilesActions(),
                    state: state,
                    titles: posters.map { $0.media.displayTitle }
                )
                .frame(width: plan.width, height: GuideSuggestPlan.tileHeight, alignment: .top)
                .transition(.asymmetric(
                    insertion: .offset(y: 12).combined(with: .opacity)
                        .animation(TileMotion.panelRise(reduceMotion: reduceMotion)),
                    removal: .opacity.animation(.easeOut(duration: 0.077))
                ))
            }
        }
        .frame(width: plan.width, height: GuideSuggestPlan.tileHeight, alignment: .topLeading)
        .overlay(alignment: .topTrailing) {
            if isOpen {
                TileCloseButton(label: "Close the suggestions", action: close)
                    .offset(y: GuideSuggestPlan.trim)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.5).combined(with: .opacity)
                            .animation(TileMotion.closePop(reduceMotion: reduceMotion)),
                        removal: .opacity.animation(.easeOut(duration: 0.077))
                    ))
            }
        }
    }

    /// What the title block says under the name: Home's own line, the title's kind and year ("Movie · 2021"), in the place
    /// Trending puts the friends who logged it.
    private func detail(for title: TrendingTitle) -> TrendingTileDetail {
        let base = TrendingTileModel.detail(for: title)
        let line = GuideHeldCards.caption(for: title.media)
        let note = line.isEmpty ? nil : line
        return TrendingTileDetail(
            title: base.title,
            avatars: [],
            moreCount: 0,
            accessibilityLabel: [base.title, note].compactMap { $0 }.joined(separator: ", "),
            facesLabel: "",
            note: note
        )
    }

    // MARK: Closed

    /// Each poster of the closed row is a button that opens the carousel on it. A swipe along the row opens nothing.
    @ViewBuilder
    private func closedButtons(plan: GuideSuggestPlan, posters: [TilePoster]) -> some View {
        let rest = state.restIndex(.trending)
        let row = plan.row
        ForEach(standingIndexes(rest: rest, count: posters.count, peeks: false), id: \.self) { index in
            let fan = row.fan(index: index, rest: rest, count: posters.count, side: 1, contentWidth: plan.width)
            let poster = posters[index]
            Button { openTile(at: index) } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: fan.width, height: fan.height)
            .position(x: fan.x + fan.width / 2, y: fan.y + fan.height / 2)
            .allowsHitTesting(state.open == nil)
            .accessibilityHidden(state.open != nil)
            .accessibilityLabel(
                [poster.media.displayTitle, notes[poster.id]].compactMap { $0 }.joined(separator: ", ")
            )
            .accessibilityHint("Opens the suggestions")
        }
    }

    /// The posters the closed row shows, in the order of the list, and the one that peeks after them.
    private func standingIndexes(rest: Int, count: Int, peeks: Bool) -> [Int] {
        let shown = TileGeometry.fanSlots(rest: rest, count: count)
        let row = [shown.front, shown.second, shown.third].compactMap { $0 }.filter { $0 >= 0 && $0 < count }.sorted()
        guard peeks, let last = row.last, last + 1 < count else { return row }
        return row + [last + 1]
    }

    // MARK: Opening and closing

    private func openTile(at index: Int) {
        guard state.open == nil, !gate.blocks else { return }
        let rest = min(max(index, 0), max(model.trendingPosters.count - 1, 0))
        openTicks += 1
        // As Home does: the light has to be there for the first poster swiped to, or it goes dark in between.
        HomeGlow.prefetch(HomeGlow.neighbors(of: rest, in: model.trendingPosters.map(\.media)))
        // Every poster is mounted already, so nothing waits to open. Home animates the section's height inside this change;
        // this tile's frame follows the same sweep.
        state.requestOpen(
            .trending, posterCount: model.trendingPosters.count, animation: Self.noFrameAnimation, defersMount: false,
            focusing: rest
        )
    }

    private func close() {
        guard state.open != nil else { return }
        state.requestClose(animation: Self.noFrameAnimation)
    }

    private static let noFrameAnimation = Animation.linear(duration: 0)

    // MARK: The carousel on its line

    /// Keeps the posters from rising and falling with a header that isn't here (see `GuideSuggestPlan.headerTerm`). It runs on
    /// the same progress as the posters, so it moves with them.
    private struct HeaderTerm: ViewModifier, Animatable {
        var p: CGFloat
        let layout: HomeHeaderLayout

        var animatableData: CGFloat {
            get { p }
            set { p = newValue }
        }

        func body(content: Content) -> some View {
            content.offset(y: GuideSuggestPlan.headerTerm(p: p, layout: layout))
        }
    }

    // MARK: His strands

    /// What his strands need to find each poster.
    private var strands: GuideSuggestStrands {
        GuideSuggestStrands(
            state: state, glow: glow,
            lifts: model.trendingPosters.map { (TileGeometry.posterSize.height - TilePosterArt.size(for: $0.media).height) / 2 }
        )
    }
}

/// Where each poster he can see is, read from the carousel as it moves, for his strands to tie to.
@MainActor
private struct GuideSuggestStrands {
    let state: HomeTilesState
    let glow: HomeGlowModel
    /// How far each poster's art sits below the top of its frame.
    let lifts: [CGFloat]

    /// The top of each poster he can see, in the tile's coordinates, at open progress `p`.
    func tops(plan: GuideSuggestPlan, p: CGFloat) -> [(index: Int, point: CGPoint)] {
        let layout = HomeHeaderLayout(width: glow.screenWidth, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        let rest = state.restIndex(.trending)
        // The place the carousel is at, as Home's own strands read it: the fractional offset it writes on every scroll frame.
        let position = CGFloat(state.scrollPosition ?? Double(state.focusIndex ?? rest))
        return plan.strandTops(p: p, position: position, rest: rest, lifts: lifts, swipeOpened: false, layout: layout)
    }
}

/// Tells the stage where each strand ends. It is drawn again on every frame the carousel moves, under a finger or gliding, and
/// on every frame of the tile's own open or close (`p`, which runs on that sweep), so each strand stays on its own poster as
/// Home's do.
private struct GuideSuggestGrips: View, Animatable {
    var p: CGFloat
    let plan: GuideSuggestPlan
    let strands: GuideSuggestStrands
    let id: String
    let closedScale: CGFloat
    let openScale: CGFloat

    var animatableData: CGFloat {
        get { p }
        set { p = newValue }
    }

    var body: some View {
        GeometryReader { proxy in
            // The frame's top edge is the line the posters hang from; the tile is scaled about it.
            let origin = proxy.frame(in: .named(GuideStageSpace.name)).origin
            let drawn = closedScale + (openScale - closedScale) * p
            let tops = strands.tops(plan: plan, p: p)
            let grips = tops.map { top -> GuideGrip in
                let x = origin.x + plan.width / 2 + (top.point.x - plan.anchor.x) * drawn
                let slot = min(max((x - origin.x - plan.width / 2) / (plan.width / 2), -1), 1)
                return GuideGrip(
                    id: "\(id)-\(top.index)",
                    rect: CGRect(x: x - 1, y: origin.y + (top.point.y - plan.anchor.y) * drawn, width: 2, height: 2),
                    shape: .poster(slot: slot)
                )
            }
            Color.clear.preference(key: GuideGripsKey.self, value: grips)
        }
        .frame(width: plan.width, height: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

import SketchedSpine
import SwiftUI

/// The suggestions he holds out: three posters side by side, as wide as the room lets them be, and the next one peeking in
/// when there are more. A tap on one, or a swipe along the row, zooms into the carousel Home's Trending opens into (the
/// same views, poses and haptics), under which stands Home's own line for a title nobody you follow has logged: its kind and
/// year. His reason for each is said by him, in the box. The poster in the middle opens its title. Close, or VoiceOver's
/// escape, goes back to the row, which stands on the poster the carousel ended on. Every poster he can see hangs from its own
/// strand, in the row and in the carousel, and the strands follow the posters as the tile opens and as it is swiped, as Home's
/// do. The light behind it is the front poster's own art (`GuideArtGlow`, set by the stage from `GuideGlowKey`).
struct GuideSuggestView: View {
    let suggestions: [GuideSuggestion]
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: HomeTilesModel
    @State private var state: HomeTilesState
    @State private var glow: HomeGlowModel
    /// Moves the carousel for a swipe from the closed row.
    @State private var swipeDrive = TileSwipeDrive()
    @State private var openTicks = 0
    /// Where his hold is laid out: the row or the open carousel. It changes in the frame his hands are told, and not by
    /// the tile's own animation (see `place(open:)`).
    @State private var placedOpen = false
    /// What the stage was last told about his hold, which is where it is in the stage.
    @State private var told = ToldHold()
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
        // With Reduce Motion nothing glides, so the row hangs where the carousel does and opening moves nothing of his hold.
        let hangsOpen = placedOpen || reduceMotion
        let rest = plan.rest(open: hangsOpen)
        let origin = plan.origin(open: hangsOpen)
        // The poster the open carousel is on, for his line, which follows it.
        let front = isOpen
            ? state.focusID.flatMap { model.trendingTitle(id: $0) }.map {
                GuideCarouselFront(mediaID: "\($0.media.id)", isMoving: state.isCarouselMoving)
            }
            : nil
        ZStack(alignment: .topLeading) {
            if plan.count > 0 {
                // He holds the closed row, then the carousel it opens into by its middle poster's row, so the thing he moves is
                // laid out at the rect his hold has now. The tile is drawn from that same room and overflows it. A move of his
                // hold carries the tile with it, strands and all: the tile changes its place at once and he does the
                // gliding. The place is set on a point with nothing animated on it, and the tile's animations sit under
                // that point: an animation set on the tile itself would carry its place along with it.
                GuideHeld(guide: context.guide, id: id) {
                    Color.clear
                        .frame(width: rest.width, height: rest.height)
                        .overlay(alignment: .topLeading) {
                            Color.clear
                                .frame(width: 0, height: 0)
                                .overlay(alignment: .topLeading) {
                                    tile(plan: plan, isOpen: isOpen)
                                        .frame(width: plan.width, height: GuideSuggestPlan.tileHeight, alignment: .topLeading)
                                        .scaleEffect(
                                            plan.scale(open: isOpen),
                                            anchor: UnitPoint(x: 0.5, y: plan.anchor.y / GuideSuggestPlan.tileHeight)
                                        )
                                        .animation(
                                            TileMotion.openProgress(
                                                swiped: state.swipeOpenedTile != nil, reduceMotion: reduceMotion
                                            ),
                                            value: isOpen
                                        )
                                }
                                .offset(x: origin.x - rest.minX, y: origin.y - rest.minY)
                        }
                }
                .offset(x: rest.minX, y: rest.minY)
                // His strands tie to each poster he can see, and move with the carousel on the tile's own sweep.
                GuideSuggestHoldMarker(
                    p: isOpen ? 1 : 0, plan: plan, strands: strands, id: id, rest: rest, hangsOpen: hangsOpen
                )
                .animation(
                    TileMotion.openProgress(swiped: state.swipeOpenedTile != nil, reduceMotion: reduceMotion), value: isOpen
                )
            }
        }
        .frame(width: context.area.width, height: context.area.height, alignment: .topLeading)
        // The tiles are dark art whatever the phone is set to.
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.impact(weight: .light), trigger: openTicks)
        .preference(key: GuideGlowKey.self, value: state.focusedMedia(model: model) ?? state.frontMedia(.trending, model: model))
        .preference(key: GuideFrontKey.self, value: front)
        .onPreferenceChange(GuideHoldsKey.self) { holds in told.hold = holds.first }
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
                settlesClosed: false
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

    /// Each poster of the closed row is a button that opens the carousel on it, and a swipe along the row opens it too, with
    /// the row following the finger, as Home's does.
    @ViewBuilder
    private func closedButtons(plan: GuideSuggestPlan, posters: [TilePoster]) -> some View {
        let rest = state.restIndex(.trending)
        let row = plan.row
        ForEach(standingIndexes(rest: rest, count: posters.count, peeks: plan.peeks), id: \.self) { index in
            let fan = row.fan(index: index, rest: rest, count: posters.count, side: 1, contentWidth: plan.width)
            let poster = posters[index]
            Button { openTile(at: index) } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(width: fan.width, height: fan.height)
            .position(x: fan.x + fan.width / 2, y: fan.y + fan.height / 2)
            .gesture(TileSidewaysPan(onBegan: beginSwipe, onChanged: moveSwipe, onEnded: endSwipe))
            .allowsHitTesting(state.open == nil || state.swipingTile == .trending)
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
        guard state.open == nil else { return }
        let rest = min(max(index, 0), max(model.trendingPosters.count - 1, 0))
        openTicks += 1
        // As Home does: the light has to be there for the first poster swiped to, or it goes dark in between.
        HomeGlow.prefetch(HomeGlow.neighbors(of: rest, in: model.trendingPosters.map(\.media)))
        place(open: true)
        // Every poster is mounted already, so nothing waits to open. Home animates the section's height inside this change;
        // this tile has none, and its place is his to move.
        state.requestOpen(
            .trending, posterCount: model.trendingPosters.count, animation: Self.noFrameAnimation, defersMount: false,
            focusing: rest
        )
    }

    private func close() {
        guard state.open != nil else { return }
        place(open: false)
        state.requestClose(animation: Self.noFrameAnimation)
    }

    private static let noFrameAnimation = Animation.linear(duration: 0)

    // MARK: Swiping the closed row

    private func beginSwipe() {
        guard state.beginSwipe(.trending) else { return }
        let rest = state.restIndex(.trending)
        swipeDrive.begin(.trending, rest: rest, count: model.trendingPosters.count, state: state)
        openTile(at: rest)
        // A tile that did not open drops the swipe.
        if state.open != .trending { state.cancelSwipe() }
    }

    private func moveSwipe(_ travel: CGFloat) {
        guard state.swipingTile == .trending else { return }
        swipeDrive.move(travel: travel)
    }

    private func endSwipe(_ velocity: CGFloat) {
        guard state.swipingTile == .trending else { return }
        state.endSwipe()
        swipeDrive.release(speed: TileGeometry.swipeSpeed(tile: HomeTileID.trending.index, velocity: velocity))
    }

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

    // MARK: His hold

    /// What the stage was last told about his hold, kept where a change redraws nothing.
    private final class ToldHold {
        var hold: Guide.Hold?
    }

    /// Moves what he holds to the row's place or the carousel's. His hands have to be told in the frame the tile is laid out
    /// at its new place: the stage hands them what the views drew only once they are drawn, which would show the tile at its
    /// new place for a frame, and then where it was, before it glides there. So he is told here, from where the stage last
    /// said the hold is, a frame before the stage would, and the stage's word then agrees with it.
    private func place(open: Bool) {
        let plan = GuideSuggestPlan.make(area: context.area, count: model.trendingPosters.count)
        if let known = told.hold {
            let from = plan.rest(open: placedOpen || reduceMotion)
            let to = plan.rest(open: open || reduceMotion)
            context.guide.hold([Guide.Hold(
                id: known.id,
                rest: CGRect(
                    x: known.rest.minX + to.minX - from.minX, y: known.rest.minY + to.minY - from.minY,
                    width: to.width, height: to.height
                ),
                // Each strand where its poster is now: the posters leave these places as the tile moves.
                grips: strands.grips(plan: plan, p: state.open == nil ? 0 : 1, hangsOpen: open || reduceMotion)
            )])
        }
        // The tile's own animation is its posters' and its words'; where it hangs is not.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { placedOpen = open }
    }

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

    /// Where his strands take hold at open progress `p`, as unit points of the rest his hold hangs at.
    func grips(plan: GuideSuggestPlan, p: CGFloat, hangsOpen: Bool) -> [CGPoint] {
        let layout = HomeHeaderLayout(width: glow.screenWidth, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        let rest = state.restIndex(.trending)
        // The place the carousel is at, as Home's own strands read it: the fractional offset it writes on every scroll frame.
        let position = CGFloat(state.scrollPosition ?? Double(state.focusIndex ?? rest))
        let tops = plan.strandTops(
            p: p, position: position, rest: rest, lifts: lifts, swipeOpened: state.swipeOpenedTile == .trending,
            layout: layout
        )
        return plan.grips(tops: tops, p: p, hangsOpen: hangsOpen)
    }
}

/// Where his strands take hold of the tile. It is drawn again on every frame the carousel moves, under a finger or gliding,
/// and on every frame of the tile's own open or close (`p`, which runs on that sweep), so each strand stays on its own
/// poster as Home's do. It is one hold: he has one tile in his hands, and the posters are held at their tops.
private struct GuideSuggestHoldMarker: View, Animatable {
    var p: CGFloat
    let plan: GuideSuggestPlan
    let strands: GuideSuggestStrands
    let id: String
    let rest: CGRect
    let hangsOpen: Bool

    var animatableData: CGFloat {
        get { p }
        set { p = newValue }
    }

    var body: some View {
        Color.clear
            .frame(width: max(rest.width, 0), height: max(rest.height, 0))
            .guideHold(id, grips: strands.grips(plan: plan, p: p, hangsOpen: hangsOpen), follows: true)
            .position(x: rest.midX, y: rest.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

import SketchedSpine
import SwiftUI

/// The suggestions he holds out: three posters side by side, as Home's Trending row stands them. A tap on one zooms into
/// the carousel Home's Trending opens into (the same views, poses and haptics), holding every suggestion with his reason for
/// each where Trending says who logged it. The poster in the middle opens its title. Close, or VoiceOver's escape, goes
/// back to the row, which stands on the poster the carousel ended on.
struct GuideSuggestView: View {
    let suggestions: [GuideSuggestion]
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: HomeTilesModel
    @State private var state: HomeTilesState
    @State private var glow: HomeGlowModel
    /// Moves the carousel for a swipe from the closed row; the guide's closed row has none, but the carousel is handed one.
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
        let glow = HomeGlowModel()
        // The poses are made for a page with a margin each side of the tiles, which this room has too.
        glow.screenWidth = context.area.width + 2 * HomeDesign.Metric.pageMargin
        _model = State(initialValue: model)
        _state = State(initialValue: state)
        _glow = State(initialValue: glow)
        self.notes = notes
    }

    var body: some View {
        let plan = GuideSuggestPlan.make(area: context.area)
        let isOpen = state.open != nil
        let id = "\(context.turnID)-suggest"
        let count = model.trendingPosters.count
        let row = plan.closedRow(count: count)
        ZStack(alignment: .topLeading) {
            if count > 0 {
                // He holds the closed row, so the thing he moves is laid out at the rect his hold gives; the carousel it
                // opens into is drawn from that same room and overflows it.
                GuideHeld(guide: context.guide, id: id) {
                    Color.clear
                        .frame(width: row.width, height: row.height)
                        .overlay(alignment: .topLeading) {
                            tile(plan: plan, isOpen: isOpen)
                                .frame(width: plan.width, height: GuideSuggestPlan.tileHeight, alignment: .topLeading)
                                .scaleEffect(plan.scale(open: isOpen), anchor: .top)
                                .offset(y: plan.top(open: isOpen) - GuideSuggestPlan.trim * plan.scale(open: isOpen))
                                .animation(TileMotion.openProgress(reduceMotion: reduceMotion), value: isOpen)
                                .frame(width: context.area.width, height: context.area.height, alignment: .topLeading)
                                .offset(x: -row.minX, y: -row.minY)
                        }
                }
                .offset(x: row.minX, y: row.minY)
                holdMarker(plan: plan, isOpen: isOpen, id: id, row: row)
            }
        }
        .frame(width: context.area.width, height: context.area.height, alignment: .topLeading)
        // The tiles are dark art whatever the phone is set to.
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.impact(weight: .light), trigger: openTicks)
        .preference(key: GuideGlowKey.self, value: state.focusedMedia(model: model) ?? state.frontMedia(.trending, model: model))
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) {
            if isOpen { close() }
        }
        .task(id: state.open) {
            // A tile that has closed keeps all its posters mounted until they have flown home.
            guard state.open == nil else { return }
            try? await Task.sleep(for: TileMotion.unmountDelay)
            if !Task.isCancelled { state.finishClosing() }
        }
    }

    // MARK: The tile

    /// Home's Trending tile without the rail: the carousel, its title block and, open, the close button.
    private func tile(plan: GuideSuggestPlan, isOpen: Bool) -> some View {
        let posters = model.trendingPosters
        return ZStack(alignment: .topLeading) {
            TileCarousel(
                tile: .trending,
                posters: posters,
                state: state,
                glow: glow,
                contentWidth: plan.width,
                swipeDrive: swipeDrive,
                onOpenTitle: { open(.title($0.media.ref)) },
                closedRow: .centered(top: GuideSuggestPlan.closedTop),
                label: "Suggestions",
                height: GuideSuggestPlan.tileHeight
            )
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

    /// What the title block says under the name: his reason, in the place Trending puts the friends who logged it.
    private func detail(for title: TrendingTitle) -> TrendingTileDetail {
        let base = TrendingTileModel.detail(for: title)
        let note = notes[title.key]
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

    /// Each poster of the closed row is a button that opens the carousel on it.
    @ViewBuilder
    private func closedButtons(plan: GuideSuggestPlan, posters: [TilePoster]) -> some View {
        let rest = state.restIndex(.trending)
        let row = TileClosedRow.centered(top: GuideSuggestPlan.closedTop)
        ForEach(shownIndexes(rest: rest, count: posters.count), id: \.self) { index in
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

    /// The posters the closed row stands, in the order of the list.
    private func shownIndexes(rest: Int, count: Int) -> [Int] {
        let shown = TileGeometry.fanSlots(rest: rest, count: count)
        return [shown.front, shown.second, shown.third].compactMap { $0 }.filter { $0 >= 0 && $0 < count }.sorted()
    }

    private func openTile(at index: Int) {
        guard state.open == nil else { return }
        let posters = model.trendingPosters
        let rest = min(max(index, 0), max(posters.count - 1, 0))
        openTicks += 1
        if posters.count > TileGeometry.fanMountedCount {
            TilePosterArt.prefetch(posters, at: TileGeometry.openPrefetchIndexes(rest: rest, count: posters.count))
        }
        state.requestOpen(
            .trending,
            posterCount: posters.count,
            animation: TileMotion.frame(closing: false, reduceMotion: reduceMotion),
            defersMount: !reduceMotion,
            focusing: rest
        )
    }

    private func close() {
        state.requestClose(animation: TileMotion.frame(closing: true, reduceMotion: reduceMotion))
    }

    // MARK: His hold

    /// Where his strands take hold: the three posters of the closed row, and the middle poster of the open carousel. It is one
    /// hold, so he keeps hold of it as it opens and closes.
    private func holdMarker(plan: GuideSuggestPlan, isOpen: Bool, id: String, row: CGRect) -> some View {
        let rect: CGRect
        let grips: [CGPoint]
        if isOpen {
            rect = plan.areaRect(plan.middlePoster, open: true)
            grips = [CGPoint(x: 0.5, y: 0)]
        } else {
            rect = row
            let rest = state.restIndex(.trending)
            let count = model.trendingPosters.count
            let closed = TileClosedRow.centered(top: GuideSuggestPlan.closedTop)
            grips = shownIndexes(rest: rest, count: count).map { index in
                let fan = closed.fan(index: index, rest: rest, count: count, side: 1, contentWidth: plan.width)
                let middle = plan.areaRect(CGRect(x: fan.x, y: fan.y, width: fan.width, height: fan.height), open: false).midX
                return CGPoint(x: rect.width > 0 ? (middle - rect.minX) / rect.width : 0.5, y: 0)
            }
        }
        return Color.clear
            .frame(width: max(rect.width, 0), height: max(rect.height, 0))
            .guideHold(id, grips: grips)
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

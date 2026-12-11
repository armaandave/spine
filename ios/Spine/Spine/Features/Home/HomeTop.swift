import SketchedSpine
import SwiftUI

/// The first item of Home's lazy stack, one plain view: the header (your picture, the date and the word with the mark in
/// it), the closed row of two tiles, Up next, the "Friends" row and the states that stand in for the feed (loading,
/// error, empty). The feed's own rows follow it as separate items. Every line that grows out of the mark is drawn over it
/// (`HomeTopLines`) and carried on through the feed by the rows.
///
/// Each part reads what it needs inside its own body (`HomeTopHeader` the profile, `HomeTilesSection` the tiles,
/// `HomeFeedStatus` the feed's state), so a change in one redraws that part and not the others. Nothing here reads the
/// scroll offset but the mark's own pose (`MarkPose`), which holds it at the top of the screen.
struct HomeTop: View {
    let viewModel: HomeViewModel
    // Closures the page rebuilds every time it runs: they say nothing new (`StableInput`).
    @StableInput var actions: HomeTilesActions
    @StableInput var onFindPeople: () -> Void
    @StableInput var onOpenUpNext: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let phase = Phase.resolve(hasProfile: viewModel.profile != nil, error: viewModel.profileErrorMessage)
        VStack(alignment: .leading, spacing: 0) {
            // In front of the rest, so the mark held at the top of the screen stays in front of the row coming up to it.
            HomeTopHeader(viewModel: viewModel)
                .zIndex(1)

            switch phase {
            case let .failed(message):
                HomeInlineState(
                    title: "Could not load home",
                    systemImage: "exclamationmark.triangle",
                    message: message,
                    actionTitle: "Retry"
                ) {
                    Task { await viewModel.reload() }
                }
                .padding(.horizontal, HomeDesign.Metric.pageMargin)
                .frame(minHeight: 360, alignment: .top)
                .transition(.opacity)
            case .content:
                // From the first frame: each part shows its own loading look until its data is in, so nothing is
                // swapped for a copy of itself when the profile arrives.
                Group {
                    HomeTilesSection(
                        model: viewModel.tiles,
                        state: viewModel.tilesState,
                        glow: viewModel.glowModel,
                        actions: actions
                    )
                    .padding(.horizontal, HomeDesign.Metric.pageMargin)
                    HomeUpNextBlock(model: viewModel.upNext, onOpen: onOpenUpNext)
                    HomeFriendsRow(viewModel: viewModel)
                    HomeFeedStatus(viewModel: viewModel, onFindPeople: onFindPeople)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // How tall it is: where the feed's rows take the spine on, which the mark docked over the feed counts from.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if viewModel.glowModel.pageTopHeight != height { viewModel.glowModel.pageTopHeight = height }
        }
        // Behind the whole top (so behind the word and the mark the strands come out of), full width, and never part of
        // its layout.
        .background {
            if case .content = phase {
                HomeTopLines(
                    model: viewModel.tiles, state: viewModel.tilesState, glow: viewModel.glowModel,
                    tint: viewModel.headerTint
                )
            }
        }
        .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: phase)
    }

    /// What the page top shows: the profile's failure, or the page (loading or loaded).
    enum Phase: Equatable {
        case failed(String)
        case content

        static func resolve(hasProfile: Bool, error: String?) -> Phase {
            if let error, !hasProfile { return .failed(error) }
            return .content
        }
    }
}

/// "Friends" at the content's left and, on the same line at the right edge, the faces of the people you follow. It sits
/// under Up next's capsule, or, with no Up next, as far under the closed row as the capsule would be. Its own view, so the
/// page top is not redrawn when Up next arrives.
private struct HomeFriendsRow: View {
    let viewModel: HomeViewModel

    var body: some View {
        let hasUpNext = !viewModel.upNext.items.isEmpty || viewModel.upNext.holdsPlace
        HStack(spacing: 12) {
            Text("Friends")
                .font(HomePlastinate.Display.font(size: HomePlastinate.Text.friendsSize, weight: HomePlastinate.Text.friendsWeight))
                .tracking(HomePlastinate.Text.friendsTracking)
                .foregroundStyle(HomePlastinate.Ink.bone)
                .lineLimit(1)
                .fixedSize()
                .frame(height: HomePlastinate.Text.friendsLine)
                .accessibilityAddTraits(.isHeader)
            HomeFriendsStrip(model: viewModel.friends)
        }
        .padding(.leading, HomeSectionSpec.contentLeft)
        .padding(.trailing, HomeSectionSpec.rightInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, hasUpNext ? HomeSectionSpec.upNextToFriends : HomeSectionSpec.rowToNext)
        // The first post sits under the heading.
        .padding(.bottom, HomeFeedSpec.friendsToFirstPost)
    }
}

/// The numbers of the header that the layout does not hold.
private enum HomeTopSpec {
    /// The title's glow, in the title's color: a tight layer and a wide one.
    static let titleGlowTightOpacity: Double = 0.45
    static let titleGlowWideOpacity: Double = 0.3
}

// MARK: - Header

/// The word "Home" with the Spine mark in it, in the picture's colors. While a tile is open the header is only the mark, risen,
/// grown and centered: "H" and "me" fade out and leave it with the tile's Close button alone at the right (`OpenPose`);
/// they come back as the tile closes. It reads the picture and whether a tile is open, and nothing else.
private struct HomeTopHeader: View {
    let viewModel: HomeViewModel

    /// The title's color from the picture; nil (as before, no glow) until the picture's colors are known.
    @State private var tints = HeaderTints(launch: LaunchPalette.saved())
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LaunchHandoff.self) private var launch: LaunchHandoff?

    private var titleColor: Color { tints.title?.color ?? .white }
    private var hidesLogo: Bool { launch?.hidesHeaderLogo ?? false }

    var body: some View {
        let glow = viewModel.glowModel
        let layout = HomeHeaderLayout(width: glow.screenWidth, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        let open = viewModel.tilesState.open != nil
        let p: CGFloat = open ? 1 : 0
        let wordColor = launch?.heldWordColor ?? titleColor
        ZStack(alignment: .topLeading) {
            // "H", the mark, "me": the word is laid out with a gap where the mark goes, and the mark (the Spine logo, its
            // opening a plain cut-out) is drawn in it, so it reads as the word's "o". At launch the launch screen's
            // logo flies into the mark's place and "H me" slides in beside it (`LaunchHandoff`); until they land the
            // real ones stay hidden under them.
            ScrolledWord(color: wordColor, glow: glow)
                .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: tints)
                .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: launch?.heldWordColor == nil)
                .opacity(hidesLogo ? 0 : 1)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    launch?.headerMoved(word: frame)
                }
                .modifier(HeaderPose(p: p, layout: layout, piece: .word))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Home")
                .accessibilityAddTraits(.isHeader)

            HomeMark(color: wordColor, glow: wordColor)
                .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: tints)
                .frame(width: layout.markRect.width, height: layout.markRect.height)
                .opacity(hidesLogo ? 0 : 1)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    launch?.headerMoved(logo: frame)
                }
                .modifier(MarkPose(p: p, layout: layout, glow: glow))
                // Held at the top of the screen, it is over the page: whatever is under it keeps its taps.
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onChange(of: tints, initial: true) {
            launch?.headerWordColorChanged(titleColor)
        }
        .onChange(of: wordColor, initial: true) {
            viewModel.headerTint.color = wordColor
        }
        // While a tile is open the header keeps only the room of its top row, and the open tile starts under it.
        .modifier(HeaderHeight(p: p, layout: layout))
        .animation(
            TileMotion.openProgress(swiped: viewModel.tilesState.swipeOpenedTile != nil, reduceMotion: reduceMotion),
            value: open
        )
        // Restarts when the picture changes (and drops the old count). The colors are counted once per picture, off
        // the main thread; the title keeps the color it has until the new one is known, then fades to it.
        .task(id: tintSource) {
            await updateTitleTint(for: tintSource)
        }
    }

    /// Where the header's colors come from: the poster a tile's carousel is on while one is open, counted the same way
    /// as the picture and checked against the glow behind the header; else the picture.
    private var tintSource: TintSource? {
        let glow = viewModel.glowModel
        // While a tile is open (not while it is still closing): the word's colors cross back to the picture's as it closes.
        if glow.isOpen, let poster = glow.focused?.displayPosterURL, let url = URL(string: poster) {
            return TintSource(colors: url, glow: glow.activeURL, isPicture: false)
        }
        return (viewModel.topArt.art?.backdrop).map { TintSource(colors: $0, glow: nil, isPicture: true) }
    }

    private func updateTitleTint(for source: TintSource?) async {
        guard let source else {
            tints = HeaderTints()
            return
        }
        let store = PosterPaletteStore.homePicture
        let glowStore = PosterPaletteStore.homeGlow
        // Already counted: the colors are set at once (they still fade in from white after the first frame).
        if let known = store.known(server: nil, url: source.colors),
           source.glow == nil || glowStore.known(server: nil, url: source.glow) != nil {
            tints = HeaderTints(swatches: known, glow: glowStore.known(server: nil, url: source.glow))
            rememberForLaunch(known, from: source)
            return
        }
        // Not counted yet: the header keeps the color it has (the picture's, or the poster the tile was on) until the
        // count lands, then fades straight to the new one, so the word never flashes white.
        async let counted = store.swatches(server: nil, url: source.colors)
        async let glow = glowStore.swatches(server: nil, url: source.glow)
        let (swatches, glowSwatches) = await (counted, glow)
        guard !Task.isCancelled else { return }
        tints = swatches.map { HeaderTints(swatches: $0, glow: glowSwatches) } ?? HeaderTints()
        rememberForLaunch(swatches, from: source)
    }

    /// The picture's colors at rest (not an open tile's poster) are what the next launch fills with. Kept while the
    /// picture is loading or missing; a picture that is all shadow leaves the launch pale rose.
    private func rememberForLaunch(_ swatches: [PosterSwatch]?, from source: TintSource) {
        guard source.isPicture, let swatches else { return }
        LaunchPalette.remember(LaunchPalette(swatches: swatches))
    }
}

/// Where a piece of the header is at open progress `p` (`OpenPose.header`): the mark rises, grows and centers, and "H" and
/// "me" only fade out, each in its own place (and come back as the letters return around the mark). Its animated data is
/// `p`, so the pieces move together on the one animation of an open or a close.
private struct HeaderPose: ViewModifier, Animatable {
    enum Piece { case word, mark }

    var p: CGFloat
    let layout: HomeHeaderLayout
    let piece: Piece
    /// Where the mark is held as the page scrolls (`MarkLock`), if it is.
    var lock: MarkLock.Pose?

    var animatableData: CGFloat {
        get { p }
        set { p = newValue }
    }

    func body(content: Content) -> some View {
        let scale: CGFloat
        let origin: CGPoint
        let opacity: Double
        var tilt: CGFloat = 0
        switch piece {
        case .mark:
            let header = OpenPose.header(p: p, layout: layout, lock: lock)
            scale = header.scale
            origin = header.markRect.origin
            // Docked over the feed, the screen draws it (`HomeHeldMark`); an open tile's mark is always here.
            opacity = Double(OpenPose.lerp(lock?.headerOpacity ?? 1, 1, OpenPose.headerProgress(p)))
            // Turned as it rides the bend, upright again as a tile opens.
            tilt = (lock?.tilt ?? 0) * (1 - OpenPose.headerProgress(p))
        case .word:
            scale = 1
            origin = CGPoint(x: layout.hLeft, y: layout.wordTop)
            opacity = OpenPose.headingOpacity(p)
        }
        return content
            .rotationEffect(.radians(tilt), anchor: layout.tailAnchor)
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: origin.x, y: origin.y)
            .opacity(opacity)
    }
}

/// The mark's pose (`HeaderPose`) with the page scrolled: once its tail nears the top of the screen it stays there, smaller
/// and in the middle, then rides the spine's bend to the left edge, where the screen takes it over (`MarkLock`,
/// `HomeHeldMark`). Only this reads the scroll offset, so a scroll moves the mark and redraws nothing else of the header.
/// Under Reduce Motion it scrolls away with the word.
private struct MarkPose: ViewModifier {
    let p: CGFloat
    let layout: HomeHeaderLayout
    let glow: HomeGlowModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let lock = reduceMotion ? nil : MarkLock.pose(scroll: glow.scrollOffset, layout: layout)
        content.modifier(HeaderPose(p: p, layout: layout, piece: .mark, lock: lock))
    }
}

/// The word with its letters where the scroll has them: drawn into the mark as it settles at the top (`MarkLock.letters`).
/// Only this reads the scroll offset, so a scroll redraws the two letters and nothing else of the header. Under Reduce
/// Motion the word scrolls away whole.
private struct ScrolledWord: View {
    let color: Color
    let glow: HomeGlowModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = HomeHeaderLayout(width: glow.screenWidth, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        let letters = reduceMotion
            ? (h: MarkLock.Letter(), me: MarkLock.Letter())
            : MarkLock.letters(scroll: glow.scrollOffset, layout: layout)
        HomeTitleWord(color: color, markWidth: HomeHeaderLayout.markWidth, h: letters.h, me: letters.me)
    }
}

/// The header's room: down to the closed row, and only down to the open tile's start while one is open.
private struct HeaderHeight: ViewModifier, Animatable {
    var p: CGFloat
    let layout: HomeHeaderLayout

    var animatableData: CGFloat {
        get { p }
        set { p = newValue }
    }

    func body(content: Content) -> some View {
        content.frame(height: OpenPose.header(p: p, layout: layout).height, alignment: .top)
    }
}

/// "H" and "me" in the display font in the word's color, with a soft glow in the same color: a tight one and a wide one,
/// faint. Between them is room for the Spine mark (`markWidth` and a point on each side), which the header draws there.
/// The header shows it, and the launch animation slides in a picture of it (`image`) beside the logo before handing
/// over to the header's own.
struct HomeTitleWord: View {
    let color: Color
    /// The width of the gap the mark fills, between the two pieces.
    var markWidth: CGFloat
    /// Where each piece is drawn, from its place in the word: as the page scrolls they are drawn into the mark.
    var h = MarkLock.Letter()
    var me = MarkLock.Letter()

    private static let size = HomePlastinate.Text.wordSize

    var body: some View {
        HStack(spacing: 0) {
            piece("H")
                .frame(width: HomeHeaderLayout.hBoxWidth, alignment: .trailing)
                .modifier(LetterPose(letter: h))
            Color.clear
                .frame(width: HomeHeaderLayout.wordGap + markWidth + HomeHeaderLayout.wordGap)
            piece("me")
                .modifier(LetterPose(letter: me))
        }
        .frame(height: Self.size)
        .fixedSize()
        .shadow(color: color.opacity(HomeTopSpec.titleGlowTightOpacity), radius: 6)
        .shadow(color: color.opacity(HomeTopSpec.titleGlowWideOpacity), radius: 16)
    }

    private func piece(_ text: String) -> some View {
        Text(text)
            .font(HomePlastinate.Display.font(size: Self.size))
            .tracking(HomePlastinate.Text.wordTracking)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
            .frame(height: Self.size)
    }

    /// Room around the word for its glow, in the picture.
    static let glowRoom: CGFloat = 32

    /// The word as a picture, `glowRoom` bigger on every side, centered where the word is.
    static func image(color: Color, scale: CGFloat) -> UIImage? {
        let renderer = ImageRenderer(
            content: HomeTitleWord(color: color, markWidth: HomeHeaderLayout.markWidth)
                .padding(glowRoom)
                .environment(\.legibilityWeight, UIAccessibility.isBoldTextEnabled ? .bold : .regular)
        )
        renderer.scale = scale
        renderer.isOpaque = false
        return renderer.uiImage
    }
}

/// A piece of the word where `MarkLock.letters` has it: blurred at its own size, then scaled about its middle and moved.
/// The blur is there only while the letter is being drawn in (Home's one live blur, `HomeSourceGuardrailTests`): not
/// before, and not once it has faded out.
private struct LetterPose: ViewModifier {
    let letter: MarkLock.Letter

    func body(content: Content) -> some View {
        Group {
            if letter.blur > 0, letter.opacity > 0 {
                content.blur(radius: letter.blur)
            } else {
                content
            }
        }
        .scaleEffect(letter.scale)
            .offset(letter.offset)
            .opacity(letter.opacity)
    }
}

/// The Spine mark in the word's color with the word's glow. Its opening is a plain cut-out (even-odd fill).
private struct HomeMark: View {
    let color: Color
    /// The glow's color: the word's, even while the mark itself is milk.
    let glow: Color

    var body: some View {
        HomeMarkShape()
            .fill(color, style: FillStyle(eoFill: true))
            .shadow(color: glow.opacity(HomeTopSpec.titleGlowTightOpacity), radius: 6)
            .shadow(color: glow.opacity(HomeTopSpec.titleGlowWideOpacity), radius: 16)
    }
}

/// The mark docked over the feed (`MarkLock`): once it has ridden the spine's bend to the left edge, the page top it was
/// drawn in scrolls away, so the screen holds it there, over the straight stretch of the spine, for as far as the page goes,
/// and draws the spine it takes in down to where the page's own drawing of it starts (`MarkLock.dockedCut`). The header
/// hides its own as this shows it, on the same scroll, in the same place. Nothing while it isn't docked, while a tile is
/// open, or under Reduce Motion. Over the page, it takes no taps.
struct HomeHeldMark: View {
    let glow: HomeGlowModel
    let tint: HomeHeaderTintModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = HomeHeaderLayout(width: glow.screenWidth, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        ZStack(alignment: .topLeading) {
            if !reduceMotion, !glow.isOpen, let pose = MarkLock.pose(scroll: glow.scrollOffset, layout: layout), pose.docked {
                HeldSpine(glow: glow, layout: layout, color: tint.color)
                let box = pose.markRect(layout: layout)
                HomeMark(color: tint.color, glow: tint.color)
                    .frame(width: layout.markRect.width, height: layout.markRect.height)
                    .rotationEffect(.radians(pose.tilt), anchor: layout.tailAnchor)
                    .scaleEffect(pose.scale, anchor: .topLeading)
                    .offset(x: box.minX, y: box.minY - glow.scrollOffset + layout.topInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private extension HomeHeaderLayout {
    /// The tail's point as a share of the mark's box: what the mark turns about as it rides the bend (`MarkLock.tilt`).
    var tailAnchor: UnitPoint {
        UnitPoint(x: (tail.x - markRect.minX) / markRect.width, y: (tail.y - markRect.minY) / markRect.height)
    }
}

/// The spine a docked mark takes in (`HomeSpine.edge`), from its tail's tip down to the cut, drawn where the page has it:
/// the only part of Home that reads how far the page has scrolled all the way down the feed.
private struct HeldSpine: View {
    let glow: HomeGlowModel
    let layout: HomeHeaderLayout
    let color: Color

    var body: some View {
        let tip = MarkLock.dockedTip(layout: layout)
        let cut = MarkLock.dockedCut(layout: layout) - tip
        let intake = MarkLock.intake(markScale: MarkLock.feedScale)
        let rest = HomeSpineTop.rest(layout: layout, height: glow.pageTopHeight)
        // The arc of the page top's line at rest where the tip is: the line runs straight down the left edge past its bend.
        let tipPage = tip - layout.topInset + glow.pageScroll
        let arc = rest.line.bendEnd + tipPage - HomeSectionSpec.bendEnd(rowTop: layout.rowTop)
        let layers = HomeSpine.edge(envelope: rest.envelope, tip: arc, zone: intake.zone, cut: cut).layers.map {
            HomeSpineTop.Layer(path: Path($0.path), width: $0.width, opacity: Double($0.opacity))
        }
        Canvas { context, _ in
            var drawing = context
            drawing.translateBy(x: HomeSectionSpec.cordX, y: tip)
            HomeStrand.strokeSpine(
                layers, from: CGPoint(x: 0, y: -intake.tip), ivoryAt: intake.zone, clipBelow: cut, tint: color, in: &drawing
            )
        }
    }
}

/// The image the header's colors are counted from, and the glow image behind the header they must stand out from
/// (nil at rest, where the picture is darkened under the header).
private struct TintSource: Hashable {
    let colors: URL
    let glow: URL?
    /// Home's picture at rest, not an open tile's poster: its colors are what the next launch fills with.
    let isPicture: Bool
}

/// The header's color from the picture: the title takes its most common real color.
private struct HeaderTints: Equatable {
    var title: MeterTint.RGB?

    init() {}

    /// The title's color from the last launch's palette, before this launch's count.
    init(launch: LaunchPalette?) {
        title = launch?.headerGlow
    }

    init(swatches: [PosterSwatch], glow: [PosterSwatch]? = nil) {
        title = HomeTitleTint.color(from: swatches, against: glow)
    }
}

// MARK: - Feed status

/// What stands in for the feed's rows when there are none: its skeleton, its error, or why it is empty. It reads the
/// feed's state, so the page top above it is not redrawn when the feed changes. The cord keeps running past it (it is
/// drawn over the whole top).
struct HomeFeedStatus: View {
    let viewModel: HomeViewModel
    let onFindPeople: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Four quiet posts fill about the room the first real ones take.
    private static let skeletonRows = 4

    var body: some View {
        let feed = viewModel.feed
        let isEmpty = feed.items.isEmpty
        let state = Face.resolve(
            isLoading: feed.isLoadingInitial,
            isEmpty: isEmpty,
            error: feed.errorMessage,
            following: viewModel.profile?.counts.following ?? 0
        )
        Group {
            switch state {
            case .none:
                EmptyView()
            case .loading:
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(0 ..< Self.skeletonRows, id: \.self) { _ in
                        FeedPostSkeleton()
                    }
                }
                .transition(.opacity)
            case let .failed(message):
                HomeFeedMessage(
                    title: "Could not load activity",
                    message: message,
                    actionTitle: "Retry"
                ) {
                    Task { await viewModel.loadActivity() }
                }
                .transition(.opacity)
            case .followNobody:
                HomeFeedMessage(
                    title: "Follow people you know",
                    message: "What they log and watch will appear here.",
                    actionTitle: "Find People",
                    action: onFindPeople
                )
                .transition(.opacity)
            case .quiet:
                HomeFeedMessage(
                    title: "No activity yet",
                    message: "Logs and progress from people you follow will appear here."
                )
                .transition(.opacity)
            }
        }
        .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: state)
    }

    enum Face: Equatable {
        /// There are rows, which draw themselves.
        case none
        case loading
        case failed(String)
        case followNobody
        case quiet

        static func resolve(isLoading: Bool, isEmpty: Bool, error: String?, following: Int) -> Face {
            guard isEmpty else { return .none }
            if isLoading { return .loading }
            if let error { return .failed(error) }
            return following == 0 ? .followNobody : .quiet
        }
    }
}

// MARK: - Pieces

/// A message in the feed's place: a small heading, the words under it and, when there is something to do, one
/// outlined button, all at the feed's left edge (the cord runs past it on the left).
private struct HomeFeedMessage: View {
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(HomePlastinate.Ink.bone)
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(HomePlastinate.Ink.ink2)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(HomePlastinate.Ink.bone)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .overlay { Capsule().strokeBorder(HomePlastinate.Ink.ink3, lineWidth: 0.75) }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 5)
            }
        }
        .padding(.leading, HomeSectionSpec.contentLeft)
        .padding(.trailing, HomeSectionSpec.rightInset)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dynamicTypeSize(...HomeDesign.Text.maxCategory)
    }
}

struct HomeInlineState: View {
    let title: String
    let systemImage: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white.opacity(0.56))
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)

                Text(message)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.52))

                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(.top, 2)
                }
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
    }
}

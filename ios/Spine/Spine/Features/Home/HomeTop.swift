import SwiftUI

/// The first item of Home's lazy stack, one plain view: the header (your picture, the date and the word with the mark in
/// it), the closed row of two tiles, Up next, the "Friends" row and the states that stand in for the feed (loading,
/// error, empty). The feed's own rows follow it as separate items. Every line that grows out of the mark is drawn over it
/// (`HomeTopLines`) and carried on through the feed by the rows.
///
/// Each part reads what it needs inside its own body (`HomeTopHeader` the profile, `HomeTilesSection` the tiles,
/// `HomeFeedStatus` the feed's state), so a change in one redraws that part and not the others. Nothing here reads the
/// scroll offset.
struct HomeTop: View {
    let viewModel: HomeViewModel
    // Closures the page rebuilds every time it runs: they say nothing new (`StableInput`).
    @StableInput var actions: HomeTilesActions
    @StableInput var onOpenProfile: () -> Void
    @StableInput var onFindPeople: () -> Void
    @StableInput var onOpenUpNext: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let phase = Phase.resolve(hasProfile: viewModel.profile != nil, error: viewModel.profileErrorMessage)
        VStack(alignment: .leading, spacing: 0) {
            HomeTopHeader(viewModel: viewModel, onOpenProfile: onOpenProfile)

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
        // The first day's label sits under the heading.
        .padding(.bottom, HomeFeedSpec.friendsToFirstDay)
    }
}

/// The numbers of the header that the layout does not hold.
private enum HomeTopSpec {
    static let dateFont = Font.system(size: 13, weight: .semibold)
    /// The title's glow, in the title's color: a tight layer and a wide one.
    static let titleGlowTightOpacity: Double = 0.45
    static let titleGlowWideOpacity: Double = 0.3
    /// The date's glow, the same strength, its reach scaled to the smaller text.
    static let dateGlowTightRadius: CGFloat = 3
    static let dateGlowWideRadius: CGFloat = 8
    /// The mock's placeholder for an avatar with no picture.
    static let avatarDisc = Color(red: 0xED / 255, green: 0xED / 255, blue: 0xED / 255)
}

// MARK: - Header

/// Your picture and the day's date over the word "Home" with the Spine mark in it, all in the picture's colors. The
/// profile picture is 10 pt above the date and opens your profile. While a tile is open the word rises and shrinks to the
/// page's top left with the date left-aligned above it, and the picture fades out, leaving the tile's Close button alone
/// at the right (`OpenPose`); they all come back as the tile closes. It reads the profile, the picture and whether a tile is open, and
/// nothing else.
private struct HomeTopHeader: View {
    let viewModel: HomeViewModel
    let onOpenProfile: () -> Void

    /// The date line is worked out when the header appears and again when the day changes under it.
    @State private var today = Date()
    /// The title's and the date's colors from the picture; nil (as before, no glow) until the picture's colors are known.
    @State private var tints = HeaderTints(launch: LaunchPalette.saved())
    /// The date's width, for moving it from the middle to the page's margin.
    @State private var dateWidth: CGFloat = 0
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
            Button(action: onOpenProfile) {
                HomeAvatar(profile: viewModel.profile, size: HomeHeaderLayout.avatarSize)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Profile")
            .allowsHitTesting(!open)
            .accessibilityHidden(open)
            .modifier(HeaderPose(p: p, layout: layout, piece: .avatar, dateWidth: dateWidth))

            Text(today.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                .font(HomeTopSpec.dateFont)
                .foregroundStyle(tints.date?.color ?? .white.opacity(0.84))
                // The same glow as the title's, in the date's own color (the picture's second one).
                .shadow(
                    color: (tints.date?.color ?? .white).opacity(HomeTopSpec.titleGlowTightOpacity),
                    radius: HomeTopSpec.dateGlowTightRadius
                )
                .shadow(
                    color: (tints.date?.color ?? .white).opacity(HomeTopSpec.titleGlowWideOpacity),
                    radius: HomeTopSpec.dateGlowWideRadius
                )
                .lineLimit(1)
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { dateWidth = $0 }
                .frame(width: layout.width, height: HomeHeaderLayout.dateLine, alignment: .center)
                .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: tints)
                .modifier(HeaderPose(p: p, layout: layout, piece: .date, dateWidth: dateWidth))
                .dynamicTypeSize(...HomeDesign.Text.maxCategory)
                .accessibilityHidden(true)

            // "H", the mark, "me": the word is laid out with a gap where the mark goes, and the mark (the Spine logo, its
            // opening a plain cut-out) is drawn in it, so it reads as the word's "o". At launch the launch screen's
            // logo flies into the mark's place and "H me" slides in beside it (`LaunchHandoff`); until they land the
            // real ones stay hidden under them.
            HomeTitleWord(color: wordColor, markWidth: HomeHeaderLayout.markWidth)
                .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: tints)
                .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: launch?.heldWordColor == nil)
                .opacity(hidesLogo ? 0 : 1)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    launch?.headerMoved(word: frame)
                }
                .modifier(HeaderPose(p: p, layout: layout, piece: .word, dateWidth: dateWidth))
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
                .modifier(HeaderPose(p: p, layout: layout, piece: .mark, dateWidth: dateWidth))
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
        .animation(TileMotion.openProgress(reduceMotion: reduceMotion), value: open)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            today = Date()
        }
        // Restarts when the picture changes (and drops the old count). The colors are counted once per picture, off
        // the main thread; the title is white until the new color is known, then fades to it.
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
        // Not counted yet: a tile's poster has no colors of the picture's, so the header goes back to white first. The
        // picture's own colors are kept as they are (the last launch's, from the first frame) until the count lands,
        // so the word never flashes white.
        if !source.isPicture { tints = HeaderTints() }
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

/// Where a piece of the header is at open progress `p` (`OpenPose.header`): the word and the mark scale about the word's top
/// left and travel with it to the page's top left, the date travels there too (from the middle to the margin), and the
/// picture only fades out, in place. Its animated data is `p`, so the pieces move together on the one animation of an
/// open or a close.
private struct HeaderPose: ViewModifier, Animatable {
    enum Piece { case avatar, date, word, mark }

    var p: CGFloat
    let layout: HomeHeaderLayout
    let piece: Piece
    let dateWidth: CGFloat

    var animatableData: CGFloat {
        get { p }
        set { p = newValue }
    }

    func body(content: Content) -> some View {
        let header = OpenPose.header(p: p, layout: layout)
        let scale: CGFloat
        let origin: CGPoint
        var opacity = 1.0
        switch piece {
        case .avatar:
            scale = 1
            origin = CGPoint(x: layout.avatarLeft, y: layout.avatarTop)
            opacity = OpenPose.headingOpacity(p)
        case .date:
            scale = 1
            // Centered in the page's width at rest, and left at the margin once open.
            let restLeft = (layout.width - dateWidth) / 2
            origin = CGPoint(
                x: dateWidth > 0 ? OpenPose.lerp(0, OpenPose.wordLeft - restLeft, header.along) : 0, y: header.dateTop
            )
        case .word:
            scale = header.scale
            origin = OpenPose.mapped(CGPoint(x: layout.hLeft, y: layout.wordTop), header: header, layout: layout)
        case .mark:
            scale = header.scale
            origin = OpenPose.mapped(layout.markRect.origin, header: header, layout: layout)
        }
        return content
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: origin.x, y: origin.y)
            .opacity(opacity)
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

    private static let size = HomePlastinate.Text.wordSize

    var body: some View {
        HStack(spacing: 0) {
            piece("H")
                .frame(width: HomeHeaderLayout.hBoxWidth, alignment: .trailing)
            Color.clear
                .frame(width: HomeHeaderLayout.wordGap + markWidth + HomeHeaderLayout.wordGap)
            piece("me")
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

/// The image the header's colors are counted from, and the glow image behind the header they must stand out from
/// (nil at rest, where the picture is darkened under the header).
private struct TintSource: Hashable {
    let colors: URL
    let glow: URL?
    /// Home's picture at rest, not an open tile's poster: its colors are what the next launch fills with.
    let isPicture: Bool
}

/// The header's colors from the picture: the title takes its most common real color, the date the next one.
private struct HeaderTints: Equatable {
    var title: MeterTint.RGB?
    var date: MeterTint.RGB?

    init() {}

    /// The title's color from the last launch's palette, before this launch's count; no date color until it lands.
    init(launch: LaunchPalette?) {
        title = launch?.headerGlow
    }

    init(swatches: [PosterSwatch], glow: [PosterSwatch]? = nil) {
        title = HomeTitleTint.color(from: swatches, against: glow)
        date = HomeTitleTint.dateColor(from: swatches, against: glow)
    }
}

/// The signed-in person's picture (44 pt unless told otherwise), decoded at that size; their initial on a light disc without one.
struct HomeAvatar: View {
    let profile: UserProfile?
    var size: CGFloat = 44

    var body: some View {
        SpineAsyncImage(
            url: URL(string: profile?.avatarUrl ?? ""),
            thumbnailSize: CGSize(width: size, height: size)
        ) { phase in
            if case let .success(image) = phase {
                image
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    HomeTopSpec.avatarDisc
                    Text(FeedAvatar.initial(of: profile?.username ?? ""))
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundStyle(HomeDesign.Palette.avatarInk)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .shadow(color: .black.opacity(0.3), radius: 9, y: 6)
        .accessibilityHidden(true)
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

/// A message in the feed's place: a day word's size of heading, the words under it and, when there is something to do, one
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

import SwiftUI

/// One post of Home's feed: the post's rail (`FeedPostRail`) with the spine's branch running to it from the cord. Two or
/// three hairlines run from the cord on the left edge to the poster (`FeedBranch`).
///
/// Everything it draws is decided by `FeedCardModel` and the row's layout, so a row is cheap to re-evaluate and skips
/// drawing when they are equal (`.equatable()` at the call site). Positions are paddings from the design's numbers, never
/// measured. No row uses a live shadow, blur or material.
struct FeedPostRow: View, Equatable {
    let model: FeedCardModel
    let layout: FeedPostLayout
    /// The row's whole height, the spacing under it included: the spine runs through all of it.
    let rowHeight: CGFloat
    /// Where the row starts under the page top's bottom edge, which the spine carries on from.
    let cordTop: CGFloat
    /// The feed ends with this row, so the spine does too.
    let cordEnds: Bool
    /// Takes the item's id, so the tap resolves the current row at tap time and never opens stale data.
    let onOpen: (Int) -> Void

    init(
        model: FeedCardModel, layout: FeedPostLayout, rowHeight: CGFloat, cordTop: CGFloat = 0, cordEnds: Bool = false,
        onOpen: @escaping (Int) -> Void
    ) {
        self.model = model
        self.layout = layout
        self.rowHeight = rowHeight
        self.cordTop = cordTop
        self.cordEnds = cordEnds
        self.onOpen = onOpen
    }

    static func == (lhs: FeedPostRow, rhs: FeedPostRow) -> Bool {
        lhs.model == rhs.model && lhs.layout == rhs.layout && lhs.rowHeight == rhs.rowHeight && lhs.cordTop == rhs.cordTop
            && lhs.cordEnds == rhs.cordEnds
    }

    var body: some View {
        let _ = PerfCounters.bump(.feedCardBody)
        let padY = HomeFeedSpec.railPaddingY
        // The branch runs from the cord to the rail's left edge at the poster's vertical middle. With only about 14 pt to
        // travel, the lines' landing spread is based on 30 pt, not the poster's height, so they don't read as an "x".
        let startX = FeedBranch.startX
        let endX = HomeFeedSpec.railLeft
        let branch = FeedBranch.lines(
            id: model.id, title: model.title, centerY: padY + layout.posterSize.height / 2,
            posterHeight: endX - startX < 20 ? 30 : layout.posterSize.height, startX: startX, endX: endX
        )
        ZStack(alignment: .topLeading) {
            // The spine through this row, and the post's branch to its rail.
            FeedRowLines(top: cordTop, height: rowHeight, ends: cordEnds, branch: branch)
            FeedPostRail(model: model, layout: layout, onOpen: onOpen)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: rowHeight, alignment: .top)
        .onAppear { PerfCounters.bump(.feedCardAppear) }
    }
}

// MARK: - Rail

/// A post's glass rail, in the Plastinate look: no card and no blurred art. A poster at the content's left, exactly as
/// tall as the text column beside it: the friend's picture, name and day in the author line with the like and comment
/// counts after them, the title (and its tag), the marks line (stars, heart, rewatch, a day's amount, status pills), the
/// review or the spoiler chip or a quiet line, and the meter. The whole rail is one button that opens the post.
///
/// Home draws it inside `FeedPostRow`, with the cord's branch running to it. A rail that stands alone (the AI tab's)
/// takes its own insets: its layout is made with `FeedPostLayout.make(for:width:railLeft:railRight:)` for the width it
/// has, and may be taller than its words, which then stand in the middle beside the poster (`minimumArtHeight`).
struct FeedPostRail: View {
    /// What the line above the title says.
    enum Header: Equatable {
        /// The author's picture, name and day with the counts after them. Tapping the picture, name or day opens the
        /// person's profile.
        case author
        /// Plain words in the author line's place and look, part of the rail's own button: the day, or a title's kind
        /// and year.
        case caption(String)
    }

    let model: FeedCardModel
    let layout: FeedPostLayout
    var header: Header = .author
    /// How many times the person has finished the title: Stats' own pill, set to the marks line's size, stands in the
    /// line where the rewatch mark would. Nil leaves the line as the model says it.
    var rewatchTimes: Int?
    /// A change that gets saved while the rail is showing: the part of the bar it lights fades in, and the check that
    /// ends the line pops in. Home's rails never change like this, so they leave it off.
    var animatesSaving = false
    /// Set only on the rails the AI tab holds; nil on Home's, which draw as they always did.
    var held: HeldLook?
    /// Takes the item's id, so the tap resolves the current row at tap time and never opens stale data.
    let onOpen: (Int) -> Void

    /// How a rail the AI tab holds differs from a feed's.
    struct HeldLook: Equatable {
        /// A change that waits for the green check is drawn nearly colourless. When it is saved the colour comes in from the
        /// poster down, over about a third of a second, and the stars land one after the other.
        var isPale = false
        /// A poster he picked is on its way to this rail's poster place: the rail's own stays clear until it has landed.
        var hidesPoster = false
        /// A day's progress says up to where it has taken them ("7/13") after its amount.
        var showsWhere = true
    }

    /// The poster colors counted on this phone, with the poster they belong to. It starts as what the shared store
    /// already knows, so a row scrolled back in has its bar's colors on its first frame; a count that finishes later
    /// fades them in.
    @State private var counted: CountedColors?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    /// Colors counted for one poster.
    private struct CountedColors {
        let url: URL
        let swatches: [PosterSwatch]
    }

    private let ink = ArtInk.dark

    init(
        model: FeedCardModel, layout: FeedPostLayout, header: Header = .author, rewatchTimes: Int? = nil,
        animatesSaving: Bool = false, held: HeldLook? = nil, onOpen: @escaping (Int) -> Void
    ) {
        self.model = model
        self.layout = layout
        self.header = header
        self.rewatchTimes = rewatchTimes
        self.animatesSaving = animatesSaving
        self.held = held
        self.onOpen = onOpen
        _counted = State(initialValue: Self.knownColors(for: model))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            rail
            if case .author = header {
                FeedPostAuthor(
                    username: model.username, avatarURL: model.avatarURL, dayLabel: model.dayLabel,
                    engagement: model.engagement
                )
                .padding(.top, HomeFeedSpec.railPaddingY + layout.textInset)
                .padding(.leading, layout.textLeft)
                .padding(.trailing, layout.railRight + HomeFeedSpec.railPadding)
            }
        }
        .dynamicTypeSize(...HomeDesign.Text.maxCategory)
        // Counts the poster's colors for the bar once, off the main thread, at low priority, and only for a row that
        // has a bar. The shared store counts a poster once however many rows ask, and the prefetcher usually has.
        .task(id: FeedMeterColors.countURL(for: model), priority: .utility) { await countColors() }
    }

    // MARK: Rail

    /// The post's glass rail, everything but the author line: one button that opens the post.
    private var rail: some View {
        let pad = HomeFeedSpec.railPadding
        let padY = HomeFeedSpec.railPaddingY
        return Button { onOpen(model.id) } label: {
            ZStack(alignment: .topLeading) {
                FeedPostPoster(art: model.art, title: model.title, holdMedia: model.holdMedia, size: layout.posterSize)
                    .modifier(PaleLook(look: held, delay: 0))
                    .modifier(PosterLanding(look: held))
                    .padding(.leading, pad)
                    .padding(.top, padY)
                textColumn
                    .padding(.leading, layout.textLeft - layout.railLeft)
                    .padding(.top, padY + layout.textInset)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: layout.height, alignment: .top)
            // A whisper of the poster's colours on the glass, as the round 6 board draws it.
            .background {
                ZStack {
                    GlassRailSurface()
                    GlassRailWhisper(art: model.art)
                        .modifier(PaleLook(look: held, delay: 0))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: HomeFeedSpec.railRadius, style: .continuous))
        }
        .buttonStyle(GlassRailPressStyle())
        .padding(.leading, layout.railLeft)
        .padding(.trailing, layout.railRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityText(for: model))
        .accessibilityHint(model.accessibilityHint)
        .accessibilityAddTraits(.isButton)
    }

    /// How a check arrives: a saved change's pops in, unless motion is reduced; anywhere else it fades, as a view always
    /// does.
    private var checkArrival: AnyTransition {
        animatesSaving && !reduceMotion ? .scale(scale: 0.3).combined(with: .opacity) : .opacity
    }

    /// The presenter's words, then where the meter stands.
    static func accessibilityText(for model: FeedCardModel) -> String {
        [model.accessibilityLabel, model.meter?.accessibilityLabel]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerLine
            titleText
                .padding(.top, HomeFeedSpec.titleTop)
            if layout.hasMarks, let headline = model.headline {
                marksRow(headline)
                    .padding(.top, HomeFeedSpec.marksTop)
            }
            ForEach(Array(layout.details.enumerated()), id: \.offset) { index, detail in
                detailRow(detail)
                    .padding(.top, index == 0 ? HomeFeedSpec.detailsTop : HomeFeedSpec.detailsGap)
            }
            if let meter = model.meter {
                meterView(meter)
                    .modifier(PaleLook(look: held, delay: PaleLook.step * 2))
                    .padding(.top, HomeFeedSpec.meterTop)
            }
        }
        .frame(width: layout.textWidth, alignment: .topLeading)
    }

    /// The line above the title: the author's own is drawn over the rail as its link, so this keeps its place; a caption is
    /// drawn here, in the author line's look.
    @ViewBuilder
    private var headerLine: some View {
        switch header {
        case .author:
            Color.clear.frame(height: HomeFeedSpec.authorHeight)
        case let .caption(text):
            Text(text)
                .font(HomePlastinate.Text.label)
                .lineLimit(1)
                .foregroundStyle(HomePlastinate.Ink.ink2)
                .frame(width: layout.textWidth, height: HomeFeedSpec.authorHeight, alignment: .leading)
        }
    }

    // MARK: Title

    /// The title, up to two lines, with its tag after it (lighter, and not cut off before the title is).
    private var titleText: some View {
        var text = Text(model.title).font(.system(size: 15, weight: .bold)).foregroundColor(HomePlastinate.Ink.bone)
        if let tag = model.tag ?? model.seasonTag {
            text = text + Text(" " + tag).font(.system(size: 15, weight: .semibold)).foregroundColor(HomePlastinate.Ink.ink2)
        }
        return text
            .lineLimit(2)
            .lineSpacing(HomeFeedSpec.titleLine - HomeFeedSpec.titleFont.lineHeight)
            .frame(width: layout.textWidth, height: CGFloat(layout.titleLines) * HomeFeedSpec.titleLine, alignment: .topLeading)
    }

    // MARK: Marks

    private func accent() -> Color {
        ink.accent(posterAccentHex: model.art.accentHex)
    }

    private func marksRow(_ headline: FeedHeadline) -> some View {
        HStack(spacing: 7) {
            switch headline {
            case let .marks(starSymbols, liked, rewatch, _, amount, check):
                if !starSymbols.isEmpty {
                    HStack(spacing: HomeDesign.FeedDepth.markStarSpacing) {
                        ForEach(Array(starSymbols.enumerated()), id: \.offset) { index, symbol in
                            if let mark = FeedMark(starSymbol: symbol) {
                                FeedMarkView(mark: mark, ink: ink, size: 14)
                                    .modifier(MarkLanding(index: index, look: held))
                            } else {
                                Image(systemName: symbol)
                                    .font(.system(size: 14))
                                    .foregroundStyle(ink.star)
                            }
                        }
                    }
                }
                if liked {
                    FeedMarkView(mark: .heart, ink: ink, size: 14)
                        .modifier(MarkLanding(index: starSymbols.count, look: held))
                }
                if let rewatchTimes {
                    StatsTimesPill(times: rewatchTimes, scale: 14 / StatsTimesPill.numberSize)
                } else if rewatch {
                    FeedMarkView(mark: .rewatch, ink: ink, size: 14)
                }
                if let amount {
                    Text(amount)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .foregroundStyle(HomePlastinate.Ink.ink2)
                    if let pages = model.amountPages { pagesText(pages) }
                }
                if check {
                    LogCheckMark(color: accent())
                        .transition(checkArrival)
                }
            case let .progress(amount, tail, pills):
                Text(amount)
                    .fontWeight(.heavy)
                    .lineLimit(1)
                    .foregroundStyle(accent())
                    .layoutPriority(2)
                if let pages = model.amountPages { pagesText(pages) }
                if held?.showsWhere == true, let tail {
                    Text(tail)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .foregroundStyle(HomePlastinate.Ink.ink2)
                }
                ForEach(pills, id: \.self) { statusPill($0) }
            case let .moves(pills, _):
                ForEach(pills, id: \.self) { statusPill($0) }
            case let .status(words, tail):
                Text(words)
                    .fontWeight(.bold)
                    .lineLimit(1)
                    .foregroundStyle(HomePlastinate.Ink.bone)
                    .layoutPriority(2)
                if let tail {
                    Text(tail)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .foregroundStyle(HomePlastinate.Ink.ink2)
                }
            case .started:
                Text("Started")
                    .fontWeight(.heavy)
                    .lineLimit(1)
                    .foregroundStyle(accent())
            }
        }
        .font(.system(size: 14))
        .monospacedDigit()
        .frame(width: layout.textWidth, height: HomeFeedSpec.marksHeight, alignment: .leading)
        .modifier(SavingMoment(isOn: animatesSaving, meter: model.meter, check: headline, reduceMotion: reduceMotion))
        .modifier(PaleLook(look: held, delay: PaleLook.step))
    }

    /// "(37 p.)" after a book's percent, in the muted words' look. When the line is full it gives way first.
    private func pagesText(_ pages: Int) -> some View {
        Text(PercentPages.text(pages))
            .fontWeight(.medium)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .foregroundStyle(HomePlastinate.Ink.ink2)
            .layoutPriority(-1)
    }

    /// "Paused", "Resumed", "Dropped": an outlined capsule, 19 pt tall.
    private func statusPill(_ word: String) -> some View {
        Text(word)
            .font(.system(size: 11.5, weight: .bold))
            .foregroundStyle(HomePlastinate.Ink.bone)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 19)
            .overlay { Capsule().strokeBorder(HomePlastinate.Ink.ink3, lineWidth: 0.75) }
    }

    // MARK: Words under the marks

    @ViewBuilder
    private func detailRow(_ detail: FeedPostLayout.Detail) -> some View {
        let spacing = HomeFeedSpec.textLine - HomeFeedSpec.reviewFont.lineHeight
        switch detail.row {
        case .spoilers:
            HStack(spacing: 5) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 12, weight: .semibold))
                Text("Contains spoilers")
                    .font(.system(size: 11.5, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(HomePlastinate.Ink.bone)
            .padding(.horizontal, 9)
            .frame(height: HomeFeedSpec.chipHeight)
            .overlay { Capsule().strokeBorder(HomePlastinate.Ink.ink3, lineWidth: 0.75) }
            .frame(width: layout.textWidth, height: detail.height, alignment: .leading)
        case let .review(text, _):
            Text(text)
                .font(.system(size: 13))
                .lineLimit(detail.lines)
                .lineSpacing(spacing)
                .foregroundStyle(HomePlastinate.Ink.text)
                .frame(width: layout.textWidth, height: detail.height, alignment: .topLeading)
        case let .favorite(glyph, text):
            HStack(spacing: 6) {
                Text(glyph)
                Text(text)
                    .lineLimit(1)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(HomePlastinate.Ink.text)
            .frame(width: layout.textWidth, height: detail.height, alignment: .topLeading)
        case let .quiet(text, _):
            Text(text)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(detail.lines)
                .lineSpacing(spacing)
                .foregroundStyle(HomePlastinate.Ink.text)
                .frame(width: layout.textWidth, height: detail.height, alignment: .topLeading)
        }
    }

    // MARK: Meter

    /// What the store already knows for this row's bar, without any work.
    private static func knownColors(for model: FeedCardModel) -> CountedColors? {
        guard let url = FeedMeterColors.countURL(for: model),
              let swatches = PosterPaletteStore.shared.known(server: nil, url: url)
        else { return nil }
        return CountedColors(url: url, swatches: swatches)
    }

    private func countColors() async {
        guard let url = FeedMeterColors.countURL(for: model), counted?.url != url else { return }
        if let known = Self.knownColors(for: model) {
            counted = known
            return
        }
        guard let swatches = await PosterPaletteStore.shared.swatches(server: nil, url: url), !Task.isCancelled else {
            return
        }
        counted = CountedColors(url: url, swatches: swatches)
    }

    /// The poster's colors for the bar, from the server's palette, else the count made here; nil keeps the plain bar.
    private func meterTint() -> MeterTint? {
        let current = counted.flatMap { $0.url == FeedMeterColors.countURL(for: model) ? $0.swatches : nil }
        return FeedMeterColors.tint(
            server: model.art.posterPalette, counted: current, highContrast: contrast == .increased, ink: ink
        )
    }

    /// The bar, today's rules exactly: earlier days along the poster's ramp, today in its brightest color, the rest white
    /// at 16 %, and a log's bar ends in its check. The plain one is always there and the poster-colored one fades in over
    /// it, so colors that arrive late never pop.
    private func meterView(_ meter: ProgressMeterModel) -> some View {
        let accent = accent()
        let tint = meterTint()
        let palette = FeedMeterColors.palette(ink: ink, accent: accent, tint: tint)
        return HStack(alignment: .top, spacing: HomeDesign.Metric.checkGap) {
            ZStack(alignment: .topLeading) {
                ProgressMeterView(model: meter, palette: FeedMeterColors.palette(ink: ink, accent: accent, tint: nil))
                    .opacity(tint == nil ? 1 : 0)
                if let tint {
                    ProgressMeterView(model: meter, palette: FeedMeterColors.palette(ink: ink, accent: accent, tint: tint))
                        .transition(.opacity)
                }
            }
            // A bar that changes (the part a saved change lights) fades into the new one.
            .id(animatesSaving ? AnyHashable(meter) : AnyHashable(0))
            .transition(.opacity)
            if model.meterCheck {
                // Centered on the 8 pt ticks or bar, whatever the meter's kind.
                LogCheckMark(color: palette.todayColor)
                    .offset(y: (ProgressMeterMetrics.tickHeight - HomeDesign.Metric.checkSize) / 2)
                    .transition(checkArrival)
            }
        }
        .frame(width: layout.textWidth, alignment: .leading)
        .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: tint != nil)
        .modifier(SavingMoment(isOn: animatesSaving, meter: meter, check: model.meterCheck, reduceMotion: reduceMotion))
    }
}

/// What a change that gets saved while its rail shows does: the bar's new part fades in and the check pops in. Switched
/// off, it adds nothing.
private struct SavingMoment<Check: Equatable>: ViewModifier {
    let isOn: Bool
    let meter: ProgressMeterModel?
    let check: Check
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        if isOn {
            content
                .animation(HomeDesign.Motion.glowCrossfade(reduceMotion: reduceMotion), value: meter)
                .animation(HomeDesign.Motion.pop(reduceMotion: reduceMotion), value: check)
        } else {
            content
        }
    }
}

/// How pale a change that waits for the green check is drawn: the colour drains to a quarter and a little of the light goes
/// with it, so the words stay clear.
enum HeldPallor {
    static let saturation = 0.25
    static let darkening = -0.06
}

/// A change that waits for the green check, nearly colourless: the poster, the stars, the heart and the bar are pale. When it
/// is saved the colour comes back in a third of a second, the poster first and the bar last, each part `delay` after the one
/// before. With Reduce Motion it is one plain fade. A rail with no look (Home's) is left alone. The AI tab's lists and grids
/// of changes wear it too.
struct PaleLook: ViewModifier {
    static let duration = 0.25
    /// Between one part taking its colour and the next: the poster, then the marks line, then the bar.
    static let step = 0.05

    /// Nil leaves what it modifies alone.
    private let isPale: Bool?
    private let delay: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(look: FeedPostRail.HeldLook?, delay: Double) {
        isPale = look?.isPale
        self.delay = delay
    }

    init(isPale: Bool, delay: Double) {
        self.isPale = isPale
        self.delay = delay
    }

    func body(content: Content) -> some View {
        if let isPale {
            content
                .saturation(isPale ? HeldPallor.saturation : 1)
                .brightness(isPale ? HeldPallor.darkening : 0)
                .animation(
                    reduceMotion ? .easeOut(duration: 0.2) : .easeOut(duration: Self.duration).delay(delay),
                    value: isPale
                )
        } else {
            content
        }
    }
}

/// A rail a picked poster is flying to keeps its own poster clear until the picked one has landed, then shows it over that
/// one. A rail with no look is left alone.
private struct PosterLanding: ViewModifier {
    let look: FeedPostRail.HeldLook?

    func body(content: Content) -> some View {
        if let look {
            content
                .opacity(look.hidesPoster ? 0 : 1)
                .animation(.easeOut(duration: 0.12), value: look.hidesPoster)
        } else {
            content
        }
    }
}

/// A star, or the heart after them, landing when the card turns from waiting to saved: it swells and settles, each 40 ms
/// after the one before it, once the colour has reached the marks line. Not with Reduce Motion, and not on a rail with no
/// look.
private struct MarkLanding: ViewModifier {
    static let gap = 0.04

    let index: Int
    let look: FeedPostRail.HeldLook?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if let look, !reduceMotion {
            content.keyframeAnimator(initialValue: 1.0, trigger: look.isPale) { view, scale in
                view.scaleEffect(scale)
            } keyframes: { _ in
                KeyframeTrack {
                    LinearKeyframe(1.0, duration: PaleLook.step + Self.gap * Double(index))
                    CubicKeyframe(1.35, duration: 0.1)
                    SpringKeyframe(1.0, duration: 0.25, spring: .bouncy)
                }
            }
        } else {
            content
        }
    }
}

// MARK: - Pieces

/// The post's poster: one poster (or square art), or a Planning day's fan of two or three, with a half-point bone ring.
/// No live shadow: a row that repeats draws none.
struct FeedPostPoster: View {
    let art: FeedCardArtSpec
    let title: String
    /// The title, for the poster's hold menu: a tap opens the post, holding the poster is about the title.
    var holdMedia: MediaSummary?
    let size: CGSize

    private static let radius = HomeFeedSpec.posterRadius
    /// Black laid over the fan's posters behind the first.
    private static let fanDim: [Double] = [0, 0.25, 0.45]

    var body: some View {
        if art.fanCount > 1 {
            fan
        } else {
            let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
            SpineAsyncImage(
                url: FeedCardArt.url(from: art.posterURL),
                thumbnailSize: FeedCardArt.posterSize(isSquare: art.isSquare)
            ) { phase in
                if case let .success(image) = phase {
                    image
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.white.opacity(0.08)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay { shape.strokeBorder(HomePlastinate.Ink.ring, lineWidth: 0.5) }
            .contentShape(shape)
            .posterHoldMenu(ifAny: holdMedia)
            .accessibilityHidden(true)
        }
    }

    /// Back to front: the last poster is drawn first, so the first is on top. Each one is as tall as the fan, and each
    /// after the first sits a sixth of that further right, turns 3.5 degrees more, and is darker. One poster per title
    /// the day counts, blank until the titles load.
    private var fan: some View {
        let urls = Array(art.planningPosterURLs.prefix(3))
        let count = art.fanCount
        let poster = CGSize(width: size.height * HomeFeedSpec.posterAspect, height: size.height)
        let step = size.height * HomeFeedSpec.fanStepShare
        return ZStack(alignment: .topLeading) {
            ForEach(Array((0 ..< count).reversed()), id: \.self) { index in
                let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                SpineAsyncImage(
                    url: index < urls.count ? FeedCardArt.url(from: urls[index]) : nil,
                    thumbnailSize: FeedCardArt.posterSize(isSquare: false)
                ) { phase in
                    if case let .success(image) = phase {
                        image
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.white.opacity(0.08)
                    }
                }
                .frame(width: poster.width, height: poster.height)
                .overlay { Color.black.opacity(Self.fanDim[min(index, 2)]) }
                .clipShape(shape)
                .overlay { shape.strokeBorder(HomePlastinate.Ink.ring, lineWidth: 0.5) }
                .rotationEffect(.degrees(3.5 * Double(index)))
                .offset(x: step * CGFloat(index))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// A post's author line: a 16 pt picture, the name in small caps, the day after it and then the like and comment
/// counts. Tapping the picture, name or day opens the person's profile. That link is its own accessibility element (it
/// reads the day too), so the post's tap and VoiceOver action leave it alone. The link is only as wide as the picture,
/// name and day; the rest of the line, the counts included, opens the post, whose VoiceOver label reads the counts.
struct FeedPostAuthor: View {
    let username: String
    let avatarURL: String?
    let dayLabel: String?
    var engagement: PostEngagement?

    static let avatar: CGFloat = FeedCardArt.avatarSize.width

    var body: some View {
        HStack(spacing: 0) {
            NavigationLink {
                UserProfileDestination(username: username)
            } label: {
                HStack(spacing: 6) {
                    face
                    Text(username)
                        .font(HomePlastinate.Text.label)
                        .lineLimit(1)
                        .foregroundStyle(HomePlastinate.Ink.bone)
                    if let dayLabel {
                        Text(dayLabel)
                            .font(HomePlastinate.Text.label)
                            .lineLimit(1)
                            .foregroundStyle(HomePlastinate.Ink.ink2)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .frame(height: HomeFeedSpec.authorHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel([username, dayLabel].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint("Opens \(username)'s profile")

            if let engagement {
                FeedPostCounts(engagement: engagement)
                    .padding(.leading, HomeFeedSpec.countsGap)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            Spacer(minLength: 0)
        }
        .frame(height: HomeFeedSpec.authorHeight)
    }

    private var face: some View {
        UserAvatar(urlString: avatarURL, size: Self.avatar)
            .overlay { Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 0.5) }
    }
}

/// The like and comment counts on a post's author line: a heart and a bubble, 9 pt, each with its number, 3 pt apart.
/// Both are the counts' grey, the heart too when you like the post.
struct FeedPostCounts: View {
    let engagement: PostEngagement

    private static let icon: CGFloat = 9
    private static let rim: CGFloat = 1

    var body: some View {
        HStack(spacing: 3) {
            HStack(spacing: 1.5) {
                heart
                    .padding(Self.rim / 2)
                    .frame(width: Self.icon, height: Self.icon)
                Text(FeedCountsPill.countText(engagement.likeCount))
            }
            HStack(spacing: 1.5) {
                CommentBubbleShape()
                    .stroke(HomePlastinate.Ink.ink2, style: StrokeStyle(lineWidth: Self.rim, lineJoin: .round))
                    .padding(Self.rim / 2)
                    .frame(width: Self.icon, height: Self.icon)
                Text(FeedCountsPill.countText(engagement.commentCount))
            }
        }
        .font(.system(size: 9, weight: .semibold))
        .monospacedDigit()
        .foregroundStyle(HomePlastinate.Ink.ink2)
        .lineLimit(1)
        .fixedSize()
        .frame(height: HomeFeedSpec.countsHeight)
    }

    /// A liked heart is filled; an unliked one is its outline. The fill and the outline are one shape, because the grey
    /// is see-through and would be brighter where they overlap.
    @ViewBuilder
    private var heart: some View {
        let outline = HeartShape().stroke(style: StrokeStyle(lineWidth: Self.rim, lineJoin: .round))
        if engagement.hasLiked {
            HeartShape().union(outline).fill(HomePlastinate.Ink.ink2)
        } else {
            outline.fill(HomePlastinate.Ink.ink2)
        }
    }
}

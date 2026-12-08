import SwiftUI

/// What stands under a poster of a row.
enum GuideRowFoot {
    case none
    /// The short line that tells a poster he offers from the others.
    case label(String)
    /// How far they are, as the In progress panel draws it.
    case bar(ProgressMeterModel, FeedCardArtSpec)
    /// A title's name, for a row of one.
    case name(String)

    /// How tall it is, before the keyboard takes it away.
    var height: CGFloat {
        switch self {
        case .none: 0
        case .label: GuideRowPlan.lineGap + 16
        case .bar: GuideOpeningBar.gap + GuideOpeningBar.height
        case .name: GuideRowPlan.lineGap + 52
        }
    }
}

/// One poster of a row and what a tap on it does.
struct GuideRowItem: Identifiable {
    let id: String
    let media: MediaSummary
    /// Its pill: how far they are, their stars and heart, or how many times they have finished it.
    var held: GuideTitle?
    var foot: GuideRowFoot = .none
    var spoken: String
    /// A tap; `nil` for the "+N" cell, which says its own.
    var action: ((_ open: (GuideDestination) -> Void) -> Void)?
    /// The "+N" cell: how many more there are, and where it goes.
    var more: (count: Int, route: GuideTitlesRoute)?

    init(title: GuideTitle, foot: GuideRowFoot = .none) {
        id = "title-\(title.media.ref.id)"
        media = title.media
        held = title
        self.foot = foot
        spoken = GuideHeldCards.spokenWords(for: title)
        action = { $0(.title(title.media.ref)) }
    }

    init(id: String, media: MediaSummary, foot: GuideRowFoot, spoken: String, action: @escaping (_ open: (GuideDestination) -> Void) -> Void) {
        self.id = id
        self.media = media
        self.foot = foot
        self.spoken = spoken
        self.action = action
    }

    init(more count: Int, route: GuideTitlesRoute, placeholder: MediaSummary) {
        id = "more"
        media = placeholder
        spoken = "\(count.formatted()) more titles"
        self.more = (count, route)
    }
}

/// How a row of posters is laid out: one size for every poster, worked out from the room, the count and `small`, the keyboard's
/// share (0 to 1). At its biggest a poster is as wide as the room lets the row be and its cap allows; as the keyboard comes up
/// it comes down to a poster 64 pt tall, and what stood under it goes.
nonisolated struct GuideRowPlan: Equatable {
    /// Between two posters, wide enough for a strand to come down between them.
    static let gap: CGFloat = 12
    static let lineGap: CGFloat = 6
    /// A poster's height once the keyboard is up.
    static let smallHeight: CGFloat = 64

    let posterWidth: CGFloat
    let height: CGFloat

    var posterHeight: CGFloat { posterWidth * 1.5 }

    static func make(count: Int, area: CGSize, small: CGFloat, cap: CGFloat, foot: CGFloat) -> GuideRowPlan {
        let count = CGFloat(max(count, 1))
        let shared = (max(area.width, 0) - gap * (count - 1)) / count
        // The room left once the foot has its space, as tall as 2:3 posters go.
        let tall = (max(area.height, 0) - foot) / 1.5
        let big = max(min(cap, shared, tall), 0)
        let little = min(big, smallHeight / 1.5)
        let width = big + (little - big) * min(max(small, 0), 1)
        return GuideRowPlan(posterWidth: width, height: width * 1.5 + foot * (1 - min(max(small, 0), 1)))
    }
}

/// A row of posters, each on a strand of its own, none wider than its cap and all one size.
struct GuideRow: View {
    let items: [GuideRowItem]
    let context: GuideOfferContext
    let cap: CGFloat

    @Environment(\.guideOpen) private var open
    @Environment(\.guideGate) private var gate

    var body: some View {
        let foot = items.map(\.foot.height).max() ?? 0
        let plan = GuideRowPlan.make(count: items.count, area: context.area, small: context.small, cap: cap, foot: foot)
        HStack(alignment: .top, spacing: GuideRowPlan.gap) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                cell(item, slot: slot(index), plan: plan)
            }
        }
        .frame(width: context.area.width, height: plan.height, alignment: .top)
    }

    /// -1 for the leftmost poster to 1 for the rightmost: where along the mark its strand starts.
    private func slot(_ index: Int) -> CGFloat {
        items.count > 1 ? -1 + 2 * CGFloat(index) / CGFloat(items.count - 1) : 0
    }

    @ViewBuilder
    private func cell(_ item: GuideRowItem, slot: CGFloat, plan: GuideRowPlan) -> some View {
        let width = plan.posterWidth
        VStack(spacing: 0) {
            if let more = item.more {
                GuideMoreCell(count: more.count, size: CGSize(width: width, height: plan.posterHeight)) {
                    open(.titles(more.route))
                }
                .guideZoomSource(.titles(more.route))
                .guideGrip("\(context.turnID)-\(item.id)", shape: .poster(slot: slot))
            } else {
                Button { if !gate.blocks { item.action?(open) } } label: {
                    GuideHangingPoster(media: item.media, width: width)
                        .overlay(alignment: .bottom) {
                            if let held = item.held, plan.posterWidth > 56 {
                                GuidePosterPill(held: held, scale: min(width / 100, 1))
                                    .padding(.bottom, 4)
                                    .opacity(1 - context.small)
                            }
                        }
                        .contentShape(Rectangle())
                        .guideZoomSource(item.action == nil ? nil : GuideDestination.title(item.media.ref))
                }
                .buttonStyle(GuideHeldButtonStyle())
                // One poster alone hangs like Ask Spine's: from three strands to its top edge.
                .guideGrip("\(context.turnID)-\(item.id)", shape: items.count == 1 ? .card : .poster(slot: slot))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.spoken)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { item.action?(open) }
            }
            foot(item.foot, width: width)
                .frame(width: max(width, 0), alignment: .top)
                .opacity(1 - context.small)
                .frame(height: item.foot.height * (1 - context.small), alignment: .top)
        }
        .frame(width: width, alignment: .top)
    }

    @ViewBuilder
    private func foot(_ foot: GuideRowFoot, width: CGFloat) -> some View {
        switch foot {
        case .none:
            EmptyView()
        case let .label(text):
            Text(text)
                .font(HomePlastinate.Text.label)
                .foregroundStyle(HomePlastinate.Ink.ink2)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .dynamicTypeSize(...HomeDesign.Text.maxCategory)
                .frame(width: width)
                .padding(.top, GuideRowPlan.lineGap)
        case let .bar(model, art):
            GuideTitleBar(model: model, art: art)
                .frame(width: width)
                .padding(.top, GuideOpeningBar.gap)
        case let .name(name):
            Text(name)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                // A name wider than the poster is let out to the room's own width.
                .frame(width: max(width, 240))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, GuideRowPlan.lineGap)
        }
    }
}

/// The titles of a `titles` answer: up to five posters, and when there are more the last cell is "+N". A few with nothing
/// said about them hang with their bars (the opening page).
struct GuideTitlesRow: View {
    let titles: GuideTitles
    let context: GuideOfferContext

    /// The most posters in the row, "+N" included.
    private static let capacity = 5

    var body: some View {
        let all = titles.titles
        let hasMarks = all.contains { $0.stars != nil || $0.liked || $0.times != nil }
        let isOpening = !titles.dense && !hasMarks && (1 ... 4).contains(all.count) && titles.total <= all.count
        let route = GuideTitlesRoute(
            turnID: context.turnID, heading: titles.heading, total: titles.total, loadPage: context.loadTitles
        )
        let fits = titles.total <= Self.capacity && all.count == titles.total
        let shown = fits ? all : Array(all.prefix(Self.capacity - 1))
        var items = shown.map { held -> GuideRowItem in
            let bar = isOpening ? GuideHeldCards.bar(for: held) : nil
            return GuideRowItem(title: held, foot: bar.map { .bar($0, FeedCardPresenter.art(for: held.media)) } ?? .none)
        }
        if !fits, let last = shown.last {
            items.append(GuideRowItem(more: titles.total - shown.count, route: route, placeholder: last.media))
        }
        return GuideRow(items: items, context: context, cap: isOpening ? HomeDesign.Metric.carouselPoster.width : 108)
            .accessibilityElement(children: .contain)
    }
}

/// The posters he offers to choose between: in a row, each with the one short line that tells it from the others. Tapping a
/// poster is the answer. On a page that is no longer the newest, a tap opens the title instead.
struct GuideChoiceRow: View {
    let choices: [GuideChoice]
    let context: GuideOfferContext

    @State private var tapped: Int?

    var body: some View {
        let lines = GuideHeldCards.choiceLines(for: choices)
        let items = choices.indices.map { index -> GuideRowItem in
            let choice = choices[index]
            return GuideRowItem(
                id: "choice-\(choice.pick)", media: choice.media, foot: .label(lines[index]),
                spoken: "\(choice.media.displayTitle), \(lines[index])"
            ) { open in select(choice, open: open) }
        }
        GuideRow(items: items, context: context, cap: 104)
            .sensoryFeedback(.impact(weight: .light), trigger: tapped)
    }

    /// The newest page takes the pick; an older one opens the title.
    private func select(_ choice: GuideChoice, open: (GuideDestination) -> Void) {
        if context.isCurrent {
            guard tapped == nil else { return }
            tapped = choice.pick
            context.onPick(choice)
        } else {
            open(.title(choice.media.ref))
        }
    }
}

/// The bar under a poster of the opening row.
enum GuideOpeningBar {
    static let height: CGFloat = 6
    static let gap: CGFloat = 6
}

/// How far they are, as the In progress panel draws it: one bar in the poster's own colors (the server's, else the ones
/// counted on this phone, the plain white bar until then), the feed's way of choosing them.
struct GuideTitleBar: View {
    let model: ProgressMeterModel
    let art: FeedCardArtSpec

    @Environment(\.colorSchemeContrast) private var contrast
    /// The colors counted on this phone, once there are some.
    @State private var counted: [PosterSwatch]?

    private let ink = ArtInk.dark

    var body: some View {
        let tint = FeedMeterColors.tint(
            server: art.posterPalette, counted: counted, highContrast: contrast == .increased, ink: ink
        )
        let palette = FeedMeterColors.palette(ink: ink, accent: ink.accent(posterAccentHex: art.accentHex), tint: tint)
        ProgressMeterView.bar(
            model: model, palette: palette, height: GuideOpeningBar.height, radius: GuideOpeningBar.height / 2
        )
        .task(id: FeedMeterColors.countURL(hasMeter: true, art: art), priority: .utility) {
            guard let url = FeedMeterColors.countURL(hasMeter: true, art: art) else { return }
            counted = await PosterPaletteStore.shared.swatches(server: nil, url: url)
        }
    }
}

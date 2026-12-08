import SketchedSpine
import SwiftUI

/// Several titles he holds. A few with nothing said about them hang on a strand each with their bars (the opening page);
/// more stand on one plate of small posters, the last of them "+N" when not all fit; for "how many" they are a wall of
/// posters, edge to edge, dissolving at the edges. A tap on a poster opens the title; "+N" and the wall open the page
/// with all of them.
struct GuideTitlesView: View {
    let titles: GuideTitles
    let context: GuideOfferContext

    var body: some View {
        let hasMarks = titles.titles.contains { $0.stars != nil || $0.liked || $0.times != nil }
        let mode = GuideTitlesMode.make(
            count: titles.titles.count,
            total: titles.total,
            dense: titles.dense,
            hasMarks: hasMarks,
            wallMinimum: ProfileYearWall.minimumPosters
        )
        let route = GuideTitlesRoute(
            turnID: context.turnID, heading: titles.heading, total: titles.total, loadPage: context.loadTitles
        )
        switch mode {
        case .opening:
            GuideOpeningRow(titles: titles.titles, context: context)
        case .grid:
            GuideTitleGrid(titles: titles.titles, total: titles.total, route: route, context: context)
        case .wall:
            GuideTitleWall(titles: titles.titles, total: titles.total, route: route, context: context)
        }
    }
}

// MARK: - The opening page's row

/// Up to four titles, each its own hold: a 2:3 poster hanging on a strand, drawn the way Home's closed row draws its posters,
/// with the bar under it that says how far they are.
private struct GuideOpeningRow: View {
    let titles: [GuideTitle]
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open

    var body: some View {
        let plan = GuideOpeningPlan.make(area: context.area)
        HStack(alignment: .top, spacing: GuideOpeningPlan.gap) {
            ForEach(Array(titles.enumerated()), id: \.element.id) { index, held in
                let id = "\(context.turnID)-title-\(index)"
                GuideHeld(guide: context.guide, id: id) {
                    GuideOpeningPoster(held: held, plan: plan) { open(.title(held.media.ref)) }
                }
                .guideHold(id)
            }
        }
        .frame(width: context.area.width, height: context.area.height, alignment: .bottom)
    }
}

/// One hanging poster with the bar the app draws for how far along a title is under it.
private struct GuideOpeningPoster: View {
    let held: GuideTitle
    let plan: GuideOpeningPlan
    let action: () -> Void

    var body: some View {
        let media = held.media
        let bar = GuideHeldCards.bar(for: held)
        VStack(spacing: GuideOpeningPlan.barGap) {
            Button(action: action) {
                GuideHangingPoster(media: media, width: plan.posterWidth)
                    .contentShape(Rectangle())
            }
            .buttonStyle(GuideHeldButtonStyle())

            if let bar {
                GuideTitleBar(model: bar, art: FeedCardPresenter.art(for: media))
                    .frame(width: plan.posterWidth)
            } else {
                Color.clear.frame(width: plan.posterWidth, height: GuideOpeningPlan.barHeight)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([GuideHeldCards.spokenWords(for: held), bar?.spokenPlace].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

/// How far they are, as the In progress panel draws it: one bar in the poster's own colors (the server's, else the ones
/// counted on this phone, the plain white bar until then), the feed's way of choosing them.
private struct GuideTitleBar: View {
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
            model: model, palette: palette, height: GuideOpeningPlan.barHeight, radius: GuideOpeningPlan.barHeight / 2
        )
        .task(id: FeedMeterColors.countURL(hasMeter: true, art: art), priority: .utility) {
            guard let url = FeedMeterColors.countURL(hasMeter: true, art: art) else { return }
            counted = await PosterPaletteStore.shared.swatches(server: nil, url: url)
        }
    }
}

// MARK: - The plate

/// A plate of small posters, as many as the room holds, each with its pill, and "+N" for the rest. Changes that wait for the
/// green check are pale until they are saved.
private struct GuideTitleGrid: View {
    let titles: [GuideTitle]
    let total: Int
    let route: GuideTitlesRoute
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open

    var body: some View {
        let plan = GuideGridPlan.make(
            area: context.area, loaded: titles.count, total: total,
            allSquare: StatsTopGridMetrics.isSquare(titles.map(\.media))
        )
        // A room too small for even one row shrinks the plate before anything is cut off.
        let scale = GuideHeldLayout.scale(toFit: plan.plate, in: context.area)
        let id = "\(context.turnID)-titles"
        // Changes that wait for the green check are pale, row by row from his hands down, and take their colour when saved.
        let isPale = context.state == .waiting
        GuideHeld(guide: context.guide, id: id) {
            ZStack(alignment: .topLeading) {
                GlassRailSurface()
                ForEach(0 ..< plan.posters, id: \.self) { index in
                    let held = titles[index]
                    let origin = plan.origin(ofCell: index)
                    StatsTopGridPoster(
                        media: held.media, rank: nil, accessibilityText: GuideHeldCards.spokenWords(for: held),
                        action: { open(.title(held.media.ref)) },
                        foot: { scale in GuidePosterPill(held: held, scale: scale) }
                    )
                    .frame(width: plan.cell.width, height: plan.cell.height)
                    .modifier(PaleLook(isPale: isPale, delay: PaleLook.step * Double(index / plan.columns)))
                    .offset(x: origin.x, y: origin.y)
                }
                if let more = plan.more {
                    let origin = plan.origin(ofCell: plan.posters)
                    GuideMoreCell(count: more, size: plan.cell) { open(.titles(route)) }
                        .offset(x: origin.x, y: origin.y)
                }
            }
            .frame(width: plan.plate.width, height: plan.plate.height, alignment: .topLeading)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: plan.plate.width * scale, height: plan.plate.height * scale, alignment: .topLeading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(route.spoken)
        }
        .guideHold(id, grips: GuideHeldLayout.cornerGrips)
        .frame(width: context.area.width, height: context.area.height, alignment: .bottom)
    }
}

// MARK: - The wall

/// Profile's This Year wall, for "how many": the posters edge to edge in one picture that dissolves at every edge,
/// opening the page with all of them as a whole.
private struct GuideTitleWall: View {
    let titles: [GuideTitle]
    let total: Int
    let route: GuideTitlesRoute
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open

    var body: some View {
        // The wall takes all the room it is given, as the Profile's does: it is edge to edge, and dissolves at every edge.
        let size = context.area
        let id = "\(context.turnID)-wall"
        // A poster's width is the distance the dissolve takes.
        let across = ProfileYearWall.grid(posters: titles.count, width: size.width, height: size.height)?.across ?? 1
        let edge = ProfileYearWall.cellSize(across: across, width: size.width).width
        GuideHeld(guide: context.guide, id: id) {
            Button { open(.titles(route)) } label: {
                ProfileYearWallImage(
                    posters: titles.map(\.media), width: size.width, height: size.height, dissolve: .alone(edge: edge)
                )
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(GuideHeldButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(route.spoken)
            .accessibilityHint("Opens all of them")
            .accessibilityAddTraits(.isButton)
        }
        .guideHold(id, grips: [CGPoint(x: 0.12, y: 0.1), CGPoint(x: 0.88, y: 0.1)])
        .frame(width: context.area.width, height: context.area.height, alignment: .bottom)
    }
}

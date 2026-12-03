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

/// Up to four titles, each its own hold: a 2:3 poster hanging on a strand with its thin bar under it, saying how far
/// they are.
private struct GuideOpeningRow: View {
    let titles: [GuideTitle]
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open

    var body: some View {
        let plan = GuideOpeningPlan.make(count: titles.count, area: context.area)
        HStack(alignment: .top, spacing: GuideOpeningPlan.gap) {
            ForEach(Array(titles.enumerated()), id: \.element.id) { index, held in
                let id = "\(context.turnID)-title-\(index)"
                GuideHeld(guide: context.guide, id: id) {
                    GuideOpeningPoster(held: held, plan: plan) { open(.title(held.media.ref)) }
                }
                .guideHold(id)
            }
        }
        .frame(width: context.area.width, height: context.area.height, alignment: .center)
    }
}

/// One hanging poster: Home's carousel poster, scaled down to fit the row so its corners shrink with it, and the bar
/// under it that the app draws for how far along a title is.
private struct GuideOpeningPoster: View {
    let held: GuideTitle
    let plan: GuideOpeningPlan
    let action: () -> Void

    var body: some View {
        let media = held.media
        let slot = PosterSlot.homeCarousel
        let natural = slot.artworkSize(mediaType: media.ref.mediaType, orientation: media.posterOrientation)
        // A scale effect doesn't change what a view takes in the row, so the poster says its scaled size itself.
        let drawn = CGSize(width: natural.width * plan.scale, height: natural.height * plan.scale)
        let meter = GuideHeldCards.meter(for: held)
        VStack(spacing: GuideOpeningPlan.barGap) {
            Button(action: action) {
                MediaArtwork(
                    url: media.displayPosterURL,
                    title: media.displayTitle,
                    slot: slot,
                    mediaType: media.ref.mediaType,
                    orientation: media.posterOrientation
                )
                .posterHoldMenu(media)
                .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
                .frame(width: natural.width, height: natural.height)
                .scaleEffect(plan.scale, anchor: .topLeading)
                .frame(width: drawn.width, height: drawn.height, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let meter {
                CompletionBarTrack(
                    done: meter.to,
                    total: meter.total,
                    tint: ArtInk.dark.accent(posterAccentHex: FeedCardPresenter.art(for: media).accentHex),
                    height: GuideOpeningPlan.barHeight
                )
                .frame(width: drawn.width)
                .accessibilityHidden(true)
            } else {
                Color.clear.frame(width: drawn.width, height: GuideOpeningPlan.barHeight)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([GuideHeldCards.spokenWords(for: held), meter?.accessibilityLabel].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

// MARK: - The plate

/// A plate of small posters, as many as the room holds, each with its pill, and "+N" for the rest.
private struct GuideTitleGrid: View {
    let titles: [GuideTitle]
    let total: Int
    let route: GuideTitlesRoute
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open

    var body: some View {
        let allSquare = !titles.isEmpty && titles.allSatisfy {
            PosterSlot.usesSquareArtwork(mediaType: $0.media.ref.mediaType, orientation: $0.media.posterOrientation)
        }
        let plan = GuideGridPlan.make(area: context.area, loaded: titles.count, total: total, allSquare: allSquare)
        // A room too small for even one row shrinks the plate before anything is cut off.
        let scale = GuideHeldLayout.scale(toFit: plan.plate, in: context.area)
        let id = "\(context.turnID)-titles"
        GuideHeld(guide: context.guide, id: id) {
            ZStack(alignment: .topLeading) {
                GlassRailSurface()
                ForEach(0 ..< plan.posters, id: \.self) { index in
                    let origin = plan.origin(ofCell: index)
                    GuideTitleCell(held: titles[index], size: plan.cell) { open(.title(titles[index].media.ref)) }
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
            .accessibilityLabel([route.heading, "\(total.formatted()) titles"].compactMap { $0 }.joined(separator: ", "))
        }
        .guideHold(id, grips: GuideHeldLayout.cornerGrips)
        .frame(width: context.area.width, height: context.area.height, alignment: .center)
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
        let size = CGSize(width: GuideHeldLayout.width(in: context.area), height: context.area.height)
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
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([route.heading, "\(total.formatted()) titles"].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint("Opens all of them")
            .accessibilityAddTraits(.isButton)
        }
        .guideHold(id, grips: [CGPoint(x: 0.12, y: 0.1), CGPoint(x: 0.88, y: 0.1)])
        .frame(width: context.area.width, height: context.area.height, alignment: .center)
    }
}

import SwiftUI

/// The lines that grow out of the mark's three prongs, over the whole of Home's top: three from the left wing to the
/// first three In progress posters, three from the right wing to the first three Trending ones, and the tail's cord,
/// which runs down between the two groups, bends once to the left edge and carries on down it to the end of the top
/// (the feed's rows carry it on from there, `FeedRowLines`).
///
/// It is drawn into one `Canvas` that is only an overlay of the page top, so it never takes part in layout: it reads
/// the posters' places from the same numbers the row lays them out with, and the page's width, so the lines land on
/// the posters at every width. It fades out while a tile is open and back as it closes.
struct HomeTopLines: View {
    let model: HomeTilesModel
    let state: HomeTilesState
    let glow: HomeGlowModel
    let upNext: HomeUpNextModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width = glow.screenWidth
        let layout = HomeHeaderLayout(width: width, topInset: glow.contentTopInset ?? GlowSpec.estimatedTopInset)
        let contentWidth = width - 2 * HomeDesign.Metric.pageMargin
        let landing = layout.rowTop
        let wings = Self.wingLines(layout: layout, model: model, contentWidth: contentWidth)
        let rowBottom = landing + TileGeometry.closedHeight
        let hasUpNext = !upNext.items.isEmpty || upNext.holdsPlace
        let bendStart = landing + HomeSectionSpec.bendStart
        let bendEnd = HomeSectionSpec.bendEnd(rowBottom: rowBottom, hasUpNext: hasUpNext)
        Canvas { context, size in
            for line in wings {
                context.stroke(line.path, with: .color(HomePlastinate.Ink.ivory.opacity(line.opacity)), lineWidth: line.width)
            }
            for lane in HomeLineGeometry.lanes.indices {
                let look = HomeLineStyle.look(lane)
                let path = HomeLineGeometry.cordPath(
                    lane: lane, tail: layout.tail, centerX: layout.centerX,
                    bendStart: bendStart, bendEnd: bendEnd, endY: size.height
                )
                context.stroke(path, with: .color(HomePlastinate.Ink.ivory.opacity(look.opacity)), lineWidth: look.width)
            }
        }
        .opacity(state.open == nil ? 1 : 0)
        .animation(HomeDesign.Motion.glowCrossfade(reduceMotion: reduceMotion), value: state.open == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The six wing lines (fewer for a tile with fewer titles; one to the glyph of a tile that offers something).
    static func wingLines(layout: HomeHeaderLayout, model: HomeTilesModel, contentWidth: CGFloat) -> [HomeLine] {
        var lines: [HomeLine] = []
        for tile in HomeTileID.allCases {
            let count: Int
            switch model.shownFace(for: tile) {
            case .items: count = min(model.posters(for: tile).count, 3)
            case .offer: count = 1
            case .loading, .message: count = 0
            }
            let centers = (0 ..< count).map { slot -> CGFloat in
                let fan = HomeDesign.Metric.fan(index: slot, side: TileGeometry.side(tile: tile.index), contentWidth: contentWidth)
                return HomeDesign.Metric.pageMargin + fan.x + fan.width / 2
            }
            lines += HomeLineGeometry.wingLines(
                from: tile == .inProgress ? layout.leftWing : layout.rightWing,
                toCentersX: centers,
                landingY: layout.rowTop,
                left: tile == .inProgress
            )
        }
        return lines
    }
}

/// The cord's four lanes down the left edge through one feed row, and that row's post's branch to its poster: a tiny
/// `Canvas` per row. The rows carry their own spacing, so the lanes of one row meet the next one's with no gap, and
/// the cord runs on to the last row's end, where the lines simply stop.
struct FeedRowLines: View {
    let branch: [HomeLine]

    init(branch: [HomeLine] = []) {
        self.branch = branch
    }

    var body: some View {
        let branch = branch
        Canvas { context, size in
            for lane in HomeLineGeometry.lanes.indices {
                let look = HomeLineStyle.look(lane)
                let x = HomeLineGeometry.laneX(lane)
                var path = Path()
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(path, with: .color(HomePlastinate.Ink.ivory.opacity(look.opacity)), lineWidth: look.width)
            }
            for line in branch {
                context.stroke(line.path, with: .color(HomePlastinate.Ink.ivory.opacity(line.opacity)), lineWidth: line.width)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

import SwiftUI

/// Top from a tagged list (STAT-206, STAT-207): the list's first ten titles in its own order,
/// two rows of five posters that fill the row, each with its rank. It's one row of the page's lazy
/// stack, a block sized from the row's width like the header's numbers card.
enum StatsTopGridMetrics {
    static let columns = 5
    static let slot: PosterSlot = .statsTopGrid
    static var capacity: Int { columns * 2 }
    /// Space between two posters in a row, and between the two rows.
    nonisolated static let columnGap: CGFloat = 6
    nonisolated static let rowGap: CGFloat = 8

    /// A poster's width: the row less its four gaps, shared by five (about 75 pt on a 430 pt phone).
    static func cellWidth(width: CGFloat) -> CGFloat {
        max((width - columnGap * CGFloat(columns - 1)) / CGFloat(columns), 0)
    }

    /// A cell is 2:3, or a square when every title in the list is an album.
    static func cellSize(width: CGFloat, square: Bool) -> CGSize {
        let cell = cellWidth(width: width)
        return CGSize(width: cell, height: square ? cell : cell * 1.5)
    }

    static func height(width: CGFloat, count: Int, square: Bool) -> CGFloat {
        let rows = count > columns ? 2 : 1
        return cellSize(width: width, square: square).height * CGFloat(rows) + rowGap * CGFloat(rows - 1)
    }

    /// Each cell's top-leading corner, in reading order: #1 to #5, then #6 to #10.
    static func origins(width: CGFloat, count: Int, square: Bool) -> [CGPoint] {
        let cell = cellSize(width: width, square: square)
        return (0 ..< min(count, capacity)).map { index in
            CGPoint(
                x: CGFloat(index % columns) * (cell.width + columnGap),
                y: CGFloat(index / columns) * (cell.height + rowGap)
            )
        }
    }

    /// Whether every title's art is square, as in an albums list.
    static func isSquare(_ items: [StatsTopItem]) -> Bool {
        !items.isEmpty && items.allSatisfy {
            PosterSlot.usesSquareArtwork(mediaType: $0.media.ref.mediaType, orientation: $0.media.posterOrientation)
        }
    }
}

/// Places the grid's cells at `StatsTopGridMetrics.origins`, each proposed its cell's size.
struct StatsTopGridLayout: Layout {
    let square: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        return CGSize(width: width, height: StatsTopGridMetrics.height(width: width, count: subviews.count, square: square))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cell = StatsTopGridMetrics.cellSize(width: bounds.width, square: square)
        let origins = StatsTopGridMetrics.origins(width: bounds.width, count: subviews.count, square: square)
        for (subview, origin) in zip(subviews, origins) {
            subview.place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                anchor: .topLeading,
                proposal: ProposedViewSize(cell)
            )
        }
    }
}

/// The list's top ten: two rows of five posters.
struct StatsTopGridView: View {
    let items: [StatsTopItem]
    let onOpenTitle: (MediaSummary) -> Void

    var body: some View {
        StatsTopGridLayout(square: StatsTopGridMetrics.isSquare(items)) {
            ForEach(items.prefix(StatsTopGridMetrics.capacity)) { item in
                StatsTopGridCell(item: item) { onOpenTitle(item.media) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A grid poster with its rank in the corner, the owner's stars and heart at its foot (and "S2"
/// for a season, which can share its show's artwork). It fills the cell it is given; square art
/// sits on the cell's bottom.
struct StatsTopGridCell: View {
    let item: StatsTopItem
    let action: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let isSquare = PosterSlot.usesSquareArtwork(
                mediaType: item.media.ref.mediaType,
                orientation: item.media.posterOrientation
            )
            Button(action: action) {
                MediaArtwork(
                    url: item.media.displayPosterURL,
                    title: item.media.displayTitle,
                    slot: StatsTopGridMetrics.slot,
                    mediaType: item.media.ref.mediaType,
                    orientation: item.media.posterOrientation,
                    sizeOverride: CGSize(width: width, height: isSquare ? width : width * 1.5)
                )
                .posterHoldMenu(item.media)
                .overlay(alignment: .topLeading) {
                    StatsTopRankBadge(rank: item.rank)
                }
                // Top-trailing: the pill owns the bottom.
                .overlay(alignment: .topTrailing) {
                    if let season = StatsRatedPosterCell.seasonTag(for: item.media.ref) {
                        StatsPosterSeasonTag(text: season)
                    }
                }
                .shadow(color: .black.opacity(0.28), radius: 6, y: 3)
                // Library's pill, smaller by as much as the poster is narrower than Library's.
                .posterMarksPill(
                    Self.marks(for: item),
                    scale: min(1, width / PosterSlot.tagGrid.size.width)
                )
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottom)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(StatsTopSection.accessibilityLabel(for: item))
        .accessibilityAddTraits(.isButton)
    }

    /// The owner's stars and heart on the title, as Highest rated's posters show them.
    static func marks(for item: StatsTopItem) -> LibraryPosterMarks? {
        LibraryPosterMarks.marks(rating: item.stars?.text, liked: item.liked ?? false)
    }
}

/// A poster's rank: a clear Liquid Glass circle in its top-leading corner, the number in white with a soft dark shadow so
/// it reads on light art.
private struct StatsTopRankBadge: View {
    let rank: Int

    var body: some View {
        Text("\(rank)")
            .font(.system(size: 11, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.55), radius: 1.5, y: 0.5)
            .lineLimit(1)
            .frame(width: 20, height: 20)
            .glassEffect(.clear, in: .circle)
            .padding(4)
            .accessibilityHidden(true)
    }
}

/// A season's "S2" or "Specials" on a top corner of its poster, in the same clear glass as the rank.
struct StatsPosterSeasonTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.55), radius: 1.5, y: 0.5)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(minWidth: 20, minHeight: 18)
            .glassEffect(.clear, in: .capsule)
            .padding(4)
            .accessibilityHidden(true)
    }
}

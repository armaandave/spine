import CoreGraphics

/// How the things he holds fit the room they are given. Everything here is worked out from the room's size and what
/// there is to show, never from fixed steps, and drawn nowhere, so the rules are tested without a screen.
nonisolated enum GuideHeldLayout {
    /// The widest a rail or a plate stands, so a big phone doesn't stretch a rail's words into long lines.
    static let maxWidth: CGFloat = 360

    /// The width a rail or a plate takes in `area`.
    static func width(in area: CGSize) -> CGFloat {
        min(max(area.width, 0), maxWidth)
    }

    /// How much something `size` big has to shrink to stand in `area`: 1 when it fits, never more.
    static func scale(toFit size: CGSize, in area: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        return min(1, max(area.height, 0) / size.height, max(area.width, 0) / size.width)
    }

    /// Where his strands take hold of a rail or a plate: a little in from each top corner, on the round of it.
    static let cornerGrips = [CGPoint(x: 0.08, y: 0), CGPoint(x: 0.92, y: 0)]
}

/// How a `titles` answer is drawn.
nonisolated enum GuideTitlesMode: Equatable {
    /// A few titles with nothing said about them, each hanging on its own strand with its bar under it: the opening
    /// page's look.
    case opening
    /// A plate of small posters, the last of them "+N" when there are more than fit.
    case grid
    /// Small posters edge to edge, dissolving at the edges: for "how many".
    case wall

    /// The most titles the opening look takes.
    static let openingCapacity = 4

    /// - Parameters:
    ///   - count: how many titles the answer carries.
    ///   - total: how many there are in all.
    ///   - hasMarks: any of them carries stars, a heart or a number of times.
    ///   - wallMinimum: the fewest posters a wall is made of.
    static func make(count: Int, total: Int, dense: Bool, hasMarks: Bool, wallMinimum: Int) -> GuideTitlesMode {
        if dense { return count >= wallMinimum ? .wall : .grid }
        if (1 ... openingCapacity).contains(count), total <= count, !hasMarks { return .opening }
        return .grid
    }
}

/// The plate a grid of titles stands on: how many posters sit in a row, how many rows the room allows, which posters are
/// drawn and what the last cell says when there are more than fit.
nonisolated struct GuideGridPlan: Equatable {
    /// Between the plate's edge and its posters, as a post's rail has between its edge and its poster.
    static let inset: CGFloat = HomeFeedSpec.railPadding
    /// Stats' Top grid's gaps.
    static let columnGap: CGFloat = 6
    static let rowGap: CGFloat = 8
    /// The width the owner asked the posters to be, about, a quarter or a third smaller than the first design's: a row
    /// takes the whole number of posters that comes closest to it.
    static let targetPosterWidth: CGFloat = 60
    static let columnRange = 3 ... 7

    let columns: Int
    /// A portrait poster's cell: 2:3. An album's cover is as wide and as tall as its width, on the cell's bottom edge.
    let cell: CGSize
    /// The rows the grid uses, which is never more than the room allows.
    let rows: Int
    /// How many titles are drawn.
    let posters: Int
    /// What the last cell says ("+30"), the titles the grid leaves out. Nil when every title is drawn.
    let more: Int?
    /// The plate's size round the rows.
    let plate: CGSize

    /// - Parameters:
    ///   - area: the room between his arms and the dialogue.
    ///   - loaded: how many titles the answer carries, the first of all of them.
    ///   - total: how many titles there are in all.
    ///   - allSquare: every title is an album, so the cells are squares and more rows fit.
    static func make(area: CGSize, loaded: Int, total: Int, allSquare: Bool) -> GuideGridPlan {
        let width = GuideHeldLayout.width(in: area)
        let inner = max(width - 2 * inset, 0)
        let wanted = Int(((inner + columnGap) / (targetPosterWidth + columnGap)).rounded())
        let columns = min(max(wanted, columnRange.lowerBound), columnRange.upperBound)
        let cellWidth = max((inner - columnGap * CGFloat(columns - 1)) / CGFloat(columns), 0)
        let cell = CGSize(width: cellWidth, height: allSquare ? cellWidth : cellWidth * 1.5)

        let room = max(area.height - 2 * inset, 0)
        let fitting = max(Int(((room + rowGap) / (cell.height + rowGap)).rounded(.down)), 1)
        let capacity = columns * fitting

        let total = max(total, loaded)
        let posters: Int
        let more: Int?
        if total <= capacity {
            posters = loaded
            more = total > loaded ? total - loaded : nil
        } else {
            // The last cell is "+N", so one less poster than the room holds.
            posters = min(loaded, capacity - 1)
            more = total - posters
        }
        let cells = posters + (more == nil ? 0 : 1)
        let rows = max(Int((Double(cells) / Double(columns)).rounded(.up)), 1)
        let height = 2 * inset + CGFloat(rows) * cell.height + CGFloat(rows - 1) * rowGap
        return GuideGridPlan(
            columns: columns, cell: cell, rows: rows, posters: posters, more: more,
            plate: CGSize(width: width, height: height)
        )
    }

    /// Where cell `index` starts, in the plate.
    func origin(ofCell index: Int) -> CGPoint {
        CGPoint(
            x: Self.inset + CGFloat(index % columns) * (cell.width + Self.columnGap),
            y: Self.inset + CGFloat(index / columns) * (cell.height + Self.rowGap)
        )
    }
}

/// The opening page's row of posters: each one hangs on its own strand with its bar under it.
struct GuideOpeningPlan: Equatable {
    /// Between two posters, a page margin.
    static let gap: CGFloat = 16
    /// The bar under a poster: thin, a little way below it.
    static let barHeight: CGFloat = 4
    static let barGap: CGFloat = 6

    /// A poster, at most as wide as Home's own strip draws them.
    let posterWidth: CGFloat
    /// The poster's size against Home's, which it is drawn at and scaled down from, so its corners shrink with it.
    let scale: CGFloat

    var size: CGSize { CGSize(width: posterWidth, height: posterWidth * 1.5) }

    static func make(count: Int, area: CGSize) -> GuideOpeningPlan {
        let slot = PosterSlot.homeCarousel.size.width
        let count = max(count, 1)
        let shared = (max(area.width, 0) - gap * CGFloat(count - 1)) / CGFloat(count)
        // A poster leaves room for its bar under it.
        let tall = (max(area.height, 0) - barGap - barHeight) / 1.5
        let width = max(min(slot, shared, tall), 0)
        return GuideOpeningPlan(posterWidth: width, scale: width / slot)
    }

    /// The row's width for `count` posters, so it can be centered.
    func rowWidth(count: Int) -> CGFloat {
        posterWidth * CGFloat(count) + Self.gap * CGFloat(max(count - 1, 0))
    }
}

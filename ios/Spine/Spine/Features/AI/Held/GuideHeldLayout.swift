import CoreGraphics

/// How the things he holds fit the room they are given. Everything here is worked out from the room's size and what
/// there is to show, never from fixed steps, and drawn nowhere, so the rules are tested without a screen.
nonisolated enum GuideHeldLayout {
    /// How much something `size` big has to shrink to stand in `area`: 1 when it fits, never more.
    static func scale(toFit size: CGSize, in area: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        let scale = min(1, max(area.height, 0) / size.height, max(area.width, 0) / size.width)
        // A hair under 1 is the rounding of a size worked out to fit the room exactly, not a reason to shrink.
        return scale > 0.99999 ? 1 : scale
    }

    /// Where his strands take hold of a rail or a plate: a little in from each top corner, on the round of it.
    static let cornerGrips = [CGPoint(x: 0.08, y: 0), CGPoint(x: 0.92, y: 0)]
}

/// How the rails he holds are sized. Home's feed makes a rail's poster as tall as its words, so a log with no stars yet is a
/// thin strip beside one with stars. A rail he holds alone is the one thing in his hands and never that small; rails he
/// holds together are all as tall as the tallest of them.
nonisolated enum GuidePostPlan {
    /// The poster of the feed's rail with a stars line under a one-line title: its author line, title and marks.
    static let aloneArtHeight = HomeFeedSpec.authorHeight + HomeFeedSpec.titleTop + HomeFeedSpec.titleLine
        + HomeFeedSpec.marksTop + HomeFeedSpec.marksHeight

    /// The layouts of `cards`, one under the other, each `width` wide with no room beside it for a cord.
    static func layouts(for cards: [FeedCardModel], width: CGFloat) -> [FeedPostLayout] {
        var height: CGFloat = cards.count == 1 ? aloneArtHeight : 0
        var layouts: [FeedPostLayout] = []
        // A taller poster is a wider one, which narrows its rail's words and can put them on another line, which makes the
        // rail taller still: the heights settle within a few rounds.
        for _ in 0 ..< 4 {
            layouts = cards.map {
                FeedPostLayout.make(for: $0, width: width, railLeft: 0, railRight: 0, minimumArtHeight: height)
            }
            let tallest = layouts.map(\.artHeight).max() ?? 0
            if tallest == height { break }
            height = tallest
        }
        return layouts
    }
}

/// The rails he holds, fitted to the room they are given. They shrink together, but only down to `smallestScale`: below
/// that they give up the lines under each title (a review, the bar), and when they still don't fit some of them stand
/// aside for a "+N more" line, so what is drawn is always big enough to read. A room too small for even one rail at that
/// size is the one case that shrinks it further.
struct GuideRailsPlan: Equatable {
    /// The least the rails shrink to while there is anything else to give up.
    static let smallestScale: CGFloat = 0.8
    /// The "+N more" line's height, which is 13 pt semibold, as the media page says it.
    static let moreHeight: CGFloat = 16

    /// The cards drawn, in order: each as it was or without its detail lines.
    let cards: [FeedCardModel]
    let layouts: [FeedPostLayout]
    /// How many rails stand aside, said in a line after the last, or nil when all of them are drawn.
    let more: Int?
    /// What the rails and the line take before they shrink.
    let size: CGSize
    let scale: CGFloat

    static func make(cards: [FeedCardModel], area: CGSize) -> GuideRailsPlan {
        var plan = fit(cards, leftOut: 0, in: area)
        guard plan.scale < smallestScale else { return plan }
        // Without the lines under each title, then fewer of them.
        let plain = cards.map(withoutDetails)
        plan = fit(plain, leftOut: 0, in: area)
        var shown = cards.count - 1
        while plan.scale < smallestScale, shown >= 1 {
            plan = fit(Array(plain.prefix(shown)), leftOut: cards.count - shown, in: area)
            shown -= 1
        }
        return plan
    }

    private static func fit(_ cards: [FeedCardModel], leftOut: Int, in area: CGSize) -> GuideRailsPlan {
        let layouts = GuidePostPlan.layouts(for: cards, width: area.width)
        var height = layouts.reduce(0) { $0 + $1.height } + HomeFeedSpec.postGap * CGFloat(max(layouts.count - 1, 0))
        if leftOut > 0 { height += HomeFeedSpec.postGap + moreHeight }
        let size = CGSize(width: area.width, height: height)
        return GuideRailsPlan(
            cards: cards, layouts: layouts, more: leftOut > 0 ? leftOut : nil, size: size,
            scale: GuideHeldLayout.scale(toFit: size, in: area)
        )
    }

    /// The card with only its author line, title and marks: no review, spoiler chip or favorite, no bar.
    private static func withoutDetails(_ card: FeedCardModel) -> FeedCardModel {
        var card = card
        card.details = []
        card.meter = nil
        return card
    }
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
///
/// When every title is drawn the plate is balanced: as wide as its posters, which are made slightly smaller when that lets
/// them all stand in the room (eleven are six and five in two rows), with a short last row centered under the others. When
/// some are left out the plate fills the width: five columns, or six when five would leave the posters bigger than
/// `tallestFillingPoster`, as many rows as the room holds, and "+N" in the last cell for four titles or more.
nonisolated struct GuideGridPlan: Equatable {
    /// Between the plate's edge and its posters, as a post's rail has between its edge and its poster.
    static let inset: CGFloat = HomeFeedSpec.railPadding
    static let columnGap = StatsTopGridMetrics.columnGap
    static let rowGap = StatsTopGridMetrics.rowGap
    /// The widest a poster stands in a balanced plate.
    static let posterWidth: CGFloat = 60
    /// The narrowest a poster is made so that every title stands in the room: six columns on the narrowest phone.
    static let narrowestPosterWidth: CGFloat = 48
    static let columnRange = 3 ... 6
    /// How much of a row the last one has to fill, or it reads as left over: three under six stand centered, one never does.
    static let shortestLastRow = 0.5
    /// The fewest titles "+N" stands for: "+2" is a cell spent on a number, so it leaves out a few more.
    static let fewestLeftOut = 4
    /// The columns of a plate that leaves titles out, and the poster width above which it takes one more.
    static let fillingColumns = 5
    static let tallestFillingPoster: CGFloat = 62

    /// How many posters stand in a row. A plate of one row is only as wide as its posters.
    let columns: Int
    /// A portrait poster's cell: 2:3. An album's cover is as wide and as tall as its width, on the cell's bottom edge.
    let cell: CGSize
    /// The rows the grid uses, which is never more than the room allows.
    let rows: Int
    /// How many titles are drawn.
    let posters: Int
    /// What the last cell says ("+30"), the titles the grid leaves out. Nil when every title is drawn.
    let more: Int?
    /// How many cells stand in the last row.
    let lastRow: Int
    /// The plate's size round the rows.
    let plate: CGSize

    /// How much of its row the last row fills.
    var lastRowFill: Double {
        rows == 1 || lastRow == 0 ? 1 : Double(lastRow) / Double(columns)
    }

    /// - Parameters:
    ///   - area: the room between his arms and the dialogue.
    ///   - loaded: how many titles the answer carries, the first of all of them.
    ///   - total: how many titles there are in all.
    ///   - allSquare: every title is an album, so the cells are squares and more rows fit.
    static func make(area: CGSize, loaded: Int, total: Int, allSquare: Bool) -> GuideGridPlan {
        let inner = max(area.width - 2 * inset, 0)
        let room = max(area.height - 2 * inset, 0)
        let loaded = max(loaded, 0)
        let total = max(total, loaded)

        if total <= loaded, let plate = balanced(inner: inner, room: room, count: loaded, allSquare: allSquare) {
            return plate
        }
        return filling(inner: inner, room: room, loaded: loaded, total: total, allSquare: allSquare)
    }

    /// The plate for every title: the columns and the poster size that fit them in the room with a last row that doesn't
    /// read as left over, or nil when no such plate fits them all.
    private static func balanced(inner: CGFloat, room: CGFloat, count: Int, allSquare: Bool) -> GuideGridPlan? {
        let tall: CGFloat = allSquare ? 1 : 1.5
        var plates: [GuideGridPlan] = []
        for columns in columnRange {
            let widest = min(posterWidth, (inner - columnGap * CGFloat(columns - 1)) / CGFloat(columns))
            guard widest >= narrowestPosterWidth else { continue }
            var widths = [widest]
            // When the rows the titles need don't fit at that size, the same columns at the size they do fit at.
            let rows = CGFloat((count + columns - 1) / columns)
            let fits = (room - (rows - 1) * rowGap) / (rows * tall)
            if count > 0, fits >= narrowestPosterWidth, fits < widest { widths.append(fits) }
            for width in widths {
                let cell = CGSize(width: width, height: width * tall)
                guard count <= columns * rowsFitting(room: room, cellHeight: cell.height) else { continue }
                let plate = laidOut(columns: columns, cell: cell, posters: count, more: nil)
                if plate.lastRowFill >= shortestLastRow { plates.append(plate) }
            }
        }
        return plates.max { $0.rank.lexicographicallyPrecedes($1.rank) }
    }

    /// The plate that leaves titles out: it fills the width in five columns, or six when five would leave the posters
    /// bigger than `tallestFillingPoster`, takes as many rows as the room holds and ends in "+N". It draws every title the
    /// answer carries that has a cell, and "+N" never stands alone in a row.
    private static func filling(inner: CGFloat, room: CGFloat, loaded: Int, total: Int, allSquare: Bool) -> GuideGridPlan {
        func poster(_ columns: Int) -> CGFloat { (inner - columnGap * CGFloat(columns - 1)) / CGFloat(columns) }
        var columns = poster(fillingColumns) > tallestFillingPoster ? fillingColumns + 1 : fillingColumns
        // A room too narrow for posters of the narrowest width has fewer columns.
        while columns > columnRange.lowerBound, poster(columns) < narrowestPosterWidth { columns -= 1 }
        let width = max(poster(columns), 0)
        let cell = CGSize(width: width, height: allSquare ? width : width * 1.5)
        let capacity = columns * rowsFitting(room: room, cellHeight: cell.height)
        // "+N" stands for `fewestLeftOut` titles at least, so a few posters give up their cells to it when fewer would be
        // left out.
        var posters = max(min(loaded, capacity - 1, total - fewestLeftOut), 0)
        if posters > 0, posters % columns == 0 { posters -= 1 }
        return laidOut(columns: columns, cell: cell, posters: posters, more: total - posters)
    }

    /// How many rows of `cellHeight` the room holds, at least one.
    private static func rowsFitting(room: CGFloat, cellHeight: CGFloat) -> Int {
        // A hair over, so a size worked out to fit exactly doesn't lose its last row to rounding.
        max(Int(((room + rowGap) / (cellHeight + rowGap) + 0.0001).rounded(.down)), 1)
    }

    /// The plate for `posters` posters and, when there are more, "+N" after them, `columns` to a row.
    private static func laidOut(columns: Int, cell: CGSize, posters: Int, more: Int?) -> GuideGridPlan {
        let cells = posters + (more == nil ? 0 : 1)
        let across = max(min(columns, cells), 1)
        let rows = max((cells + across - 1) / across, 1)
        let width = 2 * inset + CGFloat(across) * cell.width + CGFloat(across - 1) * columnGap
        let height = 2 * inset + CGFloat(rows) * cell.height + CGFloat(rows - 1) * rowGap
        return GuideGridPlan(
            columns: across, cell: cell, rows: rows, posters: posters, more: more,
            lastRow: cells - (rows - 1) * across, plate: CGSize(width: width, height: height)
        )
    }

    /// What decides between two balanced plates, most important first: the bigger poster (to the point: a fraction of one
    /// is no size), the fewer rows, the fuller last row.
    private var rank: [Double] {
        [Double(cell.width.rounded()), -Double(rows), lastRowFill]
    }

    /// Where cell `index` starts, in the plate. A short last row is centered.
    func origin(ofCell index: Int) -> CGPoint {
        let row = index / columns
        var x = Self.inset + CGFloat(index % columns) * (cell.width + Self.columnGap)
        if row == rows - 1, lastRow < columns {
            x += CGFloat(columns - lastRow) * (cell.width + Self.columnGap) / 2
        }
        return CGPoint(x: x, y: Self.inset + CGFloat(row) * (cell.height + Self.rowGap))
    }
}

/// The opening page's row of posters: each one hangs on its own strand with its bar under it, the size Home's own row
/// draws them, so four fill the width they are given.
nonisolated struct GuideOpeningPlan: Equatable {
    /// Between two posters: Home's closed row has them 8 pt apart.
    static let gap: CGFloat = HomeDesign.Metric.stripStep - HomeDesign.Metric.stripPoster.width
    /// The bar under a poster: thin, a little way below it.
    static let barHeight: CGFloat = 6
    static let barGap: CGFloat = 6

    /// A poster, never wider than Home's carousel poster, which it is drawn at and scaled down from.
    let posterWidth: CGFloat

    var size: CGSize { CGSize(width: posterWidth, height: posterWidth * 1.5) }

    /// The posters are sized as if there were four, so one title is as big as each of four.
    static func make(area: CGSize) -> GuideOpeningPlan {
        let slot = HomeDesign.Metric.carouselPoster.width
        let capacity = CGFloat(GuideTitlesMode.openingCapacity)
        let shared = (max(area.width, 0) - gap * (capacity - 1)) / capacity
        // A poster leaves room for its bar under it.
        let tall = (max(area.height, 0) - barGap - barHeight) / 1.5
        return GuideOpeningPlan(posterWidth: max(min(slot, shared, tall), 0))
    }

    /// The row's width for `count` posters, so it can be centered.
    func rowWidth(count: Int) -> CGFloat {
        posterWidth * CGFloat(count) + Self.gap * CGFloat(max(count - 1, 0))
    }
}

/// The posters he offers to choose between, one on each arm: in a row, or two rows from five.
nonisolated struct GuideChoicePlan: Equatable {
    /// Between two posters, wide enough for a strand to come down between them.
    static let gap: CGFloat = 12
    /// The widest a poster stands.
    static let widest: CGFloat = 104
    /// From a poster to the line under it.
    static let lineGap: CGFloat = 6
    /// The line under a poster: one line of 13 pt, which keeps its size whatever the text size.
    static let lineHeight: CGFloat = 16
    static let rowGap: CGFloat = 14
    /// The most posters in a row.
    static let perRow = 4

    let posterWidth: CGFloat
    let rows: [Range<Int>]
    /// A row's height: the poster and the line under it.
    let rowHeight: CGFloat

    var size: CGSize { CGSize(width: posterWidth, height: posterWidth * 1.5) }

    /// - Parameters:
    ///   - count: how many posters he offers.
    ///   - area: the room between his arms and the dialogue.
    static func make(count: Int, area: CGSize) -> GuideChoicePlan {
        let count = max(count, 1)
        // Up to four stand in one row; five and six in two rows of as even a count as they allow.
        let rowCount = (count + perRow - 1) / perRow
        let across = (count + rowCount - 1) / rowCount
        var rows: [Range<Int>] = []
        var start = 0
        while start < count {
            let end = min(start + across, count)
            rows.append(start ..< end)
            start = end
        }
        let shared = (max(area.width, 0) - gap * CGFloat(across - 1)) / CGFloat(across)
        // Every row is a poster and its line; the posters are 2:3.
        let tall = (max(area.height, 0) - CGFloat(rowCount - 1) * rowGap - CGFloat(rowCount) * (lineGap + lineHeight))
            / (1.5 * CGFloat(rowCount))
        let posterWidth = max(min(widest, shared, tall), 0)
        return GuideChoicePlan(posterWidth: posterWidth, rows: rows, rowHeight: posterWidth * 1.5 + lineGap + lineHeight)
    }

    /// A row's width, so it can be centered.
    func rowWidth(_ row: Range<Int>) -> CGFloat {
        posterWidth * CGFloat(row.count) + Self.gap * CGFloat(max(row.count - 1, 0))
    }

    /// How far the poster at `index` moves, in a room `width` wide, to hang where a poster alone does: in the middle, on
    /// the bottom row.
    func slide(of index: Int, width: CGFloat) -> CGSize {
        guard let rowIndex = rows.firstIndex(where: { $0.contains(index) }) else { return .zero }
        let row = rows[rowIndex]
        let left = (width - rowWidth(row)) / 2 + CGFloat(index - row.lowerBound) * (posterWidth + Self.gap)
        return CGSize(
            width: width / 2 - (left + posterWidth / 2),
            height: CGFloat(rows.count - 1 - rowIndex) * (rowHeight + Self.rowGap)
        )
    }
}

/// Which poster of a list's strip is brought to the middle so the one that changed shows.
enum GuideListPlan {
    /// The strip's own metrics, `CustomListRail`'s.
    static let posterWidth = PosterSlot.listRail.size.width
    static let spacing = CustomListRailMetrics.spacing
    static let inset = CustomListRailMetrics.inset

    /// The poster to scroll to the middle of a card `width` wide, or nil when the first one that changed already stands in
    /// full view without scrolling.
    static func scrollTarget(changed indexes: [Int], width: CGFloat) -> Int? {
        guard let first = indexes.min() else { return nil }
        let end = inset + CGFloat(first) * (posterWidth + spacing) + posterWidth
        return end <= width - inset ? nil : first
    }
}

/// The suggestions' carousel: Home's Trending tile, laid out in the room he gives it. Everything is in the tile's own
/// coordinates (the ones Home's poses are made in) until `areaRect` puts it in the room. A tile too big for the room shrinks
/// to fit, from its top, and its rows stand in the middle of what is left.
nonisolated struct GuideSuggestPlan: Equatable {
    /// Where the title block ends. No rail stands under it, so the tile is as tall as that.
    static let tileHeight: CGFloat = HomeDesign.Metric.trendingTitleTop + HomeDesign.Metric.trendingTitleHeight
        + HomeDesign.Metric.trendingInfoGap + HomeDesign.Metric.trendingInfoHeight
    /// Home keeps 70 pt over the posters for its header; here only the close button's circle is over them, so the rest is
    /// taken off the top.
    static let trim: CGFloat = TileGeometry.top - TileGeometry.closeSize
    /// The tile's height once the top is trimmed.
    static let openHeight: CGFloat = tileHeight - trim
    /// The closed row's top: its posters hang from the line the open carousel's middle poster hangs from, so the strands
    /// that hold the row are holding the poster it opens into, and opening is a zoom downward from that line.
    static let closedTop: CGFloat = TileGeometry.top
    /// How many posters the closed row stands.
    static let rowCount = TileGeometry.fanMountedCount
    /// The widest a poster of the closed row is: the open carousel's are 120 pt in the middle and about 100 beside it.
    static let posterWidthCap: CGFloat = 108
    /// What lies between two posters of the row.
    static let gap: CGFloat = HomeDesign.Metric.stripStep - HomeDesign.Metric.stripPoster.width
    /// How much of the poster after the row shows past the room's edge, as a share of its width, when there is one.
    static let peekShare: CGFloat = 0.3

    /// The room he gives it.
    let area: CGSize
    /// How many suggestions there are.
    let count: Int

    /// The width the tile is laid out at: Home's rows span the page's content width, and this is the room's.
    var width: CGFloat { max(area.width, 0) }

    static func make(area: CGSize, count: Int) -> GuideSuggestPlan {
        GuideSuggestPlan(area: area, count: count)
    }

    /// How many posters the closed row stands.
    var shown: Int { min(max(count, 0), Self.rowCount) }

    /// More suggestions than the row stands: the next one peeks in from the edge, as Home's rows run off the screen.
    var peeks: Bool { count > Self.rowCount }

    /// A poster of the closed row, in the tile's coordinates: as wide as the room lets three be (with the next one peeking,
    /// a little less), never wider than the cap.
    var poster: CGSize {
        let room = peeks
            ? (width - Self.gap) / (CGFloat(Self.rowCount) + Self.peekShare)
            : (width - Self.gap * CGFloat(Self.rowCount - 1)) / CGFloat(Self.rowCount)
        let wide = max(min(Self.posterWidthCap, room), 0)
        return CGSize(width: wide, height: wide * 1.5)
    }

    /// From one poster of the row to the next.
    var step: CGFloat { poster.width + Self.gap }

    /// The closed row's width: the posters it stands, 8 pt apart (the one that peeks is not in it).
    var rowWidth: CGFloat {
        poster.width * CGFloat(shown) + Self.gap * CGFloat(max(shown - 1, 0))
    }

    /// The closed row's foot, in the tile once the top is trimmed.
    var closedBottom: CGFloat { Self.closedTop + poster.height - Self.trim }

    /// How much the tile shrinks, never more than to fit: closed it is the row, open the whole carousel and its words.
    func scale(open: Bool) -> CGFloat {
        let height = max(area.height, 0)
        if open { return min(1, height / Self.openHeight) }
        return min(1, height / max(poster.height, 1))
    }

    /// Where the trimmed top of the tile is in the room. The open carousel and the closed row both hang at the bottom of it,
    /// as everything he holds does.
    func top(open: Bool) -> CGFloat {
        let scale = scale(open: open)
        return area.height - (open ? Self.openHeight : closedBottom) * scale
    }

    /// A rectangle of the tile (in its own coordinates), in the room.
    func areaRect(_ rect: CGRect, open: Bool) -> CGRect {
        let scale = scale(open: open)
        return CGRect(
            x: width / 2 + (rect.minX - width / 2) * scale,
            y: top(open: open) + (rect.minY - Self.trim) * scale,
            width: rect.width * scale,
            height: rect.height * scale
        )
    }

    /// The closed row in the room: the posters it stands side by side, in the middle.
    var closedRow: CGRect {
        areaRect(CGRect(x: (width - rowWidth) / 2, y: Self.closedTop, width: rowWidth, height: poster.height), open: false)
    }

    /// What he holds in the room: the row while it is closed, and the middle poster of the carousel once it is open. Both
    /// are as wide as the row and in its place across the room, so opening only moves his hold up and down.
    func rest(open: Bool) -> CGRect {
        let row = closedRow
        guard open else { return row }
        let middle = areaRect(middlePoster, open: true)
        return CGRect(x: row.minX, y: middle.minY, width: row.width, height: middle.height)
    }

    /// Where his strands take hold of the closed row (the top of each poster, as a share of the row's width) and of the
    /// open carousel (the top of the middle poster).
    func grips(open: Bool) -> [CGPoint] {
        guard !open, rowWidth > 0 else { return [CGPoint(x: 0.5, y: 0)] }
        return (0 ..< shown).map { place in
            CGPoint(x: (CGFloat(place) * step + poster.width / 2) / rowWidth, y: 0)
        }
    }

    /// The point of the tile his strands hold in both states, in the tile: the middle of the line the posters hang from.
    var anchor: CGPoint {
        CGPoint(x: width / 2, y: Self.closedTop)
    }

    /// Where the tile's own top-left corner is in the room, before it is scaled about its anchor. Opening or closing moves
    /// his hold, and he glides what he holds to its new place: the tile is laid out there at once, and his glide is what
    /// carries it, with his strands, from where it was.
    func origin(open: Bool) -> CGPoint {
        let rest = rest(open: open)
        return CGPoint(x: rest.midX - anchor.x, y: rest.minY - anchor.y)
    }

    /// How far the carousel has to move at open progress `p` for the middle poster to stay on its line. Home places its posters
    /// under a header that shrinks as a tile opens, and the whole section moves with the header; this tile has no header and
    /// does not move, so the middle poster would rise above its line mid-way and settle back. The others keep Home's way of
    /// trailing the middle one.
    static func headerTerm(p: CGFloat, layout: HomeHeaderLayout) -> CGFloat {
        let rest = OpenPose.header(p: 0, layout: layout).height
        let open = OpenPose.header(p: 1, layout: layout).height
        let height = OpenPose.header(p: p, layout: layout).height
        return (height - rest) - (open - rest) * OpenPose.posterProgress(p, delay: 0)
    }

    /// The middle poster of the open carousel, in the tile.
    var middlePoster: CGRect {
        CGRect(
            x: (width - TileGeometry.posterSize.width) / 2, y: TileGeometry.top,
            width: TileGeometry.posterSize.width, height: TileGeometry.posterSize.height
        )
    }
}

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

    /// How much the tile shrinks, never more than to fit: closed it is the row, open the whole carousel and its words.
    func scale(open: Bool) -> CGFloat {
        let height = max(area.height, 0)
        if open { return min(1, height / Self.openHeight) }
        return min(1, height / max(poster.height, 1))
    }

    /// How much the closed row shrinks with the keyboard (`small`, 0 to 1): from what fits the room to a row of posters 64 pt
    /// tall.
    func closedScale(small: CGFloat) -> CGFloat {
        let fitting = scale(open: false)
        let little = min(fitting, GuideRowPlan.smallHeight / max(poster.height, 1))
        return fitting + (little - fitting) * min(max(small, 0), 1)
    }

    /// A poster is held once it is this much there. One still fading in or out passes through the room on its way (the next
    /// poster, folded away behind the row, or one leaving for the far end of the carousel) and his strands would reach for it
    /// for a few frames and let go.
    static let heldOpacity = 0.75

    /// The top centre of each poster his strands hold, in the tile's coordinates (the tile as it is drawn, before it is scaled),
    /// left to right, at open progress `p` with the carousel `position` places along the list (`HomeTilesState.scrollPosition`).
    /// They are the places `PosterOpenPose` draws the posters at, so a strand stays on its own poster as the tile opens, closes
    /// and is swiped, as the strands of Home's carousel do. A poster is held while it shows in the room.
    /// - Parameters:
    ///   - rest: the title the closed row stands on.
    ///   - lifts: how far each poster's art sits below the top of its 120 x 180 frame (a square cover is in the middle of it).
    ///   - swipeOpened: a swipe on the closed row opened the tile, so the row follows the finger as the posters leave it.
    func strandTops(
        p: CGFloat, position: CGFloat, rest: Int, lifts: [CGFloat], swipeOpened: Bool, layout: HomeHeaderLayout
    ) -> [(index: Int, point: CGPoint)] {
        let row = carouselRow(layout: layout)
        let shift = Self.headerTerm(p: p, layout: layout)
        var tops: [(index: Int, point: CGPoint)] = []
        for (index, lift) in lifts.enumerated() {
            let fan = row.fan(index: index, rest: rest, count: lifts.count, side: 1, contentWidth: width)
            let closed = OpenPose.Closed(
                top: CGPoint(x: HomeDesign.Metric.pageMargin + fan.x + fan.width / 2, y: layout.rowTop + fan.y),
                scale: fan.width / TileGeometry.posterSize.width, opacity: fan.opacity, dim: 1 - fan.brightness
            )
            let d = CGFloat(index) - position
            let spec = PosterOpenPose.Spec(
                tile: .trending, fallback: d, active: true, contentWidth: width, layout: layout, closed: closed, lift: lift,
                followFrom: swipeOpened ? CGFloat(index - rest) : nil
            )
            let (placed, local) = spec.pose(p: p, d: d)
            guard placed.opacity > Self.heldOpacity, local.x >= 0, local.x <= width else { continue }
            // Once the tile is open a square cover sits in the middle of its frame: the strand ties to the cover's top.
            tops.append((index, CGPoint(x: local.x, y: local.y + shift + lift * placed.scale * placed.along)))
        }
        return tops.sorted { $0.point.x < $1.point.x }
    }

    /// The point of the tile his strands hold in both states, in the tile: the middle of the line the posters hang from.
    var anchor: CGPoint {
        CGPoint(x: width / 2, y: Self.closedTop)
    }

    /// The closed row's posters as they stand in the room, where the buttons over them are.
    var row: TileClosedRow {
        .centered(top: Self.closedTop, poster: poster, step: step, peeks: peeks)
    }

    /// The same row as the carousel is given it. Home's posters rise with a header that shrinks as a tile opens, each after its
    /// own wait. This tile has no header, so the row is given that rise beforehand and `headerTerm` takes it out again: what
    /// is left of every poster's way is the straight line from the row to its place.
    func carouselRow(layout: HomeHeaderLayout) -> TileClosedRow {
        .centered(top: Self.closedTop - Self.headerTerm(p: 0, layout: layout), poster: poster, step: step, peeks: peeks)
    }

    /// How far the carousel has to move at open progress `p`: what is left of Home's header shrinking (see `carouselRow`).
    static func headerTerm(p: CGFloat, layout: HomeHeaderLayout) -> CGFloat {
        OpenPose.header(p: p, layout: layout).height - OpenPose.header(p: 1, layout: layout).height
    }

    /// The middle poster of the open carousel, in the tile.
    var middlePoster: CGRect {
        CGRect(
            x: (width - TileGeometry.posterSize.width) / 2, y: TileGeometry.top,
            width: TileGeometry.posterSize.width, height: TileGeometry.posterSize.height
        )
    }
}

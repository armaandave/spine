import CoreGraphics
import Foundation
import UIKit

/// The numbers of the feed's posts, from the design (written at a 430 pt phone; only the width of a post's text column,
/// and so how many lines its words take and how big its art is, changes with the phone).
nonisolated enum HomeFeedSpec {
    /// From the Friends heading to the first post.
    static let friendsToFirstPost: CGFloat = 16
    /// Between rails, and what the last rail of a day adds before the next day's first (18 pt in all). The gap is all
    /// that marks a new day: each post says its own day.
    static let postGap: CGFloat = 6
    static let dayEndGap: CGFloat = 12

    /// Each post sits on its own glass rail: its left edge 16 pt right of the cord, its right edge at the page margin, radius
    /// 20, 12 pt of padding at the sides and 9 pt above and below.
    static let railLeft: CGFloat = HomeSectionSpec.cordX + 16
    static let railRightInset: CGFloat = HomeDesign.Metric.pageMargin
    static let railRadius: CGFloat = 20
    static let railPadding: CGFloat = 12
    static let railPaddingY: CGFloat = 9

    /// A post's art is exactly as tall as the words beside it: a poster 2:3, the square art of an album or a game, or a
    /// Planning day's fan of two or three 2:3 posters, each a sixth of the height right of the one before.
    static let posterAspect: CGFloat = 2.0 / 3
    static let fanStepShare: CGFloat = 1.0 / 6

    /// How wide `art` is for each point of its height.
    static func artAspect(_ art: FeedCardArtSpec) -> CGFloat {
        if art.fanCount > 1 { return posterAspect + fanStepShare * CGFloat(art.fanCount - 1) }
        return art.isSquare ? 1 : posterAspect
    }

    static let posterRadius: CGFloat = 4
    /// The poster and the text column are this far apart.
    static let textGap: CGFloat = 12

    // The text column, top to bottom.
    static let authorHeight: CGFloat = 16
    static let titleTop: CGFloat = 2
    static let titleLine: CGFloat = 18
    static let marksTop: CGFloat = 3
    static let marksHeight: CGFloat = 20
    static let detailsTop: CGFloat = 5
    static let detailsGap: CGFloat = 3
    static let textLine: CGFloat = 17
    static let meterTop: CGFloat = 12
    /// From a bar to the note under it.
    static let noteTop: CGFloat = 8
    /// The like and comment counts sit on the author line, this far after the day.
    static let countsGap: CGFloat = 10
    static let countsHeight: CGFloat = 11

    // Fonts are read-only once made.
    nonisolated(unsafe) static let titleFont = UIFont.systemFont(ofSize: 15, weight: .bold)
    nonisolated(unsafe) static let tagFont = UIFont.systemFont(ofSize: 15, weight: .semibold)
    nonisolated(unsafe) static let reviewFont = UIFont.systemFont(ofSize: 13, weight: .regular)
    nonisolated(unsafe) static let quietFont = UIFont.systemFont(ofSize: 13, weight: .semibold)
}

/// How a post lays out: how many lines its title and its words take in the text column, so how tall the column is, and
/// the art exactly that tall beside it. Worked out from the card and the phone's width alone, so every row has a fixed
/// height before it is drawn.
nonisolated struct FeedPostLayout: Equatable {
    /// One line under the marks: a line of words and how many lines it takes.
    struct Detail: Equatable {
        let row: FeedDetailRow
        let lines: Int

        var height: CGFloat {
            CGFloat(lines) * HomeFeedSpec.textLine
        }
    }

    /// The art's size: as tall as the text column, as wide as its shape needs.
    let posterSize: CGSize
    let textLeft: CGFloat
    let textWidth: CGFloat
    let titleLines: Int
    let hasMarks: Bool
    let details: [Detail]
    /// The meter's own height, or nil without a meter.
    let meterHeight: CGFloat?
    /// The words go under the meter (a progress note), not over it.
    var detailsFollowMeter = false
    /// The rail's room on each side in the width it was made for: Home's cord and page margin, or none where a rail
    /// stands alone (the AI tab's).
    var railLeft: CGFloat = HomeFeedSpec.railLeft
    var railRight: CGFloat = HomeFeedSpec.railRightInset
    /// A rail that stands alone (the AI tab's) can be made taller than its words are: its art is at least this tall and
    /// its words are centered beside it. 0, as in Home's feed, leaves the art exactly as tall as the words.
    var minimumArtHeight: CGFloat = 0

    /// The text column's height: its author, title, marks, words and meter.
    var textHeight: CGFloat {
        var height = HomeFeedSpec.authorHeight + HomeFeedSpec.titleTop + CGFloat(titleLines) * HomeFeedSpec.titleLine
        if hasMarks { height += HomeFeedSpec.marksTop + HomeFeedSpec.marksHeight }
        for (index, detail) in details.enumerated() {
            height += topMargin(ofDetail: index) + detail.height
        }
        if let meterHeight { height += HomeFeedSpec.meterTop + meterHeight }
        return height
    }

    /// The gap over a line of words.
    func topMargin(ofDetail index: Int) -> CGFloat {
        guard index == 0 else { return HomeFeedSpec.detailsGap }
        return detailsFollowMeter && meterHeight != nil ? HomeFeedSpec.noteTop : HomeFeedSpec.detailsTop
    }

    /// The art's height: the text's, or `minimumArtHeight` when that is more.
    var artHeight: CGFloat { max(textHeight, minimumArtHeight) }

    /// How far the text column starts under the art's top: none when it is as tall, else half what it is short, so it
    /// stands in the middle beside the art.
    var textInset: CGFloat { ((artHeight - textHeight) / 2).rounded(.down) }

    /// The rail's height: the art (the text is as tall, unless it is made taller) and the padding above and below.
    var height: CGFloat { artHeight + 2 * HomeFeedSpec.railPaddingY }

    /// The words decide how tall a post is and its art is exactly as tall. The art's width narrows the column, which can
    /// only make the words take more lines, so this starts from the art for the fewest lines the words can take (one
    /// each, often what they do take, so one measuring is enough) and lets the art grow until the two agree. A rail made
    /// at least `minimumArtHeight` tall (never Home's) has its art that tall and its words centered beside it.
    static func make(
        for card: FeedCardModel, width: CGFloat, railLeft: CGFloat = HomeFeedSpec.railLeft,
        railRight: CGFloat = HomeFeedSpec.railRightInset, minimumArtHeight: CGFloat = 0
    ) -> FeedPostLayout {
        let aspect = HomeFeedSpec.artAspect(card.art)
        let fewest = FeedPostLayout(
            posterSize: .zero, textLeft: 0, textWidth: 0, titleLines: 1, hasMarks: rendersMarks(card.headline),
            details: card.details.map { Detail(row: $0, lines: 1) },
            meterHeight: card.meter.map { ProgressMeterMetrics.height(for: $0.kind) },
            detailsFollowMeter: card.detailsFollowMeter,
            minimumArtHeight: minimumArtHeight
        )
        var artWidth = (fewest.artHeight * aspect).rounded()
        var layout = make(
            for: card, width: width, artWidth: artWidth, railLeft: railLeft, railRight: railRight,
            minimumArtHeight: minimumArtHeight
        )
        for _ in 0 ..< 8 {
            let fits = (layout.artHeight * aspect).rounded()
            if fits == artWidth { break }
            artWidth = fits
            layout = make(
                for: card, width: width, artWidth: artWidth, railLeft: railLeft, railRight: railRight,
                minimumArtHeight: minimumArtHeight
            )
        }
        return layout.withPoster(CGSize(width: artWidth, height: layout.artHeight))
    }

    private func withPoster(_ size: CGSize) -> FeedPostLayout {
        FeedPostLayout(
            posterSize: size, textLeft: textLeft, textWidth: textWidth, titleLines: titleLines, hasMarks: hasMarks,
            details: details, meterHeight: meterHeight, detailsFollowMeter: detailsFollowMeter, railLeft: railLeft,
            railRight: railRight,
            minimumArtHeight: minimumArtHeight
        )
    }

    /// The post's words in the column left beside art `artWidth` wide.
    private static func make(
        for card: FeedCardModel, width: CGFloat, artWidth: CGFloat, railLeft: CGFloat, railRight: CGFloat,
        minimumArtHeight: CGFloat
    ) -> FeedPostLayout {
        let textLeft = railLeft + HomeFeedSpec.railPadding + artWidth + HomeFeedSpec.textGap
        let textWidth = max(width - railRight - HomeFeedSpec.railPadding - textLeft, 80)

        let title = NSMutableAttributedString(
            string: card.title, attributes: [.font: HomeFeedSpec.titleFont]
        )
        if let tag = card.tag ?? card.seasonTag {
            title.append(NSAttributedString(string: " " + tag, attributes: [.font: HomeFeedSpec.tagFont]))
        }
        let titleLines = lineCount(of: title, width: textWidth, maxLines: 2, lineHeight: HomeFeedSpec.titleFont.lineHeight)

        let details = card.details.map { row -> Detail in
            switch row {
            case .favorite:
                return Detail(row: row, lines: 1)
            case let .review(text, _), let .spoilers(text, _):
                return Detail(
                    row: row,
                    lines: lineCount(
                        of: NSAttributedString(string: text, attributes: [.font: HomeFeedSpec.reviewFont]),
                        width: textWidth, maxLines: 2, lineHeight: HomeFeedSpec.reviewFont.lineHeight
                    )
                )
            case let .quiet(text, lines):
                return Detail(
                    row: row,
                    lines: lineCount(
                        of: NSAttributedString(string: text, attributes: [.font: HomeFeedSpec.quietFont]),
                        width: textWidth, maxLines: max(lines, 1), lineHeight: HomeFeedSpec.quietFont.lineHeight
                    )
                )
            }
        }

        return FeedPostLayout(
            posterSize: CGSize(width: artWidth, height: 0),
            textLeft: textLeft,
            textWidth: textWidth,
            titleLines: titleLines,
            hasMarks: rendersMarks(card.headline),
            details: details,
            meterHeight: card.meter.map { ProgressMeterMetrics.height(for: $0.kind) },
            detailsFollowMeter: card.detailsFollowMeter,
            railLeft: railLeft,
            railRight: railRight,
            minimumArtHeight: minimumArtHeight
        )
    }

    /// Whether the marks line has anything to say.
    static func rendersMarks(_ headline: FeedHeadline?) -> Bool {
        switch headline {
        case nil:
            false
        case let .marks(starSymbols, liked, rewatch, _, amount, check)?:
            !starSymbols.isEmpty || liked || rewatch || amount != nil || check
        case .progress?, .started?:
            true
        case let .moves(pills, _)?:
            !pills.isEmpty
        case let .status(words, _)?:
            !words.isEmpty
        }
    }

    /// How many lines `text` takes in a column `width` wide, from 1 to `maxLines`.
    static func lineCount(of text: NSAttributedString, width: CGFloat, maxLines: Int, lineHeight: CGFloat) -> Int {
        guard text.length > 0, lineHeight > 0 else { return 1 }
        let box = text.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        // A little room for the box's rounding: a box 17.02 tall on a 17 pt line is one line.
        let lines = Int((box.height / lineHeight - 0.05).rounded(.up))
        return min(max(lines, 1), max(maxLines, 1))
    }
}

/// One row of Home's feed under the page top: a post.
nonisolated struct FeedRowModel: Identifiable, Equatable {
    enum Kind: Equatable {
        /// The card, its layout, where it is in the feed's list of cards, and whether it is the last post of its day.
        case post(FeedCardModel, FeedPostLayout, cardIndex: Int, endsDay: Bool)
    }

    let id: String
    let kind: Kind
    /// The row's whole height, the spacing under it included, so rows meet with no gap and the lines through them are
    /// continuous.
    let height: CGFloat
    /// Where the row starts under the first row's top (the page top's bottom edge), so the spine in it carries on from the
    /// row before.
    var top: CGFloat = 0
    /// The feed's last row: the spine ends with it.
    var endsCord = false
}

nonisolated enum FeedRows {
    /// The feed's rows: one per post, with a little more room after the last post of each day. A post that has no day
    /// (an old row with no date) follows the post before it with no extra room.
    static func make(entries: [FeedCardModel], width: CGFloat) -> [FeedRowModel] {
        var rows: [FeedRowModel] = []
        rows.reserveCapacity(entries.count)
        var top: CGFloat = 0
        func append(_ row: FeedRowModel) {
            var row = row
            row.top = top
            top += row.height
            rows.append(row)
        }
        for (index, card) in entries.enumerated() {
            let next = index + 1 < entries.count ? entries[index + 1] : nil
            // A day ends where the next post's day begins (never after the last post).
            let endsDay = next.map { $0.dayLabel != nil && $0.dayLabel != card.dayLabel } ?? false
            let layout = FeedPostLayout.make(for: card, width: width)
            append(FeedRowModel(
                id: "post|\(card.id)",
                kind: .post(card, layout, cardIndex: index, endsDay: endsDay),
                height: layout.height + HomeFeedSpec.postGap + (endsDay ? HomeFeedSpec.dayEndGap : 0)
            ))
        }
        if !rows.isEmpty { rows[rows.count - 1].endsCord = true }
        return rows
    }
}

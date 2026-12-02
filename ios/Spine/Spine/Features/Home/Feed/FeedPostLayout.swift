import CoreGraphics
import Foundation
import UIKit

/// The numbers of the feed's day words and posts, from the design (written at a 430 pt phone; only the width of a post's
/// text column changes with the phone).
nonisolated enum HomeFeedSpec {
    /// From the Friends heading to the first day's label.
    static let friendsToFirstDay: CGFloat = 16
    /// A day's label is small caps on a 14 pt line, with the first post 10 pt under it.
    static let dayWordLine: CGFloat = HomePlastinate.Text.dayLabelLine
    static let dayWordToPost: CGFloat = 10
    static let dayRowHeight: CGFloat = dayWordLine + dayWordToPost
    /// Between rails, and what the last rail of a day adds before the next day label (22 pt in all).
    static let postGap: CGFloat = 10
    static let dayEndGap: CGFloat = 12

    /// Each post sits on its own glass rail: its left edge 16 pt right of the cord, its right edge at the page margin, radius
    /// 20, 12 pt of padding all round.
    static let railLeft: CGFloat = HomeSectionSpec.cordX + 16
    static let railRightInset: CGFloat = HomeDesign.Metric.pageMargin
    static let railRadius: CGFloat = 20
    static let railPadding: CGFloat = 12

    /// A post's poster, the square art of an album or a game, and a Planning day's fan of two or three posters 56 x 84.
    static let posterSize = CGSize(width: 64, height: 96)
    static let squareSize = CGSize(width: 64, height: 64)
    static let fanPoster = CGSize(width: 56, height: 84)
    static let fanStep: CGFloat = 14

    /// A fan of `count` posters, each 14 pt right of the one before: only as wide as the posters it shows.
    static func fanSize(count: Int) -> CGSize {
        CGSize(width: fanPoster.width + fanStep * CGFloat(max(count, 1) - 1), height: fanPoster.height)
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
    static let chipHeight: CGFloat = 22
    static let meterTop: CGFloat = 12
    static let countsTop: CGFloat = 8
    static let countsHeight: CGFloat = 14

    // Fonts are read-only once made.
    nonisolated(unsafe) static let titleFont = UIFont.systemFont(ofSize: 15, weight: .bold)
    nonisolated(unsafe) static let tagFont = UIFont.systemFont(ofSize: 15, weight: .semibold)
    nonisolated(unsafe) static let reviewFont = UIFont.systemFont(ofSize: 13, weight: .regular)
    nonisolated(unsafe) static let quietFont = UIFont.systemFont(ofSize: 13, weight: .semibold)
}

/// How a post lays out in a text column `textWidth` wide: how many lines its title and its words take, and so how tall
/// the row is. Worked out from the card and the phone's width alone, so every row has a fixed height before it is drawn.
nonisolated struct FeedPostLayout: Equatable {
    /// One line under the marks: a line of words and how many lines it takes.
    struct Detail: Equatable {
        let row: FeedDetailRow
        let lines: Int

        var height: CGFloat {
            switch row {
            case .spoilers: HomeFeedSpec.chipHeight
            case .review, .favorite, .quiet: CGFloat(lines) * HomeFeedSpec.textLine
            }
        }
    }

    let posterSize: CGSize
    let textLeft: CGFloat
    let textWidth: CGFloat
    let titleLines: Int
    let hasMarks: Bool
    let details: [Detail]
    /// The meter's own height, or nil without a meter.
    let meterHeight: CGFloat?
    let hasCounts: Bool

    /// The text column's height: its author, title, marks, words, meter and counts.
    var textHeight: CGFloat {
        var height = HomeFeedSpec.authorHeight + HomeFeedSpec.titleTop + CGFloat(titleLines) * HomeFeedSpec.titleLine
        if hasMarks { height += HomeFeedSpec.marksTop + HomeFeedSpec.marksHeight }
        for (index, detail) in details.enumerated() {
            height += (index == 0 ? HomeFeedSpec.detailsTop : HomeFeedSpec.detailsGap) + detail.height
        }
        if let meterHeight { height += HomeFeedSpec.meterTop + meterHeight }
        if hasCounts { height += HomeFeedSpec.countsTop + HomeFeedSpec.countsHeight }
        return height
    }

    /// The rail's height: the poster or the text, whichever is taller, and the padding above and below.
    var height: CGFloat { max(posterSize.height, textHeight) + 2 * HomeFeedSpec.railPadding }

    static func make(for card: FeedCardModel, width: CGFloat) -> FeedPostLayout {
        let poster: CGSize
        if card.art.fanCount > 1 {
            poster = HomeFeedSpec.fanSize(count: card.art.fanCount)
        } else {
            poster = card.art.isSquare ? HomeFeedSpec.squareSize : HomeFeedSpec.posterSize
        }
        let textLeft = HomeFeedSpec.railLeft + HomeFeedSpec.railPadding + poster.width + HomeFeedSpec.textGap
        let textWidth = max(width - HomeFeedSpec.railRightInset - HomeFeedSpec.railPadding - textLeft, 80)

        let title = NSMutableAttributedString(
            string: card.title, attributes: [.font: HomeFeedSpec.titleFont]
        )
        if let tag = card.tag ?? card.seasonTag {
            title.append(NSAttributedString(string: " " + tag, attributes: [.font: HomeFeedSpec.tagFont]))
        }
        let titleLines = lineCount(of: title, width: textWidth, maxLines: 2, lineHeight: HomeFeedSpec.titleFont.lineHeight)

        let details = card.details.map { row -> Detail in
            switch row {
            case .spoilers, .favorite:
                return Detail(row: row, lines: 1)
            case let .review(text, _):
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
            posterSize: poster,
            textLeft: textLeft,
            textWidth: textWidth,
            titleLines: titleLines,
            hasMarks: rendersMarks(card.headline),
            details: details,
            meterHeight: card.meter.map { ProgressMeterMetrics.height(for: $0.kind) },
            hasCounts: card.engagement != nil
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

/// One row of Home's feed under the page top: a day word or a post.
nonisolated struct FeedRowModel: Identifiable, Equatable {
    enum Kind: Equatable {
        case day(String)
        /// The card, its layout, where it is in the feed's list of cards, and whether it is the last post of its day.
        case post(FeedCardModel, FeedPostLayout, cardIndex: Int, endsDay: Bool)
    }

    let id: String
    let kind: Kind
    /// The row's whole height, the spacing under it included, so rows meet with no gap and the lines through them are
    /// continuous.
    let height: CGFloat
    /// Where the row starts under the first row's top (the page top's bottom edge), so the cord's fibres in it carry on from
    /// the row before.
    var top: CGFloat = 0
}

nonisolated enum FeedRows {
    /// The feed's rows: a day word before the first post of each day, then its posts. A post that has no day (an old
    /// row with no date) follows the post before it without a word of its own.
    static func make(entries: [FeedCardModel], width: CGFloat) -> [FeedRowModel] {
        var rows: [FeedRowModel] = []
        rows.reserveCapacity(entries.count * 2)
        var top: CGFloat = 0
        func append(_ row: FeedRowModel) {
            var row = row
            row.top = top
            top += row.height
            rows.append(row)
        }
        for (index, card) in entries.enumerated() {
            let previous = index > 0 ? entries[index - 1] : nil
            if let label = card.dayLabel, label != previous?.dayLabel {
                append(FeedRowModel(id: "day|\(card.id)", kind: .day(label), height: HomeFeedSpec.dayRowHeight))
            }
            let next = index + 1 < entries.count ? entries[index + 1] : nil
            // A day ends where the next post's day word begins (never after the last post).
            let endsDay = next.map { $0.dayLabel != nil && $0.dayLabel != card.dayLabel } ?? false
            let layout = FeedPostLayout.make(for: card, width: width)
            append(FeedRowModel(
                id: "post|\(card.id)",
                kind: .post(card, layout, cardIndex: index, endsDay: endsDay),
                height: layout.height + HomeFeedSpec.postGap + (endsDay ? HomeFeedSpec.dayEndGap : 0)
            ))
        }
        return rows
    }
}

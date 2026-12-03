import XCTest
@testable import Spine

/// The feed's rows in Plastinate: one per post, with a little more room after each day's last post, and a height for every
/// row worked out before anything is drawn, so the lazy stack only ever moves known sizes and the cord through the rows is
/// continuous.
@MainActor
final class FeedRowsTests: XCTestCase {
    private var now: Date { ISO8601DateFormatter().date(from: "2026-11-07T16:00:00Z")! }

    private func cards(_ days: [String?]) throws -> [FeedCardModel] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        let items = try days.enumerated().map { index, day in
            try FeedTestItems.log(id: index + 1, rating: "4", consumedAt: day, createdAt: nil)
        }
        return FeedEntries.make(items: items, now: now, calendar: calendar)
    }

    func testEachPostIsOneRowWithNoDayWordsBetween() throws {
        let rows = FeedRows.make(
            entries: try cards(["2026-11-07", "2026-11-07", "2026-11-06", "2026-11-05"]), width: 430
        )
        let kinds = rows.map { row -> String in
            switch row.kind {
            case let .post(card, _, _, _): "post \(card.id)"
            }
        }
        XCTAssertEqual(kinds, ["post 1", "post 2", "post 3", "post 4"])
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "stable, unique ids")
    }

    func testADaysLastPostAddsASmallGapAndAPostWithNoDayOrTheFeedsLastPostDoesNot() throws {
        let rows = FeedRows.make(entries: try cards(["2026-11-07", "2026-11-07", "2026-11-06", nil]), width: 430)
        let posts = rows.compactMap { row -> (FeedPostLayout, Bool, CGFloat)? in
            if case let .post(_, layout, _, endsDay) = row.kind { return (layout, endsDay, row.height) }
            return nil
        }
        XCTAssertEqual(posts.map(\.1), [false, true, false, false])
        XCTAssertEqual(posts[0].2, posts[0].0.height + 6, "6 pt between a day's rails")
        XCTAssertEqual(posts[1].2, posts[1].0.height + 6 + 12, "18 pt between one day and the next")
        XCTAssertEqual(posts[2].2, posts[2].0.height + 6, "a post with no day after it gets no extra room")
        XCTAssertEqual(posts[3].2, posts[3].0.height + 6, "nor does the feed's last post")
    }

    func testOnlyTheFeedsLastRowEndsTheSpine() throws {
        let rows = FeedRows.make(entries: try cards(["2026-11-07", "2026-11-06", "2026-11-05"]), width: 430)
        XCTAssertEqual(rows.map(\.endsCord), [false, false, true])
    }

    func testAPostIsAsTallAsItsWordsAndItsPosterExactlyAsTallBesideThem() throws {
        let card = try XCTUnwrap(cards(["2026-11-07"]).first)
        let layout = FeedPostLayout.make(for: card, width: 430)
        // Its author, title, marks: 16 + 2 + 18 + (3 + 20).
        XCTAssertEqual(layout.textHeight, 59 + (layout.meterHeight.map { 12 + $0 } ?? 0)
            + layout.details.enumerated().reduce(0) { $0 + ($1.offset == 0 ? 5 : 3) + $1.element.height })
        XCTAssertEqual(layout.height, layout.textHeight + 18, "the words and 9 pt of padding above and below")

        // Whatever the title, the words and the phone: the poster is 2:3 and exactly as tall as the words, and they were
        // counted in the column left beside it (the rail at 44, 12 of padding, the poster, 12 more, and the column runs
        // to 12 pt inside the rail, which ends at the margin).
        let words = "The Long Night at the End of the World and Everything That Came After It".split(separator: " ")
        let long = String(repeating: "Rocky is the best character I've met in years. ", count: 4)
        for count in 1 ... words.count {
            let title = words.prefix(count).joined(separator: " ")
            for review in [nil, "Loved it.", long] {
                let item = try FeedTestItems.log(rating: "4", review: review, title: title)
                let card = FeedCardPresenter.model(for: item, isNewestOfTitle: true)
                for width in [CGFloat(375), 393, 430, 440] {
                    let layout = FeedPostLayout.make(for: card, width: width)
                    let label = "\(title) / \(review ?? "-") at \(width)"
                    XCTAssertEqual(layout.posterSize.height, layout.textHeight, label)
                    XCTAssertEqual(layout.posterSize.width, (layout.textHeight * 2 / 3).rounded(), label)
                    XCTAssertEqual(layout.textLeft, 44 + 12 + layout.posterSize.width + 12, label)
                    XCTAssertEqual(layout.textWidth, width - 16 - 12 - layout.textLeft, label)
                }
            }
        }

        let album = try FeedTestItems.log(rating: "4", mediaType: "music", source: "musicbrainz", title: "Blonde")
        let square = FeedPostLayout.make(for: FeedCardPresenter.model(for: album, isNewestOfTitle: true), width: 430)
        XCTAssertEqual(square.posterSize, CGSize(width: square.textHeight, height: square.textHeight), "square art")
    }

    func testAPlanningDayFansOnePosterPerTitleUpToThreeAndASingleAddKeepsAPostsPoster() throws {
        func layout(count: Int) throws -> FeedPostLayout {
            let card = FeedCardPresenter.model(for: try FeedTestItems.planningRow(count: count), isNewestOfTitle: true)
            return FeedPostLayout.make(for: card, width: 430)
        }
        let one = try layout(count: 1)
        XCTAssertEqual(one.posterSize.width, (one.textHeight * 2 / 3).rounded(), "a single add is drawn like any other post")
        // Each poster after the first sits a sixth of the height further right.
        let two = try layout(count: 2)
        XCTAssertEqual(two.posterSize.width, (two.textHeight * (2.0 / 3 + 1.0 / 6)).rounded(), "two titles, two posters")
        let six = try layout(count: 6)
        XCTAssertEqual(six.posterSize.width, six.textHeight, "three at most, before they load")
        for fan in [one, two, six] {
            XCTAssertEqual(fan.posterSize.height, fan.textHeight)
        }
    }

    func testLinesOfTextAreCountedFromTheWidthAndCappedAtTheLimit() {
        let font = UIFont.systemFont(ofSize: 13)
        func lines(_ text: String, _ width: CGFloat, _ max: Int) -> Int {
            FeedPostLayout.lineCount(
                of: NSAttributedString(string: text, attributes: [.font: font]), width: width, maxLines: max,
                lineHeight: font.lineHeight
            )
        }
        XCTAssertEqual(lines("Short", 280, 2), 1)
        let long = String(repeating: "Rocky is the best character I've met in years. ", count: 8)
        XCTAssertEqual(lines(long, 280, 2), 2, "capped")
        XCTAssertGreaterThan(lines(long, 280, 9), 3)
        XCTAssertEqual(lines("", 280, 2), 1)
    }
}

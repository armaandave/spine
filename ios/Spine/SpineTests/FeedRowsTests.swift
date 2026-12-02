import XCTest
@testable import Spine

/// The feed's rows in Plastinate: a day word before each day's first post, and a height for every row worked out before
/// anything is drawn, so the lazy stack only ever moves known sizes and the cord through the rows is continuous.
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

    func testADayWordComesBeforeTheFirstPostOfEachDay() throws {
        let rows = FeedRows.make(
            entries: try cards(["2026-11-07", "2026-11-07", "2026-11-06", "2026-11-05"]), width: 430
        )
        let kinds = rows.map { row -> String in
            switch row.kind {
            case let .day(label): "day \(label)"
            case let .post(card, _, _, _): "post \(card.id)"
            }
        }
        XCTAssertEqual(kinds, ["day Today", "post 1", "post 2", "day Yesterday", "post 3", "day Thursday", "post 4"])
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "stable, unique ids")
    }

    func testADaysLastPostAddsRoomBeforeTheNextDayWordAndTheLastPostOfTheFeedDoesNot() throws {
        let rows = FeedRows.make(entries: try cards(["2026-11-07", "2026-11-07", "2026-11-06"]), width: 430)
        let posts = rows.compactMap { row -> (FeedPostLayout, Bool, CGFloat)? in
            if case let .post(_, layout, _, endsDay) = row.kind { return (layout, endsDay, row.height) }
            return nil
        }
        XCTAssertEqual(posts.map(\.1), [false, true, false])
        XCTAssertEqual(posts[0].2, posts[0].0.height + 10)
        XCTAssertEqual(posts[1].2, posts[1].0.height + 10 + 12)
        XCTAssertEqual(posts[2].2, posts[2].0.height + 10)
        XCTAssertEqual(rows.first?.height, 24, "a day label is a 14 pt line with the first post 10 pt under it")
    }

    func testAPostWithNoDayFollowsThePostBeforeItWithoutAWordOfItsOwn() throws {
        let rows = FeedRows.make(entries: try cards(["2026-11-07", nil]), width: 430)
        XCTAssertEqual(rows.count, 3)
    }

    func testAPostIsAsTallAsItsPosterOrItsTextWhicheverIsTaller() throws {
        let card = try XCTUnwrap(cards(["2026-11-07"]).first)
        let layout = FeedPostLayout.make(for: card, width: 430)
        XCTAssertEqual(layout.posterSize, CGSize(width: 64, height: 96))
        XCTAssertEqual(layout.textLeft, 132, "the rail at 44, 12 of padding, the 64 pt poster and 12 more")
        XCTAssertEqual(layout.textWidth, 270, "the column runs to 12 pt inside the rail, which ends at the margin")
        XCTAssertEqual(layout.height, max(96, layout.textHeight) + 24, "the rail is the taller of the two and 12 pt of padding above and below")
        // Its author, title, marks, counts: 16 + 2 + 18 + (3 + 20) + (8 + 14).
        XCTAssertEqual(layout.textHeight, 81 + (layout.meterHeight.map { 12 + $0 } ?? 0)
            + layout.details.enumerated().reduce(0) { $0 + ($1.offset == 0 ? 5 : 3) + $1.element.height })
    }

    func testAPlanningDayFansOnePosterPerTitleUpToThreeAndASingleAddKeepsAPostsPoster() throws {
        func layout(count: Int) throws -> FeedPostLayout {
            let card = FeedCardPresenter.model(for: try FeedTestItems.planningRow(count: count), isNewestOfTitle: true)
            return FeedPostLayout.make(for: card, width: 430)
        }
        let one = try layout(count: 1)
        XCTAssertEqual(one.posterSize, CGSize(width: 64, height: 96), "a single add is drawn like any other post")
        XCTAssertEqual(one.textLeft, 132)
        XCTAssertEqual(try layout(count: 2).posterSize, CGSize(width: 70, height: 84), "no room for a third poster")
        XCTAssertEqual(try layout(count: 6).posterSize, CGSize(width: 84, height: 84), "three at most, before they load")
    }

    func testTextColumnsFollowThePhonesWidth() throws {
        let card = try XCTUnwrap(cards(["2026-11-07"]).first)
        XCTAssertEqual(FeedPostLayout.make(for: card, width: 393).textWidth, 233)
        XCTAssertEqual(FeedPostLayout.make(for: card, width: 440).textWidth, 280)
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

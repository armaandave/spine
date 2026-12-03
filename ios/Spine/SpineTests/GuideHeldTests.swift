import XCTest
@testable import Spine

/// How what the guide holds fits its room, and what its rails say about a change that isn't saved yet.
@MainActor
final class GuideHeldTests: XCTestCase {
    // MARK: The plate

    func testAPlateNeverOutgrowsItsRoomAndSaysWhatItLeavesOut() {
        let area = CGSize(width: 370, height: 330)
        let plan = GuideGridPlan.make(area: area, loaded: 24, total: 44, allSquare: false)

        XCTAssertLessThanOrEqual(plan.plate.width, area.width)
        XCTAssertLessThanOrEqual(plan.plate.height, area.height)
        // The last cell is "+N", so the posters drawn and the number add up to every title.
        XCTAssertEqual(plan.posters + (plan.more ?? 0), 44)
        XCTAssertEqual(plan.posters + 1, plan.columns * plan.rows)
    }

    func testEveryTitleIsDrawnWhenTheyAllFit() {
        let plan = GuideGridPlan.make(area: CGSize(width: 370, height: 330), loaded: 11, total: 11, allSquare: false)

        XCTAssertEqual(plan.posters, 11)
        XCTAssertNil(plan.more)
    }

    func testTitlesTheAnswerDidNotCarryAreCountedWhenTheLoadedOnesFit() {
        let plan = GuideGridPlan.make(area: CGSize(width: 370, height: 330), loaded: 10, total: 12, allSquare: false)

        XCTAssertEqual(plan.posters, 10)
        XCTAssertEqual(plan.more, 2)
    }

    func testTitlesTheRoomCannotHoldAreCountedInPlusN() {
        let area = CGSize(width: 370, height: 330)
        let wide = GuideGridPlan.make(area: area, loaded: 24, total: 24, allSquare: false)

        // All 24 came with the answer, but only a few rows fit: the rest are "+N".
        XCTAssertLessThan(wide.posters, 24)
        XCTAssertEqual(wide.more, 24 - wide.posters)
    }

    func testAlbumCoversAreSquareAndSoMoreRowsFit() {
        let area = CGSize(width: 370, height: 330)
        let posters = GuideGridPlan.make(area: area, loaded: 40, total: 40, allSquare: false)
        let covers = GuideGridPlan.make(area: area, loaded: 40, total: 40, allSquare: true)

        XCTAssertEqual(covers.cell.width, covers.cell.height)
        XCTAssertGreaterThan(covers.rows, posters.rows)
    }

    func testASmallPhoneAndAKeyboardKeepTheRowsWholeAndInsideTheRoom() {
        for area in [CGSize(width: 343, height: 200), CGSize(width: 343, height: 150)] {
            let plan = GuideGridPlan.make(area: area, loaded: 24, total: 44, allSquare: false)

            XCTAssertEqual(plan.rows, 1)
            XCTAssertLessThanOrEqual(plan.plate.height, area.height)
            XCTAssertEqual(plan.posters + (plan.more ?? 0), 44)
        }
    }

    func testAWidePhoneDoesNotStretchThePlate() {
        let plan = GuideGridPlan.make(area: CGSize(width: 600, height: 330), loaded: 24, total: 44, allSquare: false)

        XCTAssertEqual(plan.plate.width, GuideHeldLayout.maxWidth)
    }

    func testACellStartsWhereItsRowAndColumnPutIt() {
        let plan = GuideGridPlan.make(area: CGSize(width: 370, height: 330), loaded: 24, total: 44, allSquare: false)
        let first = plan.origin(ofCell: 0)
        let below = plan.origin(ofCell: plan.columns)

        XCTAssertEqual(first, CGPoint(x: GuideGridPlan.inset, y: GuideGridPlan.inset))
        XCTAssertEqual(below.x, first.x)
        XCTAssertEqual(below.y, first.y + plan.cell.height + GuideGridPlan.rowGap)
    }

    // MARK: Fitting and the opening row

    func testSomethingShrinksOnlyAsMuchAsItMust() {
        let area = CGSize(width: 370, height: 300)

        XCTAssertEqual(GuideHeldLayout.scale(toFit: CGSize(width: 360, height: 200), in: area), 1)
        XCTAssertEqual(GuideHeldLayout.scale(toFit: CGSize(width: 360, height: 600), in: area), 0.5)
        XCTAssertEqual(GuideHeldLayout.scale(toFit: CGSize(width: 740, height: 100), in: area), 0.5)
    }

    func testTheOpeningRowSharesTheWidthAndNeverOutgrowsHomesPosters() {
        let four = GuideOpeningPlan.make(count: 4, area: CGSize(width: 370, height: 330))
        let two = GuideOpeningPlan.make(count: 2, area: CGSize(width: 370, height: 330))

        XCTAssertLessThanOrEqual(four.rowWidth(count: 4), 370)
        XCTAssertEqual(two.posterWidth, PosterSlot.homeCarousel.size.width)
        XCTAssertEqual(two.scale, 1)
        XCTAssertLessThan(four.scale, 1)
    }

    func testTheOpeningRowLeavesRoomForTheBarUnderThePosters() {
        let area = CGSize(width: 370, height: 150)
        let plan = GuideOpeningPlan.make(count: 2, area: area)

        // A hair of rounding aside.
        XCTAssertLessThanOrEqual(
            plan.size.height + GuideOpeningPlan.barGap + GuideOpeningPlan.barHeight, area.height + 0.001
        )
    }

    // MARK: Which look a `titles` answer gets

    func testAFewTitlesWithNothingSaidAboutThemHangOnStrands() {
        XCTAssertEqual(mode(count: 3, total: 3), .opening)
        XCTAssertEqual(mode(count: 3, total: 3, hasMarks: true), .grid)
        XCTAssertEqual(mode(count: 5, total: 5), .grid)
        // More behind them: the plate says how many.
        XCTAssertEqual(mode(count: 4, total: 9), .grid)
    }

    func testHowManyIsAWallOnlyWhenThereArePostersEnoughForOne() {
        XCTAssertEqual(mode(count: 24, total: 109, dense: true), .wall)
        XCTAssertEqual(mode(count: 8, total: 8, dense: true), .grid)
    }

    private func mode(count: Int, total: Int, dense: Bool = false, hasMarks: Bool = false) -> GuideTitlesMode {
        GuideTitlesMode.make(count: count, total: total, dense: dense, hasMarks: hasMarks, wallMinimum: 12)
    }

    // MARK: A change that waits for the green check

    private func standing(from: Int, to: Int) throws -> GuideStanding {
        let json = #"{"unit": "episodes", "from": \#(from), "to": \#(to), "total": 19, "where": null}"#
        return try JSONDecoder.api.decode(GuideStanding.self, from: Data(json.utf8))
    }

    func testAWaitingDayLightsNothingAndTheSavedDayLightsItsPart() throws {
        let item = try FeedTestItems.day(
            id: -2, label: "2 episodes", unit: "episodes", mediaType: "tv", source: "tmdb", title: "Severance"
        )
        let post = GuidePost(item: item, standing: try standing(from: 9, to: 11))

        let waiting = try XCTUnwrap(GuideHeldCards.rails(for: [post], state: .waiting).first?.card.meter)
        let saved = try XCTUnwrap(GuideHeldCards.rails(for: [post], state: .saved).first?.card.meter)

        XCTAssertEqual(waiting.from, 9)
        XCTAssertEqual(waiting.to, 9)
        XCTAssertEqual(saved.from, 9)
        XCTAssertEqual(saved.to, 11)
    }

    func testAWaitingLogHasNoCheckAndTheSavedOneEndsInIt() throws {
        let item = try FeedTestItems.log(id: -1, rating: "4.5", mediaType: "book")
        let post = GuidePost(item: item, standing: nil)

        let waiting = try XCTUnwrap(GuideHeldCards.rails(for: [post], state: .waiting).first?.card.headline)
        let saved = try XCTUnwrap(GuideHeldCards.rails(for: [post], state: .saved).first?.card.headline)

        guard case let .marks(_, _, _, _, _, waitingCheck) = waiting, case let .marks(_, _, _, _, _, savedCheck) = saved
        else { return XCTFail("A log says its marks") }
        XCTAssertFalse(waitingCheck)
        XCTAssertTrue(savedCheck)
    }

    func testTheDayStandsInTheAuthorsPlace() throws {
        let item = try FeedTestItems.log(id: -1, rating: "4", consumedAt: "2026-11-07")
        let post = GuidePost(item: item, standing: nil)
        let calendar = Calendar(identifier: .gregorian)
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 7, hour: 12)))

        let rail = try XCTUnwrap(GuideHeldCards.rails(for: [post], state: .waiting, now: now, calendar: calendar).first)

        XCTAssertEqual(rail.header, .caption("Today"))
        // The person's own name and counts the rail doesn't show are never read out.
        XCTAssertFalse(rail.card.accessibilityLabel.contains("perf-ava"))
        XCTAssertFalse(rail.card.accessibilityLabel.contains("likes"))
        XCTAssertTrue(rail.card.accessibilityLabel.hasSuffix("not saved yet"))
    }

    // MARK: Where a tap leads

    func testASavedLogOpensItsPageAndAnUnsavedOneOpensItsTitle() throws {
        let saved = GuidePost(item: try FeedTestItems.log(id: 5, rating: "4"), standing: nil)
        let draft = GuidePost(item: try FeedTestItems.log(id: -1, rating: "4"), standing: nil)

        let savedRail = try XCTUnwrap(GuideHeldCards.rails(for: [saved], state: .saved).first)
        let draftRail = try XCTUnwrap(GuideHeldCards.rails(for: [draft], state: .waiting).first)

        guard case let .route(route)? = savedRail.destination else { return XCTFail("A saved log has a page") }
        XCTAssertEqual(route, .log(entryId: 50))
        guard case .title? = draftRail.destination else { return XCTFail("An unsaved log opens its title") }
    }
}

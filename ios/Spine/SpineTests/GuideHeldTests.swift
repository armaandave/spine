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

    func testTitlesTheAnswerDidNotCarryAreCountedInPlusN() {
        let plan = GuideGridPlan.make(area: CGSize(width: 370, height: 330), loaded: 10, total: 12, allSquare: false)

        // "+N" takes the last cell, so a loaded title that would stand alone in the last row goes into it.
        XCTAssertEqual(plan.posters + (plan.more ?? 0), 12)
        XCTAssertGreaterThanOrEqual(plan.more ?? 0, 2)
        XCTAssertEqual(plan.lastRow, plan.columns)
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
        let wide = GuideGridPlan.make(area: CGSize(width: 600, height: 330), loaded: 24, total: 44, allSquare: false)
        let widest = GuideGridPlan.make(
            area: CGSize(width: GuideHeldLayout.maxWidth, height: 330), loaded: 24, total: 44, allSquare: false
        )

        XCTAssertEqual(wide, widest)
        XCTAssertLessThanOrEqual(wide.plate.width, GuideHeldLayout.maxWidth)
    }

    func testACellStartsWhereItsRowAndColumnPutIt() {
        let plan = GuideGridPlan.make(area: CGSize(width: 370, height: 330), loaded: 24, total: 44, allSquare: false)
        let first = plan.origin(ofCell: 0)
        let below = plan.origin(ofCell: plan.columns)

        XCTAssertEqual(first, CGPoint(x: GuideGridPlan.inset, y: GuideGridPlan.inset))
        XCTAssertEqual(below.x, first.x)
        XCTAssertEqual(below.y, first.y + plan.cell.height + GuideGridPlan.rowGap)
    }

    func testNoGridEndsInALonePoster() {
        let area = CGSize(width: 370, height: 330)
        for count in 2 ... 30 {
            let plan = GuideGridPlan.make(area: area, loaded: count, total: count, allSquare: false)

            if plan.rows > 1 { XCTAssertGreaterThan(plan.lastRow, 1, "\(count) titles") }
        }
    }

    func testTheColumnsAreChosenSoTheLastRowIsFull() {
        let area = CGSize(width: 370, height: 330)
        func shape(_ count: Int) -> (columns: Int, lastRow: Int) {
            let plan = GuideGridPlan.make(area: area, loaded: count, total: count, allSquare: false)
            return (plan.columns, plan.lastRow)
        }

        XCTAssertTrue(shape(11) == (4, 3))
        XCTAssertTrue(shape(6) == (3, 3))
        XCTAssertTrue(shape(7) == (4, 3))
        XCTAssertTrue(shape(9) == (5, 4))
    }

    func testWithPlusNEveryRowIsFullAndPostersStayWithinTheSizeAsked() {
        for area in [CGSize(width: 370, height: 330), CGSize(width: 343, height: 200), CGSize(width: 343, height: 150)] {
            let plan = GuideGridPlan.make(area: area, loaded: 24, total: 140, allSquare: false)

            XCTAssertEqual(plan.lastRow, plan.columns)
            XCTAssertEqual(plan.posters + 1, plan.columns * plan.rows)
            XCTAssertLessThanOrEqual(plan.cell.width, GuideGridPlan.posterWidth)
            XCTAssertGreaterThanOrEqual(plan.cell.width, GuideGridPlan.narrowestPosterWidth)
        }
    }

    func testAShortLastRowIsCenteredUnderTheOthers() {
        let plan = GuideGridPlan.make(area: CGSize(width: 370, height: 330), loaded: 7, total: 7, allSquare: false)
        let fullRowWidth = CGFloat(plan.columns) * plan.cell.width + CGFloat(plan.columns - 1) * GuideGridPlan.columnGap
        let firstOfLast = plan.origin(ofCell: plan.columns)
        let lastOfLast = plan.origin(ofCell: 6)

        let leftGap = firstOfLast.x - GuideGridPlan.inset
        let rightGap = GuideGridPlan.inset + fullRowWidth - (lastOfLast.x + plan.cell.width)
        XCTAssertGreaterThan(leftGap, 0)
        XCTAssertEqual(leftGap, rightGap, accuracy: 0.001)
    }

    // MARK: Fitting and the opening row

    func testSomethingShrinksOnlyAsMuchAsItMust() {
        let area = CGSize(width: 370, height: 300)

        XCTAssertEqual(GuideHeldLayout.scale(toFit: CGSize(width: 360, height: 200), in: area), 1)
        XCTAssertEqual(GuideHeldLayout.scale(toFit: CGSize(width: 360, height: 600), in: area), 0.5)
        XCTAssertEqual(GuideHeldLayout.scale(toFit: CGSize(width: 740, height: 100), in: area), 0.5)
    }

    func testTheOpeningRowFillsTheWidthItIsGivenAsHomesRowDoes() {
        let plan = GuideOpeningPlan.make(area: CGSize(width: 370, height: 330))

        XCTAssertEqual(plan.rowWidth(count: GuideTitlesMode.openingCapacity), 370, accuracy: 0.001)
        // Home's own closed row stands its posters 8 pt apart.
        XCTAssertEqual(GuideOpeningPlan.gap, 8)
    }

    func testTheOpeningRowNeverOutgrowsHomesPostersOnAWideRoom() {
        let plan = GuideOpeningPlan.make(area: CGSize(width: 900, height: 330))

        XCTAssertEqual(plan.posterWidth, PosterSlot.homeCarousel.size.width)
    }

    func testTheOpeningRowLeavesRoomForTheBarUnderThePosters() {
        let area = CGSize(width: 370, height: 120)
        let plan = GuideOpeningPlan.make(area: area)

        // A hair of rounding aside.
        XCTAssertLessThanOrEqual(
            plan.size.height + GuideOpeningPlan.barGap + GuideOpeningPlan.barHeight, area.height + 0.001
        )
    }

    // MARK: The posters he offers

    func testUpToFourPostersStandInOneRowAndMoreInTwoOfAsEvenACountAsTheyAllow() {
        let area = CGSize(width: 370, height: 330)
        func rows(_ count: Int) -> [Range<Int>] {
            GuideChoicePlan.make(count: count, area: area, lineHeight: 16).rows
        }

        XCTAssertEqual(rows(1), [0 ..< 1])
        XCTAssertEqual(rows(4), [0 ..< 4])
        XCTAssertEqual(rows(5), [0 ..< 3, 3 ..< 5])
        XCTAssertEqual(rows(6), [0 ..< 3, 3 ..< 6])
    }

    func testTheOfferedPostersAndTheirLinesNeverOutgrowTheirRoom() {
        let areas = [CGSize(width: 370, height: 330), CGSize(width: 343, height: 200), CGSize(width: 343, height: 150)]
        for area in areas {
            for count in 1 ... 6 {
                let plan = GuideChoicePlan.make(count: count, area: area, lineHeight: 20)
                let rows = CGFloat(plan.rows.count)
                let height = rows * (plan.size.height + GuideChoicePlan.lineGap + 20) + (rows - 1) * GuideChoicePlan.rowGap

                XCTAssertLessThanOrEqual(height, area.height + 0.001, "\(count) in \(area)")
                XCTAssertLessThanOrEqual(plan.rowWidth(plan.rows[0]), area.width + 0.001, "\(count) in \(area)")
                XCTAssertLessThanOrEqual(plan.posterWidth, GuideChoicePlan.widest)
            }
        }
    }

    func testThePickedPosterSlidesToTheMiddleOnTheBottomRowWhereverItWasOffered() {
        let area = CGSize(width: 370, height: 330)
        let one = GuideChoicePlan.make(count: 4, area: area, lineHeight: 16)

        // Four in a row: the second and the third are the same distance from the middle, either side of it.
        XCTAssertEqual(one.slide(of: 1, width: area.width).width, -one.slide(of: 2, width: area.width).width, accuracy: 0.001)
        XCTAssertGreaterThan(one.slide(of: 0, width: area.width).width, 0, "the first moves right")
        XCTAssertLessThan(one.slide(of: 3, width: area.width).width, 0, "the last moves left")
        XCTAssertEqual(one.slide(of: 2, width: area.width).height, 0, "one row has nowhere lower to go")

        // Five make two rows of three and two: the top row comes down a row's height and the gap, the bottom one stays.
        let two = GuideChoicePlan.make(count: 5, area: area, lineHeight: 16)
        let pitch = two.rowHeight + GuideChoicePlan.rowGap
        XCTAssertEqual(two.slide(of: 1, width: area.width).width, 0, accuracy: 0.001, "the middle of three only comes down")
        XCTAssertEqual(two.slide(of: 1, width: area.width).height, pitch, accuracy: 0.001)
        XCTAssertEqual(two.slide(of: 4, width: area.width).height, 0)
        // The two in the short row are centered under the three, so they are the same distance from the middle too.
        XCTAssertEqual(two.slide(of: 3, width: area.width).width, -two.slide(of: 4, width: area.width).width, accuracy: 0.001)
    }

    func testOnlyThePickedPosterStaysInHisGrip() {
        XCTAssertEqual(GuideChoiceFate.make(2, picked: nil), .offered)
        XCTAssertEqual(GuideChoiceFate.make(2, picked: 2), .picked)
        XCTAssertEqual(GuideChoiceFate.make(1, picked: 2), .letGo)
    }

    func testTheLineUnderAPosterIsItsYearAndItsKindOnlyWhenTheChoicesDifferInKind() {
        func choice(_ pick: Int, _ type: String, _ date: String?) -> GuideChoice {
            let ref = MediaRef(
                itemId: nil, source: "tmdb", mediaType: type, mediaId: "\(pick)", seasonNumber: nil, episodeNumber: nil
            )
            return GuideChoice(pick: pick, media: MediaSummary(ref: ref, title: "Dune", releaseDate: date), label: "label \(pick)")
        }

        let versions = [choice(0, "movie", "2021-09-15"), choice(1, "movie", "1984-12-14")]
        XCTAssertEqual(GuideHeldCards.choiceLines(for: versions), ["2021", "1984"])

        let mixed = [choice(0, "movie", "2021-09-15"), choice(1, "game", "2023-02-01")]
        XCTAssertEqual(GuideHeldCards.choiceLines(for: mixed), ["Movie · 2021", "Game · 2023"])

        // Nothing to say but the server's own words.
        XCTAssertEqual(GuideHeldCards.choiceLines(for: [choice(0, "movie", nil)]), ["label 0"])
    }

    // MARK: A list's changed poster

    func testTheListStripStaysPutWhileTheChangedPosterIsInViewAndOtherwiseBringsItForward() {
        XCTAssertNil(GuideListPlan.scrollTarget(changed: [], width: 360))
        XCTAssertNil(GuideListPlan.scrollTarget(changed: [0], width: 360))
        XCTAssertNil(GuideListPlan.scrollTarget(changed: [4], width: 360))
        XCTAssertEqual(GuideListPlan.scrollTarget(changed: [11], width: 360), 11)
        // The first of several is the one brought forward.
        XCTAssertEqual(GuideListPlan.scrollTarget(changed: [11, 7], width: 360), 7)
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

    // MARK: The suggestions' carousel

    func testACenteredClosedRowStandsItsPostersInTheOrderOfTheListEightPointsApart() {
        let row = TileClosedRow.centered(top: 97)
        func centers(rest: Int, count: Int) -> [CGFloat] {
            (0 ..< count).compactMap { index in
                let fan = row.fan(index: index, rest: rest, count: count, side: 1, contentWidth: 370)
                return fan.opacity > 0 ? fan.x + fan.width / 2 : nil
            }
        }

        // Three posters: the middle one in the middle of the page, 92 pt between one poster's middle and the next's.
        XCTAssertEqual(centers(rest: 0, count: 3), [93, 185, 277])
        // A tile resting on a title in the middle of a longer list stands it between its neighbors.
        XCTAssertEqual(centers(rest: 3, count: 6), [93, 185, 277])
        // Fewer than three stand together in the middle.
        XCTAssertEqual(centers(rest: 0, count: 2), [139, 231])
        XCTAssertEqual(centers(rest: 0, count: 1), [185])
    }

    func testACenteredClosedRowShowsOnlyThreePostersAndDarkensNone() {
        let row = TileClosedRow.centered(top: 97)
        let fans = (0 ..< 6).map { row.fan(index: $0, rest: 0, count: 6, side: 1, contentWidth: 370) }

        XCTAssertEqual(fans.filter { $0.opacity > 0 }.count, 3)
        XCTAssertTrue(fans.allSatisfy { $0.brightness == 1 })
        // Home's rows are not changed by it.
        XCTAssertEqual(
            TileClosedRow.seam.fan(index: 2, rest: 0, count: 6, side: 1, contentWidth: 370),
            HomeDesign.Metric.fan(index: 2, side: 1, contentWidth: 370)
        )
    }

    func testTheSuggestionsHangAtTheBottomOfTheRoomClosedAndOpen() {
        let area = CGSize(width: 370, height: 330)
        let plan = GuideSuggestPlan.make(area: area)
        let row = plan.closedRow(count: 3)
        let middle = plan.areaRect(plan.middlePoster, open: true)

        XCTAssertEqual(plan.scale(open: false), 1)
        XCTAssertEqual(plan.scale(open: true), 1)
        // The closed row is Home's three posters, 8 pt apart, in the middle of the room and on its floor.
        XCTAssertEqual(row.width, 268, accuracy: 0.001)
        XCTAssertEqual(row.midX, area.width / 2, accuracy: 0.001)
        XCTAssertEqual(row.maxY, area.height, accuracy: 0.001)
        // The open carousel ends on the floor too, and its middle poster is in the middle of the room.
        XCTAssertEqual(plan.top(open: true) + GuideSuggestPlan.openHeight, area.height, accuracy: 0.001)
        XCTAssertEqual(middle.midX, area.width / 2, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(plan.top(open: true), 0)
        // A row of fewer posters is as wide as they are.
        XCTAssertEqual(plan.closedRow(count: 2).width, 176, accuracy: 0.001)
        XCTAssertEqual(plan.closedRow(count: 1).width, 84, accuracy: 0.001)
    }

    func testTheSuggestionsShrinkOnlyWhenTheRoomIsTooSmallForThem() {
        let small = GuideSuggestPlan.make(area: CGSize(width: 343, height: 200))

        // The row of three fits in 200 pt; the whole carousel and its words do not.
        XCTAssertEqual(small.scale(open: false), 1)
        XCTAssertEqual(small.scale(open: true), 200 / GuideSuggestPlan.openHeight, accuracy: 0.001)
        let open = small.areaRect(CGRect(x: 0, y: GuideSuggestPlan.trim, width: 343, height: GuideSuggestPlan.openHeight), open: true)
        XCTAssertGreaterThanOrEqual(open.minY, -0.001)
        XCTAssertLessThanOrEqual(open.maxY, 200.001)
        // A room narrower than the row of three shrinks the row, not the carousel.
        XCTAssertLessThan(GuideSuggestPlan.make(area: CGSize(width: 200, height: 330)).scale(open: false), 1)
        XCTAssertEqual(GuideSuggestPlan.make(area: CGSize(width: 200, height: 330)).scale(open: true), 1)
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

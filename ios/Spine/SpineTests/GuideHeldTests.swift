import XCTest
@testable import Spine

/// How what the guide holds fits its room, and what its rails say about a change that isn't saved yet.
@MainActor
final class GuideHeldTests: XCTestCase {
    // MARK: The plate

    /// The room his arms leave on a 402 x 874 phone: two rows of 60 x 90 posters.
    private let phoneRoom = CGSize(width: 370, height: 279)

    func testPostersAreSixtyByNinetyOnAPhoneWhateverTheCount() {
        for area in [phoneRoom, CGSize(width: 370, height: 150), CGSize(width: 370, height: 330)] {
            for count in 1 ... 60 {
                let plan = GuideGridPlan.make(area: area, loaded: min(count, 24), total: count, allSquare: false)

                XCTAssertEqual(plan.cell, CGSize(width: 60, height: 90), "\(count) titles in \(area)")
            }
        }
    }

    func testFiveStandInARowAndFewerStandAsWideAsTheirPosters() {
        for count in 1 ... 10 {
            let plan = GuideGridPlan.make(area: phoneRoom, loaded: count, total: count, allSquare: false)
            let across = CGFloat(plan.columns)

            XCTAssertEqual(plan.columns, min(count, 5), "\(count) titles")
            XCTAssertEqual(
                plan.plate.width, 2 * GuideGridPlan.inset + across * 60 + (across - 1) * GuideGridPlan.columnGap, "\(count) titles"
            )
        }
    }

    func testOtherWidthsShareTheRowAsStatsDoes() {
        let standard = GuideGridPlan.make(area: phoneRoom, loaded: 7, total: 7, allSquare: false)
        for width: CGFloat in [343, 358, 398, 408] {
            let plan = GuideGridPlan.make(area: CGSize(width: width, height: 279), loaded: 7, total: 7, allSquare: false)

            XCTAssertEqual(plan.columns, 5, "\(width) pt")
            // A point of room is a fifth of a point of poster, as in Stats' row of five.
            XCTAssertEqual(
                plan.cell.width - standard.cell.width,
                StatsTopGridMetrics.cellWidth(width: width) - StatsTopGridMetrics.cellWidth(width: phoneRoom.width),
                accuracy: 0.001, "\(width) pt"
            )
            XCTAssertLessThanOrEqual(plan.plate.width, width, "\(width) pt")
        }
    }

    func testAPlateNeverOutgrowsItsRoomAndSaysWhatItLeavesOut() {
        let area = CGSize(width: 370, height: 330)
        let plan = GuideGridPlan.make(area: area, loaded: 24, total: 44, allSquare: false)

        XCTAssertLessThanOrEqual(plan.plate.width, area.width + 0.001)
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
        let plan = GuideGridPlan.make(area: CGSize(width: 370, height: 330), loaded: 24, total: 30, allSquare: false)

        // The six the answer left out are in the number with the ones the room had no cell for.
        XCTAssertEqual(plan.posters + (plan.more ?? 0), 30)
        XCTAssertGreaterThan(plan.more ?? 0, 6)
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

            XCTAssertLessThanOrEqual(plan.plate.height, area.height)
            XCTAssertLessThanOrEqual(plan.plate.width, area.width + 0.001)
            XCTAssertEqual(plan.posters + (plan.more ?? 0), 44)
            // "+N" ends a full row.
            XCTAssertEqual(plan.lastRow, plan.columns)
        }
    }

    func testACellStartsWhereItsRowAndColumnPutIt() {
        let plan = GuideGridPlan.make(area: CGSize(width: 370, height: 330), loaded: 24, total: 44, allSquare: false)
        let first = plan.origin(ofCell: 0)
        let below = plan.origin(ofCell: plan.columns)

        XCTAssertEqual(first, CGPoint(x: GuideGridPlan.inset, y: GuideGridPlan.inset))
        XCTAssertEqual(below.x, first.x)
        XCTAssertEqual(below.y, first.y + plan.cell.height + GuideGridPlan.rowGap)
    }

    func testPlusNIsOnlyForFourTitlesOrMore() {
        let rooms = [phoneRoom, CGSize(width: 370, height: 330), CGSize(width: 343, height: 200), CGSize(width: 370, height: 150)]
        for area in rooms {
            for square in [false, true] {
                for count in 1 ... 60 {
                    let loaded = min(count, 24)
                    let plan = GuideGridPlan.make(area: area, loaded: loaded, total: count, allSquare: square)

                    XCTAssertEqual(plan.posters + (plan.more ?? 0), count, "\(count) titles in \(area)")
                    if let more = plan.more {
                        XCTAssertGreaterThanOrEqual(more, GuideGridPlan.fewestLeftOut, "\(count) titles in \(area)")
                    }
                }
            }
        }
    }

    func testAPlateThatLeavesTitlesOutTakesAsManyRowsAsTheRoomHolds() {
        // A poster is 90 pt tall: one row, two and three take 114, 212 and 310 pt with their inset.
        let rowsByHeight: [(height: CGFloat, rows: Int)] = [(150, 1), (212, 2), (310, 3)]
        for (height, rows) in rowsByHeight {
            let plan = GuideGridPlan.make(area: CGSize(width: 370, height: height), loaded: 24, total: 140, allSquare: false)

            XCTAssertEqual(plan.rows, rows, "\(height) pt")
            XCTAssertEqual(plan.posters + 1, plan.columns * rows, "\(height) pt")
            XCTAssertLessThanOrEqual(plan.plate.height, height, "\(height) pt")
        }
    }

    func testAFewTitlesOfManyAllStand() {
        // What the server sends for "best films this year": seven titles of 154.
        let plan = GuideGridPlan.make(area: phoneRoom, loaded: 7, total: 154, allSquare: false)

        XCTAssertEqual(plan.columns, 5)
        XCTAssertEqual(plan.rows, 2)
        XCTAssertEqual(plan.posters, 7)
        XCTAssertEqual(plan.more, 147)
    }

    func testPlusNNeverStandsAloneInARow() {
        for loaded in [5, 6, 10, 12, 18] {
            let plan = GuideGridPlan.make(area: phoneRoom, loaded: loaded, total: 154, allSquare: false)

            XCTAssertGreaterThan(plan.lastRow, 1, "\(loaded) titles carried")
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
        // A size worked out to fit the room exactly can come out a rounding error wider: that is no reason to shrink.
        XCTAssertEqual(GuideHeldLayout.scale(toFit: CGSize(width: 370.000000001, height: 200), in: area), 1)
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
            GuideChoicePlan.make(count: count, area: area).rows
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
                let plan = GuideChoicePlan.make(count: count, area: area)
                let rows = CGFloat(plan.rows.count)
                let height = rows * (plan.size.height + GuideChoicePlan.lineGap + GuideChoicePlan.lineHeight)
                    + (rows - 1) * GuideChoicePlan.rowGap

                XCTAssertLessThanOrEqual(height, area.height + 0.001, "\(count) in \(area)")
                XCTAssertLessThanOrEqual(plan.rowWidth(plan.rows[0]), area.width + 0.001, "\(count) in \(area)")
                XCTAssertLessThanOrEqual(plan.posterWidth, GuideChoicePlan.widest)
            }
        }
    }

    func testThePickedPosterSlidesToTheMiddleOnTheBottomRowWhereverItWasOffered() {
        let area = CGSize(width: 370, height: 330)
        let one = GuideChoicePlan.make(count: 4, area: area)

        // Four in a row: the second and the third are the same distance from the middle, either side of it.
        XCTAssertEqual(one.slide(of: 1, width: area.width).width, -one.slide(of: 2, width: area.width).width, accuracy: 0.001)
        XCTAssertGreaterThan(one.slide(of: 0, width: area.width).width, 0, "the first moves right")
        XCTAssertLessThan(one.slide(of: 3, width: area.width).width, 0, "the last moves left")
        XCTAssertEqual(one.slide(of: 2, width: area.width).height, 0, "one row has nowhere lower to go")

        // Five make two rows of three and two: the top row comes down a row's height and the gap, the bottom one stays.
        let two = GuideChoicePlan.make(count: 5, area: area)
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

    func testTheLineUnderAPosterNamesItsKindOnlyWhenTheChoicesDifferInKind() throws {
        func choice(_ pick: Int, _ type: String, _ date: String?) -> GuideChoice {
            let ref = MediaRef(
                itemId: nil, source: "tmdb", mediaType: type, mediaId: "\(pick)", seasonNumber: nil, episodeNumber: nil
            )
            return GuideChoice(pick: pick, media: MediaSummary(ref: ref, title: "Dune", releaseDate: date), label: "label \(pick)")
        }
        let movie = try XCTUnwrap(TrendingTileModel.kind(of: "movie"))
        let game = try XCTUnwrap(TrendingTileModel.kind(of: "game"))

        // Two versions of a movie need no kind under each, only the year that tells them apart.
        let versions = GuideHeldCards.choiceLines(for: [choice(0, "movie", "2021-09-15"), choice(1, "movie", "1984-12-14")])
        XCTAssertEqual(versions.count, 2)
        XCTAssertNotEqual(versions[0], versions[1])
        XCTAssertFalse(versions.contains { $0.contains(movie) })

        // A movie and a game are told apart by their kind too.
        let mixed = GuideHeldCards.choiceLines(for: [choice(0, "movie", "2021-09-15"), choice(1, "game", "2023-02-01")])
        XCTAssertTrue(mixed[0].contains(movie))
        XCTAssertTrue(mixed[1].contains(game))

        // With nothing of its own to say, a choice says what the server called it.
        XCTAssertEqual(GuideHeldCards.choiceLines(for: [choice(0, "movie", nil)]), ["label 0"])
    }

    func testChoicesThatWouldSayTheSameAreToldApartByWhoMadeThem() {
        func comic(_ pick: Int, _ date: String?, by maker: String, label: String = "Batman") -> GuideChoice {
            let ref = MediaRef(
                itemId: nil, source: "comicvine", mediaType: "comic", mediaId: "\(pick)", seasonNumber: nil, episodeNumber: nil
            )
            var media = MediaSummary(ref: ref, title: "Batman", releaseDate: date)
            media.madeBy = [maker]
            return GuideChoice(pick: pick, media: media, label: label)
        }

        // The same year, or none, says nothing: who made each does.
        let sameYear = GuideHeldCards.choiceLines(for: [comic(0, "1986-01-01", by: "Frank Miller"), comic(1, "1986-06-01", by: "Tom King")])
        XCTAssertTrue(sameYear[0].contains("Frank Miller"))
        XCTAssertTrue(sameYear[1].contains("Tom King"))
        XCTAssertNotEqual(sameYear[0], sameYear[1])
        let noYear = GuideHeldCards.choiceLines(for: [comic(0, nil, by: "Frank Miller"), comic(1, nil, by: "Tom King")])
        XCTAssertTrue(noYear[0].contains("Frank Miller"))
        XCTAssertNotEqual(noYear[0], noYear[1])

        // Years that tell them apart need no maker.
        let years = GuideHeldCards.choiceLines(for: [comic(0, "1986-01-01", by: "Frank Miller"), comic(1, "2016-06-01", by: "Tom King")])
        XCTAssertFalse(years[0].contains("Frank Miller"))
        XCTAssertFalse(years[1].contains("Tom King"))

        // When the maker is the same too, the server's own labels are what tells them apart.
        let alike = GuideHeldCards.choiceLines(for: [
            comic(0, "2016-01-01", by: "Tom King", label: "2016 · Iss. 5"),
            comic(1, "2016-06-01", by: "Tom King", label: "2016 · Planning"),
        ])
        XCTAssertEqual(alike, ["2016 · Iss. 5", "2016 · Planning"])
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

    // MARK: The rails he holds

    /// What he holds for a log: the rail the guide draws before it is saved, its card.
    private func waitingCard(rating: String?, title: String = "Dune", review: String? = nil) throws -> FeedCardModel {
        let item = try FeedTestItems.log(id: -1, rating: rating, review: review, title: title)
        let rail = try XCTUnwrap(GuideHeldCards.rails(for: [GuidePost(item: item, standing: nil)], state: .waiting).first)
        return rail.card
    }

    func testALogWithNoStarsHeldAloneIsAsBigAsOneWithStarsAndItsWordsStandInTheMiddle() throws {
        let bare = try XCTUnwrap(GuidePostPlan.layouts(for: [waitingCard(rating: nil)], width: 370).first)
        let starred = try XCTUnwrap(GuidePostPlan.layouts(for: [waitingCard(rating: "4.5", title: "Whiplash")], width: 370).first)

        // The feed's rail with a stars line: 16 + 2 + 18 + 3 + 20.
        XCTAssertEqual(starred.posterSize.height, 59)
        XCTAssertEqual(bare.posterSize, starred.posterSize)
        XCTAssertEqual(bare.height, starred.height)
        // Two lines, 36 pt, in the 59 beside the poster: 11 above and 12 below.
        XCTAssertEqual(bare.textHeight, 36)
        XCTAssertEqual(bare.textInset, 11)
        XCTAssertEqual(starred.textInset, 0)
    }

    func testHomesFeedKeepsItsRuleThatAPostersAsTallAsItsWords() throws {
        let card = try waitingCard(rating: nil)
        let feed = FeedPostLayout.make(for: card, width: 370)

        XCTAssertEqual(feed.posterSize.height, feed.textHeight)
        XCTAssertEqual(feed.height, feed.textHeight + 18)
        XCTAssertEqual(feed.textInset, 0)
    }

    func testARailWhoseWordsAreTallerThanThatKeepsItsOwnHeight() throws {
        let long = String(repeating: "Rocky is the best character I've met in years. ", count: 4)
        let card = try waitingCard(rating: "4", review: long)
        let layout = try XCTUnwrap(GuidePostPlan.layouts(for: [card], width: 370).first)

        XCTAssertGreaterThan(layout.textHeight, GuidePostPlan.aloneArtHeight)
        XCTAssertEqual(layout.posterSize.height, layout.textHeight)
        XCTAssertEqual(layout.textInset, 0)
    }

    func testRailsHeldTogetherAreAllAsTallAsTheTallest() throws {
        let long = String(repeating: "Rocky is the best character I've met in years. ", count: 4)
        let cards = try [
            waitingCard(rating: nil, title: "Dune"),
            waitingCard(rating: "4.5", title: "Whiplash"),
            waitingCard(rating: "4", title: "The Dark Knight Rises", review: long),
        ]
        let layouts = GuidePostPlan.layouts(for: cards, width: 370)

        XCTAssertEqual(Set(layouts.map(\.height)).count, 1)
        XCTAssertEqual(Set(layouts.map(\.posterSize)).count, 1)
        // The tallest keeps what the feed would give it.
        let feed = FeedPostLayout.make(for: cards[2], width: 370, railLeft: 0, railRight: 0)
        XCTAssertEqual(layouts[2].height, feed.height)
    }

    func testRailsHeldTogetherThatAreAllShortKeepTheFeedsHeight() throws {
        let cards = try [waitingCard(rating: nil, title: "Dune"), waitingCard(rating: nil, title: "Heat")]
        let layouts = GuidePostPlan.layouts(for: cards, width: 370)

        XCTAssertEqual(Set(layouts.map(\.height)).count, 1)
        XCTAssertEqual(layouts[0].posterSize.height, 36)
    }

    /// Three logs of one-line titles, each with a review two lines long: 116 pt a rail, 360 pt held together.
    private func reviewedCards() throws -> [FeedCardModel] {
        let long = String(repeating: "Rocky is the best character I've met in years. ", count: 4)
        return try ["Dune", "Heat", "Whiplash"].map { try waitingCard(rating: "4", title: $0, review: long) }
    }

    func testRailsThatFitAreLeftAsTheyAre() throws {
        let cards = try reviewedCards()
        let plan = GuideRailsPlan.make(cards: cards, area: CGSize(width: 370, height: 400))

        XCTAssertEqual(plan.cards, cards)
        XCTAssertEqual(plan.scale, 1)
        XCTAssertNil(plan.more)
    }

    func testRailsShrinkOnlyDownToEightTenthsAndThenGiveUpTheLinesUnderEachTitle() throws {
        let cards = try reviewedCards()
        let squeezed = GuideRailsPlan.make(cards: cards, area: CGSize(width: 370, height: 306))
        // Without their reviews the rails are 77 pt each, 243 pt together: they fit at full size where 360 would be 0.7.
        let plain = GuideRailsPlan.make(cards: cards, area: CGSize(width: 370, height: 252))

        XCTAssertEqual(squeezed.cards, cards)
        XCTAssertEqual(squeezed.scale, 0.85, accuracy: 0.001)
        XCTAssertEqual(plain.cards.count, 3)
        XCTAssertTrue(plain.cards.allSatisfy { $0.details.isEmpty && $0.meter == nil })
        XCTAssertEqual(plain.scale, 1)
    }

    func testWhenEvenPlainRailsWouldShrinkTooFarSomeStandAsideForPlusNMore() throws {
        // Three plain rails at 160 pt would be 0.66; two and the line (182 pt) are 0.88.
        let plan = GuideRailsPlan.make(cards: try reviewedCards(), area: CGSize(width: 370, height: 160))

        XCTAssertEqual(plan.cards.count, 2)
        XCTAssertEqual(plan.layouts.count, 2)
        XCTAssertEqual(plan.more, 1)
        XCTAssertGreaterThanOrEqual(plan.scale, GuideRailsPlan.smallestScale)
        XCTAssertLessThanOrEqual(plan.size.height * plan.scale, 160 + 0.001)
    }

    func testOneRailIsNeverLeftOutEvenWhereItCannotBeBigEnough() throws {
        let plan = GuideRailsPlan.make(cards: try reviewedCards(), area: CGSize(width: 370, height: 60))

        XCTAssertEqual(plan.cards.count, 1)
        XCTAssertEqual(plan.more, 2)
        XCTAssertLessThan(plan.scale, GuideRailsPlan.smallestScale)
    }

    // MARK: The suggestions' carousel

    /// A closed row that stands on its own, as the suggestions' does: Home's own poster and step unless told otherwise.
    private func centeredRow(
        poster: CGSize = HomeDesign.Metric.stripPoster, step: CGFloat = HomeDesign.Metric.stripStep, peeks: Bool = false
    ) -> TileClosedRow {
        .centered(top: 97, poster: poster, step: step, peeks: peeks)
    }

    func testACenteredClosedRowStandsItsPostersInTheOrderOfTheListEightPointsApart() {
        let row = centeredRow()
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
        let row = centeredRow()
        let fans = (0 ..< 6).map { row.fan(index: $0, rest: 0, count: 6, side: 1, contentWidth: 370) }

        XCTAssertEqual(fans.filter { $0.opacity > 0 }.count, 3)
        XCTAssertTrue(fans.allSatisfy { $0.brightness == 1 })
        // Home's rows are not changed by it.
        XCTAssertEqual(
            TileClosedRow.seam.fan(index: 2, rest: 0, count: 6, side: 1, contentWidth: 370),
            HomeDesign.Metric.fan(index: 2, side: 1, contentWidth: 370)
        )
    }

    func testACenteredClosedRowCanLetTheNextPosterPeekPastTheThree() {
        let poster = CGSize(width: 108, height: 162)
        let row = centeredRow(poster: poster, step: 116, peeks: true)
        func centers(rest: Int, count: Int, of row: TileClosedRow) -> [Int: CGFloat] {
            Dictionary(uniqueKeysWithValues: (0 ..< count).compactMap { index in
                let fan = row.fan(index: index, rest: rest, count: count, side: 1, contentWidth: 370)
                return fan.opacity > 0 ? (index, fan.x + fan.width / 2) : nil
            })
        }

        // Three stand in the row and the fourth stands one place further on, so the room's edge cuts it.
        XCTAssertEqual(centers(rest: 0, count: 6, of: row), [0: 69, 1: 185, 2: 301, 3: 417])
        // A row that stands on a title in the middle of the list peeks at the one after its last.
        XCTAssertEqual(centers(rest: 2, count: 6, of: row), [1: 69, 2: 185, 3: 301, 4: 417])
        // Nothing peeks after the last title, or when the row has not been asked to.
        XCTAssertEqual(centers(rest: 5, count: 6, of: row), [3: 69, 4: 185, 5: 301])
        XCTAssertEqual(
            centers(rest: 0, count: 6, of: centeredRow(poster: poster, step: 116)), [0: 69, 1: 185, 2: 301]
        )
        // The poster is the size it was given, on the line it was given.
        let fan = row.fan(index: 1, rest: 0, count: 6, side: 1, contentWidth: 370)
        XCTAssertEqual(fan.width, 108)
        XCTAssertEqual(fan.height, 162)
        XCTAssertEqual(fan.y, 97)
    }

    func testTheSuggestionsRowFillsTheRoomUpToTheWidthOfHomesNeighbours() {
        let wide = GuideSuggestPlan.make(area: CGSize(width: 370, height: 330), count: 3)
        // Three posters 8 pt apart fill the room up to the cap, and the row stands in the middle of what is left.
        XCTAssertEqual(wide.poster.width, 108)
        XCTAssertEqual(wide.poster.height, 162)
        XCTAssertEqual(wide.rowWidth, 340, accuracy: 0.001)
        XCTAssertEqual(wide.closedRow.midX, 185, accuracy: 0.001)
        XCTAssertFalse(wide.peeks)
        // A narrower room takes narrower posters, so three still fit the room's width.
        let narrow = GuideSuggestPlan.make(area: CGSize(width: 300, height: 330), count: 3)
        XCTAssertEqual(narrow.rowWidth, 300, accuracy: 0.001)
        XCTAssertLessThan(narrow.poster.width, 108)
        // Fewer posters are as wide as before and stand together in the middle.
        let two = GuideSuggestPlan.make(area: CGSize(width: 370, height: 330), count: 2)
        XCTAssertEqual(two.poster.width, 108)
        XCTAssertEqual(two.rowWidth, 224, accuracy: 0.001)
        XCTAssertEqual(two.closedRow.midX, 185, accuracy: 0.001)
        XCTAssertEqual(GuideSuggestPlan.make(area: CGSize(width: 370, height: 330), count: 1).rowWidth, 108)
    }

    func testWithMoreThanThreeSuggestionsTheNextPosterShowsPastTheRoomsEdge() {
        for width in [370.0, 343.0] {
            let plan = GuideSuggestPlan.make(area: CGSize(width: width, height: 330), count: 5)
            let margin = HomeDesign.Metric.pageMargin
            let left = (plan.width - plan.rowWidth) / 2
            let next = left + CGFloat(GuideSuggestPlan.rowCount) * plan.step
            XCTAssertTrue(plan.peeks)
            XCTAssertLessThanOrEqual(plan.poster.width, 108)
            // The row of three is whole inside the room, and the next poster starts inside the screen and ends past it.
            XCTAssertGreaterThanOrEqual(left, 0)
            XCTAssertLessThan(next, plan.width + margin)
            XCTAssertGreaterThan(next + plan.poster.width, plan.width + margin)
            // About a fifth or more of it shows.
            XCTAssertGreaterThan((plan.width + margin - next) / plan.poster.width, 0.15)
        }
    }

    func testTheSuggestionsHangAtTheBottomOfTheRoomClosedAndOpen() {
        let area = CGSize(width: 370, height: 330)
        let plan = GuideSuggestPlan.make(area: area, count: 3)
        let row = plan.closedRow
        let middle = plan.areaRect(plan.middlePoster, open: true)

        XCTAssertEqual(plan.scale(open: false), 1)
        XCTAssertEqual(plan.scale(open: true), 1)
        // The closed row is on the room's floor.
        XCTAssertEqual(row.maxY, area.height, accuracy: 0.001)
        // The open carousel ends on the floor too, and its middle poster is in the middle of the room.
        XCTAssertEqual(plan.top(open: true) + GuideSuggestPlan.openHeight, area.height, accuracy: 0.001)
        XCTAssertEqual(middle.midX, area.width / 2, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(plan.top(open: true), 0)
    }

    func testTheClosedRowAndTheOpenCarouselHangFromTheSameLineOfTheTile() {
        for count in [1, 2, 3, 6] {
            let plan = GuideSuggestPlan.make(area: CGSize(width: 370, height: 330), count: count)

            // The row's posters and the open carousel's middle poster have their tops on one line, so his strands hold both.
            XCTAssertEqual(GuideSuggestPlan.closedTop, plan.middlePoster.minY)
            for open in [false, true] {
                let rest = plan.rest(open: open)
                let origin = plan.origin(open: open)
                // The tile is placed so that the middle of that line is the top middle of what he holds.
                XCTAssertEqual(origin.x + plan.anchor.x, rest.midX, accuracy: 0.001)
                XCTAssertEqual(origin.y + plan.anchor.y, rest.minY, accuracy: 0.001)
            }
            // Opening moves his hold up and down and never sideways: it is as wide as the row and stands where the row does.
            XCTAssertEqual(plan.rest(open: true).minX, plan.rest(open: false).minX, accuracy: 0.001)
            XCTAssertEqual(plan.rest(open: true).width, plan.rest(open: false).width, accuracy: 0.001)
        }
    }

    /// What the suggestions' tile is laid out in on a 402 pt phone, as the stage gives it.
    private let carouselLayout = HomeHeaderLayout(width: 402, topInset: 62)

    private func tops(
        _ plan: GuideSuggestPlan, p: CGFloat, position: CGFloat = 0, rest: Int = 0, count: Int, swipeOpened: Bool = false
    ) -> [CGPoint] {
        plan.strandTops(
            p: p, position: position, rest: rest, lifts: Array(repeating: 0, count: count), swipeOpened: swipeOpened,
            layout: carouselLayout
        )
    }

    func testHisStrandsHoldEachPosterOfTheClosedRowByItsTop() {
        for count in [1, 2, 3, 6] {
            let plan = GuideSuggestPlan.make(area: CGSize(width: 370, height: 330), count: count)
            let closed = plan.grips(tops: tops(plan, p: 0, count: count), p: 0, hangsOpen: false)
            let middles = closed.map(\.x).reduce(0, +) / CGFloat(closed.count)

            // One for each poster of the row (the one that peeks past it is not held), all on the line the row hangs from.
            XCTAssertEqual(closed.count, min(count, 3))
            XCTAssertTrue(closed.allSatisfy { $0.y == 0 })
            // The middle of the grips is the middle of the row: his hold does not move sideways.
            XCTAssertEqual(middles, 0.5, accuracy: 0.001)
        }
    }

    func testHisStrandsHoldTheMiddlePosterAndBothNeighboursOfTheOpenCarouselLikeHomes() throws {
        let plan = GuideSuggestPlan.make(area: CGSize(width: 370, height: 330), count: 6)
        let open = tops(plan, p: 1, position: 2, rest: 2, count: 6)

        // The two before the middle and the two after it are 128 pt apart and the neighbours hang lower, as in Home's carousel.
        XCTAssertEqual(open.count, 3)
        XCTAssertEqual(open[1].x, 185, accuracy: 0.001)
        XCTAssertEqual(open[1].y, GuideSuggestPlan.closedTop, accuracy: 0.001)
        XCTAssertEqual(open[1].x - open[0].x, OpenPose.neighborStep, accuracy: 0.001)
        XCTAssertEqual(open[2].x - open[1].x, OpenPose.neighborStep, accuracy: 0.001)
        XCTAssertGreaterThan(open[0].y, open[1].y)
        XCTAssertEqual(open[0].y, open[2].y, accuracy: 0.001)
        // His hold is the middle poster's row: the middle strand is its top middle, the others are to each side and lower.
        let grips = plan.grips(tops: open, p: 1, hangsOpen: true)
        XCTAssertEqual(grips[1].x, 0.5, accuracy: 0.001)
        XCTAssertEqual(grips[1].y, 0, accuracy: 0.001)
        XCTAssertEqual(grips[0].x + grips[2].x, 1, accuracy: 0.001)
        XCTAssertLessThan(grips[0].x, 0.5)
        XCTAssertGreaterThan(grips[0].y, 0)
        XCTAssertEqual(grips[0].y, grips[2].y, accuracy: 0.001)
    }

    func testHisStrandsFollowTheCarouselAsItIsSwipedAndHoldOnlyWhatShowsInTheRoom() {
        let plan = GuideSuggestPlan.make(area: CGSize(width: 370, height: 330), count: 6)
        let still = tops(plan, p: 1, position: 2, rest: 2, count: 6)
        let half = tops(plan, p: 1, position: 2.5, rest: 2, count: 6)
        let first = tops(plan, p: 1, position: 0, rest: 0, count: 6)

        // The poster that was in the middle is half a place to the left (64 pt: its neighbour is 128 pt away).
        XCTAssertEqual(half[1].x, still[1].x - OpenPose.neighborStep / 2, accuracy: 0.001)
        // Halfway between two places the next poster comes into the room's edge and is held too.
        XCTAssertEqual(half.count, 4)
        XCTAssertTrue(half.allSatisfy { $0.x >= 0 && $0.x <= plan.width })
        // On the first poster there is nothing to hold on its left.
        XCTAssertEqual(first.count, 2)
        XCTAssertEqual(first[0].x, 185, accuracy: 0.001)
    }

    func testHisStrandsIgnoreAPosterThatIsOnlyPassingThroughTheRoomWhileTheTileOpens() {
        let plan = GuideSuggestPlan.make(area: CGSize(width: 354, height: 330), count: 6)

        // Opened on the row's second poster the same three stay his all the way: the posters behind the row fade in as they
        // fly out past the room's edge, and a strand to one of them would show for a few frames and go.
        for step in 0 ... 40 {
            let p = CGFloat(step) / 40
            let held = tops(plan, p: p, position: 1, rest: 0, count: 6)

            XCTAssertEqual(held.count, 3, "p = \(p)")
        }
    }

    func testTheMiddlePostersStrandStaysOnItsLineWhileTheTileOpens() {
        let plan = GuideSuggestPlan.make(area: CGSize(width: 370, height: 330), count: 6)

        for step in 0 ... 20 {
            let p = CGFloat(step) / 20
            let held = tops(plan, p: p, position: 2, rest: 2, count: 6)
            let middle = held.first { abs($0.x - 185) < 0.5 }

            // The row's middle poster is the carousel's, and its top does not leave the line his strands hang from.
            XCTAssertEqual(middle?.y ?? .nan, GuideSuggestPlan.closedTop, accuracy: 0.001, "p = \(p)")
        }
    }

    func testTheSuggestionsShrinkOnlyWhenTheRoomIsTooSmallForThem() {
        let small = GuideSuggestPlan.make(area: CGSize(width: 343, height: 200), count: 3)

        // The row of three fits in 200 pt; the whole carousel and its words do not.
        XCTAssertEqual(small.scale(open: false), 1)
        XCTAssertEqual(small.scale(open: true), 200 / GuideSuggestPlan.openHeight, accuracy: 0.001)
        let open = small.areaRect(CGRect(x: 0, y: GuideSuggestPlan.trim, width: 343, height: GuideSuggestPlan.openHeight), open: true)
        XCTAssertGreaterThanOrEqual(open.minY, -0.001)
        XCTAssertLessThanOrEqual(open.maxY, 200.001)
        // A room too short for the row shrinks it, from its top; the carousel is not shrunk by the row's room.
        let keyboard = GuideSuggestPlan.make(area: CGSize(width: 370, height: 120), count: 3)
        XCTAssertEqual(keyboard.scale(open: false), 120 / 162, accuracy: 0.001)
        XCTAssertEqual(keyboard.closedRow.maxY, 120, accuracy: 0.001)
        XCTAssertEqual(GuideSuggestPlan.make(area: CGSize(width: 200, height: 330), count: 3).scale(open: true), 1)
    }

    func testTheMiddlePosterStaysOnItsLineWhileTheTileOpens() {
        let layout = HomeHeaderLayout(width: 402, topInset: 62)
        let line = GuideSuggestPlan.closedTop
        // Where Home's own pose puts the middle poster in its tile at progress p: its place on the page minus the header's
        // height. The header shrinks as the tile opens, so on its own the poster rises above its line and settles back.
        func tileY(_ p: CGFloat) -> CGFloat {
            let closed = OpenPose.Closed(top: CGPoint(x: 0, y: layout.rowTop + line), scale: 0.9, opacity: 1)
            let poster = OpenPose.poster(p: p, d: 0, active: true, closed: closed, wing: .zero, layout: layout)
            return poster.top.y - OpenPose.header(p: p, layout: layout).height
        }

        var widest: CGFloat = 0
        for step in 0 ... 20 {
            let p = CGFloat(step) / 20
            widest = max(widest, abs(tileY(p) - line))
            XCTAssertEqual(tileY(p) + GuideSuggestPlan.headerTerm(p: p, layout: layout), line, accuracy: 0.001)
        }
        XCTAssertGreaterThan(widest, 20)
        // Closed and open it is on the line already.
        XCTAssertEqual(GuideSuggestPlan.headerTerm(p: 0, layout: layout), 0, accuracy: 0.001)
        XCTAssertEqual(GuideSuggestPlan.headerTerm(p: 1, layout: layout), 0, accuracy: 0.001)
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

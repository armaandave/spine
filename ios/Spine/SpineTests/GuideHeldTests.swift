import XCTest
@testable import Spine

/// How what the guide holds fits its room, and what its rails say about a change that isn't saved yet.
@MainActor
final class GuideHeldTests: XCTestCase {
    // MARK: Fitting

    func testSomethingShrinksOnlyAsMuchAsItMust() {
        let area = CGSize(width: 370, height: 300)

        XCTAssertEqual(GuideHeldLayout.scale(toFit: CGSize(width: 360, height: 200), in: area), 1)
        // A size worked out to fit the room exactly can come out a rounding error wider: that is no reason to shrink.
        XCTAssertEqual(GuideHeldLayout.scale(toFit: CGSize(width: 370.000000001, height: 200), in: area), 1)
        XCTAssertEqual(GuideHeldLayout.scale(toFit: CGSize(width: 360, height: 600), in: area), 0.5)
        XCTAssertEqual(GuideHeldLayout.scale(toFit: CGSize(width: 740, height: 100), in: area), 0.5)
    }

    // MARK: The posters he offers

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

    // MARK: A row of posters

    func testARowNeverOutgrowsItsAreaWhateverTheCountAndTheKeyboard() {
        let areas = [CGSize(width: 370, height: 330), CGSize(width: 370, height: 120), CGSize(width: 300, height: 80), CGSize(width: 900, height: 600)]
        for area in areas {
            for count in 1 ... 6 {
                for small in stride(from: CGFloat(0), through: 1, by: 0.25) {
                    for foot in [CGFloat(0), 22, 58] {
                        let plan = GuideRowPlan.make(count: count, area: area, small: small, cap: 108, foot: foot)
                        let width = plan.posterWidth * CGFloat(count) + GuideRowPlan.gap * CGFloat(count - 1)

                        XCTAssertLessThanOrEqual(width, area.width + 0.001, "\(count) in \(area), small \(small)")
                        XCTAssertLessThanOrEqual(plan.height, area.height + 0.001, "\(count) in \(area), small \(small)")
                        XCTAssertLessThanOrEqual(plan.posterWidth, 108 + 0.001)
                    }
                }
            }
        }
    }

    func testARowShrinksTowardASmallPosterAsTheKeyboardComesUp() {
        let area = CGSize(width: 370, height: 330)
        var last = CGFloat.infinity
        for small in stride(from: CGFloat(0), through: 1, by: 0.1) {
            let plan = GuideRowPlan.make(count: 3, area: area, small: small, cap: 108, foot: 22)

            XCTAssertLessThanOrEqual(plan.posterWidth, last + 0.001, "it never grows while the keyboard comes up")
            last = plan.posterWidth
        }
        let big = GuideRowPlan.make(count: 3, area: area, small: 0, cap: 108, foot: 22)
        let little = GuideRowPlan.make(count: 3, area: area, small: 1, cap: 108, foot: 22)
        XCTAssertEqual(big.posterWidth, 108, "as big as its cap lets it be")
        XCTAssertEqual(little.posterHeight, GuideRowPlan.smallHeight, accuracy: 0.001)
        XCTAssertEqual(little.height, GuideRowPlan.smallHeight, accuracy: 0.001, "what stood under the posters has gone")
        // Out of range, the number counts as the nearest end.
        XCTAssertEqual(GuideRowPlan.make(count: 3, area: area, small: 2, cap: 108, foot: 22), little)
        XCTAssertEqual(GuideRowPlan.make(count: 3, area: area, small: -1, cap: 108, foot: 22), big)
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

    /// What the suggestions' tile is laid out in on a 402 pt phone, as the stage gives it.
    private let carouselLayout = HomeHeaderLayout(width: 402, topInset: 62)

    private func tops(
        _ plan: GuideSuggestPlan, p: CGFloat, position: CGFloat = 0, rest: Int = 0, count: Int, swipeOpened: Bool = false
    ) -> [CGPoint] {
        plan.strandTops(
            p: p, position: position, rest: rest, lifts: Array(repeating: 0, count: count), swipeOpened: swipeOpened,
            layout: carouselLayout
        ).map(\.point)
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

    func testEveryPosterGoesStraightToItsPlaceWhileTheTileOpens() {
        let plan = GuideSuggestPlan.make(area: CGSize(width: 370, height: 330), count: 6)
        let row = tops(plan, p: 0, position: 1, rest: 1, count: 6).map(\.y)
        let open = tops(plan, p: 1, position: 1, rest: 1, count: 6).map(\.y)
        XCTAssertTrue(row.count == 3 && row.allSatisfy { abs($0 - GuideSuggestPlan.closedTop) < 0.001 })

        for step in 1 ..< 20 {
            let held = tops(plan, p: CGFloat(step) / 20, position: 1, rest: 1, count: 6).map(\.y)

            // The middle one keeps its line and the ones beside it go down to theirs, none past it and back.
            XCTAssertEqual(held.count, 3)
            for (index, y) in held.enumerated() {
                XCTAssertGreaterThanOrEqual(y, row[index] - 0.001, "poster \(index), step \(step)")
                XCTAssertLessThanOrEqual(y, open[index] + 0.001, "poster \(index), step \(step)")
            }
        }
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

    // MARK: The stage

    func testTheMarkIsCentredAndComesDownToASmallMarkWithTheKeyboard() {
        let size = CGSize(width: 402, height: 874)
        let big = GuideStageGeometry(size: size, safeTop: 62, small: 0)
        let little = GuideStageGeometry(size: size, safeTop: 62, small: 1)

        XCTAssertEqual(big.markHeight, GuideStageGeometry.bigMarkHeight, accuracy: 0.001)
        XCTAssertEqual(little.markHeight, GuideStageGeometry.smallMarkHeight, accuracy: 0.001)
        for geometry in [big, little, GuideStageGeometry(size: size, safeTop: 62, small: 0.4)] {
            XCTAssertEqual(geometry.mark.midX, size.width / 2, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(geometry.mark.minY, 62, "under the status bar")
        }
        XCTAssertEqual(GuideStageGeometry(size: size, safeTop: 62, small: 3).mark, little.mark, "past the end counts as the end")
        XCTAssertEqual(GuideStageGeometry(size: size, safeTop: 62, small: -3).mark, big.mark)
    }

    func testWhatHeHoldsHangsUnderTheMarkInTheRoomHisWordsLeave() {
        let size = CGSize(width: 402, height: 874)
        for small in [CGFloat(0), 0.5, 1] {
            let geometry = GuideStageGeometry(size: size, safeTop: 62, small: small)

            XCTAssertGreaterThan(geometry.heldTop, geometry.mark.maxY, "room for the strands")
            XCTAssertEqual(geometry.heldRoom.width, size.width)
            XCTAssertLessThanOrEqual(
                geometry.heldTop + geometry.heldRoom.height + GuideStageGeometry.wordsReserve, size.height,
                "his words keep their space"
            )
        }
        let tiny = GuideStageGeometry(size: CGSize(width: 402, height: 200), safeTop: 62, small: 0)
        XCTAssertEqual(tiny.heldRoom.height, 0, "a stage too short for it leaves no negative room")
    }
}

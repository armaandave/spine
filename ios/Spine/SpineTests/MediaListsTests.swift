import SwiftUI
import XCTest
@testable import Spine

@MainActor
final class MediaListsTests: XCTestCase {
    // MARK: The server's answer

    func testDecodesTheServersShapeAndLeavesOutAListItCantRead() throws {
        let json = """
        {
            "featured": {"count": 2, "results": [
                {"id": "not a list"},
                {
                    "id": 12, "name": "Best Picture", "media_types": ["movie"], "items_count": 98,
                    "items": [
                        {"ref": {"source": "tmdb", "media_type": "movie", "media_id": "545611"}, "title": "Nomadland"},
                        {"ref": {"source": "tmdb", "media_type": "movie", "media_id": "496243"}, "title": "Parasite"}
                    ],
                    "index": 1, "before": 5, "place": null, "places": null, "won": true, "year_won": "2020",
                    "featured": {
                        "id": 12, "name": "Oscars Best Picture", "slug": "oscars-best-picture", "description": "",
                        "is_ranked": false, "items_count": 98, "media_types": ["movie"], "kind": "award",
                        "source": {"name": "Oscars", "url": null, "icon_url": null}, "cadence": "annual"
                    }
                }
            ]},
            "community": {"count": 1, "results": [{
                "id": 40, "name": "Best of the 2010s", "media_types": ["movie"], "items_count": 50,
                "items": [{"ref": {"source": "tmdb", "media_type": "movie", "media_id": "496243"}, "title": "Parasite"}],
                "index": 0, "before": 2, "place": 3, "places": 50,
                "owner": {"id": 5, "username": "theo", "display_name": "Theo", "avatar_url": null}
            }]}
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let lists = try decoder.decode(MediaLists.self, from: Data(json.utf8))

        XCTAssertEqual(lists.count, 3)
        XCTAssertEqual(lists.featured.results.map(\.id), [12])
        let oscars = try XCTUnwrap(lists.featured.results.first)
        XCTAssertEqual(oscars.items.map(\.title), ["Nomadland", "Parasite"])
        XCTAssertEqual(oscars.index, 1)
        XCTAssertEqual(oscars.before, 5)
        XCTAssertEqual(oscars.won, true)
        XCTAssertEqual(oscars.featured?.source?.name, "Oscars")
        XCTAssertNil(oscars.owner)
        let theos = try XCTUnwrap(lists.community.results.first)
        XCTAssertEqual(theos.owner?.username, "theo")
        XCTAssertEqual(theos.place, 3)
        XCTAssertNil(theos.featured)
    }

    func testAListSaysWhereTheTitleStandsInIt() {
        XCTAssertEqual(row(count: 500, place: 17, places: 500).standing, "17 of 500")
        XCTAssertEqual(row(count: 98, won: true, yearWon: "2020").standing, "2020")
        XCTAssertEqual(row(count: 98, won: true).standing, "")
        XCTAssertEqual(
            row(count: 24).standing,
            ListCountWords.text(count: 24, mediaTypes: ["movie"], isPeople: false)
        )
    }

    func testACommunityListNamesItsMaker() {
        let theos = row(owner: 5)
        XCTAssertEqual(theos.ownerName(viewerId: 1), "user5")
        XCTAssertNotEqual(theos.ownerName(viewerId: 5), "user5")
        XCTAssertNil(row().ownerName(viewerId: 1))
    }

    // MARK: What shows

    func testTheTitlePageShowsThreeWithOneOfTheCommunitys() {
        XCTAssertEqual(lists(featured: [1, 2, 3], community: [4, 5]).highlights.map(\.id), [1, 2, 4])
        // A kind with too few leaves room for the other.
        XCTAssertEqual(lists(featured: [1], community: [4, 5, 6]).highlights.map(\.id), [1, 4, 5])
        XCTAssertEqual(lists(featured: [1, 2, 3, 7]).highlights.map(\.id), [1, 2, 3])
        XCTAssertEqual(lists(community: [4, 5, 6, 7]).highlights.map(\.id), [4, 5, 6])
        XCTAssertEqual(lists(featured: [1], community: [4]).highlights.map(\.id), [1, 4])
        XCTAssertTrue(MediaLists().highlights.isEmpty)
    }

    func testTheListsPageOpensFromFour() {
        XCTAssertFalse(lists(featured: [1]).hasMore)
        XCTAssertFalse(lists(featured: [1, 2], community: [4]).hasMore)
        XCTAssertTrue(lists(featured: [1, 2], community: [4, 5]).hasMore)
        XCTAssertTrue(lists(featured: [1, 2, 3, 7]).hasMore)
    }

    func testTheListsPageHasASideForEachKindThereIs() {
        XCTAssertEqual(lists(featured: [1], community: [4]).kinds(viewerId: 1).map(\.id), [.featured, .community])
        XCTAssertEqual(lists(featured: [1]).kinds(viewerId: 1).map(\.id), [.featured])
        XCTAssertEqual(lists(community: [4]).kinds(viewerId: 1).map(\.id), [.community])
    }

    func testTheCommunitysSideIsYoursWhileYouMadeThemAll() {
        let mine = MediaLists(community: MediaListGroup(count: 2, results: [row(id: 1, owner: 9), row(id: 2, owner: 9)]))
        let shared = MediaLists(community: MediaListGroup(count: 2, results: [row(id: 1, owner: 5), row(id: 2, owner: 9)]))
        let yours = mine.kinds(viewerId: 9).first?.title
        XCTAssertNotEqual(yours, shared.kinds(viewerId: 9).first?.title)
        XCTAssertEqual(mine.kinds(viewerId: nil).first?.title, shared.kinds(viewerId: 9).first?.title)
    }

    // MARK: The rail

    func testARailIsScrolledToItsTitle() {
        func litX(index: Int, before: Int, count: Int) -> CGFloat {
            LitRailLayout.firstX(index: index, before: before, count: count, width: 402)
                + CGFloat(index) * (LitRailLayout.posterWidth + LitRailLayout.spacing)
        }
        // In the middle of the rail, if the list goes on both ways.
        XCTAssertEqual(litX(index: 3, before: 13, count: 500), 175)
        // The first place starts the rail and the last one ends it.
        XCTAssertEqual(litX(index: 0, before: 0, count: 500), 16)
        XCTAssertEqual(litX(index: 6, before: 493, count: 500), 402 - 16 - 52)
        // A list shorter than the rail doesn't scroll.
        XCTAssertEqual(litX(index: 2, before: 0, count: 3), 16 + 2 * 58)
    }

    // MARK: The header

    func testTheHeaderOpenAndFolded() {
        let open = header(fold: 0)
        XCTAssertEqual(open.plate, CGRect(x: 14, y: 118, width: 402, height: 114))
        XCTAssertEqual(open.poster, CGRect(x: 165, y: 66, width: 100, height: 150))
        let bar = header(fold: 1)
        XCTAssertEqual(bar.plate, CGRect(x: 72, y: 62, width: 342, height: 52))
        XCTAssertEqual(bar.poster, CGRect(x: 229.5, y: 68, width: 27, height: 40))
    }

    func testTheFirstRailKeepsItsGapUnderThePlate() {
        for fold in stride(from: CGFloat(0), through: 1, by: 0.125) {
            let firstRail = 66 + MediaListsHeaderLayout.openBottom + MediaListsHeaderLayout.railGap
                - MediaListsHeaderLayout.foldDistance * fold
            XCTAssertEqual(firstRail - header(fold: fold).plate.maxY, MediaListsHeaderLayout.railGap, accuracy: 0.01)
        }
    }

    func testThePosterTakesOffFromItsRail() {
        for fold in [CGFloat(0), 0.5, 1] {
            let onTheRail = header(fold: fold, flight: 0, glass: 0)
            XCTAssertEqual(onTheRail.poster, rail)
            XCTAssertEqual(onTheRail.posterCorner, PosterSlot.listRail.cornerRadius)
            // The plate starts behind it.
            XCTAssertEqual(onTheRail.plate.minX, rail.minX)
            XCTAssertEqual(onTheRail.plate.width, rail.width)
        }
    }

    func testANumberStandsOverItsNameThenBesideIt() {
        let open = header(fold: 0).side(0, number: 80, name: 68)
        XCTAssertEqual(open.number.x, (14 + 165) / 2)
        XCTAssertEqual(open.name.x, open.number.x)
        XCTAssertLessThan(open.number.y, open.name.y)
        XCTAssertEqual(open.numberScale, 1)

        let bar = header(fold: 1).side(1, number: 80, name: 68)
        let gap = bar.name.x - 68 / 2 - (bar.number.x + 80 * bar.numberScale / 2)
        XCTAssertEqual(gap, 6, accuracy: 0.01)
        // The pair is in the middle of its half.
        let left = bar.number.x - 80 * bar.numberScale / 2
        let right = bar.name.x + 68 / 2
        XCTAssertEqual((left + right) / 2, (256.5 + 414) / 2, accuracy: 0.01)
    }

    func testANumberTooLongForItsHalfStartsSmaller() {
        let side = header(fold: 0).side(0, number: 200, name: 68)
        XCTAssertLessThanOrEqual(200 * side.numberScale, 165 - 14 - 20)
    }

    func testOneKindsLineIsCenteredAndFoldsToACapsule() {
        let line = MediaListsHeaderLayout.Line(count: 36, word: 120)
        for fold in [CGFloat(0), 0.5, 1] {
            let layout = header(fold: fold, line: line)
            let left = layout.poster.minX - layout.lineGap - line.count * layout.lineScale
            let right = layout.poster.maxX + layout.lineGap + line.word * layout.lineScale
            XCTAssertEqual((left + right) / 2, 215, accuracy: 0.01)
            XCTAssertEqual(layout.plate.midX, 215, accuracy: 0.01)
            if fold == 1 {
                XCTAssertEqual(left - layout.plate.minX, 18, accuracy: 0.01)
                XCTAssertEqual(layout.plateCorner, layout.plate.height / 2)
            }
        }
    }

    func testAWordIsPlacedByItsInk() {
        let word = HeadlineWord("11", size: 70, tracking: -3)
        XCTAssertGreaterThan(word.width, 0)
        let ink = word.placed(at: CGPoint(x: 100, y: 50), anchor: 0.5, scale: 0.5).boundingRect
        XCTAssertEqual(ink.midX, 100, accuracy: 0.1)
        XCTAssertEqual(ink.midY, 50, accuracy: 0.5)
        XCTAssertEqual(ink.width, word.width / 2, accuracy: 0.1)
    }

    // MARK: The two sides

    func testTheSidesFoldTogetherAndKeepTheirOwnPlacePastIt() {
        let scroll = MediaListsScroll()
        scroll.scrolled(0, to: 59)
        XCTAssertEqual(scroll.fold, 0.5)
        XCTAssertEqual(scroll.offset(bringingIn: 1), 59)

        scroll.scrolled(0, to: 700)
        XCTAssertEqual(scroll.fold, 1)
        XCTAssertEqual(scroll.offset(bringingIn: 1), MediaListsHeaderLayout.foldDistance)

        scroll.scrolled(1, to: 300)
        XCTAssertEqual(scroll.offset(bringingIn: 1), 300)
    }

    func testTheHeaderFollowsTheSideOnScreen() {
        let scroll = MediaListsScroll()
        scroll.scrolled(1, to: 118)
        XCTAssertEqual(scroll.fold, 0)
        scroll.slid(to: 0.4)
        XCTAssertEqual(scroll.side, 0)
        scroll.slid(to: 0.6)
        XCTAssertEqual(scroll.side, 1)
        XCTAssertEqual(scroll.fold, 1)
        scroll.slid(to: 1.1)
        XCTAssertEqual(scroll.slide, 1)
    }

    // MARK: Loading

    func testLoadingFillsTheSection() async {
        let viewModel = makeViewModel { self.lists(featured: [1]) }
        await viewModel.loadLists()
        XCTAssertEqual(viewModel.lists.count, 1)
    }

    func testAFailedLoadKeepsWhatThereWas() async {
        var signedOut = false
        let viewModel = makeViewModel { throw APIError.httpStatus(500, nil) } onUnauthorized: { signedOut = true }
        viewModel.lists = lists(featured: [1])
        await viewModel.loadLists()
        XCTAssertEqual(viewModel.lists.count, 1)
        XCTAssertFalse(signedOut)
    }

    func testAnUnauthorizedLoadSignsOut() async {
        var signedOut = false
        let viewModel = makeViewModel { throw APIError.unauthorized } onUnauthorized: { signedOut = true }
        await viewModel.loadLists()
        XCTAssertTrue(signedOut)
    }

    func testTheNewestLoadWins() async {
        var asked = 0
        let (release, releaser) = AsyncStream.makeStream(of: Void.self)
        let viewModel = makeViewModel {
            asked += 1
            guard asked == 1 else { return self.lists(featured: [1, 2]) }
            // The first answer comes last.
            for await _ in release {}
            return self.lists(featured: [1])
        }
        let first = Task { await viewModel.loadLists() }
        while asked == 0 { await Task.yield() }
        await viewModel.loadLists()
        releaser.finish()
        await first.value
        XCTAssertEqual(viewModel.lists.count, 2)
    }

    func testALoadThatComesToNothingLeavesTheOneBeforeItsAnswer() async {
        var asked = 0
        let (release, releaser) = AsyncStream.makeStream(of: Void.self)
        let viewModel = makeViewModel {
            asked += 1
            guard asked == 1 else { throw CancellationError() }
            for await _ in release {}
            return self.lists(featured: [1])
        }
        let first = Task { await viewModel.loadLists() }
        while asked == 0 { await Task.yield() }
        await viewModel.loadLists()
        releaser.finish()
        await first.value
        XCTAssertEqual(viewModel.lists.count, 1)
    }

    // MARK: Making things

    private let rail = CGRect(x: 189, y: 573, width: 52, height: 78)

    /// The header on a 430 pt phone.
    private func header(
        fold: CGFloat,
        flight: CGFloat = 1,
        glass: CGFloat = 1,
        line: MediaListsHeaderLayout.Line? = nil
    ) -> MediaListsHeaderLayout {
        MediaListsHeaderLayout(
            width: 430,
            top: 66,
            isSquare: false,
            rail: rail,
            line: line,
            fold: fold,
            flight: flight,
            glass: glass
        )
    }

    private func lists(featured: [Int] = [], community: [Int] = []) -> MediaLists {
        MediaLists(
            featured: MediaListGroup(count: featured.count, results: featured.map { row(id: $0) }),
            community: MediaListGroup(count: community.count, results: community.map { row(id: $0, owner: 5) })
        )
    }

    private func row(
        id: Int = 1,
        count: Int = 10,
        place: Int? = nil,
        places: Int? = nil,
        won: Bool? = nil,
        yearWon: String? = nil,
        owner: Int? = nil
    ) -> MediaListRow {
        MediaListRow(
            id: id,
            name: "A list",
            mediaTypes: ["movie"],
            itemsCount: count,
            items: [],
            index: 0,
            before: 0,
            place: place,
            places: places,
            won: won,
            yearWon: yearWon,
            owner: owner.map { UserSummary(id: $0, username: "user\($0)", displayName: "", avatarUrl: nil) }
        )
    }

    private func makeViewModel(
        answer: @escaping @MainActor () async throws -> MediaLists,
        onUnauthorized: @escaping () -> Void = {}
    ) -> MediaDetailViewModel {
        MediaDetailViewModel(
            ref: MediaRef(
                itemId: nil,
                source: "tmdb",
                mediaType: "movie",
                mediaId: "496243",
                seasonNumber: nil,
                episodeNumber: nil
            ),
            mediaRepository: ListsRepository(answer: answer),
            trackingRepository: SurfacesTrackingRepository(),
            diaryRepository: SurfacesDiaryRepository(),
            onUnauthorized: onUnauthorized
        )
    }
}

private struct ListsRepository: MediaRepository {
    let answer: @MainActor () async throws -> MediaLists

    func lists(ref _: MediaRef) async throws -> MediaLists { try await answer() }

    func meta() async throws -> MetaResponse { fatalError("Not used") }
    func search(query _: String, mediaType _: String) async throws -> [MediaSummary] { fatalError("Not used") }
    func detail(ref _: MediaRef) async throws -> MediaDetail { fatalError("Not used") }
    func reviews(ref _: MediaRef) async throws -> [MediaReview] { fatalError("Not used") }
    func posters(ref _: MediaRef) async throws -> [PosterOption] { fatalError("Not used") }
    func savePoster(ref _: MediaRef, posterURL _: String) async throws -> PosterSaveResponse { fatalError("Not used") }
    func backdrops(ref _: MediaRef) async throws -> [PosterOption] { fatalError("Not used") }
    func saveBackdrop(ref _: MediaRef, backdropURL _: String) async throws -> BackdropSaveResponse { fatalError("Not used") }
    func homePicture() async throws -> HomePictureResponse { HomePictureResponse(picture: nil, canChange: false) }
    func setHomePicture(ref _: MediaRef, backdropURL _: String) async throws -> HomePictureResponse { HomePictureResponse(picture: nil, canChange: false) }
    func logos(ref _: MediaRef) async throws -> [LogoOption] { fatalError("Not used") }
    func saveLogo(ref _: MediaRef, logoURL _: String) async throws -> LogoSaveResponse { fatalError("Not used") }
}

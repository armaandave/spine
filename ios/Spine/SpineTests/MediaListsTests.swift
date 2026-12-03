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

    // MARK: On the spine

    func testEachListStartsWhereTheOneBeforeItEnds() {
        let rows = MediaListsLayout.rows(of: lists(featured: [1, 2], community: [3, 4]), poster: film)
        XCTAssertEqual(rows.map(\.id), [1, 2, 3, 4], "The featured ones come first")
        // The bones are counted from the end of the first row, where the drawing with the mark's bend ends.
        XCTAssertEqual(rows.map { $0.top + $0.height }.dropLast(), rows.map(\.top).dropFirst())
        XCTAssertEqual(rows[0].top + rows[0].height, 0)
    }

    func testTheCommunitysListsComeAfterAWiderGap() {
        func gaps(_ lists: MediaLists) -> [CGFloat] {
            MediaListsLayout.rows(of: lists, poster: film).map { $0.height - $0.railHeight }
        }
        XCTAssertEqual(gaps(lists(featured: [1, 2], community: [3, 4])), [8, 24, 8, 8])
        // One kind alone has nothing to keep apart.
        XCTAssertEqual(gaps(lists(featured: [1, 2])), [8, 8])
        XCTAssertEqual(gaps(lists(community: [3, 4])), [8, 8])
        XCTAssertTrue(gaps(MediaLists()).isEmpty)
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

    func testARailIsAsTallAsItsTallestPoster() {
        func height(_ types: [String], index: Int = 0, poster: LitPoster) -> CGFloat {
            LitRailLayout.height(of: row(items: types.map(title), index: index), poster: poster)
        }
        XCTAssertEqual(height(["movie", "tv"], poster: film), 63 + 78)
        XCTAssertEqual(height(["music", "music"], poster: album), 63 + 52)
        XCTAssertEqual(height(["music", "movie"], poster: album), 63 + 78)
        // The title itself is as tall as its own page shows it.
        XCTAssertEqual(height(["music", "movie"], index: 1, poster: album), 63 + 52)
    }

    // MARK: Loading

    func testLoadingFillsTheSection() async {
        let viewModel = makeViewModel { self.lists(featured: [1]) }
        await viewModel.loadLists()
        XCTAssertEqual(viewModel.lists.featured.results.count, 1)
    }

    func testAFailedLoadKeepsWhatThereWas() async {
        var signedOut = false
        let viewModel = makeViewModel { throw APIError.httpStatus(500, nil) } onUnauthorized: { signedOut = true }
        viewModel.lists = lists(featured: [1])
        await viewModel.loadLists()
        XCTAssertEqual(viewModel.lists.featured.results.count, 1)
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
        XCTAssertEqual(viewModel.lists.featured.results.count, 2)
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
        XCTAssertEqual(viewModel.lists.featured.results.count, 1)
    }

    // MARK: Making things

    private let film = LitPoster(url: nil, title: "Parasite", mediaType: "movie", orientation: .portrait)
    private let album = LitPoster(url: nil, title: "In Rainbows", mediaType: "music", orientation: .square)

    private func title(_ mediaType: String) -> MediaSummary {
        MediaSummary(
            ref: MediaRef(
                itemId: nil, source: "test", mediaType: mediaType, mediaId: "1", seasonNumber: nil, episodeNumber: nil
            ),
            title: "A title"
        )
    }

    private func lists(featured: [Int] = [], community: [Int] = []) -> MediaLists {
        MediaLists(
            featured: MediaListGroup(results: featured.map { row(id: $0) }),
            community: MediaListGroup(results: community.map { row(id: $0, owner: 5) })
        )
    }

    private func row(
        id: Int = 1,
        count: Int = 10,
        items: [MediaSummary] = [],
        index: Int = 0,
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
            items: items,
            index: index,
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

import XCTest
@testable import Spine

final class TitleShareContentTests: XCTestCase {
    func testFactsAreTheLengthThenTheFirstGenre() throws {
        let content = TitleShareContent(detail: try detail(mediaType: "movie", extra: #"""
            "release_date": "2025-09-26",
            "details": { "runtime": 162, "genres": ["Thriller", "Comedy"], "directors": ["Paul Thomas Anderson"] }
            """#))

        XCTAssertEqual(content.title, "One Battle After Another")
        XCTAssertEqual(content.facts, "2h 42m · Thriller")
    }

    func testWithoutALengthTheFactsAreTwoGenres() throws {
        let content = TitleShareContent(detail: try detail(mediaType: "game", extra: #"""
            "details": { "genres": [{ "name": "Role-playing" }, { "name": "Turn-based" }, { "name": "Adventure" }] }
            """#))

        XCTAssertEqual(content.facts, "Role-playing · Turn-based")
    }

    func testSeasonNamesTheShowThenTheSeason() throws {
        let content = TitleShareContent(detail: try detail(mediaType: "season", season: 2, extra: #"""
            "release_date": "2025-01-17"
            """#))

        XCTAssertEqual(content.title, "One Battle After Another")
        XCTAssertEqual(content.subtitle, "Season 2 · 2025")
    }

    func testRatingsAreCountedFromTheCommunity() throws {
        let content = TitleShareContent(detail: try detail(mediaType: "music", extra: #"""
            "community": { "average_rating": "4.0", "rating_count": 3, "diary_count": 3, "review_count": 0,
              "liked_count": 0, "rating_distribution": [{ "rating": "3.5", "count": 1 }, { "rating": "4.5", "count": 2 }] }
            """#))

        XCTAssertEqual(content.shape, .square)
        XCTAssertEqual(content.counts, [0, 0, 0, 0, 0, 0, 1, 0, 2, 0])
        XCTAssertEqual(content.average, 4.0)
        XCTAssertEqual(content.ratingCount, 3)
        XCTAssertTrue(content.hasRatings)
    }

    func testNoRatingsLeavesTheBoxEmpty() throws {
        let content = TitleShareContent(detail: try detail(mediaType: "book", extra: nil))

        XCTAssertEqual(content.shape, .book)
        XCTAssertFalse(content.hasRatings)
        XCTAssertEqual(content.counts, Array(repeating: 0, count: 10))
    }

    private func detail(mediaType: String, season: Int? = nil, extra: String?) throws -> MediaDetail {
        let seasonField = season.map { #", "season_number": \#($0)"# } ?? ""
        let extraField = extra.map { ", \($0)" } ?? ""
        let json = #"""
        { "ref": { "source": "tmdb", "media_type": "\#(mediaType)", "media_id": "1"\#(seasonField) },
          "title": "One Battle After Another",
          "external_links": {}\#(extraField) }
        """#
        return try JSONDecoder.api.decode(MediaDetail.self, from: Data(json.utf8))
    }
}

import XCTest
@testable import Spine

final class CornerLetteringTests: XCTestCase {
    private func middle(_ title: String) -> [String] {
        guard let (left, right) = CornerLettering.middleLetters(of: title) else { return [] }
        let string = title as NSString
        return left == right ? [string.substring(with: left)] : [string.substring(with: left), string.substring(with: right)]
    }

    func testTheMiddleIsCountedInLettersWithoutSpaces() {
        XCTAssertEqual(middle("MULHOLLAND DRIVE"), ["A"])
        XCTAssertEqual(middle("DUNE"), ["U", "N"])
        XCTAssertEqual(middle("M"), ["M"])
        XCTAssertEqual(middle(" "), [])
    }

    /// An odd number of letters whose middle one is symmetric: its ink is centered on the diagonal.
    func testTheMiddleLetterSitsOnTheCrease() throws {
        let spec = try XCTUnwrap(CornerTitleSpec(width: 430, topInset: 59))
        let path = try XCTUnwrap(CornerLettering.path("O", radius: 55, room: spec.room, style: spec.style))
        let box = path.boundingBoxOfPath
        XCTAssertEqual(-box.midX, box.midY, accuracy: 0.1)
    }

    /// The line the letters hang from is the same distance from the glass all the way round.
    func testTheRailRunsParallelToTheGlass() {
        let edge = CornerRail(radius: 55, inset: 0)
        let rail = CornerRail(radius: 55, inset: 8)
        let glass = stride(from: -130.0, through: 130, by: 0.1).map { edge.place(at: $0).point }
        for distance in stride(from: -90.0, through: 90, by: 10) {
            let point = rail.place(at: distance).point
            let nearest = glass.map { hypot($0.x - point.x, $0.y - point.y) }.min() ?? 0
            XCTAssertEqual(nearest, 8, accuracy: 0.05, "at \(distance)")
        }
    }

    func testALongTitleStaysClearOfTheIslandOrNotchAndOnTheScreen() throws {
        for title in ["Everything Everywhere All at Once", "Dr. Strangelove or How I Learned to Stop Worrying and Love the Bomb"] {
            // 14 Pro Max, 17 Pro, 14, 11.
            for (width, topInset, radius) in [(430.0, 59.0, 55.0), (402.0, 62.0, 62.0), (390.0, 47.0, 47.33), (414.0, 48.0, 41.5)] {
                let spec = try XCTUnwrap(CornerTitleSpec(width: width, topInset: topInset))
                let box = try XCTUnwrap(
                    CornerLettering.path(title, radius: radius, room: spec.room, style: spec.style)
                ).boundingBoxOfPath
                XCTAssertGreaterThanOrEqual(box.minX, -spec.room - 0.5, title)
                XCTAssertLessThanOrEqual(box.maxX, 0, title)
                XCTAssertGreaterThanOrEqual(box.minY, 0, title)
            }
        }
    }

    func testATitleTooLongLosesItsSubtitleBeforeItsWords() {
        let candidates = CornerLettering.candidates("THE LORD OF THE RINGS: THE TWO TOWERS")
        XCTAssertEqual(Array(candidates.prefix(3)), [
            "THE LORD OF THE RINGS: THE TWO TOWERS", "THE LORD OF THE RINGS", "THE LORD OF THE…",
        ])
    }

    /// The profile's corner names the title its picture is from: the chosen one's, else the Hall of Fame film's.
    @MainActor
    func testTheProfileCornerNamesThePicturesTitle() throws {
        func summary(_ title: String, backdrop: String?) throws -> MediaSummary {
            let backdropField = backdrop.map { "\"backdrop_url\": \"\($0)\"," } ?? ""
            return try JSONDecoder.api.decode(MediaSummary.self, from: Data("""
            {
              "ref": { "item_id": null, "source": "tmdb", "media_type": "movie", "media_id": "1", "season_number": null, "episode_number": null },
              \(backdropField)
              "title": "\(title)",
              "image_url": null,
              "poster_url": null,
              "poster_orientation": "portrait"
            }
            """.utf8))
        }
        let plain = RefreshTestCase.makeProfile()
        XCTAssertNil(ProfileFavorites.backdropTitle(for: plain))

        let crowned = plain.replacingHallOfFame([try summary("Heat", backdrop: "https://example.com/heat.jpg")])
        XCTAssertEqual(ProfileFavorites.backdropTitle(for: crowned), "Heat")
        XCTAssertNil(ProfileFavorites.backdropTitle(for: plain.replacingHallOfFame([try summary("Heat", backdrop: nil)])))

        let chosen = crowned.replacingProfileBackdrop(ProfileBackdropSaveResponse(
            profileBackdropUrl: "https://example.com/alien.jpg",
            profileBackdropItem: try summary("Alien", backdrop: "https://example.com/alien.jpg")
        ))
        XCTAssertEqual(ProfileFavorites.backdropTitle(for: chosen), "Alien")
        let unknown = crowned.replacingProfileBackdrop(
            ProfileBackdropSaveResponse(profileBackdropUrl: "https://example.com/alien.jpg", profileBackdropItem: nil)
        )
        XCTAssertNil(ProfileFavorites.backdropTitle(for: unknown))
    }

    /// Search, where a backdrop is chosen, shows every kind; the server takes only these.
    @MainActor
    func testOnlyMoviesShowsAndGamesCanBeAProfilesBackdrop() {
        let kinds = ["movie", "tv", "season", "anime", "manga", "game", "book", "comic", "music"]
        let taken = kinds.filter {
            ProfileFavorites.canBeBackdrop(
                MediaRef(itemId: nil, source: "tmdb", mediaType: $0, mediaId: "1", seasonNumber: nil, episodeNumber: nil)
            )
        }
        XCTAssertEqual(taken, ["movie", "tv", "game"])
    }
}

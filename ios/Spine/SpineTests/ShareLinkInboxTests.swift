import XCTest
@testable import Spine

final class ShareLinkInboxTests: XCTestCase {
    func testOnlyShareLinksAreKept() {
        XCTAssertTrue(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/@armaan/film/dune-part-two")!))
        XCTAssertTrue(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/@armaan")!))
        XCTAssertFalse(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/@armaan/film")!))
        XCTAssertTrue(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/@armaan/show/severance-season-2?s=x7Kq2")!))
        XCTAssertFalse(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/@armaan/film/dune/card.jpg")!))
        XCTAssertFalse(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/api/v1/health/")!))
        XCTAssertFalse(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/@/film/dune")!))
    }

    func testTitleAndListLinksAreKept() {
        XCTAssertTrue(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/film/dune-part-two")!))
        XCTAssertTrue(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/show/severance-season-2/")!))
        XCTAssertTrue(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/@armaan/list/best-of-2025?s=k")!))
        XCTAssertFalse(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/film/dune/card.jpg")!))
        XCTAssertFalse(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/films/dune")!))
        XCTAssertFalse(ShareLinkInbox.isShareLink(URL(string: "https://api.spine-api.com/armaan/movie")!))
    }

    func testResolutionDecodesTheTitleALinkOpens() throws {
        let json = """
        {"media": {"source": "tmdb", "media_type": "season", "media_id": "95396", "season_number": 2,
         "episode_number": null, "item_id": 12}}
        """
        let resolution = try JSONDecoder.api.decode(ShareLinkResolution.self, from: Data(json.utf8))

        XCTAssertEqual(resolution.media?.mediaType, "season")
        XCTAssertEqual(resolution.media?.seasonNumber, 2)
        XCTAssertNil(resolution.listId)
    }

    func testResolutionDecodesTheCardALinkOpens() throws {
        let json = """
        {"entry_id": 7, "can_view": false, "title": "Frieren", "picture_url": "https://x.test/card.jpg",
         "user": {"id": 2, "username": "saiuri", "display_name": "Saiuri", "avatar_url": null}}
        """
        let resolution = try JSONDecoder.api.decode(ShareLinkResolution.self, from: Data(json.utf8))

        XCTAssertEqual(resolution.entryId, 7)
        XCTAssertEqual(resolution.canView, false)
        XCTAssertEqual(resolution.user?.username, "saiuri")
    }

    func testResolutionDecodesTheProfileALinkOpens() throws {
        let resolution = try JSONDecoder.api.decode(ShareLinkResolution.self, from: Data(#"{"profile": "saiuri"}"#.utf8))

        XCTAssertEqual(resolution.profile, "saiuri")
        XCTAssertNil(resolution.entryId)
    }
}

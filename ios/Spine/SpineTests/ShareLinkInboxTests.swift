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

import XCTest
@testable import Spine

/// Choosing a backdrop from Search: only the kinds whose backdrops can be shown get a tab.
@MainActor
final class BackdropSearchTabsTests: XCTestCase {
    private let everyKind = ["movie", "tv", "anime", "manga", "game", "book", "comic", "music"]

    private func tabs(_ kinds: [String]?) -> [String] {
        SearchViewModel.tabs(for: everyKind, supportedMediaTypes: kinds, includesUsers: kinds == nil)
    }

    func testOnlyTheKindsABackdropCanBeFromHaveATab() {
        XCTAssertEqual(tabs(HomeTopArtPick.eligibleTypes), ["movie", "tv", "anime", "game"])
        // The server refuses anime as a profile's backdrop.
        XCTAssertEqual(tabs(ProfileFavorites.backdropTypes), ["movie", "tv", "game"])
        // Search itself keeps All, every kind you have on, and People.
        XCTAssertEqual(tabs(nil), [APIConstants.allMedia] + everyKind + [SearchViewModel.usersScope])
    }

    func testTheTabItOpensOnIsAlwaysOneOfThem() {
        func opening(_ kinds: [String]?, lastUsed: String) -> String {
            SearchViewModel.openingTab(supportedMediaTypes: kinds, lastUsed: lastUsed)
        }
        XCTAssertEqual(opening(HomeTopArtPick.eligibleTypes, lastUsed: "anime"), "anime")
        XCTAssertEqual(opening(ProfileFavorites.backdropTypes, lastUsed: "game"), "game")
        XCTAssertEqual(opening(ProfileFavorites.backdropTypes, lastUsed: "anime"), "movie")
        XCTAssertEqual(opening(HomeTopArtPick.eligibleTypes, lastUsed: "book"), "movie")
        XCTAssertEqual(opening(nil, lastUsed: "book"), APIConstants.allMedia)
    }
}

import XCTest
@testable import Spine

final class AIChatTests: XCTestCase {
    @MainActor
    func testASignInKnowsWhetherTheAIChatIsOn() throws {
        let json = #"""
        {"access": "a", "refresh": "r", "user": {"id": 1, "username": "mobile", "display_name": "Mobile",
         "is_private": false, "preferences": {"ai_enabled": true, "enabled_media_types": ["movie"]}}}
        """#
        let response = try JSONDecoder.api.decode(AuthTokenResponse.self, from: Data(json.utf8))

        XCTAssertEqual(response.user.aiEnabled, true)
    }
}

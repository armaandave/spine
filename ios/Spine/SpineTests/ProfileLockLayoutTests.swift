import XCTest
@testable import Spine

final class ProfileLockLayoutTests: XCTestCase {
    /// Someone else's profile: Back and Share on the left, ⋯ on the right.
    private func pushedProfileDock(width: CGFloat) -> CGRect {
        ProfileLockLayout.dock(width: width, topInset: 59, leftButtonsWidth: 16 + 42 + 8 + 38, rightButtonsWidth: 16 + 38)
    }

    func testHeldPictureIsCenteredOnTheScreenOnSomeoneElsesProfile() {
        let avatarSize = ProfileLockLayout.avatarSize
        for width: CGFloat in [375, 390, 393, 402, 430, 440] {
            let minX = ProfileLockLayout.rowMinX(rowWidth: avatarSize, screenWidth: width, dock: pushedProfileDock(width: width))

            XCTAssertEqual(minX + avatarSize / 2, width / 2, accuracy: 0.001, "\(width) pt wide")
        }
    }

    func testHeldRowTooWideForTheMiddleSlidesOverOnlyToClearTheButtons() {
        let width: CGFloat = 393
        let dock = pushedProfileDock(width: width)

        let fits: CGFloat = 140
        XCTAssertEqual(ProfileLockLayout.rowMinX(rowWidth: fits, screenWidth: width, dock: dock) + fits / 2, width / 2, accuracy: 0.001)

        let wide: CGFloat = 200
        let minX = ProfileLockLayout.rowMinX(rowWidth: wide, screenWidth: width, dock: dock)
        XCTAssertEqual(minX, dock.minX, accuracy: 0.001)
        XCTAssertLessThanOrEqual(minX + wide, dock.maxX)
    }
}

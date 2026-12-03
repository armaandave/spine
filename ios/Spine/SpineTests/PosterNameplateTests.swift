import XCTest
@testable import Spine

final class PosterNameplateTests: XCTestCase {
    func testANameTakesOneLineWhileItFitsAndNeverMoreThanTwo() {
        XCTAssertEqual(PosterNameplateLayout.lines("Parasite"), ["Parasite"])
        XCTAssertEqual(PosterNameplateLayout.lines("The Grand Budapest Hotel"), ["The Grand", "Budapest Hotel"])
        // What's left over stays on the second line, which is cut short there.
        XCTAssertEqual(
            PosterNameplateLayout.lines("Harry Potter and the Deathly Hallows: Part 2"),
            ["Harry Potter", "and the Deathly Hallows: Part 2"]
        )
        // A single word is never split, however long.
        XCTAssertEqual(PosterNameplateLayout.lines("Hypochondriacally"), ["Hypochondriacally"])
        XCTAssertEqual(PosterNameplateLayout.lines(" "), [])
    }
}

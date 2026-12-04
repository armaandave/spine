import XCTest
@testable import Spine

@MainActor
final class PosterNameTests: XCTestCase {
    func testASeriesGoesWithoutItsNameWhenATitleOfItIsLong() {
        let titles = [
            "The Hunger Games",
            "The Hunger Games: Catching Fire",
            "The Hunger Games: The Ballad of Songbirds & Snakes",
            "The Maze Runner",
        ]
        XCTAssertEqual(PosterName.shortened(titles, on: []), [
            "The Hunger Games: Catching Fire": "Catching Fire",
            "The Hunger Games: The Ballad of Songbirds & Snakes": "The Ballad of Songbirds & Snakes",
        ])
        XCTAssertEqual(PosterName.shortened(Array(titles.prefix(2)), on: []), [:], "None is long")
    }

    func testTheSeriesCanBeThePagesOwnTitleOrACollection() {
        let narnia = "The Chronicles of Narnia: The Lion, the Witch and the Wardrobe"
        let short = [narnia: "The Lion, the Witch and the Wardrobe"]
        XCTAssertEqual(PosterName.shortened([narnia], on: ["The Chronicles Of Narnia Collection"]), short)
        XCTAssertEqual(PosterName.shortened([narnia], on: ["The Chronicles of Narnia"]), short)
        XCTAssertEqual(PosterName.shortened([narnia], on: ["Recommendations"]), [:], "Nothing here says it's a series")
    }

    func testATitleOnlyGoesWithoutWhatItHasTo() {
        let slime = "That Time I Got Reincarnated as a Slime"
        XCTAssertEqual(PosterName.shortened([slime, "\(slime) Season 2", "\(slime) Season 2 Part 2"], on: []), [
            "\(slime) Season 2": "Season 2",
            "\(slime) Season 2 Part 2": "Season 2 Part 2",
        ], "Season 2 is a title too, but \"Part 2\" says less")
    }

    func testANameThatNeedsItsSeriesKeepsIt() {
        // "and the Half-Blood …", "II" and "3: Wild Hunt" aren't names.
        XCTAssertEqual(
            PosterName.shortened(
                ["Harry Potter and the Half-Blood Prince of the Deathly Hallows"], on: ["Harry Potter Collection"]
            ),
            [:]
        )
        let impossible = ["Mission: Impossible", "Mission: Impossible II", "Mission: Impossible - Dead Reckoning Part One"]
        XCTAssertEqual(
            PosterName.shortened(impossible, on: ["Mission: Impossible Collection"]),
            ["Mission: Impossible - Dead Reckoning Part One": "Dead Reckoning Part One"]
        )
        XCTAssertEqual(PosterName.shortened(["The Witcher 3: Wild Hunt - Game of the Year Edition"], on: ["The Witcher"]), [:])
    }
}

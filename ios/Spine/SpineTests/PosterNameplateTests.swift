import SwiftUI
import UIKit
import XCTest
@testable import Spine

@MainActor
final class PosterNameplateTests: XCTestCase {
    private func lines(_ name: String, note: String? = nil) -> [String] {
        PosterName(name, note: note).lines.map { $0.name + $0.note }
    }

    private func size(_ name: String) -> CGFloat { PosterName(name).font.pointSize }

    // MARK: Setting a name

    func testANameIsOnOneLineOrBreaksWhereItsLongerLineIsShortest() {
        XCTAssertEqual(lines("Parasite"), ["Parasite"])
        XCTAssertEqual(lines("The Grand Budapest Hotel"), ["The Grand", "Budapest Hotel"])
        XCTAssertEqual(lines("The Fellowship of the Ring"), ["The Fellowship", "of the Ring"])
        XCTAssertEqual(size("The Fellowship of the Ring"), 9.5)
    }

    func testANameBreaksAtAColonOrADashWhereItFitsThatWay() {
        XCTAssertEqual(lines("Avengers: Age of Ultron"), ["Avengers:", "Age of Ultron"], "Not \"Avengers: Age\"")
        XCTAssertEqual(lines("Dead Reckoning - Part One"), ["Dead Reckoning", "Part One"], "The line's end does for the dash")
        XCTAssertEqual(
            lines("Fantastic Beasts: The Secrets of Dumbledore"), ["Fantastic Beasts: The", "Secrets of Dumbledore"],
            "Too long after the colon"
        )
    }

    func testALongNameGetsSmallerBeforeItsCutShort() {
        let narnia = "The Chronicles of Narnia: The Lion, the Witch and the Wardrobe"
        XCTAssertEqual(lines(narnia), ["The Chronicles of Narnia: The", "Lion, the Witch and the Wardrobe"])
        XCTAssertEqual(size(narnia), 8)
        // With as much as fits on the first line, as the second loses its end.
        XCTAssertEqual(
            lines("Borat: Cultural Learnings of America for Make Benefit Glorious Nation of Kazakhstan"),
            ["Borat: Cultural Learnings of", "America for Make Benefit Glorious Nation of Kazakhstan"]
        )
    }

    func testANameHasTheRoomItNeedsOnThePage() {
        // Letters are also squeezed sideways, so what was measured has to be what's drawn, or the name loses its end.
        for title in [
            "Mockingjay - Part 2",
            "The Ballad of Songbirds & Snakes",
            "Harry Potter and the Deathly Hallows: Part 1",
            "That Time I Got Reincarnated as a Slime",
            "The Chronicles of Narnia: The Lion, the Witch and the Wardrobe",
        ] {
            let name = PosterName(title)
            for line in name.lines {
                let text = UIHostingController(rootView: Text(line.name).font(Font(name.font as CTFont)).fixedSize())
                let width = text.sizeThatFits(in: CGSize(width: 1000, height: 100)).width
                XCTAssertGreaterThan(width, 40)
                XCTAssertLessThanOrEqual(width, PosterName.room, line.name)
            }
        }
    }

    func testANoteHasTheSecondLine() {
        let season = PosterName("Season 2", note: "7 of 10")
        XCTAssertEqual(season.lines, [PosterName.Line(name: "Season 2"), PosterName.Line(note: "7 of 10")])
        // One that's too long for it starts after the name.
        let gap = PosterName("Season 1", note: "9 of 10 · E4 not watched")
        XCTAssertEqual(gap.lines, [PosterName.Line(name: "Season 1", note: " · 9 of 10"), PosterName.Line(note: "E4 not watched")])
        XCTAssertEqual(gap.font.pointSize, 9.5)
    }

    func testTheGlassIsLowerWhereEveryNameIsOnOneLine() {
        let short = [PosterName("Parasite"), PosterName("Okja")]
        XCTAssertEqual(PosterName.height(for: short), 21)
        XCTAssertEqual(PosterName.height(for: short + [PosterName("The Fellowship of the Ring")]), 29)
    }

    // MARK: Leaving out a series' name

    func testASeriesGoesWithoutItsNameWhenATitleOfItDoesntFit() {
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
        XCTAssertEqual(PosterName.shortened(Array(titles.prefix(2)), on: []), [:], "They all fit")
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
        // "and the Half-Blood …" isn't a name, and neither are "II" and "2".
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
    }
}

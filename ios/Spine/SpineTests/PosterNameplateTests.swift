import XCTest
@testable import Spine

final class PosterNameplateTests: XCTestCase {
    private func lines(_ name: String, note: String? = nil) -> [String] {
        PosterNameplateLayout.fit(name, note: note).lines.map(\.words)
    }

    func testANameTakesAsFewLinesAsItFitsIn() {
        XCTAssertEqual(lines("Parasite"), ["Parasite"])
        XCTAssertEqual(lines("The Art of Self-Defense"), ["The Art of", "Self-Defense"])
        XCTAssertEqual(lines("The Grand Budapest Hotel"), ["The Grand", "Budapest", "Hotel"])
        XCTAssertEqual(PosterNameplateLayout.fit("Parasite").scale, 1)
        XCTAssertEqual(lines(" "), [])
    }

    func testALineFitsTheRoomItsShownIn() {
        // The first line fits where three lines have room, but there are only two.
        let name = PosterNameplateLayout.fit("To Your Eternity Season 2")
        XCTAssertEqual(name.lines.map(\.words), ["To Your Eternity", "Season 2"])
        for (line, room) in zip(name.lines, PosterNameplateLayout.rooms(lines: name.lines.count)) {
            let font = UIFont.systemFont(ofSize: PosterNameplateLayout.fontSize * name.scale, weight: .bold)
            XCTAssertLessThanOrEqual((line.words as NSString).size(withAttributes: [.font: font]).width, room)
        }
    }

    func testALongNameGetsSmallerBeforeItsCutShort() {
        XCTAssertEqual(lines("The Hunger Games: Catching Fire"), ["The Hunger", "Games:", "Catching Fire"])
        XCTAssertLessThan(PosterNameplateLayout.fit("The Hunger Games: Catching Fire").scale, 1)
        // Too long at any size: what's left over stays on the last line, which ends in "…" there.
        XCTAssertEqual(
            lines("The Hunger Games: The Ballad of Songbirds & Snakes"),
            ["The Hunger", "Games: The", "Ballad of Songbirds & Snakes"]
        )
    }

    func testANoteHasItsOwnLinesUnderTheName() {
        XCTAssertEqual(lines("Season 2", note: "7 of 10"), ["Season 2", "7 of 10"])
        XCTAssertEqual(PosterNameplateLayout.fit("Season 2", note: "7 of 10").lines.map(\.isNote), [false, true])
        // A season's longest state is still there whole, and no line starts with its dot.
        XCTAssertEqual(lines("Season 1", note: "9 of 10 · E4 not watched"), ["Season 1", "9 of 10\u{A0}· E4 not", "watched"])
        // However long the name, the note keeps a line.
        XCTAssertEqual(
            lines("The Final Season: The Last Chapters of Them All", note: "Watched"),
            ["The Final Season:", "The Last Chapters of Them All", "Watched"]
        )
    }
}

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
        XCTAssertEqual(size("The Fellowship of the Ring"), 11.5)
    }

    func testANameBreaksAtAColonOrADashWhereItFitsThatWay() {
        XCTAssertEqual(lines("Avengers: Age of Ultron"), ["Avengers:", "Age of Ultron"], "Not \"Avengers: Age\"")
        XCTAssertEqual(lines("Dead Reckoning - Part One"), ["Dead Reckoning", "Part One"], "The line's end does for the dash")
        XCTAssertEqual(lines("Spider-Man: Into the Spider-Verse"), ["Spider-Man: Into", "the Spider-Verse"], "Too long after the colon")
    }

    func testALongNameGetsSmallerBeforeItsCutShort() {
        XCTAssertEqual(lines("Harry Potter and the Deathly Hallows: Part 1"), ["Harry Potter and the", "Deathly Hallows: Part 1"])
        XCTAssertGreaterThan(size("Harry Potter and the Deathly Hallows: Part 1"), 10)
        // With as much as fits on the first line, as the second loses its end.
        let narnia = "The Chronicles of Narnia: The Lion, the Witch and the Wardrobe"
        XCTAssertEqual(lines(narnia), ["The Chronicles of Narnia:", "The Lion, the Witch and the Wardrobe"])
        XCTAssertEqual(size(narnia), 9)
    }

    func testANameHasTheRoomItNeedsOnThePage() {
        // Letters stand further apart the smaller they are, so a name made smaller by just what it was over was cut short.
        for title in [
            "Mockingjay - Part 2",
            "The Ballad of Songbirds & Snakes",
            "Harry Potter and the Deathly Hallows: Part 1",
            "That Time I Got Reincarnated as a Slime",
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
        XCTAssertEqual(gap.font.pointSize, 11.5)
    }

    func testTheGlassIsLowerWhereEveryNameIsOnOneLine() {
        let short = [PosterName("Parasite"), PosterName("Okja")]
        XCTAssertEqual(PosterName.height(for: short), 21)
        XCTAssertEqual(PosterName.height(for: short + [PosterName("The Fellowship of the Ring")]), 31)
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

    // MARK: The glass

    func testTheGlassTakesItsColorsFromThePostersFoot() throws {
        let glass = PosterGlass(poster: CGSize(width: 100, height: 150), height: 31)
        // White all over, but for a red and a blue corner at the bottom.
        let poster = picture { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 150))
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 100, width: 50, height: 50))
            UIColor.blue.setFill()
            context.fill(CGRect(x: 50, y: 100, width: 50, height: 50))
        }
        let baked = try XCTUnwrap(glass.bake(poster))
        XCTAssertEqual(baked.image.size, CGSize(width: 100, height: 31))
        XCTAssertFalse(baked.isPale)
        let left = try color(of: baked.image, in: CGRect(x: 10, y: 10, width: 10, height: 10))
        let right = try color(of: baked.image, in: CGRect(x: 80, y: 10, width: 10, height: 10))
        XCTAssertGreaterThan(left.red, left.blue)
        XCTAssertGreaterThan(right.blue, right.red)
    }

    func testPaleGlassIsForDarkWordsAndDarkGlassForWhiteOnes() throws {
        let glass = PosterGlass(poster: CGSize(width: 100, height: 100), height: 21)
        for (white, isPale) in [(0.0, false), (0.45, false), (0.6, true), (1.0, true)] {
            let baked = try XCTUnwrap(glass.bake(picture { context in
                UIColor(white: white, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 100, height: 150))
            }))
            XCTAssertEqual(baked.isPale, isPale, "\(white)")
            let middle = try color(of: baked.image, in: CGRect(x: 20, y: 6, width: 60, height: 9)).red
            if isPale { XCTAssertGreaterThan(middle, 0.6) } else { XCTAssertLessThan(middle, 0.6) }
        }
    }

    private func picture(_ draw: (UIGraphicsImageRendererContext) -> Void) -> CGImage {
        UIGraphicsImageRenderer(size: CGSize(width: 100, height: 150)).image(actions: draw).cgImage!
    }

    /// The average of a part of it.
    private func color(of image: UIImage, in rect: CGRect) throws -> (red: Double, blue: Double) {
        let pixels = rect.applying(CGAffineTransform(scaleX: image.scale, y: image.scale))
        let part = try XCTUnwrap(image.cgImage?.cropping(to: pixels))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.interpolationQuality = .high
        context.draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = try XCTUnwrap(context.data)
        return (Double(data.load(as: UInt8.self)) / 255, Double(data.load(fromByteOffset: 2, as: UInt8.self)) / 255)
    }
}

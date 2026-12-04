import XCTest
@testable import Spine

final class CornerLetteringTests: XCTestCase {
    private func middle(_ title: String) -> [String] {
        guard let (left, right) = CornerLettering.middleLetters(of: title) else { return [] }
        let string = title as NSString
        return left == right ? [string.substring(with: left)] : [string.substring(with: left), string.substring(with: right)]
    }

    func testTheMiddleIsCountedInLettersWithoutSpaces() {
        XCTAssertEqual(middle("MULHOLLAND DRIVE"), ["A"])
        XCTAssertEqual(middle("DUNE"), ["U", "N"])
        XCTAssertEqual(middle("M"), ["M"])
        XCTAssertEqual(middle(" "), [])
    }

    /// An odd number of letters whose middle one is symmetric: its ink is centered on the diagonal.
    func testTheMiddleLetterSitsOnTheCrease() throws {
        let spec = try XCTUnwrap(HomeCornerSpec(width: 430, topInset: 59))
        let path = try XCTUnwrap(CornerLettering.path("O", radius: 55, room: spec.room, style: spec.style))
        let box = path.boundingBoxOfPath
        XCTAssertEqual(-box.midX, box.midY, accuracy: 0.1)
    }

    /// The line the letters hang from is the same distance from the glass all the way round.
    func testTheRailRunsParallelToTheGlass() {
        let edge = CornerRail(radius: 55, inset: 0)
        let rail = CornerRail(radius: 55, inset: 8)
        let glass = stride(from: -130.0, through: 130, by: 0.1).map { edge.place(at: $0).point }
        for distance in stride(from: -90.0, through: 90, by: 10) {
            let point = rail.place(at: distance).point
            let nearest = glass.map { hypot($0.x - point.x, $0.y - point.y) }.min() ?? 0
            XCTAssertEqual(nearest, 8, accuracy: 0.05, "at \(distance)")
        }
    }

    func testALongTitleStaysClearOfTheIslandOrNotchAndOnTheScreen() throws {
        for title in ["Everything Everywhere All at Once", "Dr. Strangelove or How I Learned to Stop Worrying and Love the Bomb"] {
            // 14 Pro Max, 17 Pro, 14, 11.
            for (width, topInset, radius) in [(430.0, 59.0, 55.0), (402.0, 62.0, 62.0), (390.0, 47.0, 47.33), (414.0, 48.0, 41.5)] {
                let spec = try XCTUnwrap(HomeCornerSpec(width: width, topInset: topInset))
                let box = try XCTUnwrap(
                    CornerLettering.path(title, radius: radius, room: spec.room, style: spec.style)
                ).boundingBoxOfPath
                XCTAssertGreaterThanOrEqual(box.minX, -spec.room - 0.5, title)
                XCTAssertLessThanOrEqual(box.maxX, 0, title)
                XCTAssertGreaterThanOrEqual(box.minY, 0, title)
            }
        }
    }

    func testATitleTooLongLosesItsSubtitleBeforeItsWords() {
        let candidates = CornerLettering.candidates("THE LORD OF THE RINGS: THE TWO TOWERS")
        XCTAssertEqual(Array(candidates.prefix(3)), [
            "THE LORD OF THE RINGS: THE TWO TOWERS", "THE LORD OF THE RINGS", "THE LORD OF THE…",
        ])
    }
}

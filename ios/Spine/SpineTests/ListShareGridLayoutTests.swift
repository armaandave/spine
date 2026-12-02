import XCTest
@testable import Spine

final class ListShareGridLayoutTests: XCTestCase {
    private let room = CGSize(width: 328, height: 330)

    func testAShortListGetsTheBiggestPosters() {
        let layout = ListShareGridLayout.fit(count: 4, shape: .poster, isRanked: false, in: room)

        XCTAssertEqual(layout.columns, 3)
        XCTAssertEqual(layout.count, 4)
        XCTAssertEqual(layout.rows, 2)
    }

    func testTwoDozenRankedPostersAllFit() {
        let layout = ListShareGridLayout.fit(count: 24, shape: .poster, isRanked: true, in: room)

        XCTAssertEqual(layout.count, 24)
        XCTAssertLessThanOrEqual(layout.height, room.height)
    }

    func testAListTooLongToFitShowsFullRows() {
        let layout = ListShareGridLayout.fit(count: 28, shape: .poster, isRanked: true, in: CGSize(width: 328, height: 240))

        XCTAssertEqual(layout.columns, 7)
        XCTAssertLessThan(layout.count, 28)
        XCTAssertEqual(layout.count % layout.columns, 0)
        XCTAssertLessThanOrEqual(layout.height, 240)
    }

    func testPeopleGoAtMostFiveAcross() {
        let layout = ListShareGridLayout.fit(count: 28, shape: .person, isRanked: false, in: room)

        XCTAssertEqual(layout.columns, 5)
        XCTAssertLessThanOrEqual(layout.height, room.height)
    }
}

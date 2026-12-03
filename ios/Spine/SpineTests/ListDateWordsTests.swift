import XCTest
@testable import Spine

/// The sentence a list's page ends its description with: the week it covers, its years, or when it last changed.
@MainActor
final class ListDateWordsTests: XCTestCase {
    private let now = FeaturedDate.parse("2026-12-02T18:00:00Z")!
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    func testAChartSaysTheTimeItCoversWithoutThisYear() {
        XCTAssertEqual(text(.chart, period: "Weekend of Nov 27, 2026"), "Weekend of Nov 27.")
        XCTAssertEqual(text(.chart, period: "Week of Dec 28, 2025"), "Week of Dec 28, 2025.")
        XCTAssertEqual(text(.chart, period: "November 2026"), "November 2026.")
        XCTAssertEqual(text(.chart, period: "Fall 2026"), "Fall 2026.")
    }

    func testAChartThatCoversADayOrTheYearSaysWhenItChanged() {
        XCTAssertEqual(text(.chart, period: "Dec 2, 2026", cadence: .daily, changed: "2026-12-02T12:00:00Z"), "Updated today.")
        XCTAssertEqual(text(.chart, period: "2026", changed: "2026-11-29T12:00:00Z"), "Updated Nov 29.")
    }

    func testAnAwardSaysItsYearsUnlessItsNameDoes() {
        XCTAssertEqual(text(.award, name: "Oscars: Best Picture", period: "1929–2026"), "1929–2026.")
        XCTAssertNil(text(.award, name: "The Booker Prize 2026", period: "2026", changed: "2026-12-01T12:00:00Z"))
        XCTAssertNil(text(.award, name: "Oscars: Best Picture", period: nil, changed: "2026-12-01T12:00:00Z"))
    }

    func testOtherListsSayWhenTheyChangedUnlessTheyNeverDo() {
        XCTAssertEqual(text(.community, cadence: .daily, changed: "2026-12-01T12:00:00Z"), "Updated yesterday.")
        XCTAssertEqual(text(.curator, period: "Since Nov 29, 2025", changed: "2025-11-28T12:00:00Z"), "Updated Nov 28, 2025.")
        XCTAssertNil(text(.canon, cadence: .static, changed: "2026-12-01T12:00:00Z"))
        XCTAssertNil(text(.curator, period: "2025", cadence: .yearly, changed: "2026-12-01T12:00:00Z"))
        XCTAssertNil(text(.community, changed: nil))
    }

    func testALiveListSaysNothing() {
        XCTAssertNil(text(.award, period: "2014–2026", live: FeaturedLiveState(status: .live)))
    }

    private func text(
        _ kind: FeaturedKind,
        name: String = "List",
        period: String? = nil,
        cadence: FeaturedCadence = .weekly,
        changed: String? = nil,
        live: FeaturedLiveState? = nil
    ) -> String? {
        ListDateWords.text(
            for: FeaturedListCard(
                id: 1,
                name: name,
                itemsCount: 10,
                mediaTypes: ["movie"],
                kind: kind,
                cadence: cadence,
                periodLabel: period,
                contentChangedAt: FeaturedDate.parse(changed),
                live: live
            ),
            now: now,
            calendar: calendar
        )
    }
}

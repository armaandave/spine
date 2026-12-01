import Foundation
import XCTest
@testable import Spine

/// The Stats revamp's pure rules: picking and clearing a chart bar, the Breakdown rows, and the new optional fields.
@MainActor
final class StatsBreakdownAndPickTests: XCTestCase {
    // MARK: - Picking a bar

    func testATapPicksABarAndTappingItAgainClearsIt() {
        var pick = StatsBarPick()
        tap("2025-03", on: &pick)
        XCTAssertEqual(pick.picked, "2025-03")

        tap("2025-03", on: &pick)
        XCTAssertNil(pick.picked, "Finger down on the picked bar and up without moving clears it")
    }

    func testTappingAnotherBarPicksThatOne() {
        var pick = StatsBarPick()
        tap("2025-03", on: &pick)

        tap("2025-04", on: &pick)
        XCTAssertEqual(pick.picked, "2025-04")
    }

    func testDraggingOffThePickedBarKeepsWhereTheFingerLifted() {
        var pick = StatsBarPick()
        tap("2025-03", on: &pick)

        pick.scrubbed(to: "2025-03")
        pick.scrubbed(to: "2025-04")
        XCTAssertEqual(pick.picked, "2025-04", "The readout follows the finger")
        pick.scrubbed(to: "2025-03")
        pick.scrubbed(to: nil)
        XCTAssertEqual(pick.picked, "2025-03", "A drag that went elsewhere and came back doesn't clear")
    }

    // MARK: - Breakdown

    func testBreakdownRowsHaveTheirSidesAndShares() {
        let rows = StatsBreakdownData.rows(
            header: header(logs: 109, rewatches: 17, reviews: 6),
            releaseYears: releaseYears(new: 40, recent: 20, older: 47),
            mediaType: "movie",
            period: .year(2026)
        )

        XCTAssertEqual(rows.map(\.leftLabel), ["2026 releases", "First watches", "Reviewed"])
        XCTAssertEqual(rows.map(\.rightLabel), ["Older", "Rewatches", "Not reviewed"])
        XCTAssertEqual(rows.map(\.left), [40, 92, 6])
        XCTAssertEqual(rows.map(\.right), [67, 17, 103])
        XCTAssertEqual(rows.map(\.leftPercent), [37, 84, 6])
        XCTAssertEqual(rows.map(\.rightPercent), [63, 16, 94])
        XCTAssertEqual(rows[0].spokenText, "2026 releases, 40, 37 percent. Older, 67")
    }

    func testBreakdownPercentsAlwaysAddUpToOneHundred() {
        for left in 0 ... 40 {
            let row = StatsBreakdownRow(id: "r", leftLabel: "a", rightLabel: "b", left: left, right: 40 - left + 1)
            XCTAssertEqual(row.leftPercent + row.rightPercent, 100)
        }
        XCTAssertEqual(StatsBreakdownRow(id: "r", leftLabel: "a", rightLabel: "b", left: 1, right: 2).leftPercent, 33)
        XCTAssertEqual(StatsBreakdownRow(id: "r", leftLabel: "a", rightLabel: "b", left: 1, right: 1).leftPercent, 50)
    }

    func testBreakdownLeavesOutARowWhoseSidesAreBothZeroAndAllTimeSaysNew() {
        let rows = StatsBreakdownData.rows(
            header: header(logs: 0, rewatches: 0, reviews: 0),
            releaseYears: releaseYears(new: 3, recent: 0, older: 0),
            mediaType: nil,
            period: .allTime
        )
        XCTAssertEqual(rows.map(\.leftLabel), ["New releases"], "The repeats and reviews rows have nothing")

        XCTAssertTrue(StatsBreakdownData.rows(header: nil, releaseYears: nil, mediaType: nil, period: .allTime).isEmpty)
        XCTAssertTrue(StatsBreakdownData.rows(
            header: header(logs: 0, rewatches: 0, reviews: 0), releaseYears: releaseYears(new: 0, recent: 0, older: 0),
            mediaType: "book", period: .allTime
        ).isEmpty, "No rows, no section")
    }

    func testBreakdownNamesFirstTimesPerTypeAndSplitsNewReleasesByTypeOnGlobalOnly() {
        XCTAssertEqual(
            ["movie", "book", "game", "music", nil].map { StatsBreakdownData.firstTimeLabel(for: $0) },
            ["First watches", "First reads", "First plays", "First listens", "First time"]
        )

        let split = StatsNewVsOlder(new: 5, recent: 1, older: 1, newByType: ["movie": 3, "tv": 2])
        let global = StatsBreakdownData.rows(header: nil, releaseYears: releaseYears(split), mediaType: nil, period: .allTime)
        XCTAssertEqual(global.first?.leftByType, ["movie": 3, "tv": 2])
        let tab = StatsBreakdownData.rows(header: nil, releaseYears: releaseYears(split), mediaType: "movie", period: .allTime)
        XCTAssertNil(tab.first?.leftByType, "A tab paints its own colour")
    }

    // MARK: - New optional fields

    func testActivityDecodesItsAveragesAndWeekdaysByTypeWhenSentAndWithoutThemWhenNot() throws {
        let sent = try decode(StatsEventActivity.self, """
        {"months": [], "weekdays": [1, 0, 0, 0, 0, 0, 2], "week_starts_on": "monday", "busiest_day": null, "busiest_month": null,
         "weekdays_by_type": {"movie": [1, 0, 0, 0, 0, 0, 1], "tv": [0, 0, 0, 0, 0, 0, 1], "bad": [1, 2]},
         "average_per_week": "2.3", "average_per_month": "9.9"}
        """)
        XCTAssertEqual(sent.averagePerWeek, "2.3")
        XCTAssertEqual(sent.averagePerMonth, "9.9")
        XCTAssertEqual(sent.weekdaysByType, ["movie": [1, 0, 0, 0, 0, 0, 1], "tv": [0, 0, 0, 0, 0, 0, 1]], "A list that isn't seven long is dropped")

        let none = try decode(StatsEventActivity.self, """
        {"months": [], "weekdays": [1, 0, 0, 0, 0, 0, 2], "week_starts_on": "monday", "busiest_day": null, "busiest_month": null,
         "average_per_week": null, "average_per_month": null}
        """)
        XCTAssertNil(none.averagePerWeek)
        XCTAssertNil(none.weekdaysByType)
        let old = try decode(StatsEventActivity.self, """
        {"months": [], "weekdays": [], "week_starts_on": "monday", "busiest_day": null, "busiest_month": null}
        """)
        XCTAssertNil(old.averagePerMonth)
    }

    func testReleaseYearsDecodeLogsByTypeAndNewByTypeWhenSentAndWithoutThemWhenNot() throws {
        let sent = try decode(StatsReleaseYears.self, """
        {"rows": [], "coverage": null, "new_vs_older": {"new": 5, "recent": 1, "older": 1, "new_by_type": {"movie": 3, "tv": 2}},
         "logs_by_year": [{"year": 2025, "logs": 4, "by_type": {"movie": 4}}]}
        """)
        XCTAssertEqual(sent.newVsOlder?.newByType, ["movie": 3, "tv": 2])
        XCTAssertEqual(sent.logsByYear.first?.byType, ["movie": 4])

        let old = try decode(StatsReleaseYears.self, """
        {"rows": [], "coverage": null, "new_vs_older": {"new": 5, "recent": 1, "older": 1}, "logs_by_year": [{"year": 2025, "logs": 4}]}
        """)
        XCTAssertNil(old.newVsOlder?.newByType)
        XCTAssertNil(old.logsByYear.first?.byType)
    }

    func testMusicGenresDecodeRatedAndAverageStarsWhenSentAndWithoutThemWhenNot() throws {
        let genres = try decode(StatsGenres.self, """
        {"rows": [], "total": 0, "coverage": null,
         "music": [{"name": "shoegaze", "titles": 7, "rated": 4, "average_stars": "4.1"}, {"name": "jazz", "titles": 2}]}
        """)

        XCTAssertEqual(genres.music[0].rated, 4)
        XCTAssertEqual(genres.music[0].averageStars?.text, "4.1")
        XCTAssertNil(genres.music[1].rated)
        XCTAssertNil(genres.music[1].averageStars)

        let rows = StatsRankedRowsData.rows(music: genres.music)
        XCTAssertEqual(rows.map(\.rated), [4, 0], "The Highest rated order reads them; a row without them has none rated")
    }

    func testHighestRatedRowsDecodeTheHeartWhenSentAndWithoutItWhenNot() throws {
        let media = """
        {"ref": {"item_id": 1, "source": "tmdb", "media_type": "movie", "media_id": "1", "season_number": null, "episode_number": null},
         "title": "One", "poster_url": null}
        """
        let loved = try decode(StatsRatedTitle.self, #"{"media": \#(media), "stars": "4.5", "day": null, "liked": true}"#)
        let plain = try decode(StatsRatedTitle.self, #"{"media": \#(media), "stars": "4.5", "day": null}"#)

        XCTAssertEqual(loved.liked, true)
        XCTAssertNil(plain.liked)
    }

    // MARK: - Helpers

    private func tap(_ bar: String, on pick: inout StatsBarPick) {
        pick.scrubbed(to: bar)
        pick.scrubbed(to: nil)
    }

    private func header(logs: Int, rewatches: Int, reviews: Int) -> StatsHeader {
        StatsHeader(
            titles: logs,
            logs: logs,
            activeDays: 1,
            longestDailyStreak: 1,
            details: [
                StatsHeaderDetail(key: "rewatches", label: "Rewatches", value: rewatches, unit: nil, approximate: false),
                StatsHeaderDetail(key: "reviews", label: "Reviews", value: reviews, unit: nil, approximate: false),
            ]
        )
    }

    private func releaseYears(new: Int, recent: Int, older: Int) -> StatsReleaseYears {
        releaseYears(StatsNewVsOlder(new: new, recent: recent, older: older))
    }

    private func releaseYears(_ counts: StatsNewVsOlder) -> StatsReleaseYears {
        StatsReleaseYears(rows: [], coverage: nil, newVsOlder: counts, logsByYear: [])
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder.api.decode(T.self, from: Data(json.utf8))
    }
}

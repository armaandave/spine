import XCTest
@testable import Spine

final class ImportRunTests: XCTestCase {
    func testAFinishedImportDecodesWhatCameInAndWhatToCheck() throws {
        let json = """
        {
          "id": 7, "source": "letterboxd", "mode": "new", "status": "succeeded",
          "created_at": "2026-12-08T04:30:00.123456-05:00", "finished_at": "2026-12-08T04:42:10-05:00",
          "minutes": 12, "total": 659, "matched": 657, "to_check": 2,
          "counts": {"diary": 412, "ratings": 590, "list_items": 88, "lists": 6},
          "posters": ["https://image.tmdb.org/t/p/w342/a.jpg"],
          "message": "Imported 657 films.",
          "unmatched": [
            {"id": 3, "title": "Possession", "year": 1981, "author": null, "media_type": "movie",
             "carries": {"diary": 1, "ratings": 1}, "can_resolve": true, "resolved": null}
          ],
          "notes": []
        }
        """
        let run = try JSONDecoder.api.decode(ImportRun.self, from: Data(json.utf8))

        XCTAssertTrue(run.hasSucceeded)
        XCTAssertFalse(run.isRunning)
        XCTAssertEqual(run.toCheck, 2)
        XCTAssertEqual(run.counts.listItems, 88)
        XCTAssertNil(run.counts.likes)
        XCTAssertEqual(run.unmatched?.first?.carries.diary, 1)
        XCTAssertEqual(run.unmatched?.first?.canResolve, true)
        XCTAssertNil(run.unmatched?.first?.resolved)
        XCTAssertEqual(run.finishedDate.map { $0.timeIntervalSince(run.createdDate!) }.map(Int.init), 729)
    }

    func testARunningImportFromTheListHasNoDoneScreenExtras() throws {
        let json = """
        {"id": 8, "source": "goodreads", "mode": "overwrite", "status": "running",
         "created_at": "2026-12-08T09:30:00Z", "finished_at": null, "minutes": null, "total": null,
         "matched": 0, "to_check": 0, "counts": {}, "posters": [], "message": ""}
        """
        let run = try JSONDecoder.api.decode(ImportRun.self, from: Data(json.utf8))

        XCTAssertTrue(run.isRunning)
        XCTAssertNil(run.total)
        XCTAssertNil(run.unmatched)
        XCTAssertNil(run.finishedDate)
    }

    func testMinutesLeftWaitsUntilEnoughIsDoneThenRoundsUp() {
        // Nothing to go on yet: no total, or under a twentieth (and at least 3) of the file.
        XCTAssertNil(ImportProgressMath.minutesLeft(matched: 10, total: nil, elapsed: 60))
        XCTAssertNil(ImportProgressMath.minutesLeft(matched: 29, total: 600, elapsed: 60))
        XCTAssertNil(ImportProgressMath.minutesLeft(matched: 2, total: 10, elapsed: 60))
        // 60 of 600 in two minutes: 540 more at the same pace is 18 minutes.
        XCTAssertEqual(ImportProgressMath.minutesLeft(matched: 60, total: 600, elapsed: 120), 18)
        // A few seconds left still says a minute; a finished file says nothing.
        XCTAssertEqual(ImportProgressMath.minutesLeft(matched: 599, total: 600, elapsed: 600), 1)
        XCTAssertNil(ImportProgressMath.minutesLeft(matched: 600, total: 600, elapsed: 600))
    }

    func testTheServersLiveActivityPushDecodesIntoTheActivity() throws {
        // ActivityKit reads a push's content-state with a plain decoder: the server's keys must match exactly.
        let pushed = #"{"matched": 312, "total": 657, "minutesLeft": 4, "phase": "running"}"#
        let state = try JSONDecoder().decode(ImportActivityAttributes.ContentState.self, from: Data(pushed.utf8))

        XCTAssertEqual(state, ImportActivityAttributes.ContentState(matched: 312, total: 657, minutesLeft: 4, phase: "running"))

        let ended = #"{"matched": 657, "total": 657, "minutesLeft": null, "phase": "done"}"#
        XCTAssertNil(try JSONDecoder().decode(ImportActivityAttributes.ContentState.self, from: Data(ended.utf8)).minutesLeft)
    }
}

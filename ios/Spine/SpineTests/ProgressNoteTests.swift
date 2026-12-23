import XCTest
@testable import Spine

/// A progress save's note (activity contract, AC-11): what the sheet sends, and what its card shows.
@MainActor
final class ProgressNoteTests: XCTestCase {
    // MARK: Saving

    private func bookSheet(page: Decimal = 121) -> ProgressUpdateViewModel {
        let ref = MediaRef(
            itemId: nil, source: "hardcover", mediaType: "book", mediaId: "progress-note", seasonNumber: nil, episodeNumber: nil
        )
        ProgressDisplayPreferences.removeMode(for: ref)
        let item = Spine.LibraryItem(
            media: MediaSummary(ref: ref, title: "Dune", posterUrl: nil, posterOrientation: .portrait, posterAccentColor: nil),
            tracking: TrackingState(trackingId: 1, status: "In progress", rating: nil, progress: nil, repeats: nil,
                                    startDate: nil, endDate: nil, notes: nil, updatedAt: nil, book: nil, game: nil, tv: nil)
        )
        return ProgressUpdateViewModel(
            title: ProgressSheetTitle(item: item),
            progress: ProgressState(kind: "pages", value: page, max: 400, unit: "page")
        )
    }

    func testWordsAloneCanBeSavedAndSendNoNumber() throws {
        let sheet = bookSheet()
        XCTAssertFalse(sheet.canSave)
        sheet.note.text = "  \n "
        XCTAssertFalse(sheet.canSave, "Blank space is not a note")

        sheet.note.text = "What a chapter"
        let request = try XCTUnwrap(sheet.saveRequest)
        XCTAssertNil(request.value, "Sending the shown place back could round the real one")
        XCTAssertEqual(request.note.words, "What a chapter")
    }

    func testANewNumberGoesWithItsNoteAndABadOneHoldsItBack() throws {
        let sheet = bookSheet()
        sheet.note = ProgressNote(text: "He did it", containsSpoilers: true)
        sheet.setNumber(150)
        XCTAssertEqual(sheet.saveRequest?.value, 150)
        XCTAssertEqual(sheet.saveRequest?.note.spoilerMark, true)

        ProgressDisplayPreferences.setMode(.percentage, for: sheet.title.ref)
        defer { ProgressDisplayPreferences.removeMode(for: sheet.title.ref) }
        sheet.selectMode(.percentage)
        sheet.setNumber(120)
        XCTAssertNil(sheet.saveRequest)
    }

    func testRequestsCarryANoteOnlyWhenThereIsOne() throws {
        let silent = BookProgressRequest(progressType: "pages", value: 10, notes: "")
        XCTAssertEqual(try keys(silent), ["progress_type", "value", "notes"])
        let note = ProgressNote(text: "Words")
        let words = BookProgressRequest(
            progressType: "pages", value: nil, notes: "", note: note.words, containsSpoilers: note.spoilerMark
        )
        XCTAssertEqual(try keys(words), ["progress_type", "notes", "note", "contains_spoilers"])

        XCTAssertEqual(try keys(GamePlaythroughWriteRequest(progressedOn: "2026-12-22")), ["progressed_on"])
        let game = GamePlaythroughWriteRequest(progressedOn: "2026-12-22", note: "Words", containsSpoilers: false)
        XCTAssertEqual(try keys(game), ["progressed_on", "note", "contains_spoilers"])

        XCTAssertNil(ProgressNote(text: " ", containsSpoilers: true).spoilerMark, "Nothing written, nothing to hide")
    }

    func testANoteStopsAtTheServersLimit() {
        let long = String(repeating: "a", count: ProgressNote.limit + 5)
        XCTAssertEqual(ProgressNote.limited(long).count, ProgressNote.limit)
        // Each family is one character to Swift and seven to the server.
        let families = String(repeating: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}", count: 300)
        XCTAssertEqual(ProgressNote.limited(families).unicodeScalars.count, ProgressNote.limit)
    }

    private func keys(_ request: some Encodable) throws -> Set<String> {
        let data = try JSONEncoder.api.encode(request)
        return Set(try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
    }

    // MARK: The card

    private let standing = FeedStanding(unit: .pages, from: 54, to: 110, total: 368, whereText: "p. 110")

    private func day(id: Int = 40, label: String? = "56 pages", note: String?, spoilers: Bool = false) throws -> ActivityItem {
        try FeedTestItems.item(
            id: -id,
            type: "progress_updated",
            objectType: "progress_day",
            objectID: id,
            objectFields: FeedTestItems.join([
                "\"label\": \(FeedTestItems.quoted(label))",
                "\"summary\": \"read 56 pages\"",
                note.map { "\"note\": \"\($0)\", \"contains_spoilers\": \(spoilers)" } ?? "",
            ]),
            source: "hardcover",
            mediaType: "book",
            title: "Dune"
        )
    }

    private func card(_ item: ActivityItem) -> FeedCardModel {
        FeedCardPresenter.model(for: item, standing: standing, isNewestOfTitle: true)
    }

    func testABarKeepsItsNoteUnderIt() throws {
        let noted = card(try day(note: "Loved this part"))
        XCTAssertNotNil(noted.meter)
        guard case let .review(text, _) = noted.details.first else { return XCTFail("The bar dropped the note") }
        XCTAssertEqual(text, "Loved this part")
        XCTAssertTrue(noted.detailsFollowMeter)
        XCTAssertFalse(noted.meterCheck, "The check is a log's")

        let silent = card(try day(note: ""))
        XCTAssertNotNil(silent.meter)
        XCTAssertTrue(silent.details.isEmpty)
        let layouts = [noted, silent].map { FeedPostLayout.make(for: $0, width: 402) }
        XCTAssertEqual(
            layouts[0].textHeight - layouts[1].textHeight,
            HomeFeedSpec.noteTop + CGFloat(layouts[0].details[0].lines) * HomeFeedSpec.textLine,
            "The card grows by the note and nothing else"
        )
    }

    func testASpoilerNoteHidesOnlyItsWords() throws {
        let model = card(try day(note: "She was the killer", spoilers: true))
        guard case .spoilers = model.details.first else { return XCTFail("The note is not covered") }
        XCTAssertFalse(model.accessibilityLabel.contains("killer"))
        XCTAssertTrue(model.accessibilityLabel.contains("56 pages"), "Where it's from stays")
        XCTAssertNotNil(model.meter)
    }

    func testANoteWithNoNewNumberSaysWhereItWasWritten() throws {
        let model = card(try day(label: nil, note: "Still thinking"))
        XCTAssertEqual(model.headline, .status(words: "p. 110", tail: nil))
        XCTAssertEqual(model.details.count, 1)
    }

    func testRevealingANoteRevealsNoLogOrOtherNote() throws {
        let first = card(try day(id: 40, note: "One", spoilers: true))
        let second = card(try day(id: 41, note: "Two", spoilers: true))
        let log = card(try FeedTestItems.log(id: 4, review: "Three", spoilers: true))
        XCTAssertEqual(log.destination, .diary(40), "The log has the first note's number")
        XCTAssertEqual(Set([first, second, log].map(\.spoilerId)).count, 3)
    }
}

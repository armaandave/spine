import SketchedSpine
import SwiftUI
import XCTest
@testable import Spine

// MARK: - The contract: what each thing he can hold decodes to

final class GuideContractTests: XCTestCase {
    private func turn(_ json: String) throws -> GuideTurn {
        try JSONDecoder.api.decode(GuideTurn.self, from: Data(json.utf8))
    }

    private func media(_ id: String, type: String = "movie", title: String = "Whiplash") -> String {
        #"{"ref": {"source": "tmdb", "media_type": "\#(type)", "media_id": "\#(id)"}, "title": "\#(title)", "poster_url": "https://example.com/\#(id).jpg"}"#
    }

    private func held(_ id: String) -> String {
        #"{"media": \#(media(id)), "stars": "4.5", "liked": true, "times": 2, "badge": "S2 E4", "standing": null}"#
    }

    func testAWaitingTurnWithPostsReadsItsDraftsStandingAndReplies() throws {
        let turn = try turn(#"""
        {"id": 41, "said": "two more", "line": "two more, right?", "state": "waiting",
         "replies": [{"text": "just one"}, {"text": "never mind", "drop": true}],
         "view": {"kind": "posts", "posts": [{
           "item": {"id": -2, "type": "progress_updated", "created_at": null, "consumed_at": "2026-12-03",
                    "actor": {"id": 1, "username": "claude", "display_name": "Claude", "avatar_url": null},
                    "media": \#(media("2", type: "tv", title: "Severance")), "person": null,
                    "object": {"type": "progress_day", "id": 0, "label": "2 episodes"}},
           "standing": {"unit": "episodes", "from": 6, "to": 8, "total": 85, "where": null}}]}}
        """#)

        XCTAssertEqual(turn.state, .waiting)
        XCTAssertEqual(turn.replies.map(\.text), ["just one", "never mind"])
        XCTAssertEqual(turn.replies.map(\.drop), [nil, true])
        guard case let .posts(posts)? = turn.view else { return XCTFail("Not posts") }
        XCTAssertEqual(posts.map(\.id), [-2])
        XCTAssertEqual(posts.first?.standing?.feedStanding?.unit, .episodes)
        XCTAssertEqual(posts.first?.standing?.feedStanding?.to, 8)
    }

    func testATitleKeepsWhereTheyStandOnIt() throws {
        let turn = try turn(#"{"id": 3, "line": "twice.", "view": {"kind": "title", "title": \#(held("1"))}}"#)

        guard case let .title(title)? = turn.view else { return XCTFail("Not a title") }
        XCTAssertEqual(title.stars, "4.5")
        XCTAssertEqual(title.liked, true)
        XCTAssertEqual(title.times, 2)
        XCTAssertEqual(title.badge, "S2 E4")
        XCTAssertEqual(turn.state, .answered)
    }

    func testAGridKeepsItsTotalHeadingAndWhetherItIsTheWall() throws {
        let turn = try turn(#"""
        {"id": 4, "line": "twelve deep", "view": {"kind": "titles", "titles": [\#(held("1")), \#(held("2"))],
         "total": 44, "dense": true, "heading": "Planning"}}
        """#)

        guard case let .titles(grid)? = turn.view else { return XCTFail("Not a grid") }
        XCTAssertEqual(grid.titles.count, 2)
        XCTAssertEqual(grid.total, 44)
        XCTAssertTrue(grid.dense)
        XCTAssertEqual(grid.heading, "Planning")
    }

    func testAListKeepsWhichItemsAreRinged() throws {
        let turn = try turn(#"""
        {"id": 5, "line": "first place, like that?", "state": "waiting", "view": {"kind": "list", "ringed": [7],
         "list": {"id": 12, "name": "Best of 2026", "slug": "best-of-2026", "description": "", "visibility": "public",
                  "owner": {"id": 1, "username": "claude", "display_name": "Claude", "avatar_url": null},
                  "items_count": 2, "like_count": 0, "preview_items": [\#(media("1")), \#(media("2"))]}}}
        """#)

        guard case let .list(list)? = turn.view else { return XCTFail("Not a list") }
        XCTAssertEqual(list.list.name, "Best of 2026")
        XCTAssertEqual(list.ringed, [7])
        XCTAssertEqual(list.list.previewItems?.count, 2)
    }

    func testAChoiceKeepsEachPickAndWhatTellsThemApart() throws {
        let turn = try turn(#"""
        {"id": 6, "line": "which one?", "view": {"kind": "choice", "choices": [
          {"pick": 0, "media": \#(media("1", title: "Dune")), "label": "2021 · Movie"},
          {"pick": 1, "media": \#(media("2", type: "book", title: "Dune")), "label": "1965 · Book"}]}}
        """#)

        guard case let .choice(choices)? = turn.view else { return XCTFail("Not a choice") }
        XCTAssertEqual(choices.map(\.pick), [0, 1])
        XCTAssertEqual(choices.map(\.label), ["2021 · Movie", "1965 · Book"])
    }

    func testSuggestionsKeepWhyEachWasChosen() throws {
        let turn = try turn(#"""
        {"id": 7, "line": "clear the evening", "view": {"kind": "suggest", "suggestions": [
          {"media": \#(media("1")), "why": "on your planning since march"}, {"media": \#(media("2")), "why": null}]}}
        """#)

        guard case let .suggest(suggestions)? = turn.view else { return XCTFail("Not suggestions") }
        XCTAssertEqual(suggestions.map(\.why), ["on your planning since march", nil])
    }

    func testAViewThisBuildCannotReadLeavesHisWordsAndAnUnknownStateIsAnswered() throws {
        let turn = try turn(#"""
        {"id": 8, "line": "look at this", "state": "vanished", "view": {"kind": "hologram", "beams": 3}}
        """#)

        XCTAssertNil(turn.view)
        XCTAssertEqual(turn.line, "look at this")
        XCTAssertEqual(turn.state, .answered)
    }

    func testTheThreadHasTurnsMoreAndTheOpeningPage() throws {
        let thread = try JSONDecoder.api.decode(GuideThread.self, from: Data(#"""
        {"turns": [{"id": 3, "said": "hi", "line": "hello"}], "has_more": true,
         "opening": {"id": 0, "line": "back already?", "replies": [{"text": "one more severance"}]}}
        """#.utf8))

        XCTAssertEqual(thread.turns.map(\.id), [3])
        XCTAssertTrue(thread.hasMore)
        XCTAssertEqual(thread.opening?.id, 0)
        XCTAssertEqual(thread.opening?.replies.map(\.text), ["one more severance"])
    }

    func testAViewWithNothingInItIsNoViewAndHisWordsStand() throws {
        let empty = [
            #"{"kind": "posts", "posts": []}"#,
            #"{"kind": "titles", "titles": [], "total": 3}"#,
            #"{"kind": "choice", "choices": []}"#,
            #"{"kind": "suggest", "suggestions": []}"#,
            // Every element is one this build can't read.
            #"{"kind": "choice", "choices": [{"pick": 0}]}"#,
        ]
        for view in empty {
            let turn = try turn(#"{"id": 9, "line": "nothing to see", "view": \#(view)}"#)

            XCTAssertNil(turn.view, view)
            XCTAssertEqual(turn.line, "nothing to see")
        }
    }

    func testAnElementThisBuildCannotReadCostsOnlyItself() throws {
        let choices = try turn(#"""
        {"id": 1, "replies": [{"text": "a"}, {"drop": true}, {"text": "b"}],
         "view": {"kind": "choice", "choices": [
           {"pick": 0, "media": \#(media("1")), "label": "x"}, {"pick": 1}, {"pick": 2, "media": \#(media("3")), "label": "z"}]}}
        """#)
        let titles = try turn(#"{"id": 2, "view": {"kind": "titles", "titles": [\#(held("1")), {"stars": "4"}, \#(held("3"))]}}"#)
        let suggestions = try turn(#"""
        {"id": 3, "view": {"kind": "suggest", "suggestions": [{"why": "no title"}, {"media": \#(media("2")), "why": null}]}}
        """#)
        let page = try JSONDecoder.api.decode(GuideTitlesPage.self, from: Data(
            #"{"count": 3, "next": 2, "results": [\#(held("1")), {"nope": 1}, \#(held("3"))]}"#.utf8
        ))

        XCTAssertEqual(choices.replies.map(\.text), ["a", "b"])
        guard case let .choice(picks)? = choices.view, case let .titles(grid)? = titles.view,
              case let .suggest(ideas)? = suggestions.view
        else { return XCTFail("A view that can be read is kept") }
        XCTAssertEqual(picks.map(\.pick), [0, 2])
        XCTAssertEqual(grid.titles.map(\.media.ref.mediaId), ["1", "3"])
        XCTAssertEqual(ideas.map(\.media.ref.mediaId), ["2"])
        XCTAssertEqual(page.results.map(\.media.ref.mediaId), ["1", "3"])
        XCTAssertEqual(page.count, 3)
    }

    func testAThreadDropsTheTurnsItCannotReadAndHasNoMoreWhenItDoesNotSay() throws {
        let thread = try JSONDecoder.api.decode(GuideThread.self, from: Data(#"""
        {"turns": [{"id": 3, "line": "hello"}, {"said": "no id"}, {"id": 5, "line": "again"}]}
        """#.utf8))

        XCTAssertEqual(thread.turns.map(\.id), [3, 5])
        XCTAssertFalse(thread.hasMore)
        XCTAssertNil(thread.opening)
    }

    func testAChangeWaitsOnlyWhileTheyCanSeeItSoTheCheckNeverSavesWhatTheyCannot() throws {
        let unseen = [
            // Posts are read whole: one a check couldn't draw makes the card unreadable.
            #""view": {"kind": "posts", "posts": [{"standing": null}]}"#,
            #""view": {"kind": "posts", "posts": []}"#,
            #""view": {"kind": "hologram"}"#,
            #""view": null"#,
        ]
        for view in unseen {
            let turn = try turn(#"{"id": 4, "line": "like that?", "state": "waiting", \#(view)}"#)

            XCTAssertEqual(turn.state, .answered, view)
        }
    }
}

// MARK: - The stream of his answer

final class GuideEventStreamTests: XCTestCase {
    private func describe(_ event: GuideEvent) -> String {
        switch event {
        case let .turn(id): "turn \(id)"
        case let .replies(replies, steer): "replies \(replies.map(\.text).joined(separator: "/")) steer=\(steer)"
        case let .view(offer): "view \(offer == nil ? "nil" : "shown")"
        case let .line(text): "line \(text)"
        case let .done(turn): "done \(turn.id) \(turn.state)"
        case .error: "error"
        }
    }

    private func read(_ lines: [String]) async throws -> [String] {
        let source = AsyncStream<String> { continuation in
            lines.forEach { continuation.yield($0) }
            continuation.finish()
        }
        var events: [String] = []
        for try await event in GuideEventStream.events(from: source) {
            events.append(describe(event))
        }
        return events
    }

    func testEventsComeOutInOrder() async throws {
        let events = try await read([
            #"data: {"type": "turn", "id": 41}"#, "",
            #"data: {"type": "replies", "replies": [{"text": "a show"}, {"text": "short"}], "steer": true}"#, "",
            #"data: {"type": "view", "view": null}"#, "",
            #"data: {"type": "line", "text": "one battle "}"#, "",
            #"data: {"type": "turn_done", "turn": {"id": 41, "line": "one battle after another", "state": "saved"}}"#,
        ])

        XCTAssertEqual(events, [
            "turn 41", "replies a show/short steer=true", "view nil", "line one battle ", "done 41 saved",
        ])
    }

    func testAnErrorEventComesOutAsAnErrorWhateverTheServerSaidInIt() async throws {
        let events = try await read([#"data: {"type": "error", "message": "I lost my train of thought."}"#])

        XCTAssertEqual(events, ["error"])
    }

    func testAKeepAliveAnUnknownEventAndBrokenJSONAreSkippedWithoutEndingTheAnswer() async throws {
        let events = try await read([
            ": keep-alive", "",
            #"data: {"type": "hologram"}"#,
            "data: not json at all",
            #"data: {"type": "line", "text": "still here"}"#,
        ])

        XCTAssertEqual(events, ["line still here"])
    }
}

// MARK: - His words

final class GuideSpeechTests: XCTestCase {
    func testALineIsSaidAtThePaceWithABreathAtACommaAndOneTickPerWord() {
        var speech = GuideSpeech(text: "hello there, you")

        // 16 letters take 0.35 s at the pace, and the comma a breath of 0.1 s on top of that.
        var ticks = speech.advance(0.44)
        XCTAssertFalse(speech.isDone)
        ticks += speech.advance(0.02)

        XCTAssertTrue(speech.isDone)
        XCTAssertEqual(ticks, 3, "one soft tick for each word")
        XCTAssertEqual(speech.said, 16)
    }

    func testANumberIsNotBrokenByABreath() {
        var speech = GuideSpeech(text: "4.5 stars")

        _ = speech.advance(9 / GuideSpeech.pace + 0.001)

        XCTAssertTrue(speech.isDone)
    }

    func testATapSaysTheRestAtOnce() {
        var speech = GuideSpeech(text: "one two three")

        _ = speech.advance(0.1)
        speech.finishNow()

        XCTAssertTrue(speech.isDone)
        XCTAssertEqual(speech.advance(1), 0)
    }

    func testMoreOfTheLineComingInMakesHimGoOnFromWhereHeWas() {
        var speech = GuideSpeech(text: "hi")
        _ = speech.advance(1)
        XCTAssertTrue(speech.isDone)

        speech.append(" there")

        XCTAssertFalse(speech.isDone)
        XCTAssertEqual(speech.said, 2)
        _ = speech.advance(1)
        XCTAssertTrue(speech.isDone)
    }

    func testTheServersWholeLineKeepsHisPlaceInIt() {
        var speech = GuideSpeech(text: "one two")
        _ = speech.advance(0.1)
        let place = speech.said

        speech.replace(with: "one two three")

        XCTAssertEqual(speech.said, place)
        XCTAssertFalse(speech.isDone)
    }
}

@MainActor
final class GuideTypistTests: XCTestCase {
    private func typist(canSpeak: Bool) -> GuideTypist {
        let typist = GuideTypist()
        typist.configure(font: .systemFont(ofSize: 20), width: 300, maxLines: 3)
        typist.update(line: "one two three four five six seven eight nine ten", isComplete: true, silent: false, canSpeak: canSpeak)
        return typist
    }

    func testHeDoesNotBeginWhereHeMayNotSpeakAndSaysItWhenHeMay() async {
        let typist = typist(canSpeak: false)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(typist.progress, 0)
        XCTAssertTrue(typist.isOpen, "his line is still to be said")

        typist.update(line: typist.text, isComplete: true, silent: false, canSpeak: true)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertGreaterThan(typist.progress, 0)
        typist.stop()
    }

    func testHeStopsWhereHeIsWhenTheTabLeavesAndGoesOnFromThere() async {
        let typist = typist(canSpeak: true)
        try? await Task.sleep(for: .milliseconds(200))
        typist.update(line: typist.text, isComplete: true, silent: false, canSpeak: false)
        let stoppedAt = typist.progress
        XCTAssertGreaterThan(stoppedAt, 0)

        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(typist.progress, stoppedAt, "nothing is said while he may not speak")

        typist.update(line: typist.text, isComplete: true, silent: false, canSpeak: true)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertGreaterThan(typist.progress, stoppedAt, "he goes on from where he was")
        typist.stop()
    }

    func testALineSaidBeforeShowsWholeAtOnceAndFinishes() {
        let typist = GuideTypist()
        var finished = 0
        typist.onFinish = { finished += 1 }
        typist.configure(font: .systemFont(ofSize: 20), width: 300, maxLines: 3)

        typist.update(line: "back already?", isComplete: true, silent: true, canSpeak: true)

        XCTAssertEqual(typist.progress, 1)
        XCTAssertFalse(typist.isOpen)
        XCTAssertEqual(finished, 1)
    }
}

final class GuideLinePagerTests: XCTestCase {
    private let font = UIFont.systemFont(ofSize: 20, weight: .medium)

    func testAShortLineIsOnePage() {
        XCTAssertEqual(GuideLinePager.pages(of: "back already?", font: font, width: 300, maxLines: 3), [0 ..< 13])
    }

    func testALongLineBreaksAtWordsIntoPagesThatAddUpToTheWholeLine() {
        let text = "ok so. heat is two men who are exactly the same person and only one of them knows it. "
            + "the coffee scene is the whole movie, everything before it is them circling and everything after is the bill."

        let pages = GuideLinePager.pages(of: text, font: font, width: 280, maxLines: 3)

        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertEqual(pages.first?.lowerBound, 0)
        XCTAssertEqual(pages.last?.upperBound, text.count)
        for (page, next) in zip(pages, pages.dropFirst()) {
            XCTAssertEqual(page.upperBound, next.lowerBound)
        }
        // A page never starts in the middle of a word.
        let characters = Array(text)
        for page in pages.dropFirst() {
            XCTAssertTrue(characters[page.lowerBound - 1].isWhitespace)
        }
    }
}

final class GuideLineCountTests: XCTestCase {
    private let font = UIFont.systemFont(ofSize: 20, weight: .medium)

    func testLinesAreCountedTheWayThePagerCutsThem() {
        let text = "ok so. heat is two men who are exactly the same person and only one of them knows it. "
            + "the coffee scene is the whole movie, everything before it is them circling and everything after is the bill."

        let count = GuideLinePager.lineCount(of: text, font: font, width: 280)

        XCTAssertEqual(GuideLinePager.lineCount(of: "", font: font, width: 280), 0)
        XCTAssertEqual(GuideLinePager.lineCount(of: "back already?", font: font, width: 280), 1)
        XCTAssertGreaterThan(count, 3)
        XCTAssertEqual(GuideLinePager.pages(of: text, font: font, width: 280, maxLines: 3).count, (count + 2) / 3)
    }
}

final class GuideCopyTests: XCTestCase {
    func testEveryFailureIsInHisVoiceAndSaysWhatToDo() {
        let failures = [GuideCopy.offline, GuideCopy.broke, GuideCopy.cutOff, GuideCopy.notSaved, GuideCopy.aiOff]
        for text in failures {
            XCTAssertEqual(text, text.lowercased(), "he speaks in lowercase")
            // He is "i", never "he", and a failure is never the app's or the server's report.
            let words = Set(text.split { !$0.isLetter && $0 != "'" }.map(String.init))
            XCTAssertTrue(words.isDisjoint(with: ["he", "his", "him", "server", "error", "failed", "failure"]), "'\(text)'")
            XCTAssertTrue(text.contains("?") || text.hasSuffix("."), "'\(text)' ends like a sentence")
        }
    }

    func testWhatTheServerSaysAboutAnErrorIsNeverShown() {
        XCTAssertEqual(GuideCopy.message(for: APIError.httpStatus(400, #"{"detail": "Request was bad."}"#)), GuideCopy.broke)
    }

    func testAnErrorBecomesPlainWordsInHisVoice() {
        XCTAssertEqual(GuideCopy.message(for: APIError.network(URLError(.notConnectedToInternet))), GuideCopy.offline)
        XCTAssertEqual(GuideCopy.message(for: URLError(.timedOut)), GuideCopy.offline)
        XCTAssertEqual(GuideCopy.message(for: APIError.httpStatus(503, nil)), GuideCopy.broke)
        XCTAssertEqual(GuideCopy.message(for: APIError.httpStatus(403, #"{"detail": "Turn on AI in Settings first."}"#)), GuideCopy.aiOff)
        XCTAssertEqual(GuideCopy.message(for: APIError.decoding(URLError(.cannotParseResponse))), GuideCopy.broke)
    }
}

// MARK: - Title names in his line

final class GuideTitleNamesTests: XCTestCase {
    private func title(_ name: String, _ id: String = "1") -> GuideNamedTitle {
        GuideNamedTitle(
            name: name,
            ref: MediaRef(itemId: nil, source: "tmdb", mediaType: "movie", mediaId: id, seasonNumber: nil, episodeNumber: nil)
        )
    }

    /// The words of `line` each match covers, in order.
    private func found(_ line: String, _ titles: [GuideNamedTitle]) -> [String] {
        let characters = Array(line)
        return GuideTitleNames.matches(in: line, titles: titles).map { String(characters[$0.range]) }
    }

    func testANameIsFoundWhateverItsCaseOrAccents() {
        XCTAssertEqual(found("whiplash, today?", [title("Whiplash")]), ["whiplash"])
        XCTAssertEqual(found("i keep thinking about amelie", [title("Amélie")]), ["amelie"])
    }

    func testALeadingTheIsOptional() {
        let titles = [title("The Dark Knight")]
        XCTAssertEqual(found("the dark knight, again?", titles), ["the dark knight"])
        XCTAssertEqual(found("dark knight is the one", titles), ["dark knight"])
    }

    func testTheLongestNameWinsWhereTwoOverlap() {
        let titles = [title("The Dark Knight", "1"), title("The Dark Knight Rises", "2")]
        let matches = GuideTitleNames.matches(in: "the dark knight rises, today?", titles: titles)
        XCTAssertEqual(matches.map(\.title), [1])
        XCTAssertEqual(matches.first?.range, 0 ..< 21)
    }

    func testANameInsideAnotherWordIsNotAName() {
        XCTAssertEqual(found("i heard it was a heated one", [title("Heat")]), [])
        XCTAssertEqual(found("heat's the one", [title("Heat")]), ["heat"])
        XCTAssertEqual(found("(heat) again", [title("Heat")]), ["heat"])
    }

    func testEveryTimeAWordIsNamedItIsFoundAndTwoTitlesWithOneNameBelongToTheFirst() {
        let titles = [title("Dune", "1"), title("Dune", "2")]
        let matches = GuideTitleNames.matches(in: "dune, then dune again", titles: titles)
        XCTAssertEqual(matches.map(\.title), [0, 0])
        XCTAssertEqual(matches.map(\.range), [0 ..< 4, 11 ..< 15])
    }

    func testNothingIsFoundWithoutTitlesOrWords() {
        XCTAssertEqual(found("", [title("Heat")]), [])
        XCTAssertEqual(found("heat", []), [])
        XCTAssertEqual(found("a b", [title("A")]), [], "a one-letter name is a word, not a title")
    }
}

// MARK: - Where he stands

final class GuideSceneLayoutTests: XCTestCase {
    private let phone = CGSize(width: 402, height: 587)

    private func layout(heldTop: CGFloat?, size: CGSize? = nil, safeTop: CGFloat = 62, compact: Bool = false) -> GuideSceneLayout {
        GuideSceneLayout(size: size ?? phone, safeTop: safeTop, isCompact: compact, heldTop: heldTop)
    }

    private func arm(_ layout: GuideSceneLayout, heldTop: CGFloat) -> CGFloat {
        heldTop - (layout.head.y + layout.headHeight / 2)
    }

    func testHisArmsAreNeverStretchedWhereThereIsRoomForThem() {
        let area = layout(heldTop: nil).held
        for top in stride(from: area.minY, through: phone.height - GuideSceneLayout.boxGap - 70, by: 10) {
            let arm = arm(layout(heldTop: top), heldTop: top)
            XCTAssertGreaterThanOrEqual(arm, 80 - 0.5, "arm \(arm) for a thing that starts at \(top)")
            XCTAssertLessThanOrEqual(arm, 130, "arm \(arm) for a thing that starts at \(top)")
        }
    }

    func testATallThingLeavesHimHighAndSmallAndALowOneLetsHimComeDownAndGrow() {
        let tall = layout(heldTop: 270)
        let low = layout(heldTop: 430)
        XCTAssertLessThan(tall.headHeight, low.headHeight)
        XCTAssertLessThan(tall.head.y, low.head.y)
        XCTAssertLessThanOrEqual(low.headHeight, 104)
        XCTAssertGreaterThanOrEqual(low.head.y - low.headHeight / 2, 62, "more spine shows above him, never less than none")
    }

    func testWithOnlyWordsHeIsBiggerAndInTheMiddleOfTheRoomOverTheBox() {
        let words = layout(heldTop: nil)
        let held = layout(heldTop: 380)
        XCTAssertGreaterThan(words.headHeight, held.headHeight)
        XCTAssertEqual(words.headHeight, 120, accuracy: 4)
        XCTAssertEqual(words.head.y, (62 + phone.height) / 2, accuracy: 24)
        XCTAssertEqual(words.head.x, phone.width / 2)
    }

    func testWhatHeHoldsEndsAShortWayAboveTheBoxAndStartsBelowHisSmallestArrangement() {
        let room = layout(heldTop: nil).held
        XCTAssertEqual(room.maxY, phone.height - GuideSceneLayout.boxGap)
        XCTAssertGreaterThan(room.minY, 62 + 60 + 80)
        XCTAssertEqual(room.width, phone.width)
    }

    func testHeNeverCoversWhatHeHoldsOrLeavesTheStageOnAnyPhone() {
        let sizes = [CGSize(width: 375, height: 414), phone, CGSize(width: 440, height: 669), CGSize(width: 402, height: 379)]
        for size in sizes {
            for compact in [false, true] {
                let room = layout(heldTop: nil, size: size, safeTop: size.height < 420 ? 20 : 62, compact: compact).held
                for top in [room.minY, (room.minY + room.maxY) / 2, room.maxY - 60] {
                    let l = layout(heldTop: top, size: size, safeTop: size.height < 420 ? 20 : 62, compact: compact)
                    XCTAssertLessThan(l.head.y + l.headHeight / 2, top, "\(size) \(compact) \(top)")
                    XCTAssertGreaterThanOrEqual(l.head.y - l.headHeight / 2, size.height < 420 ? 20 : 62)
                    XCTAssertGreaterThanOrEqual(l.headHeight, 60)
                }
            }
        }
    }

    func testAFingerOnHisHeadOrTheSpineAboveItIsOnHimAndNowhereElseIs() {
        let him = layout(heldTop: 380)
        let top = CGPoint(x: him.head.x, y: 0)
        let head = him.head
        let bottom = head.y + him.headHeight / 2

        XCTAssertTrue(him.touchesHim(at: head))
        XCTAssertTrue(him.touchesHim(at: top), "the spine runs up to the top of the screen")
        XCTAssertTrue(him.touchesHim(at: CGPoint(x: head.x + 20, y: bottom - 4)))
        XCTAssertFalse(him.touchesHim(at: CGPoint(x: head.x, y: bottom + 12)), "his arms and what he holds are not him")
        XCTAssertFalse(him.touchesHim(at: CGPoint(x: head.x + 80, y: head.y)), "the empty stage beside him is not him")
        XCTAssertFalse(him.touchesHim(at: CGPoint(x: 20, y: head.y)))
        // He is never narrower than a finger, even small and high with something tall in his hands.
        let small = layout(heldTop: 270)
        XCTAssertTrue(small.touchesHim(at: CGPoint(x: small.head.x + 21, y: small.head.y)))
    }

    func testWithTheKeyboardUpHisArmsAreShorter() {
        let compact = layout(heldTop: 330, compact: true)
        XCTAssertLessThanOrEqual(arm(compact, heldTop: 330), 72)
        XCTAssertGreaterThanOrEqual(arm(compact, heldTop: 330), 55)
    }
}

// MARK: - The light behind what he holds

final class GuideGlowTests: XCTestCase {
    func testEveryTitleGetsTheSameBrightnessAndNeverMoreColourThanTheCap() {
        // A loud red, the Severance blue, a near black, a near white, a pale yellow and two greys.
        for hex in ["#e50914", "#0a2536", "#050505", "#fafafa", "#f5e50a", "808080", "#1c1c1c"] {
            let light = GuideGlow.tint(accentHex: hex).hsb
            XCTAssertEqual(light.brightness, GuideGlow.brightness, accuracy: 0.0001, hex)
            XCTAssertLessThanOrEqual(light.saturation, GuideGlow.saturationCap + 0.0001, hex)
        }
    }

    func testItKeepsTheTitlesColourAndNeverAddsToIt() {
        let teal = MeterTint.RGB(hex: "#0a2536")!.hsb
        let light = GuideGlow.tint(accentHex: "#0a2536").hsb
        XCTAssertEqual(light.hue, teal.hue, accuracy: 0.001)
        XCTAssertEqual(light.saturation, GuideGlow.saturationCap, accuracy: 0.001, "a loud colour is brought down to the cap")

        let dusty = MeterTint.RGB(hex: "#806060")!.hsb
        let soft = GuideGlow.tint(accentHex: "#806060").hsb
        XCTAssertEqual(soft.hue, dusty.hue, accuracy: 0.001)
        XCTAssertEqual(soft.saturation, dusty.saturation, accuracy: 0.001, "a quiet one stays quiet")
    }

    func testATitleWithNoColourOrOneThatCannotBeReadGetsPlainGreyOfTheSameStrength() {
        for hex in [nil, "", "not a colour", "#12345"] {
            let light = GuideGlow.tint(accentHex: hex).hsb
            XCTAssertEqual(light.saturation, 0, accuracy: 0.0001, "\(hex ?? "nil")")
            XCTAssertEqual(light.brightness, GuideGlow.brightness, accuracy: 0.0001)
        }
    }
}

// MARK: - The stage's rules

@MainActor
final class GuideStageModelTests: XCTestCase {
    private func makeModel(_ repository: FakeGuide, onUnauthorized: @escaping () -> Void = {}) -> GuideStageModel {
        GuideStageModel(repository: repository, onUnauthorized: onUnauthorized, guide: Guide(mark: { _ in Path() }))
    }

    /// Lets the tasks the model started run until `done` holds.
    private func settle(_ done: () -> Bool) async {
        for _ in 0 ..< 500 where !done() {
            await Task.yield()
        }
    }

    /// The answer to exchange `id` is complete, not only begun: pieces of it arrive one at a time.
    private func isAnswered(_ model: GuideStageModel, _ id: Int) -> Bool {
        model.current?.turnID == id && model.current?.phase == .settled
    }

    private func waitingTurn(_ id: Int = 41) -> GuideTurn {
        GuideTurn(
            id: id, said: "log whiplash", line: "today, right?",
            replies: [GuideReply(text: "yesterday"), GuideReply(text: "never mind", drop: true)], state: .waiting
        )
    }

    /// The events of one answer that ends with `turn`.
    private func answer(_ turn: GuideTurn) -> FakeGuide.Answer {
        .events([.turn(id: turn.id), .line(turn.line), .done(turn)])
    }

    /// A model with the opening page, after which `log whiplash` is said and answered with a waiting change.
    private func modelWithAWaitingChange(_ repository: FakeGuide) async -> GuideStageModel {
        repository.answers = [answer(waitingTurn())]
        let model = makeModel(repository)
        await model.start()
        model.draft = "log whiplash"
        model.send()
        await settle { model.current?.state == .waiting }
        return model
    }

    func testTheTabOpensOnTheOpeningPageWithTheEarlierExchangesBehindIt() async {
        let repository = FakeGuide()
        repository.thread = GuideThread(
            turns: [GuideTurn(id: 5, said: "hi", line: "hello")], hasMore: true,
            opening: GuideTurn(id: 0, line: "back already?", replies: [GuideReply(text: "one more severance")])
        )
        let model = makeModel(repository)

        await model.start()

        XCTAssertEqual(model.pages.map(\.line), ["hello", "back already?"])
        XCTAssertEqual(model.current?.line, "back already?")
        XCTAssertEqual(model.current?.isOpening, true)
        XCTAssertTrue(model.isNewest)
        XCTAssertTrue(model.replies.isEmpty, "nothing of the dialogue shows before he has said his line")
        model.spoke(model.currentKey ?? -1)
        XCTAssertEqual(model.replies.map(\.text), ["one more severance"])
    }

    func testEarlierExchangesAreAskedForBeforeThePersonReachesTheOldestOne() async {
        func turns(_ ids: ClosedRange<Int>) -> [GuideTurn] {
            ids.map { GuideTurn(id: $0, said: "q\($0)", line: "a\($0)") }
        }
        let repository = FakeGuide()
        repository.thread = GuideThread(turns: turns(81 ... 100), hasMore: true, opening: GuideTurn(id: 0, line: "back already?"))
        repository.older = [GuideThread(turns: turns(61 ... 80), hasMore: false, opening: nil)]
        let model = makeModel(repository)
        await model.start()
        XCTAssertEqual(model.pages.count, 21, "twenty exchanges and the opening")

        // Far from the oldest one, nothing is asked for.
        for _ in 0 ..< 10 { model.goBack() }
        XCTAssertEqual(repository.threadRequests, [nil])

        // Close to it, the twenty before it are asked for, by the id of the oldest one here.
        let onScreen = model.currentKey
        for _ in 0 ..< 6 { model.goBack() }
        await settle { model.pages.count == 41 }

        XCTAssertEqual(repository.threadRequests, [nil, 81])
        XCTAssertEqual(model.pages.first?.turnID, 61)
        XCTAssertNotEqual(model.currentKey, onScreen)
        XCTAssertEqual(model.current?.turnID, 85, "the page on screen is where they were, not the top of the new ones")
        XCTAssertFalse(model.hasEarlier)
        // Nothing more is asked for once the server has no more.
        for _ in 0 ..< 30 { model.goBack() }
        XCTAssertEqual(model.current?.turnID, 61)
        XCTAssertEqual(repository.threadRequests, [nil, 81])
    }

    func testWhatTheyTypeOpensAPageThatAnswersWithTheServersTurn() async {
        let repository = FakeGuide()
        repository.answers = [.events([.turn(id: 9), .line("two "), .line("men"), .done(GuideTurn(id: 9, said: "heat", line: "two men."))])]
        let model = makeModel(repository)
        await model.start()

        model.draft = "heat"
        model.send()

        XCTAssertEqual(model.current?.said, "heat")
        XCTAssertEqual(model.current?.phase, .thinking)
        XCTAssertEqual(model.draft, "")
        await settle { model.current?.phase == .settled }
        // The turn as saved wins over the pieces.
        XCTAssertEqual(model.current?.line, "two men.")
        XCTAssertEqual(model.current?.turnID, 9)
        XCTAssertEqual(repository.requests, [GuideRequest(message: "heat")])
    }

    func testNothingIsSavedUntilTheCheckAndTheCheckSavesOnce() async {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        XCTAssertTrue(repository.checks.isEmpty)
        XCTAssertTrue(model.showsCheck)
        repository.checkAnswer = GuideTurn(id: 41, said: "log whiplash", line: "that last drum solo", state: .saved)

        model.confirm()
        model.confirm()
        await settle { model.current?.state == .saved }

        XCTAssertEqual(repository.checks.map { $0.id }, [41])
        XCTAssertEqual(repository.checks.map { $0.yes }, [true])
        XCTAssertEqual(model.current?.line, "that last drum solo")
        XCTAssertFalse(model.showsCheck)
    }

    func testACheckThatFailsKeepsTheChangeWaitingAndHeSaysSo() async {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        repository.checkAnswer = nil

        model.confirm()
        await settle { model.current?.line == GuideCopy.notSaved }

        XCTAssertEqual(model.current?.line, GuideCopy.notSaved)
        XCTAssertEqual(model.current?.state, .waiting, "nothing was saved")
        XCTAssertTrue(model.showsCheck, "the check is still there")
        XCTAssertFalse(model.isChecking)
        XCTAssertFalse(model.current?.spoken ?? true, "he says it out loud")

        // And it can be tried again.
        repository.checkAnswer = GuideTurn(id: 41, said: "log whiplash", line: "that last drum solo", state: .saved)
        model.confirm()
        await settle { model.current?.state == .saved }
        XCTAssertEqual(repository.checks.map { $0.yes }, [true, true])
    }

    func testWaitingLooksForTheCheckWhereTheCheckIs() {
        let model = makeModel(FakeGuide())
        XCTAssertNil(model.guide.sendPoint)

        model.sendCenter = CGPoint(x: 360, y: 740)

        XCTAssertEqual(model.guide.sendPoint, CGPoint(x: 360, y: 740))
    }

    func testNeverMindDropsTheChangeWithoutSavingIt() async {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        repository.checkAnswer = GuideTurn(id: 41, line: "no worries", state: .dropped)

        model.tap(GuideReply(text: "never mind", drop: true))
        await settle { model.current?.state == .dropped }

        XCTAssertEqual(repository.checks.map { $0.yes }, [false])
        XCTAssertFalse(model.showsCheck)
    }

    func testATypedCorrectionReplacesTheWaitingChangeAndSavesNothing() async {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        repository.answers = [answer(GuideTurn(id: 42, said: "yesterday", line: "yesterday, right?", state: .waiting))]

        model.draft = "yesterday"
        XCTAssertFalse(model.showsCheck, "typing turns the check back into send")
        model.send()

        let first = model.pages.first { $0.turnID == 41 }
        XCTAssertEqual(first?.state, .dropped)
        XCTAssertEqual(first?.replies.count, 0)
        await settle { isAnswered(model, 42) }
        XCTAssertEqual(model.current?.state, .waiting)
        XCTAssertTrue(repository.checks.isEmpty)
        XCTAssertEqual(repository.requests.last, GuideRequest(message: "yesterday"))
    }

    func testTheCheckAndTheRepliesBelongToTheNewestPageOnly() async {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        XCTAssertTrue(model.showsCheck)

        model.goBack()

        XCTAssertFalse(model.isNewest)
        XCTAssertFalse(model.showsCheck)
        XCTAssertTrue(model.replies.isEmpty)
        model.goToNewest()
        XCTAssertTrue(model.showsCheck)
        XCTAssertEqual(model.replies.map(\.text), ["yesterday", "never mind"])
    }

    func testHisRepliesWaitUntilHeIsDoneSpeaking() async {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        XCTAssertTrue(model.replies.isEmpty, "his line has not been said yet")

        model.spoke(model.currentKey ?? -1)
        XCTAssertEqual(model.replies.count, 2)

        // A line that is waiting behind a tap is not done either.
        model.isSpeaking = true
        XCTAssertTrue(model.replies.isEmpty)
        model.isSpeaking = false

        XCTAssertEqual(model.replies.count, 2)
    }

    func testAPageWithNoLineHasItsRepliesAtOnce() async {
        let repository = FakeGuide()
        repository.thread = GuideThread(turns: [], hasMore: false, opening: GuideTurn(id: 0, line: "", replies: [GuideReply(text: "a show")]))
        let model = makeModel(repository)
        await model.start()

        XCTAssertEqual(model.replies.map(\.text), ["a show"], "there is nothing to wait for")
    }

    func testAFailedSendGivesTheWordsBackAndOffersToTryAgain() async {
        let repository = FakeGuide()
        repository.answers = [.failure(URLError(.notConnectedToInternet))]
        let model = makeModel(repository)
        await model.start()

        model.draft = "log dune"
        model.send()
        await settle { model.current?.isFailed == true }

        XCTAssertEqual(model.current?.phase, .failed(GuideCopy.offline))
        XCTAssertEqual(model.current?.line, GuideCopy.offline)
        XCTAssertEqual(model.draft, "log dune")
        XCTAssertTrue(model.replies.isEmpty, "he says what went wrong first")
        model.spoke(model.currentKey ?? -1)
        XCTAssertEqual(model.replies.map(\.text), [GuideCopy.retry])

        repository.answers = [answer(GuideTurn(id: 9, said: "log dune", line: "which one?"))]
        model.tap(GuideReply(text: GuideCopy.retry))
        await settle { isAnswered(model, 9) }

        XCTAssertEqual(repository.requests, [GuideRequest(message: "log dune"), GuideRequest(message: "log dune")])
        XCTAssertEqual(model.draft, "", "sending the words again empties the field")
        XCTAssertEqual(model.pages.filter(\.isFailed).count, 0)
    }

    func testTappingAReplyWhileTheyAreTypingKeepsWhatTheyTyped() async {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        repository.answers = [answer(GuideTurn(id: 42, said: "yesterday", line: "yesterday, right?", state: .waiting))]
        model.draft = "actually, the thi"

        model.tap(GuideReply(text: "yesterday"))
        await settle { isAnswered(model, 42) }

        XCTAssertEqual(model.draft, "actually, the thi", "the reply is not what they were typing")
        XCTAssertEqual(repository.requests.last, GuideRequest(message: "yesterday"))
        XCTAssertEqual(model.sends, 2, "the keyboard goes down for it like for a send")
    }

    func testLeavingTheTabMidAnswerAndComingBackFindsTheAnswerComplete() async {
        let repository = FakeGuide()
        repository.answers = [.open]
        let model = makeModel(repository)
        await model.start()
        model.draft = "heat"
        model.send()
        await settle { repository.open.count == 1 }

        model.leave()
        let pages = model.pages.count
        repository.open[0].yield(.turn(id: 9))
        repository.open[0].yield(.line("two men."))
        repository.open[0].yield(.done(GuideTurn(id: 9, said: "heat", line: "two men.")))
        repository.open[0].finish()
        await model.returned()
        await settle { model.current?.phase == .settled }

        XCTAssertEqual(model.current?.line, "two men.")
        XCTAssertEqual(model.current?.turnID, 9)
        XCTAssertEqual(model.pages.count, pages, "the same page, not a new opening: a short time away changes nothing")
    }

    func testNoConnectionAtTheStartLeavesHimPuzzledWithAWayToTryAgain() async {
        let repository = FakeGuide()
        repository.threadFailure = URLError(.notConnectedToInternet)
        let model = makeModel(repository)

        await model.start()

        XCTAssertEqual(model.current?.phase, .failed(GuideCopy.offline))
        XCTAssertEqual(model.mood, .puzzled)
        model.spoke(model.currentKey ?? -1)
        XCTAssertEqual(model.replies.map(\.text), [GuideCopy.retry])

        model.tap(GuideReply(text: GuideCopy.retry))
        await settle { model.current?.isOpening == true && model.current?.isFailed == false }

        XCTAssertEqual(model.current?.line, "back already?")
        XCTAssertEqual(model.pages.count, 1)
    }

    func testAnAnswerThatStopsShortSaysSo() async {
        let repository = FakeGuide()
        repository.answers = [.events([.turn(id: 9), .line("two ")])]
        let model = makeModel(repository)
        await model.start()

        model.draft = "heat"
        model.send()
        await settle { model.current?.isFailed == true }

        XCTAssertEqual(model.current?.phase, .failed(GuideCopy.cutOff))
        XCTAssertEqual(model.draft, "heat")
    }

    func testAnErrorEventShowsHisPlainWordsAndGivesTheWordsBack() async {
        let repository = FakeGuide()
        repository.answers = [.events([.turn(id: 9), .error])]
        let model = makeModel(repository)
        await model.start()

        model.draft = "error"
        model.send()
        await settle { model.current?.isFailed == true }

        XCTAssertEqual(model.current?.line, GuideCopy.cutOff, "his own words, not the server's")
        XCTAssertEqual(model.draft, "error")
    }

    func testAnUnauthorizedAnswerHandsOverToTheAppsSignOut() async {
        let repository = FakeGuide()
        repository.answers = [.failure(APIError.unauthorized)]
        var signedOut = 0
        let model = makeModel(repository, onUnauthorized: { signedOut += 1 })
        await model.start()

        model.draft = "heat"
        model.send()
        await settle { signedOut > 0 }

        XCTAssertEqual(signedOut, 1)
    }

    func testASteeringReplyReplacesTheRunningTurnAndTheOldStreamIsIgnored() async {
        let repository = FakeGuide()
        repository.answers = [.open, answer(GuideTurn(id: 12, said: "a show", line: "severance, then"))]
        let model = makeModel(repository)
        await model.start()
        model.draft = "what should i watch tonight"
        model.send()
        await settle { repository.open.count == 1 }
        repository.open[0].yield(.turn(id: 11))
        repository.open[0].yield(.replies([GuideReply(text: "a show"), GuideReply(text: "something short")], steer: true))
        await settle { model.replies.count == 2 }
        XCTAssertEqual(model.replies.map(\.text), ["a show", "something short"])

        model.tap(GuideReply(text: "a show"))
        // What the dropped stream still delivers changes nothing.
        repository.open[0].yield(.line("stale words"))
        repository.open[0].yield(.done(GuideTurn(id: 11, said: "x", line: "stale answer")))
        await settle { isAnswered(model, 12) }

        XCTAssertEqual(repository.requests.map(\.message), ["what should i watch tonight", "a show"])
        XCTAssertEqual(model.current?.line, "severance, then")
        XCTAssertFalse(model.pages.contains { $0.line.contains("stale") })
        XCTAssertEqual(model.pages.map(\.said), ["", "a show"], "the running turn had nothing to keep")
    }

    func testHeListensWhileTheirWordsFlyToHimAndThenThinks() async {
        let repository = FakeGuide()
        repository.answers = [.open]
        let model = makeModel(repository)
        await model.start()
        model.headCenter = CGPoint(x: 201, y: 150)
        model.fieldFrame = CGRect(x: 16, y: 740, width: 320, height: 44)

        model.draft = "heat"
        model.send()

        XCTAssertEqual(model.flight?.text, "heat")
        XCTAssertEqual(model.mood, .listening)
        model.wordsArrived()
        XCTAssertNil(model.flight)
        XCTAssertEqual(model.mood, .thinking)
    }

    func testLeavingTheTabMidFlightDoesNotLeaveTheWordsInTheAir() async {
        let repository = FakeGuide()
        repository.answers = [.open]
        let model = makeModel(repository)
        await model.start()
        model.headCenter = CGPoint(x: 201, y: 150)
        model.fieldFrame = CGRect(x: 16, y: 740, width: 320, height: 44)
        model.draft = "heat"
        model.send()

        model.leave()

        XCTAssertNil(model.flight)
        XCTAssertEqual(model.mood, .thinking)
    }

    func testAPickedPosterSendsThePickNotWords() async {
        let repository = FakeGuide()
        let choice = try! JSONDecoder.api.decode(GuideChoice.self, from: Data(#"""
        {"pick": 1, "media": {"ref": {"source": "tmdb", "media_type": "movie", "media_id": "1"}, "title": "Dune",
         "poster_url": "https://example.com/1.jpg"}, "label": "2021 · Movie"}
        """#.utf8))
        repository.answers = [
            answer(GuideTurn(id: 20, said: "log dune", line: "which one?")),
            answer(GuideTurn(id: 21, said: "Dune", line: "today, right?", state: .waiting)),
        ]
        let model = makeModel(repository)
        await model.start()
        model.draft = "log dune"
        model.send()
        await settle { isAnswered(model, 20) }

        model.pick(choice)
        await settle { isAnswered(model, 21) }

        XCTAssertEqual(repository.requests.last, GuideRequest(turn: 20, pick: 1))
        XCTAssertEqual(model.current?.said, "Dune")
        XCTAssertTrue(repository.checks.isEmpty, "a pick is not a save")
    }

    func testTheChosenTypeGoesWithEveryMessageAndEveryReply() async {
        let repository = FakeGuide()
        repository.answers = [answer(GuideTurn(id: 20, said: "log dune", line: "which one?")), answer(GuideTurn(id: 21, said: "two", line: "ok"))]
        let model = makeModel(repository)
        await model.start()
        model.mediaType = "game"

        model.draft = "log dune"
        model.send()
        await settle { isAnswered(model, 20) }
        model.tap(GuideReply(text: "two"))
        await settle { isAnswered(model, 21) }

        XCTAssertEqual(repository.requests.map(\.mediaType), ["game", "game"])
    }

    func testAfterALongTimeAwayHeOpensAgainAndAfterAShortOneHeDoesNot() async {
        let repository = FakeGuide()
        let model = makeModel(repository)
        var clock = Date(timeIntervalSince1970: 1_000_000)
        model.now = { clock }
        await model.start()
        let opening = model.current?.key

        model.leave()
        clock.addTimeInterval(5 * 60)
        await model.returned()
        XCTAssertEqual(model.current?.key, opening)

        model.leave()
        clock.addTimeInterval(31 * 60)
        await model.returned()
        XCTAssertNotEqual(model.current?.key, opening)
        XCTAssertEqual(model.current?.isOpening, true)
        XCTAssertEqual(model.pages.filter(\.isOpening).count, 1, "an opening nobody answered is replaced")
    }

    /// A turn that asks "which one?", with a poster for each of the picks.
    private func choiceTurn(_ id: Int = 20, picks: [Int] = [0, 1, 2, 3]) -> GuideTurn {
        let choices = picks.map {
            #"{"pick": \#($0), "media": {"ref": {"source": "tmdb", "media_type": "movie", "media_id": "\#($0 + 1)"}, "title": "Dune \#($0)"}, "label": "label \#($0)"}"#
        }.joined(separator: ",")
        let json = #"{"id": \#(id), "said": "log dune", "line": "which one?", "view": {"kind": "choice", "choices": [\#(choices)]}}"#
        return try! JSONDecoder.api.decode(GuideTurn.self, from: Data(json.utf8))
    }

    /// A model that has asked "log dune" and been shown four posters, the way the stage has drawn them.
    private func modelOfferingAChoice(_ repository: FakeGuide) async -> GuideStageModel {
        repository.answers = [answer(choiceTurn()), .open]
        let model = makeModel(repository)
        await model.start()
        model.draft = "log dune"
        model.send()
        await settle { isAnswered(model, 20) }
        let places = (0 ..< 4).map { Guide.Hold(id: "a\($0)", rest: CGRect(x: 20 + 80 * $0, y: 400, width: 60, height: 90)) }
        model.held(places, for: model.currentKey!)
        return model
    }

    func testAPickedPosterStaysInHisHandWhileHeThinksAndLetsGoWhenTheCardComes() async {
        let repository = FakeGuide()
        let model = await modelOfferingAChoice(repository)
        let offered = model.currentKey!
        let top = model.heldTop

        model.tap(GuideReply(text: "the 2021 one", pick: 2))

        XCTAssertEqual(model.kept, GuideKeptChoice(key: offered, pick: 2))
        XCTAssertEqual(model.picked(on: model.keptPage!), 2)
        XCTAssertNotEqual(model.currentKey, offered, "the page that waits for the answer is a new one")
        XCTAssertNil(model.leaving, "nothing lets go yet")
        XCTAssertFalse(model.guide.pose("a2").isLeaving, "his hands are not emptied")
        XCTAssertEqual(model.heldTop, top, "he stays where he reaches")
        XCTAssertEqual(model.glowMedia?.ref.mediaId, "3", "the light stays on the one in his hand")
        XCTAssertEqual(model.mood, .thinking)

        await settle { !repository.open.isEmpty }
        repository.open[0].yield(.turn(id: 21))
        await settle { model.current?.turnID == 21 }
        XCTAssertNotNil(model.kept, "an answer that has said nothing yet does not let go")

        repository.open[0].yield(.view(choiceTurn(21, picks: [9]).view))
        await settle { model.kept == nil }
        XCTAssertEqual(model.leaving?.key, offered, "the poster goes the way a page's things do")
        XCTAssertEqual(model.picked(on: model.leaving!), 2, "and the others do not come back as it goes")
    }

    func testAPickedPosterIsLetGoOfWhenTheAnswerIsWordsOrBreaksOrTheyMoveOn() async {
        func keptPoster(_ repository: FakeGuide) async -> GuideStageModel {
            let model = await modelOfferingAChoice(repository)
            model.tap(GuideReply(text: "the 1984 one", pick: 1))
            XCTAssertEqual(model.kept?.pick, 1)
            return model
        }

        let said = FakeGuide()
        let spoken = await keptPoster(said)
        await settle { !said.open.isEmpty }
        said.open[0].yield(.line("hmm "))
        await settle { spoken.kept == nil }
        XCTAssertNil(spoken.kept, "his first words let go")

        let broken = FakeGuide()
        let failed = await keptPoster(broken)
        await settle { !broken.open.isEmpty }
        broken.open[0].finish(throwing: URLError(.notConnectedToInternet))
        await settle { failed.current?.isFailed == true }
        XCTAssertNil(failed.kept)

        let paged = await keptPoster(FakeGuide())
        paged.goBack()
        XCTAssertNil(paged.kept)
    }

    func testNothingIsKeptForWordsTheyTypeOrAPickNobodyOffered() async {
        let repository = FakeGuide()
        let model = await modelOfferingAChoice(repository)
        repository.answers = [.open]

        model.draft = "the 2021 one"
        model.send()

        XCTAssertNil(model.kept, "what they typed is answered by the card, which takes the place of them all")
        XCTAssertEqual(model.leaving?.turnID, 20)
        XCTAssertNil(model.leavingPick)

        let other = FakeGuide()
        let again = await modelOfferingAChoice(other)
        again.tap(GuideReply(text: "the fifth", pick: 7))
        XCTAssertNil(again.kept)
    }

    func testTheCheckStaysUntilTheyTypeSomethingAndComesBackWhenTheyClearIt() async {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        XCTAssertTrue(model.showsCheck)

        model.draft = "   "
        XCTAssertTrue(model.showsCheck, "spaces are not something typed")
        XCTAssertFalse(model.canSend)

        model.draft = "ye"
        XCTAssertFalse(model.showsCheck, "the button is the arrow again")
        XCTAssertTrue(model.canSend)

        model.draft = ""
        XCTAssertTrue(model.showsCheck)
        XCTAssertEqual(model.mood, .waiting)
    }

    func testComingBackAfterALongTimeShowsNothingOfTheOldPageUntilTheNewOpeningIsIn() async {
        let repository = FakeGuide()
        repository.thread = GuideThread(turns: [], hasMore: false, opening: choiceTurn(0))
        let model = makeModel(repository)
        var clock = Date(timeIntervalSince1970: 1_000_000)
        model.now = { clock }
        await model.start()
        repository.threadDelay = .milliseconds(150)
        let old = model.current?.key
        model.held([Guide.Hold(id: "a", rest: CGRect(x: 20, y: 400, width: 60, height: 90))], for: old!)
        let top = model.heldTop

        model.leave()
        clock.addTimeInterval(31 * 60)
        let coming = Task { await model.returned() }
        await settle { model.isRefreshing }

        XCTAssertNil(model.current, "no flash of the page they left")
        XCTAssertNil(model.leaving, "and nothing of it is let go of in front of them")
        XCTAssertEqual(model.heldTop, top, "he does not swing to the middle and back")
        XCTAssertTrue(model.replies.isEmpty)
        XCTAssertFalse(model.showsCheck)

        await coming.value
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNotEqual(model.current?.key, old)
        XCTAssertEqual(model.current?.isOpening, true)
        XCTAssertNil(model.leaving)
    }

    func testAnOpeningThatIsLateLeavesThePageTheyLeftWhereItWas() async {
        let repository = FakeGuide()
        let model = makeModel(repository)
        model.refreshPatience = 0.05
        var clock = Date(timeIntervalSince1970: 1_000_000)
        model.now = { clock }
        await model.start()
        let old = model.current?.key
        repository.threadDelay = .seconds(30)

        model.leave()
        clock.addTimeInterval(31 * 60)
        await model.returned()

        XCTAssertFalse(model.isRefreshing)
        XCTAssertEqual(model.current?.key, old, "an empty stage is no answer to a slow connection")
    }

    func testASavedChangeTellsTheRestOfTheAppWhichTitleChanged() async throws {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        let saved = try JSONDecoder.api.decode(GuideTurn.self, from: Data(#"""
        {"id": 41, "line": "nice", "state": "saved", "view": {"kind": "title", "title": {"media":
          {"ref": {"source": "tmdb", "media_type": "movie", "media_id": "244786"}, "title": "Whiplash"}, "liked": false}}}
        """#.utf8))
        repository.checkAnswer = saved
        let heard = ChangeBox()
        let token = NotificationCenter.default.addObserver(forName: .mediaStateDidChange, object: nil, queue: nil) { note in
            heard.add(note.userInfo?["ref"] as? MediaRef)
        }
        defer { NotificationCenter.default.removeObserver(token) }

        model.confirm()
        await settle { model.current?.state == .saved }

        XCTAssertEqual(heard.refs.map(\.mediaId), ["244786"])
    }
}

// MARK: - What he holds, and where

@MainActor
final class GuideStageHoldingTests: XCTestCase {
    private func makeModel(_ repository: FakeGuide) -> GuideStageModel {
        GuideStageModel(repository: repository, onUnauthorized: {}, guide: Guide(mark: { _ in Path() }))
    }

    /// A turn that holds the titles named, one poster each.
    private func turn(holding titles: [String], id: Int = 0, line: String = "here") -> GuideTurn {
        let held = titles.enumerated().map { index, name in
            #"{"media": {"ref": {"source": "tmdb", "media_type": "movie", "media_id": "\#(index + 1)"}, "title": "\#(name)"}, "liked": false}"#
        }.joined(separator: ",")
        let json = #"{"id": \#(id), "line": "\#(line)", "view": {"kind": "titles", "titles": [\#(held)], "total": \#(titles.count), "dense": false}}"#
        return try! JSONDecoder.api.decode(GuideTurn.self, from: Data(json.utf8))
    }

    private func place(_ top: CGFloat, id: String = "a") -> Guide.Hold {
        Guide.Hold(id: id, rest: CGRect(x: 20, y: top, width: 60, height: 90))
    }

    private func modelHolding(_ titles: [String]) async -> GuideStageModel {
        let repository = FakeGuide()
        repository.thread = GuideThread(turns: [], hasMore: false, opening: turn(holding: titles))
        let model = makeModel(repository)
        await model.start()
        return model
    }

    func testHeReachesForTheHighestThingHeHoldsAndIgnoresAFewPointsOfDifference() async {
        let model = await modelHolding(["Whiplash", "Heat"])
        let key = model.currentKey!
        XCTAssertNil(model.heldTop, "nothing is drawn yet")

        model.held([place(440, id: "a"), place(420, id: "b")], for: key)
        XCTAssertEqual(model.heldTop, 420)

        model.held([place(424, id: "a")], for: key)
        XCTAssertEqual(model.heldTop, 420, "four points is no move")

        model.held([place(380, id: "a")], for: key)
        XCTAssertEqual(model.heldTop, 380)
    }

    func testAnotherPagesThingsDoNotMoveHim() async {
        let model = await modelHolding(["Whiplash"])
        model.held([place(400)], for: model.currentKey! + 99)
        XCTAssertNil(model.heldTop)
    }

    func testAPageThatHoldsNothingLeavesHimWithOnlyWords() async {
        let repository = FakeGuide()
        repository.thread = GuideThread(turns: [], hasMore: false, opening: turn(holding: ["Whiplash"]))
        repository.answers = [.events([.turn(id: 5), .line("hey"), .done(GuideTurn(id: 5, said: "hi", line: "hey"))])]
        let model = makeModel(repository)
        await model.start()
        model.held([place(400)], for: model.currentKey!)
        XCTAssertEqual(model.heldTop, 400)

        model.draft = "hi"
        model.send()

        XCTAssertNil(model.heldTop)
    }

    func testAPageThatHoldsSomethingKeepsHisReachUntilItsThingsAreDrawn() async {
        let repository = FakeGuide()
        repository.thread = GuideThread(
            turns: [turn(holding: ["Heat"], id: 5)], hasMore: false, opening: turn(holding: ["Whiplash"])
        )
        let model = makeModel(repository)
        await model.start()
        model.held([place(400)], for: model.currentKey!)

        model.goBack()

        XCTAssertEqual(model.heldTop, 400, "he doesn't swing back to the middle and out again")
    }

    func testTheNamesOfWhatHeHoldsAreWhatHisLineMayNameAndWhatTheCheckSaves() async {
        let model = await modelHolding(["Whiplash", "Heat"])
        XCTAssertEqual(model.heldTitles.map(\.name), ["Whiplash", "Heat"])
        XCTAssertEqual(model.saveLabel, "Save Whiplash and Heat")

        let many = await modelHolding(["A1", "B2", "C3", "D4"])
        XCTAssertEqual(many.saveLabel, "Save A1, B2 and 2 more")

        let one = await modelHolding(["Whiplash"])
        XCTAssertEqual(one.saveLabel, "Save Whiplash")
    }

    func testWhatHeLetsGoOfIsDrawnForTheTimeItTakesToGoThenGone() async {
        let repository = FakeGuide()
        repository.thread = GuideThread(turns: [], hasMore: false, opening: turn(holding: ["Whiplash"]))
        repository.answers = [.open]
        let model = makeModel(repository)
        await model.start()
        let held = model.currentKey

        model.draft = "hi"
        model.send()

        XCTAssertEqual(model.leaving?.key, held)
        XCTAssertNotEqual(model.currentKey, held)
        try? await Task.sleep(for: .seconds(GuideStageModel.leaveDuration + 0.25))
        XCTAssertNil(model.leaving)
    }
}

@MainActor
final class GuideClimbTests: XCTestCase {
    func testTheSpineEasesToWhereItIsHeadedWithoutPassingItOrJumping() {
        let climb = GuideClimb()
        var seen: [CGFloat] = []
        climb.onChange = { seen.append($0) }

        climb.move(to: 96, omega: 12)
        for _ in 0 ..< 240 { climb.step(1.0 / 60) }

        XCTAssertEqual(climb.value, 96, accuracy: 0.001)
        XCTAssertTrue(climb.isSettled)
        XCTAssertLessThanOrEqual(seen.max() ?? 0, 96.001, "critically damped: it never passes")
        let biggestStep = zip(seen, seen.dropFirst()).map { $1 - $0 }.max() ?? 0
        XCTAssertLessThan(biggestStep, 9, "no jump: the bones slide a few points a frame, not the whole way at once")
        XCTAssertGreaterThan(seen.first ?? 0, 0)
        XCTAssertLessThan(seen.first ?? 0, 5, "the first frame has hardly moved")
    }

    func testAMoreBriskSpineFollowsAFingerClosely() {
        let slow = GuideClimb()
        let brisk = GuideClimb()
        slow.move(to: 50, omega: 12)
        brisk.move(to: 50, omega: 30)

        for _ in 0 ..< 6 {
            slow.step(1.0 / 60)
            brisk.step(1.0 / 60)
        }

        XCTAssertGreaterThan(brisk.value, slow.value)
    }

    func testSnappingGoesAtOnceAndStopsAnyEasing() {
        let climb = GuideClimb()
        climb.move(to: 96, omega: 12)
        climb.step(1.0 / 60)

        climb.snap(to: 10)

        XCTAssertEqual(climb.value, 10)
        XCTAssertEqual(climb.target, 10)
        XCTAssertTrue(climb.isSettled)
    }

    func testTheModelEasesTheSpineAndSnapsItWithReduceMotion() async {
        let repository = FakeGuide()
        repository.thread = GuideThread(
            turns: (1 ... 3).map { GuideTurn(id: $0, said: "q\($0)", line: "a\($0)") }, hasMore: false,
            opening: GuideTurn(id: 0, line: "back already?")
        )
        let model = GuideStageModel(repository: repository, onUnauthorized: {}, guide: Guide(mark: { _ in Path() }))
        await model.start()

        model.goBack()
        XCTAssertEqual(model.climbTarget, GuideStageModel.climbStep)
        XCTAssertLessThan(model.guide.climb, GuideStageModel.climbStep / 2, "it eases there")

        model.guide.reduceMotion = true
        model.goBack()
        XCTAssertEqual(model.guide.climb, 2 * GuideStageModel.climbStep, "with less motion it is there at once")
    }
}

final class GuidePullTests: XCTestCase {
    func testTowardAPageThatIsThereItFollowsAboutHalfTheFingerNeverFurtherThanTheLimit() {
        XCTAssertEqual(GuidePull.offset(forFinger: 100, hasPage: true), 55, accuracy: 0.01)
        XCTAssertEqual(GuidePull.offset(forFinger: -100, hasPage: true), -55, accuracy: 0.01)
        XCTAssertEqual(GuidePull.offset(forFinger: 0, hasPage: true), 0)
        XCTAssertEqual(GuidePull.offset(forFinger: 2000, hasPage: true), GuidePull.limit)
        XCTAssertEqual(GuidePull.offset(forFinger: -2000, hasPage: true), -GuidePull.limit)
    }

    func testWhereThereIsNoPageItStartsTheSameThenIsHeldBackUntilItCanGiveNoMore() {
        XCTAssertEqual(GuidePull.offset(forFinger: 2, hasPage: false), 2 * GuidePull.follow, accuracy: 0.05)
        var last: CGFloat = 0
        for finger in stride(from: CGFloat(10), through: 600, by: 10) {
            let offset = GuidePull.offset(forFinger: finger, hasPage: false)
            XCTAssertGreaterThan(offset, last - 0.0001, "it never goes back while the finger goes on")
            XCTAssertLessThan(offset, GuidePull.rubberLimit)
            XCTAssertLessThan(offset, finger * GuidePull.follow, "held back from the first point")
            last = offset
        }
        XCTAssertEqual(GuidePull.offset(forFinger: -100, hasPage: false), -GuidePull.offset(forFinger: 100, hasPage: false))
    }

    func testLettingGoPastTheDistanceOrThrowingTurnsAndNothingElseDoes() {
        XCTAssertTrue(GuidePull.turns(finger: 57, predicted: 57, hasPage: true))
        XCTAssertTrue(GuidePull.turns(finger: -57, predicted: -57, hasPage: true))
        XCTAssertFalse(GuidePull.turns(finger: 55, predicted: 55, hasPage: true))
        XCTAssertTrue(GuidePull.turns(finger: 20, predicted: 170, hasPage: true), "a throw")
        XCTAssertTrue(GuidePull.turns(finger: -20, predicted: -170, hasPage: true))
        XCTAssertFalse(GuidePull.turns(finger: 20, predicted: -300, hasPage: true), "thrown back the way it came")
        XCTAssertFalse(GuidePull.turns(finger: 300, predicted: 400, hasPage: false), "there is no page to go to")
        XCTAssertFalse(GuidePull.turns(finger: 0, predicted: 400, hasPage: true))
    }

    func testTheSpineClimbsWithThePageAndNeverMoreThanAStep() {
        let step = GuideStageModel.climbStep
        XCTAssertEqual(GuidePull.climb(forOffset: 0, step: step), 0)
        let atTheDistance = GuidePull.climb(forOffset: GuidePull.commit * GuidePull.follow, step: step)
        XCTAssertEqual(atTheDistance, step / 2, accuracy: step * 0.05, "about half a step when letting go turns the page")
        XCTAssertEqual(GuidePull.climb(forOffset: 1000, step: step), step)
        XCTAssertEqual(GuidePull.climb(forOffset: -1000, step: step), step)
    }

    func testOnlyAMostlyVerticalFingerPulls() {
        XCTAssertTrue(GuidePull.isVertical(CGSize(width: 3, height: 20)))
        XCTAssertFalse(GuidePull.isVertical(CGSize(width: 20, height: 20)))
        XCTAssertFalse(GuidePull.isVertical(CGSize(width: 30, height: 5)))
    }
}

@MainActor
final class GuidePagingTests: XCTestCase {
    private func makeModel(_ repository: FakeGuide) -> GuideStageModel {
        GuideStageModel(repository: repository, onUnauthorized: {}, guide: Guide(mark: { _ in Path() }))
    }

    /// The opening and three exchanges before it, the newest page on screen.
    private func modelWithExchanges() async -> GuideStageModel {
        let repository = FakeGuide()
        repository.thread = GuideThread(
            turns: (1 ... 3).map { GuideTurn(id: $0, said: "q\($0)", line: "a\($0)") }, hasMore: false,
            opening: GuideTurn(id: 0, line: "back already?")
        )
        let model = makeModel(repository)
        await model.start()
        model.goBack()
        return model
    }

    func testThePageFollowsTheFingerAndTheSpineClimbsBeforeAnythingIsLetGoOf() async {
        let model = await modelWithExchanges()
        let page = model.currentKey
        let climbBefore = model.climbTarget

        model.pull(by: CGSize(width: 2, height: 60))

        XCTAssertTrue(model.isPulling)
        XCTAssertEqual(model.pull, 60 * GuidePull.follow, accuracy: 0.01)
        XCTAssertEqual(model.boxPull, model.pull, "his words go with what he holds")
        XCTAssertEqual(model.pullDirection, 1, "down is an earlier exchange")
        XCTAssertGreaterThan(model.climbTarget, climbBefore, "the spine slides through")
        XCTAssertLessThanOrEqual(model.climbTarget, climbBefore + GuideStageModel.climbStep)
        XCTAssertEqual(model.currentKey, page, "the page has not turned")
    }

    func testLettingGoFarEnoughTurnsExactlyOnePageWhateverTheThrow() async {
        let model = await modelWithExchanges()
        let index = model.currentIndex!

        model.pull(by: CGSize(width: 0, height: 80))
        model.endPull(translation: CGSize(width: 0, height: 80), predicted: CGSize(width: 0, height: 2000))

        XCTAssertEqual(model.currentIndex, index - 1, "one exchange per throw")
        XCTAssertFalse(model.isPulling)
        XCTAssertEqual(model.pull, 0)
        XCTAssertEqual(model.boxPull, 0)
        XCTAssertEqual(model.climbTarget, model.climbDistance, "the spine climbs to where the page is")
    }

    func testPullingUpGoesForwardToTheLaterExchange() async {
        let model = await modelWithExchanges()
        let index = model.currentIndex!

        model.pull(by: CGSize(width: 0, height: -90))
        XCTAssertEqual(model.pullDirection, -1)
        model.endPull(translation: CGSize(width: 0, height: -90), predicted: CGSize(width: 0, height: -90))

        XCTAssertEqual(model.currentIndex, index + 1)
    }

    func testAShortPullComesBackAndTurnsNothing() async {
        let model = await modelWithExchanges()
        let page = model.currentKey
        let climb = model.climbTarget

        model.pull(by: CGSize(width: 0, height: 30))
        model.endPull(translation: CGSize(width: 0, height: 30), predicted: CGSize(width: 0, height: 60))

        XCTAssertEqual(model.currentKey, page)
        XCTAssertEqual(model.pull, 0)
        XCTAssertEqual(model.boxPull, 0)
        XCTAssertEqual(model.pullDirection, 0)
        XCTAssertEqual(model.climbTarget, climb, "the spine is back where it was")
    }

    func testAThrowTurnsThePageHoweverLittleTheFingerWent() async {
        let model = await modelWithExchanges()
        let index = model.currentIndex!

        model.pull(by: CGSize(width: 0, height: 18))
        model.endPull(translation: CGSize(width: 0, height: 18), predicted: CGSize(width: 0, height: 220))

        XCTAssertEqual(model.currentIndex, index - 1)
    }

    func testAtTheEndsThePageGivesALittleAndNothingTurns() async {
        let model = await modelWithExchanges()
        model.goToNewest()
        let newest = model.currentKey
        let climb = model.climbTarget

        // There is nothing after the newest exchange.
        model.pull(by: CGSize(width: 0, height: -300))
        XCTAssertLessThan(model.pull, 0)
        XCTAssertGreaterThan(model.pull, -GuidePull.rubberLimit)
        XCTAssertEqual(model.pullDirection, 0, "nothing is on its way")
        XCTAssertEqual(model.climbTarget, climb, "the spine stays")
        model.endPull(translation: CGSize(width: 0, height: -300), predicted: CGSize(width: 0, height: -900))
        XCTAssertEqual(model.currentKey, newest)

        // Nor before the oldest.
        for _ in 0 ..< 10 { model.goBack() }
        let oldest = model.currentKey
        model.pull(by: CGSize(width: 0, height: 300))
        model.endPull(translation: CGSize(width: 0, height: 300), predicted: CGSize(width: 0, height: 900))
        XCTAssertEqual(model.currentKey, oldest)
    }

    func testASidewaysFingerIsNotAPullAndTheStartIsDecidedOnce() async {
        let model = await modelWithExchanges()

        model.pull(by: CGSize(width: 40, height: 6))
        model.pull(by: CGSize(width: 40, height: 90))

        XCTAssertFalse(model.isPulling, "it started sideways, so it stays the rails'")
        XCTAssertEqual(model.pull, 0)
        let page = model.currentKey
        model.endPull(translation: CGSize(width: 40, height: 90), predicted: CGSize(width: 40, height: 900))
        XCTAssertEqual(model.currentKey, page)

        // A finger that has barely moved has not decided anything.
        model.pull(by: CGSize(width: 0, height: 4))
        XCTAssertFalse(model.isPulling)
    }

    func testWhileThePageIsPulledHisReachStaysAndWhatHeHoldsIsGivenToHimMoved() async {
        let model = await modelWithExchanges()
        let key = model.currentKey!
        let hold = Guide.Hold(id: "a", rest: CGRect(x: 20, y: 300, width: 60, height: 90))
        model.held([hold], for: key)
        XCTAssertEqual(model.heldTop, 300)

        model.pull(by: CGSize(width: 0, height: 40))
        // The places the screen reports while the page moves are the page's own moving: he does not chase them.
        model.held([Guide.Hold(id: "a", rest: hold.rest.offsetBy(dx: 0, dy: model.pull), grips: hold.grips)], for: key)

        XCTAssertEqual(model.heldTop, 300, "his reach does not follow the pull")
        XCTAssertEqual(model.guide.heldIDs, ["a"])
        model.endPull(translation: CGSize(width: 0, height: 40), predicted: .zero)
        XCTAssertEqual(model.heldTop, 300)
    }

    func testLeavingTheTabCutsAPullShortAndPutsTheStageBack() async {
        let model = await modelWithExchanges()
        let page = model.currentKey

        model.pull(by: CGSize(width: 0, height: 120))
        model.leave()

        XCTAssertFalse(model.isPulling)
        XCTAssertEqual(model.pull, 0)
        XCTAssertEqual(model.boxPull, 0)
        XCTAssertEqual(model.currentKey, page, "a pull that was cut short turns nothing")
    }
}

private final class ChangeBox: @unchecked Sendable {
    private(set) var refs: [MediaRef] = []

    func add(_ ref: MediaRef?) {
        if let ref { refs.append(ref) }
    }
}

/// Answers the guide's requests from a script, and keeps what was asked.
@MainActor
final class FakeGuide: AIRepository {
    enum Answer {
        case events([GuideEvent])
        case failure(Error)
        /// Never ends by itself: the test feeds `open[n]`.
        case open
    }

    var thread = GuideThread(turns: [], hasMore: false, opening: GuideTurn(id: 0, line: "back already?"))
    /// When set, the next ask for the thread fails with it.
    var threadFailure: Error?
    /// How long the thread takes to come; the ask is cancelled by waiting no longer.
    var threadDelay: Duration?
    var answers: [Answer] = []
    var checkAnswer: GuideTurn?
    private(set) var requests: [GuideRequest] = []
    private(set) var checks: [(id: Int, yes: Bool)] = []
    private(set) var open: [AsyncThrowingStream<GuideEvent, Error>.Continuation] = []

    /// What each ask for the thread was "before": nil is the first.
    private(set) var threadRequests: [Int?] = []
    /// The pages served, in order, to asks for the exchanges before one.
    var older: [GuideThread] = []

    func guideThread(before: Int?) async throws -> GuideThread {
        threadRequests.append(before)
        if let threadDelay { try await Task.sleep(for: threadDelay) }
        if let failure = threadFailure {
            threadFailure = nil
            throw failure
        }
        if before != nil, !older.isEmpty { return older.removeFirst() }
        return thread
    }

    func guide(_ request: GuideRequest) -> AsyncThrowingStream<GuideEvent, Error> {
        requests.append(request)
        let answer = answers.isEmpty ? Answer.events([]) : answers.removeFirst()
        return AsyncThrowingStream { continuation in
            switch answer {
            case let .events(events):
                events.forEach { continuation.yield($0) }
                continuation.finish()
            case let .failure(error):
                continuation.finish(throwing: error)
            case .open:
                self.open.append(continuation)
            }
        }
    }

    func checkGuideTurn(id: Int, yes: Bool) async throws -> GuideTurn {
        checks.append((id, yes))
        guard let checkAnswer else { throw URLError(.badServerResponse) }
        return checkAnswer
    }

    func guideTitles(turn: Int, page: Int) async throws -> GuideTitlesPage {
        GuideTitlesPage(count: 0, next: nil, results: [])
    }
}

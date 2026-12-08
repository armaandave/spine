import SwiftUI
import XCTest
@testable import Spine

/// Waits until `done` holds, for as long as it takes (ten seconds at most): what a test waits for may need a timer, or a busy
/// machine's time, so it is a condition that is waited on and never a pause that is hoped to be long enough.
@MainActor
func waitUntil(_ done: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(10)
    var spins = 0
    while !done(), ContinuousClock.now < deadline {
        spins += 1
        if spins < 200 {
            await Task.yield()
        } else {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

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
    func testALineIsSaidAtThePaceWithABreathAtAComma() {
        var speech = GuideSpeech(text: "hello there, you")

        // 16 letters take 0.35 s at the pace, and the comma a breath of 0.1 s on top of that.
        speech.advance(0.44)
        XCTAssertFalse(speech.isDone)
        speech.advance(0.02)

        XCTAssertTrue(speech.isDone)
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

    func testALineThatGrowsKeepsHisPlaceInIt() {
        var speech = GuideSpeech(text: "hi")
        _ = speech.advance(1)
        XCTAssertTrue(speech.isDone)

        speech.append(" there")

        XCTAssertFalse(speech.isDone)
        XCTAssertEqual(speech.said, 2)
        _ = speech.advance(1)
        XCTAssertTrue(speech.isDone)

        // The server's whole line takes the place of the pieces: he is where he was in it.
        var streamed = GuideSpeech(text: "one two")
        _ = streamed.advance(0.1)
        let place = streamed.said

        streamed.replace(with: "one two three")

        XCTAssertEqual(streamed.said, place)
        XCTAssertFalse(streamed.isDone)
    }
}

@MainActor
final class GuideTypistTests: XCTestCase {
    private func typist(canSpeak: Bool) -> GuideTypist {
        let typist = GuideTypist()
        typist.update(line: "one two three four five six seven eight nine ten", isComplete: true, silent: false, canSpeak: canSpeak)
        return typist
    }

    private func update(_ typist: GuideTypist, canSpeak: Bool) {
        typist.update(line: typist.text, isComplete: true, silent: false, canSpeak: canSpeak)
    }

    func testHeSaysNothingWhereHeMayNotSpeakAndStopsAndGoesOnFromWhereHeWas() async {
        let typist = typist(canSpeak: false)
        // A moment is only given to what would wrongly begin; nothing is waited for.
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(typist.progress, 0)
        XCTAssertTrue(typist.isOpen, "his line is still to be said")

        update(typist, canSpeak: true)
        await waitUntil { typist.progress > 0 }
        update(typist, canSpeak: false)
        let stoppedAt = typist.progress
        XCTAssertGreaterThan(stoppedAt, 0)

        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(typist.progress, stoppedAt, "nothing is said while he may not speak")

        update(typist, canSpeak: true)
        await waitUntil { typist.progress > stoppedAt }
        XCTAssertGreaterThan(typist.progress, stoppedAt, "he goes on from where he was")
        typist.stop()
    }

    func testALineSaidBeforeShowsWholeAtOnceAndFinishes() {
        let typist = GuideTypist()
        var finished = 0
        typist.onFinish = { finished += 1 }

        typist.update(line: "back already?", isComplete: true, silent: true, canSpeak: true)

        XCTAssertEqual(typist.progress, 1)
        XCTAssertFalse(typist.isOpen)
        XCTAssertEqual(finished, 1)
    }

}

final class GuideLinePagerTests: XCTestCase {
    private let font = UIFont.systemFont(ofSize: 20, weight: .medium)

    func testLinesAreCountedTheWayTheTextWraps() {
        let long = "ok so. heat is two men who are exactly the same person and only one of them knows it. "
            + "the coffee scene is the whole movie, everything before it is them circling and everything after is the bill."

        XCTAssertEqual(GuideLinePager.lineCount(of: "", font: font, width: 280), 0)
        XCTAssertEqual(GuideLinePager.lineCount(of: "back already?", font: font, width: 280), 1)
        XCTAssertGreaterThan(GuideLinePager.lineCount(of: long, font: font, width: 280), 3)
    }
}

final class GuideCopyTests: XCTestCase {
    func testAnErrorBecomesPlainWordsInHisVoiceAndWhatTheServerSaysIsNeverShown() {
        XCTAssertEqual(GuideCopy.message(for: APIError.network(URLError(.notConnectedToInternet))), GuideCopy.offline)
        XCTAssertEqual(GuideCopy.message(for: URLError(.timedOut)), GuideCopy.offline)
        XCTAssertEqual(GuideCopy.message(for: APIError.httpStatus(503, nil)), GuideCopy.broke)
        XCTAssertEqual(GuideCopy.message(for: APIError.httpStatus(400, #"{"detail": "Request was bad."}"#)), GuideCopy.broke)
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

    func testANameIsFoundWhateverItsCaseOrAccentsAndALeadingTheIsOptional() {
        XCTAssertEqual(found("whiplash, today?", [title("Whiplash")]), ["whiplash"])
        XCTAssertEqual(found("i keep thinking about amelie", [title("Amélie")]), ["amelie"])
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

    func testOnlyAWholeWordIsAName() {
        XCTAssertEqual(found("i heard it was a heated one", [title("Heat")]), [])
        XCTAssertEqual(found("heat's the one", [title("Heat")]), ["heat"])
        XCTAssertEqual(found("(heat) again", [title("Heat")]), ["heat"])
        XCTAssertEqual(found("", [title("Heat")]), [])
        XCTAssertEqual(found("heat", []), [])
        XCTAssertEqual(found("a b", [title("A")]), [], "a one-letter name is a word, not a title")
    }

    func testEveryTimeAWordIsNamedItIsFoundAndTwoTitlesWithOneNameBelongToTheFirst() {
        let titles = [title("Dune", "1"), title("Dune", "2")]
        let matches = GuideTitleNames.matches(in: "dune, then dune again", titles: titles)
        XCTAssertEqual(matches.map(\.title), [0, 0])
        XCTAssertEqual(matches.map(\.range), [0 ..< 4, 11 ..< 15])
    }
}

// MARK: - The stage's rules

@MainActor
final class GuideStageModelTests: XCTestCase {
    private func makeModel(_ repository: FakeGuide, onUnauthorized: @escaping () -> Void = {}) -> GuideStageModel {
        GuideStageModel(repository: repository, onUnauthorized: onUnauthorized)
    }

    /// The answer to exchange `id` is complete, not only begun: pieces of it arrive one at a time.
    private func isAnswered(_ model: GuideStageModel, _ id: Int) -> Bool {
        model.current?.turnID == id && model.current?.phase == .settled
    }

    /// What a change that waits holds: the title it would save, as the server sends one.
    private func heldTitle() -> GuideOffer {
        try! JSONDecoder.api.decode(GuideOffer.self, from: Data(#"""
        {"kind": "title", "title": {"media": {"ref": {"source": "tmdb", "media_type": "movie", "media_id": "244786"},
         "title": "Whiplash"}, "liked": false}}
        """#.utf8))
    }

    /// A change that waits for the check; `holding` is whether its card could be read.
    private func waitingTurn(_ id: Int = 41, holding: Bool = true) -> GuideTurn {
        GuideTurn(
            id: id, said: "log whiplash", line: "today, right?", view: holding ? heldTitle() : nil,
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
        await waitUntil { model.current?.state == .waiting }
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
        await waitUntil { model.pages.count == 41 }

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
        await waitUntil { model.current?.phase == .settled }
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
        await waitUntil { model.current?.state == .saved }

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
        await waitUntil { model.current?.line == GuideCopy.notSaved }

        XCTAssertEqual(model.current?.line, GuideCopy.notSaved)
        XCTAssertEqual(model.current?.state, .waiting, "nothing was saved")
        XCTAssertTrue(model.showsCheck, "the check is still there")
        XCTAssertFalse(model.isChecking)
        XCTAssertFalse(model.current?.spoken ?? true, "he says it out loud")

        // And it can be tried again.
        repository.checkAnswer = GuideTurn(id: 41, said: "log whiplash", line: "that last drum solo", state: .saved)
        model.confirm()
        await waitUntil { model.current?.state == .saved }
        XCTAssertEqual(repository.checks.map { $0.yes }, [true, true])
    }

    func testNeverMindDropsTheChangeWithoutSavingIt() async {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        repository.checkAnswer = GuideTurn(id: 41, line: "no worries", state: .dropped)

        model.tap(GuideReply(text: "never mind", drop: true))
        await waitUntil { model.current?.state == .dropped }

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
        await waitUntil { isAnswered(model, 42) }
        XCTAssertEqual(model.current?.state, .waiting)
        XCTAssertTrue(repository.checks.isEmpty)
        XCTAssertEqual(repository.requests.last, GuideRequest(message: "yesterday"))
    }

    func testTheCheckShowsOnlyForAChangeHeHoldsOnTheNewestPageWhileNothingIsTyped() async {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        XCTAssertTrue(model.showsCheck)

        // The newest page has the check and the replies; an older one has neither.
        model.goBack()
        XCTAssertFalse(model.isNewest)
        XCTAssertFalse(model.showsCheck)
        XCTAssertTrue(model.replies.isEmpty)
        model.goToNewest()
        XCTAssertTrue(model.showsCheck)
        XCTAssertEqual(model.replies.map(\.text), ["yesterday", "never mind"])

        // Typing turns it back into the arrow; spaces are nothing typed.
        model.draft = "   "
        XCTAssertTrue(model.showsCheck)
        XCTAssertFalse(model.canSend)
        model.draft = "ye"
        XCTAssertFalse(model.showsCheck, "the button is the arrow again")
        XCTAssertTrue(model.canSend)
        model.draft = ""
        XCTAssertTrue(model.showsCheck)
    }

    func testAChangeWhoseCardCouldNotBeReadNeverShowsTheCheckHoweverItArrives() async {
        // As his answer: waiting, with nothing held.
        let repository = FakeGuide()
        repository.answers = [answer(waitingTurn(holding: false))]
        let model = makeModel(repository)
        await model.start()
        model.draft = "log whiplash"
        model.send()
        await waitUntil { isAnswered(model, 41) }

        XCTAssertEqual(model.current?.state, .waiting)
        XCTAssertNil(model.current?.offer)
        XCTAssertFalse(model.showsCheck, "a change is never saved unseen")

        // As the answer to a check: still waiting, and the card is gone.
        let held = await modelWithAWaitingChange(repository)
        XCTAssertTrue(held.showsCheck)
        repository.checkAnswer = waitingTurn(holding: false)
        held.confirm()
        await waitUntil { held.current?.offer == nil }

        XCTAssertEqual(held.current?.state, .waiting)
        XCTAssertFalse(held.showsCheck)
    }

    func testHisRepliesWaitUntilHeIsDoneSpeakingExceptOnAPageWithNoLine() async {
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

        let quiet = FakeGuide()
        quiet.thread = GuideThread(turns: [], hasMore: false, opening: GuideTurn(id: 0, line: "", replies: [GuideReply(text: "a show")]))
        let nothingToSay = makeModel(quiet)
        await nothingToSay.start()
        XCTAssertEqual(nothingToSay.replies.map(\.text), ["a show"], "there is nothing to wait for")
    }

    func testReturnSendsTheDraftAndAPastedTextStaysOneLine() async {
        let model = makeModel(FakeGuide())
        await model.start()

        model.draft = "log\ndune"
        model.typed(after: "")
        XCTAssertEqual(model.draft, "log dune", "pasted: nothing is sent")
        XCTAssertEqual(model.pages.count, 1)

        model.draft = "log\n dune"
        model.typed(after: "log dune")
        XCTAssertEqual(model.draft, "", "Return, wherever the cursor is")
        XCTAssertEqual(model.current?.said, "log dune")
    }

    func testAFailedSendGivesTheWordsBackAndOffersToTryAgain() async {
        let repository = FakeGuide()
        repository.answers = [.failure(URLError(.notConnectedToInternet))]
        let model = makeModel(repository)
        await model.start()

        model.draft = "log dune"
        model.send()
        await waitUntil { model.current?.isFailed == true }

        XCTAssertEqual(model.current?.phase, .failed(GuideCopy.offline))
        XCTAssertEqual(model.current?.line, GuideCopy.offline)
        XCTAssertEqual(model.draft, "log dune")
        XCTAssertTrue(model.replies.isEmpty, "he says what went wrong first")
        model.spoke(model.currentKey ?? -1)
        XCTAssertEqual(model.replies.map(\.text), [GuideCopy.retry])

        repository.answers = [answer(GuideTurn(id: 9, said: "log dune", line: "which one?"))]
        model.tap(GuideReply(text: GuideCopy.retry))
        await waitUntil { isAnswered(model, 9) }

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
        await waitUntil { isAnswered(model, 42) }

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
        await waitUntil { repository.open.count == 1 }

        model.leave()
        let pages = model.pages.count
        repository.open[0].yield(.turn(id: 9))
        repository.open[0].yield(.line("two men."))
        repository.open[0].yield(.done(GuideTurn(id: 9, said: "heat", line: "two men.")))
        repository.open[0].finish()
        await model.returned()
        await waitUntil { model.current?.phase == .settled }

        XCTAssertEqual(model.current?.line, "two men.")
        XCTAssertEqual(model.current?.turnID, 9)
        XCTAssertEqual(model.pages.count, pages, "the same page, not a new opening: a short time away changes nothing")
    }

    func testNoConnectionAtTheStartLeavesHimPuzzledWithAWayToTryAgain() async {
        let repository = FakeGuide()
        repository.threadFailure = URLError(.notConnectedToInternet)
        let model = makeModel(repository)

        await model.start()

        XCTAssertEqual(model.current?.phase, .failed(GuideCopy.openingOffline), "nothing was said, so nothing to say again")
        XCTAssertEqual(model.mood, .puzzled)
        model.spoke(model.currentKey ?? -1)
        XCTAssertEqual(model.replies.map(\.text), [GuideCopy.retry])

        model.tap(GuideReply(text: GuideCopy.retry))
        await waitUntil { model.current?.isOpening == true && model.current?.isFailed == false }

        XCTAssertEqual(model.current?.line, "back already?")
        XCTAssertEqual(model.pages.count, 1)
    }

    func testAnAnswerThatStopsShortOrSaysErrorShowsHisOwnWordsAndGivesTheirsBack() async throws {
        let sent = try GuideEvent.decode(Data(#"{"type": "error", "message": "can't think straight right now."}"#.utf8))
        let endings: [(FakeGuide.Answer, String)] = [
            (.events([.turn(id: 9), .line("two ")]), GuideCopy.cutOff),
            (.events([.turn(id: 9), .error(nil)]), GuideCopy.cutOff),
            (.events([.turn(id: 9), try XCTUnwrap(sent)]), "can't think straight right now."),
        ]
        for (ending, words) in endings {
            let repository = FakeGuide()
            repository.answers = [ending]
            let model = makeModel(repository)
            await model.start()

            model.draft = "heat"
            model.send()
            await waitUntil { model.current?.isFailed == true }

            XCTAssertEqual(model.current?.phase, .failed(words))
            XCTAssertEqual(model.current?.line, words)
            XCTAssertEqual(model.draft, "heat")
        }
    }

    func testAnUnauthorizedAnswerHandsOverToTheAppsSignOut() async {
        let repository = FakeGuide()
        repository.answers = [.failure(APIError.unauthorized)]
        var signedOut = 0
        let model = makeModel(repository, onUnauthorized: { signedOut += 1 })
        await model.start()

        model.draft = "heat"
        model.send()
        await waitUntil { signedOut > 0 }

        XCTAssertEqual(signedOut, 1)
    }

    func testASteeringReplyReplacesTheRunningTurnAndTheOldStreamIsIgnored() async {
        let repository = FakeGuide()
        repository.answers = [.open, answer(GuideTurn(id: 12, said: "a show", line: "severance, then"))]
        let model = makeModel(repository)
        await model.start()
        model.draft = "what should i watch tonight"
        model.send()
        await waitUntil { repository.open.count == 1 }
        repository.open[0].yield(.turn(id: 11))
        repository.open[0].yield(.replies([GuideReply(text: "a show"), GuideReply(text: "something short")], steer: true))
        await waitUntil { model.replies.count == 2 }
        XCTAssertEqual(model.replies.map(\.text), ["a show", "something short"])

        model.tap(GuideReply(text: "a show"))
        // What the dropped stream still delivers changes nothing.
        repository.open[0].yield(.line("stale words"))
        repository.open[0].yield(.done(GuideTurn(id: 11, said: "x", line: "stale answer")))
        await waitUntil { isAnswered(model, 12) }

        XCTAssertEqual(repository.requests.map(\.message), ["what should i watch tonight", "a show"])
        XCTAssertEqual(model.current?.line, "severance, then")
        XCTAssertFalse(model.pages.contains { $0.line.contains("stale") })
        XCTAssertEqual(model.pages.map(\.said), ["", "a show"], "the running turn had nothing to keep")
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
        await waitUntil { isAnswered(model, 20) }

        model.pick(choice)
        await waitUntil { isAnswered(model, 21) }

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
        await waitUntil { isAnswered(model, 20) }
        model.tap(GuideReply(text: "two"))
        await waitUntil { isAnswered(model, 21) }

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

    func testComingBackAfterALongTimeKeepsTheOldPageUntilTheNewOpeningIsIn() async {
        let repository = FakeGuide()
        repository.thread = GuideThread(turns: [], hasMore: false, opening: choiceTurn(0))
        let model = makeModel(repository)
        var clock = Date(timeIntervalSince1970: 1_000_000)
        model.now = { clock }
        await model.start()
        repository.holdsThread = true
        let old = model.current?.key

        model.leave()
        clock.addTimeInterval(31 * 60)
        let coming = Task { await model.returned() }
        await waitUntil { model.isRefreshing }

        XCTAssertEqual(model.current?.key, old, "the page they left stays until the new opening takes its place")

        repository.releaseThread()
        await coming.value
        XCTAssertFalse(model.isRefreshing)
        XCTAssertNotEqual(model.current?.key, old)
        XCTAssertEqual(model.current?.isOpening, true)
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
        await waitUntil { model.current?.state == .saved }

        XCTAssertEqual(heard.refs.map(\.mediaId), ["244786"])
    }

    // MARK: His mood and the pages

    func testHeListensForAMomentAfterASendAndThenThinksUntilTheAnswerIsIn() async {
        let repository = FakeGuide()
        repository.answers = [.open]
        let model = makeModel(repository)
        await model.start()
        XCTAssertEqual(model.mood, .resting)

        model.draft = "heat"
        model.send()
        XCTAssertEqual(model.mood, .listening)
        await waitUntil { model.mood == .thinking }
        XCTAssertEqual(model.mood, .thinking)

        await waitUntil { repository.open.count == 1 }
        repository.open[0].yield(.turn(id: 9))
        repository.open[0].yield(.done(GuideTurn(id: 9, said: "heat", line: "two men.")))
        repository.open[0].finish()
        await waitUntil { model.current?.phase == .settled }
        model.refreshMood()
        XCTAssertEqual(model.mood, .resting)
    }

    func testHeIsPuzzledWhenASendFailsAndRestsOnceTheyTryAgainAndItWorks() async {
        let repository = FakeGuide()
        repository.answers = [.failure(URLError(.notConnectedToInternet))]
        let model = makeModel(repository)
        await model.start()

        model.draft = "heat"
        model.send()
        await waitUntil { model.current?.isFailed == true }
        model.refreshMood()
        XCTAssertEqual(model.mood, .puzzled)

        repository.answers = [answer(GuideTurn(id: 9, said: "heat", line: "two men."))]
        model.tap(GuideReply(text: GuideCopy.retry))
        await waitUntil { isAnswered(model, 9) }
        model.refreshMood()
        XCTAssertNotEqual(model.mood, .puzzled)
    }

    func testHeWorksWhileANeverMindIsOutAndIsPleasedWhenTheChangeIsSaved() async {
        let repository = FakeGuide()
        let model = await modelWithAWaitingChange(repository)
        repository.holdsCheck = true
        repository.checkAnswer = GuideTurn(id: 41, line: "no worries", state: .dropped)

        model.neverMind()
        XCTAssertEqual(model.mood, .working)
        repository.releaseCheck()
        await waitUntil { model.current?.state == .dropped }
        XCTAssertNotEqual(model.mood, .working)

        let saving = FakeGuide()
        let other = await modelWithAWaitingChange(saving)
        saving.checkAnswer = GuideTurn(id: 41, said: "log whiplash", line: "that last drum solo", state: .saved)
        other.confirm()
        await waitUntil { other.current?.state == .saved }
        XCTAssertEqual(other.mood, .pleased)
    }

    func testPagingBetweenExchangesGoesBackAndForwardAndStopsAtTheEnds() async {
        let repository = FakeGuide()
        repository.answers = [answer(GuideTurn(id: 9, said: "heat", line: "two men.")), answer(GuideTurn(id: 10, said: "dune", line: "sand."))]
        let model = makeModel(repository)
        await model.start()
        model.draft = "heat"
        model.send()
        await waitUntil { isAnswered(model, 9) }
        model.draft = "dune"
        model.send()
        await waitUntil { isAnswered(model, 10) }
        XCTAssertEqual(model.pages.count, 3, "the opening and two exchanges")
        XCTAssertTrue(model.isNewest)
        XCTAssertFalse(model.canGoForward)

        model.goBack()
        XCTAssertEqual(model.current?.turnID, 9)
        XCTAssertFalse(model.isNewest)
        XCTAssertTrue(model.canGoForward)
        model.goBack()
        XCTAssertEqual(model.current?.isOpening, true)
        XCTAssertFalse(model.canGoBack)
        model.goBack()
        XCTAssertEqual(model.current?.isOpening, true, "nothing is before the first page")

        model.goForward()
        XCTAssertEqual(model.current?.turnID, 9)
        model.goToNewest()
        XCTAssertEqual(model.current?.turnID, 10)
        XCTAssertTrue(model.isNewest)

        model.show(model.pages[1].key)
        XCTAssertEqual(model.current?.turnID, 9)
    }

    // MARK: The carousel's line

    /// A turn that offers a suggestion for each of `why`, with that for its reason.
    private func suggestionsTurn(why: [String?]) -> GuideTurn {
        let suggestions = why.enumerated().map { index, why in
            let reason = why.map { #""\#($0)""# } ?? "null"
            return #"{"media": {"ref": {"source": "tmdb", "media_type": "movie", "media_id": "\#(index + 1)"}, "title": "Title \#(index)"}, "why": \#(reason)}"#
        }.joined(separator: ",")
        let json = #"{"id": 0, "line": "clear the evening", "view": {"kind": "suggest", "suggestions": [\#(suggestions)]}}"#
        return try! JSONDecoder.api.decode(GuideTurn.self, from: Data(json.utf8))
    }

    /// The ids the carousel names the posters of a suggestions turn by.
    private func ids(of turn: GuideTurn) -> [String] {
        guard case let .suggest(suggestions)? = turn.view else { return [] }
        return suggestions.map(\.id)
    }

    private func modelOpeningOn(_ turn: GuideTurn) async -> GuideStageModel {
        let repository = FakeGuide()
        repository.thread = GuideThread(turns: [], hasMore: false, opening: turn)
        let model = makeModel(repository)
        await model.start()
        return model
    }

    func testHeSaysNothingOfAPosterThatIsOnlyPassedAndHisReasonForOneThatStays() async {
        let turn = suggestionsTurn(why: ["on your planning since march", "same director", nil])
        let ids = ids(of: turn)
        let model = await modelOpeningOn(turn)
        let wait = HeldPause()
        model.pause = { await wait.wait($0) }

        model.carousel(front: ids[0], isMoving: true)
        model.carousel(front: ids[1], isMoving: false)
        await waitUntil { !wait.asked.isEmpty }
        model.carousel(front: ids[2], isMoving: true)
        wait.release()
        for _ in 0 ..< 20 { await Task.yield() }
        XCTAssertNil(model.carouselLine, "a poster that is only passed gets no word")

        model.carousel(front: ids[1], isMoving: false)
        await waitUntil { model.carouselLine == "same director" }
        XCTAssertFalse(model.isLineFading)

        model.carousel(front: ids[2], isMoving: false)
        await waitUntil { model.carouselLine == nil }
        XCTAssertFalse(model.isLineFading, "a poster with no reason of its own brings his first line back")
    }

    func testClosingTheCarouselOnItsFirstPosterBringsHisFirstLineBack() async {
        let turn = suggestionsTurn(why: ["same director", nil])
        let model = await modelOpeningOn(turn)
        model.pause = { _ in }

        model.carousel(front: ids(of: turn)[0], isMoving: false)
        await waitUntil { model.carouselLine == "same director" }
        model.carousel(front: nil, isMoving: false)
        await waitUntil { model.carouselLine == nil }

        XCTAssertFalse(model.isLineFading)
    }

    func testClosingTheCarouselFurtherAlongKeepsHisLineAboutThePosterTheRowStandsOn() async {
        let turn = suggestionsTurn(why: ["same director", "the quiet one"])
        let model = await modelOpeningOn(turn)
        model.pause = { _ in }

        model.carousel(front: ids(of: turn)[1], isMoving: false)
        await waitUntil { model.carouselLine == "the quiet one" }
        model.carousel(front: nil, isMoving: false)
        for _ in 0 ..< 20 { await Task.yield() }

        XCTAssertEqual(model.carouselLine, "the quiet one")
    }

    func testReasonsThatComeAfterTheCarouselIsOpenAreSaidWithoutMovingIt() async {
        let bare = suggestionsTurn(why: [nil, nil])
        let said = suggestionsTurn(why: ["gon and killua's friendship is the heart of it", nil])
        let repository = FakeGuide()
        repository.answers = [.open]
        let model = makeModel(repository)
        await model.start()
        model.pause = { _ in }
        model.draft = "something to watch"
        model.send()
        await waitUntil { !repository.open.isEmpty }
        let stream = repository.open[0]

        stream.yield(.turn(id: 9))
        stream.yield(.view(bare.view))
        await waitUntil { model.current?.held != nil }
        model.carousel(front: ids(of: bare)[0], isMoving: false)
        for _ in 0 ..< 20 { await Task.yield() }
        XCTAssertNil(model.carouselLine, "he has no reason yet")

        stream.yield(.view(said.view))
        await waitUntil { model.carouselLine == "gon and killua's friendship is the heart of it" }
    }

    func testSuggestionsThatComeAgainWithReasonsChangeOnlyWhatHeSaysAboutEach() async {
        let bare = suggestionsTurn(why: [nil, nil])
        let said = suggestionsTurn(why: ["first reason", "second reason"])
        guard case let .suggest(again)? = said.view else { return XCTFail("Not suggestions") }
        // The server may list them in another order: they are matched by title.
        let reversed = GuideOffer.suggest(Array(again.reversed()))
        let repository = FakeGuide()
        repository.answers = [.open]
        let model = makeModel(repository)
        await model.start()
        model.draft = "something to watch"
        model.send()
        await waitUntil { !repository.open.isEmpty }

        repository.open[0].yield(.view(bare.view))
        await waitUntil { model.current?.held != nil }
        repository.open[0].yield(.view(reversed))
        await waitUntil {
            guard case let .suggest(list)? = model.current?.held else { return false }
            return list.contains { $0.why != nil }
        }

        guard case let .suggest(list)? = model.current?.held else { return XCTFail("Not suggestions") }
        XCTAssertEqual(list.map(\.id), ids(of: bare), "the posters stay as they were")
        XCTAssertEqual(list.map(\.why), ["first reason", "second reason"])
    }

    // MARK: The type's opening

    func testChoosingATypeOnTheOpeningPageSwapsInItsOpeningAndClearingItBringsTheFirstBackWithoutAsking() async {
        let repository = FakeGuide()
        repository.thread = GuideThread(turns: [], hasMore: false, opening: GuideTurn(id: 0, line: "back already?"))
        repository.typeThreads["game"] = GuideThread(turns: [], hasMore: false, opening: GuideTurn(id: 0, line: "any games lately?"))
        let model = makeModel(repository)
        await model.start()

        model.mediaType = "game"
        model.choseType("game")
        await waitUntil { model.current?.line == "any games lately?" }
        XCTAssertEqual(model.pages.filter(\.isOpening).count, 1, "the opening is swapped, not stacked")

        model.mediaType = ""
        model.choseType("")
        await waitUntil { model.current?.line == "back already?" }
        XCTAssertEqual(repository.threadTypes, [nil, "game"], "the first opening was kept: it is not asked for again")
    }

    func testChoosingATypeAfterHeHasSaidSomethingSwapsNothing() async {
        let repository = FakeGuide()
        repository.answers = [answer(GuideTurn(id: 9, said: "heat", line: "two men."))]
        let model = makeModel(repository)
        await model.start()
        model.draft = "heat"
        model.send()
        await waitUntil { isAnswered(model, 9) }
        let page = model.current?.key

        model.mediaType = "game"
        model.choseType("game")
        for _ in 0 ..< 20 { await Task.yield() }

        XCTAssertEqual(model.current?.key, page)
        XCTAssertEqual(repository.threadTypes, [nil], "nothing was asked for")
    }

    func testAnOpeningThatCannotBeHadLeavesWhatHeHolds() async {
        let repository = FakeGuide()
        let model = makeModel(repository)
        await model.start()
        let page = model.current?.key
        repository.threadFailure = URLError(.notConnectedToInternet)

        model.mediaType = "game"
        model.choseType("game")
        await waitUntil { repository.threadTypes.count == 2 }
        for _ in 0 ..< 20 { await Task.yield() }

        XCTAssertEqual(model.current?.key, page)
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

    func testOnlyAMostlyVerticalFingerPulls() {
        XCTAssertTrue(GuidePull.isVertical(CGSize(width: 3, height: 20)))
        XCTAssertFalse(GuidePull.isVertical(CGSize(width: 20, height: 20)))
        XCTAssertFalse(GuidePull.isVertical(CGSize(width: 30, height: 5)))
    }
}

@MainActor
private final class HeldPause {
    private(set) var asked: [TimeInterval] = []
    private var parked: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false

    func wait(_ seconds: TimeInterval) async {
        asked.append(seconds)
        guard !isReleased else { return }
        await withCheckedContinuation { parked.append($0) }
    }

    /// Lets every wait that is parked go on, and the ones that come after.
    func release() {
        isReleased = true
        parked.forEach { $0.resume() }
        parked = []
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
    /// While set, the thread does not come until `releaseThread()`: the test decides when, not a clock.
    var holdsThread = false
    private var parkedThreads: [CheckedContinuation<Void, Never>] = []
    /// While set, the check does not answer until `releaseCheck()`: a slow save.
    var holdsCheck = false
    private var parkedChecks: [CheckedContinuation<Void, Never>] = []
    var answers: [Answer] = []
    var checkAnswer: GuideTurn?
    private(set) var requests: [GuideRequest] = []
    private(set) var checks: [(id: Int, yes: Bool)] = []
    private(set) var open: [AsyncThrowingStream<GuideEvent, Error>.Continuation] = []

    /// What each ask for the thread was "before": nil is the first.
    private(set) var threadRequests: [Int?] = []
    /// The type each ask for the thread was for: nil is every type.
    private(set) var threadTypes: [String?] = []
    /// The thread a type's opening comes in, where it is not `thread`.
    var typeThreads: [String: GuideThread] = [:]
    /// The pages served, in order, to asks for the exchanges before one.
    var older: [GuideThread] = []

    /// The title page's chat, which the guide never uses.
    func chat(_: AIChatRequest) -> AsyncThrowingStream<AIChatEvent, Error> { fatalError("Not the guide's") }

    func guideThread(before: Int?, mediaType: String?) async throws -> GuideThread {
        threadRequests.append(before)
        threadTypes.append(mediaType)
        if holdsThread { await withCheckedContinuation { parkedThreads.append($0) } }
        if let threadDelay { try await Task.sleep(for: threadDelay) }
        if let failure = threadFailure {
            threadFailure = nil
            throw failure
        }
        if before != nil, !older.isEmpty { return older.removeFirst() }
        return mediaType.flatMap { typeThreads[$0] } ?? thread
    }

    func releaseThread() {
        holdsThread = false
        parkedThreads.forEach { $0.resume() }
        parkedThreads = []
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

    func releaseCheck() {
        holdsCheck = false
        parkedChecks.forEach { $0.resume() }
        parkedChecks = []
    }

    func checkGuideTurn(id: Int, yes: Bool) async throws -> GuideTurn {
        checks.append((id, yes))
        if holdsCheck { await withCheckedContinuation { parkedChecks.append($0) } }
        guard let checkAnswer else { throw URLError(.badServerResponse) }
        return checkAnswer
    }

    func guideTitles(turn: Int, page: Int) async throws -> GuideTitlesPage {
        GuideTitlesPage(count: 0, next: nil, results: [])
    }
}

final class GuideWordsPlanTests: XCTestCase {
    /// A line of `characters` letters, wrapped at about half its size a letter in a 340 pt column.
    private func plan(
        in size: CGSize, safeTop: CGFloat, held: CGFloat?, characters: Int, expanded: Bool = false
    ) -> (plan: GuideWordsPlan, geometry: GuideStageGeometry) {
        let geometry = GuideStageGeometry(size: size, safeTop: safeTop, small: 0)
        let plan = GuideWordsPlan.make(
            geometry: geometry, minimumHeld: held, saidHeight: 25, expanded: expanded,
            lineCount: { Int((CGFloat(characters) * $0 * 0.5 / 340).rounded(.up)) },
            lineHeight: { $0 * 1.2 + GuideWords.lineSpacing }
        )
        return (plan, geometry)
    }

    private let title = GuideWordsPlan.titlePoster + GuideRowFoot.name("").height
    private let big = CGSize(width: 402, height: 680)
    private let se = CGSize(width: 375, height: 470)

    func testAShortLineKeepsTheUsualRoomOnABigPhone() {
        let (plan, geometry) = plan(in: big, safeTop: 62, held: title, characters: 30)

        XCTAssertEqual(plan.size, 20)
        XCTAssertFalse(plan.isCut)
        XCTAssertEqual(plan.heldHeight, geometry.heldRoom.height, accuracy: 0.5)
        XCTAssertEqual(plan.heldCenter, geometry.freeMiddle, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(plan.heldHeight, title)
    }

    func testALongLineIsSetSmallerBeforeAnythingIsCut() {
        let (plan, _) = plan(in: big, safeTop: 62, held: title, characters: 200)

        XCTAssertEqual(plan.size, 17)
        XCTAssertFalse(plan.isCut)
        XCTAssertGreaterThanOrEqual(plan.heldHeight, title)
    }

    func testAnEmptyHandLetsALongLineTakeTheWholeStage() {
        let (plan, _) = plan(in: big, safeTop: 62, held: nil, characters: 400)

        XCTAssertFalse(plan.isCut)
        XCTAssertFalse(plan.canExpand)
        XCTAssertEqual(plan.lines, Int((400 * plan.size * 0.5 / 340).rounded(.up)))
    }

    func testASmallPhoneKeepsASingleTitleItsPoster() {
        let short = plan(in: se, safeTop: 20, held: title, characters: 30).plan
        XCTAssertGreaterThanOrEqual(short.heldHeight, title, "the poster was about 10 pt tall here")
        XCTAssertFalse(short.isCut)

        let cut = plan(in: se, safeTop: 20, held: title, characters: 1200)
        XCTAssertEqual(cut.plan.size, 15)
        XCTAssertTrue(cut.plan.isCut)
        XCTAssertTrue(cut.plan.canExpand)
        XCTAssertGreaterThanOrEqual(cut.plan.heldHeight, title - 0.5)

        let opened = plan(in: se, safeTop: 20, held: title, characters: 1200, expanded: true).plan
        XCTAssertFalse(opened.isCut)
        XCTAssertTrue(opened.canExpand, "a tap closes it again")
        XCTAssertGreaterThan(opened.lines, cut.plan.lines)
        XCTAssertLessThan(opened.heldHeight, cut.plan.heldHeight, "what he holds gives up the room")
    }
}

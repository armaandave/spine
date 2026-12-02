import XCTest
@testable import Spine

final class AIChatTests: XCTestCase {
    @MainActor
    func testChatEventsReadFromTheServersJSON() throws {
        XCTAssertEqual(try event(#"{"type": "chat", "id": 4}"#), .chat(id: 4))
        XCTAssertEqual(try event(#"{"type": "text", "text": "Logged "}"#), .text("Logged "))
        XCTAssertEqual(try event(#"{"type": "step", "tool": "search", "title": "Search titles"}"#), .step("Search titles"))
        XCTAssertEqual(try event(#"{"type": "done"}"#), .done)
        XCTAssertEqual(try event(#"{"type": "error", "message": "Turn on AI in Settings first."}"#), .error("Turn on AI in Settings first."))
        // A kind of event this build doesn't know is skipped.
        XCTAssertNil(try event(#"{"type": "thinking"}"#))
    }

    @MainActor
    func testAQuestionsOptionsKeepTheirPicturesEpisodesAndLists() throws {
        let json = #"""
        {"type": "ask", "question": "Which Dune?", "options": [
          {"id": "hardcover/book/312460", "title": "Dune", "type": "book", "year": 1965, "by": "Frank Herbert",
           "status": "In progress", "image": "https://example.com/dune.jpg"},
          {"id": "tmdb/tv/1396", "title": "Breaking Bad", "type": "tv", "season": 1, "episode": 5,
           "episode_title": "Gray Matter", "image": null},
          {"list_id": 187, "title": "I'm", "titles": 4, "image": null}
        ]}
        """#
        guard case let .ask(question)? = try event(json) else { return XCTFail("Not a question") }

        XCTAssertEqual(question.question, "Which Dune?")
        XCTAssertEqual(question.options.map(\.id), ["hardcover/book/312460", "tmdb/tv/1396", nil])
        XCTAssertEqual(question.options[0].year, "1965")
        XCTAssertEqual(question.options[0].image, "https://example.com/dune.jpg")
        XCTAssertEqual(question.options[1].season, 1)
        XCTAssertEqual(question.options[1].episodeTitle, "Gray Matter")
        XCTAssertEqual(question.options[2].listId, 187)
        XCTAssertEqual(question.options[2].titles, 4)
    }

    @MainActor
    func testASignInKnowsWhetherTheAIChatIsOn() throws {
        let json = #"""
        {"access": "a", "refresh": "r", "user": {"id": 1, "username": "mobile", "display_name": "Mobile",
         "is_private": false, "preferences": {"ai_enabled": true, "enabled_media_types": ["movie"]}}}
        """#
        let response = try JSONDecoder.api.decode(AuthTokenResponse.self, from: Data(json.utf8))

        XCTAssertEqual(response.user.aiEnabled, true)
    }

    @MainActor
    func testAnAnswerStreamsIntoOneReplyUnderTheLatestStep() async {
        let repository = ScriptedAIRepository(answers: [
            [.chat(id: 9), .step("Search titles"), .step("Log a title"), .text("Logged "), .text("Dune."), .done],
        ])
        let viewModel = AIChatViewModel(repository: repository, onUnauthorized: {})

        viewModel.draft = "Log Dune"
        viewModel.send()
        await settle(viewModel)

        XCTAssertEqual(viewModel.entries.map(\.line), [.mine("Log Dune"), .step("Log a title"), .answer("Logged Dune.")])
        XCTAssertEqual(repository.requests, [AIChatRequest(message: "Log Dune")])
        XCTAssertEqual(viewModel.draft, "")
    }

    @MainActor
    func testATappedOptionAnswersTheQuestionOnTheSameChat() async throws {
        let question = AIQuestion(question: "Which Dune?", options: try options(2))
        let repository = ScriptedAIRepository(answers: [
            [.chat(id: 9), .ask(question), .done],
            [.chat(id: 9), .step("Log a title"), .text("Logged the book."), .done],
        ])
        let viewModel = AIChatViewModel(repository: repository, onUnauthorized: {})
        viewModel.draft = "Log Dune"
        viewModel.send()
        await settle(viewModel)
        let questionID = try XCTUnwrap(viewModel.openQuestionID)

        viewModel.pick(1, in: questionID)
        await settle(viewModel)

        XCTAssertEqual(repository.requests.last, AIChatRequest(chat: 9, pick: 1))
        XCTAssertEqual(viewModel.entries.first { $0.id == questionID }?.line, .question(question, picked: 1))
        XCTAssertNil(viewModel.openQuestionID)
        XCTAssertEqual(viewModel.entries.last?.line, .answer("Logged the book."))
    }

    @MainActor
    func testWordsSentInsteadOfATapCloseTheQuestion() async throws {
        let question = AIQuestion(question: "Which Dune?", options: try options(2))
        let repository = ScriptedAIRepository(answers: [
            [.chat(id: 9), .ask(question), .done],
            [.chat(id: 9), .text("Logged the book."), .done],
        ])
        let viewModel = AIChatViewModel(repository: repository, onUnauthorized: {})
        viewModel.draft = "Log Dune"
        viewModel.send()
        await settle(viewModel)
        let questionID = try XCTUnwrap(viewModel.openQuestionID)

        viewModel.draft = "the book"
        viewModel.send()
        await settle(viewModel)
        viewModel.pick(0, in: questionID)
        await settle(viewModel)

        XCTAssertEqual(repository.requests, [AIChatRequest(message: "Log Dune"), AIChatRequest(message: "the book", chat: 9)])
        XCTAssertEqual(viewModel.entries.first { $0.id == questionID }?.line, .question(question, picked: nil))
    }

    @MainActor
    func testATapThatFailsToSendOpensTheQuestionAgain() async throws {
        let question = AIQuestion(question: "Which Dune?", options: try options(2))
        let repository = ScriptedAIRepository(answers: [[.chat(id: 9), .ask(question), .done]])
        repository.failure = URLError(.networkConnectionLost)
        let viewModel = AIChatViewModel(repository: repository, onUnauthorized: {})
        viewModel.draft = "Log Dune"
        viewModel.send()
        await settle(viewModel)
        let questionID = try XCTUnwrap(viewModel.openQuestionID)

        viewModel.pick(1, in: questionID)
        await settle(viewModel)

        XCTAssertEqual(viewModel.openQuestionID, questionID)
        XCTAssertEqual(viewModel.entries.first { $0.id == questionID }?.line, .question(question, picked: nil))
        guard case .problem = viewModel.entries.last?.line else { return XCTFail("No problem shown") }
    }

    @MainActor
    func testNewChatStartsOver() async {
        let repository = ScriptedAIRepository(answers: [
            [.chat(id: 9), .text("Hi."), .done],
            [.chat(id: 10), .text("Hi again."), .done],
        ])
        let viewModel = AIChatViewModel(repository: repository, onUnauthorized: {})
        viewModel.draft = "Hello"
        viewModel.send()
        await settle(viewModel)

        viewModel.newChat()
        XCTAssertTrue(viewModel.entries.isEmpty)
        viewModel.draft = "Hello"
        viewModel.send()
        await settle(viewModel)

        XCTAssertEqual(repository.requests.last, AIChatRequest(message: "Hello"))
    }

    @MainActor
    func testAnAnswerThatStopsShortSaysSo() async {
        let repository = ScriptedAIRepository(answers: [[.chat(id: 9), .text("Logg")]])
        let viewModel = AIChatViewModel(repository: repository, onUnauthorized: {})
        viewModel.draft = "Log Dune"
        viewModel.send()
        await settle(viewModel)

        guard case .problem = viewModel.entries.last?.line else { return XCTFail("No problem shown") }
        XCTAssertFalse(viewModel.isAnswering)
    }

    @MainActor
    private func event(_ json: String) throws -> AIChatEvent? {
        try AIChatEvent.decode(Data(json.utf8))
    }

    @MainActor
    private func options(_ count: Int) throws -> [AIOption] {
        let rows = (0 ..< count).map { #"{"id": "tmdb/movie/\#($0)", "title": "Dune", "type": "movie"}"# }
        return try JSONDecoder.api.decode([AIOption].self, from: Data("[\(rows.joined(separator: ","))]".utf8))
    }

    /// Lets the answer's task run to its end.
    @MainActor
    private func settle(_ viewModel: AIChatViewModel) async {
        for _ in 0 ..< 200 where viewModel.isAnswering {
            await Task.yield()
        }
    }
}

/// Answers each request with the next scripted run of events, and keeps the requests.
@MainActor
private final class ScriptedAIRepository: AIRepository {
    private var answers: [[AIChatEvent]]
    private(set) var requests: [AIChatRequest] = []
    /// Thrown by each request after the scripted runs are used up.
    var failure: Error?

    init(answers: [[AIChatEvent]]) {
        self.answers = answers
    }

    func chat(_ request: AIChatRequest) -> AsyncThrowingStream<AIChatEvent, Error> {
        requests.append(request)
        let failure = answers.isEmpty ? failure : nil
        let events = answers.isEmpty ? [] : answers.removeFirst()
        return AsyncThrowingStream { continuation in
            for event in events {
                continuation.yield(event)
            }
            continuation.finish(throwing: failure)
        }
    }
}

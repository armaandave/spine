import Foundation
import Observation

/// The AI chat: what you sent, its answers as they stream in, the steps it took, and its "which one?" questions.
/// A chat lives until New Chat; the server keeps it, so the next message carries on from it.
@MainActor
@Observable
final class AIChatViewModel {
    enum Line: Equatable {
        case mine(String)
        case answer(String)
        /// What it's doing, like "Search titles"; the run's latest step replaces the one before.
        case step(String)
        /// "Which one?": `picked` is the option tapped.
        case question(AIQuestion, picked: Int?)
        case problem(String)
    }

    struct Entry: Identifiable, Equatable {
        let id: Int
        var line: Line
    }

    private(set) var entries: [Entry] = []
    var draft = ""
    private(set) var isAnswering = false
    /// The question still waiting for a tap; a message sent instead answers it in words.
    private(set) var openQuestionID: Int?

    private var chatID: Int?
    private var nextID = 0
    /// Bumped by New Chat, so an answer still arriving for the old chat changes nothing.
    private var generation = 0
    private var answerTask: Task<Void, Never>?
    private let repository: AIRepository
    private let onUnauthorized: () -> Void

    init(repository: AIRepository, onUnauthorized: @escaping () -> Void) {
        self.repository = repository
        self.onUnauthorized = onUnauthorized
    }

    var canSend: Bool {
        !isAnswering && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isAnswering else { return }
        draft = ""
        append(.mine(text))
        start(AIChatRequest(message: text, chat: chatID))
    }

    /// A tap on one of the open question's options.
    func pick(_ index: Int, in entryID: Int) {
        guard !isAnswering, let chatID, openQuestionID == entryID,
              let position = entries.firstIndex(where: { $0.id == entryID }),
              case let .question(question, _) = entries[position].line,
              question.options.indices.contains(index) else { return }
        entries[position].line = .question(question, picked: index)
        start(AIChatRequest(chat: chatID, pick: index), question: entryID)
    }

    func newChat() {
        generation += 1
        answerTask?.cancel()
        answerTask = nil
        entries = []
        draft = ""
        chatID = nil
        openQuestionID = nil
        isAnswering = false
    }

    /// `question` is the question a tap answers: it opens again if the tap never got through.
    private func start(_ request: AIChatRequest, question: Int? = nil) {
        openQuestionID = nil
        isAnswering = true
        let generation = generation
        answerTask = Task { [weak self] in
            await self?.answer(request, generation: generation, question: question)
        }
    }

    private func answer(_ request: AIChatRequest, generation: Int, question: Int?) async {
        var ended = false
        var heard = false
        do {
            for try await event in repository.chat(request) {
                guard generation == self.generation else { return }
                heard = true
                ended = apply(event) || ended
            }
            guard generation == self.generation else { return }
            if !ended {
                append(.problem("The answer was cut off. Try again."))
            }
        } catch {
            guard generation == self.generation else { return }
            if case APIError.unauthorized = error {
                onUnauthorized()
            } else if !(error is CancellationError) {
                if !heard, let question {
                    reopen(question)
                }
                append(.problem(error.localizedDescription))
            }
        }
        isAnswering = false
    }

    /// The tap failed before the server answered: the question waits for a tap again.
    private func reopen(_ questionID: Int) {
        guard let position = entries.firstIndex(where: { $0.id == questionID }),
              case let .question(question, _) = entries[position].line else { return }
        entries[position].line = .question(question, picked: nil)
        openQuestionID = questionID
    }

    /// Shows one event; returns true once the answer has ended.
    private func apply(_ event: AIChatEvent) -> Bool {
        switch event {
        case let .chat(id):
            chatID = id
        case let .text(piece):
            if let last = entries.indices.last, case let .answer(text) = entries[last].line {
                entries[last].line = .answer(text + piece)
            } else if !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                append(.answer(String(piece.drop(while: \.isWhitespace))))
            }
        case let .step(title):
            if let last = entries.indices.last, case .step = entries[last].line {
                entries[last].line = .step(title)
            } else {
                append(.step(title))
            }
        case let .ask(question):
            append(.question(question, picked: nil))
            openQuestionID = entries.last?.id
        case .done:
            return true
        case let .error(message):
            append(.problem(message))
            return true
        }
        return false
    }

    private func append(_ line: Line) {
        entries.append(Entry(id: nextID, line: line))
        nextID += 1
    }
}

import Foundation

protocol AIRepository {
    /// Sends a message, or a tapped option, and returns the answer's events as they arrive: the chat on a title's page.
    func chat(_ request: AIChatRequest) -> AsyncThrowingStream<AIChatEvent, Error>
    /// The latest exchanges (oldest first) and the page the tab opens on; with `before`, the ones before that exchange. The
    /// opening is for `mediaType` (nil is every type).
    func guideThread(before: Int?, mediaType: String?) async throws -> GuideThread
    /// Sends something said, or a pick from what he offered, and returns his answer's events as they arrive.
    func guide(_ request: GuideRequest) -> AsyncThrowingStream<GuideEvent, Error>
    /// Saves the change waiting on an exchange (`yes`), or drops it. An exchange with nothing waiting answers with itself,
    /// as the server has it, so a second tap, or another phone's, never saves twice.
    func checkGuideTurn(id: Int, yes: Bool) async throws -> GuideTurn
    /// Everything behind a view's "+N", a page at a time.
    func guideTitles(turn: Int, page: Int) async throws -> GuideTitlesPage
}

struct APIAIRepository: AIRepository {
    let client: APIClient

    func chat(_ request: AIChatRequest) -> AsyncThrowingStream<AIChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let bytes = try await client.stream("/ai/chat/", body: request)
                    // Server-sent events: each event is one "data: {...}" line.
                    for try await line in bytes.lines where line.hasPrefix("data:") {
                        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
                        if let event = try AIChatEvent.decode(Data(payload.utf8)) {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func guideThread(before: Int?, mediaType: String?) async throws -> GuideThread {
        var query: [URLQueryItem] = []
        if let before { query.append(URLQueryItem(name: "before", value: String(before))) }
        if let mediaType { query.append(URLQueryItem(name: "media_type", value: mediaType)) }
        return try await client.get("/ai/guide/", query: query, authenticated: true)
    }

    func guide(_ request: GuideRequest) -> AsyncThrowingStream<GuideEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let bytes = try await client.stream("/ai/guide/", body: request)
                    for try await event in GuideEventStream.events(from: bytes.lines) {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func checkGuideTurn(id: Int, yes: Bool) async throws -> GuideTurn {
        struct Body: Encodable {
            let yes: Bool
        }
        struct Answer: Decodable {
            let turn: GuideTurn
        }
        do {
            let answer: Answer = try await client.post("/ai/guide/turns/\(id)/check/", body: Body(yes: yes), authenticated: true)
            return answer.turn
        } catch APIError.httpStatus(409, let body) {
            // Nothing was waiting: the answer carries the exchange as it stands.
            guard let data = body?.data(using: .utf8), let answer = try? JSONDecoder.api.decode(Answer.self, from: data) else {
                throw APIError.httpStatus(409, body)
            }
            return answer.turn
        }
    }

    func guideTitles(turn: Int, page: Int) async throws -> GuideTitlesPage {
        try await client.get(
            "/ai/guide/turns/\(turn)/titles/",
            query: [URLQueryItem(name: "page", value: String(page))],
            authenticated: true
        )
    }
}

/// Reads his answer as server-sent events: each event is one `data: {...}` line.
enum GuideEventStream {
    /// The events in `lines`, in order. A line that isn't an event (a keep-alive comment) is passed over, and so is an
    /// event this build doesn't know or can't read: one odd piece never ends the answer.
    static func events<Lines: AsyncSequence>(from lines: Lines) -> AsyncThrowingStream<GuideEvent, Error>
        where Lines.Element == String
    {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in lines where line.hasPrefix("data:") {
                        let payload = line.dropFirst("data:".count).trimmingCharacters(in: .whitespaces)
                        if let event = try? GuideEvent.decode(Data(payload.utf8)) {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

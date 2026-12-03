import Foundation

protocol AIRepository {
    /// Sends a message, or a tapped option, and returns the answer's events as they arrive.
    func chat(_ request: AIChatRequest) -> AsyncThrowingStream<AIChatEvent, Error>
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
}

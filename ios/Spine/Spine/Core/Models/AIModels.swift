import Foundation

/// A message to the AI chat, or a tapped option answering its question (`POST /ai/chat/`).
struct AIChatRequest: Encodable, Equatable {
    var message: String?
    /// The chat this goes on; nil starts one.
    var chat: Int?
    /// The number of the option tapped, from 0.
    var pick: Int?
}

/// One piece of the chat's answer, as it streams in.
enum AIChatEvent: Equatable {
    /// The chat's id, first: the next message goes on it.
    case chat(id: Int)
    /// Words as they're written.
    case text(String)
    /// A step it's taking, like "Search titles".
    case step(String)
    /// It isn't sure which one: the options to tap.
    case ask(AIQuestion)
    case done
    case error(String)

    /// Reads one event's JSON; nil for a kind this build doesn't know.
    static func decode(_ data: Data) throws -> AIChatEvent? {
        let raw = try JSONDecoder.api.decode(RawEvent.self, from: data)
        switch raw.type {
        case "chat": return raw.id.map { .chat(id: $0) }
        case "text": return .text(raw.text ?? "")
        case "step": return .step(raw.title ?? raw.tool ?? "")
        case "ask": return .ask(AIQuestion(question: raw.question ?? "", options: raw.options ?? []))
        case "done": return .done
        case "error": return .error(raw.message ?? "Something went wrong.")
        default: return nil
        }
    }

    private struct RawEvent: Decodable {
        let type: String
        let id: Int?
        let text: String?
        let tool: String?
        let title: String?
        let question: String?
        let options: [AIOption]?
        let message: String?
    }
}

/// "Which one?", with the titles, episodes or lists that could fit, best guess first.
struct AIQuestion: Equatable {
    let question: String
    let options: [AIOption]
}

/// A title, an episode or a list it might mean, with its picture.
struct AIOption: Decodable, Equatable {
    /// A title's id, like tmdb/movie/603; nil for a list.
    let id: String?
    let listId: Int?
    let title: String?
    let type: String?
    let year: String?
    let season: Int?
    let episode: Int?
    let episodeTitle: String?
    let by: String?
    let status: String?
    /// How many titles a list holds.
    let titles: Int?
    let image: String?

    private enum CodingKeys: String, CodingKey {
        case id, listId, title, type, year, season, episode, episodeTitle, by, status, titles, image
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        listId = try container.decodeIfPresent(Int.self, forKey: .listId)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        // A year comes as a number, or as words from some sources.
        if let number = try? container.decodeIfPresent(Int.self, forKey: .year) {
            year = String(number)
        } else {
            year = try? container.decodeIfPresent(String.self, forKey: .year)
        }
        season = try container.decodeIfPresent(Int.self, forKey: .season)
        episode = try container.decodeIfPresent(Int.self, forKey: .episode)
        episodeTitle = try container.decodeIfPresent(String.self, forKey: .episodeTitle)
        by = try container.decodeIfPresent(String.self, forKey: .by)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        titles = try container.decodeIfPresent(Int.self, forKey: .titles)
        image = try container.decodeIfPresent(String.self, forKey: .image)
    }
}

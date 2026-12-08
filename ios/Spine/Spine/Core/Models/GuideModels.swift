import Foundation

/// One exchange with the guide: what they said, his line, the one thing he holds, and the ready-made replies.
struct GuideTurn: Decodable, Identifiable {
    enum State: String, Decodable {
        case answered
        /// A change waits for the green check; nothing is saved yet.
        case waiting
        case saved
        case dropped

        init(from decoder: Decoder) throws {
            self = try State(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .answered
        }
    }

    /// 0 for the opening page, which isn't saved.
    let id: Int
    var said: String
    var line: String
    var view: GuideOffer?
    var replies: [GuideReply]
    var state: State

    init(
        id: Int, said: String = "", line: String = "", view: GuideOffer? = nil, replies: [GuideReply] = [],
        state: State = .answered
    ) {
        self.id = id
        self.said = said
        self.line = line
        self.view = view
        self.replies = replies
        self.state = state
    }

    private enum CodingKeys: String, CodingKey {
        case id, said, line, view, replies, state
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        said = try container.decodeIfPresent(String.self, forKey: .said) ?? ""
        line = try container.decodeIfPresent(String.self, forKey: .line) ?? ""
        // A view this build can't read leaves his words.
        view = (try? container.decodeIfPresent(GuideOffer.self, forKey: .view)) ?? nil
        replies = (try? container.decodeIfPresent(FeaturedLossyArray<GuideReply>.self, forKey: .replies))?.elements ?? []
        let state = (try? container.decodeIfPresent(State.self, forKey: .state)) ?? .answered
        // A change waits for the green check only while they can see it: the check would save what they can't.
        self.state = state == .waiting && view == nil ? .answered : state
    }
}

/// A ready-made thing to say: tapping it sends its words, or takes the pick, or drops the waiting change.
struct GuideReply: Decodable, Equatable, Hashable {
    let text: String
    var pick: Int? = nil
    var drop: Bool? = nil
}

/// The one thing he holds. Every case is drawn with the app's own pieces.
enum GuideOffer: Decodable {
    /// One to three logs, days of progress or status moves, as the feed draws them.
    case posts([GuidePost])
    /// One title and where they stand on it.
    case title(GuideTitle)
    case titles(GuideTitles)
    case list(GuideList)
    /// Which one? Tapping one picks it.
    case choice([GuideChoice])
    case suggest([GuideSuggestion])

    private enum CodingKeys: String, CodingKey {
        case kind, posts, title, choices, suggestions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "posts": self = .posts(try container.decode([GuidePost].self, forKey: .posts))
        case "title": self = .title(try container.decode(GuideTitle.self, forKey: .title))
        case "titles": self = .titles(try GuideTitles(from: decoder))
        case "list": self = .list(try GuideList(from: decoder))
        case "choice": self = .choice(try container.decode(FeaturedLossyArray<GuideChoice>.self, forKey: .choices).elements)
        case "suggest":
            self = .suggest(try container.decode(FeaturedLossyArray<GuideSuggestion>.self, forKey: .suggestions).elements)
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Unknown view \(kind)")
        }
        // A view with nothing in it is no view: his words stand alone.
        if isEmpty {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "Nothing to show")
        }
    }

    private var isEmpty: Bool {
        switch self {
        case let .posts(posts): posts.isEmpty
        case let .titles(titles): titles.titles.isEmpty
        case let .choice(choices): choices.isEmpty
        case let .suggest(suggestions): suggestions.isEmpty
        case .title, .list: false
        }
    }
}

/// A post as the feed sends it; a change that isn't saved yet has a negative id.
struct GuidePost: Decodable, Identifiable {
    let item: ActivityItem
    let standing: GuideStanding?

    var id: Int { item.id }
}

/// Where the title's bar goes from and to with this change.
struct GuideStanding: Decodable, Equatable {
    let unit: String
    let from: Int?
    let to: Int?
    let total: Int?
    let `where`: String?

    var feedStanding: FeedStanding? {
        MeterUnit(rawValue: unit).map { FeedStanding(unit: $0, from: from, to: to, total: total, whereText: `where`) }
    }
}

/// A title and where they stand on it.
struct GuideTitle: Decodable, Identifiable {
    let media: MediaSummary
    /// "4.5", as the rest of the API sends stars.
    let stars: String?
    let liked: Bool
    /// How many times they've logged it, when more than once.
    let times: Int?
    /// "S2 E4", "p. 212": how far they are.
    let badge: String?
    let standing: GuideStanding?

    var id: String { "\(media.id)" }

    private enum CodingKeys: String, CodingKey {
        case media, stars, liked, times, badge, standing
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        media = try container.decode(MediaSummary.self, forKey: .media)
        stars = try container.decodeIfPresent(String.self, forKey: .stars)
        liked = try container.decodeIfPresent(Bool.self, forKey: .liked) ?? false
        times = try container.decodeIfPresent(Int.self, forKey: .times)
        badge = try container.decodeIfPresent(String.self, forKey: .badge)
        standing = (try? container.decodeIfPresent(GuideStanding.self, forKey: .standing)) ?? nil
    }
}

struct GuideTitles: Decodable {
    let titles: [GuideTitle]
    /// How many there are in all; the rest open behind "+N".
    let total: Int
    /// The wall, for "how many": small posters edge to edge.
    let dense: Bool
    /// Names the page with all of them.
    let heading: String?

    private enum CodingKeys: String, CodingKey {
        case titles, total, dense, heading
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        titles = try container.decode(FeaturedLossyArray<GuideTitle>.self, forKey: .titles).elements
        total = try container.decodeIfPresent(Int.self, forKey: .total) ?? titles.count
        dense = try container.decodeIfPresent(Bool.self, forKey: .dense) ?? false
        heading = try container.decodeIfPresent(String.self, forKey: .heading)
    }
}

struct GuideList: Decodable {
    let list: CustomListSummary
    /// The items that were just added or moved: they get a white ring.
    let ringed: [Int]
    /// The items about to be taken off the list, which the list still holds: the ring, and the poster dimmed.
    let removed: [Int]

    private enum CodingKeys: String, CodingKey {
        case list, ringed, removed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        list = try container.decode(CustomListSummary.self, forKey: .list)
        ringed = try container.decodeIfPresent([Int].self, forKey: .ringed) ?? []
        removed = try container.decodeIfPresent([Int].self, forKey: .removed) ?? []
    }
}

struct GuideChoice: Decodable, Identifiable {
    let pick: Int
    let media: MediaSummary
    /// "2021 · Movie": what tells them apart.
    let label: String

    var id: Int { pick }
}

struct GuideSuggestion: Decodable, Identifiable {
    let media: MediaSummary
    /// "on your planning since march"
    let why: String?

    var id: String { "\(media.id)" }
}

/// Everything behind a `titles` view, a page at a time.
struct GuideTitlesPage: Decodable {
    let count: Int
    let next: Int?
    let results: [GuideTitle]

    init(count: Int, next: Int?, results: [GuideTitle]) {
        self.count = count
        self.next = next
        self.results = results
    }

    private enum CodingKeys: String, CodingKey {
        case count, next, results
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        count = try container.decode(Int.self, forKey: .count)
        next = try container.decodeIfPresent(Int.self, forKey: .next)
        results = try container.decode(FeaturedLossyArray<GuideTitle>.self, forKey: .results).elements
    }
}

/// `GET /ai/guide/`: the latest exchanges, oldest first, and the page the tab opens on.
struct GuideThread: Decodable {
    let turns: [GuideTurn]
    let hasMore: Bool
    let opening: GuideTurn?

    init(turns: [GuideTurn], hasMore: Bool, opening: GuideTurn?) {
        self.turns = turns
        self.hasMore = hasMore
        self.opening = opening
    }

    private enum CodingKeys: String, CodingKey {
        case turns, hasMore, opening
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        turns = try container.decode(FeaturedLossyArray<GuideTurn>.self, forKey: .turns).elements
        hasMore = try container.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        opening = (try? container.decodeIfPresent(GuideTurn.self, forKey: .opening)) ?? nil
    }
}

/// `POST /ai/guide/`: something said, or a pick from what he offered.
struct GuideRequest: Encodable, Equatable {
    var message: String?
    var turn: Int?
    var pick: Int?
    /// Nil is every type.
    var mediaType: String?
}

/// One piece of his answer, as it streams in.
enum GuideEvent {
    case turn(id: Int)
    /// Ready-made replies; with `steer`, they answer what was just said, before he has.
    case replies([GuideReply], steer: Bool)
    case view(GuideOffer?)
    case line(String)
    case done(GuideTurn)
    /// The answer broke off, and what he says of it, as he says everything (`ai/guide/failures.py`).
    case error(String?)

    /// Reads one event's JSON; nil for a kind this build doesn't know.
    static func decode(_ data: Data) throws -> GuideEvent? {
        let raw = try JSONDecoder.api.decode(Raw.self, from: data)
        switch raw.type {
        case "turn": return raw.id.map { .turn(id: $0) }
        case "replies": return .replies(raw.replies ?? [], steer: raw.steer ?? false)
        case "view": return .view(raw.view)
        case "line": return .line(raw.text ?? "")
        case "turn_done": return raw.turn.map { .done($0) }
        case "error": return .error(raw.message)
        default: return nil
        }
    }

    private struct Raw: Decodable {
        let type: String
        let id: Int?
        let text: String?
        let message: String?
        let steer: Bool?
        let replies: [GuideReply]?
        let view: GuideOffer?
        let turn: GuideTurn?

        private enum CodingKeys: String, CodingKey {
            case type, id, text, message, steer, replies, view, turn
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decode(String.self, forKey: .type)
            id = try container.decodeIfPresent(Int.self, forKey: .id)
            text = try container.decodeIfPresent(String.self, forKey: .text)
            message = try container.decodeIfPresent(String.self, forKey: .message)
            steer = try container.decodeIfPresent(Bool.self, forKey: .steer)
            replies = (try? container.decodeIfPresent(FeaturedLossyArray<GuideReply>.self, forKey: .replies))?.elements
            view = (try? container.decodeIfPresent(GuideOffer.self, forKey: .view)) ?? nil
            turn = try container.decodeIfPresent(GuideTurn.self, forKey: .turn)
        }
    }
}

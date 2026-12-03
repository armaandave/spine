import Foundation

struct EmptyResponse: Codable, Equatable {}

struct CompletionProgress: Codable, Equatable, Hashable {
    let completedCount: Int
    let totalCount: Int

    var normalizedCompletedCount: Int {
        min(max(completedCount, 0), max(totalCount, 0))
    }

    var isVisible: Bool {
        totalCount > 0
    }

    var percentage: Int {
        guard totalCount > 0 else { return 0 }
        return Int((Double(normalizedCompletedCount) * 100 / Double(totalCount)).rounded())
    }

    var percentageText: String {
        "\(percentage)%"
    }

    var countText: String {
        "\(normalizedCompletedCount) of \(max(totalCount, 0))"
    }
}

struct PagedResponse<T: Decodable>: Decodable {
    let count: Int
    let next: String?
    let previous: String?
    let results: [T]
    let completion: CompletionProgress?
    /// Present on collection pages requested with a Service filter.
    let streaming: StreamingFilterPageInfo?

    init(
        count: Int,
        next: String?,
        previous: String?,
        results: [T],
        completion: CompletionProgress? = nil,
        streaming: StreamingFilterPageInfo? = nil
    ) {
        self.count = count
        self.next = next
        self.previous = previous
        self.results = results
        self.completion = completion
        self.streaming = streaming
    }
}

struct MediaSearchResponse: Decodable, Equatable {
    let results: [MediaSummary]
    let unavailableMediaTypes: [String]
    /// The types still being searched. A streamed search sends the whole list again as they come in; its last list
    /// has none.
    let pendingMediaTypes: [String]

    init(results: [MediaSummary], unavailableMediaTypes: [String] = [], pendingMediaTypes: [String] = []) {
        self.results = results
        self.unavailableMediaTypes = unavailableMediaTypes
        self.pendingMediaTypes = pendingMediaTypes
    }

    private enum CodingKeys: String, CodingKey {
        case results
        case unavailableMediaTypes
        case pendingMediaTypes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        results = try container.decode([MediaSummary].self, forKey: .results)
        unavailableMediaTypes = try container.decodeIfPresent([String].self, forKey: .unavailableMediaTypes) ?? []
        pendingMediaTypes = try container.decodeIfPresent([String].self, forKey: .pendingMediaTypes) ?? []
    }
}

struct MetaResponse: Decodable {
    let version: String
    let mediaTypes: [String]
    let enabledMediaTypes: [String]?
    let sources: [String: [String]]
    let statusChoices: [String]
    let sourceChoices: [String]
    let dateFormats: [PreferenceChoice]?
    let timeFormats: [PreferenceChoice]?
    let weekStartDays: [PreferenceChoice]?
    let quickWatchDates: [PreferenceChoice]?

    var settingsOptions: SettingsOptions? {
        guard let dateFormats, let timeFormats, let weekStartDays, let quickWatchDates else {
            return nil
        }
        return SettingsOptions(
            dateFormats: dateFormats,
            timeFormats: timeFormats,
            weekStartDays: weekStartDays,
            quickWatchDates: quickWatchDates
        )
    }
}

enum APIConstants {
    nonisolated static let allMedia = "all"
    // ponytail: boardgame removed from fallback list; add back if board games return
    static let fallbackMediaTypes = ["movie", "tv", "anime", "manga", "game", "book", "comic", "music"]

    /// A type picker's types: those the user has on, always in the same order, so a picker
    /// built from a saved list matches the one the server sends later.
    static func pickerMediaTypes(enabled: [String]) -> [String] {
        // A type the app doesn't list yet goes last rather than missing.
        let unlisted = enabled.filter { !fallbackMediaTypes.contains($0) && !["season", "episode"].contains($0) }
        let types = fallbackMediaTypes.filter(enabled.contains) + unlisted
        return types.isEmpty ? fallbackMediaTypes : types
    }

    static let statusChoices = ["Completed", "In progress", "Planning", "Paused", "Dropped"]
    static let visibilityChoices = ["public", "followers", "private"]
}

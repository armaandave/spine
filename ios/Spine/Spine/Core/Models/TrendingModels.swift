import Foundation

/// The day's worldwide Trending (`GET /trending/`): the same biggest titles for everyone, without the types you turned
/// off, at most 10. Empty before the server's first day, or from a server without the list.
nonisolated struct WorldTrendingResponse: Decodable, Hashable {
    /// "2026-12-02".
    let day: String?
    let results: [MediaSummary]
}

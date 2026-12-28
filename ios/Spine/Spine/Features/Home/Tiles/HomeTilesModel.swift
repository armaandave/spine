import Foundation
import Observation

/// One poster in a tile: an In progress title or a Trending one. `id` is the title's own id, which is what focus is
/// kept by.
struct TilePoster: Identifiable, Equatable {
    let id: String
    let media: MediaSummary
    /// How far through it you are, in the pill at its foot, as on Profile's In progress posters (SW-703). A Trending
    /// poster has none.
    var badge: String?

    /// What VoiceOver calls it: "Severance, 47%".
    var spokenTitle: String {
        [media.displayTitle, badge].compactMap { $0 }.joined(separator: ", ")
    }
}

extension LibraryItem {
    /// The one place that decides which poster an In progress title shows: a show on a Continue Watching row shows the
    /// poster of the season it is on (the server's `season_poster_url` for its up-next episode); everything else shows
    /// the title's own. The fan, the carousel, the glow, the panel's tint and the posters' prefetch all read this, so
    /// they cannot disagree. Only the poster changes: the ref (so taps, ids and titles), the name and the rest stay the
    /// show's. The show's palette and accent describe a different picture, so they are dropped; the season's own accent
    /// (nil when the server could not vouch for one) takes their place.
    var inProgressMedia: MediaSummary {
        guard media.ref.mediaType == "tv", let next = tracking.tv?.upNext,
              let url = next.seasonPosterUrl, !url.isEmpty else { return media }
        var shown = MediaSummary(
            ref: media.ref,
            title: media.title,
            preferredTitle: media.preferredTitle,
            relation: media.relation,
            contentRating: media.contentRating,
            subtitle: media.subtitle,
            overview: media.overview,
            imageUrl: media.imageUrl,
            posterUrl: media.posterUrl,
            customPosterUrl: url,
            backdropUrl: media.backdropUrl,
            customBackdropUrl: media.customBackdropUrl,
            posterOrientation: media.posterOrientation,
            posterAccentColor: next.seasonPosterAccentColor,
            logoUrl: media.logoUrl,
            logoWidth: media.logoWidth,
            logoHeight: media.logoHeight,
            logoAspectRatio: media.logoAspectRatio,
            releaseDate: media.releaseDate,
            genres: media.genres,
            languages: media.languages,
            roles: media.roles,
            creditRoles: media.creditRoles,
            defaultSource: media.defaultSource,
            position: media.position,
            note: media.note,
            userState: media.userState,
            showTitle: media.showTitle,
            episodeTitle: media.episodeTitle
        )
        shown.posterPalette = nil
        return shown
    }
}

/// What a closed tile shows.
enum TileFace: Equatable {
    /// The first load is still on its way.
    case loading
    /// Titles to show; the tile opens.
    case items
    /// Nothing to show, with a way to get something: the whole tile is that button.
    case offer(String)
    /// Nothing to show and nothing to do; the line goes where the count would.
    case message(String)
}

/// The data the tiles show, written by `HomeViewModel` and read only inside the tiles' own views, so a change here
/// redraws the tiles and never the page. Every property is plain data: the model decides nothing.
@MainActor
@Observable
final class HomeTilesModel {
    // MARK: In progress

    /// The viewer's In progress rail, as loaded (ten at most).
    var inProgress: [LibraryItem] = []
    var isLoadingInProgress = false
    var inProgressError: String?
    /// What was done today per title (`HomeTodayStore.titleKey`).
    var todayParts: [String: TodayPart] = [:]
    /// Where each In progress title stood when the rail loaded, in its tile unit, by item id. Gains since then are lit.
    var baselines: [String: Double] = [:]
    /// Each show's current season once read, by item id: a show's panel counts its season.
    var seasons: [String: TileSeason] = [:]
    /// Item ids with a quick action on its way: their main button waits.
    var busyItemIDs: Set<String> = []

    // MARK: Trending

    var trending: [TrendingTitle] = []
    /// "This week", "Lately" or "Popular".
    var trendingSubtitle = "Popular"
    var isLoadingTrending = false
    /// The viewer follows nobody, so an empty Trending can offer to find people.
    var followsNobody = false
    /// The viewer's state for the focused Trending title and its neighbors, which the panel's rail is made from.
    var railStore: TrendingRailStore?

    // MARK: Showing

    /// The tiles whose posters have been shown. A tile whose titles have just arrived keeps its loading look until its
    /// fan's posters and its art are in the image cache, then shows them all at once (`TileReveal`).
    var revealed: Set<HomeTileID> = []

    // MARK: Posters

    var inProgressPosters: [TilePoster] {
        inProgress.prefix(TileGeometry.maxPosters).map {
            TilePoster(id: $0.id, media: $0.inProgressMedia, badge: InProgressPosterBadge.text(for: $0))
        }
    }

    var trendingPosters: [TilePoster] {
        trending.prefix(TileGeometry.maxPosters).map { TilePoster(id: $0.id, media: $0.media) }
    }

    func posters(for tile: HomeTileID) -> [TilePoster] {
        switch tile {
        case .inProgress: inProgressPosters
        case .trending: trendingPosters
        }
    }

    func ids(for tile: HomeTileID) -> [String] {
        posters(for: tile).map(\.id)
    }

    func media(for tile: HomeTileID, id: String) -> MediaSummary? {
        posters(for: tile).first { $0.id == id }?.media
    }

    func item(id: String) -> LibraryItem? {
        inProgress.first { $0.id == id }
    }

    func trendingTitle(id: String) -> TrendingTitle? {
        trending.first { $0.id == id }
    }

    // MARK: Faces

    func face(for tile: HomeTileID) -> TileFace {
        switch tile {
        case .inProgress:
            if !inProgress.isEmpty { return .items }
            if isLoadingInProgress { return .loading }
            if inProgressError != nil { return .message("Couldn\u{2019}t load") }
            return .offer("Find something")
        case .trending:
            if !trending.isEmpty { return .items }
            if isLoadingTrending { return .loading }
            return followsNobody ? .offer("Find people") : .message("Nothing yet")
        }
    }

    /// What the closed tile shows now: its titles once they have been revealed, the loading look until then.
    func shownFace(for tile: HomeTileID) -> TileFace {
        let face = face(for: tile)
        return face == .items && !revealed.contains(tile) ? .loading : face
    }

    /// The closed tile's second line: the count, or the empty state's words.
    func subtitle(for tile: HomeTileID) -> String {
        switch face(for: tile) {
        case .items:
            switch tile {
            case .inProgress: InProgressTilePresenter.subtitle(count: inProgressPosters.count)
            case .trending: trendingSubtitle
            }
        case .loading:
            ""
        case let .offer(words), let .message(words):
            words
        }
    }

    /// "Open In progress, 5 titles": a closed tile's VoiceOver label.
    func openLabel(for tile: HomeTileID) -> String {
        let count = posters(for: tile).count
        let titles = InProgressTilePresenter.subtitle(count: count)
        switch tile {
        case .inProgress: return "Open \(tile.title), \(titles)"
        case .trending: return "Open \(tile.title), \(titles), \(trendingSubtitle)"
        }
    }

    // MARK: Panels

    /// The In progress panel's words, meter and buttons for `item`.
    func detail(for item: LibraryItem) -> TileDetailModel {
        InProgressTilePresenter.detail(
            for: item,
            today: todayParts[HomeTodayStore.titleKey(for: item.media.ref)],
            baseline: baselines[item.id],
            season: seasons[item.id]
        )
    }

    func trendingDetail(for title: TrendingTitle) -> TrendingTileDetail {
        TrendingTileModel.detail(for: title)
    }

    /// The titles beside `title` in the carousel, next first, to have the rail's state ready for.
    func trendingNeighbors(of title: TrendingTitle) -> [TrendingTitle] {
        let shown = Array(trending.prefix(TileGeometry.maxPosters))
        guard let index = shown.firstIndex(where: { $0.id == title.id }) else { return [] }
        return [index + 1, index - 1].filter { shown.indices.contains($0) }.map { shown[$0] }
    }
}

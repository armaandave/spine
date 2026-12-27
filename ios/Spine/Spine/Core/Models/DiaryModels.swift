import Foundation

struct DiaryEntry: Codable, Identifiable {
    let id: Int
    let user: UserSummary
    let media: DiaryMedia
    let consumedAt: String?
    let rating: String?
    let reviewTitle: String?
    let review: String?
    let containsSpoilers: Bool
    let liked: Bool
    let isRewatch: Bool
    let isTrueReread: Bool?
    let bookJourneyId: Int?
    var gamePlaythroughId: Int? = nil
    var totalMinutes: Int? = nil
    /// Rounded down to a whole number, for builds that read only those.
    var percentage: Int? = nil
    var percentageExact: Decimal? = nil
    var completion: Decimal? { percentageExact ?? percentage.map { Decimal($0) } }
    var isTrueReplay: Bool? = nil
    let tags: [String]
    /// The log's favorite song (album logs) or episode (show and season logs).
    var favorite: LogFavorite? = nil
    let visibility: String
    let likeCount: Int
    var commentCount: Int? = nil
    /// The log's own page only: whether someone else may share it (a public log on a public account). Nil elsewhere
    /// and from servers before sharing; the owner can always share their own.
    var canShare: Bool? = nil
    /// The log's own page only: its share link once someone has shared it, so an edit sends a new card.
    var shareUrl: String? = nil
    let viewerHasLiked: Bool
    let createdAt: String?
    let updatedAt: String?
    /// The owner's view of a TV log: its level, coverage and what deleting it unmarks (TV-406). Nil for others.
    var tvLog: TVLogInfo? = nil
    /// A TV log's create and update responses add the write envelope keys (plan section 2.3.7): `tv` scoped to the
    /// page the log was saved from, and the log target's own `season` and `episode`.
    var tv: TVShowState? = nil
    var season: TVSeasonState? = nil
    var episode: TVEpisodeState? = nil
    var seasonEpisodes: [TVEpisodeState]? = nil
    var finished: TVFinished? = nil
    var earlierUnwatched: TVEarlierUnwatched? = nil
    /// The owner's view of an anime log: what deleting it unmarks (TV-406). Nil for others.
    var animeLog: TVLogInfo? = nil
    /// An anime log's create and update responses add the title's state and rows (AN-400).
    @LossyAnimeValue var anime: AnimeState? = nil
    @LossyAnimeValue var rows: AnimeRows? = nil

    /// What deleting this log unmarks, for a TV or an anime log.
    var trackedLog: TVLogInfo? { tvLog ?? animeLog }
}

/// A log's favorite: a song from the album's tracklist, or an episode of the show or season.
struct LogFavorite: Codable, Hashable {
    let kind: Kind
    let title: String
    /// Songs: the tracklist's recording ID and the song's number on the album.
    var id: String? = nil
    var number: String? = nil
    var seasonNumber: Int? = nil
    var episodeNumber: Int? = nil

    enum Kind: String, Codable {
        case song
        case episode

        /// "Favorite song" or "Favorite episode".
        var label: String {
            self == .song ? "Favorite song" : "Favorite episode"
        }
    }

    static func song(_ track: MusicTrack) -> LogFavorite {
        LogFavorite(kind: .song, title: track.title, id: track.recording.recordingMbid, number: track.number)
    }

    /// TMDB sometimes has no name for an episode yet.
    static func episode(_ episode: EpisodeSummary, seasonNumber: Int) -> LogFavorite {
        LogFavorite(
            kind: .episode,
            title: episode.title.isEmpty ? "Episode \(episode.episodeNumber)" : episode.title,
            seasonNumber: seasonNumber,
            episodeNumber: episode.episodeNumber
        )
    }

    /// A favorite episode can give away a log marked as spoilers, so it's blurred with the review. A song can't.
    var canSpoil: Bool { kind == .episode }

    /// The favorite song in its album's tracklist. Nil for an episode, an album that sent no songs, and a favorite
    /// saved before its album moved from MusicBrainz, whose ID is an old recording ID.
    func recording(in detail: MediaDetail?) -> MusicRecording? {
        guard kind == .song, let id, let media = detail?.music?.representativeRelease?.media else { return nil }
        return media.lazy.flatMap(\.tracks).first { $0.recording.recordingMbid == id }?.recording
    }

    /// An episode's "S1 E4". A song shows only its name.
    var numberLabel: String? {
        guard kind == .episode, let seasonNumber, let episodeNumber else { return nil }
        return "S\(seasonNumber) E\(episodeNumber)"
    }

    /// The same song or episode, whatever its stored title. A deluxe album can list one recording twice, so a song
    /// is also its place on the album.
    func matches(_ other: LogFavorite?) -> Bool {
        guard let other, kind == other.kind else { return false }
        return kind == .song
            ? id == other.id && number == other.number
            : seasonNumber == other.seasonNumber && episodeNumber == other.episodeNumber
    }
}

struct DiaryMedia: Codable {
    let ref: MediaRef
    let title: String
    let imageUrl: String?
    let posterUrl: String?
    let customPosterUrl: String?
    let posterOrientation: PosterOrientation?
    /// The show's title for season and episode logs (TV-702).
    var showTitle: String? = nil
    /// An episode log's episode title from the stored listing; nil when unknown (TV-702).
    var episodeTitle: String? = nil
    /// Your own state for the title, whoever's log this is; nil when it isn't in your library or an older server
    /// didn't send it.
    var userState: UserMediaState? = nil

    var displayPosterURL: String? {
        customPosterUrl ?? posterUrl ?? imageUrl
    }

    var displayTitle: String {
        ref.displayTitle(title)
    }

    /// The title as a summary, for its poster's hold menu.
    var summary: MediaSummary {
        MediaSummary(
            ref: ref,
            title: title,
            imageUrl: imageUrl,
            posterUrl: posterUrl,
            customPosterUrl: customPosterUrl,
            posterOrientation: posterOrientation,
            userState: userState
        )
    }

    enum CodingKeys: String, CodingKey {
        case ref
        case title
        case imageUrl
        case posterUrl
        case customPosterUrl
        case posterOrientation
        case showTitle
        case episodeTitle
        case userState
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let imageUrl = try container.decodeIfPresent(String.self, forKey: .imageUrl)
        ref = try container.decode(MediaRef.self, forKey: .ref)
        title = try container.decode(String.self, forKey: .title)
        self.imageUrl = imageUrl
        posterUrl = try container.decodeIfPresent(String.self, forKey: .posterUrl) ?? imageUrl
        customPosterUrl = try container.decodeIfPresent(String.self, forKey: .customPosterUrl)
        posterOrientation = try container.decodeIfPresent(PosterOrientation.self, forKey: .posterOrientation)
        showTitle = try container.decodeIfPresent(String.self, forKey: .showTitle)
        episodeTitle = try container.decodeIfPresent(String.self, forKey: .episodeTitle)
        userState = try? container.decodeIfPresent(UserMediaState.self, forKey: .userState)
    }
}

struct DiaryEntryWriteRequest: Encodable {
    let ref: MediaRef
    let consumedAt: Date?
    let rating: Decimal?
    let review: String
    let reviewTitle: String
    let liked: Bool
    let isRewatch: Bool
    let autoMarkConsumed: Bool
    let containsSpoilers: Bool
    let visibility: String
    let tags: [String]
    let journeyId: Int?
    let mutationId: UUID?
    var favorite: LogFavorite?
    /// False leaves `is_rewatch` out, so the server's TV-404 default applies (a TV log whose default hasn't loaded).
    var includesIsRewatch = true
    /// A TV log saved from a season or episode page names that page, so the response's `tv` carries the page's
    /// state and composer (TV-404, TV-705).
    var pageSeasonNumber: Int?
    var pageEpisodeNumber: Int?

    init(
        ref: MediaRef,
        consumedAt: Date?,
        rating: Decimal?,
        review: String,
        reviewTitle: String,
        liked: Bool,
        isRewatch: Bool,
        autoMarkConsumed: Bool,
        containsSpoilers: Bool,
        visibility: String,
        tags: [String],
        journeyId: Int? = nil,
        mutationId: UUID? = nil
    ) {
        self.ref = ref
        self.consumedAt = consumedAt
        self.rating = rating
        self.review = review
        self.reviewTitle = reviewTitle
        self.liked = liked
        self.isRewatch = isRewatch
        self.autoMarkConsumed = autoMarkConsumed
        self.containsSpoilers = containsSpoilers
        self.visibility = visibility
        self.tags = tags
        self.journeyId = journeyId
        self.mutationId = mutationId
    }

    enum CodingKeys: String, CodingKey {
        case ref
        case consumedAt
        case rating
        case review
        case reviewTitle
        case liked
        case isRewatch
        case autoMarkConsumed
        case containsSpoilers
        case visibility
        case tags
        case journeyId
        case mutationId
        case favorite
        case pageSeasonNumber
        case pageEpisodeNumber
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ref, forKey: .ref)
        if let consumedAt {
            // TV logs are calendar dates too (TV-407); installed builds' datetimes are converted by the server.
            if ref.usesCalendarLogDate {
                try container.encode(CalendarDateCodec.string(from: consumedAt), forKey: .consumedAt)
            } else {
                try container.encode(consumedAt, forKey: .consumedAt)
            }
        }
        try container.encodeIfPresent(rating, forKey: .rating)
        try container.encode(review, forKey: .review)
        try container.encode(reviewTitle, forKey: .reviewTitle)
        try container.encode(liked, forKey: .liked)
        if includesIsRewatch {
            try container.encode(isRewatch, forKey: .isRewatch)
        }
        try container.encode(autoMarkConsumed, forKey: .autoMarkConsumed)
        try container.encode(containsSpoilers, forKey: .containsSpoilers)
        try container.encode(visibility, forKey: .visibility)
        try container.encode(tags, forKey: .tags)
        try container.encodeIfPresent(journeyId, forKey: .journeyId)
        try container.encodeIfPresent(mutationId, forKey: .mutationId)
        try container.encodeIfPresent(favorite, forKey: .favorite)
        try container.encodeIfPresent(pageSeasonNumber, forKey: .pageSeasonNumber)
        try container.encodeIfPresent(pageEpisodeNumber, forKey: .pageEpisodeNumber)
    }
}

struct DiaryEntryUpdateRequest: Encodable {
    let consumedAt: Date?
    let rating: Decimal?
    let review: String?
    let reviewTitle: String?
    let tags: [String]?
    let liked: Bool?
    let isRewatch: Bool?
    let containsSpoilers: Bool?
    let visibility: String?
    let calendarDateOnly: Bool
    let includesRating: Bool
    let totalMinutes: Int?
    let percentage: Decimal?
    let includesMinutes: Bool
    let includesPercentage: Bool
    /// Sent only when `includesFavorite`, so nil clears it.
    var favorite: LogFavorite?
    var includesFavorite = false

    init(
        consumedAt: Date?,
        rating: Decimal?,
        review: String?,
        reviewTitle: String?,
        tags: [String]?,
        liked: Bool?,
        isRewatch: Bool?,
        containsSpoilers: Bool?,
        visibility: String?,
        calendarDateOnly: Bool = false,
        includesRating: Bool = false,
        totalMinutes: Int? = nil,
        percentage: Decimal? = nil,
        includesMinutes: Bool = false,
        includesPercentage: Bool = false
    ) {
        self.consumedAt = consumedAt
        self.rating = rating
        self.review = review
        self.reviewTitle = reviewTitle
        self.tags = tags
        self.liked = liked
        self.isRewatch = isRewatch
        self.containsSpoilers = containsSpoilers
        self.visibility = visibility
        self.calendarDateOnly = calendarDateOnly
        self.includesRating = includesRating || rating != nil
        self.totalMinutes = totalMinutes
        self.percentage = percentage
        self.includesMinutes = includesMinutes
        self.includesPercentage = includesPercentage
    }

    enum CodingKeys: String, CodingKey {
        case consumedAt
        case rating
        case review
        case reviewTitle
        case tags
        case liked
        case isRewatch
        case containsSpoilers
        case visibility
        case totalMinutes
        case percentage
        case favorite
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let consumedAt {
            if calendarDateOnly {
                try container.encode(CalendarDateCodec.string(from: consumedAt), forKey: .consumedAt)
            } else {
                try container.encode(consumedAt, forKey: .consumedAt)
            }
        }
        if includesRating {
            try container.encode(rating, forKey: .rating)
        }
        try container.encodeIfPresent(review, forKey: .review)
        try container.encodeIfPresent(reviewTitle, forKey: .reviewTitle)
        try container.encodeIfPresent(tags, forKey: .tags)
        try container.encodeIfPresent(liked, forKey: .liked)
        try container.encodeIfPresent(isRewatch, forKey: .isRewatch)
        try container.encodeIfPresent(containsSpoilers, forKey: .containsSpoilers)
        try container.encodeIfPresent(visibility, forKey: .visibility)
        if includesMinutes { try container.encode(totalMinutes, forKey: .totalMinutes) }
        if includesPercentage { try container.encode(percentage, forKey: .percentage) }
        if includesFavorite { try container.encode(favorite, forKey: .favorite) }
    }
}

/// The day a log opens on. A movie, episode or album finished in the small hours belongs to the day it started:
/// logged before 6 AM, it takes the day before when its length reaches back past midnight. With no length it stays
/// today, and the log screen can always change the date.
nonisolated enum LogStartDay {
    private static let cutoffHour = 6

    static func date(lengthMinutes: Int?, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> Date {
        guard
            let lengthMinutes, lengthMinutes > 0,
            calendar.component(.hour, from: now) < cutoffHour,
            let started = calendar.date(byAdding: .minute, value: -lengthMinutes, to: now),
            started < calendar.startOfDay(for: now),
            let yesterday = calendar.date(byAdding: .day, value: -1, to: now)
        else { return now }
        return yesterday
    }

    /// Minutes from the text the API sends: "2h 7m", "48m", "58 min", "120". Nil when there's no usable length.
    static func minutes(runtime: String?) -> Int? {
        guard let text = runtime?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let hours = amount(in: text, unit: "h")
        let minutes = amount(in: text, unit: "m")
        let total = hours == nil && minutes == nil ? Double(text) : (hours ?? 0) * 60 + (minutes ?? 0)
        guard let total, let rounded = Int(exactly: total.rounded()), rounded > 0 else { return nil }
        return rounded
    }

    private static func amount(in text: String, unit: String) -> Double? {
        guard let match = text.range(of: #"\d+(\.\d+)?\s*"# + unit, options: .regularExpression) else { return nil }
        return Double(text[match].dropLast(unit.count).trimmingCharacters(in: .whitespaces))
    }
}

enum CalendarDateCodec {
    static func string(from date: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(from value: String?, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        guard let value else { return nil }
        let parts = value.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return ISO8601DateFormatter().date(from: value) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func isFuture(_ date: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> Bool {
        calendar.startOfDay(for: date) > calendar.startOfDay(for: now)
    }
}

struct DiaryTagSuggestion: Codable, Hashable {
    let name: String
    let usageCount: Int
    /// The titles of the tag's newest logs, newest first (up to three), when asked for: the Tags page's poster stack.
    var media: [MediaSummary]? = nil
    /// The media types of all the tag's logs, sent with `media`: one type's icon, or the globe for a mix.
    var mediaTypes: [String]? = nil
}

struct DiaryTagSuggestionsResponse: Codable {
    let results: [DiaryTagSuggestion]
}

struct ActivityItem: Codable, Identifiable {
    let id: Int
    let type: String
    let createdAt: String?
    /// The log's date, which orders activity; older servers don't send it.
    let consumedAt: String?
    let actor: UserSummary
    let media: MediaSummary?
    let person: ActivityPersonSnapshot?
    let object: ActivityObject
    /// Whether the viewer liked this post, and how many people did. Older servers don't send them.
    var viewer: ActivityViewer? = nil
    var likeCount: Int? = nil
    var commentCount: Int? = nil
    /// A log's review, which older servers don't send either.
    var reviewTitle: String? = nil
    var review: String? = nil
    var containsSpoilers: Bool? = nil

    init(
        id: Int,
        type: String,
        createdAt: String?,
        consumedAt: String? = nil,
        actor: UserSummary,
        media: MediaSummary?,
        person: ActivityPersonSnapshot? = nil,
        object: ActivityObject
    ) {
        self.id = id
        self.type = type
        self.createdAt = createdAt
        self.consumedAt = consumedAt
        self.actor = actor
        self.media = media
        self.person = person
        self.object = object
    }
}

struct ActivityViewer: Codable {
    var hasLiked: Bool
    /// A day's progress page tells its owner what can be done to it (activity contract, AC-9): Edit, a trash, and
    /// what Edit changes. An admin's page has `canDelete` only. Older servers, lists and feeds send none of them.
    var canEdit: Bool? = nil
    var canDelete: Bool? = nil
    var edit: ProgressEdit? = nil
    /// The same for a save's note (AC-11), which can change after its number no longer can.
    var canEditNote: Bool? = nil
    var canDeleteNote: Bool? = nil
}

struct ActivityPersonSnapshot: Codable, Hashable {
    let source: String
    let id: String
    let name: String
    let profileUrl: String?
    let knownForDepartment: String?

    var ref: PersonRef {
        PersonRef(source: source, id: id)
    }
}

struct ActivityObject: Codable {
    let type: String
    let id: Int
    let previous: ProgressState?
    let current: ProgressState?
    let rating: String?
    let liked: Bool?
    let name: String?
    /// A log that was a rewatch or reread; older servers don't send it.
    var isRewatch: Bool? = nil
    /// A day's progress, whole ("watched 4 episodes") and short ("4 episodes").
    var summary: String? = nil
    var label: String? = nil
    /// Phase 4 (activity contract, wire shape). A number in the tab's unit (minutes on TV, anime, games, movies and
    /// albums, else pages, chapters or issues), its unit, the status moves of a day ("paused", "stopped",
    /// "picked_back_up"), a percent told with no length, and the time beside the words ("2h 15m"). Older servers
    /// send none of them.
    var amount: Double? = nil
    var unit: String? = nil
    var moves: [String]? = nil
    var percent: Double? = nil
    var timeLabel: String? = nil
    /// Where a book, manga, comic or game day ended, by unit ("pages", "percent", "chapters", "issues", "minutes"):
    /// a log that finished the read later took the rest, so this can be short of where the person stands now.
    /// Older servers don't send it.
    var place: [String: Double]? = nil
    /// A log's bar (AC-10): the unit, where the read stood before the log, where the log ended, and the length. Nil for
    /// a log with no length to draw (a film, an album, an episode, a game's hours alone) and from older servers.
    var bar: LogBar? = nil
    /// A day of Planning adds (AC-8): how many titles, and the one type they share. Only a request that asks with
    /// `include=planning` gets such a row.
    var count: Int? = nil
    var mediaType: String? = nil
    /// The Planning row's titles by name, oldest add first, shown under its count.
    var titles: [String]? = nil
    /// Its first titles' posters (three at most), fanned out on the row as a series card's are.
    var posters: [String]? = nil
    /// What the person wrote with this save (AC-11), empty on a silent day; lists send none, and older servers neither.
    var note: String? = nil
    /// Whether the row has a note: a list says so and leaves the words out.
    var hasNote: Bool? = nil
    var containsSpoilers: Bool? = nil
}

/// A log's bar on the wire: `unit` is "pages", "percent", "chapters", "issues" or "episodes"; the log lit `from` to `to`
/// of `total`.
struct LogBar: Codable, Equatable {
    let unit: String
    let from: Double
    let to: Double
    let total: Double
}

struct ActivityCursorResponse: Codable {
    let nextCursor: String?
    let previousCursor: String?
    let results: [ActivityItem]
    /// A list opened from a number: the number in words, the type's total and what the number includes with no
    /// date. Older servers, logged-out callers and plain lists send none of them.
    var topLine: String? = nil
    var total: ActivityListTotal? = nil
    var undated: ActivityUndated? = nil
}

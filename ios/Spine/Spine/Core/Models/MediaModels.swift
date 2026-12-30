import Foundation

nonisolated struct MediaRef: Codable, Hashable, Identifiable {
    let itemId: Int?
    let source: String
    let mediaType: String
    let mediaId: String
    let seasonNumber: Int?
    let episodeNumber: Int?

    var id: String {
        [
            source,
            mediaType,
            mediaId,
            seasonNumber.map(String.init) ?? "_",
            episodeNumber.map(String.init) ?? "_",
        ].joined(separator: ":")
    }

    /// "Show S2" for a season; Season 0 reads "Show Specials" (TV-004).
    func displayTitle(_ title: String) -> String {
        guard mediaType == "season", let seasonNumber else { return title }
        return seasonNumber == 0 ? "\(title) Specials" : "\(title) S\(seasonNumber)"
    }

    var isEpisode: Bool {
        mediaType == "episode"
    }

    var isSingleWeight: Bool {
        mediaType == "movie" || mediaType == "music"
    }

    var usesCalendarConsumptionDate: Bool {
        isSingleWeight || ["book", "game"].contains(mediaType)
    }

    /// Logs dated by calendar day: the single-weight, book and game types, plus TV, anime, manga and comic logs (TV-407,
    /// MC-000). Separate from `usesCalendarConsumptionDate`, which also hides the per-entry visibility picker that
    /// these keep (AC-5).
    var usesCalendarLogDate: Bool {
        usesCalendarConsumptionDate || isTVFamily || isAnime || isSeries
    }

    /// A manga or a comic: a book counted in chapters or issues (MC-000).
    var isSeries: Bool {
        ["manga", "comic"].contains(mediaType)
    }

    /// Tracked the way a book is: the five shelves, the + menu, reading attempts and the progress sheet.
    var readsLikeBook: Bool {
        mediaType == "book" || isSeries
    }

    var isTVFamily: Bool {
        ["tv", "season", "episode"].contains(mediaType)
    }

    /// One MAL title, which works like one TV season with no show around it (AN-000).
    var isAnime: Bool {
        mediaType == "anime"
    }

    var episodeCode: String? {
        guard isEpisode, let seasonNumber, let episodeNumber else { return nil }
        return String(format: "S%02dE%02d", seasonNumber, episodeNumber)
    }

    var parentTVRef: MediaRef? {
        guard mediaType == "season" || isEpisode else { return nil }
        return MediaRef(
            itemId: nil,
            source: source,
            mediaType: "tv",
            mediaId: mediaId,
            seasonNumber: nil,
            episodeNumber: nil
        )
    }

    var parentSeasonRef: MediaRef? {
        guard isEpisode, let seasonNumber else { return nil }
        return MediaRef(
            itemId: nil,
            source: source,
            mediaType: "season",
            mediaId: mediaId,
            seasonNumber: seasonNumber,
            episodeNumber: nil
        )
    }

    var repeatLabel: String {
        switch mediaType {
        case "book", "manga", "comic":
            "Reread"
        case "game", "boardgame":
            "Replay"
        case "music":
            "Relisten"
        default:
            "Rewatch"
        }
    }

    var consumedDateLabel: String {
        switch mediaType {
        case "music": "Date listened"
        case "movie": "Date watched"
        case "game": "Completion date"
        default: "Date"
        }
    }

    /// A status in the words every type shares: Planning, Paused, Dropped and Completed. Only In progress takes the
    /// type's own word.
    func trackingStatusLabel(_ status: String) -> String {
        status.caseInsensitiveCompare("In progress") == .orderedSame ? inProgressWord : status
    }

    /// In progress, in this type's words: Watching, Reading, Playing or Listening.
    var inProgressWord: String { Self.inProgressWord(mediaType: mediaType) }

    static func inProgressWord(mediaType: String) -> String {
        switch mediaType {
        case "game": "Playing"
        case "book", "manga", "comic": "Reading"
        case "music": "Listening"
        default: "Watching"
        }
    }

    func episodeRef(episodeNumber: Int, itemId: Int? = nil) -> MediaRef? {
        guard mediaType == "season", let seasonNumber else { return nil }
        return MediaRef(
            itemId: itemId,
            source: source,
            mediaType: "episode",
            mediaId: mediaId,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber
        )
    }
}

struct MediaBrowsingContext: Hashable {
    let refs: [MediaRef]
    let selectedID: MediaRef.ID

    init(refs: [MediaRef], selected: MediaRef) {
        var seen = Set<MediaRef.ID>()
        var uniqueRefs = refs.filter { seen.insert($0.id).inserted }
        if !seen.contains(selected.id) {
            uniqueRefs.append(selected)
        }
        self.refs = uniqueRefs
        selectedID = selected.id
    }
}

struct MediaBrowsingSelection: Hashable, Identifiable {
    let ref: MediaRef
    let context: MediaBrowsingContext

    var id: MediaRef.ID { ref.id }

    init(ref: MediaRef, within refs: [MediaRef]) {
        self.ref = ref
        context = MediaBrowsingContext(refs: refs, selected: ref)
    }
}

nonisolated struct MediaSummary: Codable, Identifiable, Hashable {
    let ref: MediaRef
    let title: String
    let preferredTitle: String?
    let relation: String?
    /// Apple Music albums: "explicit" or "clean".
    let contentRating: String?
    let subtitle: String?
    let overview: String?
    let imageUrl: String?
    let posterUrl: String?
    let customPosterUrl: String?
    let backdropUrl: String?
    let customBackdropUrl: String?
    let posterOrientation: PosterOrientation?
    let posterAspectRatio: Double?
    let posterWidth: Int?
    let posterHeight: Int?
    let posterAccentColor: String?
    let logoUrl: String?
    let logoWidth: Int?
    let logoHeight: Int?
    let logoAspectRatio: Double?
    let releaseDate: String?
    let genres: [String]
    let languages: [String]
    let roles: [String]
    let creditRoles: [String]
    let defaultSource: String?
    let position: Int?
    /// Featured lists only: the entry's note ("Winner · Best Picture", "▲2 · $12.4M").
    let note: String?
    var userState: UserMediaState?
    /// A season or episode row on the Activity list: the show's title, and an episode's own title (TV-702). Only a
    /// list opened from a number sends them.
    var showTitle: String? = nil
    var episodeTitle: String? = nil
    /// The shown poster's biggest colors by share of its pixels; nil until the server has counted them (or sends them
    /// on this payload at all).
    var posterPalette: [PosterSwatch]? = nil
    /// Search results only: the people you follow who've done something with the title. Nil when none have.
    var friends: MediaFriendsSummary? = nil
    /// Search results only: who made it, in credit order: a movie's directors, a show's networks, an anime's or a
    /// game's studios, a book's or a manga's authors, a comic's publisher, an album's artist (one name).
    var madeBy: [String]? = nil
    /// Search results only: the year it came out, however its provider says it.
    var year: Int? = nil
    /// Featured lists only: the number under the poster (tied titles share one), its mark and how many places it
    /// moved, and its one fact ("2019", "Best Soundtrack", "$12.4M").
    var shownRank: Int? = nil
    var posterMark: PosterMark? = nil
    var markPlaces: Int? = nil
    var fact: String? = nil

    var id: String { ref.id }

    var displayPosterURL: String? {
        customPosterUrl ?? posterUrl ?? imageUrl
    }

    var displayBackdropURL: String? {
        customBackdropUrl ?? backdropUrl
    }

    var displayTitle: String {
        if let preferredTitle, !preferredTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return preferredTitle
        }
        return ref.displayTitle(title)
    }

    enum CodingKeys: String, CodingKey {
        case ref
        case title
        case friends
        case preferredTitle = "displayTitle"
        case relation
        case contentRating
        case subtitle
        case overview
        case imageUrl
        case posterUrl
        case customPosterUrl
        case backdropUrl
        case customBackdropUrl
        case posterOrientation
        case posterAspectRatio
        case posterWidth
        case posterHeight
        case posterAccentColor
        case logoUrl
        case logoWidth
        case logoHeight
        case logoAspectRatio
        case releaseDate
        case genres
        case languages
        case roles
        case creditRoles
        case defaultSource
        case position
        case note
        case userState
        case showTitle
        case episodeTitle
        case posterPalette
        case madeBy
        case year
        case shownRank = "rank"
        case posterMark = "mark"
        case markPlaces
        case fact
    }

    init(
        ref: MediaRef,
        title: String,
        preferredTitle: String? = nil,
        relation: String? = nil,
        contentRating: String? = nil,
        subtitle: String? = nil,
        overview: String? = nil,
        imageUrl: String? = nil,
        posterUrl: String? = nil,
        customPosterUrl: String? = nil,
        backdropUrl: String? = nil,
        customBackdropUrl: String? = nil,
        posterOrientation: PosterOrientation? = nil,
        posterAspectRatio: Double? = nil,
        posterWidth: Int? = nil,
        posterHeight: Int? = nil,
        posterAccentColor: String? = nil,
        logoUrl: String? = nil,
        logoWidth: Int? = nil,
        logoHeight: Int? = nil,
        logoAspectRatio: Double? = nil,
        releaseDate: String? = nil,
        genres: [String] = [],
        languages: [String] = [],
        roles: [String] = [],
        creditRoles: [String] = [],
        defaultSource: String? = nil,
        position: Int? = nil,
        note: String? = nil,
        userState: UserMediaState? = nil,
        showTitle: String? = nil,
        episodeTitle: String? = nil
    ) {
        self.ref = ref
        self.title = title
        self.preferredTitle = preferredTitle
        self.relation = relation
        self.contentRating = contentRating
        self.subtitle = subtitle
        self.overview = overview
        self.imageUrl = imageUrl
        self.posterUrl = posterUrl ?? imageUrl
        self.customPosterUrl = customPosterUrl
        self.backdropUrl = backdropUrl
        self.customBackdropUrl = customBackdropUrl
        self.posterOrientation = posterOrientation
        self.posterAspectRatio = posterAspectRatio
        self.posterWidth = posterWidth
        self.posterHeight = posterHeight
        self.posterAccentColor = posterAccentColor
        self.logoUrl = logoUrl
        self.logoWidth = logoWidth
        self.logoHeight = logoHeight
        self.logoAspectRatio = logoAspectRatio
        self.releaseDate = releaseDate
        self.genres = genres
        self.languages = languages
        self.roles = roles
        self.creditRoles = creditRoles
        self.defaultSource = defaultSource
        self.position = position
        self.note = note
        self.userState = userState
        self.showTitle = showTitle
        self.episodeTitle = episodeTitle
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let imageUrl = try container.decodeIfPresent(String.self, forKey: .imageUrl)
        let posterPalette = container.decodeLossily([PosterSwatch].self, forKey: .posterPalette)
        self.init(
            ref: try container.decode(MediaRef.self, forKey: .ref),
            title: try container.decode(String.self, forKey: .title),
            preferredTitle: try container.decodeIfPresent(String.self, forKey: .preferredTitle),
            relation: try container.decodeIfPresent(String.self, forKey: .relation),
            contentRating: try container.decodeIfPresent(String.self, forKey: .contentRating),
            subtitle: try container.decodeIfPresent(String.self, forKey: .subtitle),
            overview: try container.decodeIfPresent(String.self, forKey: .overview),
            imageUrl: imageUrl,
            posterUrl: try container.decodeIfPresent(String.self, forKey: .posterUrl) ?? imageUrl,
            customPosterUrl: try container.decodeIfPresent(String.self, forKey: .customPosterUrl),
            backdropUrl: try container.decodeIfPresent(String.self, forKey: .backdropUrl),
            customBackdropUrl: try container.decodeIfPresent(String.self, forKey: .customBackdropUrl),
            posterOrientation: try container.decodeIfPresent(PosterOrientation.self, forKey: .posterOrientation),
            posterAspectRatio: try container.decodeIfPresent(Double.self, forKey: .posterAspectRatio),
            posterWidth: try container.decodeIfPresent(Int.self, forKey: .posterWidth),
            posterHeight: try container.decodeIfPresent(Int.self, forKey: .posterHeight),
            posterAccentColor: try container.decodeIfPresent(String.self, forKey: .posterAccentColor),
            logoUrl: try container.decodeIfPresent(String.self, forKey: .logoUrl),
            logoWidth: try container.decodeIfPresent(Int.self, forKey: .logoWidth),
            logoHeight: try container.decodeIfPresent(Int.self, forKey: .logoHeight),
            logoAspectRatio: try container.decodeIfPresent(Double.self, forKey: .logoAspectRatio),
            releaseDate: try container.decodeIfPresent(String.self, forKey: .releaseDate),
            genres: try container.decodeIfPresent([String].self, forKey: .genres) ?? [],
            languages: try container.decodeIfPresent([String].self, forKey: .languages) ?? [],
            roles: try container.decodeIfPresent([String].self, forKey: .roles) ?? [],
            creditRoles: try container.decodeIfPresent([String].self, forKey: .creditRoles) ?? [],
            defaultSource: try container.decodeIfPresent(String.self, forKey: .defaultSource),
            position: try container.decodeIfPresent(Int.self, forKey: .position),
            note: (try? container.decodeIfPresent(String.self, forKey: .note)) ?? nil,
            userState: try container.decodeIfPresent(UserMediaState.self, forKey: .userState),
            showTitle: try? container.decodeIfPresent(String.self, forKey: .showTitle),
            episodeTitle: try? container.decodeIfPresent(String.self, forKey: .episodeTitle)
        )
        self.posterPalette = posterPalette
        friends = container.decodeLossily(MediaFriendsSummary.self, forKey: .friends)
        madeBy = container.decodeLossily([String].self, forKey: .madeBy)
        year = container.decodeLossily(Int.self, forKey: .year)
        shownRank = container.decodeLossily(Int.self, forKey: .shownRank)
        posterMark = container.decodeLossily(PosterMark.self, forKey: .posterMark)
        markPlaces = container.decodeLossily(Int.self, forKey: .markPlaces)
        fact = container.decodeLossily(String.self, forKey: .fact)
    }
}

/// The one mark a featured list's poster shows: new on a chart, moved up or down, or won (one-year awards).
nonisolated enum PosterMark: String, Codable, Hashable {
    case new
    case up
    case down
    case won
}

/// The people you follow who've done something with a title, as a search result names them: how many, and the newest
/// few. They are the people the title's page lists.
nonisolated struct MediaFriendsSummary: Codable, Hashable {
    let count: Int
    let people: [MediaFriendFace]
}

/// One of those people: enough for a face and a name.
nonisolated struct MediaFriendFace: Codable, Hashable, Identifiable {
    let id: Int
    let username: String
    let displayName: String
    let avatarUrl: String?
}

struct MediaDiscoverRequest: Hashable, Identifiable {
    enum Filter: Hashable {
        case genre(String)
        case year(String)
        case platform(String)

        var value: String {
            switch self {
            case let .genre(value), let .year(value), let .platform(value):
                value
            }
        }

        var queryItem: URLQueryItem {
            switch self {
            case let .genre(value):
                URLQueryItem(name: "genre", value: value)
            case let .year(value):
                URLQueryItem(name: "year", value: value)
            case let .platform(value):
                URLQueryItem(name: "platform", value: value)
            }
        }
    }

    let mediaType: String
    let source: String?
    /// The genre, year, or platform. Optional only when a Service filter narrows the results instead (ST-302).
    var filter: Filter?
    var page: String?
    var pageSize: Int?
    var service: StreamingFilterService = .any

    var id: String {
        var parts = [mediaType, source ?? "_", filter?.queryItem.name ?? "_", filter?.value ?? "_"]
        parts += service.queryItems.compactMap(\.value).map { "service=\($0)" }
        return parts.joined(separator: ":")
    }

    /// Movie and TV Discover can be narrowed to the user's services (ST-002, ST-302).
    var supportsServiceFilter: Bool {
        ["movie", "tv"].contains(mediaType) && (source == nil || source == "tmdb")
    }

    var queryItems: [URLQueryItem] {
        var items = [
            URLQueryItem(name: "media_type", value: mediaType),
            URLQueryItem(name: "sort", value: "vote_count"),
        ]
        if let filter {
            items.append(filter.queryItem)
        }
        items += service.queryItems
        if let source {
            items.append(URLQueryItem(name: "source", value: source))
        }
        if let page {
            items.append(URLQueryItem(name: "page", value: page))
        }
        if let pageSize {
            items.append(URLQueryItem(name: "page_size", value: String(pageSize)))
        }
        return items
    }

    /// The page's title: the genre, year, or platform; the media type is the line above it.
    var title: String {
        guard let filter else {
            return service.isActive ? "On My Services" : MediaTypeTheme.theme(for: mediaType).displayName
        }
        return filter.value
    }

    static func detailPillRequest(ref: MediaRef, filter: Filter) -> MediaDiscoverRequest? {
        let mediaType = ref.mediaType == "season" ? "tv" : ref.mediaType
        switch (mediaType, filter) {
        case ("movie", .genre), ("movie", .year),
             ("tv", .genre), ("tv", .year),
             ("anime", .genre),
             ("manga", .genre),
             ("book", .genre), ("book", .year),
             ("game", .genre), ("game", .year), ("game", .platform),
             ("music", .genre):
            return MediaDiscoverRequest(
                mediaType: mediaType,
                source: mediaType == "manga" ? "mal" : ref.source,
                filter: filter,
                page: nil,
                pageSize: nil
            )
        default:
            return nil
        }
    }
}

struct MusicDetail: Decodable {
    let releaseGroupMbid: String
    let primaryType: String?
    let secondaryTypes: [String]
    let disambiguation: String?
    let annotation: String?
    let firstReleaseDate: String?
    let releaseCount: Int?
    let artistCredit: [MusicArtistCredit]
    /// Apple Music albums: "explicit" or "clean".
    let contentRating: String?
    let coverArt: MusicCoverArt
    let representativeRelease: MusicRepresentativeRelease?

    enum CodingKeys: String, CodingKey {
        case releaseGroupMbid
        case primaryType
        case secondaryTypes
        case disambiguation
        case annotation
        case firstReleaseDate
        case releaseCount
        case artistCredit
        case contentRating
        case coverArt
        case representativeRelease
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        releaseGroupMbid = try container.decode(String.self, forKey: .releaseGroupMbid)
        primaryType = try container.decodeIfPresent(String.self, forKey: .primaryType)
        secondaryTypes = try container.decodeIfPresent([String].self, forKey: .secondaryTypes) ?? []
        disambiguation = try container.decodeIfPresent(String.self, forKey: .disambiguation)
        annotation = try container.decodeIfPresent(String.self, forKey: .annotation)
        firstReleaseDate = try container.decodeIfPresent(String.self, forKey: .firstReleaseDate)
        releaseCount = try container.decodeIfPresent(Int.self, forKey: .releaseCount)
        artistCredit = try container.decodeIfPresent([MusicArtistCredit].self, forKey: .artistCredit) ?? []
        contentRating = try container.decodeIfPresent(String.self, forKey: .contentRating)
        coverArt = try container.decode(MusicCoverArt.self, forKey: .coverArt)
        representativeRelease = try container.decodeIfPresent(
            MusicRepresentativeRelease.self,
            forKey: .representativeRelease
        )
    }
}

struct MusicCoverArt: Decodable {
    let source: String
    let releaseGroupMbid: String
    let fallbackUsed: Bool
}

/// Apple Music rates albums and songs "explicit" or "clean". Only explicit ones get the "E" badge, as in Apple Music.
enum MusicContentRating {
    static func isExplicit(_ contentRating: String?) -> Bool {
        contentRating?.lowercased() == "explicit"
    }
}

struct MusicRepresentativeRelease: Decodable {
    let releaseMbid: String
    let title: String
    let status: String?
    let date: String?
    let country: String?
    let barcode: String?
    let selectionBasis: String
    let labels: [MusicLabel]
    let format: String?
    let isDeluxeOrRemastered: Bool
    let streamingLinks: [MusicStreamingLink]
    let discCount: Int
    let trackCount: Int
    let media: [MusicMedium]

    enum CodingKeys: String, CodingKey {
        case releaseMbid
        case title
        case status
        case date
        case country
        case barcode
        case selectionBasis
        case labels
        case format
        case isDeluxeOrRemastered
        case streamingLinks
        case discCount
        case trackCount
        case media
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        releaseMbid = try container.decode(String.self, forKey: .releaseMbid)
        title = try container.decode(String.self, forKey: .title)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        date = try container.decodeIfPresent(String.self, forKey: .date)
        country = try container.decodeIfPresent(String.self, forKey: .country)
        barcode = try container.decodeIfPresent(String.self, forKey: .barcode)
        selectionBasis = try container.decode(String.self, forKey: .selectionBasis)
        labels = try container.decodeIfPresent([MusicLabel].self, forKey: .labels) ?? []
        format = try container.decodeIfPresent(String.self, forKey: .format)
        isDeluxeOrRemastered = try container.decode(Bool.self, forKey: .isDeluxeOrRemastered)
        streamingLinks = try container.decodeIfPresent(
            [MusicStreamingLink].self,
            forKey: .streamingLinks
        ) ?? []
        discCount = try container.decode(Int.self, forKey: .discCount)
        trackCount = try container.decode(Int.self, forKey: .trackCount)
        media = try container.decodeIfPresent([MusicMedium].self, forKey: .media) ?? []
    }
}

struct MusicLabel: Decodable {
    let labelMbid: String?
    let name: String?
    let catalogNumber: String?
}

struct MusicStreamingLink: Decodable {
    let service: String
    let url: String
    /// "album", or "search" when the link opens the service's search for the album instead.
    var kind: String?
}

struct MusicMedium: Decodable {
    let mediumMbid: String?
    let position: Int
    let title: String?
    let format: String?
    let trackCount: Int
    let tracks: [MusicTrack]

    enum CodingKeys: String, CodingKey {
        case mediumMbid
        case position
        case title
        case format
        case trackCount
        case tracks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mediumMbid = try container.decodeIfPresent(String.self, forKey: .mediumMbid)
        position = try container.decode(Int.self, forKey: .position)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        format = try container.decodeIfPresent(String.self, forKey: .format)
        trackCount = try container.decode(Int.self, forKey: .trackCount)
        tracks = try container.decodeIfPresent([MusicTrack].self, forKey: .tracks) ?? []
    }
}

struct MusicTrack: Decodable, Identifiable {
    let trackMbid: String
    let discNumber: Int
    let position: Int
    let number: String
    let title: String
    let lengthMs: Int?
    let artistCredit: [MusicArtistCredit]
    /// Apple Music songs: "explicit" or "clean".
    let contentRating: String?
    let recording: MusicRecording

    var id: String { trackMbid }

    enum CodingKeys: String, CodingKey {
        case trackMbid
        case discNumber
        case position
        case number
        case title
        case lengthMs
        case artistCredit
        case contentRating
        case recording
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        trackMbid = try container.decode(String.self, forKey: .trackMbid)
        discNumber = try container.decode(Int.self, forKey: .discNumber)
        position = try container.decode(Int.self, forKey: .position)
        number = try container.decode(String.self, forKey: .number)
        title = try container.decode(String.self, forKey: .title)
        lengthMs = try container.decodeIfPresent(Int.self, forKey: .lengthMs)
        artistCredit = try container.decodeIfPresent([MusicArtistCredit].self, forKey: .artistCredit) ?? []
        contentRating = try container.decodeIfPresent(String.self, forKey: .contentRating)
        recording = try container.decode(MusicRecording.self, forKey: .recording)
    }
}

struct MusicSongSelection: Identifiable {
    let album: MediaRef
    let recordingMbid: String
    let artworkURL: String?

    var id: String { "\(album.id):\(recordingMbid)" }

    init(album: MediaRef, track: MusicTrack, artworkURL: String?) {
        self.album = album
        recordingMbid = track.recording.recordingMbid
        self.artworkURL = artworkURL
    }
}

struct MusicRecording: Decodable {
    let recordingMbid: String
    let title: String
    let lengthMs: Int?
    let disambiguation: String?
    let firstReleaseDate: String?
    let isVideo: Bool
    let isrcs: [String]
    /// Apple Music songs: the song's page and its 30-second preview. MusicBrainz recordings send neither.
    let sourceUrl: String?
    let previewUrl: String?

    enum CodingKeys: String, CodingKey {
        case recordingMbid
        case title
        case lengthMs
        case disambiguation
        case firstReleaseDate
        case isVideo
        case isrcs
        case sourceUrl
        case previewUrl
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        recordingMbid = try container.decode(String.self, forKey: .recordingMbid)
        title = try container.decode(String.self, forKey: .title)
        lengthMs = try container.decodeIfPresent(Int.self, forKey: .lengthMs)
        disambiguation = try container.decodeIfPresent(String.self, forKey: .disambiguation)
        firstReleaseDate = try container.decodeIfPresent(String.self, forKey: .firstReleaseDate)
        isVideo = try container.decode(Bool.self, forKey: .isVideo)
        isrcs = try container.decodeIfPresent([String].self, forKey: .isrcs) ?? []
        sourceUrl = try container.decodeIfPresent(String.self, forKey: .sourceUrl)
        previewUrl = try container.decodeIfPresent(String.self, forKey: .previewUrl)
    }

    var appleMusicURL: URL? {
        Self.secureURL(sourceUrl)
    }

    var previewURL: URL? {
        Self.secureURL(previewUrl)
    }

    private static func secureURL(_ value: String?) -> URL? {
        guard let url = value.flatMap({ URL(string: $0) }), url.scheme?.lowercased() == "https", url.host() != nil else {
            return nil
        }
        return url
    }
}

struct MusicArtistCredit: Decodable {
    let artistMbid: String?
    let name: String
    let joinPhrase: String
    /// Apple Music credits name their artist's source and ID; MusicBrainz ones send only `artistMbid`.
    let artistSource: String?
    let artistId: String?

    var personRef: PersonRef? {
        PersonRef.musicArtist(source: artistSource, id: artistId, mbid: artistMbid)
    }
}

struct MusicRecordingCredit: Decodable {
    let artistMbid: String?
    let name: String
    let roles: [String]
    let artistSource: String?
    let artistId: String?

    var personRef: PersonRef? {
        PersonRef.musicArtist(source: artistSource, id: artistId, mbid: artistMbid)
    }

    enum CodingKeys: String, CodingKey {
        case artistMbid
        case name
        case roles
        case artistSource
        case artistId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        artistMbid = try container.decodeIfPresent(String.self, forKey: .artistMbid)
        name = try container.decode(String.self, forKey: .name)
        roles = try container.decodeIfPresent([String].self, forKey: .roles) ?? []
        artistSource = try container.decodeIfPresent(String.self, forKey: .artistSource)
        artistId = try container.decodeIfPresent(String.self, forKey: .artistId)
    }
}

private extension PersonRef {
    /// The credit's own source and ID when it names both, else its MusicBrainz artist.
    static func musicArtist(source: String?, id: String?, mbid: String?) -> PersonRef? {
        func value(_ text: String?) -> String? {
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        if let source = value(source), let id = value(id) {
            return PersonRef(source: source, id: id)
        }
        return value(mbid).map { PersonRef(source: "musicbrainz", id: $0) }
    }
}

struct MusicRecordingAppearance: Decodable {
    let releaseMbid: String
    let title: String
    let status: String?
    let date: String?
    let country: String?
    let barcode: String?
    let releaseGroupMbid: String?
}

struct MusicWorkRelationship: Decodable {
    let workMbid: String
    let title: String
    let relationshipType: String?
    let iswcs: [String]
    let language: String?
    let credits: [MusicRecordingCredit]

    enum CodingKeys: String, CodingKey {
        case workMbid
        case title
        case relationshipType
        case iswcs
        case language
        case credits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        workMbid = try container.decode(String.self, forKey: .workMbid)
        title = try container.decode(String.self, forKey: .title)
        relationshipType = try container.decodeIfPresent(String.self, forKey: .relationshipType)
        iswcs = try container.decodeIfPresent([String].self, forKey: .iswcs) ?? []
        language = try container.decodeIfPresent(String.self, forKey: .language)
        credits = try container.decodeIfPresent([MusicRecordingCredit].self, forKey: .credits) ?? []
    }
}

struct MusicAlternativeRecording: Decodable {
    let recordingMbid: String
    let relationshipType: String?
    let direction: String?
    let title: String
    let artistCredit: [MusicArtistCredit]
    let lengthMs: Int?
    let disambiguation: String?

    enum CodingKeys: String, CodingKey {
        case recordingMbid
        case relationshipType
        case direction
        case title
        case artistCredit
        case lengthMs
        case disambiguation
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        recordingMbid = try container.decode(String.self, forKey: .recordingMbid)
        relationshipType = try container.decodeIfPresent(String.self, forKey: .relationshipType)
        direction = try container.decodeIfPresent(String.self, forKey: .direction)
        title = try container.decode(String.self, forKey: .title)
        artistCredit = try container.decodeIfPresent([MusicArtistCredit].self, forKey: .artistCredit) ?? []
        lengthMs = try container.decodeIfPresent(Int.self, forKey: .lengthMs)
        disambiguation = try container.decodeIfPresent(String.self, forKey: .disambiguation)
    }
}

struct MusicRecordingRating: Decodable {
    let value: Double?
    let votesCount: Int?
    let maxValue: Int?
}

struct MusicRecordingContext: Decodable {
    let releaseMbid: String
    let mediumMbid: String?
    let track: MusicTrack
}

struct MusicRecordingDetail: Decodable {
    let recordingMbid: String
    let title: String
    let artistCredit: [MusicArtistCredit]
    let lengthMs: Int?
    let isrcs: [String]
    let disambiguation: String?
    let firstReleaseDate: String?
    let isVideo: Bool
    /// Apple Music songs: "explicit" or "clean".
    let contentRating: String?
    let genres: [String]
    let rating: MusicRecordingRating?
    let annotation: String?
    let works: [MusicWorkRelationship]
    let alternativeRecordings: [MusicAlternativeRecording]
    let sourceUrl: String?
    let externalLinks: [String: String]
    let parentAlbum: MediaSummary
    let albums: [MediaSummary]
    let releases: [MusicRecordingAppearance]
    let contextRelease: MusicRecordingContext
    let imageUrl: String?
    let capabilities: [String: Bool]

    enum CodingKeys: String, CodingKey {
        case recordingMbid
        case title
        case artistCredit
        case lengthMs
        case isrcs
        case disambiguation
        case firstReleaseDate
        case isVideo
        case contentRating
        case genres
        case rating
        case annotation
        case works
        case alternativeRecordings
        case sourceUrl
        case externalLinks
        case parentAlbum
        case albums
        case releases
        case contextRelease
        case imageUrl
        case capabilities
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        recordingMbid = try container.decode(String.self, forKey: .recordingMbid)
        title = try container.decode(String.self, forKey: .title)
        artistCredit = try container.decodeIfPresent([MusicArtistCredit].self, forKey: .artistCredit) ?? []
        lengthMs = try container.decodeIfPresent(Int.self, forKey: .lengthMs)
        isrcs = try container.decodeIfPresent([String].self, forKey: .isrcs) ?? []
        disambiguation = try container.decodeIfPresent(String.self, forKey: .disambiguation)
        firstReleaseDate = try container.decodeIfPresent(String.self, forKey: .firstReleaseDate)
        isVideo = try container.decode(Bool.self, forKey: .isVideo)
        contentRating = try container.decodeIfPresent(String.self, forKey: .contentRating)
        genres = try container.decodeIfPresent([String].self, forKey: .genres) ?? []
        rating = try container.decodeIfPresent(MusicRecordingRating.self, forKey: .rating)
        annotation = try container.decodeIfPresent(String.self, forKey: .annotation)
        works = try container.decodeIfPresent([MusicWorkRelationship].self, forKey: .works) ?? []
        alternativeRecordings = try container.decodeIfPresent(
            [MusicAlternativeRecording].self,
            forKey: .alternativeRecordings
        ) ?? []
        sourceUrl = try container.decodeIfPresent(String.self, forKey: .sourceUrl)
        externalLinks = try container.decodeIfPresent([String: String].self, forKey: .externalLinks) ?? [:]
        parentAlbum = try container.decode(MediaSummary.self, forKey: .parentAlbum)
        albums = try container.decodeIfPresent([MediaSummary].self, forKey: .albums) ?? []
        releases = try container.decodeIfPresent([MusicRecordingAppearance].self, forKey: .releases) ?? []
        contextRelease = try container.decode(MusicRecordingContext.self, forKey: .contextRelease)
        imageUrl = try container.decodeIfPresent(String.self, forKey: .imageUrl)
        capabilities = try container.decodeIfPresent([String: Bool].self, forKey: .capabilities) ?? [:]
    }
}

struct MediaDetail: Decodable, Identifiable {
    let ref: MediaRef
    let title: String
    let preferredTitle: String?
    let subtitle: String?
    let overview: String?
    let synopsis: String?
    let imageUrl: String?
    let posterUrl: String?
    let posterOrientation: PosterOrientation?
    let posterAspectRatio: Double?
    let posterWidth: Int?
    let posterHeight: Int?
    let posterAccentColor: String?
    let logoUrl: String?
    let logoWidth: Int?
    let logoHeight: Int?
    let logoAspectRatio: Double?
    let releaseDate: String?
    let defaultSource: String?
    var userState: UserMediaState?
    let backdropUrl: String?
    var details: [String: JSONValue]?
    let music: MusicDetail?
    let related: [String: JSONValue]?
    let externalLinks: [String: String]
    let providers: JSONValue?
    let whereToWatch: WhereToWatch?
    var community: CommunityStats?
    let externalRatings: [ExternalRating]?
    let externalRatingsPreparation: MediaExternalRatingsPreparation?
    let reviews: [MediaReview]?
    let cast: [CreditPerson]?
    let characters: [CreditPerson]?
    let crew: [CreditPerson]?
    let relatedSections: [RelatedMediaSection]?
    let episodes: [EpisodeSummary]?
    let seasons: [SeasonSummary]?
    var completion: CompletionProgress?
    let customPosterUrl: String?
    let customBackdropUrl: String?
    let customLogoUrl: String?
    /// Tracked seasons the provider no longer lists, shown after Specials (TV-103). Show pages only.
    var tvUnlistedSeasons: [TVUnlistedSeason]? = nil
    /// Tracked episodes the provider no longer lists, shown last (TV-103). Season pages only.
    var tvUnlistedEpisodes: [TVUnlistedEpisode]? = nil
    /// An anime title's episode rows for the viewer (AN-101). Anime pages only, signed in.
    var animeRows: AnimeRows? = nil
    /// The copy of the book the viewer holds. Book pages only, from a server that has editions.
    var bookEdition: BookEditionState? = nil
    /// The shown poster's biggest colors by share of its pixels. Null until the server has counted them (the first
    /// open of a page queues the count).
    var posterPalette: [PosterSwatch]? = nil

    var id: String { ref.id }

    var displayPosterURL: String? {
        customPosterUrl ?? posterUrl ?? imageUrl
    }

    var displayBackdropURL: String? {
        customBackdropUrl ?? backdropUrl
    }

    var displayLogoURL: String? {
        customLogoUrl ?? logoUrl
    }

    var displayTitle: String {
        if let preferredTitle, !preferredTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return preferredTitle
        }
        return ref.displayTitle(title)
    }

    var episodeStillURL: String? {
        guard ref.isEpisode else { return nil }
        return displayBackdropURL ?? imageUrl ?? posterUrl
    }

    enum CodingKeys: String, CodingKey {
        case ref
        case title
        case preferredTitle = "displayTitle"
        case subtitle
        case overview
        case synopsis
        case imageUrl
        case posterUrl
        case posterOrientation
        case posterAspectRatio
        case posterWidth
        case posterHeight
        case posterAccentColor
        case logoUrl
        case logoWidth
        case logoHeight
        case logoAspectRatio
        case releaseDate
        case defaultSource
        case userState
        case backdropUrl
        case details
        case music
        case related
        case externalLinks
        case providers
        case whereToWatch
        case community
        case externalRatings
        case externalRatingsPreparation
        case reviews
        case cast
        case characters
        case crew
        case relatedSections
        case episodes
        case seasons
        case completion
        case customPosterUrl
        case customBackdropUrl
        case customLogoUrl
        case tvUnlistedSeasons
        case tvUnlistedEpisodes
        case animeRows
        case bookEdition
        case posterPalette
    }

    init(
        ref: MediaRef,
        title: String,
        preferredTitle: String? = nil,
        subtitle: String? = nil,
        overview: String? = nil,
        synopsis: String? = nil,
        imageUrl: String? = nil,
        posterUrl: String? = nil,
        posterOrientation: PosterOrientation? = nil,
        posterAspectRatio: Double? = nil,
        posterWidth: Int? = nil,
        posterHeight: Int? = nil,
        posterAccentColor: String? = nil,
        logoUrl: String? = nil,
        logoWidth: Int? = nil,
        logoHeight: Int? = nil,
        logoAspectRatio: Double? = nil,
        releaseDate: String? = nil,
        defaultSource: String? = nil,
        userState: UserMediaState? = nil,
        backdropUrl: String? = nil,
        details: [String: JSONValue]? = nil,
        music: MusicDetail? = nil,
        related: [String: JSONValue]? = nil,
        externalLinks: [String: String] = [:],
        providers: JSONValue? = nil,
        whereToWatch: WhereToWatch? = nil,
        community: CommunityStats? = nil,
        externalRatings: [ExternalRating]? = nil,
        externalRatingsPreparation: MediaExternalRatingsPreparation? = nil,
        reviews: [MediaReview]? = nil,
        cast: [CreditPerson]? = nil,
        characters: [CreditPerson]? = nil,
        crew: [CreditPerson]? = nil,
        relatedSections: [RelatedMediaSection]? = nil,
        episodes: [EpisodeSummary]? = nil,
        seasons: [SeasonSummary]? = nil,
        completion: CompletionProgress? = nil,
        customPosterUrl: String? = nil,
        customBackdropUrl: String? = nil,
        customLogoUrl: String? = nil,
        tvUnlistedSeasons: [TVUnlistedSeason]? = nil,
        tvUnlistedEpisodes: [TVUnlistedEpisode]? = nil,
        animeRows: AnimeRows? = nil,
        bookEdition: BookEditionState? = nil
    ) {
        self.ref = ref
        self.title = title
        self.preferredTitle = preferredTitle
        self.subtitle = subtitle
        self.overview = overview
        self.synopsis = synopsis
        self.imageUrl = imageUrl
        self.posterUrl = posterUrl ?? imageUrl
        self.posterOrientation = posterOrientation
        self.posterAspectRatio = posterAspectRatio
        self.posterWidth = posterWidth
        self.posterHeight = posterHeight
        self.posterAccentColor = posterAccentColor
        self.logoUrl = logoUrl
        self.logoWidth = logoWidth
        self.logoHeight = logoHeight
        self.logoAspectRatio = logoAspectRatio
        self.releaseDate = releaseDate
        self.defaultSource = defaultSource
        self.userState = userState
        self.backdropUrl = backdropUrl
        self.details = details
        self.music = music
        self.related = related
        self.externalLinks = externalLinks
        self.providers = providers
        self.whereToWatch = whereToWatch
        self.community = community
        self.externalRatings = externalRatings
        self.externalRatingsPreparation = externalRatingsPreparation
        self.reviews = reviews
        self.cast = cast
        self.characters = characters
        self.crew = crew
        self.relatedSections = relatedSections
        self.episodes = episodes
        self.seasons = seasons
        self.completion = completion
        self.customPosterUrl = customPosterUrl
        self.customBackdropUrl = customBackdropUrl
        self.customLogoUrl = customLogoUrl
        self.tvUnlistedSeasons = tvUnlistedSeasons
        self.tvUnlistedEpisodes = tvUnlistedEpisodes
        self.animeRows = animeRows
        self.bookEdition = bookEdition
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let imageUrl = try container.decodeIfPresent(String.self, forKey: .imageUrl)
        self.init(
            ref: try container.decode(MediaRef.self, forKey: .ref),
            title: try container.decode(String.self, forKey: .title),
            preferredTitle: try container.decodeIfPresent(String.self, forKey: .preferredTitle),
            subtitle: try container.decodeIfPresent(String.self, forKey: .subtitle),
            overview: try container.decodeIfPresent(String.self, forKey: .overview),
            synopsis: try container.decodeIfPresent(String.self, forKey: .synopsis),
            imageUrl: imageUrl,
            posterUrl: try container.decodeIfPresent(String.self, forKey: .posterUrl) ?? imageUrl,
            posterOrientation: try container.decodeIfPresent(PosterOrientation.self, forKey: .posterOrientation),
            posterAspectRatio: try container.decodeIfPresent(Double.self, forKey: .posterAspectRatio),
            posterWidth: try container.decodeIfPresent(Int.self, forKey: .posterWidth),
            posterHeight: try container.decodeIfPresent(Int.self, forKey: .posterHeight),
            posterAccentColor: try container.decodeIfPresent(String.self, forKey: .posterAccentColor),
            logoUrl: try container.decodeIfPresent(String.self, forKey: .logoUrl),
            logoWidth: try container.decodeIfPresent(Int.self, forKey: .logoWidth),
            logoHeight: try container.decodeIfPresent(Int.self, forKey: .logoHeight),
            logoAspectRatio: try container.decodeIfPresent(Double.self, forKey: .logoAspectRatio),
            releaseDate: try container.decodeIfPresent(String.self, forKey: .releaseDate),
            defaultSource: try container.decodeIfPresent(String.self, forKey: .defaultSource),
            userState: try container.decodeIfPresent(UserMediaState.self, forKey: .userState),
            backdropUrl: try container.decodeIfPresent(String.self, forKey: .backdropUrl),
            details: try container.decodeIfPresent([String: JSONValue].self, forKey: .details),
            music: try container.decodeIfPresent(MusicDetail.self, forKey: .music),
            related: try container.decodeIfPresent([String: JSONValue].self, forKey: .related),
            externalLinks: try container.decodeIfPresent([String: String].self, forKey: .externalLinks) ?? [:],
            providers: try container.decodeIfPresent(JSONValue.self, forKey: .providers),
            // A where-to-watch shape the app can't read hides that section rather than the whole page.
            whereToWatch: (try? container.decodeIfPresent(WhereToWatch.self, forKey: .whereToWatch)) ?? nil,
            community: try container.decodeIfPresent(CommunityStats.self, forKey: .community),
            externalRatings: try container.decodeIfPresent([ExternalRating].self, forKey: .externalRatings),
            externalRatingsPreparation: try container.decodeIfPresent(
                MediaExternalRatingsPreparation.self,
                forKey: .externalRatingsPreparation
            ),
            reviews: try container.decodeIfPresent([MediaReview].self, forKey: .reviews),
            cast: try container.decodeIfPresent([CreditPerson].self, forKey: .cast),
            characters: try container.decodeIfPresent([CreditPerson].self, forKey: .characters),
            crew: try container.decodeIfPresent([CreditPerson].self, forKey: .crew),
            relatedSections: try container.decodeIfPresent([RelatedMediaSection].self, forKey: .relatedSections),
            episodes: try container.decodeIfPresent([EpisodeSummary].self, forKey: .episodes),
            seasons: try container.decodeIfPresent([SeasonSummary].self, forKey: .seasons),
            completion: try container.decodeIfPresent(CompletionProgress.self, forKey: .completion),
            customPosterUrl: try container.decodeIfPresent(String.self, forKey: .customPosterUrl),
            customBackdropUrl: try container.decodeIfPresent(String.self, forKey: .customBackdropUrl),
            customLogoUrl: try container.decodeIfPresent(String.self, forKey: .customLogoUrl),
            tvUnlistedSeasons: try container.decodeIfPresent([TVUnlistedSeason].self, forKey: .tvUnlistedSeasons),
            tvUnlistedEpisodes: try container.decodeIfPresent([TVUnlistedEpisode].self, forKey: .tvUnlistedEpisodes),
            animeRows: container.decodeLossily(AnimeRows.self, forKey: .animeRows),
            bookEdition: container.decodeLossily(BookEditionState.self, forKey: .bookEdition)
        )
        posterPalette = container.decodeLossily([PosterSwatch].self, forKey: .posterPalette)
    }

    func replacingPoster(with response: PosterSaveResponse) -> MediaDetail {
        MediaDetail(
            ref: ref,
            title: title,
            preferredTitle: preferredTitle,
            subtitle: subtitle,
            overview: overview,
            synopsis: synopsis,
            imageUrl: imageUrl,
            posterUrl: response.customPosterUrl ?? response.posterUrl,
            posterOrientation: posterOrientation,
            posterAspectRatio: posterAspectRatio,
            posterWidth: posterWidth,
            posterHeight: posterHeight,
            posterAccentColor: response.posterAccentColor ?? posterAccentColor,
            logoUrl: logoUrl,
            logoWidth: logoWidth,
            logoHeight: logoHeight,
            logoAspectRatio: logoAspectRatio,
            releaseDate: releaseDate,
            defaultSource: defaultSource,
            userState: userState,
            backdropUrl: backdropUrl,
            details: details,
            music: music,
            related: related,
            externalLinks: externalLinks,
            providers: providers,
            whereToWatch: whereToWatch,
            community: community,
            externalRatings: externalRatings,
            externalRatingsPreparation: externalRatingsPreparation,
            reviews: reviews,
            cast: cast,
            characters: characters,
            crew: crew,
            relatedSections: relatedSections,
            episodes: episodes,
            seasons: seasons,
            completion: completion,
            customPosterUrl: response.customPosterUrl ?? response.posterUrl,
            customBackdropUrl: customBackdropUrl,
            customLogoUrl: customLogoUrl,
            tvUnlistedSeasons: tvUnlistedSeasons,
            tvUnlistedEpisodes: tvUnlistedEpisodes,
            animeRows: animeRows,
            bookEdition: bookEdition
        )
    }

    func replacingBackdrop(with response: BackdropSaveResponse) -> MediaDetail {
        MediaDetail(
            ref: ref,
            title: title,
            preferredTitle: preferredTitle,
            subtitle: subtitle,
            overview: overview,
            synopsis: synopsis,
            imageUrl: imageUrl,
            posterUrl: posterUrl,
            posterOrientation: posterOrientation,
            posterAspectRatio: posterAspectRatio,
            posterWidth: posterWidth,
            posterHeight: posterHeight,
            posterAccentColor: posterAccentColor,
            logoUrl: logoUrl,
            logoWidth: logoWidth,
            logoHeight: logoHeight,
            logoAspectRatio: logoAspectRatio,
            releaseDate: releaseDate,
            defaultSource: defaultSource,
            userState: userState,
            backdropUrl: backdropUrl,
            details: details,
            music: music,
            related: related,
            externalLinks: externalLinks,
            providers: providers,
            whereToWatch: whereToWatch,
            community: community,
            externalRatings: externalRatings,
            externalRatingsPreparation: externalRatingsPreparation,
            reviews: reviews,
            cast: cast,
            characters: characters,
            crew: crew,
            relatedSections: relatedSections,
            episodes: episodes,
            seasons: seasons,
            completion: completion,
            customPosterUrl: customPosterUrl,
            customBackdropUrl: response.customBackdropUrl ?? response.backdropUrl,
            customLogoUrl: customLogoUrl,
            tvUnlistedSeasons: tvUnlistedSeasons,
            tvUnlistedEpisodes: tvUnlistedEpisodes,
            animeRows: animeRows,
            bookEdition: bookEdition
        )
    }

    func replacingLogo(with response: LogoSaveResponse) -> MediaDetail {
        MediaDetail(
            ref: ref,
            title: title,
            preferredTitle: preferredTitle,
            subtitle: subtitle,
            overview: overview,
            synopsis: synopsis,
            imageUrl: imageUrl,
            posterUrl: posterUrl,
            posterOrientation: posterOrientation,
            posterAspectRatio: posterAspectRatio,
            posterWidth: posterWidth,
            posterHeight: posterHeight,
            posterAccentColor: posterAccentColor,
            logoUrl: response.logoUrl,
            logoWidth: response.logoWidth,
            logoHeight: response.logoHeight,
            logoAspectRatio: response.logoAspectRatio,
            releaseDate: releaseDate,
            defaultSource: defaultSource,
            userState: userState,
            backdropUrl: backdropUrl,
            details: details,
            music: music,
            related: related,
            externalLinks: externalLinks,
            providers: providers,
            whereToWatch: whereToWatch,
            community: community,
            externalRatings: externalRatings,
            externalRatingsPreparation: externalRatingsPreparation,
            reviews: reviews,
            cast: cast,
            characters: characters,
            crew: crew,
            relatedSections: relatedSections,
            episodes: episodes,
            seasons: seasons,
            completion: completion,
            customPosterUrl: customPosterUrl,
            customBackdropUrl: customBackdropUrl,
            customLogoUrl: response.customLogoUrl,
            tvUnlistedSeasons: tvUnlistedSeasons,
            tvUnlistedEpisodes: tvUnlistedEpisodes,
            animeRows: animeRows,
            bookEdition: bookEdition
        )
    }

    func replacingHasLiked(_ liked: Bool) -> MediaDetail {
        MediaDetail(
            ref: ref,
            title: title,
            preferredTitle: preferredTitle,
            subtitle: subtitle,
            overview: overview,
            synopsis: synopsis,
            imageUrl: imageUrl,
            posterUrl: posterUrl,
            posterOrientation: posterOrientation,
            posterAspectRatio: posterAspectRatio,
            posterWidth: posterWidth,
            posterHeight: posterHeight,
            posterAccentColor: posterAccentColor,
            logoUrl: logoUrl,
            logoWidth: logoWidth,
            logoHeight: logoHeight,
            logoAspectRatio: logoAspectRatio,
            releaseDate: releaseDate,
            defaultSource: defaultSource,
            userState: (userState ?? UserMediaState(isTracked: false)).replacingHasLiked(liked),
            backdropUrl: backdropUrl,
            details: details,
            music: music,
            related: related,
            externalLinks: externalLinks,
            providers: providers,
            whereToWatch: whereToWatch,
            community: community,
            externalRatings: externalRatings,
            externalRatingsPreparation: externalRatingsPreparation,
            reviews: reviews,
            cast: cast,
            characters: characters,
            crew: crew,
            relatedSections: relatedSections,
            episodes: episodes,
            seasons: seasons,
            completion: completion,
            customPosterUrl: customPosterUrl,
            customBackdropUrl: customBackdropUrl,
            customLogoUrl: customLogoUrl,
            tvUnlistedSeasons: tvUnlistedSeasons,
            tvUnlistedEpisodes: tvUnlistedEpisodes,
            animeRows: animeRows,
            bookEdition: bookEdition
        )
    }

    func replacingIsTracked(_ isTracked: Bool) -> MediaDetail {
        MediaDetail(
            ref: ref,
            title: title,
            preferredTitle: preferredTitle,
            subtitle: subtitle,
            overview: overview,
            synopsis: synopsis,
            imageUrl: imageUrl,
            posterUrl: posterUrl,
            posterOrientation: posterOrientation,
            posterAspectRatio: posterAspectRatio,
            posterWidth: posterWidth,
            posterHeight: posterHeight,
            posterAccentColor: posterAccentColor,
            logoUrl: logoUrl,
            logoWidth: logoWidth,
            logoHeight: logoHeight,
            logoAspectRatio: logoAspectRatio,
            releaseDate: releaseDate,
            defaultSource: defaultSource,
            userState: (userState ?? UserMediaState(isTracked: false)).replacingIsTracked(isTracked),
            backdropUrl: backdropUrl,
            details: details,
            music: music,
            related: related,
            externalLinks: externalLinks,
            providers: providers,
            whereToWatch: whereToWatch,
            community: community,
            externalRatings: externalRatings,
            externalRatingsPreparation: externalRatingsPreparation,
            reviews: reviews,
            cast: cast,
            characters: characters,
            crew: crew,
            relatedSections: relatedSections,
            episodes: episodes,
            seasons: seasons,
            completion: completion,
            customPosterUrl: customPosterUrl,
            customBackdropUrl: customBackdropUrl,
            customLogoUrl: customLogoUrl,
            tvUnlistedSeasons: tvUnlistedSeasons,
            tvUnlistedEpisodes: tvUnlistedEpisodes,
            animeRows: animeRows,
            bookEdition: bookEdition
        )
    }

    func replacingExternalRatings(with response: MediaExternalRatingsResponse) -> MediaDetail {
        MediaDetail(
            ref: ref,
            title: title,
            preferredTitle: preferredTitle,
            subtitle: subtitle,
            overview: overview,
            synopsis: synopsis,
            imageUrl: imageUrl,
            posterUrl: posterUrl,
            posterOrientation: posterOrientation,
            posterAspectRatio: posterAspectRatio,
            posterWidth: posterWidth,
            posterHeight: posterHeight,
            posterAccentColor: posterAccentColor,
            logoUrl: logoUrl,
            logoWidth: logoWidth,
            logoHeight: logoHeight,
            logoAspectRatio: logoAspectRatio,
            releaseDate: releaseDate,
            defaultSource: defaultSource,
            userState: userState,
            backdropUrl: backdropUrl,
            details: details,
            music: music,
            related: related,
            externalLinks: externalLinks,
            providers: providers,
            whereToWatch: whereToWatch,
            community: community,
            externalRatings: response.externalRatings + (externalRatings ?? []).filter { existing in
                !response.externalRatings.contains { incoming in
                    incoming.source.caseInsensitiveCompare(existing.source) == .orderedSame
                }
            },
            externalRatingsPreparation: response.externalRatingsPreparation,
            reviews: reviews,
            cast: cast,
            characters: characters,
            crew: crew,
            relatedSections: relatedSections,
            episodes: episodes,
            seasons: seasons,
            completion: completion,
            customPosterUrl: customPosterUrl,
            customBackdropUrl: customBackdropUrl,
            customLogoUrl: customLogoUrl,
            tvUnlistedSeasons: tvUnlistedSeasons,
            tvUnlistedEpisodes: tvUnlistedEpisodes,
            animeRows: animeRows,
            bookEdition: bookEdition
        )
    }

    var displaySynopsis: String? {
        let placeholder = "No synopsis available."
        let candidates = [
            overview,
            synopsis,
            details?["synopsis"]?.stringValue,
            details?["overview"]?.stringValue,
            details?["description"]?.stringValue,
        ]
        for candidate in candidates {
            guard let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty,
                  text != placeholder else { continue }
            return text
        }
        return nil
    }
}

nonisolated enum PosterOrientation: String, Codable, Hashable {
    case portrait
    case landscape
    case square
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        self = PosterOrientation(rawValue: value) ?? .unknown
    }
}

struct PosterOptionsResponse: Codable, Equatable {
    let posters: [PosterOption]
}

struct BackdropOptionsResponse: Codable, Equatable {
    let backdrops: [PosterOption]
}

struct PosterOption: Codable, Identifiable, Equatable {
    let url: String
    let thumbnailUrl: String?
    let width: Int
    let height: Int
    let aspectRatio: Double?
    let voteAverage: Double
    let voteCount: Int
    let language: String?
    var providerName: String? = nil
    var providerUrl: String? = nil
    let isOriginal: Bool
    let isSelected: Bool
    /// The cover of the edition you hold, and the cover resetting goes back to. Books only (BE-004).
    var isEdition: Bool? = nil
    var isDefault: Bool? = nil

    var id: String { url }
}

struct PosterSaveRequest: Codable, Equatable {
    let posterUrl: String
    let seasonNumber: Int?
}

struct PosterSaveResponse: Codable, Equatable {
    let posterUrl: String
    let customPosterUrl: String?
    let posterAccentColor: String?
}

struct BackdropSaveRequest: Codable, Equatable {
    let backdropUrl: String
    let seasonNumber: Int?
    let episodeNumber: Int?
}

struct BackdropSaveResponse: Codable, Equatable {
    let backdropUrl: String
    let customBackdropUrl: String?
}

struct LogoOptionsResponse: Codable, Equatable {
    let logos: [LogoOption]
}

struct LogoOption: Codable, Identifiable, Equatable {
    let url: String
    let thumbnailUrl: String?
    let width: Int
    let height: Int
    let aspectRatio: Double?
    let voteAverage: Double
    let voteCount: Int
    let language: String?
    let style: String?
    let isOriginal: Bool
    let isSelected: Bool

    var id: String { url }
}

struct LogoSaveRequest: Codable, Equatable {
    let logoUrl: String
}

struct LogoSaveResponse: Codable, Equatable {
    let logoUrl: String
    let customLogoUrl: String?
    let logoWidth: Int?
    let logoHeight: Int?
    let logoAspectRatio: Double?
}

struct HallOfFameItemWriteRequest: Codable, Equatable {
    let ref: MediaRef
}

struct HallOfFameWriteRequest: Codable, Equatable {
    let refs: [MediaRef]
}

struct HallOfFameResponse: Codable, Equatable {
    let items: [MediaSummary]
}

nonisolated struct UserMediaState: Codable, Hashable {
    var isTracked: Bool
    var trackingId: Int?
    var status: String?
    var rating: String?
    var progress: ProgressState?
    /// Client-only: the tracking row's start date for non-game types, folded in from a TrackingState. The detail
    /// payload doesn't carry it, so it is never decoded or encoded.
    var startDate: String?
    var diaryEntryId: Int?
    var diaryCount: Int?
    var diaryRating: String?
    var diaryConsumedAt: String?
    /// The media page only: your latest log's review, its title, whether it is marked as a spoiler, and whether it
    /// was a rewatch. Nil (false) on every list payload.
    var diaryReview: String? = nil
    var diaryReviewTitle: String? = nil
    var diaryContainsSpoilers = false
    var diaryIsRewatch = false
    var inLists: [Int]
    var hasLiked: Bool
    var directConsumption: Bool?
    var ratingSourceDiaryEntryId: Int?
    var likeSourceDiaryEntryId: Int?
    var likeIsIndependent: Bool?
    var book: BookTrackingState?
    var game: GameTrackingState?
    /// TV state of a show, season or episode page (plan section 2.3.1). Nil for other media types.
    var tv: TVShowState? = nil
    /// An anime title's state: the detail variant on a page, the list variant in a summary. Nil for other media types.
    var anime: AnimeState? = nil
    /// Client-only: ticks and marks the page shows before the server confirms them (TV-705). Projections set it;
    /// it is never decoded or encoded.
    var tvPending = TVPendingWatches()

    enum CodingKeys: String, CodingKey {
        case isTracked
        case trackingId
        case status
        case rating
        case progress
        case diaryEntryId
        case diaryCount
        case diaryRating
        case diaryConsumedAt
        case diaryReview
        case diaryReviewTitle
        case diaryContainsSpoilers
        case diaryIsRewatch
        case inLists
        case hasLiked
        case directConsumption
        case ratingSourceDiaryEntryId
        case likeSourceDiaryEntryId
        case likeIsIndependent
        case book
        /// A manga's or a comic's reading state: the book's shape, kept apart on the wire from installed builds' book
        /// decoder (MC-500). It decodes into `book`.
        case series
        case game
        case tv
        case anime
    }

    init(
        isTracked: Bool,
        trackingId: Int? = nil,
        status: String? = nil,
        rating: String? = nil,
        progress: ProgressState? = nil,
        startDate: String? = nil,
        diaryEntryId: Int? = nil,
        diaryCount: Int? = nil,
        diaryRating: String? = nil,
        diaryConsumedAt: String? = nil,
        inLists: [Int] = [],
        hasLiked: Bool = false,
        directConsumption: Bool? = nil,
        ratingSourceDiaryEntryId: Int? = nil,
        likeSourceDiaryEntryId: Int? = nil,
        likeIsIndependent: Bool? = nil,
        book: BookTrackingState? = nil,
        game: GameTrackingState? = nil,
        tv: TVShowState? = nil,
        anime: AnimeState? = nil
    ) {
        self.isTracked = isTracked
        self.trackingId = trackingId
        self.status = status
        self.rating = rating
        self.progress = progress
        self.startDate = startDate
        self.diaryEntryId = diaryEntryId
        self.diaryCount = diaryCount
        self.diaryRating = diaryRating
        self.diaryConsumedAt = diaryConsumedAt
        self.inLists = inLists
        self.hasLiked = hasLiked
        self.directConsumption = directConsumption
        self.ratingSourceDiaryEntryId = ratingSourceDiaryEntryId
        self.likeSourceDiaryEntryId = likeSourceDiaryEntryId
        self.likeIsIndependent = likeIsIndependent
        self.book = book
        self.game = game
        self.tv = tv
        self.anime = anime
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isTracked = try container.decode(Bool.self, forKey: .isTracked)
        trackingId = try container.decodeIfPresent(Int.self, forKey: .trackingId)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        rating = try container.decodeIfPresent(String.self, forKey: .rating)
        progress = try container.decodeIfPresent(ProgressState.self, forKey: .progress)
        diaryEntryId = try container.decodeIfPresent(Int.self, forKey: .diaryEntryId)
        diaryCount = try container.decodeIfPresent(Int.self, forKey: .diaryCount)
        diaryRating = try container.decodeIfPresent(String.self, forKey: .diaryRating)
        diaryConsumedAt = try container.decodeIfPresent(String.self, forKey: .diaryConsumedAt)
        diaryReview = try container.decodeIfPresent(String.self, forKey: .diaryReview)
        diaryReviewTitle = try container.decodeIfPresent(String.self, forKey: .diaryReviewTitle)
        diaryContainsSpoilers = try container.decodeIfPresent(Bool.self, forKey: .diaryContainsSpoilers) ?? false
        diaryIsRewatch = try container.decodeIfPresent(Bool.self, forKey: .diaryIsRewatch) ?? false
        inLists = try container.decodeIfPresent([Int].self, forKey: .inLists) ?? []
        hasLiked = try container.decodeIfPresent(Bool.self, forKey: .hasLiked) ?? false
        directConsumption = try container.decodeIfPresent(Bool.self, forKey: .directConsumption)
        ratingSourceDiaryEntryId = try container.decodeIfPresent(Int.self, forKey: .ratingSourceDiaryEntryId)
        likeSourceDiaryEntryId = try container.decodeIfPresent(Int.self, forKey: .likeSourceDiaryEntryId)
        likeIsIndependent = try container.decodeIfPresent(Bool.self, forKey: .likeIsIndependent)
        book = try container.decodeIfPresent(BookTrackingState.self, forKey: .book)
            ?? container.decodeIfPresent(BookTrackingState.self, forKey: .series)
        game = try container.decodeIfPresent(GameTrackingState.self, forKey: .game)
        tv = try container.decodeIfPresent(TVShowState.self, forKey: .tv)
        anime = container.decodeLossily(AnimeState.self, forKey: .anime)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isTracked, forKey: .isTracked)
        try container.encodeIfPresent(trackingId, forKey: .trackingId)
        try container.encodeIfPresent(status, forKey: .status)
        try container.encodeIfPresent(rating, forKey: .rating)
        try container.encodeIfPresent(progress, forKey: .progress)
        try container.encodeIfPresent(diaryEntryId, forKey: .diaryEntryId)
        try container.encodeIfPresent(diaryCount, forKey: .diaryCount)
        try container.encodeIfPresent(diaryRating, forKey: .diaryRating)
        try container.encodeIfPresent(diaryConsumedAt, forKey: .diaryConsumedAt)
        try container.encodeIfPresent(diaryReview, forKey: .diaryReview)
        try container.encodeIfPresent(diaryReviewTitle, forKey: .diaryReviewTitle)
        try container.encode(diaryContainsSpoilers, forKey: .diaryContainsSpoilers)
        try container.encode(diaryIsRewatch, forKey: .diaryIsRewatch)
        try container.encode(inLists, forKey: .inLists)
        try container.encode(hasLiked, forKey: .hasLiked)
        try container.encodeIfPresent(directConsumption, forKey: .directConsumption)
        try container.encodeIfPresent(ratingSourceDiaryEntryId, forKey: .ratingSourceDiaryEntryId)
        try container.encodeIfPresent(likeSourceDiaryEntryId, forKey: .likeSourceDiaryEntryId)
        try container.encodeIfPresent(likeIsIndependent, forKey: .likeIsIndependent)
        try container.encodeIfPresent(book, forKey: .book)
        try container.encodeIfPresent(game, forKey: .game)
        try container.encodeIfPresent(tv, forKey: .tv)
        try container.encodeIfPresent(anime, forKey: .anime)
    }

    func replacingHasLiked(_ liked: Bool) -> UserMediaState {
        var copy = self
        copy.hasLiked = liked
        return copy
    }

    func replacingIsTracked(_ isTracked: Bool) -> UserMediaState {
        var copy = self
        copy.isTracked = isTracked
        return copy
    }
}

struct MediaLikeResponse: Codable, Equatable {
    let liked: Bool
    let media: MediaSummary?
    /// TV likes (TV-303, TV-305): the show, season and episode state after the heart, and the earlier-episodes
    /// question when the heart was the show's first regular watch (TV-107). Like requests carry no mutation ID.
    var tv: TVShowState? = nil
    var season: TVSeasonState? = nil
    var episode: TVEpisodeState? = nil
    var earlierUnwatched: TVEarlierUnwatched? = nil
    /// Anime likes (AN-301): the title's state after the heart, and every row when the heart marked it.
    @LossyAnimeValue var anime: AnimeState? = nil
    @LossyAnimeValue var rows: AnimeRows? = nil

    /// The heart's TV keys as a write envelope, for the follow-up coordinator and `applying(tvEnvelope:tracking:)`.
    var tvEnvelope: TVWriteEnvelope {
        TVWriteEnvelope(
            tv: tv ?? media?.userState?.tv,
            season: season,
            episode: episode,
            changed: true,
            earlierUnwatched: earlierUnwatched,
            anime: anime ?? media?.userState?.anime,
            rows: rows
        )
    }
}

struct CommunityStats: Codable, Equatable {
    let averageRating: String?
    let ratingCount: Int
    let diaryCount: Int
    let reviewCount: Int
    let likedCount: Int
    let ratingDistribution: [RatingDistributionBucket]

    enum CodingKeys: String, CodingKey {
        case averageRating
        case ratingCount
        case diaryCount
        case reviewCount
        case likedCount
        case ratingDistribution
    }

    init(
        averageRating: String?,
        ratingCount: Int,
        diaryCount: Int,
        reviewCount: Int,
        likedCount: Int,
        ratingDistribution: [RatingDistributionBucket] = []
    ) {
        self.averageRating = averageRating
        self.ratingCount = ratingCount
        self.diaryCount = diaryCount
        self.reviewCount = reviewCount
        self.likedCount = likedCount
        self.ratingDistribution = ratingDistribution
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        averageRating = try container.decodeIfPresent(String.self, forKey: .averageRating)
        ratingCount = try container.decode(Int.self, forKey: .ratingCount)
        diaryCount = try container.decode(Int.self, forKey: .diaryCount)
        reviewCount = try container.decode(Int.self, forKey: .reviewCount)
        likedCount = try container.decode(Int.self, forKey: .likedCount)
        ratingDistribution = try container.decodeIfPresent([RatingDistributionBucket].self, forKey: .ratingDistribution) ?? []
    }
}

struct RatingDistributionBucket: Codable, Hashable {
    let rating: String
    let count: Int
}

struct ExternalRating: Codable, Identifiable, Hashable {
    let source: String
    let value: String
    let voteCount: Int?
    let maxValue: String?
    let url: String?

    var id: String { source }

    var destinationURL: URL? {
        guard
            let url,
            let destination = URL(string: url),
            let scheme = destination.scheme?.lowercased(),
            ["http", "https"].contains(scheme),
            destination.host != nil
        else {
            return nil
        }
        return destination
    }
}

enum MediaExternalRatingsPreparationState: String, Codable, Hashable {
    case ready
    case pending
    case degraded
}

struct MediaExternalRatingsPreparation: Codable, Hashable {
    let state: MediaExternalRatingsPreparationState
    let retryAfterSeconds: Int

    static let ready = MediaExternalRatingsPreparation(
        state: .ready,
        retryAfterSeconds: 2
    )
}

struct MediaExternalRatingsResponse: Codable, Hashable {
    let externalRatings: [ExternalRating]
    let externalRatingsPreparation: MediaExternalRatingsPreparation
}

struct MediaReview: Codable, Identifiable, Hashable {
    let id: Int
    let user: UserSummary
    let rating: String?
    let reviewTitle: String?
    let review: String
    let containsSpoilers: Bool
    var likeCount: Int
    var viewerHasLiked: Bool
    let consumedAt: String?
    let createdAt: String?
}

/// Someone the viewer follows, on a title's page: their log, or where they stand without one.
struct MediaFriend: Codable, Identifiable, Hashable {
    let user: UserSummary
    let diaryEntryId: Int?
    let consumedAt: String?
    let rating: String?
    let liked: Bool
    let isRewatch: Bool
    let reviewTitle: String?
    let review: String
    let containsSpoilers: Bool
    let status: String?
    let progressLabel: String?
    /// Their current rating, which is what the ratings curve counts. `rating` is their log's.
    var titleRating: String?

    var id: Int { user.id }
}

struct MediaFriendsResponse: Codable, Equatable {
    let count: Int
    let results: [MediaFriend]
}

struct AniListReviewPage: Codable, Equatable {
    let currentPage: Int
    let nextPage: Int?
    let results: [AniListReview]
}

struct AniListReview: Codable, Identifiable, Hashable {
    let id: String
    let user: AniListReviewUser
    let score: Int?
    let summary: String?
    let body: String
    let communityRating: Int?
    let communityRatingCount: Int?
    let url: String?
    let createdAt: String?
}

struct AniListReviewUser: Codable, Hashable {
    let id: String
    let name: String
    let avatarUrl: String?
    let profileUrl: String?
}

struct LikeState: Codable, Equatable {
    let liked: Bool
    let likeCount: Int
}

struct CreditPerson: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let personSource: String?
    let role: String?
    let character: String?
    let imageUrl: String?

    init(
        id: String,
        name: String,
        personSource: String? = nil,
        role: String?,
        character: String?,
        imageUrl: String?
    ) {
        self.id = id
        self.name = name
        self.personSource = personSource
        self.role = role
        self.character = character
        self.imageUrl = imageUrl
    }

    var personRef: PersonRef? {
        guard let personSource, !personSource.isEmpty, !id.isEmpty else { return nil }
        return PersonRef(source: personSource, id: id)
    }
}

struct RelatedMediaSection: Codable, Identifiable, Hashable {
    let id: String
    let title: String
    let items: [MediaSummary]
    let completion: CompletionProgress?

    init(
        id: String,
        title: String,
        items: [MediaSummary],
        completion: CompletionProgress? = nil
    ) {
        self.id = id
        self.title = title
        self.items = items
        self.completion = completion
    }
}

struct EpisodeSummary: Codable, Identifiable, Hashable {
    let episodeNumber: Int
    let title: String
    let overview: String?
    let airDate: String?
    let runtime: String?
    let imageUrl: String?
    let rating: String?
    /// The viewer's watched state for this episode (plan section 2.3.3). `rating` stays the provider's vote.
    var tv: TVEpisodeState? = nil

    var id: Int { episodeNumber }
}

struct SeasonSummary: Codable, Identifiable, Hashable {
    let seasonNumber: Int
    let title: String
    let episodeCount: Int?
    let imageUrl: String?
    let releaseDate: String?
    let completion: CompletionProgress?
    /// The viewer's season card state (plan section 2.3.3, card variant).
    var tv: TVSeasonState? = nil

    var id: Int { seasonNumber }
}

enum JSONValue: Codable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value.")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value):
            try container.encode(value)
        case let .number(value):
            try container.encode(value)
        case let .bool(value):
            try container.encode(value)
        case let .object(value):
            try container.encode(value)
        case let .array(value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

extension JSONValue {
    var stringValue: String? {
        if case let .string(value) = self {
            return value
        }
        return nil
    }
}

import Foundation

protocol AuthRepository {
    /// Whether a session is stored. Throws when the Keychain can't be read (the device is locked, say), which
    /// says nothing either way: callers must not treat it as "signed out".
    var hasStoredTokens: Bool { get throws }
    /// The user the stored tokens were issued to, read from the token itself without verifying it. nil when
    /// there are none, they can't be read, or they carry no user.
    var storedUserID: Int? { get }
    func login(usernameOrEmail: String, password: String) async throws -> AuthUser
    func register(username: String, email: String, password: String) async throws -> AuthUser
    func refresh() async throws
    /// Ends the session on this device at once. Revoking it on the server carries on in the background.
    func logout() async
    #if DEBUG
    /// Signs in as a local backend's passwordless dev user (`scripts/ios/local-backend.sh`).
    func devSignIn() async throws -> AuthUser
    #endif
}

extension AuthRepository {
    var storedUserID: Int? { nil }

    #if DEBUG
    func devSignIn() async throws -> AuthUser {
        throw APIError.httpStatus(404, nil)
    }
    #endif
}

protocol MediaRepository {
    func meta() async throws -> MetaResponse
    func search(query: String, mediaType: String) async throws -> [MediaSummary]
    func searchAll(query: String) async throws -> MediaSearchResponse
    /// The same search as it fills: the whole list again each time more types are in, until none are pending.
    func searchAllInSteps(query: String) -> AsyncThrowingStream<MediaSearchResponse, Error>
    func discover(_ request: MediaDiscoverRequest) async throws -> PagedResponse<MediaSummary>
    func detail(ref: MediaRef) async throws -> MediaDetail
    func enrichedMusicDetail(ref: MediaRef) async throws -> MediaDetail
    func series(ref: SeriesRef) async throws -> SeriesDetail
    func externalRatings(ref: MediaRef) async throws -> MediaExternalRatingsResponse
    func setLiked(ref: MediaRef, liked: Bool) async throws -> MediaLikeResponse
    func reviews(ref: MediaRef) async throws -> [MediaReview]
    func reviewPage(ref: MediaRef, page: String?) async throws -> PagedResponse<MediaReview>
    func community(ref: MediaRef) async throws -> CommunityStats
    /// Gives the title its share link, keeping `card` (the link card, a JPEG) as its picture.
    func share(ref: MediaRef, card: Data?) async throws -> ShareLinkResponse
    func friends(ref: MediaRef) async throws -> MediaFriendsResponse
    func lists(ref: MediaRef) async throws -> MediaLists
    func anilistReviews(ref: MediaRef, page: Int) async throws -> AniListReviewPage
    func posters(ref: MediaRef) async throws -> [PosterOption]
    func savePoster(ref: MediaRef, posterURL: String) async throws -> PosterSaveResponse
    func backdrops(ref: MediaRef) async throws -> [PosterOption]
    func saveBackdrop(ref: MediaRef, backdropURL: String) async throws -> BackdropSaveResponse
    func homePicture() async throws -> HomePictureResponse
    func setHomePicture(ref: MediaRef, backdropURL: String) async throws -> HomePictureResponse
    func logos(ref: MediaRef) async throws -> [LogoOption]
    func saveLogo(ref: MediaRef, logoURL: String) async throws -> LogoSaveResponse
    func bookEditions(ref: MediaRef) async throws -> BookEditionList
    func saveBookEdition(ref: MediaRef, request: BookEditionSaveRequest) async throws -> BookEditionState
    func clearBookEdition(ref: MediaRef) async throws -> BookEditionState
    func scanBook(ref: MediaRef, isbn: String) async throws -> BookScanResult
    func findBook(isbn: String) async throws -> BookScanResult
    func resetPoster(ref: MediaRef) async throws -> PosterSaveResponse
}

protocol MusicRepository {
    func recordingDetail(album: MediaRef, recordingMbid: String) async throws -> MusicRecordingDetail
}

protocol PeopleRepository {
    func search(query: String) async throws -> PersonSearchResponse
    func detail(ref: PersonRef) async throws -> PersonDetail
    func detail(ref: PersonRef, filter: MediaFilterState) async throws -> PersonDetail
    func detail(
        ref: PersonRef,
        filter: MediaFilterState,
        creditsPage: Int?
    ) async throws -> PersonDetail
}

protocol CompanyRepository {
    func detail(ref: CompanyRef) async throws -> CompanyDetail
    func filterOptions(ref: CompanyRef) async throws -> MediaFilterOptionsResponse
    func catalog(
        ref: CompanyRef,
        role: CompanyCatalogRole,
        page: String?,
        filter: MediaFilterState
    ) async throws -> CompanyCatalogPage
}

extension CompanyRepository {
    func catalog(ref: CompanyRef, role: CompanyCatalogRole, page: String?) async throws -> CompanyCatalogPage {
        try await catalog(ref: ref, role: role, page: page, filter: MediaFilterState())
    }
}

extension PeopleRepository {
    func detail(ref: PersonRef, filter: MediaFilterState) async throws -> PersonDetail {
        try await detail(ref: ref)
    }

    func detail(
        ref: PersonRef,
        filter: MediaFilterState,
        creditsPage: Int?
    ) async throws -> PersonDetail {
        try await detail(ref: ref, filter: filter)
    }
}

extension MediaRepository {
    func searchAll(query: String) async throws -> MediaSearchResponse {
        MediaSearchResponse(results: try await search(query: query, mediaType: APIConstants.allMedia))
    }

    func searchAllInSteps(query: String) -> AsyncThrowingStream<MediaSearchResponse, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    continuation.yield(try await searchAll(query: query))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func share(ref _: MediaRef, card _: Data?) async throws -> ShareLinkResponse {
        throw APIError.invalidResponse
    }

    func discover(_ request: MediaDiscoverRequest) async throws -> PagedResponse<MediaSummary> {
        fatalError("Not implemented")
    }

    func enrichedMusicDetail(ref: MediaRef) async throws -> MediaDetail {
        try await detail(ref: ref)
    }

    func externalRatings(ref: MediaRef) async throws -> MediaExternalRatingsResponse {
        let detail = try await detail(ref: ref)
        return MediaExternalRatingsResponse(
            externalRatings: detail.externalRatings ?? [],
            externalRatingsPreparation: detail.externalRatingsPreparation ?? .ready
        )
    }

    func series(ref _: SeriesRef) async throws -> SeriesDetail {
        fatalError("Not implemented")
    }

    func setLiked(ref: MediaRef, liked: Bool) async throws -> MediaLikeResponse {
        fatalError("Not implemented")
    }

    func reviewPage(ref: MediaRef, page _: String?) async throws -> PagedResponse<MediaReview> {
        let reviews = try await reviews(ref: ref)
        return PagedResponse(count: reviews.count, next: nil, previous: nil, results: reviews)
    }

    func anilistReviews(ref _: MediaRef, page: Int) async throws -> AniListReviewPage {
        AniListReviewPage(currentPage: page, nextPage: nil, results: [])
    }

    func community(ref _: MediaRef) async throws -> CommunityStats {
        throw APIError.httpStatus(501, nil)
    }

    func friends(ref _: MediaRef) async throws -> MediaFriendsResponse {
        MediaFriendsResponse(count: 0, results: [])
    }

    func lists(ref _: MediaRef) async throws -> MediaLists {
        MediaLists()
    }

    func bookEditions(ref _: MediaRef) async throws -> BookEditionList {
        throw APIError.httpStatus(501, nil)
    }

    func saveBookEdition(ref _: MediaRef, request _: BookEditionSaveRequest) async throws -> BookEditionState {
        throw APIError.httpStatus(501, nil)
    }

    func clearBookEdition(ref _: MediaRef) async throws -> BookEditionState {
        throw APIError.httpStatus(501, nil)
    }

    func scanBook(ref _: MediaRef, isbn _: String) async throws -> BookScanResult {
        throw APIError.httpStatus(501, nil)
    }

    func findBook(isbn _: String) async throws -> BookScanResult {
        throw APIError.httpStatus(501, nil)
    }

    func resetPoster(ref _: MediaRef) async throws -> PosterSaveResponse {
        throw APIError.httpStatus(501, nil)
    }
}

protocol TrackingRepository {
    /// The same list reads for someone else's titles (`/users/<username>/tracking/`), for their In Progress rail.
    func owned(by username: String) -> TrackingRepository
    func list(mediaType: String, page: String?, status: String?, query: String?) async throws -> PagedResponse<LibraryItem>
    func list(mediaType: String, page: String?, filter: MediaFilterState) async throws -> PagedResponse<LibraryItem>
    func detail(ref: MediaRef) async throws -> TrackingState
    func update(ref: MediaRef, request: TrackingWriteRequest) async throws -> TrackingState
    func delete(ref: MediaRef) async throws
    func consume(ref: MediaRef, consumedAt: Date?) async throws -> TrackingState
    func watchSeason(source: String, mediaId: String, seasonNumber: Int) async throws -> TrackingState
    func watchEpisode(
        source: String,
        mediaId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        watchedAt: Date?
    ) async throws -> TrackingState
    func updateBookProgress(source: String, mediaId: String, progressType: String, value: Decimal, notes: String) async throws -> TrackingState
    /// The same save on the day the progress sheet's date row named (`progressed_on`, "YYYY-MM-DD"); nil is today.
    func updateBookProgress(source: String, mediaId: String, progressType: String, value: Decimal, notes: String, progressedOn: String?) async throws -> TrackingState
    /// The progress sheet's save: a place, a note (AC-11), or both.
    func updateBookProgress(source: String, mediaId: String, request: BookProgressRequest) async throws -> TrackingState
    func completeBook(source: String, mediaId: String, completedAt: Date?) async throws -> TrackingState
    // The actions and deletes below return nil when the server answers 204 (the item is no longer tracked).
    func performBookAction(source: String, mediaId: String, action: String, request: BookActionRequest) async throws -> TrackingState?
    func undoBookRead(source: String, mediaId: String) async throws -> TrackingState?
    func updateBookJourney(source: String, mediaId: String, journeyId: Int, request: BookJourneyWriteRequest) async throws -> TrackingState
    func deleteBookJourney(source: String, mediaId: String, journeyId: Int) async throws -> TrackingState?
    func completeBook(source: String, mediaId: String, request: BookCompletionWriteRequest) async throws -> BookCompletionResponse
    func updateSeriesProgress(ref: MediaRef, value: Int, mutationId: UUID) async throws -> TrackingState
    func updateSeriesProgress(ref: MediaRef, value: Int, mutationId: UUID, progressedOn: String?) async throws -> TrackingState
    func updateSeriesProgress(ref: MediaRef, request: SeriesProgressRequest) async throws -> TrackingState
    func performSeriesAction(ref: MediaRef, action: String, request: BookActionRequest) async throws -> TrackingState?
    func updateSeriesAttempt(ref: MediaRef, attemptId: Int, request: BookJourneyWriteRequest) async throws -> TrackingState
    func deleteSeriesAttempt(ref: MediaRef, attemptId: Int) async throws -> TrackingState?
    func completeSeries(ref: MediaRef, request: SeriesCompletionWriteRequest) async throws -> BookCompletionResponse
    func performGameAction(ref: MediaRef, action: String, request: BookActionRequest) async throws -> TrackingState?
    func updateGamePlaythrough(ref: MediaRef, playthroughId: Int, request: GamePlaythroughWriteRequest) async throws -> TrackingState
    func deleteGamePlaythrough(ref: MediaRef, playthroughId: Int) async throws -> TrackingState?
    func completeGame(ref: MediaRef, request: GameCompletionWriteRequest) async throws -> BookCompletionResponse
    /// `POST tracking/{source}/tv/{id}/actions/{action}/` (plan section 2.3.7).
    func performTVAction(source: String, mediaId: String, action: TVAction, request: TVActionRequest) async throws -> TVActionResponse
    /// Continue Watching: shows in Watching with an aired up next, in the server's order (TV-701).
    func continueWatching(page: String?) async throws -> PagedResponse<LibraryItem>
    /// `POST tracking/{source}/anime/{id}/actions/{action}/`: TV's route with no season.
    func performAnimeAction(source: String, mediaId: String, action: TVAction, request: TVActionRequest) async throws -> TVActionResponse
    /// In progress for anime: titles in Watching with an aired up next, in the server's order (AN-701).
    func continueWatchingAnime(page: String?) async throws -> PagedResponse<LibraryItem>
    /// A title's state and rows, for Home's sheet: `GET tracking/{source}/anime/{id}/rows/` (AN-701).
    func animeRows(ref: MediaRef) async throws -> AnimeRowsResponse
    /// Home's Up next: dated TV and anime episodes that haven't aired yet, soonest first (UN-001).
    func upNext() async throws -> [UpNextItem]
}

extension TrackingRepository {
    func performTVAction(source _: String, mediaId _: String, action _: TVAction, request _: TVActionRequest) async throws -> TVActionResponse {
        fatalError("Not implemented")
    }

    func continueWatching(page: String?) async throws -> PagedResponse<LibraryItem> {
        try await list(mediaType: "tv", page: page, status: InProgressLibraryLoader.status, query: nil)
    }

    func performAnimeAction(source _: String, mediaId _: String, action _: TVAction, request _: TVActionRequest) async throws -> TVActionResponse {
        fatalError("Not implemented")
    }

    func continueWatchingAnime(page: String?) async throws -> PagedResponse<LibraryItem> {
        try await list(mediaType: "anime", page: page, status: InProgressLibraryLoader.status, query: nil)
    }

    func animeRows(ref _: MediaRef) async throws -> AnimeRowsResponse {
        fatalError("Not implemented")
    }

    /// A repository with no Up next has nothing coming up.
    func upNext() async throws -> [UpNextItem] {
        []
    }

    func updateSeriesProgress(ref _: MediaRef, value _: Int, mutationId _: UUID) async throws -> TrackingState { fatalError("Not implemented") }
    /// A repository that doesn't take a date saves on today, as before.
    func updateSeriesProgress(ref: MediaRef, value: Int, mutationId: UUID, progressedOn _: String?) async throws -> TrackingState {
        try await updateSeriesProgress(ref: ref, value: value, mutationId: mutationId)
    }
    func updateBookProgress(source: String, mediaId: String, progressType: String, value: Decimal, notes: String, progressedOn _: String?) async throws -> TrackingState {
        try await updateBookProgress(source: source, mediaId: mediaId, progressType: progressType, value: value, notes: notes)
    }
    /// A repository that doesn't take a note saves the number alone.
    func updateBookProgress(source: String, mediaId: String, request: BookProgressRequest) async throws -> TrackingState {
        try await updateBookProgress(
            source: source, mediaId: mediaId, progressType: request.progressType, value: request.value ?? 0,
            notes: request.notes, progressedOn: request.progressedOn
        )
    }
    func updateSeriesProgress(ref: MediaRef, request: SeriesProgressRequest) async throws -> TrackingState {
        try await updateSeriesProgress(
            ref: ref, value: request.value ?? 0, mutationId: request.mutationId, progressedOn: request.progressedOn
        )
    }
    func performSeriesAction(ref _: MediaRef, action _: String, request _: BookActionRequest) async throws -> TrackingState? { fatalError("Not implemented") }
    func updateSeriesAttempt(ref _: MediaRef, attemptId _: Int, request _: BookJourneyWriteRequest) async throws -> TrackingState { fatalError("Not implemented") }
    func deleteSeriesAttempt(ref _: MediaRef, attemptId _: Int) async throws -> TrackingState? { fatalError("Not implemented") }
    func completeSeries(ref _: MediaRef, request _: SeriesCompletionWriteRequest) async throws -> BookCompletionResponse { fatalError("Not implemented") }
    func performGameAction(ref: MediaRef, action: String, request: BookActionRequest) async throws -> TrackingState? { fatalError("Not implemented") }
    func updateGamePlaythrough(ref: MediaRef, playthroughId: Int, request: GamePlaythroughWriteRequest) async throws -> TrackingState { fatalError("Not implemented") }
    func deleteGamePlaythrough(ref: MediaRef, playthroughId: Int) async throws -> TrackingState? { fatalError("Not implemented") }
    func completeGame(ref: MediaRef, request: GameCompletionWriteRequest) async throws -> BookCompletionResponse { fatalError("Not implemented") }
    func delete(ref _: MediaRef) async throws {
        fatalError("Not implemented")
    }

    func list(mediaType: String, page: String?, filter: MediaFilterState) async throws -> PagedResponse<LibraryItem> {
        try await list(
            mediaType: mediaType,
            page: page,
            status: filter.status,
            query: filter.q.isEmpty ? nil : filter.q
        )
    }

    func list(mediaType: String, page: String?, status: String?) async throws -> PagedResponse<LibraryItem> {
        try await list(mediaType: mediaType, page: page, status: status, query: nil)
    }

    func list(mediaType: String, page: String?) async throws -> PagedResponse<LibraryItem> {
        try await list(mediaType: mediaType, page: page, status: nil, query: nil)
    }

    func watchEpisode(
        source _: String,
        mediaId _: String,
        seasonNumber _: Int,
        episodeNumber _: Int,
        watchedAt _: Date?
    ) async throws -> TrackingState {
        fatalError("Not implemented")
    }

    func performBookAction(source _: String, mediaId _: String, action _: String, request _: BookActionRequest) async throws -> TrackingState? {
        fatalError("Not implemented")
    }

    func undoBookRead(source _: String, mediaId _: String) async throws -> TrackingState? {
        fatalError("Not implemented")
    }

    func updateBookJourney(source _: String, mediaId _: String, journeyId _: Int, request _: BookJourneyWriteRequest) async throws -> TrackingState {
        fatalError("Not implemented")
    }

    func deleteBookJourney(source _: String, mediaId _: String, journeyId _: Int) async throws -> TrackingState? {
        fatalError("Not implemented")
    }

    func completeBook(source _: String, mediaId _: String, request _: BookCompletionWriteRequest) async throws -> BookCompletionResponse {
        fatalError("Not implemented")
    }
}

protocol DiaryRepository {
    func list(filter: MediaFilterState) async throws -> [DiaryEntry]
    func list(filter: DiaryFilter) async throws -> [DiaryEntry]
    func list(tag: String?) async throws -> [DiaryEntry]
    func page(filter: MediaFilterState, page: String?) async throws -> PagedResponse<DiaryEntry>
    func recent(limit: Int) async throws -> [DiaryEntry]
    func detail(id: Int) async throws -> DiaryEntry
    func create(_ request: DiaryEntryWriteRequest) async throws -> DiaryEntry
    func update(id: Int, request: DiaryEntryUpdateRequest) async throws -> DiaryEntry
    func delete(id: Int) async throws
    /// Deletes a TV log. When the deletion would unmark episodes and `expectedVersion` is stale, the server answers
    /// 409 `tv_state_changed` and changes nothing (TV-406, TV-705).
    func delete(id: Int, expectedVersion: Int?, mutationId: UUID?) async throws
    /// Creates a TV log and returns the write envelope its response adds (`tv`, `finished`, `earlier_unwatched`).
    func createTV(_ request: DiaryEntryWriteRequest) async throws -> (DiaryEntry, TVWriteEnvelope)
    func setLike(entryId: Int, liked: Bool) async throws -> LikeState
    /// Gives the log its share link, keeping `card` (the link card, a JPEG) when there is one.
    func share(entryId: Int, card: Data?) async throws -> ShareLinkResponse
    /// What a share link opens: the log, or the card it was sent with.
    func resolveShareLink(_ url: URL) async throws -> ShareLinkResolution
    func tags(query: String, mine: Bool) async throws -> [DiaryTagSuggestion]
    func tags(query: String) async throws -> [DiaryTagSuggestion]
    func allTags(mine: Bool) async throws -> [DiaryTagSuggestion]
    /// Every tag with the titles of its newest logs, for the Tags page.
    func allTagsWithMedia(mine: Bool) async throws -> [DiaryTagSuggestion]
    /// The same reads for someone else's diary (`/users/<username>/diary/`), for their profile pages.
    func owned(by username: String) -> DiaryRepository
}

protocol ActivityRepository {
    func userActivity(username: String, limit: Int) async throws -> [ActivityItem]
    func userActivityPage(username: String, pageSize: Int, cursorLink: String?) async throws -> ActivityCursorResponse
    /// A profile's Activity list, read as the Diary reads: the filter goes with every page, because the cursor holds
    /// only the place.
    func userActivityList(
        username: String,
        filter: ActivityListFilter,
        pageSize: Int,
        cursorLink: String?
    ) async throws -> ActivityCursorResponse
    /// The activity of the people the signed-in user follows, newest first.
    func feedPage(pageSize: Int, cursorLink: String?) async throws -> ActivityCursorResponse
    /// A day's progress, as its own page reads it.
    func progressPost(id: Int) async throws -> ActivityItem
    /// The titles a Planning row counted (AC-8). `mediaType` is the row's, so a filtered row opens what it counted.
    func planningTitles(id: Int, mediaType: String?) async throws -> PlanningDay
    /// Fixes an older row's number (AC-9). The row's page again, or nil when the fix left the day with no row.
    func fixProgress(id: Int, request: ProgressEditRequest) async throws -> ActivityItem?
    /// Takes back the newest row (AC-9).
    func deleteProgress(id: Int) async throws
    func setLike(post: ActivityPostRef, liked: Bool) async throws -> LikeState
    /// All of a post's comments, oldest first.
    func comments(post: ActivityPostRef) async throws -> [PostComment]
    /// Comments on the post, or replies to `parentId`, a comment on it.
    /// Sending again under the same mutation ID returns the comment it already posted.
    func addComment(post: ActivityPostRef, body: String, parentId: Int?, mutationId: UUID) async throws -> PostComment
    func deleteComment(id: Int) async throws
}

extension ActivityRepository {
    func userActivityList(
        username: String,
        filter _: ActivityListFilter,
        pageSize: Int,
        cursorLink: String?
    ) async throws -> ActivityCursorResponse {
        try await userActivityPage(username: username, pageSize: pageSize, cursorLink: cursorLink)
    }

    func progressPost(id _: Int) async throws -> ActivityItem {
        fatalError("Not implemented")
    }

    func planningTitles(id _: Int, mediaType _: String?) async throws -> PlanningDay {
        fatalError("Not implemented")
    }

    func fixProgress(id _: Int, request _: ProgressEditRequest) async throws -> ActivityItem? {
        fatalError("Not implemented")
    }

    func deleteProgress(id _: Int) async throws {
        fatalError("Not implemented")
    }

    func setLike(post _: ActivityPostRef, liked _: Bool) async throws -> LikeState {
        fatalError("Not implemented")
    }

    func comments(post _: ActivityPostRef) async throws -> [PostComment] {
        []
    }

    func addComment(post _: ActivityPostRef, body _: String, parentId _: Int?, mutationId _: UUID) async throws -> PostComment {
        fatalError("Not implemented")
    }

    func deleteComment(id _: Int) async throws {
        fatalError("Not implemented")
    }

    func userActivityPage(username: String, pageSize: Int, cursorLink _: String?) async throws -> ActivityCursorResponse {
        ActivityCursorResponse(
            nextCursor: nil,
            previousCursor: nil,
            results: try await userActivity(username: username, limit: pageSize)
        )
    }

    func feedPage(pageSize _: Int, cursorLink _: String?) async throws -> ActivityCursorResponse {
        ActivityCursorResponse(nextCursor: nil, previousCursor: nil, results: [])
    }
}

extension DiaryRepository {
    func list(filter: MediaFilterState) async throws -> [DiaryEntry] {
        var page: String?
        var entries: [DiaryEntry] = []

        repeat {
            let response = try await self.page(filter: filter, page: page)
            entries += response.results
            page = APIPageCursor.nextPage(from: response.next)
        } while page != nil

        return entries
    }

    func page(filter: MediaFilterState, page: String?) async throws -> PagedResponse<DiaryEntry> {
        let results = try await list(filter: DiaryFilter(
            tag: filter.tag,
            itemId: filter.itemId,
            hasReview: filter.hasReview,
            liked: filter.liked
        ))
        return PagedResponse(count: results.count, next: nil, previous: nil, results: results)
    }

    func list(filter: DiaryFilter) async throws -> [DiaryEntry] {
        try await list(tag: filter.tag)
    }

    func list() async throws -> [DiaryEntry] {
        try await list(tag: nil)
    }

    func recent(limit: Int) async throws -> [DiaryEntry] {
        guard limit > 0 else { return [] }
        return Array(try await list().prefix(limit))
    }

    func update(id: Int, request: DiaryEntryUpdateRequest) async throws -> DiaryEntry {
        fatalError("Not implemented")
    }

    func delete(id: Int) async throws {
        fatalError("Not implemented")
    }

    func delete(id: Int, expectedVersion _: Int?, mutationId _: UUID?) async throws {
        try await delete(id: id)
    }

    func createTV(_ request: DiaryEntryWriteRequest) async throws -> (DiaryEntry, TVWriteEnvelope) {
        let entry = try await create(request)
        return (entry, TVWriteEnvelope(diaryEntry: entry))
    }

    func tags(query: String, mine: Bool) async throws -> [DiaryTagSuggestion] {
        try await tags(query: query)
    }

    func allTags(mine: Bool) async throws -> [DiaryTagSuggestion] {
        try await tags(query: "", mine: mine)
    }

    func allTagsWithMedia(mine: Bool) async throws -> [DiaryTagSuggestion] {
        try await allTags(mine: mine)
    }

    func owned(by _: String) -> DiaryRepository {
        self
    }

    func share(entryId _: Int, card _: Data?) async throws -> ShareLinkResponse {
        throw APIError.invalidResponse
    }

    func resolveShareLink(_: URL) async throws -> ShareLinkResolution {
        throw APIError.invalidResponse
    }
}

extension TrackingRepository {
    func owned(by _: String) -> TrackingRepository {
        self
    }
}

extension ProfileRepository {
    func likedMedia(username _: String?) async throws -> [MediaSummary] {
        try await likedMedia()
    }
}

extension ListRepository {
    func lists(ownedBy _: String) async throws -> [CustomListSummary] {
        try await list()
    }
}

/// `/users/<username>/<path>`, or `/<path>` for the signed-in user.
func userScopedPath(_ path: String, username: String?) -> String {
    guard let username else { return "/\(path)" }
    let escaped = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
    return "/users/\(escaped)/\(path)"
}

struct DiaryFilter: Equatable {
    var tag: String? = nil
    var itemId: Int? = nil
    var hasReview = false
    var liked = false
}

protocol ProfileRepository {
    func me() async throws -> UserProfile
    func profile(username: String) async throws -> UserProfile
    func statsSummary(username: String?, period: StatsPeriod) async throws -> StatsSummary
    /// The v2 stats page (`schema=2`) for one period and tab; `mediaType` nil is Global.
    func statsSummary(username: String?, period: StatsPeriod, mediaType: String?) async throws -> StatsPage
    /// The profile's This Year section (STAT-312): this year's Global numbers and the wall's posters.
    func statsYear(username: String?) async throws -> ProfileYear
    /// The profile's signature (STAT-313): every rating of all time on Global, in the Stats page's ten buckets.
    func statsRatings(username: String?) async throws -> ProfileRatings
    func statsMostLogged(
        username: String?,
        period: StatsPeriod,
        mediaType: String?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsMostLoggedItem>
    /// Most logged's show-all pages, folded to the show (`schema=2`, STAT-310).
    func statsMostLoggedTitles(
        username: String?,
        period: StatsPeriod,
        mediaType: String?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsMostLoggedTitle>
    /// Highest rated's show-all pages (STAT-310).
    func statsHighestRated(
        username: String?,
        period: StatsPeriod,
        mediaType: String?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsRatedTitle>
    /// Collections' show-all pages (STAT-310). The lifetime groups have no dates; the in-range
    /// groups send `period`'s.
    func statsCollections(
        username: String?,
        mediaType: String,
        group: StatsCollectionGroup,
        period: StatsPeriod?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<MediaSeriesSummary>
    /// People's show-all pages (STAT-219, STAT-310): one role of one type tab, by titles or by
    /// average stars.
    func statsPeople(
        username: String?,
        period: StatsPeriod,
        mediaType: String,
        role: String,
        sort: StatsPeopleSort,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsPersonRow>
    func likedMedia() async throws -> [MediaSummary]
    /// Someone else's liked media; nil is your own.
    func likedMedia(username: String?) async throws -> [MediaSummary]
    func updateProfile(_ request: ProfileUpdateRequest) async throws -> UserProfile
    func uploadAvatar(imageData: Data, fileName: String, mimeType: String) async throws -> String?
    func deleteAvatar() async throws -> String?
    func saveProfileBackdrop(ref: MediaRef, backdropURL: String) async throws -> ProfileBackdropSaveResponse
    func clearProfileBackdrop() async throws -> ProfileBackdropSaveResponse
    func updatePreferences(_ request: PreferencesUpdateRequest) async throws -> UserPreferences
    func changePassword(_ request: PasswordChangeRequest) async throws
    /// Replaces the Hall of Fame with these picks, in crown order.
    func saveHallOfFame(refs: [MediaRef]) async throws -> [MediaSummary]
    /// Gives the profile its share link, keeping `card` (the link card, a JPEG) when it's your own.
    func share(username: String, card: Data?) async throws -> ShareLinkResponse
}

extension ProfileRepository {
    func profile(username: String) async throws -> UserProfile {
        fatalError("Not implemented")
    }

    func share(username _: String, card _: Data?) async throws -> ShareLinkResponse {
        throw APIError.invalidResponse
    }

    func likedMedia() async throws -> [MediaSummary] {
        fatalError("Not implemented")
    }

    func statsSummary(username: String?, period: StatsPeriod) async throws -> StatsSummary {
        fatalError("Not implemented")
    }

    /// Fakes that don't stub it show no This Year section: the profile treats a cancelled load as nothing new.
    func statsYear(username: String?) async throws -> ProfileYear {
        throw CancellationError()
    }

    /// Fakes that don't stub it show no signature, as with This Year.
    func statsRatings(username: String?) async throws -> ProfileRatings {
        throw CancellationError()
    }

    /// Repositories that only know the legacy call answer with the legacy fallback page.
    func statsSummary(username: String?, period: StatsPeriod, mediaType: String?) async throws -> StatsPage {
        StatsPage(legacy: try await statsSummary(username: username, period: period), mediaType: mediaType)
    }

    func statsMostLogged(
        username: String?,
        period: StatsPeriod,
        mediaType: String?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsMostLoggedItem> {
        fatalError("Not implemented")
    }

    func statsMostLoggedTitles(
        username: String?,
        period: StatsPeriod,
        mediaType: String?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsMostLoggedTitle> {
        fatalError("Not implemented")
    }

    func statsHighestRated(
        username: String?,
        period: StatsPeriod,
        mediaType: String?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsRatedTitle> {
        fatalError("Not implemented")
    }

    func statsCollections(
        username: String?,
        mediaType: String,
        group: StatsCollectionGroup,
        period: StatsPeriod?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<MediaSeriesSummary> {
        fatalError("Not implemented")
    }

    func statsPeople(
        username: String?,
        period: StatsPeriod,
        mediaType: String,
        role: String,
        sort: StatsPeopleSort,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsPersonRow> {
        fatalError("Not implemented")
    }

    /// A lifetime group's pages, with no dates.
    func statsCollections(
        username: String?,
        mediaType: String,
        group: StatsCollectionGroup,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<MediaSeriesSummary> {
        try await statsCollections(
            username: username, mediaType: mediaType, group: group, period: nil, page: page, pageSize: pageSize
        )
    }
}

protocol ListRepository {
    func list(membershipFor ref: MediaRef?) async throws -> [CustomListSummary]
    func list() async throws -> [CustomListSummary]
    /// The lists of `username` that you may see.
    func lists(ownedBy username: String) async throws -> [CustomListSummary]
    func peopleLists(membershipFor ref: PersonRef) async throws -> [CustomListSummary]
    func featured() async throws -> [CustomListSummary]
    /// The Search landing's featured shelves.
    func featuredShelves() async throws -> FeaturedShelvesResponse
    /// One media type's featured lists, one shelf per kind (`"mixed"` for Across Media).
    func featuredShelves(mediaType: String) async throws -> FeaturedShelvesResponse
    /// The day's worldwide Trending, for Home's Trending tile.
    func trending() async throws -> WorldTrendingResponse
    /// A source's page: its name, icon and every featured list it made (`FeaturedSource.slug`).
    func featuredSource(slug: String) async throws -> FeaturedSourceProfile
    func detail(id: Int) async throws -> CustomListDetail
    /// The lists of the user `owner` (a username) that carry `tag`: the list page's tag links.
    func tagged(_ tag: String, owner: String, page: String?) async throws -> PagedResponse<CustomListSummary>
    /// Your lists (or `username`'s), sorted and filtered on the server. Visibility only counts for your own.
    func lists(ownedBy username: String?, browse: ListBrowseState) async throws -> [CustomListSummary]
    func tagged(_ tag: String, owner: String, page: String?, browse: ListBrowseState) async throws -> PagedResponse<CustomListSummary>
    func create(_ request: CustomListWriteRequest) async throws -> CustomListSummary
    func update(id: Int, _ request: CustomListWriteRequest) async throws -> CustomListDetail
    func delete(id: Int) async throws
    func addItem(listId: Int, ref: MediaRef) async throws -> MediaSummary
    func items(listId: Int, page: String?, filter: MediaFilterState) async throws -> PagedResponse<MediaSummary>
    func removeItem(listId: Int, itemId: Int) async throws
    func reorderItems(listId: Int, itemIds: [Int]) async throws -> CustomListDetail
    func people(listId: Int, page: String?) async throws -> PagedResponse<PersonListEntry>
    func addPerson(listId: Int, ref: PersonRef) async throws -> PersonListEntry
    func removePerson(listId: Int, entryId: Int) async throws
    func reorderPeople(listId: Int, entryIds: [Int]) async throws -> CustomListDetail
    /// Gives the list its share link, keeping `card` (the link card, a JPEG) when it's your own.
    func share(listId: Int, card: Data?) async throws -> ShareLinkResponse
}

extension ListRepository {
    func share(listId _: Int, card _: Data?) async throws -> ShareLinkResponse {
        throw APIError.invalidResponse
    }

    func list() async throws -> [CustomListSummary] {
        try await list(membershipFor: nil)
    }

    func items(listId: Int, page: String?, filter: MediaFilterState) async throws -> PagedResponse<MediaSummary> {
        let detail = try await detail(id: listId)
        return PagedResponse(count: detail.items.count, next: nil, previous: nil, results: detail.items)
    }

    func featured() async throws -> [CustomListSummary] {
        []
    }

    func tagged(_ tag: String, owner: String, page: String?) async throws -> PagedResponse<CustomListSummary> {
        PagedResponse(count: 0, next: nil, previous: nil, results: [])
    }

    func lists(ownedBy username: String?, browse _: ListBrowseState) async throws -> [CustomListSummary] {
        if let username {
            return try await lists(ownedBy: username)
        }
        return try await list()
    }

    func tagged(_ tag: String, owner: String, page: String?, browse _: ListBrowseState) async throws -> PagedResponse<CustomListSummary> {
        try await tagged(tag, owner: owner, page: page)
    }

    /// Without a shelves endpoint, featured lists are grouped by their preview items' media types.
    func featuredShelves() async throws -> FeaturedShelvesResponse {
        FeaturedShelvesResponse.legacy(try await featured())
    }

    func featuredShelves(mediaType: String) async throws -> FeaturedShelvesResponse {
        FeaturedShelvesResponse.legacy(try await featured(), mediaType: mediaType)
    }

    func trending() async throws -> WorldTrendingResponse {
        WorldTrendingResponse(day: nil, results: [])
    }

    /// Without source pages, a source has none (as an older server answers).
    func featuredSource(slug: String) async throws -> FeaturedSourceProfile {
        throw APIError.httpStatus(404, nil)
    }
}

protocol FilterOptionsRepository {
    func options(scope: MediaFilterScope, filter: MediaFilterState) async throws -> MediaFilterOptionsResponse
}

/// The user's streaming country and services (docs/streaming-availability-contract.md).
protocol StreamingRepository {
    func regions() async throws -> [StreamingRegion]
    /// The country's service catalog, popular first. A nil region asks for the user's effective country.
    func providers(region: String?) async throws -> [StreamingProvider]
    func preferences() async throws -> StreamingPreferences
    func savePreferences(_ request: StreamingPreferencesUpdateRequest) async throws -> StreamingPreferences
}

protocol ImportRepository {
    /// Each file goes with an upload ID: sending it again under the same one returns the import it already started.
    func queueLetterboxdImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse
    func queueStoryGraphImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse
    /// The export's shelves that need their owner to say what they are.
    func goodreadsShelves(fileData: Data, fileName: String) async throws -> [GoodreadsShelf]
    func queueGoodreadsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        shelfStatuses: [String: String],
        uploadId: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse
    func queueMarginsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse
    func queueMyAnimeListImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse
    func importTaskStatus(taskId: String) async throws -> ImportTaskStatus
    /// Each source's newest import, for the Imports rows in Settings.
    func importSources() async throws -> [ImportSourceSummary]
    /// A source's imports, newest first: its History.
    func importRuns(source: String) async throws -> [ImportRun]
    /// One import with what it couldn't find: the Done screen.
    func importRun(id: Int) async throws -> ImportRun
    /// Puts what the file had on a title the import couldn't find onto the one its owner picked.
    func resolveUnmatched(id: Int, title: MediaSummary) async throws -> ImportResolveResponse
    func replacePreview(source: String) async throws -> ImportReplacePreview
    func registerLiveActivity(taskId: String, registration: LiveActivityRegistration) async throws
}

struct AppRepositories {
    let auth: AuthRepository
    let media: MediaRepository
    let music: MusicRepository
    let people: PeopleRepository
    let companies: CompanyRepository
    let tracking: TrackingRepository
    let diary: DiaryRepository
    let activity: ActivityRepository
    let profile: ProfileRepository
    let lists: ListRepository
    let filterOptions: FilterOptionsRepository
    let imports: ImportRepository
    let streaming: StreamingRepository
    let social: SocialRepository
    let ai: AIRepository

    init(
        auth: AuthRepository,
        media: MediaRepository,
        music: MusicRepository,
        people: PeopleRepository = APIPeopleRepository(client: AppEnvironment.apiClient),
        companies: CompanyRepository = APICompanyRepository(client: AppEnvironment.apiClient),
        tracking: TrackingRepository,
        diary: DiaryRepository,
        activity: ActivityRepository,
        profile: ProfileRepository,
        lists: ListRepository,
        filterOptions: FilterOptionsRepository = APIFilterOptionsRepository(client: AppEnvironment.apiClient),
        imports: ImportRepository,
        streaming: StreamingRepository = APIStreamingRepository(client: AppEnvironment.apiClient),
        social: SocialRepository = APISocialRepository(client: AppEnvironment.apiClient),
        ai: AIRepository = APIAIRepository(client: AppEnvironment.apiClient)
    ) {
        self.auth = auth
        self.media = media
        self.music = music
        self.people = people
        self.companies = companies
        self.tracking = tracking
        self.diary = diary
        self.activity = activity
        self.profile = profile
        self.lists = lists
        self.filterOptions = filterOptions
        self.imports = imports
        self.streaming = streaming
        self.social = social
        self.ai = ai
    }

    static func current() -> AppRepositories {
        live()
    }

    static func live(client: APIClient = AppEnvironment.apiClient) -> AppRepositories {
        AppRepositories(
            auth: APIAuthRepository(service: AuthService(client: client), tokenStore: client.tokenProvider),
            media: APIMediaRepository(client: client),
            music: APIMusicRepository(client: client),
            people: APIPeopleRepository(client: client),
            companies: APICompanyRepository(client: client),
            tracking: APITrackingRepository(client: client),
            diary: APIDiaryRepository(client: client),
            activity: APIActivityRepository(client: client),
            profile: APIProfileRepository(client: client),
            lists: APIListRepository(client: client),
            filterOptions: APIFilterOptionsRepository(client: client),
            imports: APIImportRepository(client: client),
            streaming: APIStreamingRepository(client: client),
            social: APISocialRepository(client: client),
            ai: APIAIRepository(client: client)
        )
    }
}

struct APIAuthRepository: AuthRepository {
    let service: AuthService
    let tokenStore: KeychainTokenStore

    var hasStoredTokens: Bool {
        get throws {
            // Either token proves there is a session. A lookup that fails proves nothing, so it only matters
            // when the other one didn't settle the question.
            var failure: Error?
            for load in [tokenStore.loadRefreshToken, tokenStore.loadAccessToken] {
                do {
                    if try load() != nil { return true }
                } catch {
                    failure = error
                }
            }
            if let failure { throw failure }
            return false
        }
    }

    var storedUserID: Int? {
        let tokens = [tokenStore.refreshToken, tokenStore.accessToken].compactMap { $0 }
        return tokens.lazy.compactMap(JWTExpiry.userID(of:)).first
    }

    func login(usernameOrEmail: String, password: String) async throws -> AuthUser {
        try await service.login(usernameOrEmail: usernameOrEmail, password: password)
    }

    func register(username: String, email: String, password: String) async throws -> AuthUser {
        try await service.register(username: username, email: email, password: password)
    }

    func refresh() async throws {
        try await service.refresh()
    }

    func logout() async {
        await service.logout()
    }

    #if DEBUG
    func devSignIn() async throws -> AuthUser {
        try await service.devSignIn()
    }
    #endif
}

struct APIMediaRepository: MediaRepository {
    let client: APIClient

    func meta() async throws -> MetaResponse {
        try await client.get("/meta/", authenticated: true)
    }

    func search(query: String, mediaType: String) async throws -> [MediaSummary] {
        let response: PagedResponse<MediaSummary> = try await client.get(
            "/media/search/",
            query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "media_type", value: mediaType),
            ],
            authenticated: true
        )
        return response.results
    }

    func searchAll(query: String) async throws -> MediaSearchResponse {
        try await client.get(
            "/media/search/",
            query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "scope", value: APIConstants.allMedia),
            ],
            authenticated: true,
            requestTimeout: 12
        )
    }

    func searchAllInSteps(query: String) -> AsyncThrowingStream<MediaSearchResponse, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let bytes = try await client.stream(
                        "/media/search/",
                        query: [
                            URLQueryItem(name: "q", value: query),
                            URLQueryItem(name: "scope", value: APIConstants.allMedia),
                            URLQueryItem(name: "stream", value: "1"),
                        ],
                        requestTimeout: 12
                    )
                    // Server-sent events: each list is one "data: {...}" line. A server that doesn't stream yet
                    // answers with one whole list, also on a line of its own.
                    for try await line in bytes.lines where !line.isEmpty {
                        let list = line.hasPrefix("data:") ? line.dropFirst("data:".count) : line[...]
                        continuation.yield(try JSONDecoder.api.decode(MediaSearchResponse.self, from: Data(list.utf8)))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func discover(_ request: MediaDiscoverRequest) async throws -> PagedResponse<MediaSummary> {
        try await client.get(
            "/media/discover/",
            query: request.queryItems,
            authenticated: true
        )
    }

    func detail(ref: MediaRef) async throws -> MediaDetail {
        var query: [URLQueryItem] = []
        if ref.mediaType != "season", let seasonNumber = ref.seasonNumber {
            query.append(URLQueryItem(name: "season_number", value: String(seasonNumber)))
        }
        if let episodeNumber = ref.episodeNumber {
            query.append(URLQueryItem(name: "episode_number", value: String(episodeNumber)))
        }
        let path: String
        if ref.mediaType == "music" && ref.source == "musicbrainz" {
            path = "/media/musicbrainz/music/\(ref.mediaId)/basic/"
        } else if ref.mediaType == "season", let seasonNumber = ref.seasonNumber {
            path = "/media/\(ref.source)/tv/\(ref.mediaId)/seasons/\(seasonNumber)/"
        } else {
            path = "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/"
        }
        return try await client.get(
            path,
            query: query,
            authenticated: client.tokenProvider.accessToken != nil
        )
    }

    func enrichedMusicDetail(ref: MediaRef) async throws -> MediaDetail {
        try await client.get(
            "/media/musicbrainz/music/\(ref.mediaId)/enrichment/",
            authenticated: client.tokenProvider.accessToken != nil,
            requestTimeout: 30
        )
    }

    func series(ref: SeriesRef) async throws -> SeriesDetail {
        try await client.get(
            "/series/\(ref.source)/\(ref.id)/",
            authenticated: client.tokenProvider.accessToken != nil
        )
    }

    func externalRatings(ref: MediaRef) async throws -> MediaExternalRatingsResponse {
        var query: [URLQueryItem] = []
        if let seasonNumber = ref.seasonNumber {
            query.append(URLQueryItem(name: "season_number", value: String(seasonNumber)))
        }
        if let episodeNumber = ref.episodeNumber {
            query.append(URLQueryItem(name: "episode_number", value: String(episodeNumber)))
        }
        return try await client.get(
            "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/external-ratings/",
            query: query,
            authenticated: client.tokenProvider.accessToken != nil
        )
    }

    func setLiked(ref: MediaRef, liked: Bool) async throws -> MediaLikeResponse {
        let request = HallOfFameItemWriteRequest(ref: ref)
        if liked {
            return try await client.post("/me/liked-media/", body: request, authenticated: true)
        }
        return try await client.delete("/me/liked-media/", body: request, authenticated: true)
    }

    func reviews(ref: MediaRef) async throws -> [MediaReview] {
        try await reviewPage(ref: ref, page: nil).results
    }

    func reviewPage(ref: MediaRef, page: String?) async throws -> PagedResponse<MediaReview> {
        var query = [
            URLQueryItem(name: "sort", value: "popular"),
        ]
        if let page {
            query.append(URLQueryItem(name: "page", value: page))
        }
        if let seasonNumber = ref.seasonNumber {
            query.append(URLQueryItem(name: "season_number", value: String(seasonNumber)))
        }
        if let episodeNumber = ref.episodeNumber {
            query.append(URLQueryItem(name: "episode_number", value: String(episodeNumber)))
        }
        do {
            let mediaType = ref.mediaType == "season" ? "tv" : ref.mediaType
            return try await client.get(
                "/media/\(ref.source)/\(mediaType)/\(ref.mediaId)/reviews/",
                query: query,
                authenticated: client.tokenProvider.accessToken != nil
            )
        } catch APIError.httpStatus(404, _), APIError.httpStatus(501, _) {
            return PagedResponse(count: 0, next: nil, previous: nil, results: [])
        }
    }

    func community(ref: MediaRef) async throws -> CommunityStats {
        var query: [URLQueryItem] = []
        if let seasonNumber = ref.seasonNumber {
            query.append(URLQueryItem(name: "season_number", value: String(seasonNumber)))
        }
        if let episodeNumber = ref.episodeNumber {
            query.append(URLQueryItem(name: "episode_number", value: String(episodeNumber)))
        }
        return try await client.get(
            "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/community/",
            query: query,
            authenticated: client.tokenProvider.accessToken != nil
        )
    }

    func share(ref: MediaRef, card: Data?) async throws -> ShareLinkResponse {
        let path = "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/share/"
        let place = TitleSharePlace(seasonNumber: ref.seasonNumber, episodeNumber: ref.episodeNumber)
        guard let card else {
            return try await client.post(path, body: place, authenticated: true)
        }
        var fields: [String: String] = [:]
        if let seasonNumber = ref.seasonNumber { fields["season_number"] = String(seasonNumber) }
        if let episodeNumber = ref.episodeNumber { fields["episode_number"] = String(episodeNumber) }
        return try await client.uploadMultipart(
            path,
            formFields: fields,
            fileFieldName: "picture",
            fileName: "card.jpg",
            fileData: card,
            mimeType: "image/jpeg",
            authenticated: true
        )
    }

    func friends(ref: MediaRef) async throws -> MediaFriendsResponse {
        var query: [URLQueryItem] = []
        if let seasonNumber = ref.seasonNumber {
            query.append(URLQueryItem(name: "season_number", value: String(seasonNumber)))
        }
        if let episodeNumber = ref.episodeNumber {
            query.append(URLQueryItem(name: "episode_number", value: String(episodeNumber)))
        }
        do {
            return try await client.get(
                "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/friends/",
                query: query,
                authenticated: true
            )
        } catch APIError.httpStatus(404, _), APIError.httpStatus(501, _) {
            return MediaFriendsResponse(count: 0, results: [])
        }
    }

    func lists(ref: MediaRef) async throws -> MediaLists {
        var query: [URLQueryItem] = []
        if let seasonNumber = ref.seasonNumber {
            query.append(URLQueryItem(name: "season_number", value: String(seasonNumber)))
        }
        if let episodeNumber = ref.episodeNumber {
            query.append(URLQueryItem(name: "episode_number", value: String(episodeNumber)))
        }
        do {
            return try await client.get(
                "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/lists/",
                query: query,
                authenticated: true
            )
        } catch APIError.httpStatus(404, _), APIError.httpStatus(501, _) {
            // A server from before this.
            return MediaLists()
        }
    }

    func anilistReviews(ref: MediaRef, page: Int) async throws -> AniListReviewPage {
        try await client.get(
            "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/anilist-reviews/",
            query: [URLQueryItem(name: "page", value: String(page))],
            authenticated: client.tokenProvider.accessToken != nil
        )
    }

    func posters(ref: MediaRef) async throws -> [PosterOption] {
        var query: [URLQueryItem] = []
        if ref.mediaType == "season", let seasonNumber = ref.seasonNumber {
            query.append(URLQueryItem(name: "season_number", value: String(seasonNumber)))
        }
        let response: PosterOptionsResponse = try await client.get(
            "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/posters/",
            query: query,
            authenticated: true
        )
        return response.posters
    }

    func bookEditions(ref: MediaRef) async throws -> BookEditionList {
        try await client.get("/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/editions/", authenticated: true)
    }

    func saveBookEdition(ref: MediaRef, request: BookEditionSaveRequest) async throws -> BookEditionState {
        try await client.put(
            "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/edition/",
            body: request,
            authenticated: true
        )
    }

    func clearBookEdition(ref: MediaRef) async throws -> BookEditionState {
        try await client.delete("/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/edition/", authenticated: true)
    }

    func scanBook(ref: MediaRef, isbn: String) async throws -> BookScanResult {
        try await client.get(
            "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/editions/isbn/\(isbn)/",
            authenticated: true
        )
    }

    func findBook(isbn: String) async throws -> BookScanResult {
        try await client.get("/media/book/isbn/\(isbn)/", authenticated: true)
    }

    func resetPoster(ref: MediaRef) async throws -> PosterSaveResponse {
        try await client.delete("/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/poster/", authenticated: true)
    }

    func savePoster(ref: MediaRef, posterURL: String) async throws -> PosterSaveResponse {
        try await client.put(
            "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/poster/",
            body: PosterSaveRequest(
                posterUrl: posterURL,
                seasonNumber: ref.mediaType == "season" ? ref.seasonNumber : nil
            ),
            authenticated: true
        )
    }

    func backdrops(ref: MediaRef) async throws -> [PosterOption] {
        var query: [URLQueryItem] = []
        if ["season", "episode"].contains(ref.mediaType), let seasonNumber = ref.seasonNumber {
            query.append(URLQueryItem(name: "season_number", value: String(seasonNumber)))
        }
        if ref.mediaType == "episode", let episodeNumber = ref.episodeNumber {
            query.append(URLQueryItem(name: "episode_number", value: String(episodeNumber)))
        }
        let response: BackdropOptionsResponse = try await client.get(
            "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/backdrops/",
            query: query,
            authenticated: true
        )
        return response.backdrops
    }

    func saveBackdrop(ref: MediaRef, backdropURL: String) async throws -> BackdropSaveResponse {
        try await client.put(
            "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/backdrop/",
            body: BackdropSaveRequest(
                backdropUrl: backdropURL,
                seasonNumber: ["season", "episode"].contains(ref.mediaType) ? ref.seasonNumber : nil,
                episodeNumber: ref.mediaType == "episode" ? ref.episodeNumber : nil
            ),
            authenticated: true
        )
    }

    func homePicture() async throws -> HomePictureResponse {
        try await client.get("/home-picture/", authenticated: true)
    }

    func setHomePicture(ref: MediaRef, backdropURL: String) async throws -> HomePictureResponse {
        try await client.put(
            "/home-picture/",
            body: HomePictureSaveRequest(ref: ref, backdropUrl: backdropURL),
            authenticated: true
        )
    }

    func logos(ref: MediaRef) async throws -> [LogoOption] {
        let response: LogoOptionsResponse = try await client.get(
            "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/logos/",
            authenticated: true
        )
        return response.logos
    }

    func saveLogo(ref: MediaRef, logoURL: String) async throws -> LogoSaveResponse {
        try await client.put(
            "/media/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/logo/",
            body: LogoSaveRequest(logoUrl: logoURL),
            authenticated: true
        )
    }
}

struct APIMusicRepository: MusicRepository {
    let client: APIClient

    func recordingDetail(album: MediaRef, recordingMbid: String) async throws -> MusicRecordingDetail {
        try await client.get(
            "/media/\(album.source)/\(album.mediaType)/\(album.mediaId)/recordings/\(recordingMbid)/",
            authenticated: client.tokenProvider.accessToken != nil
        )
    }
}

struct APIPeopleRepository: PeopleRepository {
    let client: APIClient

    func search(query: String) async throws -> PersonSearchResponse {
        try await client.get(
            "/people/search/",
            query: [URLQueryItem(name: "q", value: query)],
            authenticated: true
        )
    }

    func detail(ref: PersonRef) async throws -> PersonDetail {
        try await detail(ref: ref, filter: MediaFilterState())
    }

    func detail(ref: PersonRef, filter: MediaFilterState) async throws -> PersonDetail {
        try await detail(ref: ref, filter: filter, creditsPage: nil)
    }

    func detail(
        ref: PersonRef,
        filter: MediaFilterState,
        creditsPage: Int?
    ) async throws -> PersonDetail {
        var query = filter.queryItems()
        if let creditsPage {
            query.append(URLQueryItem(name: "credits_page", value: String(creditsPage)))
        }
        return try await client.get(
            "/people/\(ref.source)/\(ref.id)/",
            query: query,
            authenticated: client.tokenProvider.accessToken != nil
        )
    }
}

struct APICompanyRepository: CompanyRepository {
    let client: APIClient

    func detail(ref: CompanyRef) async throws -> CompanyDetail {
        try await client.get(
            "/companies/\(ref.source)/\(ref.companyId)/",
            authenticated: client.tokenProvider.accessToken != nil
        )
    }

    func filterOptions(ref: CompanyRef) async throws -> MediaFilterOptionsResponse {
        let endpoint = ref.isAnimeStudio ? "anime-options" : "game-options"
        return try await client.get(
            "/companies/\(ref.source)/\(ref.companyId)/\(endpoint)/",
            authenticated: client.tokenProvider.accessToken != nil
        )
    }

    func catalog(
        ref: CompanyRef,
        role: CompanyCatalogRole,
        page: String?,
        filter: MediaFilterState
    ) async throws -> CompanyCatalogPage {
        let isAnimeCatalog = ref.isAnimeStudio && role == .studio
        var query = isAnimeCatalog ? [] : [URLQueryItem(name: "role", value: role.rawValue)]
        query += filter.queryItems(page: page)
        return try await client.get(
            "/companies/\(ref.source)/\(ref.companyId)/\(isAnimeCatalog ? "anime" : "games")/",
            query: query,
            authenticated: client.tokenProvider.accessToken != nil
        )
    }
}

struct APITrackingRepository: TrackingRepository {
    let client: APIClient
    /// Someone else's titles, read-only; nil is your own.
    var username: String? = nil

    func owned(by username: String) -> TrackingRepository {
        APITrackingRepository(client: client, username: username)
    }

    func list(mediaType: String, page: String?, status: String? = nil, query searchQuery: String? = nil) async throws -> PagedResponse<LibraryItem> {
        var filter = MediaFilterState(q: searchQuery ?? "")
        filter.status = status
        return try await list(mediaType: mediaType, page: page, filter: filter)
    }

    func list(mediaType: String, page: String?, filter: MediaFilterState) async throws -> PagedResponse<LibraryItem> {
        return try await client.get(
            userScopedPath("tracking/", username: username),
            query: filter.queryItems(page: page, mediaType: mediaType),
            authenticated: true
        )
    }

    func update(ref: MediaRef, request: TrackingWriteRequest) async throws -> TrackingState {
        try await client.patch(
            "/tracking/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/",
            body: request,
            authenticated: true
        )
    }

    func delete(ref: MediaRef) async throws {
        let _: EmptyResponse = try await client.delete(
            "/tracking/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/",
            authenticated: true
        )
    }

    func detail(ref: MediaRef) async throws -> TrackingState {
        var query: [URLQueryItem] = []
        if let seasonNumber = ref.seasonNumber {
            query.append(URLQueryItem(name: "season_number", value: String(seasonNumber)))
        }
        if let episodeNumber = ref.episodeNumber {
            query.append(URLQueryItem(name: "episode_number", value: String(episodeNumber)))
        }
        return try await client.get(
            "/tracking/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/",
            query: query,
            authenticated: true
        )
    }

    func consume(ref: MediaRef, consumedAt: Date?) async throws -> TrackingState {
        try await client.post(
            "/tracking/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/actions/consume/",
            body: TrackingConsumeRequest(consumedAt: consumedAt),
            authenticated: true
        )
    }

    func watchSeason(source: String, mediaId: String, seasonNumber: Int) async throws -> TrackingState {
        try await client.post(
            "/tracking/\(source)/tv/\(mediaId)/seasons/\(seasonNumber)/watch/",
            body: EmptyResponse(),
            authenticated: true
        )
    }

    func watchEpisode(
        source: String,
        mediaId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        watchedAt: Date?
    ) async throws -> TrackingState {
        try await client.post(
            "/tracking/\(source)/tv/\(mediaId)/seasons/\(seasonNumber)/episodes/\(episodeNumber)/watch/",
            body: EpisodeWatchRequest(watchedAt: watchedAt),
            authenticated: true
        )
    }

    func performGameAction(ref: MediaRef, action: String, request: BookActionRequest) async throws -> TrackingState? {
        try await client.post("/tracking/\(ref.source)/game/\(ref.mediaId)/actions/\(action)/", body: request, authenticated: true)
    }

    func updateGamePlaythrough(ref: MediaRef, playthroughId: Int, request: GamePlaythroughWriteRequest) async throws -> TrackingState {
        try await client.patch("/tracking/\(ref.source)/game/\(ref.mediaId)/playthroughs/\(playthroughId)/", body: request, authenticated: true)
    }

    func deleteGamePlaythrough(ref: MediaRef, playthroughId: Int) async throws -> TrackingState? {
        try await client.delete("/tracking/\(ref.source)/game/\(ref.mediaId)/playthroughs/\(playthroughId)/", authenticated: true)
    }

    func completeGame(ref: MediaRef, request: GameCompletionWriteRequest) async throws -> BookCompletionResponse {
        try await client.post("/tracking/\(ref.source)/game/\(ref.mediaId)/complete/", body: request, authenticated: true)
    }

    func performTVAction(source: String, mediaId: String, action: TVAction, request: TVActionRequest) async throws -> TVActionResponse {
        try await client.post(
            "/tracking/\(source)/tv/\(mediaId)/actions/\(action.rawValue)/",
            body: request,
            authenticated: true
        )
    }

    func continueWatching(page: String?) async throws -> PagedResponse<LibraryItem> {
        try await continueWatching(mediaType: "tv", page: page)
    }

    func performAnimeAction(source: String, mediaId: String, action: TVAction, request: TVActionRequest) async throws -> TVActionResponse {
        try await client.post(
            "/tracking/\(source)/anime/\(mediaId)/actions/\(action.rawValue)/",
            body: request,
            authenticated: true
        )
    }

    func continueWatchingAnime(page: String?) async throws -> PagedResponse<LibraryItem> {
        // A server older than this build reads the status and ignores `continue_watching` for anime.
        try await continueWatching(mediaType: "anime", status: InProgressLibraryLoader.status, page: page)
    }

    func animeRows(ref: MediaRef) async throws -> AnimeRowsResponse {
        try await client.get("/tracking/\(ref.source)/anime/\(ref.mediaId)/rows/", authenticated: true)
    }

    func upNext() async throws -> [UpNextItem] {
        let response: UpNextResponse = try await client.get("/tracking/up-next/", authenticated: true)
        return response.results
    }

    private func continueWatching(mediaType: String, status: String? = nil, page: String?) async throws -> PagedResponse<LibraryItem> {
        var query = [
            URLQueryItem(name: "media_type", value: mediaType),
            URLQueryItem(name: "continue_watching", value: "true"),
        ]
        if let status {
            query.append(URLQueryItem(name: "status", value: status))
        }
        if let page {
            query.append(URLQueryItem(name: "page", value: page))
        }
        return try await client.get(userScopedPath("tracking/", username: username), query: query, authenticated: true)
    }

    func updateBookProgress(source: String, mediaId: String, progressType: String, value: Decimal, notes: String) async throws -> TrackingState {
        try await updateBookProgress(
            source: source, mediaId: mediaId, progressType: progressType, value: value, notes: notes, progressedOn: nil
        )
    }

    func updateBookProgress(source: String, mediaId: String, progressType: String, value: Decimal, notes: String, progressedOn: String?) async throws -> TrackingState {
        try await updateBookProgress(source: source, mediaId: mediaId, request: BookProgressRequest(
            progressType: progressType, value: value, notes: notes, progressedOn: progressedOn
        ))
    }

    func updateBookProgress(source: String, mediaId: String, request: BookProgressRequest) async throws -> TrackingState {
        try await client.post("/tracking/\(source)/book/\(mediaId)/progress/", body: request, authenticated: true)
    }

    func completeBook(source: String, mediaId: String, completedAt: Date?) async throws -> TrackingState {
        try await client.post(
            "/tracking/\(source)/book/\(mediaId)/complete/",
            body: BookCompleteRequest(completedAt: completedAt),
            authenticated: true
        )
    }

    func performBookAction(source: String, mediaId: String, action: String, request: BookActionRequest) async throws -> TrackingState? {
        try await client.post(
            "/tracking/\(source)/book/\(mediaId)/actions/\(action)/",
            body: request,
            authenticated: true
        )
    }

    func undoBookRead(source: String, mediaId: String) async throws -> TrackingState? {
        try await client.post(
            "/tracking/\(source)/book/\(mediaId)/actions/undo_read/",
            body: BookActionRequest(),
            authenticated: true
        )
    }

    func updateBookJourney(source: String, mediaId: String, journeyId: Int, request: BookJourneyWriteRequest) async throws -> TrackingState {
        try await client.patch(
            "/tracking/\(source)/book/\(mediaId)/journeys/\(journeyId)/",
            body: request,
            authenticated: true
        )
    }

    func deleteBookJourney(source: String, mediaId: String, journeyId: Int) async throws -> TrackingState? {
        try await client.delete(
            "/tracking/\(source)/book/\(mediaId)/journeys/\(journeyId)/",
            authenticated: true
        )
    }

    func completeBook(source: String, mediaId: String, request: BookCompletionWriteRequest) async throws -> BookCompletionResponse {
        try await client.post(
            "/tracking/\(source)/book/\(mediaId)/complete/",
            body: request,
            authenticated: true
        )
    }

    func updateSeriesProgress(ref: MediaRef, value: Int, mutationId: UUID) async throws -> TrackingState {
        try await updateSeriesProgress(ref: ref, value: value, mutationId: mutationId, progressedOn: nil)
    }

    func updateSeriesProgress(ref: MediaRef, value: Int, mutationId: UUID, progressedOn: String?) async throws -> TrackingState {
        try await updateSeriesProgress(ref: ref, request: SeriesProgressRequest(
            value: value, mutationId: mutationId, progressedOn: progressedOn
        ))
    }

    func updateSeriesProgress(ref: MediaRef, request: SeriesProgressRequest) async throws -> TrackingState {
        try await client.post(
            "/tracking/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/progress/", body: request, authenticated: true
        )
    }

    func performSeriesAction(ref: MediaRef, action: String, request: BookActionRequest) async throws -> TrackingState? {
        try await client.post(
            "/tracking/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/actions/\(action)/",
            body: request,
            authenticated: true
        )
    }

    func updateSeriesAttempt(ref: MediaRef, attemptId: Int, request: BookJourneyWriteRequest) async throws -> TrackingState {
        try await client.patch(
            "/tracking/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/journeys/\(attemptId)/",
            body: request,
            authenticated: true
        )
    }

    func deleteSeriesAttempt(ref: MediaRef, attemptId: Int) async throws -> TrackingState? {
        try await client.delete(
            "/tracking/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/journeys/\(attemptId)/",
            authenticated: true
        )
    }

    func completeSeries(ref: MediaRef, request: SeriesCompletionWriteRequest) async throws -> BookCompletionResponse {
        try await client.post(
            "/tracking/\(ref.source)/\(ref.mediaType)/\(ref.mediaId)/complete/",
            body: request,
            authenticated: true
        )
    }
}

struct APIDiaryRepository: DiaryRepository {
    let client: APIClient
    /// Someone else's diary; nil is your own. Their entries open and like through the usual `/diary/<id>/`.
    var username: String? = nil

    func owned(by username: String) -> DiaryRepository {
        APIDiaryRepository(client: client, username: username)
    }

    func list(tag: String? = nil) async throws -> [DiaryEntry] {
        try await list(filter: DiaryFilter(tag: tag))
    }

    func list(filter: DiaryFilter) async throws -> [DiaryEntry] {
        var mediaFilter = MediaFilterState()
        mediaFilter.tag = filter.tag
        mediaFilter.itemId = filter.itemId
        mediaFilter.hasReview = filter.hasReview
        mediaFilter.liked = filter.liked
        return try await list(filter: mediaFilter)
    }

    func page(filter: MediaFilterState, page: String?) async throws -> PagedResponse<DiaryEntry> {
        var query = filter.queryItems(page: page)
        query.append(URLQueryItem(name: "page_size", value: "100"))
        return try await client.get(userScopedPath("diary/", username: username), query: query, authenticated: true)
    }

    func recent(limit: Int) async throws -> [DiaryEntry] {
        guard limit > 0 else { return [] }
        let response: PagedResponse<DiaryEntry> = try await client.get(
            userScopedPath("diary/", username: username),
            authenticated: true
        )
        return Array(response.results.prefix(limit))
    }

    func detail(id: Int) async throws -> DiaryEntry {
        try await client.get("/diary/\(id)/", authenticated: true)
    }

    func create(_ request: DiaryEntryWriteRequest) async throws -> DiaryEntry {
        try await client.post("/diary/", body: request, authenticated: true)
    }

    func update(id: Int, request: DiaryEntryUpdateRequest) async throws -> DiaryEntry {
        try await client.patch("/diary/\(id)/", body: request, authenticated: true)
    }

    func delete(id: Int) async throws {
        try await delete(id: id, expectedVersion: nil, mutationId: nil)
    }

    func delete(id: Int, expectedVersion: Int?, mutationId: UUID?) async throws {
        var query: [URLQueryItem] = []
        if let expectedVersion {
            query.append(URLQueryItem(name: "expected_version", value: String(expectedVersion)))
        }
        if let mutationId {
            query.append(URLQueryItem(name: "mutation_id", value: mutationId.uuidString.lowercased()))
        }
        do {
            let _: EmptyResponse = try await client.delete("/diary/\(id)/", query: query, authenticated: true)
        } catch APIError.httpStatus(404, _) {
            // A retry after a lost response has already achieved the requested state.
        }
    }

    func createTV(_ request: DiaryEntryWriteRequest) async throws -> (DiaryEntry, TVWriteEnvelope) {
        let entry = try await create(request)
        return (entry, TVWriteEnvelope(diaryEntry: entry))
    }

    func share(entryId: Int, card: Data?) async throws -> ShareLinkResponse {
        guard let card else {
            return try await client.post("/diary/\(entryId)/share/", body: EmptyResponse(), authenticated: true)
        }
        return try await client.uploadMultipart(
            "/diary/\(entryId)/share/",
            formFields: [:],
            fileFieldName: "picture",
            fileName: "card.jpg",
            fileData: card,
            mimeType: "image/jpeg",
            authenticated: true
        )
    }

    func resolveShareLink(_ url: URL) async throws -> ShareLinkResolution {
        try await client.get(
            "/share/resolve/",
            query: [URLQueryItem(name: "url", value: url.absoluteString)],
            authenticated: true
        )
    }

    func setLike(entryId: Int, liked: Bool) async throws -> LikeState {
        if liked {
            return try await client.post(
                "/diary/\(entryId)/like/",
                body: EmptyResponse(),
                authenticated: true
            )
        }
        return try await client.delete("/diary/\(entryId)/like/", authenticated: true)
    }

    func tags(query: String) async throws -> [DiaryTagSuggestion] {
        try await tags(query: query, mine: false)
    }

    func tags(query: String, mine: Bool) async throws -> [DiaryTagSuggestion] {
        var queryItems = query.isEmpty ? [] : [URLQueryItem(name: "q", value: query)]
        if mine {
            queryItems.append(URLQueryItem(name: "mine", value: "true"))
        }
        let response: DiaryTagSuggestionsResponse = try await client.get(
            "/diary/tags/",
            query: queryItems,
            authenticated: true
        )
        return response.results
    }

    func allTags(mine: Bool) async throws -> [DiaryTagSuggestion] {
        try await allTags(mine: mine, withMedia: false)
    }

    func allTagsWithMedia(mine: Bool) async throws -> [DiaryTagSuggestion] {
        try await allTags(mine: mine, withMedia: true)
    }

    private func allTags(mine: Bool, withMedia: Bool) async throws -> [DiaryTagSuggestion] {
        var queryItems = [URLQueryItem(name: "all", value: "true")]
        if mine {
            queryItems.append(URLQueryItem(name: "mine", value: "true"))
        }
        if withMedia {
            queryItems.append(URLQueryItem(name: "media", value: "true"))
        }
        let response: DiaryTagSuggestionsResponse = try await client.get(
            userScopedPath("diary/tags/", username: username),
            query: queryItems,
            authenticated: true
        )
        return response.results
    }
}

enum APIPageCursor {
    static func nextPage(from next: String?) -> String? {
        guard let next, let url = URL(string: next) else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first { $0.name == "page" }?
            .value
    }
}

/// Re-fetches a paged list from its first page through the page that covers `count` results, so a screen can
/// refresh what it already shows after a write elsewhere. The caller swaps all the pages in at once: reloading
/// only the first page would shrink a list scrolled far down to 25 rows and leave the screen blank.
enum PagedReload {
    /// `fetch` gets each page's cursor (nil for the first); it can throw `CancellationError` to stop early.
    static func pages<Page>(
        covering count: Int,
        resultCount: (Page) -> Int,
        next: (Page) -> String?,
        fetch: (String?) async throws -> Page
    ) async throws -> [Page] {
        var pages: [Page] = []
        var cursor: String?
        var loaded = 0
        repeat {
            let page = try await fetch(cursor)
            pages.append(page)
            loaded += resultCount(page)
            cursor = APIPageCursor.nextPage(from: next(page))
        } while cursor != nil && loaded < count
        return pages
    }

    static func pages<Item>(
        covering count: Int,
        fetch: (String?) async throws -> PagedResponse<Item>
    ) async throws -> [PagedResponse<Item>] {
        try await pages(covering: count, resultCount: { $0.results.count }, next: { $0.next }, fetch: fetch)
    }
}

struct APIActivityRepository: ActivityRepository {
    let client: APIClient

    func userActivity(username: String, limit: Int) async throws -> [ActivityItem] {
        let response = try await userActivityPage(username: username, pageSize: limit, cursorLink: nil)
        return Array(response.results.prefix(limit))
    }

    func userActivityPage(username: String, pageSize: Int, cursorLink: String?) async throws -> ActivityCursorResponse {
        var query = [URLQueryItem(name: "page_size", value: String(pageSize))]
        if let cursor = Self.cursorValue(from: cursorLink) {
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }

        let response: ActivityCursorResponse = try await client.get(
            "/users/\(username)/activity/",
            query: query,
            authenticated: true
        )
        return response
    }

    func userActivityList(
        username: String,
        filter: ActivityListFilter,
        pageSize: Int,
        cursorLink: String?
    ) async throws -> ActivityCursorResponse {
        var query = [URLQueryItem(name: "page_size", value: String(pageSize))] + filter.queryItems
        // Only a plain list takes Planning rows; a list opened from a number always adds up to its number.
        if filter.asksForPlanning {
            query.append(URLQueryItem(name: "include", value: "planning"))
        }
        if let cursor = Self.cursorValue(from: cursorLink) {
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }
        return try await client.get("/users/\(username)/activity/", query: query, authenticated: true)
    }

    func feedPage(pageSize: Int, cursorLink: String?) async throws -> ActivityCursorResponse {
        // Only a build that asks gets a day of Planning adds (AC-8): older builds would print it as "shared activity".
        var query = [
            URLQueryItem(name: "page_size", value: String(pageSize)),
            URLQueryItem(name: "include", value: "planning"),
        ]
        if let cursor = Self.cursorValue(from: cursorLink) {
            query.append(URLQueryItem(name: "cursor", value: cursor))
        }
        return try await client.get("/feed/", query: query, authenticated: true)
    }

    func progressPost(id: Int) async throws -> ActivityItem {
        try await client.get("/progress/\(id)/", authenticated: true)
    }

    func planningTitles(id: Int, mediaType: String?) async throws -> PlanningDay {
        var query: [URLQueryItem] = []
        if let mediaType {
            query.append(URLQueryItem(name: "media_type", value: mediaType))
        }
        return try await client.get("/planning/\(id)/", query: query, authenticated: true)
    }

    func fixProgress(id: Int, request: ProgressEditRequest) async throws -> ActivityItem? {
        try await client.patch("/progress/\(id)/", body: request, authenticated: true)
    }

    func deleteProgress(id: Int) async throws {
        let _: EmptyResponse = try await client.delete("/progress/\(id)/", authenticated: true)
    }

    func setLike(post: ActivityPostRef, liked: Bool) async throws -> LikeState {
        let path = "\(Self.path(for: post))like/"
        if liked {
            return try await client.post(path, body: EmptyResponse(), authenticated: true)
        }
        return try await client.delete(path, authenticated: true)
    }

    func comments(post: ActivityPostRef) async throws -> [PostComment] {
        var comments: [PostComment] = []
        var page = 1
        while true {
            let response: PagedResponse<PostComment> = try await client.get(
                "\(Self.path(for: post))comments/",
                query: [URLQueryItem(name: "page", value: String(page))],
                authenticated: true
            )
            comments += response.results
            guard response.next != nil else { return comments }
            page += 1
        }
    }

    func addComment(post: ActivityPostRef, body: String, parentId: Int?, mutationId: UUID) async throws -> PostComment {
        try await client.post(
            "\(Self.path(for: post))comments/",
            body: PostCommentRequest(body: body, parentId: parentId, mutationId: mutationId),
            authenticated: true
        )
    }

    func deleteComment(id: Int) async throws {
        let _: EmptyResponse = try await client.delete("/comments/\(id)/", authenticated: true)
    }

    private static func path(for post: ActivityPostRef) -> String {
        switch post {
        case let .log(id): "/diary/\(id)/"
        case let .progress(id): "/progress/\(id)/"
        case let .list(id): "/lists/\(id)/"
        }
    }

    private static func cursorValue(from cursorLink: String?) -> String? {
        guard let cursorLink, !cursorLink.isEmpty else { return nil }
        guard let components = URLComponents(string: cursorLink) else { return cursorLink }
        return components.queryItems?.first(where: { $0.name == "cursor" })?.value ?? cursorLink
    }
}

struct APIProfileRepository: ProfileRepository {
    let client: APIClient

    func me() async throws -> UserProfile {
        try await client.get("/me/", authenticated: true)
    }

    func profile(username: String) async throws -> UserProfile {
        let escapedUsername = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
        return try await client.get("/users/\(escapedUsername)/", authenticated: true)
    }

    func statsSummary(username: String?, period: StatsPeriod) async throws -> StatsSummary {
        let path: String
        if let username {
            let escapedUsername = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
            path = "/users/\(escapedUsername)/stats/summary/"
        } else {
            path = "/stats/me/summary/"
        }
        return try await client.get(path, query: period.query, authenticated: true)
    }

    func statsSummary(username: String?, period: StatsPeriod, mediaType: String?) async throws -> StatsPage {
        var query = [URLQueryItem(name: "schema", value: "2")] + period.query
        if let mediaType {
            query.append(URLQueryItem(name: "media_type", value: mediaType))
        }
        let page: StatsPage = try await client.get(Self.statsPath("summary", username: username), query: query, authenticated: true)
        // An older server ignores `schema=2` and `media_type` (STAT-902).
        return page.scoped(to: mediaType)
    }

    func statsYear(username: String?) async throws -> ProfileYear {
        try await client.get(Self.statsPath("year", username: username), authenticated: true)
    }

    func statsRatings(username: String?) async throws -> ProfileRatings {
        try await client.get(Self.statsPath("ratings", username: username), authenticated: true)
    }

    func statsMostLoggedTitles(
        username: String?,
        period: StatsPeriod,
        mediaType: String?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsMostLoggedTitle> {
        let query = [URLQueryItem(name: "schema", value: "2")]
            + Self.statsPageQuery(period: period, mediaType: mediaType, page: page, pageSize: pageSize)
        return try await client.get(Self.statsPath("most-logged", username: username), query: query, authenticated: true)
    }

    func statsHighestRated(
        username: String?,
        period: StatsPeriod,
        mediaType: String?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsRatedTitle> {
        try await client.get(
            Self.statsPath("highest-rated", username: username),
            query: Self.statsPageQuery(period: period, mediaType: mediaType, page: page, pageSize: pageSize),
            authenticated: true
        )
    }

    func statsCollections(
        username: String?,
        mediaType: String,
        group: StatsCollectionGroup,
        period: StatsPeriod?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<MediaSeriesSummary> {
        var query = [
            URLQueryItem(name: "media_type", value: mediaType),
            URLQueryItem(name: "group", value: group.rawValue),
            URLQueryItem(name: "page_size", value: String(pageSize)),
        ]
        if let period {
            query += period.query
        }
        if let page {
            query.append(URLQueryItem(name: "page", value: page))
        }
        return try await client.get(Self.statsPath("collections", username: username), query: query, authenticated: true)
    }

    func statsPeople(
        username: String?,
        period: StatsPeriod,
        mediaType: String,
        role: String,
        sort: StatsPeopleSort,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsPersonRow> {
        let query = Self.statsPageQuery(period: period, mediaType: mediaType, page: page, pageSize: pageSize) + [
            URLQueryItem(name: "role", value: role),
            URLQueryItem(name: "sort", value: sort.rawValue),
        ]
        return try await client.get(Self.statsPath("people", username: username), query: query, authenticated: true)
    }

    /// `/stats/me/<endpoint>/`, or `/users/<username>/stats/<endpoint>/`.
    private static func statsPath(_ endpoint: String, username: String?) -> String {
        guard let username else { return "/stats/me/\(endpoint)/" }
        let escapedUsername = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
        return "/users/\(escapedUsername)/stats/\(endpoint)/"
    }

    private static func statsPageQuery(period: StatsPeriod, mediaType: String?, page: String?, pageSize: Int) -> [URLQueryItem] {
        var query = period.query + [URLQueryItem(name: "page_size", value: String(pageSize))]
        if let mediaType {
            query.append(URLQueryItem(name: "media_type", value: mediaType))
        }
        if let page {
            query.append(URLQueryItem(name: "page", value: page))
        }
        return query
    }

    func statsMostLogged(
        username: String?,
        period: StatsPeriod,
        mediaType: String?,
        page: String?,
        pageSize: Int
    ) async throws -> PagedResponse<StatsMostLoggedItem> {
        let path: String
        if let username {
            let escapedUsername = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
            path = "/users/\(escapedUsername)/stats/most-logged/"
        } else {
            path = "/stats/me/most-logged/"
        }
        var query = period.query + [URLQueryItem(name: "page_size", value: String(pageSize))]
        if let mediaType {
            query.append(URLQueryItem(name: "media_type", value: mediaType))
        }
        if let page {
            query.append(URLQueryItem(name: "page", value: page))
        }
        return try await client.get(path, query: query, authenticated: true)
    }

    func likedMedia() async throws -> [MediaSummary] {
        try await likedMedia(username: nil)
    }

    func likedMedia(username: String?) async throws -> [MediaSummary] {
        var page: String?
        var media: [MediaSummary] = []

        repeat {
            let query = page.map { [URLQueryItem(name: "page", value: $0)] } ?? []
            let response: PagedResponse<MediaSummary> = try await client.get(
                username == nil ? "/me/liked-media/" : userScopedPath("liked-media/", username: username),
                query: query,
                authenticated: true
            )
            media += response.results
            page = APIPageCursor.nextPage(from: response.next)
        } while page != nil

        return media
    }

    func updateProfile(_ request: ProfileUpdateRequest) async throws -> UserProfile {
        try await client.patch("/me/", body: request, authenticated: true)
    }

    func share(username: String, card: Data?) async throws -> ShareLinkResponse {
        let path = "/users/\(username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username)/share/"
        guard let card else {
            return try await client.post(path, body: EmptyResponse(), authenticated: true)
        }
        return try await client.uploadMultipart(
            path,
            formFields: [:],
            fileFieldName: "picture",
            fileName: "card.jpg",
            fileData: card,
            mimeType: "image/jpeg",
            authenticated: true
        )
    }

    func uploadAvatar(imageData: Data, fileName: String, mimeType: String) async throws -> String? {
        let response: AvatarUploadResponse = try await client.uploadMultipart(
            "/me/avatar/",
            formFields: [:],
            fileFieldName: "avatar",
            fileName: fileName,
            fileData: imageData,
            mimeType: mimeType,
            authenticated: true
        )
        return response.avatarUrl
    }

    func deleteAvatar() async throws -> String? {
        let response: AvatarUploadResponse = try await client.delete("/me/avatar/", authenticated: true)
        return response.avatarUrl
    }

    func saveProfileBackdrop(ref: MediaRef, backdropURL: String) async throws -> ProfileBackdropSaveResponse {
        try await client.put(
            "/me/profile-backdrop/",
            body: ProfileBackdropSaveRequest(ref: ref, backdropUrl: backdropURL),
            authenticated: true
        )
    }

    func clearProfileBackdrop() async throws -> ProfileBackdropSaveResponse {
        try await client.delete("/me/profile-backdrop/", authenticated: true)
    }

    func updatePreferences(_ request: PreferencesUpdateRequest) async throws -> UserPreferences {
        try await client.patch("/me/preferences/", body: request, authenticated: true)
    }

    func changePassword(_ request: PasswordChangeRequest) async throws {
        let _: EmptyResponse = try await client.post("/me/password/", body: request, authenticated: true)
    }

    func saveHallOfFame(refs: [MediaRef]) async throws -> [MediaSummary] {
        let response: HallOfFameResponse = try await client.put(
            "/me/hall-of-fame/",
            body: HallOfFameWriteRequest(refs: refs),
            authenticated: true
        )
        return response.items
    }
}

struct APIListRepository: ListRepository {
    let client: APIClient

    func list() async throws -> [CustomListSummary] {
        let response: PagedResponse<CustomListSummary> = try await client.get(
            "/lists/",
            query: [URLQueryItem(name: "list_type", value: "all")],
            authenticated: true
        )
        return response.results
    }

    func lists(ownedBy username: String) async throws -> [CustomListSummary] {
        let response: PagedResponse<CustomListSummary> = try await client.get(
            userScopedPath("lists/", username: username),
            query: [URLQueryItem(name: "list_type", value: "all")],
            authenticated: true
        )
        return response.results
    }

    func list(membershipFor ref: MediaRef? = nil) async throws -> [CustomListSummary] {
        var query: [URLQueryItem] = []
        if let ref {
            query.append(URLQueryItem(name: "ref[source]", value: ref.source))
            query.append(URLQueryItem(name: "ref[media_type]", value: ref.mediaType))
            query.append(URLQueryItem(name: "ref[media_id]", value: ref.mediaId))
            if let seasonNumber = ref.seasonNumber {
                query.append(URLQueryItem(name: "ref[season_number]", value: String(seasonNumber)))
            }
            if let episodeNumber = ref.episodeNumber {
                query.append(URLQueryItem(name: "ref[episode_number]", value: String(episodeNumber)))
            }
        }
        // Add to List puts the lists you edited last on top.
        query.append(URLQueryItem(name: "sort", value: ListSort.updated.rawValue))
        let response: PagedResponse<CustomListSummary> = try await client.get(
            "/lists/",
            query: query,
            authenticated: true
        )
        return response.results
    }

    func peopleLists(membershipFor ref: PersonRef) async throws -> [CustomListSummary] {
        let response: PagedResponse<CustomListSummary> = try await client.get(
            "/lists/",
            query: [
                URLQueryItem(name: "list_type", value: CustomListType.people.rawValue),
                URLQueryItem(name: "person_ref[source]", value: ref.source),
                URLQueryItem(name: "person_ref[id]", value: ref.id),
                URLQueryItem(name: "sort", value: ListSort.updated.rawValue),
            ],
            authenticated: true
        )
        return response.results
    }

    func detail(id: Int) async throws -> CustomListDetail {
        try await client.get(
            "/lists/\(id)/",
            query: [URLQueryItem(name: "include_items", value: "false")],
            authenticated: true
        )
    }

    func share(listId: Int, card: Data?) async throws -> ShareLinkResponse {
        guard let card else {
            return try await client.post("/lists/\(listId)/share/", body: EmptyResponse(), authenticated: true)
        }
        return try await client.uploadMultipart(
            "/lists/\(listId)/share/",
            formFields: [:],
            fileFieldName: "picture",
            fileName: "card.jpg",
            fileData: card,
            mimeType: "image/jpeg",
            authenticated: true
        )
    }

    func featured() async throws -> [CustomListSummary] {
        let response: PagedResponse<CustomListSummary> = try await client.get(
            "/lists/featured/",
            authenticated: true
        )
        return response.results
    }

    func tagged(_ tag: String, owner: String, page: String?) async throws -> PagedResponse<CustomListSummary> {
        var query = [URLQueryItem(name: "tag", value: tag), URLQueryItem(name: "owner", value: owner)]
        if let page {
            query.append(URLQueryItem(name: "page", value: page))
        }
        return try await client.get("/lists/tagged/", query: query, authenticated: true)
    }

    func tagged(_ tag: String, owner: String, page: String?, browse: ListBrowseState) async throws -> PagedResponse<CustomListSummary> {
        var query = [URLQueryItem(name: "tag", value: tag), URLQueryItem(name: "owner", value: owner)]
        query += browse.queryItems(includesVisibility: false)
        if let page {
            query.append(URLQueryItem(name: "page", value: page))
        }
        return try await client.get("/lists/tagged/", query: query, authenticated: true)
    }

    func lists(ownedBy username: String?, browse: ListBrowseState) async throws -> [CustomListSummary] {
        let response: PagedResponse<CustomListSummary> = try await client.get(
            userScopedPath("lists/", username: username),
            query: browse.queryItems(includesVisibility: username == nil),
            authenticated: true
        )
        return response.results
    }

    func featuredShelves() async throws -> FeaturedShelvesResponse {
        do {
            return try await client.get("/lists/featured/shelves/", authenticated: true)
        } catch APIError.httpStatus(404, _) {
            // An older backend without shelves.
            return FeaturedShelvesResponse.legacy(try await featured())
        }
    }

    func featuredShelves(mediaType: String) async throws -> FeaturedShelvesResponse {
        do {
            return try await client.get(
                "/lists/featured/shelves/",
                query: [URLQueryItem(name: "media_type", value: mediaType)],
                authenticated: true
            )
        } catch APIError.httpStatus(404, _) {
            return FeaturedShelvesResponse.legacy(try await featured(), mediaType: mediaType)
        }
    }

    func trending() async throws -> WorldTrendingResponse {
        do {
            return try await client.get("/trending/", authenticated: true)
        } catch APIError.httpStatus(404, _) {
            // An older backend without the worldwide list.
            return WorldTrendingResponse(day: nil, results: [])
        }
    }

    func featuredSource(slug: String) async throws -> FeaturedSourceProfile {
        try await client.get("/lists/featured/sources/\(slug)/", authenticated: true)
    }

    func create(_ request: CustomListWriteRequest) async throws -> CustomListSummary {
        try await client.post("/lists/", body: request, authenticated: true)
    }

    func update(id: Int, _ request: CustomListWriteRequest) async throws -> CustomListDetail {
        try await client.patch("/lists/\(id)/", body: request, authenticated: true)
    }

    func delete(id: Int) async throws {
        let _: EmptyResponse = try await client.delete("/lists/\(id)/", authenticated: true)
    }

    func addItem(listId: Int, ref: MediaRef) async throws -> MediaSummary {
        let response: ListItemWriteResponse = try await client.post(
            "/lists/\(listId)/items/",
            body: ListItemWriteRequest(ref: ref),
            authenticated: true
        )
        return response.item
    }

    func items(listId: Int, page: String?, filter: MediaFilterState) async throws -> PagedResponse<MediaSummary> {
        try await client.get(
            "/lists/\(listId)/items/",
            query: filter.queryItems(page: page),
            authenticated: true
        )
    }

    func removeItem(listId: Int, itemId: Int) async throws {
        let _: EmptyResponse = try await client.delete("/lists/\(listId)/items/\(itemId)/", authenticated: true)
    }

    func reorderItems(listId: Int, itemIds: [Int]) async throws -> CustomListDetail {
        try await client.patch(
            "/lists/\(listId)/items/reorder/",
            body: ListItemsReorderRequest(itemIds: itemIds),
            authenticated: true
        )
    }

    func people(listId: Int, page: String?) async throws -> PagedResponse<PersonListEntry> {
        var query: [URLQueryItem] = []
        if let page {
            query.append(URLQueryItem(name: "page", value: page))
        }
        return try await client.get(
            "/lists/\(listId)/people/",
            query: query,
            authenticated: true
        )
    }

    func addPerson(listId: Int, ref: PersonRef) async throws -> PersonListEntry {
        let response: ListPersonWriteResponse = try await client.post(
            "/lists/\(listId)/people/",
            body: ListPersonWriteRequest(ref: ref),
            authenticated: true
        )
        return response.person
    }

    func removePerson(listId: Int, entryId: Int) async throws {
        let _: EmptyResponse = try await client.delete(
            "/lists/\(listId)/people/\(entryId)/",
            authenticated: true
        )
    }

    func reorderPeople(listId: Int, entryIds: [Int]) async throws -> CustomListDetail {
        try await client.patch(
            "/lists/\(listId)/people/reorder/",
            body: ListPeopleReorderRequest(entryIds: entryIds),
            authenticated: true
        )
    }
}

struct APIFilterOptionsRepository: FilterOptionsRepository {
    let client: APIClient

    func options(scope: MediaFilterScope, filter: MediaFilterState) async throws -> MediaFilterOptionsResponse {
        guard var query = scope.optionsQueryItems else {
            return .empty
        }
        query += filter.queryItems()
        return try await client.get("/filter-options/", query: query, authenticated: true)
    }
}

struct APIStreamingRepository: StreamingRepository {
    let client: APIClient

    func regions() async throws -> [StreamingRegion] {
        let response: StreamingRegionsResponse = try await client.get("/streaming/regions/", authenticated: true)
        return response.results
    }

    func providers(region: String?) async throws -> [StreamingProvider] {
        let query = region.map { [URLQueryItem(name: "region", value: $0)] } ?? []
        let response: StreamingProvidersResponse = try await client.get(
            "/streaming/providers/",
            query: query,
            authenticated: true
        )
        return response.results
    }

    func preferences() async throws -> StreamingPreferences {
        try await client.get("/me/streaming/", authenticated: true)
    }

    func savePreferences(_ request: StreamingPreferencesUpdateRequest) async throws -> StreamingPreferences {
        try await client.put("/me/streaming/", body: request, authenticated: true)
    }
}

struct APIImportRepository: ImportRepository {
    let client: APIClient

    func queueLetterboxdImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)? = nil
    ) async throws -> ImportQueueResponse {
        try await client.uploadMultipart(
            "/imports/letterboxd/",
            formFields: ["mode": mode.rawValue, "upload_id": uploadId.uuidString],
            fileFieldName: "file",
            fileName: fileName,
            fileData: fileData,
            mimeType: "application/zip",
            authenticated: true,
            progressHandler: progressHandler
        )
    }

    func queueStoryGraphImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)? = nil
    ) async throws -> ImportQueueResponse {
        try await client.uploadMultipart(
            "/imports/storygraph/",
            formFields: ["mode": mode.rawValue, "upload_id": uploadId.uuidString],
            fileFieldName: "file",
            fileName: fileName,
            fileData: fileData,
            mimeType: "text/csv",
            authenticated: true,
            progressHandler: progressHandler
        )
    }

    func goodreadsShelves(fileData: Data, fileName: String) async throws -> [GoodreadsShelf] {
        let response: GoodreadsShelvesResponse = try await client.uploadMultipart(
            "/imports/goodreads/shelves/",
            formFields: [:],
            fileFieldName: "file",
            fileName: fileName,
            fileData: fileData,
            mimeType: "text/csv",
            authenticated: true,
            progressHandler: nil
        )
        return response.shelves
    }

    func queueGoodreadsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        shelfStatuses: [String: String],
        uploadId: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)? = nil
    ) async throws -> ImportQueueResponse {
        var formFields = ["mode": mode.rawValue, "upload_id": uploadId.uuidString]
        if !shelfStatuses.isEmpty {
            formFields["shelf_statuses"] = String(decoding: try JSONEncoder().encode(shelfStatuses), as: UTF8.self)
        }
        return try await client.uploadMultipart(
            "/imports/goodreads/",
            formFields: formFields,
            fileFieldName: "file",
            fileName: fileName,
            fileData: fileData,
            mimeType: "text/csv",
            authenticated: true,
            progressHandler: progressHandler
        )
    }

    func queueMarginsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)? = nil
    ) async throws -> ImportQueueResponse {
        try await client.uploadMultipart(
            "/imports/margins/",
            formFields: ["mode": mode.rawValue, "upload_id": uploadId.uuidString],
            fileFieldName: "file",
            fileName: fileName,
            fileData: fileData,
            mimeType: "text/csv",
            authenticated: true,
            progressHandler: progressHandler
        )
    }

    func queueMyAnimeListImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)? = nil
    ) async throws -> ImportQueueResponse {
        try await client.uploadMultipart(
            "/imports/mal_export/",
            formFields: ["mode": mode.rawValue, "upload_id": uploadId.uuidString],
            fileFieldName: "file",
            fileName: fileName,
            fileData: fileData,
            mimeType: Self.myAnimeListMimeType(fileName: fileName),
            authenticated: true,
            progressHandler: progressHandler
        )
    }

    /// MyAnimeList exports come gzipped (`.xml.gz`) or, once unzipped, as plain `.xml`. The server sniffs the
    /// bytes either way; the part's type just says which one this is.
    static func myAnimeListMimeType(fileName: String) -> String {
        fileName.lowercased().hasSuffix(".gz") ? "application/gzip" : "application/xml"
    }

    func importTaskStatus(taskId: String) async throws -> ImportTaskStatus {
        try await client.get("/imports/tasks/\(taskId)/", authenticated: true)
    }

    func importSources() async throws -> [ImportSourceSummary] {
        let response: ImportSourcesResponse = try await client.get("/imports/sources/", authenticated: true)
        return response.sources
    }

    func importRuns(source: String) async throws -> [ImportRun] {
        let response: ImportRunsResponse = try await client.get(
            "/imports/runs/",
            query: [URLQueryItem(name: "source", value: source)],
            authenticated: true
        )
        return response.results
    }

    func importRun(id: Int) async throws -> ImportRun {
        try await client.get("/imports/runs/\(id)/", authenticated: true)
    }

    func resolveUnmatched(id: Int, title: MediaSummary) async throws -> ImportResolveResponse {
        try await client.post(
            "/imports/unmatched/\(id)/resolve/",
            body: ImportResolveRequest(
                mediaType: title.ref.mediaType,
                source: title.ref.source,
                mediaId: title.ref.mediaId
            ),
            authenticated: true
        )
    }

    func replacePreview(source: String) async throws -> ImportReplacePreview {
        try await client.get("/imports/\(source)/replace-preview/", authenticated: true)
    }

    func registerLiveActivity(taskId: String, registration: LiveActivityRegistration) async throws {
        let _: EmptyResponse = try await client.post(
            "/imports/tasks/\(taskId)/live-activity/",
            body: registration,
            authenticated: true
        )
    }
}

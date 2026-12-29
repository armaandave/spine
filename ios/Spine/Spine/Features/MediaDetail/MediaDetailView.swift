import SwiftUI
import UIKit

enum MusicEnrichmentState: Equatable {
    case idle
    case loading
    case loaded
    case failed
}

@MainActor
@Observable
final class MediaDetailViewModel {
    var detail: MediaDetail?
    var reviews: [MediaReview] = []
    var reviewCount = 0
    var friends: [MediaFriend] = []
    var lists = MediaLists()
    var isLoading = true
    var isLoadingReviews = false
    var isSavingProgress = false
    var errorMessage: String?
    var reviewsErrorMessage: String?
    var quickActionErrorMessage: String?
    var progressErrorMessage: String?
    var likeErrorMessage: String?
    var formErrorMessage: String?
    var musicEnrichmentState = MusicEnrichmentState.idle
    /// What the page says instead of writing: a blocked eye or untick, or nothing aired yet (TV-102, TV-300, TV-302).
    var tvNotice: String?
    /// The native confirmation a TV write waits for, including the re-ask after a stale count (TV-705).
    var tvConfirmation: TVPageConfirmation?
    /// Confirmed TV writes the loaded episode and season lists don't show yet; a refresh that replaces the detail
    /// clears them.
    private(set) var tvConfirmed = TVConfirmedWrites()
    /// After a TV write, log or heart: the earlier-episodes question, then the season-finish composer (TV-107, TV-403).
    let tvFollowUp: TVWriteFollowUp

    /// Tags this page's MediaStateChange posts, so its own observer can skip them.
    let changeOrigin: UUID
    /// A book's page changed copies, so its next refresh replaces everything on it.
    private var needsWholeDetail = false
    /// Each confirmed TV write's show state: a tick, untick or mark, the earlier-episodes Yes, or a saved log.
    /// Continue Watching's episode sheet puts it on its card (TV-701).
    @ObservationIgnored var onTVShowChange: ((TVShowState) -> Void)?
    /// The same for an anime title: its state after each confirmed write, for its Home card (AN-701).
    @ObservationIgnored var onAnimeChange: ((AnimeState) -> Void)?
    let writeRefreshDelay: Duration
    let externalRefreshDelay: Duration
    let bareAlbumRetryDelay: Duration
    private(set) var pending: [PendingWrite] = []
    private(set) var pendingWriteCount = 0
    private var eyeWritesInFlight = 0

    @ObservationIgnored private var mutationTail: Task<Void, Never>?
    @ObservationIgnored private var stateGeneration = 0
    @ObservationIgnored private var failedWriteCount = 0
    @ObservationIgnored private var retainedMutationIds: [String: UUID] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshIsWaiting = false
    @ObservationIgnored private var scheduledNeed = RefreshNeed.none
    /// A saved log's envelope, handed to `tvFollowUp` once its composer has closed.
    @ObservationIgnored private var deferredTVEnvelope: TVWriteEnvelope?
    @ObservationIgnored private var listLoads = 0
    @ObservationIgnored private var shownListLoad = 0

    /// The opening ref until a music page loads, then the ref the album answered with (MusicBrainz → Apple Music).
    private(set) var ref: MediaRef
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let diaryRepository: DiaryRepository
    private let onUnauthorized: () -> Void
    private let externalRatingPollInterval: Duration?
    private let externalRatingMaxPollAttempts: Int

    init(
        ref: MediaRef,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        diaryRepository: DiaryRepository,
        onUnauthorized: @escaping () -> Void,
        externalRatingPollInterval: Duration? = nil,
        externalRatingMaxPollAttempts: Int = 30,
        writeRefreshDelay: Duration = .milliseconds(500),
        externalRefreshDelay: Duration = .milliseconds(300),
        bareAlbumRetryDelay: Duration = .seconds(2),
        changeOrigin: UUID = UUID()
    ) {
        self.ref = ref
        self.changeOrigin = changeOrigin
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.diaryRepository = diaryRepository
        self.onUnauthorized = onUnauthorized
        self.externalRatingPollInterval = externalRatingPollInterval
        self.externalRatingMaxPollAttempts = externalRatingMaxPollAttempts
        self.writeRefreshDelay = writeRefreshDelay
        self.externalRefreshDelay = externalRefreshDelay
        self.bareAlbumRetryDelay = bareAlbumRetryDelay
        tvFollowUp = TVWriteFollowUp(showRef: ref, trackingRepository: trackingRepository)
        tvFollowUp.context = { [weak self] in self?.detail }
        tvFollowUp.onResponse = { [weak self] response in
            self?.applyTVFollowUpResponse(response)
        }
    }

    /// The page's one tracking state: the confirmed `detail.userState` with pending writes applied in tap order.
    var viewer: UserMediaState? {
        guard let detail else { return nil }
        var confirmed = detail.userState ?? .untracked
        if tvConfirmed.watches != TVPendingWatches() { confirmed.tvPending = tvConfirmed.watches }
        return pending.reduce(into: confirmed) { state, write in write.project(&state) }
    }

    var hasPendingWrites: Bool { pendingWriteCount > 0 }
    var confirmingEyeWrite: Bool { eyeWritesInFlight > 0 }

    /// An anime title this build can track by its state. A server older than this build sends none: the page then works
    /// as it did before anime had rows, with + opening the log screen and a plain heart.
    var tracksAnime: Bool { ref.isAnime && viewer?.anime != nil }

    /// Waits for every write queued so far and reports whether they all succeeded. Screens that capture ids read
    /// confirmed state after this, and don't open at all when a write they waited for failed.
    @discardableResult
    func settled() async -> Bool {
        let failures = failedWriteCount
        await mutationTail?.value
        return failedWriteCount == failures
    }

    /// `settled`, for a screen asked for while those writes were on their way: it can't open over what they asked next,
    /// the earlier-episodes question or the log screen from a last tick (TV-107, AN-203).
    func settledForScreen() async -> Bool {
        guard await settled() else { return false }
        await tvFollowUp.loading?.value
        return !tvFollowUp.isActive
    }

    func refreshFinished() async {
        while let task = refreshTask {
            await task.value
            if task == refreshTask { return }
        }
    }

    func load() async {
        if detail != nil {
            isLoading = false
            async let refresh: Void = refreshFully()
            async let friendLoad: Void = loadFriends()
            _ = await (refresh, friendLoad)
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let loaded = try await mediaRepository.detail(ref: ref)
            // An album that moved to Apple Music answers its old MusicBrainz ref with its Apple page. Reloads, reviews
            // and other screens' changes then use the ref its writes post.
            if loaded.ref.mediaType == "music" { ref = loaded.ref }
            detail = loaded
            isLoading = false
            // While Apple Music fails for a moment, the server opens a saved album from its Item: no tracks, buttons
            // or related albums. One quiet retry fills the page in.
            if refreshBringsWholeMusicPage, loaded.music == nil {
                scheduleRefresh(.full, after: bareAlbumRetryDelay)
            }
            async let enrichment: Void = loadMusicEnrichmentIfNeeded(for: loaded)
            async let tracking: Void = mergeTrackingIfNeeded(for: loaded)
            async let reviewLoad: Void = loadReviews()
            async let friendLoad: Void = loadFriends()
            _ = await (enrichment, tracking, reviewLoad, friendLoad)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// Only MusicBrainz albums load in two stages; an Apple Music album's first payload is the whole page.
    private func loadMusicEnrichmentIfNeeded(for loaded: MediaDetail) async {
        guard loaded.ref.mediaType == "music", ref.source == "musicbrainz" else {
            musicEnrichmentState = .idle
            return
        }
        musicEnrichmentState = .loading
        do {
            var enriched = try await mediaRepository.enrichedMusicDetail(ref: ref)
            guard detail?.id == loaded.id else { return }
            // The enrichment carries the user state from before any write made while it loaded.
            enriched.userState = detail?.userState
            detail = enriched
            musicEnrichmentState = .loaded
        } catch is CancellationError {
            musicEnrichmentState = .idle
        } catch {
            musicEnrichmentState = .failed
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    var externalRatingsPollingID: String {
        let state = detail?.externalRatingsPreparation?.state.rawValue ?? "none"
        return "\(detail?.id ?? ref.id):\(state)"
    }

    /// The rating read from the book's Goodreads page, which the server sends as a link only.
    private(set) var goodreadsRating: ExternalRating?
    /// True while the phone reads a Goodreads page it hasn't kept, so the row shows the loading chip.
    private(set) var isLoadingGoodreadsRating = false

    var goodreadsPage: URL? {
        detail?.externalRatings?.first {
            $0.source.caseInsensitiveCompare(GoodreadsRating.source) == .orderedSame
        }?.destinationURL
    }

    func loadGoodreadsRating() async {
        guard let page = goodreadsPage else {
            goodreadsRating = nil
            return
        }
        // The last rating read shows at once; a week-old one is read again behind it, and
        // stays if that read fails.
        let saved = GoodreadsRating.saved(page)
        goodreadsRating = saved?.rating
        if saved?.isFresh == true {
            return
        }
        isLoadingGoodreadsRating = saved == nil
        defer { isLoadingGoodreadsRating = false }
        if let rating = await GoodreadsRating.load(page), goodreadsPage == page {
            goodreadsRating = rating
        }
    }

    func pollExternalRatingsIfNeeded() async {
        guard detail?.externalRatingsPreparation?.state == .pending else { return }
        let expectedID = detail?.id

        for _ in 0..<externalRatingMaxPollAttempts {
            do {
                let seconds = detail?.externalRatingsPreparation?.retryAfterSeconds ?? 2
                try await Task.sleep(for: externalRatingPollInterval ?? .seconds(seconds))
                try Task.checkCancellation()
                let response = try await mediaRepository.externalRatings(ref: ref)
                guard detail?.id == expectedID else { return }
                detail = detail?.replacingExternalRatings(with: response)
                if response.externalRatingsPreparation.state != .pending {
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                if case APIError.unauthorized = error {
                    onUnauthorized()
                }
                return
            }
        }
    }

    /// Games never fetch GET /tracking: their state comes complete in the detail payload.
    private func mergeTrackingIfNeeded(for loaded: MediaDetail) async {
        let generation = stateGeneration
        guard let tracking = await trackingToMerge(for: loaded),
              generation == stateGeneration, !hasPendingWrites,
              let current = detail?.userState
        else { return }
        let merged = current.applying(tracking)
        if merged != current { detail?.userState = merged }
    }

    private func trackingToMerge(for loaded: MediaDetail) async -> TrackingState? {
        guard loaded.ref.mediaType != "game",
              loaded.userState?.isTracked == true || loaded.userState?.status != nil
        else { return nil }
        do {
            return try await trackingRepository.detail(ref: loaded.ref)
        } catch {
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
            return nil
        }
    }

    func loadReviews() async {
        isLoadingReviews = true
        reviewsErrorMessage = nil
        defer { isLoadingReviews = false }

        do {
            let page = try await mediaRepository.reviewPage(ref: ref, page: nil)
            reviews = page.results
            reviewCount = page.count
        } catch {
            reviewsErrorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// The section is an extra: when this fails it stays as it was, or stays away.
    func loadFriends() async {
        do {
            friends = try await mediaRepository.friends(ref: ref).results
        } catch {
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// An extra, as Friends is. Only the title's page asks for these (`loadsMediaLists`), not Home's sheets. Adding the
    /// title to several lists loads them several times over, and an older answer never replaces a newer one.
    func loadLists() async {
        listLoads += 1
        let load = listLoads
        do {
            let loaded = try await mediaRepository.lists(ref: ref)
            guard load > shownListLoad else { return }
            shownListLoad = load
            if loaded != lists { lists = loaded }
        } catch {
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    func toggleLike(for review: MediaReview) async {
        do {
            let state = try await diaryRepository.setLike(entryId: review.id, liked: !review.viewerHasLiked)
            guard let index = reviews.firstIndex(where: { $0.id == review.id }) else { return }
            reviews[index].viewerHasLiked = state.liked
            reviews[index].likeCount = state.likeCount
        } catch {
            reviewsErrorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    // MARK: Refresh policy

    private var refreshesWholeDetail: Bool {
        ["tv", "season", "episode"].contains(ref.mediaType)
    }

    /// An Apple Music album has no second stage, so a full refresh brings its whole page.
    private var refreshBringsWholeMusicPage: Bool {
        ref.mediaType == "music" && ref.source != "musicbrainz"
    }

    /// An Apple Music album's refresh replaces the page, which fills in one that opened bare or partial while Apple
    /// Music failed. The bare page built from the Item never replaces one that has its music.
    private func refreshReplacesMusicPage(with loaded: MediaDetail) -> Bool {
        refreshBringsWholeMusicPage && (loaded.music != nil || detail?.music == nil)
    }

    /// Coalesces refreshes: one waits at a time, keeping the strongest need, and runs after the write queue settles.
    func scheduleRefresh(_ need: RefreshNeed, after delay: Duration) {
        guard need > .none else { return }
        scheduledNeed = max(scheduledNeed, refreshesWholeDetail ? .full : need)
        let previous = refreshTask
        if refreshIsWaiting { previous?.cancel() }
        refreshIsWaiting = true
        refreshTask = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await previous?.value
            await settled()
            guard !Task.isCancelled else { return }
            refreshIsWaiting = false
            let need = scheduledNeed
            scheduledNeed = .none
            await runRefresh(need)
        }
    }

    /// A MediaStateChange post. The page has already applied its own writes, so it skips posts carrying its origin.
    func handleMediaStateChange(_ userInfo: [AnyHashable: Any]?) {
        guard userInfo?["origin"] as? UUID != changeOrigin,
              let changedRef = userInfo?["ref"] as? MediaRef,
              let detail,
              completionMayHaveChanged(in: detail, for: changedRef)
        else { return }
        scheduleRefresh(.full, after: externalRefreshDelay)
    }

    private func completionMayHaveChanged(in detail: MediaDetail, for changedRef: MediaRef) -> Bool {
        if changedRef.id == ref.id {
            return true
        }
        // Finishing the next title ends this page's "Next:" row (AN-500).
        if detail.userState?.anime?.nextTitle?.ref.id == changedRef.id {
            return true
        }
        // A show or season write elsewhere changes which episodes are watched, so episode pages refresh too (TV-705).
        if ["tv", "season", "episode"].contains(detail.ref.mediaType),
           detail.ref.source == changedRef.source,
           detail.ref.mediaId == changedRef.mediaId {
            return true
        }
        return false
    }

    private func runRefresh(_ need: RefreshNeed) async {
        guard detail != nil else { return }
        switch need {
        case .none:
            return
        case .community:
            await refreshCommunity()
        case .communityAndReviews:
            async let community: Void = refreshCommunity()
            async let reviewLoad: Void = loadReviews()
            _ = await (community, reviewLoad)
        case .full:
            await refreshFully()
        }
    }

    private func refreshCommunity() async {
        do {
            let community = try await mediaRepository.community(ref: ref)
            if detail?.community != community { detail?.community = community }
        } catch {
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// Never clears anything first, and never overwrites a write that confirmed (or is pending) while it loaded.
    private func refreshFully() async {
        let generation = stateGeneration
        do {
            let loaded = try await mediaRepository.detail(ref: ref)
            var userState = loaded.userState
            if let tracking = await trackingToMerge(for: loaded) {
                userState = (userState ?? .untracked).applying(tracking)
            }
            let lostRace = generation != stateGeneration || hasPendingWrites
            if refreshesWholeDetail || detail == nil || ref.isAnime || needsWholeDetail
                || refreshReplacesMusicPage(with: loaded) {
                var next = loaded
                next.userState = lostRace ? detail?.userState : userState
                if lostRace, ref.isAnime { next.animeRows = detail?.animeRows }
                detail = next
                needsWholeDetail = false
                // The fresh lists show every confirmed write, unless one confirmed while they loaded.
                if !lostRace { tvConfirmed = TVConfirmedWrites() }
            } else {
                // Patch only what can change, so MusicBrainz enrichment and other loaded extras stay.
                if !lostRace, detail?.userState != userState { detail?.userState = userState }
                if detail?.community != loaded.community { detail?.community = loaded.community }
                if detail?.completion != loaded.completion { detail?.completion = loaded.completion }
            }
            errorMessage = nil
            if lostRace { scheduleRefresh(.full, after: .zero) }
            await loadReviews()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    // MARK: Write queue

    /// Shows `project` at once, then sends on the serial queue. `send` builds its request when it runs, from
    /// confirmed state only. Its outcome replaces the confirmed state in the same turn that drops the projection.
    ///
    /// `onSuccess` runs in the same turn as the confirmation. `onConflict` may claim an error (returning true): the
    /// write then fails without an error message, and the page refreshes.
    @discardableResult
    private func enqueue(
        _ project: TrackingProjection.Projection?,
        ref: MediaRef,
        refresh: RefreshNeed = .none,
        errorsTo errorTarget: ReferenceWritableKeyPath<MediaDetailViewModel, String?>? = nil,
        eyeSpinner: Bool = false,
        onSuccess: ((WriteOutcome) -> Void)? = nil,
        onConflict: ((Error) -> Bool)? = nil,
        send: @escaping () async throws -> WriteOutcome
    ) -> Task<Bool, Never> {
        let errorPath = errorTarget ?? \.quickActionErrorMessage
        let write = project.map { PendingWrite(project: $0) }
        if let write { pending.append(write) }
        pendingWriteCount += 1
        if eyeSpinner { eyeWritesInFlight += 1 }
        self[keyPath: errorPath] = nil
        let previous = mutationTail
        let task = Task<Bool, Never> {
            await previous?.value
            defer {
                pendingWriteCount -= 1
                if eyeSpinner { eyeWritesInFlight -= 1 }
            }
            do {
                let outcome = try await send()
                pending.removeAll { $0.id == write?.id }
                confirm(outcome)
                onSuccess?(outcome)
                retainedMutationIds.removeAll()
                MediaStateChange.post(ref: ref, origin: changeOrigin)
                switch outcome {
                case .unknown:
                    scheduleRefresh(.full, after: .zero)
                case .untracked:
                    // Removal also removes the rating and heart from the community stats.
                    scheduleRefresh(max(refresh, .community), after: writeRefreshDelay)
                default:
                    scheduleRefresh(refresh, after: writeRefreshDelay)
                }
                return true
            } catch {
                pending.removeAll { $0.id == write?.id }
                failedWriteCount += 1
                if onConflict?(error) == true {
                    scheduleRefresh(.full, after: .zero)
                    return false
                }
                // TV errors carry user copy, including the retryable 503 (TV-103); a refused number names the total
                // (MC-004, AN-103).
                let message = ref.isTVFamily || ref.isSeries || ref.isAnime ? (error as? APIError)?.apiErrorMessage : nil
                self[keyPath: errorPath] = message ?? error.localizedDescription
                if case APIError.unauthorized = error { onUnauthorized() }
                // A lost response may still have landed.
                if case APIError.network = error { scheduleRefresh(.full, after: .zero) }
                return false
            }
        }
        mutationTail = Task { _ = await task.value }
        return task
    }

    private func confirm(_ outcome: WriteOutcome) {
        let current = detail?.userState ?? .untracked
        let next: UserMediaState
        switch outcome {
        case let .state(tracking):
            next = current.applying(tracking)
        case .untracked:
            next = current.removed()
        case let .completion(response):
            next = current.applying(response.tracking).applying(diaryEntry: response.diaryEntry)
        case let .liked(liked, serverState):
            if var serverState {
                serverState.progress = current.progress
                serverState.startDate = current.startDate
                next = serverState
            } else {
                var state = current
                state.hasLiked = liked
                next = state
            }
        case let .tv(response):
            next = Self.foldTV(response, into: current, page: ref)
        case .unknown:
            next = current
        }
        stateGeneration += 1
        if detail != nil, detail?.userState != next { detail?.userState = next }
    }

    /// Folds a TV action's response into the page (TV-705). A season or episode page whose payload had no TV state
    /// of its own takes it from the response when the response names that level, and never takes the show's
    /// tracking as its own.
    static func foldTV(_ response: TVActionResponse, into current: UserMediaState, page: MediaRef) -> UserMediaState {
        if page.isAnime {
            return current.applying(animeEnvelope: response.envelope, tracking: response.tracking)
        }
        guard page.mediaType != "tv", current.tv?.season == nil, current.tv?.episode == nil else {
            return current.applying(tvEnvelope: response.envelope, tracking: response.tracking)
        }
        let envelope = response.envelope
        var tv = current.tv ?? envelope.tv ?? TVShowState()
        if page.mediaType == "season", let season = envelope.season, season.seasonNumber == page.seasonNumber {
            tv.season = season
        } else if page.isEpisode, let episode = envelope.episode,
                  episode.seasonNumber == page.seasonNumber, episode.episodeNumber == page.episodeNumber {
            tv.episode = episode
        }
        var state = current
        guard tv.season != nil || tv.episode != nil else {
            state.tv = envelope.tv ?? current.tv
            return state
        }
        state.tv = tv
        return state.applying(tvEnvelope: envelope, tracking: response.tracking)
    }

    /// Reuses the id of a failed write so a retry stays idempotent. Any success clears them all.
    private func mutationId(for key: String) -> UUID {
        if let id = retainedMutationIds[key] { return id }
        let id = UUID()
        retainedMutationIds[key] = id
        return id
    }

    private static func outcome(_ state: TrackingState?) -> WriteOutcome {
        state.map { .state($0) } ?? .untracked
    }

    /// A rating or heart marks movies, music, books, manga, comics and games completed (SW-200, GM-300, BK-203).
    private static func opinionImpliesCompletion(_ ref: MediaRef) -> Bool {
        ref.isSingleWeight || ref.readsLikeBook || ref.mediaType == "game"
    }

    private var confirmedState: UserMediaState? { detail?.userState }

    private func confirmedPlaythroughId(for playthrough: GamePlaythroughState) throws -> Int {
        guard playthrough.isPending else { return playthrough.id }
        guard let current = confirmedState?.game?.currentPlaythrough, !current.isPending else { throw PendingWriteError() }
        return current.id
    }

    private func confirmedJourneyId(for journey: BookJourneyState) throws -> Int {
        guard journey.isPending else { return journey.id }
        guard let current = confirmedState?.book?.currentJourney, !current.isPending else { throw PendingWriteError() }
        return current.id
    }

    // MARK: Writes

    @discardableResult
    func toggleMediaLike(for detail: MediaDetail) -> Task<Bool, Never> {
        let ref = detail.ref
        let liked = !((viewer ?? detail.userState)?.hasLiked ?? false)
        let repository = mediaRepository
        if ref.isTVFamily || tracksAnime {
            return toggleTVLike(ref: ref, liked: liked)
        }
        return enqueue(
            TrackingProjection.like(liked, impliesCompletion: Self.opinionImpliesCompletion(ref)),
            ref: ref,
            refresh: .community,
            errorsTo: \.likeErrorMessage
        ) {
            let response = try await repository.setLiked(ref: ref, liked: liked)
            return .liked(response.liked, response.media?.userState)
        }
    }

    @discardableResult
    func markConsumed(for detail: MediaDetail) -> Task<Bool, Never> {
        let ref = detail.ref
        let repository = trackingRepository
        return enqueue(TrackingProjection.status("Completed"), ref: ref) {
            .state(try await repository.consume(ref: ref, consumedAt: nil))
        }
    }

    @discardableResult
    func setCurrentRating(for detail: MediaDetail, halfSteps: Int) -> Task<Bool, Never> {
        let ref = detail.ref
        if ref.isTVFamily || tracksAnime {
            return rateTV(steps: halfSteps)
        }
        let rating = halfSteps > 0 ? Decimal(halfSteps) / 2 : nil
        let wire = String.starRatingWire(halfSteps: halfSteps)
        let repository = trackingRepository
        return enqueue(
            TrackingProjection.rating(wire, impliesCompletion: Self.opinionImpliesCompletion(ref)),
            ref: ref,
            refresh: .community
        ) {
            .state(try await repository.update(ref: ref, request: TrackingWriteRequest(rating: rating, includesRating: true)))
        }
    }

    @discardableResult
    func performQuickAction(_ action: MediaDetailQuickAction, for detail: MediaDetail, completedAt: Date = Date()) -> Task<Bool, Never> {
        let ref = detail.ref
        if ref.mediaType == "game", action != .planning {
            let name: String
            switch action {
            case .currently: name = "start"
            case .paused: name = "pause"
            case .stopped: name = "drop"
            case .finished: name = "mark_completed"
            case .planning: name = "planning"
            }
            return performGameAction(name, for: detail)
        }
        let isBook = ref.mediaType == "book"
        let isSeries = ref.isSeries
        let readsLikeBook = ref.readsLikeBook
        let day = CalendarDateCodec.string(from: completedAt)
        let projection: TrackingProjection.Projection
        switch action {
        case .planning: projection = TrackingProjection.status("Planning")
        case .currently:
            projection = isSeries
                ? TrackingProjection.startSeries(today: day)
                : isBook ? TrackingProjection.startBook(today: day) : TrackingProjection.status("In progress")
        case .paused: projection = readsLikeBook ? TrackingProjection.pauseBook() : TrackingProjection.status("Paused")
        case .stopped: projection = readsLikeBook ? TrackingProjection.dropBook(today: day) : TrackingProjection.status("Dropped")
        case .finished: projection = TrackingProjection.status("Completed")
        }
        return enqueue(projection, ref: ref) { [self] in
            // Book routing reads the state confirmed when this write is sent, not the state at the tap.
            let confirmed = confirmedState
            let state: TrackingState?
            switch action {
            case .planning:
                state = try await trackingRepository.update(ref: ref, request: TrackingWriteRequest(status: "Planning"))
            case .currently:
                if isSeries {
                    state = try await trackingRepository.performSeriesAction(
                        ref: ref,
                        action: "start",
                        request: BookActionRequest(mutationId: mutationId(for: "series.start"), startDate: day)
                    )
                } else if isBook, confirmed?.status == "Paused" {
                    state = try await trackingRepository.performBookAction(
                        source: ref.source,
                        mediaId: ref.mediaId,
                        action: "resume",
                        request: BookActionRequest()
                    )
                } else {
                    state = try await trackingRepository.update(
                        ref: ref,
                        request: TrackingWriteRequest(
                            status: "In progress",
                            startDate: isBook ? day : nil,
                            mutationId: isBook ? mutationId(for: "book.start") : nil
                        )
                    )
                }
            case .paused:
                // The server keeps a closed journey as current; only an open one can take the pause action.
                if readsLikeBook, confirmed?.book?.hasLiveJourney == true {
                    state = try await sendReadingAction("pause", ref: ref, request: BookActionRequest())
                } else {
                    state = try await trackingRepository.update(ref: ref, request: TrackingWriteRequest(status: "Paused"))
                }
            case .finished:
                if isBook {
                    state = try await trackingRepository.completeBook(
                        source: ref.source,
                        mediaId: ref.mediaId,
                        completedAt: completedAt
                    )
                } else {
                    state = try await trackingRepository.consume(
                        ref: ref,
                        consumedAt: ref.isSingleWeight ? nil : completedAt
                    )
                }
            case .stopped:
                if readsLikeBook, confirmed?.book?.currentJourney != nil {
                    state = try await sendReadingAction("drop", ref: ref, request: BookActionRequest(endDate: day))
                } else {
                    state = try await trackingRepository.update(ref: ref, request: TrackingWriteRequest(status: "Dropped"))
                }
            }
            return Self.outcome(state)
        }
    }

    /// A book's action, or a manga's or a comic's: the same actions, on their own routes.
    private func sendReadingAction(_ action: String, ref: MediaRef, request: BookActionRequest) async throws -> TrackingState? {
        if ref.isSeries {
            return try await trackingRepository.performSeriesAction(ref: ref, action: action, request: request)
        }
        return try await trackingRepository.performBookAction(
            source: ref.source,
            mediaId: ref.mediaId,
            action: action,
            request: request
        )
    }

    @discardableResult
    func removeTracking(for detail: MediaDetail) -> Task<Bool, Never> {
        let ref = detail.ref
        if ref.isSingleWeight, (viewer?.diaryCount ?? 0) > 0 {
            // SW-008: logs keep it watched and the server refuses, so don't show an unwatch that can't land.
            quickActionErrorMessage = "Delete your logs before marking this as unwatched."
            return Task { false }
        }
        let repository = trackingRepository
        return enqueue(TrackingProjection.removed, ref: ref, refresh: .community) {
            try await repository.delete(ref: ref)
            return .untracked
        }
    }

    // MARK: TV writes

    /// TV actions go to the show, whichever page sends them.
    private var tvShowRef: MediaRef { ref.parentTVRef ?? ref }

    /// The season a season page is about; nil on show and episode pages.
    private var pageSeasonNumber: Int? { ref.mediaType == "season" ? ref.seasonNumber : nil }

    /// The confirmed state of one episode: the episode page's own, a write's newer answer, or the season's list.
    func confirmedTVEpisode(seasonNumber: Int, episodeNumber: Int) -> TVEpisodeState? {
        let coordinate = TVEpisodeCoordinate(seasonNumber: seasonNumber, episodeNumber: episodeNumber)
        if let page = detail?.userState?.tv?.episode, page.coordinate == coordinate { return page }
        if let confirmed = tvConfirmed.episodes[coordinate] { return confirmed }
        if let rows = detail?.animeRows, let row = rows.episodes.first(where: { $0.number == episodeNumber }) {
            return rows.state(of: row)
        }
        if let listed = detail?.episodes?.first(where: { $0.tv?.coordinate == coordinate })?.tv { return listed }
        return detail?.tvUnlistedEpisodes?.first(where: { $0.tv.coordinate == coordinate })?.tv
    }

    /// An episode row's state: a confirmed write's answer when the loaded list predates it.
    func tvEpisodeState(_ listed: TVEpisodeState?) -> TVEpisodeState? {
        guard let listed else { return nil }
        return tvConfirmed.episodes[listed.coordinate] ?? listed
    }

    /// A season card's state: a confirmed write's answer when the loaded cards predate it.
    func tvSeasonState(_ listed: TVSeasonState?) -> TVSeasonState? {
        guard let listed else { return nil }
        return tvConfirmed.seasons[listed.seasonNumber] ?? listed
    }

    /// Sends a TV action through the write queue. `request` runs when the write is sent, from confirmed state;
    /// nil means there is nothing left to send. It names this page when it is a season or episode page, so the
    /// response's `tv` carries the page's state and composer (TV-404). The response folds in, then goes to
    /// `tvFollowUp`.
    @discardableResult
    private func sendTV(
        _ action: TVAction,
        projection: TrackingProjection.Projection? = nil,
        eyeSpinner: Bool = false,
        onStateChanged: ((TVStateChange) -> Void)? = nil,
        afterSuccess: ((TVWriteEnvelope) -> Void)? = nil,
        request: @escaping () throws -> TVActionRequest?
    ) -> Task<Bool, Never> {
        let show = tvShowRef
        let repository = trackingRepository
        let page = ref
        return enqueue(
            projection,
            ref: ref,
            refresh: .community,
            eyeSpinner: eyeSpinner,
            onSuccess: { [self] outcome in
                guard case let .tv(response) = outcome else { return }
                var projected = UserMediaState.untracked
                projection?(&projected)
                if page.isAnime {
                    applyAnimeRows(response.envelope)
                } else {
                    tvConfirmed.record(projected: projected.tvPending, envelope: response.envelope)
                }
                afterSuccess?(response.envelope)
                if let tv = response.tracking?.tv ?? response.envelope.tv { onTVShowChange?(tv) }
                tvFollowUp.handle(response.envelope)
            },
            onConflict: onStateChanged.map { handler in
                { error in
                    guard let change = (error as? APIError)?.tvStateChange else { return false }
                    handler(change)
                    return true
                }
            }
        ) {
            guard var body = try request() else { return .unknown }
            if page.isAnime {
                // TV's route with no season.
                body.seasonNumber = nil
                return .tv(try await repository.performAnimeAction(
                    source: show.source,
                    mediaId: show.mediaId,
                    action: action,
                    request: body
                ))
            }
            if page.mediaType == "season" || page.isEpisode {
                body.pageSeasonNumber = page.seasonNumber
                body.pageEpisodeNumber = page.isEpisode ? page.episodeNumber : nil
            }
            return .tv(try await repository.performTVAction(
                source: show.source,
                mediaId: show.mediaId,
                action: action,
                request: body
            ))
        }
    }

    /// An anime write's rows, in the same turn as its state, so the page never shows one without the other (AN-101,
    /// TV-705). A write that named one row answers only that row. Before Home's sheet has loaded its rows, the row its
    /// up next showed keeps the answer until they arrive.
    private func applyAnimeRows(_ envelope: TVWriteEnvelope) {
        if let rows = envelope.rows {
            detail?.animeRows = rows
            tvConfirmed = TVConfirmedWrites()
        } else if let row = envelope.row {
            if var rows = detail?.animeRows {
                rows.apply(row, state: envelope.anime)
                detail?.animeRows = rows
            } else {
                let coordinate = AnimeRows.coordinate(row.number)
                tvConfirmed.episodes[coordinate] = AnimeRows().state(of: row)
                tvConfirmed.watches.episodes[coordinate] = row.isWatched
            }
        }
        if let anime = envelope.anime { onAnimeChange?(anime) }
    }

    /// Home's sheet reads a title's state and rows from their own route, which never waits on a provider beyond a first
    /// open's short try (AN-701). A write made while they load wins: they load again once it lands.
    func loadAnimeRows() async {
        let generation = stateGeneration
        errorMessage = nil
        do {
            let loaded = try await trackingRepository.animeRows(ref: ref)
            guard generation == stateGeneration, !hasPendingWrites else {
                await settled()
                await loadAnimeRows()
                return
            }
            var state = detail?.userState ?? .untracked
            state.adoptAnime(loaded.anime)
            detail?.userState = state
            detail?.animeRows = loaded.rows
            tvConfirmed = TVConfirmedWrites()
            isLoading = false
        } catch is CancellationError {
            return
        } catch {
            errorMessage = (error as? APIError)?.apiErrorMessage ?? error.localizedDescription
            if case APIError.unauthorized = error { onUnauthorized() }
        }
    }

    /// Starts Home's sheet from what its card already shows, so it opens with nothing to wait for (AN-701).
    func seedAnime(_ detail: MediaDetail) {
        self.detail = detail
        isLoading = false
    }

    /// Ticks an aired episode, dated now by the server (TV-100). It shows at once and a failure restores the
    /// confirmed state (TV-705).
    @discardableResult
    func tickTVEpisode(seasonNumber: Int, episodeNumber: Int) -> Task<Bool, Never> {
        let projection = ref.isAnime
            ? TrackingProjection.animeTick(episode: episodeNumber)
            : TrackingProjection.tvTick(season: seasonNumber, episode: episodeNumber)
        return sendTV(.tick, projection: projection) { [self] in
            TVActionRequest(
                seasonNumber: seasonNumber,
                episodeNumber: episodeNumber,
                mutationId: mutationId(for: "tv.tick.\(seasonNumber).\(episodeNumber)")
            )
        }
    }

    /// Unticks the viewing the episode's confirmed state names (TV-102). An episode no longer watched sends nothing.
    @discardableResult
    func untickTVEpisode(seasonNumber: Int, episodeNumber: Int) -> Task<Bool, Never> {
        let isAnime = ref.isAnime
        let projection = isAnime
            ? TrackingProjection.animeUntick(episode: episodeNumber)
            : TrackingProjection.tvUntick(season: seasonNumber, episode: episodeNumber)
        return sendTV(.untick, projection: projection) { [self] in
            guard let episode = confirmedTVEpisode(seasonNumber: seasonNumber, episodeNumber: episodeNumber),
                  episode.watched
            else { return nil }
            // An anime row with no viewing to name unticks the latest one, as the server works it out (AN-902).
            let viewingId = episode.untickViewingId
            if viewingId == nil, !isAnime || episode.untickMessage != nil {
                throw TVPageError(message: episode.untickMessage ?? "Delete your log of this episode first.")
            }
            return TVActionRequest(
                seasonNumber: seasonNumber,
                episodeNumber: episodeNumber,
                viewingId: viewingId,
                mutationId: mutationId(for: "tv.untick.\(viewingId ?? -episodeNumber)")
            )
        }
    }

    /// What stars and the heart do on this page now, as the server says (TV-303, TV-304, AN-301). Nil where the page has
    /// no such rule: an episode page, or another media type.
    var opinionAction: OpinionAction? {
        switch ref.mediaType {
        case "tv": viewer?.tv?.opinionAction
        case "season": viewer?.tv?.season?.opinionAction
        case "anime": viewer?.anime?.opinionAction
        default: nil
        }
    }

    /// Whether an episode shows as watched, counting pending and confirmed writes (TV-705). Before the page has
    /// loaded, those writes alone decide: Continue Watching's episode sheet lists up next's row, and ticks it, while
    /// its season loads (TV-701).
    func tvIsWatched(_ episode: TVEpisodeState) -> Bool {
        if let viewer { return viewer.tvIsWatched(episode) }
        var state = UserMediaState.untracked
        state.tvPending = tvConfirmed.watches
        for write in pending { write.project(&state) }
        return state.tvIsWatched(episode)
    }

    /// An episode tick, from a season's list, the Up next row or the episode page's eye: ticks it, unticks it, or
    /// says why it can't (TV-100, TV-102).
    func toggleTVEpisode(_ episode: TVEpisodeState) {
        let isWatched = tvIsWatched(episode)
        if isWatched {
            let confirmed = confirmedTVEpisode(seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber)
            if let confirmed, confirmed.watched, confirmed.untickViewingId == nil,
               !ref.isAnime || confirmed.untickMessage != nil {
                tvNotice = confirmed.untickMessage ?? "Delete your log of this episode first."
                return
            }
            untickTVEpisode(seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber)
        } else if episode.aired, episode.listed {
            tickTVEpisode(seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber)
        } else if !episode.aired {
            tvNotice = "This episode hasn't aired yet."
        }
    }

    /// The Up next row's tick: up next is aired and unwatched, so a tap ticks it, and a second tap before the page
    /// moves on unticks it.
    func toggleTVUpNext(_ upNext: TVEpisodePointer) {
        if viewer?.tvPending.episodes[upNext.coordinate] == true {
            untickTVEpisode(seasonNumber: upNext.seasonNumber, episodeNumber: upNext.episodeNumber)
        } else {
            tickTVEpisode(seasonNumber: upNext.seasonNumber, episodeNumber: upNext.episodeNumber)
        }
    }

    /// The rail's eye on a TV page. The episode eye ticks and unticks; the show and season eyes follow `eye.tap`
    /// (TV-300, TV-302): mark at once, confirm first, unmark at once, confirm first, or say why not.
    func tapTVEye() {
        guard let viewer, !confirmingEyeWrite else { return }
        switch ref.mediaType {
        case "anime":
            guard let anime = viewer.anime, let eye = anime.eye else { return }
            handleTVEye(eye, seasonNumber: nil, version: anime.version)
        case "episode":
            if let episode = viewer.tv?.episode {
                toggleTVEpisode(episode)
            } else if !viewer.isTracked, let seasonNumber = ref.seasonNumber, let episodeNumber = ref.episodeNumber {
                tickTVEpisode(seasonNumber: seasonNumber, episodeNumber: episodeNumber)
            }
        case "season":
            guard let season = viewer.tv?.season, let eye = season.eye else { return }
            handleTVEye(eye, seasonNumber: season.seasonNumber, version: viewer.tv?.version)
        default:
            guard let tv = viewer.tv, let eye = tv.eye else { return }
            handleTVEye(eye, seasonNumber: nil, version: tv.version)
        }
    }

    private func handleTVEye(_ eye: TVEyeState, seasonNumber: Int?, version: Int?) {
        switch eye.tap {
        case .mark:
            markTVWatched(seasonNumber: seasonNumber)
        case .markConfirm:
            tvConfirmation = TVPageConfirmation(
                kind: .mark(seasonNumber: seasonNumber),
                prompt: TVTrackingPresentation.eyePrompt(for: eye) ?? "Mark all aired episodes watched?",
                expectedVersion: nil
            )
        case .unmarkMarks:
            unmarkTV(seasonNumber: seasonNumber, confirmed: false, expectedVersion: nil)
        case .unmarkConfirm:
            tvConfirmation = TVPageConfirmation(
                kind: .unmark(seasonNumber: seasonNumber),
                prompt: TVTrackingPresentation.eyePrompt(for: eye) ?? "Mark all episodes unwatched?",
                expectedVersion: version
            )
        case .blocked, .nothingAired:
            tvNotice = TVTrackingPresentation.eyeMessage(for: eye)
        case .unknown:
            break
        }
    }

    /// The user confirmed a TV dialog.
    func confirmTV(_ confirmation: TVPageConfirmation) {
        if tvConfirmation == confirmation { tvConfirmation = nil }
        switch confirmation.kind {
        case let .mark(seasonNumber):
            markTVWatched(seasonNumber: seasonNumber)
        case let .unmark(seasonNumber):
            unmarkTV(seasonNumber: seasonNumber, confirmed: true, expectedVersion: confirmation.expectedVersion)
        case let .markUpTo(coordinate):
            markTVUpTo(coordinate)
        case .remove:
            removeTVShow(expectedVersion: confirmation.expectedVersion)
        }
    }

    /// The show eye (`seasonNumber` nil) or a season or Specials eye marks every aired episode under it, undated
    /// (TV-300, TV-004).
    @discardableResult
    func markTVWatched(seasonNumber: Int?) -> Task<Bool, Never> {
        let projection = ref.isAnime ? TrackingProjection.animeMarked : TrackingProjection.tvMarked(season: seasonNumber)
        return sendTV(.markWatched, projection: projection, eyeSpinner: true) { [self] in
            TVActionRequest(seasonNumber: seasonNumber, mutationId: mutationId(for: "tv.mark.\(seasonNumber ?? -1)"))
        }
    }

    /// A filled eye's undo (TV-302). Case 3 is `confirmed`: it carries the version its dialog showed, and a show
    /// that changed since asks again with the new count (TV-705).
    @discardableResult
    func unmarkTV(seasonNumber: Int?, confirmed: Bool, expectedVersion: Int?) -> Task<Bool, Never> {
        sendTV(
            .unmark,
            eyeSpinner: true,
            onStateChanged: { [self] change in
                guard change.count > 0 else { return }
                tvConfirmation = TVPageConfirmation(
                    kind: .unmark(seasonNumber: seasonNumber),
                    prompt: TVTrackingPresentation.eyePrompt(
                        for: TVEyeState(filled: true, tap: .unmarkConfirm, count: change.count)
                    ) ?? "Mark all \(change.count) episodes unwatched?",
                    expectedVersion: change.stateVersion
                )
            },
            afterSuccess: { [self] envelope in tvConfirmed.recordUnmark(seasonNumber: seasonNumber, envelope: envelope) }
        ) { [self] in
            TVActionRequest(
                seasonNumber: seasonNumber,
                mutationId: mutationId(for: "tv.unmark.\(seasonNumber ?? -1).\(expectedVersion ?? -1)"),
                expectedVersion: confirmed ? expectedVersion : nil,
                confirm: confirmed ? true : nil
            )
        }
    }

    /// Long-press "Mark watched up to here" on an episode row asks first, naming the range (TV-108).
    func askMarkTVUpTo(_ episode: TVEpisodeState) {
        guard episode.canMarkUpTo, episode.markUpToPrompt != nil else { return }
        tvConfirmation = TVPageConfirmation(
            kind: .markUpTo(episode.coordinate),
            prompt: TVTrackingPresentation.markUpToPrompt(for: episode),
            expectedVersion: nil
        )
    }

    @discardableResult
    func markTVUpTo(_ coordinate: TVEpisodeCoordinate) -> Task<Bool, Never> {
        // This season's aired regular episodes up to here show as watched until the server answers.
        let shown = (detail?.episodes ?? []).compactMap(\.tv).filter {
            $0.seasonNumber == coordinate.seasonNumber && $0.episodeNumber <= coordinate.episodeNumber
                && $0.aired && $0.listed && !$0.isSpecial
        }.map(\.coordinate)
        let projection: TrackingProjection.Projection = ref.isAnime
            ? TrackingProjection.animeMarked(upTo: coordinate.episodeNumber)
            : { state in
                for episode in shown { state.tvPending.episodes[episode] = true }
            }
        return sendTV(.markUpTo, projection: projection) { [self] in
            TVActionRequest(
                seasonNumber: coordinate.seasonNumber,
                episodeNumber: coordinate.episodeNumber,
                mutationId: mutationId(for: "tv.markUpTo.\(coordinate.seasonNumber).\(coordinate.episodeNumber)")
            )
        }
    }

    /// Watching, Resume, Planning, Pause, Drop (already confirmed), Rewatch and Stop Rewatching from a + menu
    /// (TV-005 to TV-007, TV-600, TV-602). `seasonNumber` makes Rewatch a season rewatch.
    @discardableResult
    func performTVAction(_ action: TVAction, seasonNumber: Int? = nil) -> Task<Bool, Never> {
        let choice: (String) -> TrackingProjection.Projection = ref.isAnime
            ? TrackingProjection.animeChoice(status:)
            : TrackingProjection.tvChoice(status:)
        let projection: TrackingProjection.Projection?
        switch action {
        case .watching, .resume: projection = choice("In progress")
        case .planning: projection = choice("Planning")
        case .pause: projection = choice("Paused")
        case .drop: projection = choice("Dropped")
        default: projection = nil
        }
        return sendTV(action, projection: projection) { [self] in
            TVActionRequest(
                seasonNumber: seasonNumber,
                mutationId: mutationId(for: "tv.\(action.rawValue).\(seasonNumber ?? -1)")
            )
        }
    }

    /// Remove from Library, after the count dialog (TV-003). A show that changed since the dialog changes nothing,
    /// and the page asks again with the new count (TV-705).
    @discardableResult
    func removeTVShow(expectedVersion: Int?) -> Task<Bool, Never> {
        sendTV(
            .remove,
            projection: TrackingProjection.removed,
            onStateChanged: { [self] change in
                tvConfirmation = TVPageConfirmation(
                    kind: .remove,
                    prompt: ref.isAnime
                        ? AnimeTrackingPresentation.removePrompt(count: change.count)
                        : TVTrackingPresentation.removePrompt(count: change.count),
                    expectedVersion: change.stateVersion
                )
            },
            afterSuccess: { [self] _ in tvConfirmed = TVConfirmedWrites() }
        ) { [self] in
            TVActionRequest(
                mutationId: mutationId(for: "tv.remove.\(expectedVersion ?? -1)"),
                expectedVersion: expectedVersion
            )
        }
    }

    /// Show and season stars: half steps 1-10, sent as stars, or nil to clear, with the season number on a season
    /// page (TV-504). On a show the user hasn't started they mark it watched; on a started one they are opinion
    /// only (TV-303, TV-304).
    @discardableResult
    func rateTV(steps: Int) -> Task<Bool, Never> {
        let steps = min(max(steps, 0), 10)
        let wire = String.starRatingWire(halfSteps: steps)
        let seasonNumber = pageSeasonNumber
        return sendTV(.rate, projection: TrackingProjection.rating(wire, impliesCompletion: false)) { [self] in
            TVActionRequest(
                seasonNumber: seasonNumber,
                mutationId: mutationId(for: "tv.rate.\(seasonNumber ?? -1).\(steps)"),
                rating: steps > 0 ? steps : nil,
                includesRating: true
            )
        }
    }

    /// A TV heart (TV-303, TV-305): the like response's TV keys fold in, and the earlier-episodes question it may
    /// carry goes to `tvFollowUp`. Like requests carry no mutation ID.
    private func toggleTVLike(ref: MediaRef, liked: Bool) -> Task<Bool, Never> {
        let repository = mediaRepository
        let received = TVLikeEnvelopeBox()
        return enqueue(
            TrackingProjection.like(liked, impliesCompletion: false),
            ref: ref,
            refresh: .community,
            errorsTo: \.likeErrorMessage,
            onSuccess: { [self] _ in
                guard let envelope = received.envelope else { return }
                if ref.isAnime {
                    applyAnimeRows(envelope)
                } else {
                    tvConfirmed.record(projected: TVPendingWatches(), envelope: envelope)
                }
                tvFollowUp.handle(envelope)
            }
        ) { [self] in
            let response = try await repository.setLiked(ref: ref, liked: liked)
            received.envelope = response.tvEnvelope
            return .liked(response.liked, tvLikeState(response))
        }
    }

    /// The page's state after a TV heart, from the confirmed state the response lands on.
    private func tvLikeState(_ response: MediaLikeResponse) -> UserMediaState {
        let current = detail?.userState ?? .untracked
        var state = response.media?.userState ?? current
        state.hasLiked = response.liked
        let envelope = response.tvEnvelope
        if let tv = envelope.tv {
            state.tv = tv.keepingPageScope(of: current.tv, season: envelope.season, episode: envelope.episode)
        } else {
            state.tv = current.tv
        }
        if let anime = envelope.anime { state.adoptAnime(anime) }
        if let pageSeason = current.tv?.season, let season = envelope.season,
           season.seasonNumber == pageSeason.seasonNumber {
            state.isTracked = season.started
            state.status = season.status
            state.rating = season.rating
            state.hasLiked = season.liked
        }
        if let pageEpisode = current.tv?.episode, let episode = envelope.episode,
           episode.coordinate == pageEpisode.coordinate {
            state.isTracked = episode.viewingCount > 0
            state.hasLiked = episode.liked
        }
        return state
    }

    /// The earlier-episodes Yes, which `tvFollowUp` sends itself (TV-107).
    private func applyTVFollowUpResponse(_ response: TVActionResponse) {
        confirm(.tv(response))
        if ref.isAnime {
            applyAnimeRows(response.envelope)
        } else {
            tvConfirmed.record(projected: TVPendingWatches(), envelope: response.envelope)
        }
        if let tv = response.tracking?.tv ?? response.envelope.tv { onTVShowChange?(tv) }
        retainedMutationIds.removeAll()
        MediaStateChange.post(ref: ref, origin: changeOrigin)
        scheduleRefresh(.community, after: writeRefreshDelay)
    }

    /// Hands a saved log's envelope to `tvFollowUp` once its composer has closed, so the question or the next
    /// composer doesn't collide with the closing one.
    func releaseDeferredTVFollowUp() {
        guard let envelope = deferredTVEnvelope else { return }
        deferredTVEnvelope = nil
        tvFollowUp.handle(envelope)
    }

    @discardableResult
    func saveProgress(_ request: ProgressUpdateSaveRequest, for detail: MediaDetail) -> Task<Bool, Never> {
        guard detail.ref.mediaType != "game" else {
            progressErrorMessage = "Update hours and percentage through the game's playthrough."
            return Task { false }
        }
        guard !isSavingProgress else { return Task { false } }
        isSavingProgress = true
        let ref = detail.ref
        return enqueue(nil, ref: ref, errorsTo: \.progressErrorMessage) { [self] in
            defer { isSavingProgress = false }
            if ref.isSeries {
                // A whole number, and the server's answer says whether the log screen follows (MC-001, MC-100).
                return .state(try await trackingRepository.updateSeriesProgress(ref: ref, request: SeriesProgressRequest(
                    value: request.value.map { NSDecimalNumber(decimal: $0).intValue },
                    mutationId: mutationId(for: "series.progress"),
                    progressedOn: request.progressedOn,
                    note: request.note.words,
                    containsSpoilers: request.note.spoilerMark
                )))
            }
            var state = try await trackingRepository.updateBookProgress(
                source: ref.source,
                mediaId: ref.mediaId,
                request: BookProgressRequest(
                    progressType: request.mode.apiValue,
                    value: request.value,
                    notes: "",
                    progressedOn: request.progressedOn,
                    note: request.note.words,
                    containsSpoilers: request.note.spoilerMark
                )
            )
            // A note alone moved nothing, so the server's place stands, in the unit the title is already shown in.
            if let value = request.value {
                let saved = progressState(value: value, mode: request.mode, detail: detail, fallback: state.progress)
                state = state.replacingProgress(saved)
                ProgressDisplayPreferences.setMode(request.mode, for: ref)
            }
            return .state(state)
        }
    }

    @discardableResult
    func performBookAction(_ action: String, for detail: MediaDetail) -> Task<Bool, Never> {
        let ref = detail.ref
        let today = CalendarDateCodec.string(from: Date())
        let projection: TrackingProjection.Projection?
        switch action {
        case "pause": projection = TrackingProjection.pauseBook()
        case "resume": projection = TrackingProjection.startBook(today: today)
        case "drop": projection = TrackingProjection.dropBook(today: today)
        case "mark_read": projection = TrackingProjection.status("Completed")
        case "keep_reading": projection = TrackingProjection.keepReading(today: today)
        case "reread": projection = TrackingProjection.reread(today: today)
        default: projection = nil
        }
        let refresh: RefreshNeed = ["undo_read", "delete_undated_read"].contains(action) ? .community : .none
        return enqueue(projection, ref: ref, refresh: refresh, eyeSpinner: action == "undo_read") { [self] in
            if action == "undo_read" {
                if ref.isSeries {
                    return Self.outcome(try await trackingRepository.performSeriesAction(ref: ref, action: action, request: BookActionRequest()))
                }
                return Self.outcome(try await trackingRepository.undoBookRead(source: ref.source, mediaId: ref.mediaId))
            }
            // These start or end an attempt: a retry after a failure applies once (BK-501).
            let startsAttempt = ["restart", "keep_reading", "reread"].contains(action)
            return Self.outcome(try await sendReadingAction(action, ref: ref, request: BookActionRequest(
                mutationId: startsAttempt ? mutationId(for: "book.\(action)") : UUID(),
                startDate: startsAttempt || action == "resume" ? today : nil,
                endDate: action == "drop" || action == "restart" ? today : nil
            )))
        }
    }

    @discardableResult
    func updateBookJourney(_ journey: BookJourneyState, startDate: Date?, endDate: Date?, for detail: MediaDetail) -> Task<Bool, Never> {
        let ref = detail.ref
        let request = BookJourneyWriteRequest(
            startDate: startDate.map { CalendarDateCodec.string(from: $0) },
            endDate: endDate.map { CalendarDateCodec.string(from: $0) }
        )
        return enqueue(nil, ref: ref, errorsTo: \.formErrorMessage) { [self] in
            let journeyId = try confirmedJourneyId(for: journey)
            if ref.isSeries {
                return .state(try await trackingRepository.updateSeriesAttempt(ref: ref, attemptId: journeyId, request: request))
            }
            return .state(try await trackingRepository.updateBookJourney(
                source: ref.source,
                mediaId: ref.mediaId,
                journeyId: journeyId,
                request: request
            ))
        }
    }

    @discardableResult
    func deleteBookJourney(_ journey: BookJourneyState, for detail: MediaDetail) -> Task<Bool, Never> {
        let ref = detail.ref
        return enqueue(nil, ref: ref) { [self] in
            let journeyId = try confirmedJourneyId(for: journey)
            if ref.isSeries {
                return Self.outcome(try await trackingRepository.deleteSeriesAttempt(ref: ref, attemptId: journeyId))
            }
            return Self.outcome(try await trackingRepository.deleteBookJourney(
                source: ref.source,
                mediaId: ref.mediaId,
                journeyId: journeyId
            ))
        }
    }

    @discardableResult
    func performGameAction(_ action: String, for detail: MediaDetail) -> Task<Bool, Never> {
        let ref = detail.ref
        let today = CalendarDateCodec.string(from: Date())
        let projection: TrackingProjection.Projection?
        switch action {
        case "start", "resume": projection = TrackingProjection.startGame(today: today)
        case "pause": projection = TrackingProjection.pauseGame()
        case "drop": projection = TrackingProjection.dropGame(today: today)
        case "mark_completed": projection = TrackingProjection.status("Completed")
        default: projection = nil
        }
        let refresh: RefreshNeed = ["undo_completed", "delete_undated_completion"].contains(action) ? .community : .none
        return enqueue(projection, ref: ref, refresh: refresh, eyeSpinner: action == "undo_completed") { [self] in
            Self.outcome(try await trackingRepository.performGameAction(ref: ref, action: action, request: BookActionRequest(
                mutationId: mutationId(for: "game.\(action)"),
                startDate: ["start", "restart", "resume"].contains(action) ? today : nil,
                endDate: ["drop", "restart"].contains(action) ? today : nil
            )))
        }
    }

    @discardableResult
    func updateGamePlaythrough(_ playthrough: GamePlaythroughState, request: GamePlaythroughWriteRequest, for detail: MediaDetail) -> Task<Bool, Never> {
        let ref = detail.ref
        return enqueue(nil, ref: ref, errorsTo: \.formErrorMessage) { [self] in
            let playthroughId = try confirmedPlaythroughId(for: playthrough)
            return .state(try await trackingRepository.updateGamePlaythrough(ref: ref, playthroughId: playthroughId, request: request))
        }
    }

    @discardableResult
    func deleteGamePlaythrough(_ playthrough: GamePlaythroughState, for detail: MediaDetail) -> Task<Bool, Never> {
        let ref = detail.ref
        return enqueue(nil, ref: ref) { [self] in
            let playthroughId = try confirmedPlaythroughId(for: playthrough)
            do {
                return Self.outcome(try await trackingRepository.deleteGamePlaythrough(ref: ref, playthroughId: playthroughId))
            } catch APIError.httpStatus(404, _) {
                // A retry after a lost response can find the playthrough already deleted.
                return .unknown
            }
        }
    }

    /// Folds a saved log's response in before the composer dismisses. MediaLogView has already posted the change
    /// with this page's origin.
    ///
    /// A TV log's envelope folds the show's state in, and is kept for `tvFollowUp` until the composer has closed
    /// (`releaseDeferredTVFollowUp`): an episode log can finish a season, and a first log can ask about earlier
    /// episodes (TV-107, TV-403). `followsUp` is false for the season-finish composer's own log.
    func applyLogSave(_ result: MediaLogSaveResult, followsUp: Bool = true) {
        // A saved log is a successful write: an id kept from an earlier failure must not make a later start a no-op.
        retainedMutationIds.removeAll()
        if ref.isAnime {
            applyAnimeLogSave(result, followsUp: followsUp)
            return
        }
        if let envelope = result.tvEnvelope {
            if let tv = envelope.tv, detail != nil {
                var state = detail?.userState ?? .untracked
                if ref.mediaType == "tv" {
                    state.tv = tv.keepingPageScope(of: state.tv, season: envelope.season, episode: envelope.episode)
                    // Every log puts the show in the library (TV-400).
                    state.isTracked = tv.inLibrary
                    state.status = tv.status
                } else {
                    // A season or episode page takes its own level's state, and the composer defaults after the
                    // log, from the response at once (TV-400, TV-404, TV-705).
                    state = state.applying(tvEnvelope: envelope, tracking: nil)
                }
                stateGeneration += 1
                if detail?.userState != state { detail?.userState = state }
            }
            // A season or show log counts every aired episode under it watched (TV-401), as that level's eye does.
            var counted = TVPendingWatches()
            switch result.ref.mediaType {
            case "season": if let seasonNumber = result.ref.seasonNumber { counted.markedSeasons.insert(seasonNumber) }
            case "tv": counted.markedShow = true
            default: break
            }
            tvConfirmed.record(projected: counted, envelope: envelope)
            if let tv = envelope.tv { onTVShowChange?(tv) }
            if followsUp, envelope.hasFollowUp { deferredTVEnvelope = envelope }
            scheduleRefresh(.communityAndReviews, after: writeRefreshDelay)
            return
        }
        guard result.ref.id == ref.id, let tracking = result.tracking else {
            scheduleRefresh(.full, after: .zero)
            return
        }
        if let entry = result.diaryEntry {
            confirm(.completion(BookCompletionResponse(tracking: tracking, diaryEntry: entry)))
        } else {
            confirm(.state(tracking))
        }
        scheduleRefresh(result.diaryEntry == nil ? .community : .communityAndReviews, after: writeRefreshDelay)
    }

    /// An anime log's state and rows fold in at once (AN-400). Its stars and heart come with the refresh that follows.
    private func applyAnimeLogSave(_ result: MediaLogSaveResult, followsUp: Bool) {
        if let envelope = result.tvEnvelope {
            if let anime = envelope.anime, detail != nil {
                var state = detail?.userState ?? .untracked
                state.adoptAnime(anime)
                stateGeneration += 1
                if detail?.userState != state { detail?.userState = state }
            }
            applyAnimeRows(envelope)
            if followsUp, envelope.hasFollowUp { deferredTVEnvelope = envelope }
        }
        scheduleRefresh(.full, after: writeRefreshDelay)
    }

    private func progressState(
        value: Decimal,
        mode: ProgressUpdateMode,
        detail: MediaDetail,
        fallback: ProgressState?
    ) -> ProgressState {
        let max: Decimal?
        switch mode {
        case .percentage:
            max = Decimal(100)
        case .pages:
            max = detail.progressTotalPages.map { Decimal($0) } ?? fallback?.max
        }
        return ProgressState(
            kind: mode.apiValue,
            value: value,
            max: max,
            unit: mode.unit
        )
    }

    func applyPosterSave(_ response: PosterSaveResponse) {
        guard let ref = detail?.ref else { return }
        detail = detail?.replacingPoster(with: response)
        MediaStateChange.post(ref: ref, origin: changeOrigin)
    }

    /// The new copy's name and length show at once; its cover, details and progress come with the page's reload.
    func applyEditionSave(_ edition: BookEditionState) {
        guard let ref = detail?.ref else { return }
        detail?.bookEdition = edition
        detail?.details?["number_of_pages"] = edition.totalPages.map { .number(Double($0)) }
        needsWholeDetail = true
        MediaStateChange.post(ref: ref, origin: changeOrigin)
        scheduleRefresh(.full, after: .zero)
    }

    func applyBackdropSave(_ response: BackdropSaveResponse) {
        detail = detail?.replacingBackdrop(with: response)
    }

    func applyLogoSave(_ response: LogoSaveResponse) {
        detail = detail?.replacingLogo(with: response)
    }
}

/// A write that would need a playthrough or journey the server hasn't created yet.
private struct PendingWriteError: LocalizedError {
    var errorDescription: String? { "This is still saving. Try again in a moment." }
}

/// A TV write the page refuses before sending, with the server's reason (an untick of a logged viewing, TV-102).
private struct TVPageError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Carries a TV heart's envelope from the request to the moment it confirms.
private final class TVLikeEnvelopeBox {
    var envelope: TVWriteEnvelope?
}

enum MediaDetailQuickAction {
    case planning
    case currently
    case paused
    case finished
    case stopped
}

struct MediaRatingPickerState: Equatable {
    private(set) var isPresented = false
    var draftHalfSteps = 0
    private(set) var confirmedHalfSteps = 0
    private(set) var hasLocallyWatched = false

    var showsConfirm: Bool { draftHalfSteps != confirmedHalfSteps }

    mutating func open(markLocallyWatched: Bool = true) {
        draftHalfSteps = confirmedHalfSteps
        if markLocallyWatched { hasLocallyWatched = true }
        isPresented = true
    }

    mutating func dismiss() {
        draftHalfSteps = confirmedHalfSteps
        isPresented = false
    }

    mutating func confirm() {
        confirmedHalfSteps = draftHalfSteps
        isPresented = false
    }

    mutating func syncConfirmed(_ halfSteps: Int) {
        confirmedHalfSteps = halfSteps
        if !isPresented {
            draftHalfSteps = halfSteps
        }
    }

    mutating func rollbackWatch() {
        hasLocallyWatched = false
    }

    /// The local watch only bridges the wait for the server. Once the server says the item
    /// isn't completed (a deleted playthrough, completion or log), the eye follows it.
    mutating func syncCompleted(_ isCompleted: Bool) {
        if !isCompleted { hasLocallyWatched = false }
    }

    mutating func resetAfterUnwatch() {
        self = MediaRatingPickerState()
    }
}

/// Where stars and a heart go on a page with a rule for them (TV-303, TV-304, AN-301): the log screen holding the value
/// when the page is partway, otherwise the direct set. A write still on its way can change which, so the answer waits for
/// it (a first tick makes a show partway). Nothing changes until the log saves, so the stars on screen go back to what
/// they were before it opens, and cancelling it leaves them there.
@MainActor
struct MediaOpinionRouter {
    let page: MediaDetailViewModel
    /// The stars on screen.
    let picker: Binding<MediaRatingPickerState>
    /// Opens the log screen holding the stars or the heart.
    let openLog: (_ ratingSteps: Int?, _ liked: Bool?) -> Void

    /// Stars on a show, a season or an anime title.
    func rate(halfSteps: Int) {
        route(isGiving: halfSteps > 0) {
            restoreStars()
            openLog(halfSteps, nil)
        } sets: {
            let write = page.rateTV(steps: halfSteps)
            Task {
                if !(await write.value) { restoreStars() }
            }
        }
    }

    /// The heart, on any page: only a page with a rule for it can open the log screen.
    func like(_ detail: MediaDetail) {
        route(isGiving: page.viewer?.hasLiked != true) {
            openLog(nil, true)
        } sets: {
            let write = page.toggleMediaLike(for: detail)
            Task {
                if !(await write.value) { picker.wrappedValue.rollbackWatch() }
            }
        }
    }

    private func route(isGiving: Bool, opensLog: @escaping () -> Void, sets: @escaping () -> Void) {
        let route = {
            if page.opinionAction?.opensLog(isGiving: isGiving) == true { opensLog() } else { sets() }
        }
        guard page.hasPendingWrites, page.opinionAction != nil else {
            route()
            return
        }
        Task {
            if await page.settled() { route() } else { restoreStars() }
        }
    }

    /// The stars on screen go back to the confirmed value.
    private func restoreStars() {
        picker.wrappedValue.syncConfirmed(page.viewer?.rating?.ratingHalfSteps ?? 0)
    }
}

private struct GameCompletionPresentation: Identifiable {
    let id = UUID()
    let playthroughId: Int?
    let liked: Bool?
    let ratingSteps: Int?
}

private enum MediaDetailSheet: Identifiable {
    case bookGameActions
    case tvActions
    case addToList

    var id: String {
        switch self {
        case .bookGameActions: "bookGameActions"
        case .tvActions: "tvActions"
        case .addToList: "addToList"
        }
    }
}

struct PresentedDiaryEntry: Identifiable {
    let id: Int
}

private struct PresentedMediaDiary: Identifiable {
    let detail: MediaDetail

    var id: String { detail.ref.id }
    var title: String { "\(detail.displayTitle) Logs" }
}

struct MediaPersonCredit: Hashable {
    let name: String
    let personRef: PersonRef?
}

struct MediaCreditPresentation: Hashable {
    let label: String
    let people: [MediaPersonCredit]

    var heroPeople: [MediaPersonCredit] {
        Array(people.prefix(2))
    }

    var heroMoreCount: Int {
        max(0, people.count - heroPeople.count)
    }

    static func make(for detail: MediaDetail) -> MediaCreditPresentation? {
        if detail.ref.mediaType == "music" {
            return musicArtists(detail.music?.artistCredit ?? [])
        }
        if detail.ref.mediaType == "manga" {
            var seen = Set<String>()
            let authors = detail.details?["authors"]?.displayStrings ?? []
            let names = authors.isEmpty ? (detail.crew ?? []).prefix(1).map(\.name) : authors
            let creatorsByName = (detail.crew ?? []).reduce(into: [String: CreditPerson]()) {
                $0[$1.name.lowercased()] = $0[$1.name.lowercased()] ?? $1
            }
            let people = names.compactMap { name -> MediaPersonCredit? in
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { return nil }
                return MediaPersonCredit(
                    name: name,
                    personRef: creatorsByName[name.lowercased()]?.personRef
                )
            }
            guard !people.isEmpty else { return nil }
            return MediaCreditPresentation(
                label: people.count == 1 ? "Author" : "Authors",
                people: people
            )
        }
        guard detail.ref.source == "tmdb" else { return nil }

        let configuration: (pluralKey: String, singularKey: String, singularIDKey: String, singularLabel: String, pluralLabel: String)
        switch detail.ref.mediaType {
        case "movie":
            configuration = ("directors", "director", "director_id", "Director", "Directors")
        case "tv":
            configuration = ("creators", "creator", "creator_id", "Creator", "Creators")
        default:
            return nil
        }

        let people = pluralPeople(in: detail.details?[configuration.pluralKey])
        let resolvedPeople = people.isEmpty
            ? legacyPerson(
                name: detail.details?[configuration.singularKey]?.stringValue,
                id: identifier(in: detail.details?[configuration.singularIDKey])
            ).map { [$0] } ?? []
            : people
        guard !resolvedPeople.isEmpty else { return nil }

        return MediaCreditPresentation(
            label: resolvedPeople.count == 1 ? configuration.singularLabel : configuration.pluralLabel,
            people: resolvedPeople
        )
    }

    static func musicArtists(_ credits: [MusicArtistCredit]) -> MediaCreditPresentation? {
        var seen = Set<String>()
        let people = credits.compactMap { credit -> MediaPersonCredit? in
            let name = credit.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let key = credit.personRef.map { "id:\($0.id)" } ?? "name:\(name.lowercased())"
            guard seen.insert(key).inserted else { return nil }
            return MediaPersonCredit(name: name, personRef: credit.personRef)
        }
        guard !people.isEmpty else { return nil }
        return MediaCreditPresentation(
            label: people.count == 1 ? "Artist" : "Artists",
            people: people
        )
    }

    private static func pluralPeople(in value: JSONValue?) -> [MediaPersonCredit] {
        guard case let .array(values) = value else { return [] }
        var seen = Set<String>()
        return values.compactMap { value in
            guard case let .object(person) = value,
                  let name = person["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty
            else { return nil }
            let id = identifier(in: person["id"])?.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = id.map { "id:\($0)" } ?? "name:\(name.lowercased())"
            guard seen.insert(key).inserted else { return nil }
            return MediaPersonCredit(
                name: name,
                personRef: id.flatMap { $0.isEmpty ? nil : PersonRef(source: "tmdb", id: $0) }
            )
        }
    }

    private static func legacyPerson(name: String?, id: String?) -> MediaPersonCredit? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        let id = id?.trimmingCharacters(in: .whitespacesAndNewlines)
        return MediaPersonCredit(
            name: name,
            personRef: id.flatMap { $0.isEmpty ? nil : PersonRef(source: "tmdb", id: $0) }
        )
    }

    private static func identifier(in value: JSONValue?) -> String? {
        switch value {
        case let .string(id):
            id
        case let .number(id) where id.rounded() == id:
            String(Int(id))
        default:
            nil
        }
    }
}

private struct MediaDetailChip: Hashable, Identifiable {
    let label: String
    let discoverRequest: MediaDiscoverRequest?
    /// The book's edition, which opens the ones to pick from.
    var opensEditions = false

    var id: String {
        [label, discoverRequest?.id ?? "_"].joined(separator: ":")
    }
}

enum MediaArtworkCustomization {
    static func supportsPoster(source: String, mediaType: String) -> Bool {
        if source == "mal", mediaType == "anime" {
            return true
        }
        if mediaType == "manga", ["mal", "mangaupdates"].contains(source) {
            return true
        }
        if source == "tmdb", ["movie", "tv", "season"].contains(mediaType) {
            return true
        }
        if source == "musicbrainz", mediaType == "music" {
            return true
        }
        if source == "igdb", mediaType == "game" {
            return true
        }
        return mediaType == "book" && ["openlibrary", "hardcover"].contains(source)
    }

    static func supportsBackdrop(source: String, mediaType: String) -> Bool {
        if source == "mal", mediaType == "anime" {
            return true
        }
        if mediaType == "manga", ["mal", "mangaupdates"].contains(source) {
            return true
        }
        if source == "tmdb", ["movie", "tv", "season", "episode"].contains(mediaType) {
            return true
        }
        return source == "igdb" && mediaType == "game"
    }

    static func supportsLogo(source: String, mediaType: String) -> Bool {
        if source == "tmdb", ["movie", "tv"].contains(mediaType) {
            return true
        }
        return source == "igdb" && mediaType == "game"
    }
}

enum MediaExternalRatingPresentation {
    static func includes(source: String, mediaType: String) -> Bool {
        let normalizedSource = source.lowercased()
        if mediaType == "season" {
            return normalizedSource == "tmdb"
        }
        if mediaType == "music" || ["spine", "google books", "igdb", "hardcover", "openlibrary"].contains(normalizedSource) {
            return false
        }
        if mediaType == "manga", normalizedSource == "mangaupdates" {
            return false
        }
        if normalizedSource == "tmdb", ["movie", "tv"].contains(mediaType) {
            return false
        }
        return true
    }

    static func order(for source: String) -> Int {
        switch source.lowercased() {
        case "letterboxd": 0
        case "rotten tomatoes": 1
        case "imdb": 2
        case "metacritic": 3
        case "steam": 4
        case "mal", "myanimelist": 5
        case "anilist": 6
        case "goodreads": 7
        default: 8
        }
    }

    static func showsExternalRatingPlaceholder(
        mediaType: String,
        ratings: [ExternalRating],
        preparation: MediaExternalRatingsPreparation?
    ) -> Bool {
        mediaType != "music"
            && preparation?.state == .pending
            && !ratings.contains {
                !$0.value.isEmpty && includes(source: $0.source, mediaType: mediaType)
            }
    }
}

enum MangaYearPresentation {
    static func value(startDate: String?, endDate: String?, status: String?) -> String? {
        guard let startYear = startDate?.yearPrefix else { return nil }
        let normalizedStatus = status?.lowercased() ?? ""
        if ["publishing", "hiatus", "releasing", "ongoing"].contains(where: normalizedStatus.contains) {
            return "\(startYear)–"
        }
        guard let endYear = endDate?.yearPrefix else { return startYear }
        return endYear == startYear ? startYear : "\(startYear)–\(endYear)"
    }
}

struct MusicStreamingDestination: Hashable, Identifiable {
    let label: String
    let url: URL
    var kind: String?

    var id: String { url.absoluteString }

    /// "album" or no kind opens the album itself; "search" opens the service's search for it.
    var opensAlbum: Bool {
        guard let kind = kind?.lowercased() else { return true }
        return kind == "album"
    }
}

enum MusicAlbumPresentation {
    static func artistCreditText(_ credits: [MusicArtistCredit]) -> String? {
        let value = credits
            .map { "\($0.name)\($0.joinPhrase)" }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    static func releaseType(_ music: MusicDetail) -> String? {
        ([music.primaryType] + music.secondaryTypes.map(Optional.some))
            .compactMap { $0?.nilIfEmpty }
            .joined(separator: " · ")
            .nilIfEmpty
    }

    static func duration(_ milliseconds: Int?) -> String? {
        guard let milliseconds, milliseconds >= 0 else { return nil }
        let seconds = milliseconds / 1_000
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// Music videos on the tracklist aren't songs, so they're left out once the tracks have loaded.
    static func songCount(_ release: MusicRepresentativeRelease) -> String? {
        let songs = Self.songs(release)
        let count = songs.isEmpty ? release.trackCount : songs.count
        guard count > 0 else { return nil }
        return count == 1 ? "1 song" : "\(count) songs"
    }

    static func totalLength(_ release: MusicRepresentativeRelease) -> String? {
        totalMinutes(release).map { "\($0) min" }
    }

    /// The album's length, only when every song has one: a partial sum would understate it.
    static func totalMinutes(_ release: MusicRepresentativeRelease) -> Int? {
        let lengths = songs(release).map { $0.lengthMs ?? $0.recording.lengthMs }
        guard !lengths.isEmpty, !lengths.contains(nil) else { return nil }
        let minutes = Int((Double(lengths.compactMap { $0 }.reduce(0, +)) / 60_000).rounded())
        return max(minutes, 1)
    }

    private static func songs(_ release: MusicRepresentativeRelease) -> [MusicTrack] {
        release.media.flatMap(\.tracks).filter { !$0.recording.isVideo }
    }

    static func countryName(_ code: String?, locale: Locale = .current) -> String? {
        guard let code = code?.nilIfEmpty else { return nil }
        if code.caseInsensitiveCompare("XW") == .orderedSame {
            return "Worldwide"
        }
        return locale.localizedString(forRegionCode: code.uppercased()) ?? code
    }

    static func format(_ release: MusicRepresentativeRelease) -> String? {
        if let format = release.format?.nilIfEmpty {
            return format
        }
        var seen = Set<String>()
        return release.media
            .compactMap { $0.format?.nilIfEmpty }
            .filter { seen.insert($0.lowercased()).inserted }
            .joined(separator: ", ")
            .nilIfEmpty
    }

    static func differingArtistCredit(
        track: MusicTrack,
        albumCredits: [MusicArtistCredit]
    ) -> String? {
        guard let trackArtist = artistCreditText(track.artistCredit) else { return nil }
        guard let albumArtist = artistCreditText(albumCredits) else { return trackArtist }
        return trackArtist.caseInsensitiveCompare(albumArtist) == .orderedSame ? nil : trackArtist
    }

    static func trackAccessibilityLabel(track: MusicTrack, albumCredits: [MusicArtistCredit]) -> String {
        var values = ["Disc \(track.discNumber), track \(track.number)", track.title]
        if MusicContentRating.isExplicit(track.contentRating) {
            values.append("Explicit")
        }
        if let artist = artistCreditText(track.artistCredit) ?? artistCreditText(albumCredits) {
            values.append("by \(artist)")
        }
        if let duration = duration(track.lengthMs) {
            values.append(duration)
        }
        return values.joined(separator: ", ")
    }

    static func streamingDestinations(_ links: [MusicStreamingLink]) -> [MusicStreamingDestination] {
        var seen = Set<String>()
        return links.compactMap { streamingDestination($0) }.filter { seen.insert($0.id).inserted }
    }

    /// The album page's buttons: Apple Music first, then Spotify when its link opens the album itself. A Spotify
    /// search for the album isn't shown.
    ///
    /// A MusicBrainz release can link the album in several Apple Music storefronts, sorted by URL, so `/gb/` comes
    /// before `/us/`. The button opens the listener's own storefront when it's there (a link without one opens it
    /// too), then the US one, then the first.
    static func listeningDestinations(
        _ links: [MusicStreamingLink],
        region: String? = Locale.current.region?.identifier
    ) -> [MusicStreamingDestination] {
        let destinations = streamingDestinations(links)
        let region = region?.lowercased()
        func storefrontRank(_ destination: MusicStreamingDestination) -> Int {
            let storefront = appleMusicStorefront(destination.url)
            if storefront == nil || storefront == region { return 0 }
            return storefront == "us" ? 1 : 2
        }
        let apple = destinations
            .filter { $0.label == "Apple Music" }
            .min { storefrontRank($0) < storefrontRank($1) }
        let spotify = destinations.first { $0.label == "Spotify" && $0.opensAlbum }
        return [apple, spotify].compactMap { $0 }
    }

    /// `gb` for `https://music.apple.com/gb/album/…`, nil for a link without a storefront.
    private static func appleMusicStorefront(_ url: URL) -> String? {
        guard let first = url.pathComponents.first(where: { $0 != "/" }), first.count == 2 else { return nil }
        return first.lowercased()
    }

    static func providerAttribution(_ detail: MediaDetail) -> String {
        if detail.ref.source == "apple_music" {
            return "Data from Apple Music"
        }
        guard let music = detail.music, !music.coverArt.fallbackUsed else {
            return "Metadata by MusicBrainz"
        }
        return "Metadata by MusicBrainz · Cover art by Cover Art Archive"
    }

    static func musicBrainzURL(releaseGroupMbid: String) -> URL {
        URL(string: "https://musicbrainz.org")!
            .appending(path: "release-group")
            .appending(path: releaseGroupMbid)
    }

    private static func streamingDestination(_ link: MusicStreamingLink) -> MusicStreamingDestination? {
        guard
            let url = URL(string: link.url),
            ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
            let rawHost = url.host?.lowercased(),
            !rawHost.isEmpty
        else { return nil }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost

        let label: String
        if host == "music.apple.com" {
            label = "Apple Music"
        } else if host == "open.spotify.com" {
            label = "Spotify"
        } else if host == "qobuz.com" || host.hasSuffix(".qobuz.com") {
            label = "Qobuz"
        } else {
            return nil
        }
        return MusicStreamingDestination(label: label, url: url, kind: link.kind)
    }
}

private struct TopSafeAreaInsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct MediaDetailView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var posterTransitionNamespace
    @State private var selectedID: MediaRef.ID?
    @State private var presentedPoster: PosterViewerItem?
    /// The Spine chat over this page. One for the whole pager, so the pages can't move under it.
    @State private var askSpine = AskSpineModel()
    @State private var presentedLists: MediaListsPresentation?

    private let ref: MediaRef
    private let browsingContext: MediaBrowsingContext?
    private let mediaRepository: MediaRepository
    private let musicRepository: MusicRepository
    private let trackingRepository: TrackingRepository
    private let diaryRepository: DiaryRepository
    private let listRepository: ListRepository
    private let peopleRepository: PeopleRepository
    private let companyRepository: CompanyRepository
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void
    private let onReturnToOriginSeason: (() -> Void)?
    /// What Home's Trending rail left for this page to finish with its own screens, run once after the first load.
    private let railHandoff: RailHandoff?

    init(
        ref: MediaRef,
        browsingContext: MediaBrowsingContext? = nil,
        mediaRepository: MediaRepository,
        musicRepository: MusicRepository = AppRepositories.current().music,
        trackingRepository: TrackingRepository,
        diaryRepository: DiaryRepository,
        listRepository: ListRepository = AppRepositories.current().lists,
        peopleRepository: PeopleRepository = AppRepositories.current().people,
        companyRepository: CompanyRepository = AppRepositories.current().companies,
        currentUserId: Int? = nil,
        selectedTab: AppTab = .home,
        onSelectTab: @escaping (AppTab) -> Void = { _ in },
        onUnauthorized: @escaping () -> Void = {},
        onReturnToOriginSeason: (() -> Void)? = nil,
        railHandoff: RailHandoff? = nil
    ) {
        self.ref = ref
        self.railHandoff = railHandoff
        self.browsingContext = browsingContext
        self.mediaRepository = mediaRepository
        self.musicRepository = musicRepository
        self.trackingRepository = trackingRepository
        self.diaryRepository = diaryRepository
        self.listRepository = listRepository
        self.peopleRepository = peopleRepository
        self.companyRepository = companyRepository
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        self.onReturnToOriginSeason = onReturnToOriginSeason
        _selectedID = State(initialValue: browsingContext?.selectedID ?? ref.id)
    }

    var body: some View {
        ZStack {
            GeometryReader { safeAreaProxy in
                Group {
                    if let browsingContext, browsingContext.refs.count > 1 {
                        ScrollViewReader { scrollProxy in
                            ScrollView(.horizontal) {
                                LazyHStack(spacing: 0) {
                                    ForEach(Array(browsingContext.refs.enumerated()), id: \.element.id) { index, pageRef in
                                        detailPage(
                                            ref: pageRef,
                                            shouldLoad: abs(index - selectedIndex(in: browsingContext)) <= 1,
                                            topSafeAreaInset: safeAreaProxy.safeAreaInsets.top
                                        )
                                        .containerRelativeFrame(.horizontal)
                                        .accessibilityHidden(pageRef.id != selectedID)
                                        .id(pageRef.id)
                                    }
                                }
                                .scrollTargetLayout()
                            }
                            .scrollIndicators(.hidden)
                            .scrollTargetBehavior(.paging)
                            .scrollPosition(id: $selectedID, anchor: .center)
                            .task(id: browsingContext.selectedID) {
                                await Task.yield()
                                scrollProxy.scrollTo(browsingContext.selectedID, anchor: .center)
                            }
                            .ignoresSafeArea(edges: .top)
                        }
                    } else {
                        detailPage(
                            ref: ref,
                            shouldLoad: true,
                            topSafeAreaInset: safeAreaProxy.safeAreaInsets.top
                        )
                    }
                }
                .ignoresSafeArea(edges: .top)
                .scrollDisabled(isCovered)
                .accessibilityHidden(isCovered)
            }
            // The Spine chat's keyboard must not push the page up under it.
            .ignoresSafeArea(.keyboard, edges: .bottom)

            if let presentedLists {
                MediaListsPage(
                    viewModel: presentedLists.viewModel,
                    poster: presentedLists.poster,
                    flight: presentedLists.flight,
                    viewerId: currentUserId,
                    selectedTab: selectedTab,
                    onClosed: { self.presentedLists = nil },
                    listPage: presentedLists.listPage
                )
                .transition(.identity)
            }

            if let presentedPoster {
                PosterViewer(
                    item: presentedPoster,
                    namespace: posterTransitionNamespace,
                    onDismiss: dismissPoster
                )
                .zIndex(100)
            }
        }
        .modifier(AskSpineHost(model: askSpine, isCovered: isCovered))
    }

    /// A poster opened full screen or the title's lists are over the page.
    private var isCovered: Bool { presentedPoster != nil || presentedLists != nil }

    private func selectedIndex(in context: MediaBrowsingContext) -> Int {
        context.refs.firstIndex(where: { $0.id == selectedID }) ?? 0
    }

    private func detailPage(
        ref: MediaRef,
        shouldLoad: Bool,
        topSafeAreaInset: CGFloat? = nil
    ) -> some View {
        MediaDetailPageView(
            ref: ref,
            shouldLoad: shouldLoad,
            topSafeAreaInset: topSafeAreaInset,
            mediaRepository: mediaRepository,
            musicRepository: musicRepository,
            trackingRepository: trackingRepository,
            diaryRepository: diaryRepository,
            listRepository: listRepository,
            peopleRepository: peopleRepository,
            companyRepository: companyRepository,
            currentUserId: currentUserId,
            selectedTab: selectedTab,
            posterTransitionNamespace: posterTransitionNamespace,
            presentedPosterID: presentedPoster?.id,
            onOpenPoster: presentPoster,
            askSpine: askSpine,
            onOpenLists: { presentedLists = $0 },
            onSelectTab: onSelectTab,
            onUnauthorized: onUnauthorized,
            onReturnToOriginSeason: onReturnToOriginSeason,
            railHandoff: ref.id == self.ref.id ? railHandoff : nil
        )
    }

    private func presentPoster(_ poster: PosterViewerItem) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.88)) {
            presentedPoster = poster
        }
    }

    private func dismissPoster() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.9)) {
            presentedPoster = nil
        }
    }
}

/// The page's place on its stack, and the Spine chat over it. A modifier of its own, because it reads the chat's state:
/// opening the chat then runs this again and not the whole page.
private struct AskSpineHost: ViewModifier {
    let model: AskSpineModel
    let isCovered: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(model.isPresented)
            .overlay {
                if model.isPresented {
                    // It animates itself in and out.
                    AskSpineView(model: model)
                        .transition(.identity)
                }
            }
            // The page draws its own Home and Search buttons beside its rail. A poster opened full screen, the title's
            // lists or the Spine chat take the swipes until they close.
            .navigationPage(
                .exploring,
                showsExplorationButtons: false,
                allowsSwipeBack: !isCovered && !model.isPresented
            )
    }
}

/// The page's poster, for the Spine chat to take from its place and put back: it says where it is, and steps aside while
/// the chat has it. A modifier of its own for the same reason as `AskSpineHost`.
private struct AskSpinePoster: ViewModifier {
    let model: AskSpineModel
    let refID: MediaRef.ID

    func body(content: Content) -> some View {
        content
            .opacity(model.isOut(of: refID) ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.posterFrames[refID] = $0 }
    }
}

// Keep content evaluation outside the page's presentation-modifier stack.
// Calling a computed view here eagerly overflowed the 1 MB iPhone main-thread stack.
private struct MediaDetailScrollContent<Hero: View, Content: View>: View {
    let viewModel: MediaDetailViewModel
    let mediaType: String
    let topSafeAreaInset: CGFloat
    let hero: (MediaDetail) -> Hero
    let content: (MediaDetail) -> Content

    var body: some View {
        Group {
            if viewModel.isLoading, viewModel.detail == nil {
                if mediaType == "episode" {
                    EpisodeDetailLoadingView()
                } else {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity, minHeight: 520)
                }
            } else if let detail = viewModel.detail {
                VStack(spacing: 0) {
                    hero(detail)
                        .padding(.top, -topSafeAreaInset)
                    content(detail)
                }
            } else if let error = viewModel.errorMessage, viewModel.detail == nil {
                VStack(spacing: 18) {
                    ContentUnavailableView("Could not load media", systemImage: "exclamationmark.triangle", description: Text(error))
                        .foregroundStyle(.white)
                    Button("Try Again") {
                        Task { await viewModel.load() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white.opacity(0.16))
                }
                .padding()
                .frame(maxWidth: .infinity, minHeight: 520)
            }
        }
        .padding(.bottom, 116)
    }
}

private struct MediaDetailPageView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.askSpineRepository) private var askSpineRepository
    /// What you did today on each title, shared from Home: the Your Tracking bar lights today's part.
    @Environment(HomeTodayStore.self) private var todayStore: HomeTodayStore?
    @State private var viewModel: MediaDetailViewModel
    @State private var presentedSheet: MediaDetailSheet?
    @State private var presentedRef: MediaRef?
    @State private var presentedMediaSelection: MediaBrowsingSelection?
    @State private var presentedDiaryEntry: PresentedDiaryEntry?
    @State private var presentedMediaDiary: PresentedMediaDiary?
    @State private var presentedDiscover: MediaDiscoverRequest?
    @State private var presentedSeries: SeriesRef?
    @State private var presentedPerson: PersonRef?
    @State private var presentedCompany: CompanyRef?
    @State private var presentedSong: MusicSongSelection?
    @State private var presentedFriend: UserSummary?
    @State private var isPosterPickerPresented = false
    @State private var isEditionSheetPresented = false
    /// Another book a scan found, opened once the edition sheet has gone.
    @State private var scannedBook: MediaRef?
    @State private var isSharing = false
    @State private var isBackdropPickerPresented = false
    @State private var isLogoPickerPresented = false
    @State private var isReviewsPresented = false
    @State private var isFriendsListPresented = false
    @State private var isAniListReviewsPresented = false
    @State private var pendingPosterSave: PosterSaveResponse?
    @State private var pendingBackdropSave: BackdropSaveResponse?
    @State private var pendingLogoSave: LogoSaveResponse?
    @State private var logPresentation: MediaLogPresentation?
    @State private var progressUpdateDetail: MediaDetail?
    @State private var pendingProgressUpdate: MediaDetail?
    @State private var editingBookJourney: BookJourneyState?
    @State private var editingGamePlaythrough: GamePlaythroughState?
    @State private var pendingGameProgress: GamePlaythroughState?
    @State private var progressGamePlaythrough: GamePlaythroughState?
    @State private var pendingGameEdit: GamePlaythroughState?
    @State private var pendingGameCompletion: GameCompletionPresentation?
    @State private var gameCompletionPresentation: GameCompletionPresentation?
    @State private var pendingLogPresentation: MediaLogPresentation?
    /// A long anime title's whole episode list, over its page (AN-101).
    @State private var animeEpisodes: AnimeEpisodes?
    /// That list is on screen or still sliding away: it shows what a write asks next until it has gone (TV-701).
    @State private var isAnimeSheetUp = false
    /// True from a choice that closes a tracking sheet until that sheet's onDismiss, so an alert or the next
    /// screen waits for the dismissal instead of colliding with it.
    @State private var isClosingPresentation = false
    @State private var alertAfterClose = false
    @State private var likeAlertAfterClose = false
    @State private var isQuickActionAlertPresented = false
    @State private var isLikeAlertPresented = false
    @State private var showsTitleLogo = true
    @State private var titleLock = TitleLock()
    @State private var topSafeAreaInset: CGFloat = 0
    @State private var ratingPicker = MediaRatingPickerState()
    @State private var backdropTint: Color?
    @State private var viewerAvatarURL: String?
    @State private var didRunRailHandoff = false
    @State private var litPosterFlight = LitPosterFlight()

    private let mediaRepository: MediaRepository
    private let musicRepository: MusicRepository
    private let trackingRepository: TrackingRepository
    private let diaryRepository: DiaryRepository
    private let listRepository: ListRepository
    private let peopleRepository: PeopleRepository
    private let companyRepository: CompanyRepository
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let posterTransitionNamespace: Namespace.ID
    private let presentedPosterID: PosterViewerItem.ID?
    private let onOpenPoster: (PosterViewerItem) -> Void
    /// Only handed on: reading its state in this body would run the whole page again mid-animation.
    private let askSpine: AskSpineModel
    private let onOpenLists: (MediaListsPresentation) -> Void
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void
    private let onReturnToOriginSeason: (() -> Void)?
    private let ref: MediaRef
    private let shouldLoad: Bool
    private let topSafeAreaInsetOverride: CGFloat?
    private let railHandoff: RailHandoff?

    init(
        ref: MediaRef,
        shouldLoad: Bool,
        topSafeAreaInset: CGFloat? = nil,
        mediaRepository: MediaRepository,
        musicRepository: MusicRepository = AppRepositories.current().music,
        trackingRepository: TrackingRepository,
        diaryRepository: DiaryRepository,
        listRepository: ListRepository = AppRepositories.current().lists,
        peopleRepository: PeopleRepository = AppRepositories.current().people,
        companyRepository: CompanyRepository = AppRepositories.current().companies,
        currentUserId: Int? = nil,
        selectedTab: AppTab = .home,
        posterTransitionNamespace: Namespace.ID,
        presentedPosterID: PosterViewerItem.ID?,
        onOpenPoster: @escaping (PosterViewerItem) -> Void,
        askSpine: AskSpineModel,
        onOpenLists: @escaping (MediaListsPresentation) -> Void,
        onSelectTab: @escaping (AppTab) -> Void = { _ in },
        onUnauthorized: @escaping () -> Void = {},
        onReturnToOriginSeason: (() -> Void)? = nil,
        railHandoff: RailHandoff? = nil
    ) {
        self.ref = ref
        self.railHandoff = railHandoff
        self.shouldLoad = shouldLoad
        topSafeAreaInsetOverride = topSafeAreaInset
        self.mediaRepository = mediaRepository
        self.musicRepository = musicRepository
        self.trackingRepository = trackingRepository
        self.diaryRepository = diaryRepository
        self.listRepository = listRepository
        self.peopleRepository = peopleRepository
        self.companyRepository = companyRepository
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.posterTransitionNamespace = posterTransitionNamespace
        self.presentedPosterID = presentedPosterID
        self.onOpenPoster = onOpenPoster
        self.askSpine = askSpine
        self.onOpenLists = onOpenLists
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        self.onReturnToOriginSeason = onReturnToOriginSeason
        _viewModel = State(initialValue: MediaDetailViewModel(
            ref: ref,
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            diaryRepository: diaryRepository,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        ZStack(alignment: .top) {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                MediaDetailScrollContent(
                    viewModel: viewModel,
                    mediaType: ref.mediaType,
                    topSafeAreaInset: resolvedTopSafeAreaInset,
                    hero: hero,
                    content: content
                )
                    .spineContentTransition(value: contentPhase)
                    .background {
                        if let backdropTint {
                            AlbumBackdrop(tint: backdropTint)
                                .transition(.opacity)
                        }
                    }
            }
            .onScrollPhaseChange { _, phase in
                if phase != .idle {
                    dismissRatingPicker()
                }
            }
            .simultaneousGesture(
                TapGesture().onEnded { dismissRatingPicker() }
            )
            .scrollContentBackground(.hidden)
            .ignoresSafeArea(edges: .top)
            .loadsMediaLists(viewModel)

            titleLockLayer

            topButtons
                .padding(.horizontal, 16)
                .padding(.top, resolvedTopSafeAreaInset + 6)

            if progressUpdateDetail == nil, let detail = viewModel.detail {
                bottomBar(detail)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }

            // With Spine at the left, there's no Search button: Home keeps the right.
            if progressUpdateDetail == nil, selectedTab == .search, askSpineRepository == nil {
                ExplorationSearchButton(glass: .clear.interactive())
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }

            if progressUpdateDetail == nil {
                ExplorationHomeButton(glass: .clear.interactive())
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .coordinateSpace(.named(TitleLock.space))
        .navigationBarBackButtonHidden()
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: TopSafeAreaInsetKey.self, value: proxy.safeAreaInsets.top)
            }
        }
        .onPreferenceChange(TopSafeAreaInsetKey.self) { topSafeAreaInset = $0 }
        .sheet(item: $presentedSheet, onDismiss: presentPendingSheet) { sheet in
            switch sheet {
            case .bookGameActions:
                if let detail = viewModel.detail {
                    if detail.ref.mediaType == "game" {
                        GameActionSheet(status: currentStatus(detail), game: gameState(detail),
                            onAction: { closeSheetForChoice(); viewModel.performQuickAction($0, for: detail) },
                            onLog: { openBookCompletion(for: detail) },
                            onProgress: { openProgressUpdate(for: detail) },
                            onRemove: { closeSheetForChoice(); viewModel.removeTracking(for: detail) })
                    } else {
                    BookGameActionSheet(
                        mediaType: detail.ref.mediaType,
                        status: currentStatus(detail),
                        bookState: bookState(detail),
                        onAction: { action in
                            closeSheetForChoice()
                            viewModel.performQuickAction(action, for: detail)
                        },
                        onRemove: {
                            closeSheetForChoice()
                            viewModel.removeTracking(for: detail)
                        },
                        onUpdateProgress: {
                            openProgressUpdate(for: detail)
                        },
                        onReadingAction: { action in
                            closeSheetForChoice()
                            viewModel.performBookAction(action, for: detail)
                        },
                        onLog: {
                            if detail.ref.readsLikeBook {
                                openBookCompletion(for: detail)
                            } else {
                                presentedSheet = nil
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                    logPresentation = MediaLogPresentation()
                                }
                            }
                        }
                    )
                    }
                }
            case .tvActions:
                if let detail = viewModel.detail {
                    tvActionSheet(detail)
                }
            case .addToList:
                if let detail = viewModel.detail {
                    AddToListSheet(
                        target: .media(detail.ref),
                        initialMedia: detail.listSummary,
                        listRepository: listRepository,
                        mediaRepository: mediaRepository,
                        peopleRepository: peopleRepository,
                        onUnauthorized: onUnauthorized
                    )
                }
            }
        }
        .sheet(item: $animeEpisodes, onDismiss: animeSheetClosed) { episodes in
            AnimeEpisodesSheet(
                episodes: episodes,
                trackingRepository: trackingRepository,
                diaryRepository: diaryRepository,
                onUnauthorized: onUnauthorized
            )
        }
        .sheet(item: $progressUpdateDetail, onDismiss: presentPendingSheet) { detail in
            ProgressUpdateSheet(
                title: ProgressSheetTitle(detail: detail),
                progress: currentProgress(detail),
                isSaving: viewModel.isSavingProgress,
                errorMessage: viewModel.progressErrorMessage,
                journeyStatus: viewModel.viewer?.book?.currentJourney?.status ?? viewModel.viewer?.status,
                dateFloor: viewModel.viewer?.book?.currentJourney?.progressDateFloor,
                onSave: { await viewModel.saveProgress($0, for: detail).value },
                onFinish: { openBookCompletion(for: detail) },
                opensLogAfterSave: { viewModel.viewer?.book?.opensLog == true },
                onReachedTotal: { openBookCompletion(for: detail, openedByTotal: true) },
                onAction: { isClosingPresentation = true; viewModel.performBookAction($0, for: detail) },
                onDelete: {
                    isClosingPresentation = true
                    guard let journey = viewModel.viewer?.book?.currentJourney else { return }
                    viewModel.deleteBookJourney(journey, for: detail)
                }
            )
        }
        .sheet(item: $progressGamePlaythrough, onDismiss: presentPendingSheet) { playthrough in
            if let detail = viewModel.detail {
                GameProgressSheet(title: detail.displayTitle, ref: detail.ref,
                    poster: ProgressSheetPoster(detail: detail), playthrough: playthrough,
                    onSave: { await viewModel.updateGamePlaythrough(playthrough, request: $0, for: detail).value },
                    onAction: { isClosingPresentation = true; viewModel.performGameAction($0, for: detail) },
                    onDelete: { isClosingPresentation = true; viewModel.deleteGamePlaythrough(playthrough, for: detail) },
                    onFinish: { openBookCompletion(for: detail) },
                    onEditDates: {
                        pendingGameEdit = playthrough
                        progressGamePlaythrough = nil
                    },
                    errorMessage: { viewModel.formErrorMessage })
            }
        }
        .sheet(item: $editingGamePlaythrough, onDismiss: presentPendingSheet) { playthrough in
            if let detail = viewModel.detail {
                GamePlaythroughEditor(playthrough: playthrough,
                    onSave: { await viewModel.updateGamePlaythrough(playthrough, request: $0, for: detail).value },
                    onAction: { isClosingPresentation = true; viewModel.performGameAction($0, for: detail) },
                    onDelete: { isClosingPresentation = true; viewModel.deleteGamePlaythrough(playthrough, for: detail) },
                    onFinish: { openBookCompletion(for: detail) },
                    errorMessage: { viewModel.formErrorMessage })
            }
        }
        .sheet(item: $editingBookJourney, onDismiss: presentPendingSheet) { journey in
            if let detail = viewModel.detail {
                BookJourneyDateEditor(
                    journey: journey,
                    isSaving: viewModel.hasPendingWrites,
                    errorMessage: viewModel.formErrorMessage,
                    onSave: { startDate, endDate in
                        if await viewModel.updateBookJourney(
                            journey,
                            startDate: startDate,
                            endDate: endDate,
                            for: detail
                        ).value {
                            editingBookJourney = nil
                            return true
                        }
                        return false
                    }
                )
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
            }
        }
        .alert("Tracking Update Failed", isPresented: $isQuickActionAlertPresented) {
            Button("OK") {
                viewModel.quickActionErrorMessage = nil
            }
        } message: {
            Text(viewModel.quickActionErrorMessage ?? "")
        }
        .alert("Like Update Failed", isPresented: $isLikeAlertPresented) {
            Button("OK") {
                viewModel.likeErrorMessage = nil
            }
        } message: {
            Text(viewModel.likeErrorMessage ?? "")
        }
        .alert(
            viewModel.tvNotice ?? "",
            isPresented: Binding(
                get: { viewModel.tvNotice != nil && !defersAlerts },
                set: { if !$0 { viewModel.tvNotice = nil } }
            )
        ) {
            Button("OK", role: .cancel) { viewModel.tvNotice = nil }
        }
        .confirmationDialog(
            viewModel.tvConfirmation?.prompt ?? "",
            isPresented: Binding(
                get: { viewModel.tvConfirmation != nil && !defersAlerts },
                set: { if !$0 { viewModel.tvConfirmation = nil } }
            ),
            titleVisibility: .visible,
            presenting: viewModel.tvConfirmation
        ) { confirmation in
            Button(confirmation.confirmTitle, role: confirmation.isDestructive ? .destructive : nil) {
                viewModel.confirmTV(confirmation)
            }
            Button("Cancel", role: .cancel) { viewModel.tvConfirmation = nil }
        }
        .tvWriteFollowUp(viewModel.tvFollowUp, presents: !isAnimeSheetUp) { item in
            MediaLogView(
                detail: item.detail,
                trackingRepository: trackingRepository,
                diaryRepository: diaryRepository,
                mediaRepository: mediaRepository,
                stateChangeOrigin: viewModel.changeOrigin,
                onResult: { viewModel.applyLogSave($0, followsUp: false) },
                onUnauthorized: onUnauthorized,
                onSaved: {},
                tvComposer: item.finished.composer,
                tvPage: ref,
                // The log screen a last tick opens on an anime title says what closing it means (AN-203).
                closeTitle: ref.isAnime ? "Not now" : nil
            )
        }
        .fullScreenCover(isPresented: $isBackdropPickerPresented, onDismiss: applyPendingBackdropSave) {
            if let detail = viewModel.detail {
                BackdropPickerView(
                    ref: detail.ref,
                    mediaRepository: mediaRepository,
                    initialBackdropURL: detail.ref.mediaType == "manga"
                        ? detail.displayBackdropURL
                        : nil,
                    onUnauthorized: onUnauthorized
                ) { response in
                    pendingBackdropSave = response
                    presentedSheet = nil
                }
            }
        }
        .fullScreenCover(isPresented: $isLogoPickerPresented, onDismiss: applyPendingLogoSave) {
            if let detail = viewModel.detail {
                LogoPickerView(
                    ref: detail.ref,
                    mediaRepository: mediaRepository,
                    onUnauthorized: onUnauthorized
                ) { response in
                    pendingLogoSave = response
                    presentedSheet = nil
                }
            }
        }
        .fullScreenCover(item: $gameCompletionPresentation, onDismiss: restoreCanonicalGameRating) { presentation in
            if let detail = viewModel.detail {
                MediaLogView(detail: detail, trackingRepository: trackingRepository,
                    diaryRepository: diaryRepository,
                    completionJourneyId: presentation.playthroughId,
                    preselectedLiked: presentation.liked,
                    preselectedRatingSteps: presentation.ratingSteps,
                    stateChangeOrigin: viewModel.changeOrigin,
                    onResult: { viewModel.applyLogSave($0) },
                    onUnauthorized: onUnauthorized) {}
            }
        }
        .fullScreenCover(item: $logPresentation, onDismiss: logComposerDismissed) { presentation in
            if let detail = viewModel.detail {
                MediaLogView(
                    detail: detail,
                    trackingRepository: trackingRepository,
                    diaryRepository: diaryRepository,
                    mediaRepository: mediaRepository,
                    completionJourneyId: presentation.journeyId,
                    preselectedLiked: presentation.liked,
                    preselectedRatingSteps: presentation.ratingSteps,
                    stateChangeOrigin: viewModel.changeOrigin,
                    onResult: { viewModel.applyLogSave($0) },
                    onUnauthorized: onUnauthorized,
                    onSaved: {},
                    tvPage: ref,
                    closeTitle: presentation.openedByTotal ? "Not now" : nil
                )
            }
        }
        .sheet(isPresented: $isSharing) {
            shareSheet
        }
        .sheet(isPresented: $isEditionSheetPresented, onDismiss: openScannedBook) {
            if let detail = viewModel.detail, let edition = detail.bookEdition {
                BookEditionSheet(
                    ref: detail.ref,
                    title: detail.displayTitle,
                    current: edition,
                    mediaRepository: mediaRepository,
                    onUnauthorized: onUnauthorized,
                    onSaved: viewModel.applyEditionSave,
                    onOpenBook: { scannedBook = $0 }
                )
            }
        }
        .fullScreenCover(isPresented: $isPosterPickerPresented, onDismiss: applyPendingPosterSave) {
            if let detail = viewModel.detail {
                PosterPickerView(
                    ref: detail.ref,
                    mediaRepository: mediaRepository,
                    title: "Customize Poster",
                    showsLanguageFilter: !["book", "game", "music"].contains(detail.ref.mediaType),
                    contentMode: isBook(detail) ? .fit : .fill,
                    onUnauthorized: onUnauthorized
                ) { response in
                    pendingPosterSave = response
                    presentedSheet = nil
                }
            }
        }
        .pushDestination(isPresented: $isReviewsPresented) {
            if let detail = viewModel.detail {
                MediaReviewsView(
                    detail: detail,
                    mediaRepository: mediaRepository,
                    currentUserId: currentUserId,
                    onUnauthorized: onUnauthorized
                )
            }
        }
        .pushDestination(isPresented: $isAniListReviewsPresented) {
            if let detail = viewModel.detail {
                AniListReviewsView(
                    detail: detail,
                    mediaRepository: mediaRepository
                )
            }
        }
        .pushDestination(item: $presentedRef) { ref in
            MediaDetailView(
                ref: ref,
                mediaRepository: mediaRepository,
                musicRepository: musicRepository,
                trackingRepository: trackingRepository,
                diaryRepository: diaryRepository,
                listRepository: listRepository,
                peopleRepository: peopleRepository,
                companyRepository: companyRepository,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: onSelectTab,
                onUnauthorized: onUnauthorized
            )
        }
        .pushDestination(item: $presentedMediaSelection) { selection in
            MediaDetailView(
                ref: selection.ref,
                browsingContext: selection.context,
                mediaRepository: mediaRepository,
                musicRepository: musicRepository,
                trackingRepository: trackingRepository,
                diaryRepository: diaryRepository,
                listRepository: listRepository,
                peopleRepository: peopleRepository,
                companyRepository: companyRepository,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: onSelectTab,
                onUnauthorized: onUnauthorized,
                onReturnToOriginSeason: {
                    presentedMediaSelection = nil
                }
            )
        }
        .pushDestination(item: $presentedPerson) { person in
            PersonDetailView(
                ref: person,
                peopleRepository: peopleRepository,
                mediaRepository: mediaRepository,
                trackingRepository: trackingRepository,
                diaryRepository: diaryRepository,
                listRepository: listRepository,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: onSelectTab,
                onUnauthorized: onUnauthorized
            )
        }
        .pushDestination(item: $presentedCompany) { company in
            CompanyDetailView(
                ref: company,
                companyRepository: companyRepository,
                mediaRepository: mediaRepository,
                trackingRepository: trackingRepository,
                diaryRepository: diaryRepository,
                listRepository: listRepository,
                peopleRepository: peopleRepository,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: onSelectTab,
                onUnauthorized: onUnauthorized
            )
        }
        .pushDestination(item: $presentedDiaryEntry) { entry in
            DiaryLogDetailView(
                entryId: entry.id,
                diaryRepository: diaryRepository,
                mediaRepository: mediaRepository,
                trackingRepository: trackingRepository,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: onSelectTab,
                onUnauthorized: onUnauthorized
            )
        }
        // A profile can unfollow or block, which takes them off this page.
        .pushDestination(item: $presentedFriend, onDismiss: reloadFriends) { friend in
            UserProfileDestination(username: friend.username)
        }
        .pushDestination(isPresented: $isFriendsListPresented) {
            if let detail = viewModel.detail {
                MediaFriendsListView(
                    detail: detail,
                    friends: viewModel.friends,
                    diaryRepository: diaryRepository,
                    mediaRepository: mediaRepository,
                    trackingRepository: trackingRepository,
                    currentUserId: currentUserId,
                    selectedTab: selectedTab,
                    onSelectTab: onSelectTab,
                    onUnauthorized: onUnauthorized,
                    onProfileClosed: reloadFriends
                )
            }
        }
        .pushDestination(item: $presentedMediaDiary) { diary in
            if let itemId = diary.detail.ref.itemId {
                MediaDiaryView(
                    title: diary.title,
                    itemId: itemId,
                    posterURL: diary.detail.displayPosterURL,
                    posterOrientation: diary.detail.posterOrientation,
                    diaryRepository: diaryRepository,
                    mediaRepository: mediaRepository,
                    trackingRepository: trackingRepository,
                    currentUserId: currentUserId,
                    selectedTab: selectedTab,
                    onSelectTab: onSelectTab,
                    onUnauthorized: onUnauthorized
                )
            }
        }
        .pushDestination(item: $presentedDiscover) { request in
            MediaDiscoverView(
                request: request,
                mediaRepository: mediaRepository,
                trackingRepository: trackingRepository,
                diaryRepository: diaryRepository,
                listRepository: listRepository,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: onSelectTab,
                onUnauthorized: onUnauthorized
            )
        }
        .pushDestination(item: $presentedSeries) { series in
            SeriesDetailView(
                ref: series,
                mediaRepository: mediaRepository,
                trackingRepository: trackingRepository,
                diaryRepository: diaryRepository,
                listRepository: listRepository,
                peopleRepository: peopleRepository,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: onSelectTab,
                onUnauthorized: onUnauthorized
            )
        }
        .pushDestination(item: $presentedSong) { selection in
            SongDetailView(
                selection: selection,
                musicRepository: musicRepository,
                mediaRepository: mediaRepository,
                trackingRepository: trackingRepository,
                diaryRepository: diaryRepository,
                listRepository: listRepository,
                peopleRepository: peopleRepository,
                companyRepository: companyRepository,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: onSelectTab,
                onUnauthorized: onUnauthorized
            )
        }
        .task(id: shouldLoad) {
            if viewerAvatarURL == nil { viewerAvatarURL = SignedInUserCache().load()?.avatarUrl }
            if shouldLoad, viewModel.detail == nil {
                await viewModel.load()
                await runRailHandoff()
            }
        }
        .task(id: viewModel.externalRatingsPollingID) {
            await viewModel.pollExternalRatingsIfNeeded()
        }
        .task(id: viewModel.goodreadsPage) {
            await viewModel.loadGoodreadsRating()
        }
        .task(id: backdropColorSource) {
            var tint: Color?
            if let backdropColorSource {
                tint = await AlbumBackdropColor.load(backdropColorSource)
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: reduceMotion ? SpineMotion.reducedDuration : 0.45)) {
                backdropTint = tint
            }
        }
        .onChange(of: viewModel.detail?.id) {
            showsTitleLogo = true
        }
        .onChange(of: viewModel.viewer?.rating) { _, rating in
            ratingPicker.syncConfirmed(ratingHalfSteps(rating))
        }
        .onChange(of: viewModel.quickActionErrorMessage) { _, message in
            guard message != nil else { return }
            if defersAlerts { alertAfterClose = true } else { isQuickActionAlertPresented = true }
        }
        .onChange(of: viewModel.likeErrorMessage) { _, message in
            guard message != nil else { return }
            if defersAlerts { likeAlertAfterClose = true } else { isLikeAlertPresented = true }
        }
        .onChange(of: viewModel.detail.map { isEyeCompleted($0) } ?? false) { _, isCompleted in
            ratingPicker.syncCompleted(isCompleted)
        }
        .onReceive(NotificationCenter.default.publisher(for: .diaryEntriesDidChange)) { _ in
            viewModel.scheduleRefresh(.full, after: viewModel.externalRefreshDelay)
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaStateDidChange)) { notification in
            viewModel.handleMediaStateChange(notification.userInfo)
        }
        .onReceive(NotificationCenter.default.publisher(for: .streamingPreferencesDidChange)) { _ in
            // A new country or new services change Where to Watch.
            guard let detail = viewModel.detail, WhereToWatch.isAvailable(for: detail.ref) else { return }
            Swift.Task<Void, Never> { await viewModel.load() }
        }
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoading,
            hasContent: viewModel.detail != nil,
            hasError: viewModel.errorMessage != nil
        )
    }

    /// The picture at the top of the page, whose color the page carries on in: an album's cover, an episode's still, a
    /// title's backdrop, or its blurred poster without one. The shapes are about what each is cropped to.
    private var backdropColorSource: AlbumBackdropColor.Source? {
        guard let detail = viewModel.detail else { return nil }
        func source(_ picture: String?, footAspect: CGFloat? = nil, usesStrips: Bool = false) -> AlbumBackdropColor.Source? {
            picture.flatMap(URL.init(string:)).map {
                AlbumBackdropColor.Source(url: $0, footAspect: footAspect, usesStrips: usesStrips)
            }
        }
        if detail.ref.mediaType == "music" { return source(detail.displayBackdropURL ?? detail.displayPosterURL) }
        return source(detail.episodeStillURL, footAspect: 0.84, usesStrips: true)
            ?? source(detail.displayBackdropURL, footAspect: 1.94, usesStrips: true)
            ?? source(detail.displayPosterURL, footAspect: 0.66)
    }

    private func applyPendingPosterSave() {
        guard let response = pendingPosterSave else { return }
        pendingPosterSave = nil
        viewModel.applyPosterSave(response)
    }

    private func applyPendingBackdropSave() {
        guard let response = pendingBackdropSave else { return }
        pendingBackdropSave = nil
        viewModel.applyBackdropSave(response)
    }

    private func applyPendingLogoSave() {
        guard let response = pendingLogoSave else { return }
        pendingLogoSave = nil
        viewModel.applyLogoSave(response)
        showsTitleLogo = true
    }

    /// The share sheet over the page's own picture: the title's Hero + Ratings link card and Story.
    @ViewBuilder
    private var shareSheet: some View {
        if let detail = viewModel.detail {
            let content = TitleShareContent(detail: detail)
            ShareSheet(
                subject: content.title,
                imageTitle: "\(content.title) on Spine",
                backdropURL: (detail.displayBackdropURL ?? detail.displayPosterURL).flatMap(URL.init(string:)),
                accentHex: detail.posterAccentColor,
                draw: { await TitleSharePicture.pictures(for: content) },
                makeLinkRequest: { card in
                    try await mediaRepository.share(ref: detail.ref, card: card)
                }
            )
        }
    }

    /// The logo once it's locked between the top buttons. An episode's page shows its title in words.
    @ViewBuilder
    private var titleLockLayer: some View {
        if let detail = viewModel.detail {
            let isEpisode = detail.ref.mediaType == "episode"
            TitleLockLayer(
                lock: titleLock,
                title: isEpisode ? detail.title : detail.displayTitle,
                logoURL: !isEpisode && showsTitleLogo ? detail.displayLogoURL.flatMap(URL.init(string:)) : nil,
                topInset: resolvedTopSafeAreaInset
            )
        }
    }

    private var topButtons: some View {
        GlassEffectContainer {
            HStack {
                CircleIconButton(systemName: "chevron.left", label: "Back") {
                    dismissRatingPicker()
                    dismiss()
                }
                Spacer()
                if let detail = viewModel.detail {
                    CircleIconButton(systemName: "square.and.arrow.up", label: "Share") {
                        dismissRatingPicker()
                        isSharing = true
                    }
                    moreMenu(detail)
                }
            }
        }
    }

    private func dismissRatingPicker() {
        guard ratingPicker.isPresented else { return }
        withAnimation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.84)) {
            ratingPicker.dismiss()
        }
    }

    private var resolvedTopSafeAreaInset: CGFloat {
        topSafeAreaInsetOverride ?? topSafeAreaInset
    }

    /// The page's ⋯: Apple's own menu, as on profiles and lists. Going to the show or season, Add to List, then the
    /// artwork this title's source has choices for.
    private func moreMenu(_ detail: MediaDetail) -> some View {
        Menu {
            let bookmark = PlanningBookmark.state(for: detail.ref, viewer: viewModel.viewer)
            if bookmark != .hidden {
                Section {
                    Button(
                        bookmark == .remove ? "Remove from Planning" : "Add to Planning",
                        systemImage: bookmark == .remove ? "bookmark.fill" : "bookmark"
                    ) {
                        choose { planningAction(for: detail) }
                    }
                }
            }
            let season = parentSeasonRef(detail)
            let show = parentTVRef(detail)
            if season != nil || show != nil {
                Section {
                    if let season {
                        Button("Open Season", systemImage: "rectangle.stack") { choose { navigateToParent(season) } }
                    }
                    if let show {
                        Button("Open Show", systemImage: "tv") { choose { presentedRef = show } }
                    }
                }
            }
            Button("Add to List", systemImage: "list.bullet.rectangle") { choose { presentedSheet = .addToList } }
            Section {
                if canCustomizePoster(detail) {
                    Button("Customize Poster", systemImage: "photo.on.rectangle.angled") {
                        choose { isPosterPickerPresented = true }
                    }
                }
                if canCustomizeBackdrop(detail) {
                    Button("Customize Backdrop", systemImage: "photo.on.rectangle") {
                        choose { isBackdropPickerPresented = true }
                    }
                }
                if canCustomizeLogo(detail) {
                    Button("Customize Logo", systemImage: "textformat") { choose { isLogoPickerPresented = true } }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .bold))
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .contentShape(.circle)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("More")
    }

    /// A choice from ⋯ first folds the rail's stars away.
    private func choose(_ action: () -> Void) {
        dismissRatingPicker()
        action()
    }

    private func canCustomizePoster(_ detail: MediaDetail?) -> Bool {
        guard let detail else { return false }
        return MediaArtworkCustomization.supportsPoster(
            source: detail.ref.source,
            mediaType: detail.ref.mediaType
        )
    }

    private func canCustomizeBackdrop(_ detail: MediaDetail?) -> Bool {
        guard let detail else { return false }
        return MediaArtworkCustomization.supportsBackdrop(
            source: detail.ref.source,
            mediaType: detail.ref.mediaType
        )
    }

    private func canCustomizeLogo(_ detail: MediaDetail?) -> Bool {
        guard let detail else { return false }
        return MediaArtworkCustomization.supportsLogo(
            source: detail.ref.source,
            mediaType: detail.ref.mediaType
        )
    }

    private func isBook(_ detail: MediaDetail) -> Bool {
        detail.ref.mediaType == "book"
    }

    private func parentTVRef(_ detail: MediaDetail?) -> MediaRef? {
        guard let detail, ["season", "episode"].contains(detail.ref.mediaType) else { return nil }
        return MediaRef(
            itemId: nil,
            source: detail.ref.source,
            mediaType: "tv",
            mediaId: detail.ref.mediaId,
            seasonNumber: nil,
            episodeNumber: nil
        )
    }

    private func parentSeasonRef(_ detail: MediaDetail?) -> MediaRef? {
        guard
            let detail,
            detail.ref.mediaType == "episode",
            let seasonNumber = detail.ref.seasonNumber
        else { return nil }
        return MediaRef(
            itemId: nil,
            source: detail.ref.source,
            mediaType: "season",
            mediaId: detail.ref.mediaId,
            seasonNumber: seasonNumber,
            episodeNumber: nil
        )
    }

    private func navigateToParent(_ ref: MediaRef) {
        if ref.mediaType == "season", let onReturnToOriginSeason {
            onReturnToOriginSeason()
        } else {
            presentedRef = ref
        }
    }

    private func usesBookGameActions(_ detail: MediaDetail) -> Bool {
        detail.ref.readsLikeBook || detail.ref.mediaType == "game"
    }

    // MARK: TV (TV-005, TV-100, TV-300, TV-302, TV-502)

    /// The show's or the season's + menu. The episode page's + opens Log Episode directly, its one action.
    @ViewBuilder
    private func tvActionSheet(_ detail: MediaDetail) -> some View {
        if detail.ref.isAnime, let anime = viewModel.viewer?.anime {
            TVActionSheet(
                title: "Track this anime",
                subtitle: TVTrackingPresentation.shelfLine(
                    inLibrary: anime.inLibrary, status: anime.status, rewatching: anime.rewatch != nil
                ),
                menu: TVTrackingPresentation.animeMenu(for: anime),
                removePrompt: AnimeTrackingPresentation.removePrompt(for: anime),
                dropPrompt: AnimeTrackingPresentation.dropPrompt,
                onCommand: { command in performTVCommand(command, version: anime.version) }
            )
        } else if let tv = viewModel.viewer?.tv {
            if detail.ref.mediaType == "season", let season = tv.season {
                TVActionSheet(
                    title: TVTrackingPresentation.seasonTitle(season.seasonNumber),
                    subtitle: TVTrackingPresentation.seasonLabel(for: season),
                    menu: TVTrackingPresentation.seasonMenu(for: season),
                    removePrompt: TVTrackingPresentation.removePrompt(count: tv.removeCount),
                    onCommand: { command in performTVCommand(command, version: tv.version) }
                )
            } else {
                TVActionSheet(
                    title: "Track this show",
                    subtitle: TVTrackingPresentation.shelfLine(
                        inLibrary: tv.inLibrary, status: tv.status, rewatching: tv.rewatch != nil
                    ),
                    menu: TVTrackingPresentation.showMenu(for: tv),
                    removePrompt: TVTrackingPresentation.removePrompt(count: tv.removeCount),
                    onCommand: { command in performTVCommand(command, version: tv.version) }
                )
            }
        }
    }

    /// The + menu this TV or anime page would open, to decide whether + opens it, opens Log, or says why it can't.
    private func tvMenu(_ detail: MediaDetail) -> TVMenu? {
        if detail.ref.isAnime, let anime = viewModel.viewer?.anime {
            return TVTrackingPresentation.animeMenu(for: anime)
        }
        guard let tv = viewModel.viewer?.tv else { return nil }
        if detail.ref.mediaType == "season" {
            return tv.season.map { TVTrackingPresentation.seasonMenu(for: $0) }
        }
        return TVTrackingPresentation.showMenu(for: tv)
    }

    /// + on a show, a season or an anime title: a notice when there's nothing to do, Log when that's all, else the menu.
    private func openTVMenu(for detail: MediaDetail) {
        guard let menu = tvMenu(detail) else {
            presentedSheet = .tvActions
            return
        }
        switch menu.opening {
        case let .notice(notice): viewModel.tvNotice = notice
        case .log: openTVComposer()
        case .menu: presentedSheet = .tvActions
        }
    }

    private func performTVCommand(_ command: TVMenuItem.Command, version: Int) {
        switch command {
        case .log:
            openTVComposer()
        case let .action(action):
            closeSheetForChoice()
            viewModel.performTVAction(action)
        case let .rewatchSeason(seasonNumber):
            closeSheetForChoice()
            viewModel.performTVAction(.rewatch, seasonNumber: seasonNumber)
        case .confirmRemove:
            closeSheetForChoice()
            viewModel.removeTVShow(expectedVersion: version)
        case .confirmDrop:
            // The sheet asks first and sends `.action(.drop)`.
            break
        }
    }

    /// Opens Log Show, Log Season or Log Episode with the server's defaults (TV-404), once the write queue has
    /// settled so the defaults are current. `ratingSteps` are an episode's stars (TV-502), or the stars given on a
    /// partway show or season, and `liked` its heart (TV-304). Nothing changes until the log saves.
    private func openTVComposer(ratingSteps: Int? = nil, liked: Bool? = nil) {
        if presentedSheet != nil { closeSheetForChoice() }
        presentAfterSettling {
            present(MediaLogPresentation(liked: liked, ratingSteps: ratingSteps))
        }
    }

    private var opinionRouter: MediaOpinionRouter {
        MediaOpinionRouter(page: viewModel, picker: $ratingPicker) { ratingSteps, liked in
            openTVComposer(ratingSteps: ratingSteps, liked: liked)
        }
    }

    /// The log composer closed: a TV log's question or season composer can follow now (TV-107, TV-403).
    private func logComposerDismissed() {
        presentDeferredAlerts()
        viewModel.releaseDeferredTVFollowUp()
    }

    /// Home's Trending rail or a poster's hold menu left a tap for this page (a log composer, a sheet): run it once,
    /// after the page has loaded and its writes have settled, with the page's own routing.
    private func runRailHandoff() async {
        guard let handoff = railHandoff, !didRunRailHandoff, viewModel.detail != nil else { return }
        didRunRailHandoff = true
        _ = await viewModel.settled()
        guard let detail = viewModel.detail else { return }
        handoff.run(
            track: { trackAction(for: detail) },
            eye: { eyeAction(for: detail) },
            like: { likeAction(for: detail) },
            rate: { ratingAction(for: detail, halfSteps: $0) }
        )
    }

    private func tvTrackAction(for detail: MediaDetail) {
        guard let tv = viewModel.viewer?.tv else {
            presentAfterSettling { logPresentation = MediaLogPresentation() }
            return
        }
        if detail.ref.mediaType == "episode" {
            let episode = tv.episode
            if let episode, !episode.availableActions.contains("log_episode"),
               let reason = episode.actionReasons["log_episode"] {
                viewModel.tvNotice = reason
                return
            }
            openTVComposer()
            return
        }
        openTVMenu(for: detail)
    }

    /// The episode page's stars show the newest rated log's stars and open Log Episode with them (TV-502).
    private func tvEpisodeRatingSteps() -> Int? {
        guard let rating = viewModel.viewer?.tv?.episode?.userRating, Double(rating) != nil else { return nil }
        return rating.ratingHalfSteps
    }

    /// Show, season and anime stars can't be set before anything has aired (TV-303, AN-301).
    private func tvRatingUnavailableReason() -> String? {
        if let anime = viewModel.viewer?.anime {
            guard !anime.availableActions.contains("rate"), let reason = anime.actionReasons["rate"],
                  viewModel.viewer?.rating == nil else { return nil }
            return reason
        }
        guard let tv = viewModel.viewer?.tv else { return nil }
        let actions = tv.season?.availableActions ?? tv.availableActions
        let reasons = tv.season?.actionReasons ?? tv.actionReasons
        guard !actions.contains("rate"), let reason = reasons["rate"], viewModel.viewer?.rating == nil else { return nil }
        return reason
    }

    private func isTVEyeFilled(_ detail: MediaDetail) -> Bool {
        guard let viewer = viewModel.viewer else { return false }
        switch detail.ref.mediaType {
        case "anime":
            return viewer.tvPending.markedShow || viewer.anime?.eye?.filled == true
        case "episode":
            guard let episode = viewer.tv?.episode else { return viewer.isTracked }
            return viewer.tvIsWatched(episode)
        case "season":
            guard let season = viewer.tv?.season else { return false }
            return viewer.tvIsMarked(season)
        default:
            guard let tv = viewer.tv else { return false }
            return viewer.tvPending.markedShow || tv.eye?.filled == true
        }
    }

    private func tvEyeLabel(_ detail: MediaDetail) -> String {
        let filled = isTVEyeFilled(detail)
        switch detail.ref.mediaType {
        case "anime": return filled ? "Anime watched" : "Mark anime watched"
        case "episode": return filled ? "Episode watched" : "Mark episode watched"
        case "season": return filled ? "Season watched" : "Mark season watched"
        default: return filled ? "Show watched" : "Mark show watched"
        }
    }

    private func tvEyeHint(_ detail: MediaDetail) -> String {
        let filled = isTVEyeFilled(detail)
        if detail.ref.mediaType == "episode" {
            return filled ? "Unticks this episode" : "Ticks this episode watched today"
        }
        return filled ? "Undoes marking these episodes watched" : "Marks every aired episode watched, without a date"
    }

    private func trackAction(for detail: MediaDetail) {
        if detail.ref.isTVFamily {
            tvTrackAction(for: detail)
        } else if viewModel.tracksAnime {
            openTVMenu(for: detail)
        } else if usesBookGameActions(detail) {
            presentedSheet = .bookGameActions
        } else {
            // The composer prefills the heart, rating and rewatch from confirmed state, so a heart or rating
            // still being sent must land first.
            presentAfterSettling { logPresentation = MediaLogPresentation() }
        }
    }

    private func eyeAction(for detail: MediaDetail) {
        if detail.ref.isTVFamily || viewModel.tracksAnime {
            viewModel.tapTVEye()
            return
        }
        if detail.ref.isAnime {
            // With no anime state the log screen is the one way to say it's watched.
            trackAction(for: detail)
            return
        }
        if detail.ref.isSingleWeight {
            if isEyeCompleted(detail) {
                let removal = viewModel.removeTracking(for: detail)
                Task {
                    if await removal.value { ratingPicker.resetAfterUnwatch() } else { ratingPicker.rollbackWatch() }
                }
            } else {
                rollBackWatchIfFails(viewModel.markConsumed(for: detail))
            }
            return
        }
        if detail.ref.mediaType == "game" {
            if gameState(detail)?.hasLivePlaythrough == true {
                openBookCompletion(for: detail)
            } else if isEyeCompleted(detail) {
                resetAfterUnwatchIfSucceeds(viewModel.performGameAction("undo_completed", for: detail))
            } else {
                rollBackWatchIfFails(viewModel.performGameAction("mark_completed", for: detail))
            }
            return
        }
        if detail.ref.readsLikeBook {
            switch ReadingRouting.eyeTap(book: bookState(detail), isRead: isEyeCompleted(detail), noun: detail.ref.mediaType) {
            case .openLog:
                openBookCompletion(for: detail)
            case .undoRead:
                resetAfterUnwatchIfSucceeds(viewModel.performBookAction("undo_read", for: detail))
            case .explain(let reason):
                viewModel.quickActionErrorMessage = reason
            case .markRead:
                rollBackWatchIfFails(viewModel.performBookAction("mark_read", for: detail))
            }
            return
        }
        guard !isEyeCompleted(detail) else { return }
        guard usesBookGameActions(detail) else { return }
        viewModel.performQuickAction(.finished, for: detail)
    }

    /// The write shows its result at once; the picker's local watch only needs undoing if it fails.
    private func rollBackWatchIfFails(_ write: Task<Bool, Never>) {
        Task {
            if !(await write.value) { ratingPicker.rollbackWatch() }
        }
    }

    private func resetAfterUnwatchIfSucceeds(_ write: Task<Bool, Never>) {
        Task {
            if await write.value { ratingPicker.resetAfterUnwatch() }
        }
    }

    private func isEyeCompleted(_ detail: MediaDetail) -> Bool {
        if detail.ref.isTVFamily || viewModel.tracksAnime {
            return isTVEyeFilled(detail)
        }
        return currentStatus(detail)?.caseInsensitiveCompare("Completed") == .orderedSame
    }

    private func likeAction(for detail: MediaDetail) {
        let isGiving = viewModel.viewer?.hasLiked != true
        if usesBookGameActions(detail),
           ReadingRouting.opinionOpensLog(book: bookState(detail), isGiving: isGiving)
            || (isGiving && gameState(detail)?.hasLivePlaythrough == true) {
            openBookCompletion(for: detail, liked: true)
            return
        }
        opinionRouter.like(detail)
    }

    private func ratingAction(for detail: MediaDetail, halfSteps: Int) {
        if (detail.ref.isTVFamily && detail.ref.mediaType != "episode") || viewModel.tracksAnime {
            // Show and season stars, with the season number on a season page (TV-504).
            opinionRouter.rate(halfSteps: halfSteps)
            return
        }
        // Episodes have no stars of their own; their stars open Log Episode (TV-502).
        guard !detail.ref.isTVFamily else { return }
        if ReadingRouting.opinionOpensLog(book: bookState(detail), isGiving: halfSteps > 0)
            || (halfSteps > 0 && gameState(detail)?.hasLivePlaythrough == true) {
            ratingPicker.syncConfirmed(ratingHalfSteps(viewModel.viewer?.rating))
            ratingPicker.rollbackWatch()
            openBookCompletion(for: detail, ratingSteps: halfSteps)
            return
        }
        let write = viewModel.setCurrentRating(for: detail, halfSteps: halfSteps)
        Task {
            if !(await write.value) {
                ratingPicker.syncConfirmed(ratingHalfSteps(viewModel.viewer?.rating))
            }
        }
    }

    private func ratingHalfSteps(_ rating: String?) -> Int {
        rating?.ratingHalfSteps ?? 0
    }

    private func gameState(_ detail: MediaDetail) -> GameTrackingState? {
        viewModel.viewer?.game
    }

    private func bookState(_ detail: MediaDetail) -> BookTrackingState? {
        viewModel.viewer?.book
    }

    /// The composer captures playthrough and journey ids, so it opens only once the write queue has settled,
    /// from confirmed state. A tracking sheet still open closes first; the composer follows its dismissal.
    private func openBookCompletion(for detail: MediaDetail, liked: Bool? = nil, ratingSteps: Int? = nil, openedByTotal: Bool = false) {
        if presentedSheet != nil || editingGamePlaythrough != nil || progressGamePlaythrough != nil
            || progressUpdateDetail != nil {
            closeSheetForChoice()
        }
        presentAfterSettling {
            let confirmed = viewModel.detail?.userState
            if detail.ref.mediaType == "game" {
                let game = confirmed?.game
                let presentation = GameCompletionPresentation(
                    playthroughId: game?.hasLivePlaythrough == true ? game?.currentPlaythrough?.id : nil,
                    liked: liked, ratingSteps: ratingSteps)
                if isClosingPresentation { pendingGameCompletion = presentation } else { gameCompletionPresentation = presentation }
                return
            }
            present(.reading(
                confirmed?.book,
                liked: liked,
                ratingSteps: ratingSteps,
                openedByTotal: openedByTotal
            ))
        }
    }

    /// Opens the log screen, after a tracking sheet still sliding away.
    private func present(_ presentation: MediaLogPresentation) {
        if isClosingPresentation { pendingLogPresentation = presentation } else { logPresentation = presentation }
    }

    private func openProgressUpdate(for detail: MediaDetail) {
        viewModel.progressErrorMessage = nil
        viewModel.formErrorMessage = nil
        if presentedSheet != nil { closeSheetForChoice() }
        presentAfterSettling {
            guard let confirmed = viewModel.detail else { return }
            if detail.ref.mediaType == "game" {
                let playthrough = confirmed.userState?.game?.currentPlaythrough
                if isClosingPresentation { pendingGameProgress = playthrough } else { progressGamePlaythrough = playthrough }
            } else {
                if isClosingPresentation { pendingProgressUpdate = confirmed } else { progressUpdateDetail = confirmed }
            }
        }
    }

    /// Presents once the write queue settles. Skipped when a write it waited for failed, since the tap was routed
    /// from a state that never landed and that write's alert explains it, or when another screen or alert opened
    /// during the wait, since SwiftUI shows only one at a time.
    private func presentAfterSettling(_ present: @escaping () -> Void) {
        Task {
            guard await viewModel.settledForScreen(),
                  !isPresentingTrackingScreen, !isQuickActionAlertPresented, !isLikeAlertPresented
            else { return }
            present()
        }
    }

    private func restoreCanonicalGameRating() {
        ratingPicker.dismiss()
        ratingPicker.syncConfirmed(ratingHalfSteps(viewModel.viewer?.rating))
        ratingPicker.rollbackWatch()
        presentDeferredAlerts()
    }

    /// An alert can't present over a sheet or composer, or while a sheet is still sliding away.
    private var defersAlerts: Bool {
        isClosingPresentation || isPresentingTrackingScreen
    }

    private var isPresentingTrackingScreen: Bool {
        presentedSheet != nil || progressGamePlaythrough != nil || progressUpdateDetail != nil
            || editingGamePlaythrough != nil || editingBookJourney != nil
            || gameCompletionPresentation != nil || logPresentation != nil || isAnimeSheetUp
    }

    /// Closes the tracking sheet in the tap's frame. Its onDismiss, `presentPendingSheet`, ends the closing.
    private func closeSheetForChoice() {
        isClosingPresentation = true
        presentedSheet = nil
        editingGamePlaythrough = nil
        progressGamePlaythrough = nil
        progressUpdateDetail = nil
    }

    private func presentPendingSheet() {
        isClosingPresentation = false
        if let detail = pendingProgressUpdate {
            pendingProgressUpdate = nil
            progressUpdateDetail = detail
        } else if let playthrough = pendingGameProgress {
            pendingGameProgress = nil
            progressGamePlaythrough = playthrough
        } else if let playthrough = pendingGameEdit {
            pendingGameEdit = nil
            viewModel.formErrorMessage = nil
            editingGamePlaythrough = playthrough
        } else if let presentation = pendingGameCompletion {
            pendingGameCompletion = nil
            gameCompletionPresentation = presentation
        } else if let presentation = pendingLogPresentation {
            pendingLogPresentation = nil
            logPresentation = presentation
        }
        presentDeferredAlerts()
    }

    /// Shows an alert held back by `defersAlerts`, once nothing covers the page.
    private func presentDeferredAlerts() {
        guard !defersAlerts else { return }
        if alertAfterClose {
            alertAfterClose = false
            isQuickActionAlertPresented = viewModel.quickActionErrorMessage != nil
        }
        if likeAlertAfterClose {
            likeAlertAfterClose = false
            isLikeAlertPresented = viewModel.likeErrorMessage != nil
        }
    }

    private func openScannedBook() {
        guard let book = scannedBook else { return }
        scannedBook = nil
        presentedRef = book
    }

    private func openPosterPicker(for detail: MediaDetail) {
        guard canCustomizePoster(detail) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        isPosterPickerPresented = true
    }

    private func openBackdropPicker(for detail: MediaDetail) {
        guard canCustomizeBackdrop(detail) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        isBackdropPickerPresented = true
    }

    private func openLogoPicker(for detail: MediaDetail) {
        guard canCustomizeLogo(detail), detail.displayLogoURL != nil else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        isLogoPickerPresented = true
    }

    private func isShowingTitleLogo(_ detail: MediaDetail) -> Bool {
        showsTitleLogo && supportsTitleLogo(detail)
    }

    /// The rail, with Spine's button at its left while AI is on.
    @ViewBuilder
    private func bottomBar(_ detail: MediaDetail) -> some View {
        if let askSpineRepository {
            // The loaded title's ref: an album can answer with another than the page opened with.
            SpineDock(
                model: askSpine,
                refID: detail.ref.id,
                onOpen: { openSpine(detail, repository: askSpineRepository) }
            ) {
                bottomActionRail(detail)
            }
        } else {
            bottomActionRail(detail)
        }
    }

    private func openSpine(_ detail: MediaDetail, repository: AIRepository) {
        dismissRatingPicker()
        askSpine.open(
            SpineSubject(detail: detail, status: currentStatus(detail), isFinished: isEyeCompleted(detail)),
            repository: repository,
            reduceMotion: reduceMotion,
            onUnauthorized: onUnauthorized
        )
    }

    @ViewBuilder
    private func bottomActionRail(_ detail: MediaDetail) -> some View {
        if detail.ref.isTVFamily || viewModel.tracksAnime {
            tvActionRail(detail)
        } else {
            standardActionRail(detail)
        }
    }

    /// The TV rail: + (the + menu, or Log Episode), the eye (TV-100, TV-300, TV-302), stars and the heart. Show and
    /// season stars rate directly; the episode's show its newest rated log and open Log Episode (TV-502).
    private func tvActionRail(_ detail: MediaDetail) -> some View {
        let isEpisode = detail.ref.mediaType == "episode"
        let episodeSteps = isEpisode ? tvEpisodeRatingSteps() : nil
        let unavailableReason = isEpisode ? nil : tvRatingUnavailableReason()
        let rated = isEpisode ? (episodeSteps ?? 0) > 0 : (viewModel.viewer?.rating?.ratingHalfSteps ?? 0) > 0
        let slot = RailOpinionSlot.make(
            finished: isEyeCompleted(detail),
            rated: rated,
            bookmark: PlanningBookmark.state(for: detail.ref, viewer: viewModel.viewer)
        )
        return ActionRail(
            ratingPicker: $ratingPicker,
            isLiked: viewModel.viewer?.hasLiked ?? false,
            showsEye: true,
            showsRating: slot == .stars,
            offersRatingAfterBaseAction: false,
            trackLabel: tvTrackLabel(detail),
            eyeLabel: tvEyeLabel(detail),
            eyeHint: tvEyeHint(detail),
            isEyeSelected: isEyeCompleted(detail),
            isEyeLoading: viewModel.confirmingEyeWrite,
            isRatingFilled: isEpisode ? (episodeSteps ?? 0) > 0 : nil,
            onRatingTap: isEpisode
                ? { openTVComposer(ratingSteps: episodeSteps) }
                : unavailableReason.map { reason in { viewModel.tvNotice = reason } },
            planning: slot == .bookmark ? planningButton(detail) : nil,
            onTrack: { trackAction(for: detail) },
            onLike: { likeAction(for: detail) },
            onEye: { eyeAction(for: detail) },
            onRating: { ratingAction(for: detail, halfSteps: $0) }
        )
    }

    /// The rail's bookmark: Planning on every type, until the title is started.
    private func planningButton(_ detail: MediaDetail) -> RailCenterButton? {
        let state = PlanningBookmark.state(for: detail.ref, viewer: viewModel.viewer)
        guard state != .hidden else { return nil }
        let planned = state == .remove
        return RailCenterButton(
            systemName: planned ? "bookmark.fill" : "bookmark",
            label: planned ? "Remove from Planning" : "Add to Planning",
            identifier: "media-detail.planning",
            action: { planningAction(for: detail) }
        )
    }

    /// The bookmark adds the title to Planning, or takes a planned one back out of the library.
    private func planningAction(for detail: MediaDetail) {
        switch PlanningBookmark.state(for: detail.ref, viewer: viewModel.viewer) {
        case .add:
            if detail.ref.isTVFamily || viewModel.tracksAnime {
                viewModel.performTVAction(.planning)
            } else {
                viewModel.performQuickAction(.planning, for: detail)
            }
        case .remove:
            if viewModel.tracksAnime, let anime = viewModel.viewer?.anime {
                viewModel.removeTVShow(expectedVersion: anime.version)
            } else if detail.ref.isTVFamily, let tv = viewModel.viewer?.tv {
                viewModel.removeTVShow(expectedVersion: tv.version)
            } else {
                viewModel.removeTracking(for: detail)
            }
        case .hidden:
            break
        }
    }

    private func tvTrackLabel(_ detail: MediaDetail) -> String {
        switch detail.ref.mediaType {
        case "anime": "Track anime"
        case "episode": "Log episode"
        case "season": tvMenu(detail)?.opening == .log ? "Log season" : "Season actions"
        default: "Track show"
        }
    }

    private func standardActionRail(_ detail: MediaDetail) -> some View {
        let usesQuickActions = usesBookGameActions(detail)
        let slot = RailOpinionSlot.make(
            finished: isEyeCompleted(detail),
            rated: (viewModel.viewer?.rating?.ratingHalfSteps ?? 0) > 0,
            bookmark: PlanningBookmark.state(for: detail.ref, viewer: viewModel.viewer)
        )

        return ActionRail(
            ratingPicker: $ratingPicker,
            isLiked: viewModel.viewer?.hasLiked ?? false,
            showsEye: true,
            showsRating: slot == .stars,
            offersRatingAfterBaseAction: detail.ref.isSingleWeight
                || (detail.ref.readsLikeBook && bookState(detail)?.hasLiveJourney != true)
                || (detail.ref.mediaType == "game" && gameState(detail)?.hasLivePlaythrough != true),
            trackLabel: usesQuickActions ? "Track" : nil,
            eyeLabel: detail.ref.isSingleWeight
                ? (detail.ref.mediaType == "music"
                    ? (isEyeCompleted(detail) ? "Listened" : "Mark as listened")
                    : (isEyeCompleted(detail) ? "Watched" : "Mark as watched"))
                : (usesQuickActions ? bookGameCopy(for: detail.ref.mediaType).finished : nil),
            isEyeSelected: isEyeCompleted(detail),
            isEyeLoading: viewModel.confirmingEyeWrite,
            planning: slot == .bookmark ? planningButton(detail) : nil,
            onTrack: { trackAction(for: detail) },
            onLike: { likeAction(for: detail) },
            onEye: { eyeAction(for: detail) },
            onRating: { ratingAction(for: detail, halfSteps: $0) }
        )
    }

    @ViewBuilder
    private func hero(_ detail: MediaDetail) -> some View {
        if detail.ref.mediaType == "music" {
            musicHero(detail)
        } else if detail.ref.mediaType == "episode" {
            episodeHero(detail)
        } else {
            heroHeader(detail)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                .padding(.top, resolvedTopSafeAreaInset + heroPosterTopOffset(for: detail))
                .background {
                    Group {
                        if let backdropURL = backdropURLString(for: detail) {
                            GeometryReader { proxy in
                                // The picture starts under the status bar and ends where the strip always has; the
                                // strip grown above it fills the status bar.
                                let pictureTop = resolvedTopSafeAreaInset - BackdropLayout.topOffset
                                BackdropArtwork(urlString: backdropURL, pictureTop: pictureTop)
                                    .frame(height: BackdropLayout.stripHeight(
                                        width: proxy.size.width,
                                        topInset: resolvedTopSafeAreaInset
                                    ))
                                    .onLongPressGesture {
                                        openBackdropPicker(for: detail)
                                    }
                            }
                        } else {
                            HeroArtwork(detail: detail)
                        }
                    }
                    .offset(y: BackdropLayout.safeAreaCompensation(for: resolvedTopSafeAreaInset))
                }
        }
    }

    private func musicHero(_ detail: MediaDetail) -> some View {
        let artworkScale: CGFloat = 1.28
        let artworkSize = MediaDetailLayout.heroPosterWidth * artworkScale

        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                heroPoster(detail)
                    .scaleEffect(artworkScale)
                    .frame(width: artworkSize, height: artworkSize)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 16)

                VStack(alignment: .leading, spacing: 11) {
                    titleDisplay(
                        detail: detail,
                        title: detail.displayTitle,
                        showsLogo: $showsTitleLogo,
                        font: .system(size: 33, weight: .heavy),
                        lineLimit: nil,
                        minimumScaleFactor: 0.66,
                        maxLogoHeight: 48
                    )

                    if let credits = MediaCreditPresentation.make(for: detail) {
                        creditBylineView(credits, textAlignment: .leading)
                    } else if let artist = musicArtist(detail) {
                        bylineText(artist, lineLimit: 1, alignment: .leading)
                    }

                    musicHeroChips(detail)
                    RatingChipRow(chips: ratingChips(detail), stacked: false)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 14)
            .padding(.top, resolvedTopSafeAreaInset + MediaDetailLayout.heroPosterTopOffset)
            .padding(.bottom, 18)
            .background {
                HeroArtwork(detail: detail)
                    .offset(y: BackdropLayout.safeAreaCompensation(for: resolvedTopSafeAreaInset))
            }

            MusicStreamingButtons(
                links: detail.music?.representativeRelease?.streamingLinks ?? []
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func musicHeroChips(_ detail: MediaDetail) -> some View {
        let genres = detailArray(detail, "genres").map { genre in
            MediaDetailChip(
                label: genre,
                discoverRequest: discoverRequest(detail, filter: .genre(genre))
            )
        }
        let representativeRelease = detail.music?.representativeRelease
        let release = [
            detail.music.flatMap { MusicAlbumPresentation.releaseType($0) },
            representativeRelease.flatMap { MusicAlbumPresentation.songCount($0) },
            representativeRelease.flatMap { MusicAlbumPresentation.totalLength($0) },
            formattedDate(detail.music?.firstReleaseDate),
        ].compactMap { $0?.nilIfEmpty }.map { value in
            MediaDetailChip(label: value, discoverRequest: nil)
        }

        VStack(spacing: 8) {
            musicHeroChipRow(genres)
            musicHeroChipRow(release)
        }
    }

    @ViewBuilder
    private func musicHeroChipRow(_ chips: [MediaDetailChip]) -> some View {
        if !chips.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    ForEach(chips) { chip in
                        genreChip(chip)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chips) { chip in
                            genreChip(chip)
                        }
                    }
                }
                .contentMargins(.horizontal, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func musicArtist(_ detail: MediaDetail) -> String? {
        guard let music = detail.music else { return detail.subtitle?.nilIfEmpty }
        return MusicAlbumPresentation.artistCreditText(music.artistCredit)
            ?? detail.subtitle?.nilIfEmpty
            ?? detailString(detail, "artist")
    }

    @ViewBuilder
    private func episodeHero(_ detail: MediaDetail) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 0) {
                EpisodeHeroArtwork(
                    urlString: detail.episodeStillURL,
                    title: detail.title,
                    pictureTop: resolvedTopSafeAreaInset - BackdropLayout.topOffset
                )
                .frame(height: resolvedTopSafeAreaInset + MediaDetailLayout.episodeAccessibilityArtworkHeight)
                .offset(y: BackdropLayout.safeAreaCompensation(for: resolvedTopSafeAreaInset))
                .onLongPressGesture {
                    openBackdropPicker(for: detail)
                }

                episodeHeroContent(detail, overlaysArtwork: false)
                    .padding(.horizontal, 16)
                    .padding(.top, 18)
                    .padding(.bottom, 24)
            }
        } else {
            ZStack(alignment: .bottomLeading) {
                EpisodeHeroArtwork(
                    urlString: detail.episodeStillURL,
                    title: detail.title,
                    pictureTop: resolvedTopSafeAreaInset - BackdropLayout.topOffset
                )
                .frame(height: resolvedTopSafeAreaInset + MediaDetailLayout.episodeHeroHeight)
                .offset(y: BackdropLayout.safeAreaCompensation(for: resolvedTopSafeAreaInset))
                .onLongPressGesture {
                    openBackdropPicker(for: detail)
                }

                episodeHeroContent(detail, overlaysArtwork: true)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                    .offset(y: MediaDetailLayout.backdropTopSpacing)
            }
            .frame(height: resolvedTopSafeAreaInset + MediaDetailLayout.episodeHeroHeight)
            .padding(.bottom, MediaDetailLayout.backdropTopSpacing)
        }
    }

    private func episodeHeroContent(_ detail: MediaDetail, overlaysArtwork: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(episodeEyebrow(detail))
                .font(.caption.weight(.heavy))
                .foregroundStyle(.white.opacity(0.7))
                .textCase(.uppercase)
                .tracking(0.7)

            Text(detail.title)
                .font(.largeTitle.weight(.black))
                .foregroundStyle(.white)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                .minimumScaleFactor(0.72)
                .accessibilityAddTraits(.isHeader)
                .titleLockSlot(titleLock, isLogo: false, topInset: resolvedTopSafeAreaInset)

            if let context = episodeParentContext(detail) {
                Group {
                    if let parent = parentSeasonRef(detail) ?? parentTVRef(detail) {
                        Button {
                            navigateToParent(parent)
                        } label: {
                            episodeParentLabel(context)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("View \(context)")
                    } else {
                        episodeParentLabel(context)
                    }
                }
            }

            episodeMetadata(detail)
            episodeRatings(detail)
        }
        .padding(.top, overlaysArtwork ? 56 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func episodeParentLabel(_ context: String) -> some View {
        HStack(spacing: 6) {
            Text(context)
                .font(.subheadline.weight(.semibold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
        }
        .foregroundStyle(.white.opacity(0.78))
    }

    @ViewBuilder
    private func episodeMetadata(_ detail: MediaDetail) -> some View {
        let values = [
            formattedDate(detailString(detail, "air_date") ?? detail.releaseDate),
            detailString(detail, "runtime"),
        ].compactMap { $0?.nilIfEmpty }

        if !values.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                        if index > 0 {
                            Circle()
                                .fill(.white.opacity(0.42))
                                .frame(width: 3, height: 3)
                        }
                        Text(value)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(values, id: \.self) { value in
                        Text(value)
                    }
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.66))
        }
    }

    @ViewBuilder
    private func episodeRatings(_ detail: MediaDetail) -> some View {
        let chips = ratingChips(detail)
        let hasIMDbRating = (detail.externalRatings ?? []).contains {
            $0.source.caseInsensitiveCompare("IMDb") == .orderedSame && !$0.value.isEmpty
        }

        VStack(alignment: .leading, spacing: 8) {
            RatingChipRow(chips: chips, stacked: true)
            if !hasIMDbRating, let destination = episodeIMDbURL(detail) {
                IMDbExternalLinkPill(destination: destination)
            }
        }
    }

    private func episodeEyebrow(_ detail: MediaDetail) -> String {
        let season = detail.ref.seasonNumber.map { "S\($0)" }
        let episode = detail.ref.episodeNumber.map { "E\($0)" }
        return [season, episode].compactMap { $0 }.joined(separator: " · ")
    }

    private func episodeParentContext(_ detail: MediaDetail) -> String? {
        let showTitle = detailString(detail, "show_title")
            ?? detailString(detail, "series_title")
            ?? detailString(detail, "parent_title")
            ?? detail.subtitle
        let seasonTitle = detailString(detail, "season_title")
            ?? detail.ref.seasonNumber.map { "Season \($0)" }
        return [showTitle, seasonTitle]
            .compactMap { $0?.nilIfEmpty }
            .joined(separator: " · ")
            .nilIfEmpty
    }

    private func episodeIMDbURL(_ detail: MediaDetail) -> URL? {
        if let destination = detail.externalRatings?.first(where: {
            $0.source.caseInsensitiveCompare("IMDb") == .orderedSame
        })?.destinationURL {
            return destination
        }
        for key in ["imdb_url", "imdb_link"] {
            if let value = detailString(detail, key), let destination = URL(string: value) {
                return destination
            }
        }
        return nil
    }

    private func titleDisplay(
        detail: MediaDetail,
        title: String,
        showsLogo: Binding<Bool>,
        font: Font,
        lineLimit: Int?,
        minimumScaleFactor: CGFloat,
        maxLogoHeight: CGFloat
    ) -> some View {
        MediaTitleDisplay(
            detail: detail,
            title: title,
            showsLogo: showsLogo,
            font: font,
            lineLimit: lineLimit,
            minimumScaleFactor: minimumScaleFactor,
            maxLogoHeight: maxLogoHeight,
            onTap: parentTVRef(detail).map { ref in
                { presentedRef = ref }
            },
            onLongPress: canCustomizeLogo(detail) && detail.displayLogoURL != nil
                ? { openLogoPicker(for: detail) }
                : nil
        )
        .titleLockSlot(titleLock, isLogo: isShowingTitleLogo(detail), topInset: resolvedTopSafeAreaInset)
    }

    @ViewBuilder
    private func heroHeader(_ detail: MediaDetail) -> some View {
        if backdropURLString(for: detail) != nil {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 11) {
                    titleDisplay(
                        detail: detail,
                        title: detail.displayTitle,
                        showsLogo: $showsTitleLogo,
                        font: .system(size: 32, weight: .black),
                        lineLimit: 3,
                        minimumScaleFactor: 0.72,
                        maxLogoHeight: 44
                    )

                    if let credits = heroCompanyCredits(detail) {
                        companyCreditBylineView(
                            credits,
                            textAlignment: detail.ref.mediaType == "anime" ? .leading : nil
                        )
                    } else if let credits = MediaCreditPresentation.make(for: detail) {
                        creditBylineView(
                            credits,
                            textAlignment: detail.ref.mediaType == "manga" ? .leading : nil
                        )
                    } else if let byline = byline(detail) {
                        bylineView(byline, detail: detail, lineLimit: 2)
                    }

                    genreChips(detail, wrapsAfterThird: true)
                    RatingChipRow(chips: ratingChips(detail), stacked: true, streaming: streamingPills(detail))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)

                heroPoster(detail)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        } else {
            VStack(spacing: 0) {
                heroPoster(detail)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 16)

                VStack(alignment: .leading, spacing: 11) {
                    titleDisplay(
                        detail: detail,
                        title: detail.displayTitle,
                        showsLogo: $showsTitleLogo,
                        font: .system(size: 33, weight: .heavy),
                        lineLimit: nil,
                        minimumScaleFactor: 0.66,
                        maxLogoHeight: 48
                    )

                    if let credits = heroCompanyCredits(detail) {
                        companyCreditBylineView(
                            credits,
                            textAlignment: detail.ref.mediaType == "anime" ? .leading : nil
                        )
                    } else if let credits = MediaCreditPresentation.make(for: detail) {
                        creditBylineView(
                            credits,
                            textAlignment: detail.ref.mediaType == "manga" ? .leading : nil
                        )
                    } else if let byline = byline(detail) {
                        bylineView(byline, detail: detail, lineLimit: 1)
                    }

                    genreChips(detail, wrapsAfterThird: false)
                    RatingChipRow(chips: ratingChips(detail), stacked: false, streaming: streamingPills(detail))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func heroPoster(_ detail: MediaDetail) -> some View {
        let poster = PosterViewerItem(detail: detail)
        let posterSize = PosterSlot.hero.artworkSize(
            mediaType: detail.ref.mediaType,
            orientation: detail.posterOrientation
        )
        let artwork = MediaArtwork(
            url: detail.displayPosterURL,
            title: detail.title,
            slot: .hero,
            mediaType: detail.ref.mediaType,
            orientation: detail.posterOrientation
        )
        .shadow(color: .black.opacity(0.48), radius: 22, y: 12)
        .modifier(AskSpinePoster(model: askSpine, refID: detail.ref.id))

        if presentedPosterID == detail.ref.id {
            Color.clear
                .frame(width: posterSize.width, height: posterSize.height)
        } else if let poster {
            artwork
                .matchedGeometryEffect(
                    id: detail.ref.id,
                    in: posterTransitionNamespace,
                    isSource: true
                )
                .onTapGesture {
                    onOpenPoster(poster)
                }
                .onLongPressGesture {
                    openPosterPicker(for: detail)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("View poster for \(detail.displayTitle)")
                .accessibilityHint("Opens the poster full screen")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    onOpenPoster(poster)
                }
                .accessibilityIdentifier("media-detail.poster")
        } else {
            artwork
                .onLongPressGesture {
                    openPosterPicker(for: detail)
                }
        }
    }

    private func bylineView(_ byline: String, detail: MediaDetail, lineLimit: Int) -> some View {
        let alignment: Alignment = isShowingTitleLogo(detail) ? .center : .leading
        let textAlignment: TextAlignment = isShowingTitleLogo(detail) ? .center : .leading

        return Group {
            if let personRef = bylinePersonRef(detail) {
                Button {
                    presentedPerson = personRef
                } label: {
                    bylineText(byline, lineLimit: lineLimit, alignment: textAlignment)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View \(byline)")
            } else {
                bylineText(byline, lineLimit: lineLimit, alignment: textAlignment)
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment)
    }

    private func bylineText(_ byline: String, lineLimit: Int, alignment: TextAlignment) -> some View {
        Text(byline)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white.opacity(0.62))
            .lineLimit(lineLimit)
            .multilineTextAlignment(alignment)
    }

    private func creditBylineView(
        _ credits: MediaCreditPresentation,
        textAlignment: TextAlignment? = nil
    ) -> some View {
        let textAlignment = textAlignment ?? (showsTitleLogo ? .center : .leading)
        let alignment: Alignment = textAlignment == .center ? .center : .leading

        let reachesVertically = credits.heroPeople.count == 1 && credits.heroMoreCount == 0

        return VStack(alignment: textAlignment == .center ? .center : .leading, spacing: 2) {
            ForEach(credits.heroPeople, id: \.self) { person in
                personCreditText(person, alignment: textAlignment, reachesVertically: reachesVertically)
            }
            if credits.heroMoreCount > 0 {
                Text("+\(credits.heroMoreCount) more")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.44))
            }
        }
        .multilineTextAlignment(textAlignment)
        .frame(maxWidth: .infinity, alignment: alignment)
    }

    @ViewBuilder
    private func personCreditText(
        _ person: MediaPersonCredit,
        alignment: TextAlignment,
        reachesVertically: Bool = false
    ) -> some View {
        if let personRef = person.personRef {
            Button {
                presentedPerson = personRef
            } label: {
                bylineText(person.name, lineLimit: 1, alignment: alignment)
                    .creditTapArea(reachesVertically: reachesVertically)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("View \(person.name)")
        } else {
            bylineText(person.name, lineLimit: 1, alignment: alignment)
        }
    }

    private func companyCreditBylineView(
        _ credits: [MediaCompanyCredit],
        textAlignment: TextAlignment? = nil
    ) -> some View {
        let textAlignment = textAlignment ?? (showsTitleLogo ? .center : .leading)
        let alignment: Alignment = textAlignment == .center ? .center : .leading
        let visibleCredits = Array(credits.prefix(2))
        let moreCount = max(0, credits.count - visibleCredits.count)

        return VStack(alignment: textAlignment == .center ? .center : .leading, spacing: 2) {
            ForEach(visibleCredits) { credit in
                Button {
                    presentedCompany = credit.ref
                } label: {
                    bylineText(credit.name, lineLimit: 1, alignment: textAlignment)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View \(credit.name)")
            }
            if moreCount > 0 {
                Text("+\(moreCount) more")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.44))
            }
        }
        .multilineTextAlignment(textAlignment)
        .frame(maxWidth: .infinity, alignment: alignment)
    }

    private func backdropURLString(for detail: MediaDetail) -> String? {
        return detail.displayBackdropURL
    }

    private func heroPosterTopOffset(for detail: MediaDetail) -> CGFloat {
        MediaDetailLayout.heroPosterTopOffset
            + (backdropURLString(for: detail) == nil
                ? 0 : MediaDetailLayout.backdropTopSpacing + MediaDetailLayout.backdropHeroDrop)
    }

    @ViewBuilder
    private func content(_ detail: MediaDetail) -> some View {
        if detail.ref.mediaType == "music" {
            musicContent(detail)
        } else {
            VStack(alignment: .leading, spacing: 28) {
                SynopsisText(text: synopsisPreview(detail))
                trackingSummarySection(detail)
                if detail.ref.readsLikeBook, let book = bookState(detail) {
                    BookReadingHistorySection(
                        book: book,
                        isSaving: viewModel.hasPendingWrites,
                        onEdit: { viewModel.formErrorMessage = nil; editingBookJourney = $0 },
                        onDelete: { journey in
                            viewModel.deleteBookJourney(journey, for: detail)
                        },
                        onDeleteUndated: {
                            viewModel.performBookAction("delete_undated_read", for: detail)
                        },
                        onOpenDiary: { entryId in
                            presentedDiaryEntry = PresentedDiaryEntry(id: entryId)
                        }
                    )
                }
                if detail.ref.mediaType != "episode"
                    || (detail.community?.ratingCount ?? 0) > 0
                    || viewModel.reviewCount > 0 {
                    SpineRatingDistributionSection(
                        community: detail.community,
                        reviewCount: viewModel.reviewCount,
                        posterURL: detail.displayPosterURL,
                        people: chartPeople
                    ) {
                        isReviewsPresented = true
                    }
                }
                friendsSection(detail)
                if let rating = AniListRatingSummary(detail: detail) {
                    AniListRatingCard(summary: rating) {
                        isAniListReviewsPresented = true
                    }
                }

                if detail.ref.mediaType == "tv" {
                    seasonsSection(detail)
                    CreditSection(title: creditTitle(detail), cast: castCredits(detail), crew: crewCredits(detail)) { person in
                        presentedPerson = person
                    }
                } else if detail.ref.mediaType == "anime",
                          let series = relatedSections(detail).first(where: { $0.id == "series" }) {
                    RecommendationsSection(
                        sections: [series],
                        onSelectSection: { _ in
                            presentedSeries = seriesRef(detail)
                        }
                    ) { item in
                        presentedMediaSelection = MediaBrowsingSelection(
                            ref: item.ref,
                            within: series.items.map(\.ref)
                        )
                    }
                    CreditSection(title: creditTitle(detail), cast: castCredits(detail), crew: crewCredits(detail)) { person in
                        presentedPerson = person
                    }
                } else {
                    CreditSection(title: creditTitle(detail), cast: castCredits(detail), crew: crewCredits(detail)) { person in
                        presentedPerson = person
                    }
                    if detail.ref.mediaType != "episode" {
                        seasonsSection(detail)
                    }
                }

                MediaFactsSection(
                    rows: detailRows(detail),
                    onPersonSelected: { person in
                        presentedPerson = person
                    },
                    onCompanySelected: { company in
                        presentedCompany = company
                    }
                )
                if detail.ref.isAnime, let rows = detail.animeRows, !rows.episodes.isEmpty {
                    AnimeEpisodesSection(
                        rows: rows,
                        state: { viewModel.tvEpisodeState($0.tv) },
                        isWatched: { episode in viewModel.viewer?.tvIsWatched(episode) ?? episode.watched },
                        onTick: { viewModel.toggleTVEpisode($0) },
                        onMarkUpTo: { viewModel.askMarkTVUpTo($0) },
                        onShowAll: { openAnimeEpisodes() }
                    )
                }
                if detail.ref.mediaType == "season" {
                    EpisodesSection(
                        rows: TVEpisodeRowModel.rows(episodes: detail.episodes ?? [], unlisted: detail.tvUnlistedEpisodes),
                        completion: detail.completion,
                        tint: MediaPageTint.known(detail.displayPosterURL),
                        state: { viewModel.tvEpisodeState($0.tv) },
                        isWatched: { episode in viewModel.viewer?.tvIsWatched(episode) ?? episode.watched },
                        onTick: { viewModel.toggleTVEpisode($0) },
                        onMarkUpTo: { viewModel.askMarkTVUpTo($0) }
                    ) { episode in
                        presentEpisode(episode, from: detail)
                    }
                }
                RecommendationsSection(
                    sections: relatedSections(detail).filter {
                        detail.ref.mediaType != "anime" || $0.id != "series"
                    },
                    onSelectSection: { section in
                        if section.id == "series" || section.id == "collection" {
                            presentedSeries = seriesRef(detail)
                        }
                    }
                ) { item in
                    presentedRef = item.ref
                }
                if detail.ref.mediaType == "game", let game = gameState(detail) {
                    GamePlayHistorySection(game: game,
                        onEdit: { viewModel.formErrorMessage = nil; editingGamePlaythrough = $0 },
                        onDeleteUndated: { viewModel.performGameAction("delete_undated_completion", for: detail) })
                }
                listsSection(detail)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
        }
    }

    private func musicContent(_ detail: MediaDetail) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            if let annotation = detail.music?.annotation?.nilIfEmpty {
                SynopsisText(text: annotation)
            }
            trackingSummarySection(detail)
            SpineRatingDistributionSection(
                community: detail.community,
                reviewCount: viewModel.reviewCount,
                posterURL: detail.displayPosterURL,
                people: chartPeople
            ) {
                isReviewsPresented = true
            }
            friendsSection(detail)
            MusicAlbumTracklistSection(
                release: detail.music?.representativeRelease,
                albumCredits: detail.music?.artistCredit ?? [],
                enrichmentState: viewModel.musicEnrichmentState,
                onSelectTrack: { track in
                    presentedSong = MusicSongSelection(
                        album: detail.ref,
                        track: track,
                        artworkURL: detail.displayPosterURL
                    )
                }
            )
            // Other Versions, More by and You Might Also Like follow the tracklist, as in Apple Music.
            RecommendationsSection(sections: relatedSections(detail)) { item in
                presentedRef = item.ref
            }
            MediaFactsSection(
                rows: detailRows(detail),
                onPersonSelected: { person in
                    presentedPerson = person
                },
                onCompanySelected: { company in
                    presentedCompany = company
                }
            )
            listsSection(detail)
            Text(MusicAlbumPresentation.providerAttribution(detail))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.46))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    private func reloadFriends() {
        Task { await viewModel.loadFriends() }
    }

    /// You (when you have stars) and the friends who rated, as a row of faces under the ratings box.
    private var chartPeople: [RatingChartPerson] {
        RatingChartPerson.people(
            viewerRating: RatingChartPerson.viewerRating(
                mediaType: viewModel.detail?.ref.mediaType ?? "",
                titleRating: viewModel.viewer?.rating,
                episodeRating: viewModel.viewer?.tv?.episode?.userRating
            ),
            viewerAvatarURL: viewerAvatarURL,
            friends: viewModel.friends
        )
    }

    private func friendsSection(_ detail: MediaDetail) -> some View {
        MediaFriendsSection(
            ref: detail.ref,
            friends: viewModel.friends,
            onSeeAll: { isFriendsListPresented = true }
        ) { friend in
            if let entryId = friend.diaryEntryId {
                presentedDiaryEntry = PresentedDiaryEntry(id: entryId)
            } else {
                presentedFriend = friend.user
            }
        }
    }

    private func listsSection(_ detail: MediaDetail) -> some View {
        let poster = LitPoster(detail: detail)
        return MediaListsSection(
            lists: viewModel.lists,
            poster: poster,
            viewerId: currentUserId,
            flight: litPosterFlight,
            onSeeAll: {
                onOpenLists(MediaListsPresentation(
                    viewModel: viewModel,
                    poster: poster,
                    flight: litPosterFlight,
                    listPage: listPage
                ))
            },
            listPage: listPage
        )
    }

    private func listPage(_ row: MediaListRow) -> ProfileListDetailView {
        let repositories = AppRepositories.current()
        return ProfileListDetailView(
            listId: row.id,
            featured: row.featured,
            profileRepository: repositories.profile,
            listRepository: listRepository,
            peopleRepository: peopleRepository,
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            diaryRepository: diaryRepository,
            activityRepository: repositories.activity,
            currentUserId: currentUserId,
            selectedTab: selectedTab,
            onSelectTab: onSelectTab,
            onUnauthorized: onUnauthorized
        )
    }

    /// A long title's whole list, in the sheet Home's card opens, on this page's model (AN-101).
    private func openAnimeEpisodes() {
        isAnimeSheetUp = true
        animeEpisodes = AnimeEpisodes(page: viewModel)
    }

    /// The list has gone: what a write still on its way asks next, or its failure, shows over the page (TV-701, TV-705).
    private func animeSheetClosed() {
        isAnimeSheetUp = animeEpisodes != nil
        presentDeferredAlerts()
    }

    private func presentEpisode(_ episode: EpisodeSummary, from season: MediaDetail) {
        guard let seasonNumber = season.ref.seasonNumber else { return }
        let refs = (season.episodes ?? []).map {
            MediaRef(
                itemId: nil,
                source: season.ref.source,
                mediaType: "episode",
                mediaId: season.ref.mediaId,
                seasonNumber: seasonNumber,
                episodeNumber: $0.episodeNumber
            )
        }
        let selected = MediaRef(
            itemId: nil,
            source: season.ref.source,
            mediaType: "episode",
            mediaId: season.ref.mediaId,
            seasonNumber: seasonNumber,
            episodeNumber: episode.episodeNumber
        )
        presentedMediaSelection = MediaBrowsingSelection(ref: selected, within: refs)
    }

    @ViewBuilder
    private func trackingSummarySection(_ detail: MediaDetail) -> some View {
        TrackingSummarySection(
            detail: detail,
            state: viewModel.viewer,
            onOpenDiaryEntry: {
                Task {
                    await openTrackingDiary(for: detail)
                }
            },
            onUpdateProgress: {
                openProgressUpdate(for: detail)
            },
            onTickUpNext: { viewModel.toggleTVUpNext($0) },
            onOpenUpNext: detail.ref.isAnime ? nil : { upNext in
                presentedRef = MediaRef(
                    itemId: nil,
                    source: detail.ref.source,
                    mediaType: "episode",
                    mediaId: detail.ref.mediaId,
                    seasonNumber: upNext.seasonNumber,
                    episodeNumber: upNext.episodeNumber
                )
            },
            onMarkUpToNext: { upNext in
                guard let rows = viewModel.detail?.animeRows,
                      let row = rows.episodes.first(where: { $0.number == upNext.episodeNumber })
                else { return }
                viewModel.askMarkTVUpTo(rows.state(of: row))
            },
            onOpenNextTitle: { presentedRef = $0.ref },
            today: todayStore?.part(for: detail.ref),
            avatarURL: viewerAvatarURL
        )
    }

    private func openTrackingDiary(for detail: MediaDetail) async {
        if isMultipleLogMedia(detail), detail.ref.itemId != nil {
            presentedMediaDiary = PresentedMediaDiary(detail: detail)
            return
        }

        if let entryId = viewModel.viewer?.diaryEntryId {
            presentedDiaryEntry = PresentedDiaryEntry(id: entryId)
            return
        }

        do {
            if let entry = try await diaryRepository.list().first(where: { matches($0.media.ref, detail.ref) }) {
                presentedDiaryEntry = PresentedDiaryEntry(id: entry.id)
            }
        } catch {
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    private func matches(_ lhs: MediaRef, _ rhs: MediaRef) -> Bool {
        lhs.source == rhs.source
            && lhs.mediaType == rhs.mediaType
            && lhs.mediaId == rhs.mediaId
            && lhs.seasonNumber == rhs.seasonNumber
            && lhs.episodeNumber == rhs.episodeNumber
    }

    private func isMultipleLogMedia(_ detail: MediaDetail) -> Bool {
        (viewModel.viewer?.diaryCount ?? 0) > 1
    }

    private func seasonsSection(_ detail: MediaDetail) -> some View {
        SeasonsSection(
            cards: TVSeasonCardModel.cards(seasons: detail.seasons ?? [], unlisted: detail.tvUnlistedSeasons),
            label: { card in
                TVSeasonCardModel(
                    seasonNumber: card.seasonNumber,
                    title: card.title,
                    imageUrl: card.imageUrl,
                    episodeCount: card.episodeCount,
                    tv: viewModel.tvSeasonState(card.tv),
                    listed: card.listed
                ).label(pending: viewModel.viewer?.tvPending ?? TVPendingWatches())
            },
            hold: { card in seasonHold(card, show: detail) }
        ) { season in
            presentedRef = seasonRef(season.seasonNumber, show: detail)
        }
    }

    private func seasonRef(_ seasonNumber: Int, show detail: MediaDetail) -> MediaRef {
        MediaRef(
            itemId: nil,
            source: detail.ref.source,
            mediaType: "season",
            mediaId: detail.ref.mediaId,
            seasonNumber: seasonNumber,
            episodeNumber: nil
        )
    }

    /// A season poster's hold menu: the season's own eye, + Log while it's in progress, as on the season's page.
    private func seasonHold(_ card: TVSeasonCardModel, show detail: MediaDetail) -> (MediaSummary, UserMediaState?) {
        let media = MediaSummary(
            ref: seasonRef(card.seasonNumber, show: detail),
            title: detail.title,
            imageUrl: card.imageUrl,
            posterUrl: card.imageUrl
        )
        let viewer = viewModel.tvSeasonState(card.tv).map { season in
            UserMediaState(
                isTracked: season.started,
                status: season.status,
                tv: TVShowState(inLibrary: season.started, status: season.status, eye: season.eye)
            )
        }
        return (media, viewer)
    }

    private func genreChips(_ detail: MediaDetail, wrapsAfterThird: Bool) -> some View {
        let chips = primaryChips(detail)
        let wrapsAfterThird = wrapsAfterThird || detail.ref.mediaType == "manga"

        if !wrapsAfterThird {
            return AnyView(
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(chips.prefix(6))) { chip in
                            genreChip(chip)
                        }
                    }
                }
                .mask(alignment: .trailing) {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.88),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
            )
        }

        return AnyView(
            VStack(alignment: .leading, spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(chips.prefix(3))) { chip in
                            genreChip(chip)
                        }
                    }
                }
                .mask(alignment: .trailing) {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.88),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }

                if chips.count > 3 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(chips.dropFirst(3))) { chip in
                                genreChip(chip)
                            }
                        }
                    }
                    .mask(alignment: .trailing) {
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: 0.88),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                }
            }
        )
    }

    private func genreChip(_ chip: MediaDetailChip) -> some View {
        Group {
            if let request = chip.discoverRequest {
                Button {
                    presentedDiscover = request
                } label: {
                    chipLabel(chip.label)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Browse \(chip.label)")
            } else if chip.opensEditions {
                Button {
                    isEditionSheetPresented = true
                } label: {
                    chipLabel(chip.label, showsMenu: true)
                        .contentShape(.rect.inset(by: -7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edition, \(chip.label)")
                .accessibilityIdentifier("book.edition")
            } else {
                chipLabel(chip.label)
            }
        }
    }

    private func chipLabel(_ label: String, showsMenu: Bool = false) -> some View {
        HStack(spacing: 5) {
            Text(label)
            if showsMenu {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .heavy))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white.opacity(0.82))
            .lineLimit(1)
            .padding(.horizontal, 11)
            .frame(height: MediaDetailLayout.genrePillHeight)
            .background(.white.opacity(0.12), in: Capsule())
    }

    /// The episode count the chips and Details name. A single has no number anywhere (AN-002).
    private func episodeCount(_ detail: MediaDetail) -> String? {
        detail.userState?.anime?.single == true ? nil : detailString(detail, "episodes")
    }

    private func primaryChips(_ detail: MediaDetail) -> [MediaDetailChip] {
        var chips = [MediaDetailChip(label: mediaTypeChipLabel(detail.ref.mediaType), discoverRequest: nil)]
        if detail.ref.mediaType == "anime", let season = detailString(detail, "season")?.nilIfEmpty {
            chips.append(MediaDetailChip(label: season, discoverRequest: nil))
        } else if let year = year(detail) {
            chips.append(MediaDetailChip(label: year, discoverRequest: discoverRequest(detail, filter: .year(String(year.prefix(4))))))
        }
        if let seasonLabel = seasonChipLabel(detail) {
            chips.append(MediaDetailChip(label: seasonLabel, discoverRequest: nil))
        }
        if ["movie", "tv"].contains(detail.ref.mediaType), let runtime = detailString(detail, "runtime"), !runtime.isEmpty {
            chips.append(MediaDetailChip(label: runtime, discoverRequest: nil))
        }
        if let contentRating = contentRating(detail) {
            chips.append(MediaDetailChip(label: contentRating, discoverRequest: nil))
        }
        if ["tv", "anime"].contains(detail.ref.mediaType), let episodes = episodeCount(detail) {
            chips.append(MediaDetailChip(label: "\(episodes) episodes", discoverRequest: nil))
        }
        if let edition = detail.bookEdition {
            chips.append(MediaDetailChip(label: edition.label, discoverRequest: nil, opensEditions: true))
        } else if detail.ref.mediaType == "book", let pages = detailString(detail, "number_of_pages") ?? detailString(detail, "pages") {
            chips.append(MediaDetailChip(label: "\(pages) pages", discoverRequest: nil))
        }
        if detail.ref.mediaType == "manga", let chapters = detailString(detail, "number_of_chapters") {
            chips.append(MediaDetailChip(label: ReadingWords.chapters(chapters), discoverRequest: nil))
        }
        if detail.ref.mediaType == "anime", let format = detailString(detail, "format") {
            chips.append(MediaDetailChip(label: format, discoverRequest: nil))
        }
        if detail.ref.mediaType == "game", let platform = detailArray(detail, "platforms").first {
            chips.append(MediaDetailChip(label: platform, discoverRequest: discoverRequest(detail, filter: .platform(platform))))
        }
        for genre in detailArray(detail, "genres") {
            chips.append(MediaDetailChip(label: genre, discoverRequest: discoverRequest(detail, filter: .genre(genre))))
        }

        var seen = Set<String>()
        let uniqueChips = chips.filter { chip in
            seen.insert(chip.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()).inserted
        }
        return uniqueChips
    }

    private func discoverRequest(_ detail: MediaDetail, filter: MediaDiscoverRequest.Filter) -> MediaDiscoverRequest? {
        MediaDiscoverRequest.detailPillRequest(ref: detail.ref, filter: filter)
    }

    private func contentRating(_ detail: MediaDetail) -> String? {
        if detail.ref.mediaType == "game" {
            return detailString(detail, "age_rating") ?? detailArray(detail, "age_ratings").first
        }
        guard ["movie", "tv"].contains(detail.ref.mediaType) else { return nil }
        guard let rating = detailString(detail, "rating"), !rating.isEmpty else { return nil }
        return rating
    }

    private func mediaTypeChipLabel(_ mediaType: String) -> String {
        switch mediaType {
        case "tv":
            "TV"
        case "season":
            "TV"
        default:
            mediaType.capitalized
        }
    }

    private func seasonChipLabel(_ detail: MediaDetail) -> String? {
        guard let seasonNumber = detail.ref.seasonNumber, detail.ref.mediaType == "season" else { return nil }
        return TVTrackingPresentation.seasonTitle(seasonNumber)
    }

    private func currentStatus(_ detail: MediaDetail) -> String? {
        viewModel.viewer?.status
    }

    private func currentProgress(_ detail: MediaDetail) -> ProgressState? {
        viewModel.viewer?.progress
    }

    private func ratingChips(_ detail: MediaDetail) -> [RatingChip] {
        var chips: [RatingChip] = []
        let ratings = (detail.externalRatings ?? []).map { rating in
            guard let goodreads = viewModel.goodreadsRating, goodreads.url == rating.url else { return rating }
            return goodreads
        }
        for rating in sortedExternalRatings(ratings) where !rating.value.isEmpty {
            if !MediaExternalRatingPresentation.includes(
                source: rating.source,
                mediaType: detail.ref.mediaType
            ) {
                continue
            }
            chips.append(RatingChip(
                source: rating.source.ratingAbbreviation,
                value: rating.displayValue,
                assetName: rating.ratingAssetName,
                providerName: rating.source,
                destination: rating.destinationURL,
                voteCount: rating.voteCount,
                voteCountLabel: rating.source.ratingCountLabel
            ))
        }
        if MediaExternalRatingPresentation.showsExternalRatingPlaceholder(
            mediaType: detail.ref.mediaType,
            ratings: ratings,
            preparation: detail.externalRatingsPreparation
        ) {
            chips.append(RatingChip(
                source: "",
                value: "",
                assetName: nil,
                providerName: "External ratings",
                isLoading: true
            ))
        } else if viewModel.isLoadingGoodreadsRating {
            // In Goodreads' own place in the row, so its chip fades in where the shadow was.
            let goodreadsOrder = MediaExternalRatingPresentation.order(for: GoodreadsRating.source)
            let slot = chips.firstIndex {
                MediaExternalRatingPresentation.order(for: $0.providerName) > goodreadsOrder
            } ?? chips.count
            chips.insert(RatingChip(
                source: "",
                value: "",
                assetName: nil,
                providerName: GoodreadsRating.source,
                isLoading: true
            ), at: slot)
        }
        return chips
    }

    /// The services to show as pills next to the ratings (ST-200); nil when there are none.
    private func streamingPills(_ detail: MediaDetail) -> WhereToWatch? {
        guard WhereToWatch.isAvailable(for: detail.ref),
              let whereToWatch = detail.whereToWatch,
              !whereToWatch.providers.isEmpty else { return nil }
        return whereToWatch
    }

    private func sortedExternalRatings(_ ratings: [ExternalRating]) -> [ExternalRating] {
        ratings.enumerated().sorted { lhs, rhs in
            let lhsOrder = MediaExternalRatingPresentation.order(for: lhs.element.source)
            let rhsOrder = MediaExternalRatingPresentation.order(for: rhs.element.source)
            return lhsOrder == rhsOrder ? lhs.offset < rhs.offset : lhsOrder < rhsOrder
        }.map {
            $0.element
        }
    }

    private func byline(_ detail: MediaDetail) -> String? {
        if detail.ref.mediaType == "anime", let studio = detailArray(detail, "studios").first {
            return studio
        }
        if let author = authors(detail).first {
            return author
        }
        for key in ["director", "creator", "developer", "publisher"] {
            if let value = detailString(detail, key) {
                return value
            }
        }
        if let person = detailArray(detail, "people").first {
            return person
        }
        return detail.subtitle
    }

    private func bylinePersonRef(_ detail: MediaDetail) -> PersonRef? {
        if detail.ref.mediaType == "book" {
            return bookAuthorCredits(detail).first?.personRef
        }
        if detail.ref.mediaType == "manga" {
            return detail.crew?.first?.personRef
        }
        guard detail.ref.source == "tmdb" else { return nil }
        let key = detail.ref.mediaType == "movie" ? "director_id" : detail.ref.mediaType == "tv" ? "creator_id" : nil
        guard let key,
              detailString(detail, key.replacingOccurrences(of: "_id", with: "")) != nil,
              let id = detailString(detail, key),
              !id.isEmpty
        else { return nil }
        return PersonRef(source: "tmdb", id: id)
    }

    private func synopsisPreview(_ detail: MediaDetail) -> String {
        detail.displaySynopsis ?? "No synopsis available yet."
    }

    private func detailRows(_ detail: MediaDetail) -> [DetailFactRow] {
        let mediaType = detail.ref.mediaType
        if mediaType == "music" {
            return musicDetailRows(detail)
        }
        var rows: [DetailFactRow] = [
            DetailFactRow(label: "Status", value: detailString(detail, "status")),
            DetailFactRow(label: "Format", value: detailString(detail, "format")),
        ]

        switch mediaType {
        case "movie":
            rows += [
                DetailFactRow(label: "Release Date", value: formattedReleaseDate(detail)),
                DetailFactRow(label: "Runtime", value: detailString(detail, "runtime")),
                DetailFactRow(label: "Certification", value: detailString(detail, "rating")),
                creditDetailRow(MediaCreditPresentation.make(for: detail)),
                DetailFactRow(label: "Box Office", value: moneyString(detail, "revenue")),
            ]
        case "tv", "season":
            rows += [
                DetailFactRow(label: "First Aired", value: formattedDate(detailString(detail, "first_air_date") ?? detail.releaseDate)),
                DetailFactRow(label: "Last Aired", value: formattedDate(detailString(detail, "last_air_date"))),
                DetailFactRow(label: "Runtime", value: detailString(detail, "runtime")),
                DetailFactRow(label: "Certification", value: detailString(detail, "rating")),
                DetailFactRow(label: "Seasons", value: detailString(detail, "seasons")),
                DetailFactRow(label: "Episodes", value: detailString(detail, "episodes")),
                creditDetailRow(MediaCreditPresentation.make(for: detail)),
            ]
        case "episode":
            rows += [
                DetailFactRow(label: "Aired", value: formattedDate(detailString(detail, "air_date") ?? detail.releaseDate)),
                DetailFactRow(label: "Runtime", value: detailString(detail, "runtime")),
                DetailFactRow(label: "Season", value: detailString(detail, "season_title") ?? detail.ref.seasonNumber.map { "Season \($0)" }),
                DetailFactRow(label: "Episode", value: detail.ref.episodeNumber.map(String.init)),
                DetailFactRow(label: "Production Code", value: detailString(detail, "production_code")),
            ]
        case "anime":
            rows += [
                DetailFactRow(label: "Episodes", value: episodeCount(detail)),
                DetailFactRow(label: "Aired", value: detailString(detail, "season")),
                DetailFactRow(label: "Broadcast", value: detailString(detail, "broadcast")),
                DetailFactRow(label: "Source", value: detailString(detail, "source")),
                companyDetailRow(label: "Studios", detail: detail, role: .studio),
            ]
        case "manga":
            rows += [
                DetailFactRow(label: "Chapters", value: detailString(detail, "number_of_chapters")),
                DetailFactRow(label: "Latest Chapter", value: detailString(detail, "latest_chapter_translated")),
                DetailFactRow(label: "Year", value: detailString(detail, "year")),
            ]
        case "game":
            rows += [
                DetailFactRow(label: "Release Date", value: formattedReleaseDate(detail)),
                DetailFactRow(label: "Age Rating", value: detailString(detail, "age_rating") ?? detailArray(detail, "age_ratings").joinedOrNil),
                DetailFactRow(label: "Collection", value: detailString(detail, "collection")),
                DetailFactRow(label: "Franchise", value: detailString(detail, "franchise") ?? detailArray(detail, "franchises").joinedOrNil),
                companyDetailRow(label: "Developer", detail: detail, role: .developed),
                companyDetailRow(label: "Publisher", detail: detail, role: .published),
                DetailFactRow(label: "Themes", value: detailArray(detail, "themes").joinedOrNil),
                DetailFactRow(label: "Time to Beat", value: timeToBeatString(detail)),
            ]
        case "comic":
            rows += [
                DetailFactRow(label: "Publisher", value: detailString(detail, "publisher")),
                DetailFactRow(label: "Issues", value: detailString(detail, "issues_count")),
                DetailFactRow(label: "Last Issue", value: lastIssueString(detail)),
            ]
        case "book":
            rows += [
                DetailFactRow(label: "Pages", value: detailString(detail, "number_of_pages") ?? detailString(detail, "pages")),
                DetailFactRow(label: "Publish Date", value: formattedDate(detailString(detail, "publish_date") ?? detailString(detail, "published_date") ?? detailString(detail, "release_date"))),
                DetailFactRow(label: "Physical Format", value: detailString(detail, "physical_format")),
                DetailFactRow(label: "Series", value: bookSeries(detail)),
                DetailFactRow(label: "Maturity Rating", value: detailString(detail, "maturity_rating")),
                DetailFactRow(label: "Google Books Price", value: googleBooksPrice(detail)),
            ]
        default:
            rows.append(DetailFactRow(label: "Release Date", value: formattedReleaseDate(detail)))
        }

        for (label, key) in [
            ("Authors", "authors"),
            ("Genres", "genres"),
            ("Studios", "studios"),
            ("Country", "country"),
            ("Languages", "languages"),
            ("Platforms", "platforms"),
            ("Companies", "companies"),
            ("Publishers", "publishers"),
            ("ISBN", "isbn"),
        ] {
            if mediaType == "book", key == "authors" {
                continue
            }
            if mediaType == "anime", key == "studios" {
                continue
            }
            let values = detailArray(detail, key)
            if !values.isEmpty {
                rows.append(DetailFactRow(label: label, value: values.joined(separator: ", ")))
            }
        }
        return rows.filter { !$0.isEmpty }
    }

    private func bookSeries(_ detail: MediaDetail) -> String? {
        guard let name = detailString(detail, "series_name")?.nilIfEmpty else { return nil }
        guard let position = detailString(detail, "series_position")?.nilIfEmpty else { return name }
        return "\(name) · Book \(position)"
    }

    private func seriesRef(_ detail: MediaDetail) -> SeriesRef? {
        guard ["book", "movie", "game", "anime"].contains(detail.ref.mediaType),
              let id = detailString(detail, "series_id")?.nilIfEmpty
        else { return nil }
        return SeriesRef(
            source: detailString(detail, "series_source")?.nilIfEmpty ?? detail.ref.source,
            id: id,
            mediaType: detailString(detail, "series_media_type")?.nilIfEmpty ?? detail.ref.mediaType
        )
    }

    private func googleBooksPrice(_ detail: MediaDetail) -> String? {
        guard
            let amount = detailString(detail, "google_books_price_amount")?.nilIfEmpty,
            let currency = detailString(detail, "google_books_price_currency")?.nilIfEmpty,
            let country = detailString(detail, "google_books_price_country")?.nilIfEmpty
        else {
            return nil
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        let formatted = Decimal(string: amount).flatMap {
            formatter.string(from: $0 as NSDecimalNumber)
        }
        return "\(formatted ?? amount) \(currency) · \(country)"
    }

    private func musicDetailRows(_ detail: MediaDetail) -> [DetailFactRow] {
        guard let music = detail.music else { return [] }
        let release = music.representativeRelease
        return [
            DetailFactRow(label: "Artist", value: musicArtist(detail)),
            DetailFactRow(label: "Release Date", value: formattedDate(music.firstReleaseDate)),
            DetailFactRow(label: "Release Type", value: MusicAlbumPresentation.releaseType(music)),
            DetailFactRow(label: "Track Count", value: release.map { String($0.trackCount) }),
        ].filter { !$0.isEmpty }
    }

    private func creditDetailRow(_ credits: MediaCreditPresentation?) -> DetailFactRow {
        DetailFactRow(label: credits?.label ?? "", people: credits?.people ?? [])
    }

    @MainActor
    private func heroCompanyCredits(_ detail: MediaDetail) -> [MediaCompanyCredit]? {
        let role: CompanyCatalogRole
        switch detail.ref.mediaType {
        case "anime":
            role = .studio
        case "game":
            role = .developed
        default:
            return nil
        }
        let credits = companyCredits(detail, role: role)
        guard !credits.isEmpty else { return nil }
        return detail.ref.mediaType == "anime"
            ? Array(credits.prefix(1))
            : credits
    }

    @MainActor
    private func companyDetailRow(label: String, detail: MediaDetail, role: CompanyCatalogRole) -> DetailFactRow {
        let credits = companyCredits(detail, role: role)
        if !credits.isEmpty {
            return DetailFactRow(label: label, companies: credits)
        }
        let legacyValue: String?
        switch role {
        case .developed:
            legacyValue = detailString(detail, "developer")
        case .published:
            legacyValue = detailString(detail, "publisher")
        case .studio:
            legacyValue = detailArray(detail, "studios").joinedOrNil
        }
        return DetailFactRow(label: label, value: legacyValue)
    }

    @MainActor
    private func companyCredits(_ detail: MediaDetail, role: CompanyCatalogRole? = nil) -> [MediaCompanyCredit] {
        let credits = (detail.details?["company_credits"]?.arrayValue ?? []).compactMap(MediaCompanyCredit.init(json:))
        guard let role else { return credits }
        return credits.filter { $0.hasRole(role) }
    }

    private func creditTitle(_ detail: MediaDetail) -> String {
        switch detail.ref.mediaType {
        case "book":
            "Authors"
        case "comic":
            "People"
        case "anime":
            "Cast & Characters"
        case "manga":
            "Characters & Creators"
        default:
            "Cast & Crew"
        }
    }

    private func castCredits(_ detail: MediaDetail) -> [CreditDisplay] {
        if detail.ref.mediaType == "book" {
            return bookAuthorCredits(detail)
        }
        if detail.ref.mediaType == "manga" {
            return (detail.characters ?? []).map {
                CreditDisplay(
                    name: $0.name,
                    subtitle: $0.role,
                    imageUrl: $0.imageUrl,
                    personRef: nil
                )
            }
        }
        let supportsPeoplePages = detail.ref.source == "tmdb" && ["movie", "tv", "episode"].contains(detail.ref.mediaType)
        let credits = (detail.cast ?? []).map {
            CreditDisplay(
                name: $0.name,
                subtitle: $0.character,
                imageUrl: $0.imageUrl,
                personRef: $0.personRef
                    ?? (supportsPeoplePages && !$0.id.isEmpty
                        ? PersonRef(source: "tmdb", id: $0.id)
                        : nil)
            )
        }
        if credits.isEmpty, detail.ref.mediaType == "comic" {
            return detailArray(detail, "people").map { CreditDisplay(name: $0, subtitle: nil, imageUrl: nil, personRef: nil) }
        }
        return credits
    }

    private func crewCredits(_ detail: MediaDetail) -> [CreditDisplay] {
        if detail.ref.mediaType == "anime" {
            return (detail.characters ?? []).map {
                CreditDisplay(
                    name: $0.name,
                    subtitle: $0.role,
                    imageUrl: $0.imageUrl,
                    personRef: nil
                )
            }
        }
        if detail.ref.mediaType == "manga" {
            return (detail.crew ?? []).map {
                CreditDisplay(
                    name: $0.name,
                    subtitle: $0.role,
                    imageUrl: $0.imageUrl,
                    personRef: $0.personRef
                )
            }
        }
        let supportsPeoplePages = detail.ref.source == "tmdb" && ["movie", "tv", "episode"].contains(detail.ref.mediaType)
        return (detail.crew ?? []).map {
            CreditDisplay(
                name: $0.name,
                subtitle: $0.role,
                imageUrl: $0.imageUrl,
                personRef: supportsPeoplePages && !$0.id.isEmpty ? PersonRef(source: "tmdb", id: $0.id) : nil
            )
        }
    }

    private func year(_ detail: MediaDetail) -> String? {
        if detail.ref.mediaType == "manga" {
            return MangaYearPresentation.value(
                startDate: detailString(detail, "start_date") ?? detail.releaseDate,
                endDate: detailString(detail, "end_date"),
                status: detailString(detail, "status") ?? detailString(detail, "status_in_country_of_origin")
            )
        }
        if detail.ref.mediaType == "tv" {
            let start = detailString(detail, "first_air_date") ?? detail.releaseDate
            let end = detailString(detail, "last_air_date")
            guard let startYear = start?.yearPrefix else { return nil }
            let status = detailString(detail, "status")?.lowercased()
            if let status, ["ended", "canceled", "cancelled"].contains(status), let endYear = end?.yearPrefix, endYear != startYear {
                return "\(startYear)-\(endYear)"
            }
            return startYear
        }
        let value = detail.releaseDate ?? detailString(detail, "release_date") ?? detailString(detail, "first_air_date") ?? detailString(detail, "start_date") ?? detailString(detail, "publish_date")
        guard let value, value.count >= 4 else { return nil }
        return String(value.prefix(4))
    }

    private func authors(_ detail: MediaDetail) -> [String] {
        detailArray(detail, "authors")
    }

    private func bookAuthorCredits(_ detail: MediaDetail) -> [CreditDisplay] {
        guard detail.ref.mediaType == "book" else { return [] }
        let rawAuthors = detail.details?["authors"]?.arrayValue ?? []
        let credits = rawAuthors.compactMap { value -> CreditDisplay? in
            if let object = value.objectValue {
                guard let name = object["name"]?.displayString, !name.isEmpty else { return nil }
                let source = object["source"]?.displayString ?? bookAuthorSourceFallback(detail)
                let personId = object["person_id"]?.displayString ?? object["id"]?.displayString
                let ref = bookAuthorRef(source: source, personId: personId ?? name)
                return CreditDisplay(name: name, subtitle: "Author", imageUrl: bookAuthorImageURL(object), personRef: ref)
            }
            guard let name = value.displayString, !name.isEmpty else { return nil }
            return CreditDisplay(
                name: name,
                subtitle: "Author",
                imageUrl: nil,
                personRef: bookAuthorRef(source: bookAuthorSourceFallback(detail), personId: name)
            )
        }
        return credits.isEmpty ? authors(detail).map {
            CreditDisplay(
                name: $0,
                subtitle: "Author",
                imageUrl: nil,
                personRef: bookAuthorRef(source: bookAuthorSourceFallback(detail), personId: $0)
            )
        } : credits
    }

    private func bookAuthorSourceFallback(_ detail: MediaDetail) -> String? {
        ["hardcover", "openlibrary"].contains(detail.ref.source) ? detail.ref.source : nil
    }

    private func bookAuthorRef(source: String?, personId: String?) -> PersonRef? {
        guard let source, let personId, !source.isEmpty, !personId.isEmpty else { return nil }
        return PersonRef(source: source, id: personId)
    }

    private func bookAuthorImageURL(_ object: [String: JSONValue]) -> String? {
        object["image_url"]?.displayString
            ?? object["image"]?.displayString
            ?? object["profile_url"]?.displayString
            ?? object["cached_image"]?.displayString
    }

    private func releaseDate(_ detail: MediaDetail) -> String? {
        detail.releaseDate
            ?? detailString(detail, "release_date")
            ?? detailString(detail, "first_air_date")
            ?? detailString(detail, "start_date")
            ?? detailString(detail, "publish_date")
            ?? detailString(detail, "published_date")
    }

    private func formattedReleaseDate(_ detail: MediaDetail) -> String? {
        formattedDate(releaseDate(detail))
    }

    private func formattedDate(_ raw: String?) -> String? {
        guard let raw else { return nil }
        return Self.longDateFormatter.string(from: raw) ?? raw
    }

    private func moneyString(_ detail: MediaDetail, _ key: String) -> String? {
        guard let value = detail.details?[key]?.numberValue, value > 0 else { return detailString(detail, key) }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.maximumFractionDigits = 0
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: value))
    }

    private func timeToBeatString(_ detail: MediaDetail) -> String? {
        guard let object = detail.details?["time_to_beat"]?.objectValue else { return detailString(detail, "time_to_beat") }
        let keys = [
            ("normally", "Main"),
            ("hastily", "Rush"),
            ("completely", "Complete"),
        ]
        let parts = keys.compactMap { key, label -> String? in
            guard let value = object[key]?.numberValue, value > 0 else { return nil }
            return "\(label) \(Int(value / 3600))h"
        }
        return parts.joinedOrNil
    }

    private func lastIssueString(_ detail: MediaDetail) -> String? {
        let name = detailString(detail, "last_issue_name")
        let number = detailString(detail, "last_issue_number")
        return [name, number.map { "#\($0)" }].compactMap { $0 }.joined(separator: " ").nilIfEmpty
    }

    private static let longDateFormatter: LongDateFormatter = LongDateFormatter()

    private func detailString(_ detail: MediaDetail, _ key: String) -> String? {
        detail.details?[key]?.displayString
    }

    private func detailArray(_ detail: MediaDetail, _ key: String) -> [String] {
        detail.details?[key]?.displayStrings ?? []
    }

    private func relatedSections(_ detail: MediaDetail) -> [RelatedMediaSection] {
        let sections: [RelatedMediaSection]
        if let relatedSections = detail.relatedSections, !relatedSections.isEmpty {
            sections = relatedSections
        } else if let related = detail.related {
            sections = related.compactMap { key, value in
                guard key != "seasons", let values = value.arrayValue else { return nil }
                let items = values.compactMap { rawRelatedSummary($0, parent: detail) }
                guard !items.isEmpty else { return nil }
                let isCollection = detail.ref.mediaType == "movie" && key != "recommendations"
                let id = isCollection ? "collection" : key
                let title = isCollection ? "Collection" : key.replacingOccurrences(of: "_", with: " ").capitalized
                return RelatedMediaSection(id: id, title: title, items: items)
            }
        } else {
            return []
        }
        let normalized: [RelatedMediaSection] = sections.compactMap { section -> RelatedMediaSection? in
            if section.id == "all_related" {
                return nil
            }
            return section
        }
        return normalized.sorted { lhs, rhs in
            if lhs.id == "collection", rhs.id != "collection" { return true }
            if rhs.id == "collection", lhs.id != "collection" { return false }
            return false
        }
    }

    private func rawRelatedSummary(_ value: JSONValue, parent: MediaDetail) -> MediaSummary? {
        guard let object = value.objectValue else { return nil }
        let source = object["source"]?.displayString ?? parent.ref.source
        let mediaType = object["media_type"]?.displayString ?? parent.ref.mediaType
        guard let mediaId = object["media_id"]?.displayString ?? object["id"]?.displayString,
              let title = object["title"]?.displayString ?? object["name"]?.displayString else { return nil }
        return MediaSummary(
            ref: MediaRef(
                itemId: nil,
                source: source,
                mediaType: mediaType,
                mediaId: mediaId,
                seasonNumber: object["season_number"]?.intValue,
                episodeNumber: object["episode_number"]?.intValue
            ),
            title: title,
            preferredTitle: object["display_title"]?.displayString,
            relation: object["relation"]?.displayString,
            subtitle: object["year"]?.displayString,
            overview: object["overview"]?.displayString,
            imageUrl: object["image_url"]?.displayString ?? object["image"]?.displayString,
            posterUrl: object["poster_url"]?.displayString,
            customPosterUrl: object["custom_poster_url"]?.displayString,
            posterOrientation: PosterOrientation(rawValue: object["poster_orientation"]?.displayString ?? "") ?? .unknown,
            posterAccentColor: object["poster_accent_color"]?.displayString,
            releaseDate: object["release_date"]?.displayString ?? object["first_air_date"]?.displayString,
            defaultSource: source,
            userState: nil
        )
    }
}

private enum MediaDetailLayout {
    static let heroPosterWidth: CGFloat = 191
    static let episodeHeroHeight: CGFloat = 520
    static let episodeAccessibilityArtworkHeight: CGFloat = 280
    static let heroPosterTopOffset: CGFloat = 108
    static let backdropTopSpacing: CGFloat = 137.5
    /// How much further down a backdrop page's poster and title sit, so most of the backdrop shows above them.
    static let backdropHeroDrop: CGFloat = 22
    static let genrePillHeight: CGFloat = 31
    static let ratingBadgeSize: CGFloat = 24
    static let ratingPillVerticalPadding: CGFloat = 6
    static var ratingPillHeight: CGFloat { ratingBadgeSize + ratingPillVerticalPadding * 2 }
    static let recommendationPosterSize = CGSize(width: 100, height: 150)
    static let seasonPosterSize = CGSize(width: 90, height: 135)
}

enum SpinePalette {
    static let pageBackground = Color(red: 0.07, green: 0.07, blue: 0.065)
}

struct SpinePageBackground: View {
    var body: some View {
        SpinePalette.pageBackground
            .ignoresSafeArea()
    }
}

struct CircleIconButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .bold))
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .contentShape(.circle)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}

func bookGameCopy(for mediaType: String) -> (currently: String, finished: String, stopped: String) {
    switch mediaType {
    case "book", "manga", "comic":
        return ("Currently Reading", "Finished Reading", "Stopped Reading")
    case "music":
        return ("Start Listening", "Mark Listened", "Stopped")
    default:
        return ("Currently Playing", "Finished Playing", "Stopped Playing")
    }
}

/// Only books open this sheet: games use GameActionSheet, so the non-book branch is unreachable today.
private struct BookGameActionSheet: View {
    /// What the book list showed when a choice was made, kept while the sheet slides away (see GameActionSheet).
    private struct Snapshot {
        let status: String?
        let bookState: BookTrackingState?
    }

    @State private var isRemoveConfirmationPresented = false
    @State private var isDropConfirmationPresented = false
    @State private var committed: Snapshot?

    let mediaType: String
    let status: String?
    let bookState: BookTrackingState?
    let onAction: (MediaDetailQuickAction) -> Void
    let onRemove: () -> Void
    let onUpdateProgress: () -> Void
    /// Keep Reading and Reread on a Read manga or comic (MC-200).
    let onReadingAction: (String) -> Void
    let onLog: () -> Void

    private var shown: Snapshot { committed ?? Snapshot(status: status, bookState: bookState) }

    private var isSeries: Bool {
        ["manga", "comic"].contains(mediaType)
    }

    /// "book", "manga" or "comic".
    private var noun: String {
        mediaType
    }

    private var isInProgress: Bool {
        status == "In progress"
    }

    @ViewBuilder
    var body: some View {
        if mediaType == "book" || isSeries {
            bookActions
        } else {
            let copy = bookGameCopy(for: mediaType)
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    if mediaType == "music" && isInProgress {
                        actionButton(title: "Pause", systemName: "pause.fill", action: .paused)
                    } else if isInProgress {
                        progressButton
                    } else {
                        actionButton(
                            title: mediaType == "music" && (status == "Paused" || status == "Dropped") ? "Resume Listening" : copy.currently,
                            systemName: "play.fill",
                            action: .currently
                        )
                    }
                    actionButton(title: copy.finished, systemName: "checkmark", action: .finished)
                    actionButton(title: copy.stopped, systemName: "xmark", action: .stopped)
                    logButton
                }
                .padding(.horizontal, 16)
                .padding(.top, 36)

                if mediaType == "music" {
                    HStack(spacing: 12) {
                        Button {
                            onAction(.planning)
                        } label: {
                            Label(status == "Planning" ? "Planning" : "Add to Planning", systemImage: "bookmark")
                        }
                        .disabled(status == "Planning")

                        if status != nil {
                            Button(role: .destructive) {
                                isRemoveConfirmationPresented = true
                            } label: {
                                Label("Remove Tracking", systemImage: "trash")
                            }
                        }
                    }
                    .font(.system(size: 13, weight: .bold))
                    .buttonStyle(.bordered)
                    .tint(.white.opacity(0.82))
                    .padding(.horizontal, 16)
                }
            }
            .presentationBackground(.regularMaterial)
            .presentationDetents([.height(mediaType == "music" ? 292 : 224)])
            .presentationDragIndicator(.visible)
            .confirmationDialog("Remove album tracking?", isPresented: $isRemoveConfirmationPresented, titleVisibility: .visible) {
                Button("Remove Tracking", role: .destructive, action: onRemove)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Diary logs are kept.")
            }
        }
    }

    /// The same list as the game sheet, sized to its rows: what you can do, the current status ticked, the shelf under
    /// the title, and a line under the list when Planning or Remove from Library can't be used.
    private var bookActions: some View {
        let menu = ReadingMenu(mediaType: mediaType, status: shown.status, book: shown.bookState)
        return NavigationStack {
            List {
                Section {
                    ForEach(menu.rows) { row in
                        Button { perform(row.command) } label: {
                            HStack {
                                Label(row.title, systemImage: row.systemImage)
                                if row.isSelected {
                                    Spacer()
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .accessibilityLabel("Current")
                                }
                            }
                        }
                        .disabled(row.isSelected)
                    }
                } footer: {
                    if !menu.offersRemoval { notesFooter(menu.notes) }
                }
                if menu.offersRemoval {
                    Section {
                        Button("Remove from Library", systemImage: "trash", role: .destructive) {
                            isRemoveConfirmationPresented = true
                        }
                    } footer: {
                        notesFooter(menu.notes)
                    }
                }
            }
            .fitsSheetToContent()
            .navigationTitle("Track this \(noun)")
            .navigationSubtitle(menu.shelf)
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
        .confirmationDialog("Drop this \(noun)?", isPresented: $isDropConfirmationPresented, titleVisibility: .visible) {
            Button("Drop", role: .destructive) {
                commit { onAction(.stopped) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your progress stays in your reading history.")
        }
        .confirmationDialog("Remove from Library?", isPresented: $isRemoveConfirmationPresented, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                commit(onRemove)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Custom lists are kept.")
        }
    }

    @ViewBuilder
    private func notesFooter(_ notes: [String]) -> some View {
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(notes, id: \.self) { Text($0) }
            }
        }
    }

    private func commit(_ choice: () -> Void) {
        guard committed == nil else { return }
        committed = Snapshot(status: status, bookState: bookState)
        choice()
    }

    private func perform(_ command: ReadingMenu.Row.Command) {
        switch command {
        case .planning: commit { onAction(.planning) }
        case .reading, .resume: commit { onAction(.currently) }
        case .keepReading: commit { onReadingAction("keep_reading") }
        case .reread: commit { onReadingAction("reread") }
        case .paused: commit { onAction(.paused) }
        case .dropped(asks: true): isDropConfirmationPresented = true
        case .dropped(asks: false): commit { onAction(.stopped) }
        case .log: commit(onLog)
        case .updateProgress: commit(onUpdateProgress)
        }
    }

    private func actionButton(title: String, systemName: String, action: MediaDetailQuickAction) -> some View {
        Button {
            onAction(action)
        } label: {
            actionLabel(title: title, systemName: systemName)
        }
        .buttonStyle(.plain)
    }

    private var progressButton: some View {
        Button(action: onUpdateProgress) {
            actionLabel(title: "Update Progress", systemName: "slider.horizontal.3")
        }
        .buttonStyle(.plain)
    }

    private var logButton: some View {
        Button(action: onLog) {
            actionLabel(title: mediaType == "music" ? "Log Album" : "Log", systemName: "square.and.pencil")
        }
        .buttonStyle(.plain)
    }

    private func actionLabel(title: String, systemName: String) -> some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.white.opacity(0.055))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(.white.opacity(0.13), lineWidth: 1.25)
                    }
                Image(systemName: systemName)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
            }
            .frame(height: 86)
            .shadow(color: .black.opacity(0.18), radius: 10, y: 6)

            Text(title)
                .font(.system(size: 14, weight: .heavy))
                .foregroundStyle(.white.opacity(0.92))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .frame(height: 36, alignment: .top)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct EpisodeDetailLoadingView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RoundedRectangle(cornerRadius: 0)
                .fill(.white.opacity(0.08))
                .frame(height: 330)

            VStack(alignment: .leading, spacing: 10) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(.white.opacity(0.1))
                    .frame(width: 74, height: 12)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.white.opacity(0.12))
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.white.opacity(0.08))
                    .frame(width: 210, height: 16)
                HStack(spacing: 10) {
                    Capsule().fill(.white.opacity(0.1)).frame(width: 112, height: 38)
                    Spacer()
                    ForEach(0 ..< 3, id: \.self) { _ in
                        Circle().fill(.white.opacity(0.1)).frame(width: 42, height: 42)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .redacted(reason: .placeholder)
        .accessibilityLabel("Loading episode details")
        .frame(maxWidth: .infinity, minHeight: 520, alignment: .top)
    }
}

private struct EpisodeHeroArtwork: View {
    let urlString: String?
    let title: String
    /// Where the still starts, from the frame's top, when a strip could be grown from its own top (`TopStripLoader`):
    /// under the status bar, the strip above it. A busy top gets no strip and the still fills the frame as it always has.
    var pictureTop: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                placeholder

                if let urlString, let url = URL(string: urlString) {
                    let pictureSize = CGSize(width: proxy.size.width, height: max(0, proxy.size.height - pictureTop))
                    TopStripLoader(request: TopStrip.request(url: url, size: pictureSize)) { result in
                        switch result {
                        case .loading:
                            Color.clear
                        case let .strip(image):
                            TopStripImage(image: image, pictureTop: pictureTop, size: proxy.size)
                        case .none:
                            SpineAsyncImage(url: url) { phase in
                                if case let .success(image) = phase {
                                    image
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: proxy.size.width, height: proxy.size.height)
                                        .clipped()
                                }
                            }
                        }
                    }
                }

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.5), location: 0),
                        .init(color: .black.opacity(0.12), location: 0.3),
                        .init(color: .clear, location: 0.48),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.25),
                        .init(color: .black.opacity(0.2), location: 0.5),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                LinearGradient(
                    colors: [.black.opacity(0.28), .clear, .black.opacity(0.08)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            // Fades out to the title's color behind the page.
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0.5),
                        .init(color: .white.opacity(0.35), location: 0.72),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Episode still for \(title)")
    }

    private var placeholder: some View {
        let theme = MediaTypeTheme.theme(for: "episode")
        return LinearGradient(
            colors: theme.gradientColors.map { $0.opacity(0.52) } + [SpinePalette.pageBackground],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

private struct IMDbExternalLinkPill: View {
    let destination: URL

    var body: some View {
        Link(destination: destination) {
            HStack(spacing: 6) {
                Image("RatingIMDb")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                    .clipShape(Circle())
                Text("IMDb")
                    .font(.caption.weight(.heavy))
                Image(systemName: "arrow.up.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, MediaDetailLayout.ratingPillVerticalPadding)
            .background(.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("View this episode on IMDb")
    }
}

struct HeroArtwork: View {
    /// How a poster or cover is blurred when there's no backdrop. List headers without one blur a cover the same way.
    enum PosterFallback {
        static let blurRadius: CGFloat = 30
        static let scale: CGFloat = 1.28
        static let saturation: Double = 1.18
    }

    private let artworkURL: URL?
    private let usesPosterFallback: Bool
    private let accentColor: Color
    /// Fades out to whatever is behind it instead of into the page's near-black, so a title's color can continue
    /// below the hero.
    private let fadesToTransparent: Bool

    init(detail: MediaDetail) {
        artworkURL = URL(string: detail.displayBackdropURL ?? detail.displayPosterURL ?? "")
        usesPosterFallback = detail.displayBackdropURL == nil && detail.displayPosterURL != nil
        accentColor = Color(hex: detail.posterAccentColor) ?? SpinePalette.pageBackground
        fadesToTransparent = true
    }

    init(artworkURL: URL?, accentColor: Color = SpinePalette.pageBackground) {
        self.artworkURL = artworkURL
        usesPosterFallback = artworkURL != nil
        self.accentColor = accentColor
        fadesToTransparent = false
    }

    @ViewBuilder
    var body: some View {
        if fadesToTransparent {
            // The same curve as the near-black fade below, as opacity.
            layers.mask {
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0.48),
                        .init(color: .white.opacity(0.88), location: 0.62),
                        .init(color: .white.opacity(0.55), location: 0.78),
                        .init(color: .white.opacity(0.18), location: 0.9),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        } else {
            layers
        }
    }

    private var layers: some View {
        ZStack {
            SpinePalette.pageBackground

            GeometryReader { proxy in
                SpineAsyncImage(url: artworkURL) { phase in
                    switch phase {
                    case let .success(image):
                        image
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                    default:
                        accentColor
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    }
                }
                .blur(radius: blurRadius, opaque: true)
                .scaleEffect(scale)
                .brightness(0.02)
                .saturation(usesPosterFallback ? PosterFallback.saturation : 1.34)
                .frame(width: proxy.size.width, height: proxy.size.height)
            }

            accentColor
                .opacity(0.07)
                .blendMode(.softLight)

            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.22), location: 0),
                    .init(color: .black.opacity(0.08), location: 0.14),
                    .init(color: .clear, location: 0.38),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            if !fadesToTransparent {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.48),
                        .init(color: SpinePalette.pageBackground.opacity(0.12), location: 0.62),
                        .init(color: SpinePalette.pageBackground.opacity(0.45), location: 0.78),
                        .init(color: SpinePalette.pageBackground.opacity(0.82), location: 0.9),
                        .init(color: SpinePalette.pageBackground, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }

            RadialGradient(
                colors: [.clear, .black.opacity(0.1)],
                center: .center,
                startRadius: 60,
                endRadius: 360
            )
            .blendMode(.multiply)
        }
        .clipped()
    }

    private var blurRadius: CGFloat {
        usesPosterFallback ? PosterFallback.blurRadius : 22
    }

    private var scale: CGFloat {
        usesPosterFallback ? PosterFallback.scale : 1.2
    }

}

/// The media page's backdrop strip, 3:2. With a strip grown from its own top (`TopStripLoader`), the picture starts
/// `pictureTop` down the frame, under the status bar, and still ends at the frame's bottom: it is cropped wider than
/// 3:2 to fit, so no more of it goes under the poster than before. A busy top gets no strip, and the picture fills the
/// frame as it always has. Either way the status bar's shade sits over the whole frame and the picture fades out over
/// its own lower part, into a melt of its own colors that runs on below the frame (`BackdropMelt`).
struct BackdropArtwork: View {
    let urlString: String
    var pictureTop: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let pictureHeight = max(0, proxy.size.height - pictureTop)
            TopStripLoader(
                request: TopStrip.request(url: URL(string: urlString), size: CGSize(width: width, height: pictureHeight))
            ) { result in
                switch result {
                case .loading:
                    Color.clear
                case let .strip(image):
                    layers(top: pictureTop, pictureHeight: pictureHeight) {
                        TopStripImage(image: image, pictureTop: pictureTop, size: proxy.size)
                    }
                case .none:
                    layers(top: 0, pictureHeight: proxy.size.height) {
                        SpineAsyncImage(url: URL(string: urlString)) { phase in
                            switch phase {
                            case let .success(image):
                                image
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: width, height: proxy.size.height)
                                    .clipped()
                            default:
                                Color.clear
                            }
                        }
                        .frame(width: width, height: proxy.size.height)
                    }
                }
            }
        }
    }

    /// The picture, the status bar's shade over the whole frame, and the picture fading out over its own lower part into
    /// its melt, the picture starting `top` down the frame and `pictureHeight` tall.
    private func layers<Picture: View>(
        top: CGFloat,
        pictureHeight: CGFloat,
        @ViewBuilder picture: () -> Picture
    ) -> some View {
        ZStack(alignment: .top) {
            picture()

            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.42), location: 0),
                    .init(color: .black.opacity(0.18), location: 0.36),
                    .init(color: .clear, location: 0.72),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                Color.white
                    .frame(height: top)
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0),
                        .init(color: .white, location: 0.52),
                        .init(color: .white.opacity(0.35), location: 0.78),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: pictureHeight)
            }
        }
        .background(alignment: .top) {
            BackdropMelt(url: URL(string: urlString), pictureHeight: pictureHeight)
                .offset(y: top + pictureHeight * BackdropMeltProcessor.start)
        }
    }
}

/// A section's heading, on a title's page and on Profile.
struct SectionLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .font(HomePlastinate.Display.font(size: 12, weight: HomePlastinate.Text.friendsWeight))
            .tracking(-0.2)
            .foregroundStyle(.white.opacity(0.58))
    }
}

struct RatingChip: Hashable {
    static let loadingID = "external-rating-loading"

    let source: String
    let value: String
    let assetName: String?
    let providerName: String
    let destination: URL?
    let voteCount: Int?
    let voteCountLabel: String?
    let isAttributionOnly: Bool
    let isLoading: Bool

    init(
        source: String,
        value: String,
        assetName: String?,
        providerName: String? = nil,
        destination: URL? = nil,
        voteCount: Int? = nil,
        voteCountLabel: String? = nil,
        isAttributionOnly: Bool = false,
        isLoading: Bool = false
    ) {
        self.source = source
        self.value = value
        self.assetName = assetName
        self.providerName = providerName ?? source
        self.destination = destination
        self.voteCount = voteCount
        self.voteCountLabel = voteCountLabel
        self.isAttributionOnly = isAttributionOnly
        self.isLoading = isLoading
    }

    var id: String {
        isLoading ? Self.loadingID : "rating:\(providerName.lowercased())"
    }

    var accessibilityLabel: String {
        var components = [
            isAttributionOnly ? "\(providerName) \(value)" : "\(providerName) rating \(value)"
        ]
        if let voteCount, voteCount > 0 {
            components.append("\(voteCount.formatted()) \(voteCountLabel ?? "votes")")
        }
        return components.joined(separator: ", ")
    }
}

private struct RatingChipRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let chips: [RatingChip]
    let stacked: Bool
    /// Streaming services shown as logo pills at the right end of the rows (ST-200).
    var streaming: WhereToWatch?

    private var chipIDs: [String] {
        chips.map(\.id)
    }

    private var streamingProviders: [WhereToWatchProvider] {
        streaming?.providers ?? []
    }

    private var chipTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96))
    }

    var body: some View {
        if !chips.isEmpty || !streamingProviders.isEmpty {
            if stacked {
                // Next to the poster there's room for one streaming pill per row, from the top.
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(0..<max(chips.count, streamingProviders.count), id: \.self) { row in
                        HStack(spacing: 8) {
                            if row < chips.count {
                                ratingChip(chips[row])
                                    .id(chips[row].id)
                                    .transition(chipTransition)
                            }
                            Spacer(minLength: 0)
                            if row < streamingProviders.count {
                                streamingPill(streamingProviders[row])
                            }
                        }
                    }
                }
                .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: chipIDs)
            } else {
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(chips, id: \.id) { chip in
                                ratingChip(chip)
                                    .transition(chipTransition)
                            }
                        }
                        .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: chipIDs)
                    }
                    ForEach(streamingProviders) { provider in
                        streamingPill(provider)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func streamingPill(_ provider: WhereToWatchProvider) -> some View {
        if let link = streaming?.linkURL {
            Link(destination: link) {
                streamingPillContent(provider)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(provider.accessibilityLabel)
            .accessibilityHint("Opens where to watch in your browser")
        } else {
            streamingPillContent(provider)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(provider.accessibilityLabel)
        }
    }

    /// Only the service's logo, in the rating pills' capsule.
    private func streamingPillContent(_ provider: WhereToWatchProvider) -> some View {
        StreamingProviderLogo(url: provider.logoUrl, name: provider.name, size: MediaDetailLayout.ratingBadgeSize)
            .padding(.horizontal, 9)
            .padding(.vertical, MediaDetailLayout.ratingPillVerticalPadding)
            .background(.white.opacity(0.12), in: Capsule())
    }

    @ViewBuilder
    private func ratingChip(_ chip: RatingChip) -> some View {
        if chip.isLoading {
            ExternalRatingLoadingChip()
        } else if let destination = chip.destination {
            Link(destination: destination) {
                ratingChipContent(chip)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(chip.accessibilityLabel)
            .accessibilityHint("Opens the \(chip.providerName) media page")
        } else {
            ratingChipContent(chip)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(chip.accessibilityLabel)
        }
    }

    private func ratingChipContent(_ chip: RatingChip) -> some View {
        HStack(spacing: 6) {
            RatingSourceBadge(chip: chip)
            VStack(alignment: .leading, spacing: 1) {
                Text(chip.value)
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(.white)
                if let voteCount = chip.voteCount, voteCount > 0 {
                    Text("\(voteCount.formatted(.number.notation(.compactName))) \(chip.voteCountLabel ?? "votes")")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, MediaDetailLayout.ratingPillVerticalPadding)
        .background(.white.opacity(0.12), in: Capsule())
    }
}

private struct ExternalRatingLoadingChip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(.white.opacity(isPulsing ? 0.20 : 0.10))
                .frame(
                    width: MediaDetailLayout.ratingBadgeSize,
                    height: MediaDetailLayout.ratingBadgeSize
                )
            VStack(alignment: .leading, spacing: 4) {
                Capsule()
                    .fill(.white.opacity(isPulsing ? 0.24 : 0.12))
                    .frame(width: 34, height: 8)
                Capsule()
                    .fill(.white.opacity(isPulsing ? 0.16 : 0.08))
                    .frame(width: 48, height: 6)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, MediaDetailLayout.ratingPillVerticalPadding)
        .background(.white.opacity(isPulsing ? 0.09 : 0.05), in: Capsule())
        .overlay {
            Capsule()
                .stroke(.white.opacity(isPulsing ? 0.2 : 0.09), lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("External ratings loading")
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                isPulsing = true
            }
        }
    }
}

private struct RatingSourceBadge: View {
    let chip: RatingChip

    var body: some View {
        if chip.providerName.caseInsensitiveCompare("Google Books") == .orderedSame {
            Text("Google Books")
                .font(.system(size: 10, weight: .heavy))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
        } else {
            Group {
                if let assetName = chip.assetName {
                    ratingLogo(assetName: assetName)
                } else {
                    Text(chip.source)
                        .font(.system(size: 10, weight: .black))
                        .foregroundStyle(.black)
                }
            }
            .frame(width: MediaDetailLayout.ratingBadgeSize, height: MediaDetailLayout.ratingBadgeSize)
            .background(["RatingMAL", "RatingAniList", "RatingMetacritic", "RatingSteam", "RatingGoodreads"].contains(chip.assetName) ? .clear : .white, in: Circle())
            .clipShape(Circle())
        }
    }

    @ViewBuilder
    private func ratingLogo(assetName: String) -> some View {
        switch assetName {
        case "RatingIMDb":
            Image(assetName)
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)
                .scaleEffect(1.15)
                .frame(width: 24, height: 24)
                .clipped()
        case "RatingLetterboxd":
            Image(assetName)
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)
                .scaleEffect(1.1)
                .frame(width: 24, height: 24)
                .clipped()
        case "RatingMAL", "RatingAniList", "RatingGoodreads":
            Image(assetName)
                .resizable()
                .scaledToFill()
                .frame(width: 24, height: 24)
                .clipped()
        case "RatingMetacritic", "RatingSteam":
            Image(assetName)
                .resizable()
                .scaledToFill()
                .frame(width: 24, height: 24)
                .clipped()
        case "RatingRottenTomatoesCertifiedFresh":
            Image(assetName)
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)
                .scaleEffect(1.045)
                .frame(width: 24, height: 24)
                .clipped()
        case "RatingHardcover":
            Image(assetName)
                .resizable()
                .scaledToFill()
                .frame(width: 24, height: 24)
                .offset(y: 3)
                .clipped()
        case "RatingIGDB":
            Image(assetName)
                .resizable()
                .scaledToFill()
                .frame(width: 24, height: 24)
                .scaleEffect(1.55)
                .frame(width: 24, height: 24)
                .clipped()
        default:
            Image(assetName)
                .resizable()
                .scaledToFit()
                .padding(3)
        }
    }
}

private struct BookReadingHistorySection: View {
    @State private var pendingDeleteJourney: BookJourneyState?
    @State private var isUndatedDeletePresented = false

    let book: BookTrackingState
    let isSaving: Bool
    let onEdit: (BookJourneyState) -> Void
    let onDelete: (BookJourneyState) -> Void
    let onDeleteUndated: () -> Void
    let onOpenDiary: (Int) -> Void

    var body: some View {
        if !dnfJourneys.isEmpty || book.undatedRead != nil {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionLabel(title: "Reading history")
                    Spacer()
                    if book.lifetimeReadCount > 0 {
                        Text("\(book.lifetimeReadCount) lifetime read\(book.lifetimeReadCount == 1 ? "" : "s")")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.52))
                    }
                }

                ForEach(dnfJourneys) { journey in
                    historyRow(journey)
                }

                if book.undatedRead != nil {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Completed")
                                .font(.subheadline.weight(.bold))
                            Text("Date unknown")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            isUndatedDeletePresented = true
                        } label: {
                            Image(systemName: "trash")
                        }
                        .disabled(isSaving)
                        .accessibilityLabel("Delete undated read")
                    }
                    .padding(12)
                    .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .confirmationDialog("Delete this read?", isPresented: Binding(
                get: { pendingDeleteJourney != nil },
                set: { if !$0 { pendingDeleteJourney = nil } }
            ), titleVisibility: .visible) {
                Button("Delete Read", role: .destructive) {
                    if let journey = pendingDeleteJourney { onDelete(journey) }
                    pendingDeleteJourney = nil
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(pendingDeleteJourney?.status == "Completed"
                    ? "This read will be removed."
                    : "This dropped read and its progress will be removed.")
            }
            .confirmationDialog("Delete the undated read?", isPresented: $isUndatedDeletePresented, titleVisibility: .visible) {
                Button("Delete Undated Read", role: .destructive, action: onDeleteUndated)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes only the read with no date.")
            }
        }
    }

    /// Closed attempts. A manga's or a comic's also holds finished reads with no log, which only imports make (MC-400).
    private var dnfJourneys: [BookJourneyState] {
        book.readingHistory.filter { $0.status == "Dropped" || ($0.status == "Completed" && $0.completionDiaryEntryId == nil) }
    }

    private func historyRow(_ journey: BookJourneyState) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: journey.status == "Completed" ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(journey.status == "Completed" ? .green : .orange)

            VStack(alignment: .leading, spacing: 4) {
                Text(journey.status == "Completed" ? "Completed" : "Dropped")
                    .font(.subheadline.weight(.bold))
                Text(journeyDateLine(journey))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if let progressText = journey.progress?.detailDisplayText(preferredMode: nil) {
                    Text(progressText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.58))
                }
            }

            Spacer()

            Menu {
                Button {
                    onEdit(journey)
                } label: {
                    Label("Edit Dates", systemImage: "calendar")
                }
                if let entryId = journey.completionDiaryEntryId {
                    Button {
                        onOpenDiary(entryId)
                    } label: {
                        Label("Open Log", systemImage: "square.and.pencil")
                    }
                } else {
                    Button(role: .destructive) {
                        pendingDeleteJourney = journey
                    } label: {
                        Label("Delete Read", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
            }
            .disabled(isSaving)
            .accessibilityLabel("Reading history actions")
        }
        .padding(12)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
    }

    private func journeyDateLine(_ journey: BookJourneyState) -> String {
        switch (journey.startDate, journey.endDate) {
        case let (start?, end?): "\(start.shortDateLabel) – \(end.shortDateLabel)"
        case let (start?, nil): "Started \(start.shortDateLabel)"
        case let (nil, end?): "Ended \(end.shortDateLabel)"
        case (nil, nil): "Dates unknown"
        }
    }
}

private struct BookJourneyDateEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var includesStartDate: Bool
    @State private var includesEndDate: Bool
    @State private var startDate: Date
    @State private var endDate: Date

    let journey: BookJourneyState
    let isSaving: Bool
    let errorMessage: String?
    let onSave: (Date?, Date?) async -> Bool

    init(
        journey: BookJourneyState,
        isSaving: Bool,
        errorMessage: String?,
        onSave: @escaping (Date?, Date?) async -> Bool
    ) {
        self.journey = journey
        self.isSaving = isSaving
        self.errorMessage = errorMessage
        self.onSave = onSave
        let parsedStart = CalendarDateCodec.date(from: journey.startDate)
        let parsedEnd = CalendarDateCodec.date(from: journey.endDate)
        _includesStartDate = State(initialValue: parsedStart != nil)
        _includesEndDate = State(initialValue: parsedEnd != nil)
        _startDate = State(initialValue: parsedStart ?? parsedEnd ?? Date())
        _endDate = State(initialValue: parsedEnd ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Toggle("Started on", isOn: $includesStartDate)
                if includesStartDate {
                    DatePicker("Start date", selection: $startDate, in: ...Date(), displayedComponents: .date)
                }
                Toggle("Ended on", isOn: $includesEndDate)
                if includesEndDate {
                    DatePicker("End date", selection: $endDate, in: ...Date(), displayedComponents: .date)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.red)
                }
            }
            .navigationTitle("Edit Reading Dates")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            _ = await onSave(
                                includesStartDate ? startDate : nil,
                                includesEndDate ? endDate : nil
                            )
                        }
                    }
                    .disabled(isSaving)
                }
            }
        }
    }
}

struct TrackingSummarySection: View {
    let detail: MediaDetail
    let state: UserMediaState?
    let onOpenDiaryEntry: () -> Void
    let onUpdateProgress: () -> Void
    /// The show page's Up next tick (TV-100, TV-105).
    var onTickUpNext: ((TVEpisodePointer) -> Void)?
    /// Opens the Up next episode's page. Nil when episodes have no pages, as an anime's don't (AN-101).
    var onOpenUpNext: ((TVEpisodePointer) -> Void)?
    /// Touch and hold on an anime page's Up next row (TV-108).
    var onMarkUpToNext: ((TVEpisodePointer) -> Void)?
    /// Opens the title after this one (AN-500).
    var onOpenNextTitle: ((AnimeNextTitle) -> Void)?
    /// What you did on this title today, from your Activity rows (`HomeTodayStore`): the bar lights it.
    var today: TodayPart? = nil
    /// Your profile picture, beside "You".
    var avatarURL: String? = nil

    /// Where the title stood when today's part last changed, so progress made on this page lights up at once.
    @State private var baseline: Double?
    /// The poster's colors when the server sent none, counted on this phone.
    @State private var countedSwatches: [PosterSwatch]?
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if hasState {
            // No section label: "You" on the card says whose it is.
            TrackingCard(
                model: card,
                palette: meterPalette,
                avatarURL: avatarURL,
                onOpenDiary: card.opensDiary ? onOpenDiaryEntry : nil,
                onUpdateProgress: onUpdateProgress,
                upNext: upNextRow,
                nextTitle: state?.anime?.nextTitle,
                onOpenNextTitle: onOpenNextTitle
            )
            .task(id: detail.displayPosterURL) {
                let url = detail.displayPosterURL.flatMap(URL.init(string:))
                countedSwatches = await PosterPaletteStore.homePicture.swatches(server: detail.posterPalette, url: url)
            }
            .onChange(of: current, initial: true) { captureBaseline() }
            .onChange(of: state != nil) { captureBaseline() }
            .onChange(of: today) {
                // The server's part now counts what this page did, so only what comes after it is new.
                baseline = current ?? 0
            }
        }
    }

    private var current: Double? { TrackingCardModel.current(detail: detail, state: state) }

    /// Where the title stood when the page first knew your state: nothing yet (0) for a title not started, so the
    /// first episode or page saved here lights up too.
    private func captureBaseline() {
        guard baseline == nil, state != nil else { return }
        baseline = current ?? 0
    }

    private var card: TrackingCardModel {
        TrackingCardModel.make(
            detail: detail,
            state: state,
            preferredMode: ProgressDisplayPreferences.mode(for: detail.ref),
            today: today,
            baseline: baseline
        )
    }

    private var meterPalette: MeterPalette {
        let tint = MeterTint.choose(server: detail.posterPalette, counted: countedSwatches, highContrast: contrast == .increased)
        return FeedMeterColors.palette(ink: .dark, accent: .white, tint: tint)
    }

    /// The Up next row's episode, tick and taps, when the page has one (TV-105, AN-702).
    private var upNextRow: TrackingCard.UpNext? {
        guard let upNext = Self.tvUpNext(detail: detail, state: state), let onTickUpNext else { return nil }
        let row = TVEpisodeRowModel.upNext(upNext)
        return TrackingCard.UpNext(
            pointer: upNext,
            row: row,
            code: detail.ref.isAnime
                ? AnimeTrackingPresentation.episodeCode(upNext.episodeNumber)
                : TVTrackingPresentation.episodeCode(season: upNext.seasonNumber, episode: upNext.episodeNumber),
            trailing: TVEpisodeTrailing.resolve(
                row.tv,
                isWatched: state?.tvPending.episodes[upNext.coordinate] == true
            ),
            onTick: { onTickUpNext(upNext) },
            onMarkUpTo: detail.ref.isAnime ? onMarkUpToNext.map { mark in { mark(upNext) } } : nil,
            onSelect: onOpenUpNext.map { open in { open(upNext) } }
        )
    }

    private var status: String? { Self.status(detail: detail, state: state) }
    private var hasState: Bool {
        status != nil || stars != nil || !lines.isEmpty || Self.tvUpNext(detail: detail, state: state) != nil
            || state?.anime?.nextTitle != nil
    }

    /// The show page's or an anime page's next episode to watch, once it is in the library (TV-105, AN-702).
    static func tvUpNext(detail: MediaDetail, state: UserMediaState?) -> TVEpisodePointer? {
        if detail.ref.isAnime, let anime = state?.anime, anime.inLibrary {
            return anime.upNext?.tvPointer
        }
        guard detail.ref.mediaType == "tv", let tv = state?.tv, tv.inLibrary else { return nil }
        return tv.upNext
    }
    private var stars: String? { Self.stars(detail: detail, state: state) }
    static func showsUpdateProgress(ref: MediaRef, status: String?, state: UserMediaState?) -> Bool {
        if ref.mediaType == "game" { return state?.game?.canUpdateProgress == true }
        // A series needs an attempt to update, which an imported On Hold doesn't have: it has Resume (MC-300).
        if ref.isSeries { return state?.book?.hasLiveJourney == true }
        return ["In progress", "Paused"].contains(status) && ref.readsLikeBook
    }

    private var lines: [String] {
        Self.lines(detail: detail, state: state, preferredMode: ProgressDisplayPreferences.mode(for: detail.ref))
    }

    static func lines(
        detail: MediaDetail,
        state: UserMediaState?,
        preferredMode: ProgressUpdateMode?,
        calendar: Calendar = .autoupdatingCurrent
    ) -> [String] {
        var values = progressLines(detail: detail, state: state, preferredMode: preferredMode)
        if let logLine = Self.logLine(state) {
            values.append(logLine)
        }
        if !Self.hasMultipleLogs(state), let consumedAt = state?.diaryConsumedAt {
            values.append("Logged on \(consumedAt.longDateLabel)")
        }
        if detail.ref.mediaType != "movie" {
            if let startDate = state?.displayStartDate {
                let day = detail.ref.isTVFamily || detail.ref.isAnime
                    ? TVTrackingPresentation.startDay(startDate, calendar: calendar)
                    : startDate
                values.append("Started \(day.longDateLabel)")
            }
        }
        return values
    }

    /// Where the title stands, in words: a game's summary, a show's or an anime's rewatch, caught-up or premiere line and
    /// its count, a book's progress. `countSuffix` follows a show's or an anime's count (" watched" in the lines).
    static func progressLines(
        detail: MediaDetail,
        state: UserMediaState?,
        preferredMode: ProgressUpdateMode?,
        countSuffix: String = " watched"
    ) -> [String] {
        let status = Self.status(detail: detail, state: state)
        var values: [String] = []
        if detail.ref.mediaType == "game", let game = state?.game,
           let text = game.currentPlaythrough?.progress.summary, !text.isEmpty {
            values.append(text)
        }
        if detail.ref.isTVFamily, let tv = state?.tv {
            values += tvLines(detail: detail, tv: tv, countSuffix: countSuffix)
        } else if detail.ref.isAnime, let anime = state?.anime {
            values += AnimeTrackingPresentation.pageLines(for: anime, countSuffix: countSuffix)
        } else if detail.ref.mediaType != "game", (status == "In progress" || (detail.ref.readsLikeBook && status == "Paused")),
           detail.ref.mediaType != "movie",
            let progressText = state?.progress?.detailDisplayText(preferredMode: preferredMode) {
            values.append(progressText)
        }
        return values
    }

    static func status(detail: MediaDetail, state: UserMediaState?) -> String? {
        if detail.ref.isTVFamily, let tv = state?.tv {
            return tvStatus(detail: detail, tv: tv, state: state)
        }
        if detail.ref.isAnime, let anime = state?.anime {
            return AnimeTrackingPresentation.pageStatus(for: anime)
        }
        return state?.status ?? (detail.ref.isEpisode && state?.isTracked == true ? "Watched" : nil)
    }

    /// The bold line of a TV page: the show's status, with Watching for In progress (TV-000); a season's "Watched",
    /// "Airing" or "6 of 10" (TV-200); "Watched" for an episode watched in the current pass.
    static func tvStatus(detail: MediaDetail, tv: TVShowState, state: UserMediaState?) -> String? {
        switch detail.ref.mediaType {
        case "season":
            guard let season = tv.season else { return nil }
            if state?.tvIsMarked(season) == true, season.state != .watched, season.state != .airing {
                return season.nextAirDate == nil ? "Watched" : "Airing"
            }
            return TVTrackingPresentation.seasonLabel(for: season)
        case "episode":
            guard let episode = tv.episode else { return state?.isTracked == true ? "Watched" : nil }
            return state?.tvIsWatched(episode) ?? episode.watched ? "Watched" : nil
        default:
            guard tv.inLibrary, let status = tv.status else { return nil }
            return status == "In progress" ? "Watching" : status
        }
    }

    /// The show page's lines: the rewatch, caught-up or premiere line (TV-600, TV-202, TV-700) and progress as a
    /// count of aired regular episodes (TV-104).
    static func tvLines(detail: MediaDetail, tv: TVShowState, countSuffix: String = " watched") -> [String] {
        guard detail.ref.mediaType == "tv", tv.inLibrary else { return [] }
        var lines: [String] = []
        if let rewatch = TVTrackingPresentation.rewatchLine(for: tv) {
            lines.append(rewatch)
        } else if tv.caughtUp {
            lines.append(TVTrackingPresentation.caughtUpLine(for: tv))
        } else if !tv.started, tv.status == "Planning", let card = TVTrackingPresentation.cardLine(for: tv) {
            lines.append(card)
        }
        if tv.started, !tv.finished || tv.rewatch != nil,
           let progress = TVTrackingPresentation.progressText(watched: tv.watchedCount, aired: tv.airedCount) {
            lines.append("\(progress)\(countSuffix)")
        }
        return lines
    }

    static func stars(detail: MediaDetail, state: UserMediaState?) -> String? {
        state?.rating?.starCount
    }

    static func hasMultipleLogs(_ state: UserMediaState?) -> Bool {
        (state?.diaryCount ?? 0) > 1
    }

    static func logLine(_ state: UserMediaState?) -> String? {
        guard hasMultipleLogs(state), let diaryCount = state?.diaryCount else { return nil }
        return "\(diaryCount) logs"
    }
}

struct SynopsisText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String
    @State private var isExpanded = false

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
                isExpanded.toggle()
            }
        } label: {
            synopsisCopy
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded ? "Collapse synopsis" : "Expand synopsis")
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: isExpanded)
    }

    private var synopsisCopy: some View {
        Text(text)
            .font(synopsisFont)
            .foregroundStyle(.white.opacity(0.88))
            .lineSpacing(3)
            .lineLimit(isExpanded ? nil : 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }

    private var synopsisFont: Font {
        .system(size: 15, weight: .medium)
    }
}

struct DetailFactRow: Identifiable {
    let label: String
    var value: String?
    var people: [MediaPersonCredit]
    var companies: [MediaCompanyCredit]
    var destination: URL?

    var id: String { label }
    var isEmpty: Bool { label.isEmpty || (value?.isEmpty != false && people.isEmpty && companies.isEmpty) }
    var symbolName: String {
        Self.symbolNames[label] ?? (!people.isEmpty ? "person" : !companies.isEmpty ? "building.2" : "info.circle")
    }

    private static let symbolNames: [String: String] = [
        "Status": "flag", "Format": "tag", "Physical Format": "book.closed", "Release Type": "opticaldisc",
        "Release Date": "calendar", "First Aired": "calendar", "Aired": "calendar", "Publish Date": "calendar",
        "Year": "calendar", "Last Aired": "calendar.badge.clock", "Broadcast": "antenna.radiowaves.left.and.right",
        "Runtime": "clock", "Time to Beat": "hourglass",
        "Certification": "checkmark.shield", "Age Rating": "checkmark.shield", "Maturity Rating": "checkmark.shield",
        "Box Office": "dollarsign.circle", "Google Books Price": "creditcard",
        "Seasons": "square.stack", "Season": "square.stack",
        "Episodes": "play.rectangle.on.rectangle", "Episode": "play.rectangle", "Production Code": "number",
        "Chapters": "book.pages", "Pages": "book.pages", "Latest Chapter": "bookmark", "Last Issue": "bookmark",
        "Issues": "books.vertical", "Source": "book", "ISBN": "barcode", "Track Count": "music.note.list",
        "Series": "rectangle.stack", "Collection": "rectangle.stack", "Franchise": "rectangle.stack",
        "Genres": "theatermasks", "Themes": "sparkles",
        "Director": "megaphone", "Directors": "megaphone", "Creator": "lightbulb", "Creators": "lightbulb",
        "Author": "person", "Authors": "person.2", "Artist": "music.mic", "Artists": "music.mic",
        "Studios": "building.2", "Companies": "building.2", "Developer": "hammer",
        "Publisher": "building.columns", "Publishers": "building.columns",
        "Country": "globe", "Languages": "character.bubble", "Platforms": "gamecontroller",
    ]

    init(label: String, value: String?, destination: URL? = nil) {
        self.label = label
        self.value = value
        people = []
        companies = []
        self.destination = destination
    }

    init(label: String, people: [MediaPersonCredit]) {
        self.label = label
        value = nil
        self.people = people
        companies = []
        destination = nil
    }

    init(label: String, companies: [MediaCompanyCredit]) {
        self.label = label
        value = nil
        people = []
        self.companies = companies
        destination = nil
    }
}

private struct MediaFactsSection: View {
    let rows: [DetailFactRow]
    let onPersonSelected: (PersonRef) -> Void
    let onCompanySelected: (CompanyRef) -> Void

    var body: some View {
        if !rows.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    DetailFactRowView(
                        row: row,
                        showsDivider: index > 0,
                        onPersonSelected: onPersonSelected,
                        onCompanySelected: onCompanySelected
                    )
                }
            }
            .mediaDetailGroupSurface()
        }
    }
}

struct DetailFactRowView: View {
    private static let iconWidth: CGFloat = 20
    private static let iconSpacing: CGFloat = 10

    let row: DetailFactRow
    let showsDivider: Bool
    let onPersonSelected: (PersonRef) -> Void
    let onCompanySelected: (CompanyRef) -> Void

    var body: some View {
        content
            .overlay(alignment: .top) {
                if showsDivider {
                    MediaDetailRowDivider(
                        leadingInset: MediaDetailGroup.horizontalPadding + Self.iconWidth + Self.iconSpacing
                    )
                }
            }
    }

    /// A row naming one person or company opens it like a settings row; rows with several make each name tappable.
    @ViewBuilder
    private var content: some View {
        if let destination = row.destination {
            Link(destination: destination) {
                layout(trailingSymbol: "arrow.up.right")
            }
            .buttonStyle(MediaDetailRowButtonStyle())
            .accessibilityLabel("\(row.label), \(row.value ?? "")")
            .accessibilityHint("Opens in the system browser")
        } else if row.people.count == 1, let person = row.people.first, let personRef = person.personRef {
            Button {
                onPersonSelected(personRef)
            } label: {
                layout(trailingSymbol: "chevron.right")
            }
            .buttonStyle(MediaDetailRowButtonStyle())
            .accessibilityLabel("\(row.label), \(person.name)")
            .accessibilityHint("Opens person details")
        } else if row.companies.count == 1, let company = row.companies.first {
            Button {
                onCompanySelected(company.ref)
            } label: {
                layout(trailingSymbol: "chevron.right")
            }
            .buttonStyle(MediaDetailRowButtonStyle())
            .accessibilityLabel("\(row.label), \(company.name)")
            .accessibilityHint("Opens company details")
        } else {
            layout(trailingSymbol: nil)
                .accessibilityElement(children: row.people.count > 1 || row.companies.count > 1 ? .contain : .combine)
        }
    }

    /// Sits the value beside its label, wrapping a long one onto more lines against the trailing edge.
    private func layout(trailingSymbol: String?) -> some View {
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                label
                    .fixedSize()
                values
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            if let trailingSymbol {
                Image(systemName: trailingSymbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.26))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, MediaDetailGroup.horizontalPadding)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, minHeight: MediaDetailGroup.rowMinHeight, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var label: some View {
        HStack(spacing: Self.iconSpacing) {
            Image(systemName: row.symbolName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.42))
                .frame(width: Self.iconWidth)
                .accessibilityHidden(true)

            Text(row.label)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var values: some View {
        if !row.people.isEmpty {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(row.people, id: \.self) { person in
                    if row.people.count > 1, let personRef = person.personRef {
                        Button {
                            onPersonSelected(personRef)
                        } label: {
                            linkedValue(person.name)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("View \(person.name)")
                    } else {
                        valueText(person.name)
                    }
                }
            }
        } else if !row.companies.isEmpty {
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(row.companies) { company in
                    if row.companies.count > 1 {
                        Button {
                            onCompanySelected(company.ref)
                        } label: {
                            linkedValue(company.name)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("View \(company.name)")
                    } else {
                        valueText(company.name)
                    }
                }
            }
        } else {
            valueText(row.value ?? "")
        }
    }

    private func linkedValue(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            valueText(text)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.3))
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

    private func valueText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white.opacity(0.92))
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Inset-grouped Liquid Glass card for the credits and details lists, matching the profile menu.
private enum MediaDetailGroup {
    static let cornerRadius: CGFloat = 22
    static let horizontalPadding: CGFloat = 16
    static let rowMinHeight: CGFloat = 48
}

private extension View {
    func mediaDetailGroupSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: MediaDetailGroup.cornerRadius, style: .continuous)

        return self
            .clipShape(shape)
            .glassEffect(.regular, in: shape)
            // The page is always dark; light-mode glass would wash out the white text.
            .environment(\.colorScheme, .dark)
    }
}

private struct MediaDetailRowDivider: View {
    let leadingInset: CGFloat

    var body: some View {
        Rectangle()
            .fill(.white.opacity(0.12))
            .frame(height: 0.5)
            .padding(.leading, leadingInset)
    }
}

/// Fills the whole row while pressed; the group clips it to its rounded corners.
private struct MediaDetailRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MediaDetailRowPressHighlight(configuration: configuration)
    }
}

private struct MediaDetailRowPressHighlight: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let configuration: ButtonStyleConfiguration

    var body: some View {
        configuration.label
            .background {
                Color.white
                    .opacity(configuration.isPressed ? 0.12 : 0)
            }
            .animation(
                configuration.isPressed ? nil : SpineMotion.animation(reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

private struct MusicAlbumTracklistSection: View {
    let release: MusicRepresentativeRelease?
    let albumCredits: [MusicArtistCredit]
    let enrichmentState: MusicEnrichmentState
    let onSelectTrack: (MusicTrack) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: "Tracklist")

            if enrichmentState == .loading {
                LazyVStack(spacing: 0) {
                    ForEach(1...4, id: \.self) { position in
                        MusicAlbumTrackRowLayout(number: "\(position)") {
                            Text("Loading track title")
                                .font(.body)
                        } accessory: {
                            EmptyView()
                        }
                        if position < 4 {
                            MusicAlbumTrackSeparator()
                        }
                    }
                }
                .redacted(reason: .placeholder)
                .foregroundStyle(.white.opacity(0.7))
                .padding(.horizontal, -MusicTracklistMetrics.pageInset)
                .accessibilityHidden(true)
                .accessibilityIdentifier("music.tracklist.loading")
            } else if let release, hasTracks(release) {
                LazyVStack(spacing: 0) {
                    ForEach(release.media, id: \.position) { medium in
                        if release.discCount > 1 || release.media.count > 1 {
                            discHeader(medium)
                        }
                        ForEach(medium.tracks) { track in
                            MusicAlbumTrackRow(
                                track: track,
                                albumCredits: albumCredits,
                                onSelect: { onSelectTrack(track) }
                            )
                            if track.id != medium.tracks.last?.id {
                                MusicAlbumTrackSeparator()
                            }
                        }
                    }
                }
                // Rows run edge to edge, so a pressed row highlights the full width, as in Apple Music.
                .padding(.horizontal, -MusicTracklistMetrics.pageInset)
            } else {
                ContentUnavailableView(
                    "Tracklist unavailable",
                    systemImage: "music.note.list",
                    description: Text("Spine could not resolve a complete album edition.")
                )
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .mediaDetailSurface(cornerRadius: 14)
                .accessibilityIdentifier("music.tracklist.unavailable")
            }
        }
    }

    private func hasTracks(_ release: MusicRepresentativeRelease) -> Bool {
        release.media.contains { !$0.tracks.isEmpty }
    }

    private func discHeader(_ medium: MusicMedium) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Disc \(medium.position)")
                .font(.caption.weight(.semibold))
            if let title = medium.title?.nilIfEmpty {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .foregroundStyle(.white.opacity(0.62))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, MusicTracklistMetrics.margin)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }
}

/// Apple Music's album tracklist, measured from its iOS 26 app: 20 pt margins, the track number centred
/// 31 pt from the screen edge, titles 51 pt in, the trailing control 27 pt in, and 52 pt rows.
private enum MusicTracklistMetrics {
    /// The page's own horizontal padding, which the tracklist cancels to run edge to edge.
    static let pageInset: CGFloat = 14
    static let margin: CGFloat = 20
    static let numberWidth: CGFloat = 22
    static let numberSpacing: CGFloat = 9
    static let rowHeight: CGFloat = 51
}

private struct MusicAlbumTrackRowLayout<Label: View, Accessory: View>: View {
    @ScaledMetric(relativeTo: .body) private var numberWidth = MusicTracklistMetrics.numberWidth
    @ScaledMetric(relativeTo: .body) private var minHeight = MusicTracklistMetrics.rowHeight

    let number: String
    @ViewBuilder let label: Label
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(number)
                .font(.body)
                .foregroundStyle(.white.opacity(0.5))
                // Centred like Apple's; three-digit numbers spill evenly to both sides.
                .fixedSize()
                .frame(width: numberWidth)
                .padding(.trailing, MusicTracklistMetrics.numberSpacing)

            label
                .frame(maxWidth: .infinity, alignment: .leading)

            accessory
                .padding(.leading, 16)
                .padding(.trailing, 7)
        }
        .padding(.vertical, 11)
        .frame(minHeight: minHeight)
        .padding(.horizontal, MusicTracklistMetrics.margin)
    }
}

/// Starts under the titles and stops at the right margin, like Apple Music's.
private struct MusicAlbumTrackSeparator: View {
    @ScaledMetric(relativeTo: .body) private var numberWidth = MusicTracklistMetrics.numberWidth

    var body: some View {
        Rectangle()
            .fill(.white.opacity(0.13))
            .frame(height: 1)
            .padding(.leading, MusicTracklistMetrics.margin + numberWidth + MusicTracklistMetrics.numberSpacing)
            .padding(.trailing, MusicTracklistMetrics.margin)
    }
}

private struct MusicAlbumTrackRow: View {
    let track: MusicTrack
    let albumCredits: [MusicArtistCredit]
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            MusicAlbumTrackRowLayout(number: track.number) {
                VStack(alignment: .leading, spacing: 1) {
                    title
                        .font(.body)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    if let artist = MusicAlbumPresentation.differingArtistCredit(
                        track: track,
                        albumCredits: albumCredits
                    ) {
                        Text(artist)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
            } accessory: {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.45))
                    // Apple's "•••" is 15 pt wide; the chevron sits centred where it would.
                    .frame(width: 15)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(MediaDetailRowButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MusicAlbumPresentation.trackAccessibilityLabel(track: track, albumCredits: albumCredits))
        .accessibilityHint("Opens song details")
        .accessibilityIdentifier("music.track.\(track.recording.recordingMbid)")
    }

    private var title: Text {
        guard MusicContentRating.isExplicit(track.contentRating) else { return Text(track.title) }
        return Text("\(track.title) \(Text.explicitBadge.font(.footnote).foregroundStyle(.white.opacity(0.5)))")
    }
}

private struct MusicStreamingButtons: View {
    let links: [MusicStreamingLink]

    private var destinations: [MusicStreamingDestination] {
        MusicAlbumPresentation.listeningDestinations(links)
    }

    var body: some View {
        if !destinations.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    ForEach(destinations) { destination in
                        MusicStreamingButton(destination: destination)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(destinations) { destination in
                            MusicStreamingButton(destination: destination)
                        }
                    }
                }
            }
        }
    }
}

private struct MusicStreamingButton: View {
    let destination: MusicStreamingDestination

    var body: some View {
        Link(destination: destination.url) {
            HStack(spacing: 8) {
                serviceLogo

                Image(systemName: "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(accentColor)
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(.white.opacity(0.07), in: Capsule())
            .glassEffect(
                .regular.tint(accentColor.opacity(0.08)).interactive(),
                in: .rect(cornerRadius: 20)
            )
            .overlay {
                Capsule().stroke(.white.opacity(0.14), lineWidth: 0.75)
            }
            .shadow(color: accentColor.opacity(0.15), radius: 7, y: 2)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Listen on \(destination.label)")
        .accessibilityHint("Opens using the system URL behavior")
    }

    private var accentColor: Color {
        destination.label == "Spotify" ? Color(red: 0.12, green: 0.84, blue: 0.38) : .pink
    }

    @ViewBuilder
    private var serviceLogo: some View {
        switch destination.label {
        case "Apple Music":
            Image("AppleMusicIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        case "Spotify":
            Image("SpotifyIcon")
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)
                .clipShape(Circle())
        default:
            Image(systemName: "music.note")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 24, height: 24)
        }
    }
}

private extension View {
    func mediaDetailSurface(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        return self
            .background(Color.white.opacity(0.028), in: shape)
            .overlay { shape.stroke(.white.opacity(0.045), lineWidth: 1) }
    }
}

struct AniListRatingSummary: Equatable {
    struct Bucket: Equatable, Identifiable {
        let score: Int
        let count: Int

        var id: Int { score }
    }

    let averageScore: Int
    let ratingCount: Int
    let buckets: [Bucket]
    let hasReviews: Bool
    let url: URL?

    func bucket(at x: CGFloat, width: CGFloat) -> Bucket? {
        guard x.isFinite, width.isFinite, width > 0, !buckets.isEmpty else { return nil }
        let index = min(max(Int(x / width * CGFloat(buckets.count)), 0), buckets.count - 1)
        return buckets[index]
    }

    init?(detail: MediaDetail) {
        guard
            detail.ref.mediaType == "anime",
            let object = detail.details?["anilist_rating"]?.objectValue,
            let averageScore = object["average_score"]?.intValue,
            (0...100).contains(averageScore),
            let declaredRatingCount = object["rating_count"]?.intValue,
            declaredRatingCount >= 0,
            let values = object["score_distribution"]?.arrayValue
        else { return nil }

        var counts: [Int: Int] = [:]
        for value in values {
            guard
                let bucket = value.objectValue,
                let score = bucket["score"]?.intValue,
                stride(from: 10, through: 100, by: 10).contains(score),
                let count = bucket["count"]?.intValue,
                count >= 0
            else { continue }
            counts[score, default: 0] += count
        }

        let buckets = stride(from: 10, through: 100, by: 10).map {
            Bucket(score: $0, count: counts[$0, default: 0])
        }
        self.averageScore = averageScore
        ratingCount = buckets.reduce(0) { $0 + $1.count }
        self.buckets = buckets
        if case let .bool(value)? = object["has_reviews"] {
            hasReviews = value
        } else {
            hasReviews = false
        }
        url = aniListDestination(object["url"]?.displayString)
    }
}

@MainActor
@Observable
final class MediaReviewsViewModel {
    var reviews: [MediaReview] = []
    var reviewCount = 0
    var nextPage: String?
    var isLoadingInitial = false
    var isLoadingMore = false
    var initialError: String?
    var paginationError: String?

    private let ref: MediaRef
    private let mediaRepository: MediaRepository
    private let onUnauthorized: () -> Void

    init(
        ref: MediaRef,
        mediaRepository: MediaRepository,
        onUnauthorized: @escaping () -> Void = {}
    ) {
        self.ref = ref
        self.mediaRepository = mediaRepository
        self.onUnauthorized = onUnauthorized
    }

    func loadInitial() async {
        guard reviews.isEmpty, !isLoadingInitial else { return }
        isLoadingInitial = true
        initialError = nil
        defer { isLoadingInitial = false }

        do {
            apply(try await mediaRepository.reviewPage(ref: ref, page: nil))
        } catch is CancellationError {
            return
        } catch {
            initialError = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    func retryInitial() async {
        reviews = []
        reviewCount = 0
        nextPage = nil
        await loadInitial()
    }

    func loadNextPage() async {
        guard let page = nextPage, !isLoadingInitial, !isLoadingMore else { return }
        isLoadingMore = true
        paginationError = nil
        defer { isLoadingMore = false }

        do {
            apply(try await mediaRepository.reviewPage(ref: ref, page: page))
        } catch is CancellationError {
            return
        } catch {
            paginationError = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    func shouldLoadNext(after reviewID: Int) -> Bool {
        guard
            nextPage != nil,
            let index = reviews.firstIndex(where: { $0.id == reviewID })
        else { return false }
        return index >= max(reviews.count - 5, 0)
    }

    private func apply(_ page: PagedResponse<MediaReview>) {
        var seen = Set(reviews.map(\.id))
        reviews.append(contentsOf: page.results.filter { seen.insert($0.id).inserted })
        reviewCount = page.count
        nextPage = APIPageCursor.nextPage(from: page.next)
        initialError = nil
        paginationError = nil
    }
}

@MainActor
@Observable
final class AniListReviewsViewModel {
    var reviews: [AniListReview] = []
    var nextPage: Int?
    var isLoadingInitial = false
    var isLoadingMore = false
    var initialError: String?
    var paginationError: String?

    private let ref: MediaRef
    private let mediaRepository: MediaRepository
    private var loadedPages: Set<Int> = []

    init(ref: MediaRef, mediaRepository: MediaRepository) {
        self.ref = ref
        self.mediaRepository = mediaRepository
    }

    func loadInitial() async {
        guard reviews.isEmpty, !isLoadingInitial else { return }
        isLoadingInitial = true
        initialError = nil
        defer { isLoadingInitial = false }
        do {
            apply(try await mediaRepository.anilistReviews(ref: ref, page: 1))
        } catch is CancellationError {
            return
        } catch {
            initialError = error.localizedDescription
        }
    }

    func retryInitial() async {
        reviews = []
        nextPage = nil
        loadedPages = []
        await loadInitial()
    }

    func loadNextPage() async {
        guard
            let page = nextPage,
            !loadedPages.contains(page),
            !isLoadingInitial,
            !isLoadingMore
        else { return }
        isLoadingMore = true
        paginationError = nil
        defer { isLoadingMore = false }
        do {
            apply(try await mediaRepository.anilistReviews(ref: ref, page: page))
        } catch is CancellationError {
            return
        } catch {
            paginationError = error.localizedDescription
        }
    }

    func shouldLoadNext(after reviewID: String) -> Bool {
        guard
            nextPage != nil,
            let index = reviews.firstIndex(where: { $0.id == reviewID })
        else { return false }
        return index >= max(reviews.count - 5, 0)
    }

    private func apply(_ page: AniListReviewPage) {
        loadedPages.insert(page.currentPage)
        var seen = Set(reviews.map(\.id))
        reviews.append(
            contentsOf: page.results.filter { seen.insert($0.id).inserted }
        )
        nextPage = page.nextPage
        initialError = nil
        paginationError = nil
    }
}

private struct AniListRatingCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var selectedBucketScore: Int?
    @State private var haptics = UISelectionFeedbackGenerator()

    let summary: AniListRatingSummary
    let onSeeReviews: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                HStack(spacing: 8) {
                    Image("RatingAniList")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 38, height: 38)
                        .accessibilityLabel("AniList")
                    metric(title: "AVERAGE SCORE", value: "\(summary.averageScore)%")
                }
                Spacer()
                metric(
                    title: selectedBucket.map { "\($0.score) SCORE VOTES" } ?? "NUMBER OF RATINGS",
                    value: (selectedBucket?.count ?? summary.ratingCount).formatted()
                )
            }

            GeometryReader { proxy in
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(summary.buckets) { bucket in
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(
                                    .white.opacity(
                                        selectedBucketScore == nil || selectedBucketScore == bucket.score
                                            ? 0.86
                                            : 0.28
                                    )
                                )
                                .frame(
                                    height: max(
                                        3,
                                        CGFloat(bucket.count) / CGFloat(maxCount) * 42
                                    )
                                )
                            Text("\(bucket.score)")
                                .font(.system(size: 8, weight: .heavy))
                                .foregroundStyle(.white.opacity(0.52))
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(accessibilityLabel(for: bucket))
                    }
                }
                .contentShape(Rectangle())
                .gesture(scrubGesture(width: proxy.size.width))
            }
            .frame(height: 58, alignment: .bottom)
            .onAppear { haptics.prepare() }

            HStack(alignment: .center) {
                if summary.hasReviews {
                    Button(action: onSeeReviews) {
                        HStack(spacing: 5) {
                            Text("SEE ALL REVIEWS")
                            Image(systemName: "arrow.right")
                        }
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens AniList written reviews")
                } else {
                    Text("No written reviews.")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.52))
                }

                Spacer()

                Text("AniList")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(.white.opacity(0.56))
            }
        }
        .padding(14)
        .frame(
            minHeight: dynamicTypeSize.isAccessibilitySize ? 216 : 176,
            alignment: .top
        )
        .background(Color.white.opacity(0.025), in: RoundedRectangle(cornerRadius: 16))
    }

    private func metric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(.white.opacity(0.5))
            Text(value)
                .font(.system(size: 22, weight: .heavy))
                .foregroundStyle(.white)
        }
    }

    private var maxCount: Int {
        max(summary.buckets.map(\.count).max() ?? 1, 1)
    }

    private var selectedBucket: AniListRatingSummary.Bucket? {
        summary.buckets.first { $0.score == selectedBucketScore }
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        LongPressGesture(minimumDuration: 0.2)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                guard case let .second(true, drag) = value, let drag else { return }
                selectBucket(at: drag.location.x, width: width)
            }
            .onEnded { _ in
                selectedBucketScore = nil
            }
    }

    private func selectBucket(at x: CGFloat, width: CGFloat) {
        guard
            let bucket = summary.bucket(at: x, width: width),
            bucket.score != selectedBucketScore
        else { return }
        selectedBucketScore = bucket.score
        haptics.selectionChanged()
        haptics.prepare()
    }

    private func accessibilityLabel(for bucket: AniListRatingSummary.Bucket) -> String {
        let percentage = summary.ratingCount > 0
            ? Double(bucket.count) / Double(summary.ratingCount) * 100
            : 0
        return "\(bucket.score) score, \(bucket.count.formatted()) ratings, \(percentage.formatted(.number.precision(.fractionLength(0)))) percent"
    }
}

private struct MediaReviewsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: MediaReviewsViewModel

    private let detail: MediaDetail
    private let currentUserId: Int?

    init(
        detail: MediaDetail,
        mediaRepository: MediaRepository,
        currentUserId: Int?,
        onUnauthorized: @escaping () -> Void
    ) {
        self.detail = detail
        self.currentUserId = currentUserId
        _viewModel = State(
            initialValue: MediaReviewsViewModel(
                ref: detail.ref,
                mediaRepository: mediaRepository,
                onUnauthorized: onUnauthorized
            )
        )
    }

    var body: some View {
        ZStack {
            SpinePageBackground()
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    reviewsContent
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            header
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await viewModel.loadInitial()
        }
        .navigationPage(.page)
    }

    private var header: some View {
        HStack(spacing: 12) {
            PageHeaderBackButton { dismiss() }

            reviewPoster
                .frame(width: 40, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(headerLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.56))
                Text(detail.displayTitle)
                    .font(.system(size: 19, weight: .heavy))
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 1)
        }
    }

    @ViewBuilder
    private var reviewPoster: some View {
        SpineAsyncImage(url: detail.displayPosterURL.flatMap(URL.init(string:))) { phase in
            switch phase {
            case let .success(image):
                image
                    .resizable()
                    .scaledToFill()
            default:
                let theme = MediaTypeTheme.theme(for: detail.ref.mediaType)
                LinearGradient(
                    colors: theme.gradientColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .overlay {
                    MediaTypeGlyph(theme: theme, size: 17)
                        .opacity(0.5)
                }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var reviewsContent: some View {
        if viewModel.isLoadingInitial, viewModel.reviews.isEmpty {
            ProgressView("Loading reviews…")
                .tint(.white)
                .foregroundStyle(.white.opacity(0.7))
                .frame(maxWidth: .infinity, minHeight: 220)
        } else if let error = viewModel.initialError, viewModel.reviews.isEmpty {
            errorState(message: error) {
                Task { await viewModel.retryInitial() }
            }
            .frame(minHeight: 220)
        } else if viewModel.reviews.isEmpty {
            Text("No written reviews.")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.58))
                .frame(maxWidth: .infinity, minHeight: 220)
        } else {
            ForEach(viewModel.reviews) { review in
                MediaReviewRow(review: review, isOwn: review.user.id == currentUserId)
                    .padding(.horizontal, 16)
                    .task {
                        guard viewModel.shouldLoadNext(after: review.id) else { return }
                        await viewModel.loadNextPage()
                    }

                if review.id != viewModel.reviews.last?.id {
                    Divider()
                        .overlay(.white.opacity(0.08))
                        .padding(.horizontal, 16)
                }
            }
            paginationState
        }
    }

    @ViewBuilder
    private var paginationState: some View {
        if viewModel.isLoadingMore {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity)
                .padding(24)
        } else if let error = viewModel.paginationError {
            errorState(message: error) {
                Task { await viewModel.loadNextPage() }
            }
        }
    }

    private func errorState(message: String, retry: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Text(message)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.red.opacity(0.82))
                .multilineTextAlignment(.center)
            Button("Retry", action: retry)
                .font(.system(size: 13, weight: .heavy))
                .buttonStyle(.bordered)
                .tint(.white)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }

    private var headerLabel: String {
        guard viewModel.reviewCount > 0 else { return "Reviews for…" }
        let noun = viewModel.reviewCount == 1 ? "review" : "reviews"
        return "\(viewModel.reviewCount.formatted()) \(noun) for…"
    }
}

private struct MediaReviewRow: View {
    let review: MediaReview
    /// Your own review is never blurred.
    let isOwn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                reviewerAvatar

                VStack(alignment: .leading, spacing: 2) {
                    Text(review.user.displayName)
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    HStack(spacing: 7) {
                        Text("@\(review.user.username)")
                        if let date = review.createdAt?.shortDateLabel {
                            Text(date)
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.46))
                }

                Spacer()

                if let rating = review.rating {
                    Label(
                        rating.starRatingLabel,
                        systemImage: "star.fill"
                    )
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(.white.opacity(0.86))
                }
            }

            SpoilerCover(entryId: review.id, isMarked: review.containsSpoilers && !isOwn, blur: 7, fontSize: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    if let title = review.reviewTitle?.nilIfEmpty {
                        Text(title)
                            .font(.system(size: 16, weight: .heavy))
                            .foregroundStyle(.white)
                    }

                    Text(review.review)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if review.likeCount > 0 {
                Text("\(review.likeCount.formatted()) \(review.likeCount == 1 ? "like" : "likes")")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.46))
            }
        }
        .padding(.vertical, 18)
    }

    private var reviewerAvatar: some View {
        SpineAsyncImage(url: review.user.avatarUrl.flatMap(URL.init(string:))) { phase in
            switch phase {
            case let .success(image):
                image
                    .resizable()
                    .scaledToFill()
            default:
                Circle()
                    .fill(.white.opacity(0.08))
                    .overlay {
                        Image(systemName: "person.fill")
                            .foregroundStyle(.white.opacity(0.42))
                    }
            }
        }
        .frame(width: 42, height: 42)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

private struct AniListReviewsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: AniListReviewsViewModel

    private let detail: MediaDetail

    init(detail: MediaDetail, mediaRepository: MediaRepository) {
        self.detail = detail
        _viewModel = State(
            initialValue: AniListReviewsViewModel(
                ref: detail.ref,
                mediaRepository: mediaRepository
            )
        )
    }

    var body: some View {
        ZStack {
            SpinePageBackground()
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    spoilerWarning
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                    reviewsContent
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            header
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            doneButton
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await viewModel.loadInitial()
        }
        // Its Done button takes the bottom.
        .navigationPage(.page, showsExplorationButtons: false)
    }

    private var header: some View {
        HStack(spacing: 12) {
            PageHeaderBackButton { dismiss() }

            reviewPoster
                .frame(width: 40, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text("AniList reviews for…")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.56))
                Text(detail.displayTitle)
                    .font(.system(size: 19, weight: .heavy))
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 1)
        }
    }

    @ViewBuilder
    private var reviewPoster: some View {
        SpineAsyncImage(url: detail.displayPosterURL.flatMap(URL.init(string:))) { phase in
            switch phase {
            case let .success(image):
                image
                    .resizable()
                    .scaledToFill()
            default:
                LinearGradient(
                    colors: MediaTypeTheme.theme(for: "anime").gradientColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                    .overlay {
                        Image(systemName: "play.rectangle.fill")
                            .foregroundStyle(.white.opacity(0.5))
                    }
            }
        }
        .accessibilityHidden(true)
    }

    private var spoilerWarning: some View {
        Label(
            "AniList reviews may contain spoilers.",
            systemImage: "exclamationmark.triangle.fill"
        )
        .font(.system(size: 12, weight: .bold))
        .foregroundStyle(.yellow.opacity(0.82))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(.yellow.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private var reviewsContent: some View {
        if viewModel.isLoadingInitial, viewModel.reviews.isEmpty {
            ProgressView("Loading AniList reviews…")
                .tint(.white)
                .foregroundStyle(.white.opacity(0.7))
                .frame(maxWidth: .infinity, minHeight: 180)
        } else if let error = viewModel.initialError, viewModel.reviews.isEmpty {
            errorState(message: error) {
                Task { await viewModel.retryInitial() }
            }
            .frame(minHeight: 180)
        } else if viewModel.reviews.isEmpty {
            Text("No written reviews.")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.58))
                .frame(maxWidth: .infinity, minHeight: 180)
        } else {
            ForEach(viewModel.reviews) { review in
                AniListReviewRow(review: review)
                    .padding(.horizontal, 16)
                    .onAppear {
                        guard viewModel.shouldLoadNext(after: review.id) else { return }
                        Task { await viewModel.loadNextPage() }
                    }
                Divider()
                    .overlay(.white.opacity(0.08))
                    .padding(.horizontal, 16)
            }
            paginationState
        }
    }

    @ViewBuilder
    private var paginationState: some View {
        if viewModel.isLoadingMore {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity)
                .padding(24)
        } else if let error = viewModel.paginationError {
            errorState(message: error) {
                Task { await viewModel.loadNextPage() }
            }
        }
    }

    private func errorState(message: String, retry: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Text(message)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.red.opacity(0.82))
                .multilineTextAlignment(.center)
            Button("Retry", action: retry)
                .font(.system(size: 13, weight: .heavy))
                .buttonStyle(.bordered)
                .tint(.white)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }

    private var doneButton: some View {
        Button {
            dismiss()
        } label: {
            Text("Done")
                .font(.system(size: 16, weight: .heavy))
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(.white, in: RoundedRectangle(cornerRadius: 15))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(SpinePalette.pageBackground.opacity(0.96))
        .accessibilityHint("Closes AniList reviews")
    }
}

private struct AniListReviewRow: View {
    @State private var isExpanded = false

    let review: AniListReview

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            reviewerHeader

            HStack {
                if let score = review.score {
                    Text("\(score)%")
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundStyle(.white)
                }
                Spacer()
                if let date = review.createdAt?.shortDateLabel {
                    Text(date)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }

            if let summary = review.summary?.nilIfEmpty {
                Text(summary)
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(.white)
            }

            Text(review.body)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(.white.opacity(0.76))
                .lineSpacing(3)
                .lineLimit(isExpanded ? nil : 5)

            if review.body.count > 180 {
                Button(isExpanded ? "SHOW LESS" : "SHOW MORE") {
                    isExpanded.toggle()
                }
                .font(.system(size: 11, weight: .heavy))
                .foregroundStyle(.white.opacity(0.58))
                .buttonStyle(.plain)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            }

            HStack(spacing: 14) {
                if let helpfulness {
                    Text(helpfulness)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.46))
                }
                Spacer()
                if let destination = aniListDestination(review.url) {
                    Link(destination: destination) {
                        Label("Original review", systemImage: "arrow.up.right")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                }
            }
        }
        .padding(.vertical, 18)
    }

    @ViewBuilder
    private var reviewerHeader: some View {
        if let destination = aniListDestination(review.user.profileUrl) {
            Link(destination: destination) {
                reviewerIdentity
            }
            .accessibilityLabel("Open \(review.user.name)'s AniList profile")
        } else {
            reviewerIdentity
        }
    }

    private var reviewerIdentity: some View {
        HStack(spacing: 10) {
            SpineAsyncImage(url: aniListDestination(review.user.avatarUrl)) { phase in
                switch phase {
                case let .success(image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    Circle()
                        .fill(.white.opacity(0.08))
                        .overlay {
                            Image(systemName: "person.fill")
                                .foregroundStyle(.white.opacity(0.42))
                        }
                }
            }
            .frame(width: 42, height: 42)
            .clipShape(Circle())

            Text(review.user.name)
                .font(.system(size: 15, weight: .heavy))
                .foregroundStyle(.white)
                .lineLimit(2)
        }
    }

    private var helpfulness: String? {
        switch (review.communityRating, review.communityRatingCount) {
        case let (rating?, count?):
            "\(rating.formatted()) helpful score · \(count.formatted()) votes"
        case let (rating?, nil):
            "\(rating.formatted()) helpful score"
        case let (nil, count?):
            "\(count.formatted()) votes"
        case (nil, nil):
            nil
        }
    }
}

private func aniListDestination(_ rawValue: String?) -> URL? {
    guard
        let rawValue,
        let url = URL(string: rawValue),
        ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
        url.host != nil
    else { return nil }
    return url
}

struct SpineRatingDistributionSection: View {
    let community: CommunityStats?
    let reviewCount: Int
    /// The poster the page shows: the number and the curve take the title's color from it, as Home's title does.
    var posterURL: String?
    /// You and the friends who rated, drawn as a row of faces under the box.
    var people: [RatingChartPerson] = []
    let onSeeReviews: () -> Void

    @State private var tint: Color?

    init(
        community: CommunityStats?,
        reviewCount: Int,
        posterURL: String? = nil,
        people: [RatingChartPerson] = [],
        onSeeReviews: @escaping () -> Void
    ) {
        self.community = community
        self.reviewCount = reviewCount
        self.posterURL = posterURL
        self.people = people
        self.onSeeReviews = onSeeReviews
        _tint = State(initialValue: MediaPageTint.known(posterURL))
    }

    var body: some View {
        Group {
            if !RatingsChartGeometry.hasRatings(counts: counts, ratingCount: community?.ratingCount) {
                HStack {
                    Text("No ratings yet.")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.58))
                    Spacer()
                    seeReviewsButton
                }
            } else {
                RatingsGlowChart(
                    counts: counts,
                    average: average,
                    totalCount: community?.ratingCount ?? counts.reduce(0, +),
                    tint: tint,
                    people: people,
                    reviewsTitle: reviewCount > 0 ? reviewsButtonTitle : nil,
                    onSeeReviews: onSeeReviews
                )
                // Sits close to the Friends header under it.
                .padding(.bottom, -10)
            }
        }
        .task(id: posterURL) {
            tint = MediaPageTint.known(posterURL)
            if tint == nil {
                let loaded = await MediaPageTint.load(posterURL)
                withAnimation(.easeInOut(duration: 0.4)) { tint = loaded }
            }
        }
    }

    @ViewBuilder
    private var seeReviewsButton: some View {
        if reviewCount > 0 {
            Button(action: onSeeReviews) {
                HStack(spacing: 5) {
                    Text(reviewsButtonTitle)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .heavy))
                }
                .font(.system(size: 12, weight: .heavy))
                .foregroundStyle(.white.opacity(0.82))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens every written review")
        }
    }

    private var counts: [Int] {
        RatingsChartGeometry.counts(from: community?.ratingDistribution ?? [])
    }

    /// The community's average in stars; counted from the steps when the payload has none.
    private var average: Double {
        RatingsChartGeometry.average(payload: community?.averageRating.flatMap(Double.init), counts: counts)
    }

    private var reviewsButtonTitle: String {
        reviewCount == 1 ? "1 review" : "\(reviewCount.formatted()) reviews"
    }
}

private struct CreditDisplay: Identifiable {
    let name: String
    let subtitle: String?
    let imageUrl: String?
    let personRef: PersonRef?

    var id: String { "\(name):\(subtitle ?? ""):\(personRef?.id ?? "")" }
}

private struct CreditSection: View {
    private static let collapsedLimit = 6

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let title: String
    let cast: [CreditDisplay]
    let crew: [CreditDisplay]
    let onSelect: (PersonRef) -> Void
    @State private var selectedTab: CreditTab
    @State private var expandedTab: CreditTab?

    init(
        title: String,
        cast: [CreditDisplay],
        crew: [CreditDisplay],
        onSelect: @escaping (PersonRef) -> Void
    ) {
        self.title = title
        self.cast = cast
        self.crew = crew
        self.onSelect = onSelect
        _selectedTab = State(initialValue: title == "Characters & Creators" ? .crew : .cast)
    }

    private var visiblePeople: [CreditDisplay] {
        switch selectedTab {
        case .cast:
            cast.isEmpty ? crew : cast
        case .crew:
            crew.isEmpty ? cast : crew
        }
    }

    private var tabs: [CreditTab] {
        title == "Characters & Creators" ? [.crew, .cast] : [.cast, .crew]
    }

    private var isExpanded: Bool { expandedTab == selectedTab }

    /// Short lists show everyone; longer ones open on the first few and expand in place.
    private var collapsedCount: Int {
        visiblePeople.count > Self.collapsedLimit + 2 ? Self.collapsedLimit : visiblePeople.count
    }

    private var shownPeople: [CreditDisplay] {
        isExpanded ? visiblePeople : Array(visiblePeople.prefix(collapsedCount))
    }

    var body: some View {
        if !visiblePeople.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                if !cast.isEmpty && !crew.isEmpty {
                    creditTabs
                }

                // Swapping identity per tab crossfades the two lists inside one card.
                ZStack(alignment: .top) {
                    creditList
                        .id(selectedTab)
                        .transition(.opacity)
                }
                .mediaDetailGroupSurface()
            }
        }
    }

    private var creditTabs: some View {
        Picker(title, selection: $selectedTab.animation(reduceMotion ? nil : .smooth(duration: 0.3))) {
            ForEach(tabs, id: \.self) { tab in
                Text(tabTitle(tab)).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        // The page is always dark; keep the system control from drawing its light-mode thumb.
        .environment(\.colorScheme, .dark)
    }

    private var creditList: some View {
        VStack(spacing: 0) {
            ForEach(Array(shownPeople.enumerated()), id: \.element.id) { index, person in
                creditRow(person)
                    .overlay(alignment: .top) {
                        if index > 0 {
                            MediaDetailRowDivider(leadingInset: CreditRow.textInset)
                        }
                    }
            }

            if collapsedCount < visiblePeople.count {
                expandButton
                    .overlay(alignment: .top) {
                        MediaDetailRowDivider(leadingInset: MediaDetailGroup.horizontalPadding)
                    }
            }
        }
    }

    @ViewBuilder
    private func creditRow(_ person: CreditDisplay) -> some View {
        if let personRef = person.personRef {
            Button {
                onSelect(personRef)
            } label: {
                CreditRow(person: person, showsChevron: true)
            }
            .buttonStyle(MediaDetailRowButtonStyle())
            .accessibilityLabel(accessibilityLabel(for: person))
            .accessibilityHint("Opens person details")
        } else {
            CreditRow(person: person, showsChevron: false)
                .accessibilityElement(children: .combine)
        }
    }

    private var expandButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                expandedTab = isExpanded ? nil : selectedTab
            }
        } label: {
            HStack(spacing: 6) {
                Text(isExpanded ? "Show Less" : "Show All")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))

                if !isExpanded {
                    Text(visiblePeople.count.formatted())
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.4))
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.32))
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, MediaDetailGroup.horizontalPadding)
            .frame(maxWidth: .infinity, minHeight: MediaDetailGroup.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(MediaDetailRowButtonStyle())
    }

    private func tabTitle(_ tab: CreditTab) -> String {
        if tab == .crew, title == "Cast & Characters" {
            return "Characters"
        }
        if title == "Characters & Creators" {
            return tab == .cast ? "Characters" : "Creators"
        }
        return tab.title
    }

    private func accessibilityLabel(for person: CreditDisplay) -> String {
        guard let subtitle = person.subtitle, !subtitle.isEmpty else {
            return "View \(person.name)"
        }
        return "View \(person.name), \(subtitle)"
    }
}

private enum CreditTab {
    case cast
    case crew

    var title: String {
        switch self {
        case .cast: "Cast"
        case .crew: "Crew"
        }
    }
}

private struct CreditRow: View {
    private static let avatarSize: CGFloat = 42
    private static let avatarSpacing: CGFloat = 12
    static let textInset = MediaDetailGroup.horizontalPadding + avatarSize + avatarSpacing

    let person: CreditDisplay
    let showsChevron: Bool

    var body: some View {
        HStack(spacing: Self.avatarSpacing) {
            avatar

            VStack(alignment: .leading, spacing: 2) {
                Text(person.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)

                if let role = person.subtitle?.nilIfEmpty {
                    Text(role)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.26))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, MediaDetailGroup.horizontalPadding)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var avatar: some View {
        SpineAsyncImage(
            url: URL(string: person.imageUrl ?? ""),
            thumbnailSize: CGSize(width: Self.avatarSize, height: Self.avatarSize)
        ) { phase in
            switch phase {
            case let .success(image):
                // Centered like the person page: a top-pinned crop cut off faces that fill the headshot.
                image
                    .resizable()
                    .scaledToFill()
            default:
                monogram
            }
        }
        .frame(width: Self.avatarSize, height: Self.avatarSize)
        .clipShape(Circle())
        .overlay {
            Circle().strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
        }
    }

    private var monogram: some View {
        Circle()
            .fill(.white.opacity(0.08))
            .overlay {
                if let initials {
                    Text(initials)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.6))
                } else {
                    Image(systemName: "person.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
    }

    private var initials: String? {
        let words = person.name.split(whereSeparator: \.isWhitespace)
        let letters = [words.first, words.count > 1 ? words.last : nil]
            .compactMap { $0?.first(where: \.isLetter) }
        return letters.isEmpty ? nil : String(letters).uppercased()
    }
}

private struct SeasonsSection: View {
    let cards: [TVSeasonCardModel]
    /// The card's line from the viewer's state, counting pending marks (TV-200).
    let label: (TVSeasonCardModel) -> String?
    /// The season as a title, with your state for it, for its poster's hold menu.
    let hold: (TVSeasonCardModel) -> (MediaSummary, UserMediaState?)
    let onSelect: (TVSeasonCardModel) -> Void

    var body: some View {
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(title: "Seasons")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(cards) { card in
                            Button {
                                onSelect(card)
                            } label: {
                                TVSeasonCard(
                                    card: card,
                                    label: label(card),
                                    width: MediaDetailLayout.seasonPosterSize.width,
                                    hold: hold(card)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens \(card.title)")
                            .frame(width: MediaDetailLayout.seasonPosterSize.width, alignment: .topLeading)
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .padding(.horizontal, -14)
            }
        }
    }
}

private struct EpisodesSection: View {
    let rows: [TVEpisodeRowModel]
    let completion: CompletionProgress?
    /// The show's poster color for the completion bar; nil draws it white.
    var tint: Color? = nil
    /// An episode's current TV state: a confirmed write's answer when the list predates it.
    let state: (TVEpisodeRowModel) -> TVEpisodeState?
    /// Whether an episode shows as watched, counting a pending tick (TV-705).
    let isWatched: (TVEpisodeState) -> Bool
    let onTick: (TVEpisodeState) -> Void
    let onMarkUpTo: (TVEpisodeState) -> Void
    let onSelect: ((EpisodeSummary) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SectionLabel(title: "Episodes")
                if let completion, completion.isVisible {
                    CompletionBar(progress: completion, tint: tint)
                } else {
                    Spacer()
                }
            }
            .frame(minHeight: 44)
            if rows.isEmpty {
                ContentUnavailableView(
                    "No episodes available",
                    systemImage: "play.rectangle",
                    description: Text("Episode information has not been released yet.")
                )
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 130)
                .mediaDetailSurface(cornerRadius: 18)
            } else {
                LazyVStack(spacing: 16) {
                    TVEpisodeRows(
                        rows: rows,
                        rowHeight: nil,
                        state: state,
                        isWatched: isWatched,
                        onTick: onTick,
                        onMarkUpTo: onMarkUpTo,
                        onSelect: onSelect
                    )
                }
            }
        }
    }
}

/// An anime page's episode list (AN-101, AN-702). A short title lists every row, as a season page does. A long one lists
/// the rows from up next on, and the sheet Home's card opens has the rest, so the page opens as fast as any other, stays
/// smooth, and what's under the list stays within reach.
private struct AnimeEpisodesSection: View {
    let rows: AnimeRows
    let state: (TVEpisodeRowModel) -> TVEpisodeState?
    let isWatched: (TVEpisodeState) -> Bool
    let onTick: (TVEpisodeState) -> Void
    let onMarkUpTo: (TVEpisodeState) -> Void
    let onShowAll: () -> Void
    /// Where a long title's rows start. A tick moves up next on within them without moving them under the finger.
    @State private var start: Int

    init(
        rows: AnimeRows,
        state: @escaping (TVEpisodeRowModel) -> TVEpisodeState?,
        isWatched: @escaping (TVEpisodeState) -> Bool,
        onTick: @escaping (TVEpisodeState) -> Void,
        onMarkUpTo: @escaping (TVEpisodeState) -> Void,
        onShowAll: @escaping () -> Void
    ) {
        self.rows = rows
        self.state = state
        self.isWatched = isWatched
        self.onTick = onTick
        self.onMarkUpTo = onMarkUpTo
        self.onShowAll = onShowAll
        _start = State(initialValue: rows.startIndex)
    }

    var body: some View {
        let shown = rows.pageRange(start: start)
        VStack(alignment: .leading, spacing: 14) {
            EpisodesSection(
                rows: shown.map { rows.rowModel(at: $0) },
                completion: nil,
                state: state,
                isWatched: isWatched,
                onTick: onTick,
                onMarkUpTo: onMarkUpTo,
                onSelect: nil
            )
            if rows.isLong {
                MediaDetailNavigationRow(title: "All \(rows.episodes.count) Episodes", action: onShowAll)
                    .accessibilityIdentifier("anime.all-episodes")
            }
        }
        .onChange(of: rows.upNext) {
            // Up next has left the rows on show: the rows follow it.
            guard !rows.pageRange(start: start).contains(rows.startIndex) else { return }
            start = rows.startIndex
        }
    }
}

/// A plain row on a media page that opens something else: its title and a chevron.
private struct MediaDetailNavigationRow: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.32))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .mediaDetailSurface(cornerRadius: 14)
        }
        .buttonStyle(.plain)
    }
}

/// A season's episode rows, for a stack: the season page's list, and Continue Watching's episode sheet (TV-701).
/// Each row ticks and unticks its episode (TV-100, TV-102), opens its page, and offers Mark watched up to here on a
/// long press (TV-108).
struct TVEpisodeRows: View {
    /// A row's height at the usual text sizes; accessibility sizes stack the row and make it taller.
    nonisolated static let rowHeight: CGFloat = 84
    /// The space between rows in a list of them.
    nonisolated static let spacing: CGFloat = 16

    let rows: [TVEpisodeRowModel]
    /// Every row's height at every text size, for a list that works out its rows' places (`AnimeListMetrics`).
    let rowHeight: CGFloat?
    /// An episode's current TV state: a confirmed write's answer when the list predates it.
    let state: (TVEpisodeRowModel) -> TVEpisodeState?
    /// Whether an episode shows as watched, counting a pending tick (TV-705).
    let isWatched: (TVEpisodeState) -> Bool
    let onTick: (TVEpisodeState) -> Void
    let onMarkUpTo: (TVEpisodeState) -> Void
    /// A row's body. Nil when its episodes have no pages, as an anime's don't (AN-101).
    let onSelect: ((EpisodeSummary) -> Void)?

    var body: some View {
        ForEach(rows) { row in
            let tv = state(row)
            EpisodeCard(
                row: row,
                fixedHeight: rowHeight,
                trailing: TVEpisodeTrailing.resolve(tv, isWatched: tv.map(isWatched) ?? false),
                onTick: { if let tv { onTick(tv) } },
                onMarkUpTo: tv.flatMap { tv in
                    tv.canMarkUpTo && tv.markUpToPrompt != nil ? { onMarkUpTo(tv) } : nil
                },
                onSelect: row.summary.flatMap { summary in onSelect.map { select in { select(summary) } } }
            )
        }
    }
}

/// An episode row: the still, number, title, air date and overview, and a tick (TV-100), the air date or "TBA" for
/// an unaired episode. Long-press offers Mark watched up to here (TV-108).
private struct EpisodeCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let row: TVEpisodeRowModel
    /// A height for the row at every text size, in a list that works out its rows' places. Nil lets it size itself.
    var fixedHeight: CGFloat? = nil
    let trailing: TVEpisodeTrailing
    let onTick: () -> Void
    let onMarkUpTo: (() -> Void)?
    /// Nil for an episode with no page: one the provider no longer lists, or any anime episode (AN-101).
    let onSelect: (() -> Void)?

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                accessibilityLayout
            } else {
                compactLayout
            }
        }
        .frame(height: fixedHeight, alignment: .top)
        .clipped()
        .background(cardBackground)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contextMenu {
            if let onMarkUpTo {
                Button("Mark Watched Up to Here", systemImage: "checkmark.circle", action: onMarkUpTo)
            }
        }
    }

    private var compactLayout: some View {
        HStack(spacing: 4) {
            rowBody {
                HStack(spacing: 12) {
                    EpisodeCardStill(episodeNumber: row.episodeNumber, imageUrl: row.summary?.imageUrl, fillsWidth: false)
                    episodeCopy
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }

            trailingView
                .padding(.trailing, trailingPadding)
        }
        .frame(maxWidth: .infinity, minHeight: TVEpisodeRows.rowHeight, maxHeight: TVEpisodeRows.rowHeight,
               alignment: .leading)
    }

    private var accessibilityLayout: some View {
        VStack(alignment: .leading, spacing: 12) {
            rowBody {
                VStack(alignment: .leading, spacing: 12) {
                    EpisodeCardStill(episodeNumber: row.episodeNumber, imageUrl: row.summary?.imageUrl, fillsWidth: true)
                    episodeCopy
                }
                .contentShape(Rectangle())
            }
            trailingView
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The row's still and text: a button to the episode's page, or plain content when it has no page, so tapping it
    /// does nothing and nothing dims.
    @ViewBuilder
    private func rowBody<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if let onSelect {
            Button(action: onSelect, label: content)
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityDescription)
                .accessibilityHint("Opens episode details")
                .accessibilityAddTraits(.isButton)
        } else {
            content()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityDescription)
        }
    }

    @ViewBuilder
    private var trailingView: some View {
        switch trailing {
        case let .tick(watched):
            TVEpisodeTickButton(isWatched: watched, episodeTitle: "Episode \(row.episodeNumber)", action: onTick)
        case let .airDate(text):
            // The row's own label says when it airs.
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.5))
                .accessibilityHidden(true)
        case .none:
            if onSelect != nil {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.32))
                    .accessibilityHidden(true)
            }
        }
    }

    private var trailingPadding: CGFloat {
        if case .tick = trailing { return 2 }
        return 12
    }

    private var episodeCopy: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                // A row of a fixed height keeps its title to what fits.
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? (fixedHeight == nil ? nil : 3) : 2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !metadata.isEmpty {
                Text(metadata)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }

            if let overview = row.summary?.overview?.nilIfEmpty {
                Text(overview)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            }
        }
    }

    private var metadata: String {
        [row.summary?.airDate?.longDateLabel, row.summary?.runtime]
            .compactMap { $0?.nilIfEmpty }
            .joined(separator: " · ")
    }

    private var accessibilityDescription: String {
        // A row with no title of its own already reads "Episode 5".
        var components = [row.title == "Episode \(row.episodeNumber)" ? row.title : "Episode \(row.episodeNumber), \(row.title)"]
        if let airs = trailing.accessibilityAirDate {
            components.append(airs)
        } else if let airDate = row.summary?.airDate?.longDateLabel.nilIfEmpty {
            components.append("Aired \(airDate)")
        }
        if let runtime = row.summary?.runtime?.nilIfEmpty {
            components.append(runtime)
        }
        if let overview = row.summary?.overview?.nilIfEmpty {
            components.append(overview)
        }
        return components.joined(separator: ". ")
    }

    private var cardBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return shape
            .fill(.white.opacity(0.035))
            .overlay { shape.stroke(.white.opacity(0.055), lineWidth: 0.75) }
    }
}

private struct EpisodeCardStill: View {
    let episodeNumber: Int
    let imageUrl: String?
    let fillsWidth: Bool

    var body: some View {
        sizedArtwork
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                Text(verbatim: "E\(episodeNumber)")
                    .font(.caption2.weight(.black))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(7)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(.white.opacity(0.08), lineWidth: 0.75)
            }
            .accessibilityHidden(true)
    }

    /// As wide as its row, a still takes its height from that width, whatever height a row of a fixed height offers it.
    @ViewBuilder
    private var sizedArtwork: some View {
        if fillsWidth {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay { artwork }
                .clipped()
        } else {
            artwork
                .aspectRatio(16 / 9, contentMode: .fill)
                .frame(width: 148, height: 84)
        }
    }

    @ViewBuilder
    private var artwork: some View {
        SpineAsyncImage(url: imageUrl.flatMap(URL.init(string:))) { phase in
            switch phase {
            case let .success(image):
                image
                    .resizable()
                    .scaledToFill()
            default:
                placeholder
            }
        }
    }

    private var placeholder: some View {
        let theme = MediaTypeTheme.theme(for: "episode")
        return ZStack {
            LinearGradient(
                colors: theme.gradientColors.map { $0.opacity(0.78) },
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "play.rectangle.fill")
                .font(.title2)
                .foregroundStyle(.white.opacity(0.56))
        }
    }
}

extension View {
    /// A short credit name ("SZA" is 26 × 16 pt) is a small target. The tap area reaches past the text, and the
    /// negative padding keeps the layout where it was. Only a lone name reaches up and down: stacked names would
    /// overlap.
    func creditTapArea(reachesVertically: Bool) -> some View {
        let vertical: CGFloat = reachesVertically ? 12 : 0
        return padding(.horizontal, 10)
            .padding(.vertical, vertical)
            .contentShape(Rectangle())
            .padding(.horizontal, -10)
            .padding(.vertical, -vertical)
    }
}

/// A related card is its artwork, a gap and two lines of title. Square album covers make shorter cards than 2:3
/// posters, so each row is as tall as its tallest artwork.
enum RelatedCardLayout {
    static let spacing: CGFloat = 8
    static let titleHeight: CGFloat = 32

    static func height(for items: [MediaSummary]) -> CGFloat {
        let artwork = items
            .map { PosterSlot.carousel.artworkSize(mediaType: $0.ref.mediaType, orientation: $0.posterOrientation).height }
            .max() ?? PosterSlot.carousel.size.height
        return artwork + spacing + titleHeight
    }

    /// The badge on the card's artwork, such as an anime's "Sequel". Album cards show none: their relation
    /// ("Deluxe", "Original album") is read by VoiceOver only.
    static func badge(_ item: MediaSummary) -> String? {
        guard item.ref.mediaType != "music" else { return nil }
        return item.relation?.nilIfEmpty
    }

    /// The relation tells same-titled versions apart, so VoiceOver reads it.
    static func accessibilityLabel(_ item: MediaSummary) -> String {
        guard let relation = item.relation?.nilIfEmpty else { return "Open \(item.displayTitle)" }
        return "Open \(item.displayTitle), \(relation)"
    }
}

private struct RecommendationsSection: View {
    let sections: [RelatedMediaSection]
    let onSelectSection: ((RelatedMediaSection) -> Void)?
    let onSelect: (MediaSummary) -> Void

    init(
        sections: [RelatedMediaSection],
        onSelectSection: ((RelatedMediaSection) -> Void)? = nil,
        onSelect: @escaping (MediaSummary) -> Void
    ) {
        self.sections = sections
        self.onSelectSection = onSelectSection
        self.onSelect = onSelect
    }

    var body: some View {
        ForEach(sections.filter { !$0.items.isEmpty }) { section in
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    if (section.id == "series" || section.id == "collection"),
                       let onSelectSection {
                        Button {
                            onSelectSection(section)
                        } label: {
                            HStack(spacing: 3) {
                                SectionLabel(title: section.title)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.58))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("View \(section.title) series")
                    } else {
                        SectionLabel(title: section.title)
                    }

                    Spacer()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 10) {
                        ForEach(section.items) { item in
                            Button {
                                onSelect(item)
                            } label: {
                                VStack(alignment: .leading, spacing: RelatedCardLayout.spacing) {
                                    MediaArtwork(
                                        url: item.displayPosterURL,
                                        title: item.displayTitle,
                                        slot: .carousel,
                                        mediaType: item.ref.mediaType,
                                        orientation: item.posterOrientation
                                    )
                                    .posterHoldMenu(item)
                                    .overlay(alignment: .bottomLeading) {
                                        if let badge = RelatedCardLayout.badge(item) {
                                            Text(badge)
                                                .font(.system(size: 9, weight: .heavy))
                                                .foregroundStyle(.white.opacity(0.92))
                                                .lineLimit(1)
                                                .padding(.horizontal, 7)
                                                .frame(height: 20)
                                                .background(.black.opacity(0.72), in: Capsule())
                                                .padding(6)
                                        }
                                    }
                                    Text(item.displayTitle)
                                        .font(HomePlastinate.Display.font(size: 12, weight: 800))
                                        // Its letters are set close for headings; names are as open as in the system font.
                                        .tracking(0.3)
                                        .foregroundStyle(.white)
                                        .lineLimit(2)
                                        .frame(height: RelatedCardLayout.titleHeight, alignment: .topLeading)
                                }
                                .frame(
                                    width: MediaDetailLayout.recommendationPosterSize.width,
                                    height: RelatedCardLayout.height(for: section.items),
                                    alignment: .topLeading
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(RelatedCardLayout.accessibilityLabel(item))
                        }
                    }
                    .padding(.horizontal, 14)
                }
                // To the screen's edges.
                .padding(.horizontal, -14)
            }
        }
    }

}

extension MediaDetail {
    /// How long one sitting takes, for the media a log dates by when it started (`LogStartDay`); nil for the rest.
    var sittingMinutes: Int? {
        switch ref.mediaType {
        case "movie", "episode":
            LogStartDay.minutes(runtime: details?["runtime"]?.displayString)
        case "music":
            music?.representativeRelease.flatMap(MusicAlbumPresentation.totalMinutes)
        default:
            nil
        }
    }
}

private extension JSONValue {
    var displayString: String? {
        switch self {
        case let .string(value):
            value
        case let .number(value):
            value.rounded() == value ? String(Int(value)) : String(value)
        case let .bool(value):
            value ? "Yes" : "No"
        case let .object(value):
            value["name"]?.displayString ?? value["provider_name"]?.displayString
        case .array, .null:
            nil
        }
    }

    var displayStrings: [String] {
        switch self {
        case let .array(values):
            values.flatMap(\.displayStrings)
        case let .object(value):
            if let string = displayString {
                [string]
            } else {
                value.values.flatMap(\.displayStrings)
            }
        default:
            displayString.map { [$0] } ?? []
        }
    }

    var numberValue: Double? {
        switch self {
        case let .number(value):
            value
        case let .string(value):
            Double(value)
        default:
            nil
        }
    }

    var intValue: Int? {
        numberValue.map(Int.init)
    }

    var objectValue: [String: JSONValue]? {
        if case let .object(value) = self {
            return value
        }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case let .array(value) = self {
            return value
        }
        return nil
    }
}

extension Color {
    init?(hex: String?) {
        guard let hex else { return nil }
        let value = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard value.count == 6, let int = Int(value, radix: 16) else { return nil }
        self.init(
            red: Double((int >> 16) & 0xFF) / 255,
            green: Double((int >> 8) & 0xFF) / 255,
            blue: Double(int & 0xFF) / 255
        )
    }
}

func supportsTitleLogo(_ detail: MediaDetail) -> Bool {
    detail.displayLogoURL != nil
}

struct MediaTitleDisplay: View {
    let detail: MediaDetail
    let title: String
    @Binding var showsLogo: Bool
    let font: Font
    let lineLimit: Int?
    let minimumScaleFactor: CGFloat
    let maxLogoHeight: CGFloat
    let alignment: Alignment
    let onTap: (() -> Void)?
    let onLongPress: (() -> Void)?

    init(
        detail: MediaDetail,
        title: String,
        showsLogo: Binding<Bool>,
        font: Font,
        lineLimit: Int?,
        minimumScaleFactor: CGFloat,
        maxLogoHeight: CGFloat,
        alignment: Alignment = .center,
        onTap: (() -> Void)?,
        onLongPress: (() -> Void)?
    ) {
        self.detail = detail
        self.title = title
        _showsLogo = showsLogo
        self.font = font
        self.lineLimit = lineLimit
        self.minimumScaleFactor = minimumScaleFactor
        self.maxLogoHeight = maxLogoHeight
        self.alignment = alignment
        self.onTap = onTap
        self.onLongPress = onLongPress
    }

    private var canToggle: Bool {
        supportsTitleLogo(detail)
    }

    private var isInteractive: Bool {
        onTap != nil || canToggle
    }

    var body: some View {
        Group {
            if canToggle, showsLogo, let logoUrl = detail.displayLogoURL, let url = URL(string: logoUrl) {
                SpineAsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        TitleLogoLayout(maxLogoHeight: maxLogoHeight, aspectRatio: aspectRatio, alignment: alignment) {
                            image
                                .resizable()
                                .scaledToFit()
                        }
                    case .failure:
                        titleText
                    default:
                        Color.clear
                            .frame(height: maxLogoHeight)
                    }
                }
                .frame(maxWidth: .infinity, alignment: alignment)
            } else {
                titleText
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let onTap {
                onTap()
                return
            }
            guard canToggle else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                showsLogo.toggle()
            }
        }
        .onLongPressGesture {
            guard canToggle, showsLogo else { return }
            onLongPress?()
        }
        .accessibilityLabel(title)
        .accessibilityHint(onTap != nil ? "Open media" : canToggle ? "Double tap to switch between logo and text title" : "")
        .accessibilityAddTraits(isInteractive ? .isButton : [])
    }

    private var titleText: some View {
        Text(title)
            .font(font)
            .foregroundStyle(.white)
            .lineLimit(lineLimit)
            .minimumScaleFactor(minimumScaleFactor)
    }

    private var aspectRatio: CGFloat? {
        if let ratio = detail.logoAspectRatio, ratio > 0 {
            return CGFloat(ratio)
        }
        if let width = detail.logoWidth, let height = detail.logoHeight, height > 0 {
            return CGFloat(width) / CGFloat(height)
        }
        return nil
    }
}

private struct TitleLogoLayout: Layout {
    let maxLogoHeight: CGFloat
    let aspectRatio: CGFloat?
    let alignment: Alignment

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        return CGSize(width: width, height: logoSize(for: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let size = logoSize(for: bounds.width)
        let x = alignment == .leading
            ? bounds.minX
            : alignment == .trailing
                ? bounds.maxX - size.width
                : bounds.midX - size.width / 2
        let origin = CGPoint(
            x: x,
            y: bounds.minY
        )
        subview.place(
            at: origin,
            proposal: ProposedViewSize(size)
        )
    }

    private func logoSize(for availableWidth: CGFloat) -> CGSize {
        titleLogoSize(
            availableWidth: availableWidth,
            maxLogoHeight: maxLogoHeight,
            aspectRatio: aspectRatio
        )
    }
}

func titleLogoSize(
    availableWidth: CGFloat,
    maxLogoHeight: CGFloat,
    aspectRatio: CGFloat?
) -> CGSize {
    guard availableWidth > 0, let aspectRatio, aspectRatio > 0 else {
        return CGSize(width: availableWidth, height: maxLogoHeight)
    }

    let targetWidth = availableWidth * 0.82
    let preferredHeight = min(
        max(targetWidth / aspectRatio, maxLogoHeight),
        maxLogoHeight * 1.45
    )
    let width = min(availableWidth, preferredHeight * aspectRatio)
    return CGSize(width: width, height: width / aspectRatio)
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    var yearPrefix: String? {
        count >= 4 ? String(prefix(4)) : nil
    }

    /// Every API rating is stars, 0.5-5 (the app sends `X-Spine-Rating-Scale: stars`).
    var starRatingLabel: String {
        guard let stars = Double(self) else { return self }
        return "\(Self.cleanRating(stars))/5"
    }

    /// The nearest half star, 1-10 half steps: "3.75" → 8.
    var starRatingStep: Int {
        min(max(ratingHalfSteps, 1), 10)
    }

    /// Half steps as the stars sent to the API: 9 → "4.5", 0 → nil.
    static func starRatingWire(halfSteps: Int) -> String? {
        halfSteps > 0 ? String(format: "%.1f", Double(halfSteps) / 2) : nil
    }

    var shortDateLabel: String {
        let trimmed = String(prefix(10))
        let input = DateFormatter()
        input.calendar = Calendar(identifier: .gregorian)
        input.locale = Locale(identifier: "en_US_POSIX")
        input.dateFormat = "yyyy-MM-dd"
        guard let date = input.date(from: trimmed) else { return trimmed }

        let output = DateFormatter()
        output.calendar = Calendar(identifier: .gregorian)
        output.locale = Locale.current
        output.dateFormat = "MMM d, yyyy"
        return output.string(from: date)
    }

    var longDateLabel: String {
        LongDateFormatter().string(from: self) ?? self
    }

    var oneDecimalLabel: String {
        guard let value = Double(self) else { return self }
        return String(format: "%.1f", value)
    }

    static func starRatingLabel(forStep step: Int) -> String {
        cleanRating(Double(step) / 2)
    }

    private static func cleanRating(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(value))" : String(format: "%.1f", value)
    }
}

extension ExternalRating {
    var displayValue: String {
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["anilist", "rotten tomatoes", "rottentomatoes"].contains(source.lowercased()) {
            return trimmedValue.hasSuffix("%") ? trimmedValue : "\(trimmedValue)%"
        }
        if source.lowercased() == "hardcover" {
            let displayRating = Double(trimmedValue).map { rawValue in
                let value = rawValue > 5 ? rawValue / 2 : rawValue
                return value.rounded() == value ? "\(Int(value))" : String(format: "%.1f", value)
            } ?? trimmedValue
            return "\(displayRating)/5"
        }
        if trimmedValue.contains("/") || trimmedValue.hasSuffix("%") {
            return trimmedValue
        }
        if let denominator = ratingDenominator ?? maxValue?.nilIfEmpty {
            return "\(trimmedValue)/\(denominator)"
        }
        return trimmedValue
    }

    private var ratingDenominator: String? {
        switch source.lowercased() {
        case "spine", "letterboxd", "hardcover", "google books":
            "5"
        case "imdb":
            "10"
        default:
            nil
        }
    }

    var ratingAssetName: String? {
        switch source.lowercased() {
        case "imdb":
            "RatingIMDb"
        case "tmdb":
            "RatingTMDB"
        case "letterboxd":
            "RatingLetterboxd"
        case "rotten tomatoes":
            rottenTomatoesAssetName
        case "mal", "myanimelist":
            "RatingMAL"
        case "anilist":
            "RatingAniList"
        case "hardcover":
            "RatingHardcover"
        case "goodreads":
            "RatingGoodreads"
        case "metacritic":
            "RatingMetacritic"
        case "steam":
            "RatingSteam"
        case "igdb":
            "RatingIGDB"
        default:
            nil
        }
    }

    private var rottenTomatoesAssetName: String {
        // ponytail: API only sends RT score; use percent thresholds until it sends certification.
        guard let score = value.split(whereSeparator: { !$0.isNumber && $0 != "." }).first.flatMap({ Double($0) }) else {
            return "RatingRottenTomatoes"
        }
        if score <= 59 {
            return "RatingRottenTomatoesRotten"
        }
        if score >= 75 {
            return "RatingRottenTomatoesCertifiedFresh"
        }
        return "RatingRottenTomatoes"
    }
}

extension String {
    /// Just the stars, "3.5" or "4", for places that draw the star themselves.
    var starCount: String? {
        guard let stars = Double(self) else { return nil }
        return Self.cleanRating(stars)
    }

    /// Stars (every API rating, since the app sends `X-Spine-Rating-Scale: stars`) as half steps to the nearest
    /// half star, 0 for none: "4.5" → 9, "3.75" → 8. Imported ratings can sit between half stars; ties round up.
    nonisolated var ratingHalfSteps: Int {
        guard let stars = Double(self), stars > 0 else { return 0 }
        return min(max(Int((stars * 2).rounded()), 0), 10)
    }

    var ratingCountLabel: String {
        switch lowercased() {
        case "letterboxd", "google books", "goodreads":
            "ratings"
        case "rotten tomatoes", "rottentomatoes", "steam":
            "reviews"
        default:
            "votes"
        }
    }

    var ratingAbbreviation: String {
        switch lowercased() {
        case "imdb":
            "IM"
        case "letterboxd":
            "LB"
        case "rotten tomatoes":
            "RT"
        case "tmdb":
            "TM"
        case "hardcover":
            "HC"
        case "goodreads":
            "GR"
        case "igdb":
            "IG"
        case "metacritic":
            "MC"
        case "steam":
            "ST"
        case "mal":
            "MA"
        case "anilist":
            "AL"
        case "mangaupdates":
            "MU"
        case "openlibrary":
            "OL"
        case "google books":
            "Google Books"
        default:
            String(prefix(2)).uppercased()
        }
    }
}

private extension Array where Element == String {
    var joinedOrNil: String? {
        let value = joined(separator: ", ")
        return value.isEmpty ? nil : value
    }
}

extension MediaDetail {
    /// The title as a summary, with your state: for Add to List and a poster's hold menu.
    var listSummary: MediaSummary {
        MediaSummary(
            ref: ref,
            title: title,
            preferredTitle: preferredTitle,
            subtitle: subtitle,
            overview: overview ?? synopsis,
            imageUrl: imageUrl,
            posterUrl: posterUrl,
            customPosterUrl: customPosterUrl,
            backdropUrl: backdropUrl,
            customBackdropUrl: customBackdropUrl,
            posterOrientation: posterOrientation,
            posterAspectRatio: posterAspectRatio,
            posterWidth: posterWidth,
            posterHeight: posterHeight,
            posterAccentColor: posterAccentColor,
            releaseDate: releaseDate,
            defaultSource: defaultSource,
            userState: userState
        )
    }
}

private struct LongDateFormatter {
    private let isoFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private let displayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale.current
        formatter.dateFormat = "MMMM d, yyyy"
        return formatter
    }()

    func string(from raw: String) -> String? {
        let trimmed = String(raw.prefix(10))
        guard let date = isoFormatter.date(from: trimmed) else { return nil }
        return displayFormatter.string(from: date)
    }
}

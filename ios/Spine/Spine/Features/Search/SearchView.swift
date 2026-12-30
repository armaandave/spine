import SwiftUI

struct RecentSearch: Codable, Equatable, Hashable {
    let text: String
    let mediaType: String

    func matches(_ other: RecentSearch) -> Bool {
        text.caseInsensitiveCompare(other.text) == .orderedSame && mediaType == other.mediaType
    }

    static func decodeList(from string: String, fallbackMediaType: String) -> [RecentSearch] {
        guard let data = string.data(using: .utf8) else { return [] }
        if let searches = try? JSONDecoder().decode([RecentSearch].self, from: data) {
            return searches
        }
        if let legacy = try? JSONDecoder().decode([String].self, from: data) {
            return legacy.map { RecentSearch(text: $0, mediaType: fallbackMediaType) }
        }
        return []
    }
}

@MainActor
@Observable
final class SearchViewModel {
    /// Search's last lens, after the media types: people instead of media.
    static let usersScope = "users"

    var query = ""
    var mediaTypes = APIConstants.fallbackMediaTypes
    var results: [MediaSummary] = []
    var users: [SocialUser] = []
    var isLoading = false
    var errorMessage: String?
    var unavailableMediaTypes: [String] = []
    /// The types whose titles are in, as All's list fills.
    private(set) var arrivedMediaTypes: Set<String> = []
    /// The search has everything it will get.
    private(set) var isAnswered = false
    var resultRevision = 0

    private let mediaRepository: MediaRepository
    private let socialRepository: SocialRepository?
    private let onUnauthorized: () -> Void
    private var searchID = 0
    /// The last search started, which `arrivedMediaTypes` and `isAnswered` are about, and the one whose rows are on
    /// screen.
    private var currentSearch: String?
    private var shownSearch: String?

    /// `rememberedMediaTypes`: the kinds you have on, as last remembered, so the picker and the lists open on them
    /// instead of on every kind until the server answers.
    init(
        mediaRepository: MediaRepository,
        socialRepository: SocialRepository? = nil,
        rememberedMediaTypes: [String]? = nil,
        onUnauthorized: @escaping () -> Void
    ) {
        self.mediaRepository = mediaRepository
        self.socialRepository = socialRepository
        self.onUnauthorized = onUnauthorized
        if let remembered = rememberedMediaTypes.map(Self.enabledMediaTypes(from:)), !remembered.isEmpty {
            mediaTypes = remembered
        }
    }

    static func lensMediaTypes(from mediaTypes: [String]) -> [String] {
        let filtered = enabledMediaTypes(from: mediaTypes)
        return filtered.isEmpty ? APIConstants.fallbackMediaTypes : filtered
    }

    static func enabledMediaTypes(from mediaTypes: [String]) -> [String] {
        mediaTypes.filter { !["episode", "season"].contains($0) }
    }

    static func allSearchScopes(from mediaTypes: [String]) -> [String] {
        [APIConstants.allMedia] + enabledMediaTypes(from: mediaTypes)
    }

    /// The tabs under the field: only the kinds a picker takes when it takes some, else All, the kinds you have on,
    /// and People where the search has them.
    static func tabs(for mediaTypes: [String], supportedMediaTypes: [String]?, includesUsers: Bool) -> [String] {
        supportedMediaTypes ?? allSearchScopes(from: mediaTypes) + (includesUsers ? [usersScope] : [])
    }

    /// The tab a search opens on: All, or for a picker that takes only some kinds the last one used if it's one of them,
    /// else its first.
    static func openingTab(supportedMediaTypes: [String]?, lastUsed: String) -> String {
        guard let supportedMediaTypes else { return APIConstants.allMedia }
        return supportedMediaTypes.contains(lastUsed) ? lastUsed : supportedMediaTypes.first ?? lastUsed
    }

    /// Books alone can be scanned, and only where a title opens its page instead of being picked.
    static func showsBookScan(tab: String, opensPages: Bool) -> Bool {
        opensPages && tab == "book"
    }

    func loadMeta() async {
        do {
            let meta = try await mediaRepository.meta()
            mediaTypes = meta.enabledMediaTypes.map(Self.enabledMediaTypes(from:))
                ?? Self.lensMediaTypes(from: meta.mediaTypes)
        } catch {
            mediaTypes = Self.lensMediaTypes(from: APIConstants.fallbackMediaTypes)
        }
    }

    func clear() {
        searchID += 1
        query = ""
        results = []
        users = []
        errorMessage = nil
        unavailableMediaTypes = []
        currentSearch = nil
        shownSearch = nil
        isLoading = false
    }

    func search(_ text: String? = nil, mediaType: String) async {
        let trimmed = (text ?? query).trimmingCharacters(in: .whitespacesAndNewlines)
        searchID += 1
        let currentSearchID = searchID
        query = trimmed

        guard !trimmed.isEmpty else {
            results = []
            users = []
            unavailableMediaTypes = []
            currentSearch = nil
            shownSearch = nil
            return
        }

        // The same search again, as coming back from a title's page runs, only brings its rows up to date.
        let search = "\(mediaType) \(trimmed)"
        if search != currentSearch {
            currentSearch = search
            isAnswered = false
            arrivedMediaTypes = []
            unavailableMediaTypes = []
        }
        isLoading = !isAnswered
        errorMessage = nil
        defer {
            if currentSearchID == searchID {
                isLoading = false
            }
        }

        do {
            if mediaType == APIConstants.allMedia {
                try await searchAllMedia(trimmed, as: search, searchID: currentSearchID)
                return
            }
            var found: [MediaSummary] = []
            var foundUsers: [SocialUser] = []
            if mediaType == Self.usersScope, let socialRepository {
                foundUsers = try await socialRepository.searchUsers(query: trimmed)
            } else {
                found = try await mediaRepository.search(query: trimmed, mediaType: mediaType)
            }
            guard currentSearchID == searchID else { return }
            show(found, users: foundUsers, for: search)
            isAnswered = true
        } catch is CancellationError {
            return
        } catch {
            guard currentSearchID == searchID else { return }
            if search != shownSearch {
                errorMessage = error.localizedDescription
            } else if !arrivedMediaTypes.isEmpty {
                // All's rows stay, and the types that never came in couldn't be searched.
                unavailableMediaTypes = mediaTypes.filter { !arrivedMediaTypes.contains($0) }
            }
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// Shows All's list as soon as it has titles, and again each time more types are in.
    private func searchAllMedia(_ text: String, as search: String, searchID currentSearchID: Int) async throws {
        for try await list in mediaRepository.searchAllInSteps(query: text) {
            guard currentSearchID == searchID else { return }
            let isWhole = list.pendingMediaTypes.isEmpty
            if isWhole || !list.results.isEmpty {
                show(list.results, for: search)
            }
            arrivedMediaTypes = Set(mediaTypes).subtracting(list.pendingMediaTypes + list.unavailableMediaTypes)
            if isWhole {
                withAnimation(.smooth(duration: 0.35)) { unavailableMediaTypes = list.unavailableMediaTypes }
                isAnswered = true
                // Who made each title can still come after this, in one more list.
                isLoading = false
            }
        }
        // A stream cut short just ends, and so does one whose search was called off.
        if !isAnswered, !Task.isCancelled, currentSearchID == searchID {
            throw APIError.invalidResponse
        }
    }

    /// A new search's first rows fade in. Its later lists change those rows in place.
    private func show(_ found: [MediaSummary], users foundUsers: [SocialUser] = [], for search: String) {
        users = foundUsers
        if search == shownSearch {
            withAnimation(.smooth(duration: 0.35)) { results = found }
        } else {
            shownSearch = search
            results = found
            resultRevision += 1
        }
    }
}

struct SearchView: View {
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let diaryRepository: DiaryRepository
    private let listRepository: ListRepository
    private let peopleRepository: PeopleRepository
    private let socialRepository: SocialRepository
    private let mediaLensStore: MediaLensStore
    private let currentUserId: Int?
    private let enabledMediaTypes: [String]?
    private let selectedTab: AppTab
    private let focusRequest: Int
    private let findPeopleRequest: Int
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void
    private let picker: SearchPicker?

    @MainActor
    init(
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        diaryRepository: DiaryRepository,
        listRepository: ListRepository? = nil,
        peopleRepository: PeopleRepository? = nil,
        socialRepository: SocialRepository? = nil,
        mediaLensStore: MediaLensStore? = nil,
        currentUserId: Int? = nil,
        enabledMediaTypes: [String]? = nil,
        selectedTab: AppTab = .search,
        focusRequest: Int = 0,
        findPeopleRequest: Int = 0,
        onSelectTab: @escaping (AppTab) -> Void = { _ in },
        onUnauthorized: @escaping () -> Void = {},
        picker: SearchPicker? = nil
    ) {
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.diaryRepository = diaryRepository
        self.listRepository = listRepository ?? AppRepositories.current().lists
        self.peopleRepository = peopleRepository ?? AppRepositories.current().people
        self.socialRepository = socialRepository ?? AppRepositories.current().social
        self.mediaLensStore = mediaLensStore ?? MediaLensStore()
        self.currentUserId = currentUserId
        self.enabledMediaTypes = enabledMediaTypes
        self.selectedTab = selectedTab
        self.focusRequest = focusRequest
        self.findPeopleRequest = findPeopleRequest
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        self.picker = picker
    }

    var body: some View {
        SearchViewContainer(
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            diaryRepository: diaryRepository,
            listRepository: listRepository,
            peopleRepository: peopleRepository,
            socialRepository: socialRepository,
            mediaLensStore: mediaLensStore,
            currentUserId: currentUserId,
            enabledMediaTypes: enabledMediaTypes,
            selectedTab: selectedTab,
            focusRequest: focusRequest,
            findPeopleRequest: findPeopleRequest,
            onSelectTab: onSelectTab,
            onUnauthorized: onUnauthorized,
            picker: picker
        )
    }
}

/// The Search tab opened to choose a title: the same screen under a bar with Cancel, where a tap on a title, in the
/// results or in a list, chooses it instead of opening its page.
struct SearchPicker {
    let title: String
    /// The kinds it takes: the only tabs, lists and results it shows.
    let mediaTypes: [String]
    let onCancel: () -> Void
    let onPick: (MediaSummary) -> Void
}

extension EnvironmentValues {
    /// Set while Search is choosing a title: what a tap on a title in a list's page does instead of opening it.
    @Entry var pickSearchTitle: ((MediaSummary) -> Void)?
}

/// Owns detail presentation so neither search typing nor results updates touch `MediaDetailView`.
private struct SearchViewContainer: View {
    @Environment(\.appNavigationState) private var appNavigationState
    @State private var selectedRef: MediaRef?
    @State private var selectedFeaturedList: FeaturedListSelection?
    @State private var focusesSearchOnDismiss = false
    @Namespace private var featuredZoom
    @State private var returnFocusRequest = 0
    @State private var bookScan: SearchBookScanModel?
    /// The book a scan found, opened once the scanner has gone.
    @State private var scannedBook: MediaRef?

    let mediaRepository: MediaRepository
    let trackingRepository: TrackingRepository
    let diaryRepository: DiaryRepository
    let listRepository: ListRepository
    let peopleRepository: PeopleRepository
    let socialRepository: SocialRepository
    let mediaLensStore: MediaLensStore
    let currentUserId: Int?
    let enabledMediaTypes: [String]?
    let selectedTab: AppTab
    let focusRequest: Int
    let findPeopleRequest: Int
    let onSelectTab: (AppTab) -> Void
    let onUnauthorized: () -> Void
    let picker: SearchPicker?

    var body: some View {
        SearchViewContent(
            mediaRepository: mediaRepository,
            listRepository: listRepository,
            socialRepository: socialRepository,
            mediaLensStore: mediaLensStore,
            enabledMediaTypes: enabledMediaTypes,
            focusRequest: focusRequest + returnFocusRequest,
            findPeopleRequest: findPeopleRequest,
            supportedMediaTypes: picker?.mediaTypes,
            title: picker?.title ?? "Search",
            onCancel: picker?.onCancel,
            onUnauthorized: onUnauthorized,
            onFeaturedList: { selectedFeaturedList = $0 },
            onSelect: { media in
                if let picker {
                    picker.onPick(media)
                } else {
                    selectedRef = media.ref
                }
            },
            onScanBook: picker == nil ? {
                bookScan = SearchBookScanModel(mediaRepository: mediaRepository, onUnauthorized: onUnauthorized)
            } : nil,
            isShowingPage: selectedRef != nil || selectedFeaturedList != nil,
            rootDestinations: { root in AnyView(destinations(root)) }
        )
        .environment(\.featuredZoomNamespace, featuredZoom)
        .environment(\.pickSearchTitle, picker?.onPick)
        .fullScreenCover(
            isPresented: Binding(get: { bookScan != nil }, set: { if !$0 { bookScan = nil } }),
            onDismiss: openScannedBook
        ) {
            if let bookScan {
                BookScannerView(viewModel: bookScan) { book in
                    scannedBook = book
                    self.bookScan = nil
                }
            }
        }
        .onChange(of: appNavigationState?.returnToSearchRequest) {
            focusesSearchOnDismiss = true
        }
    }

    private func openScannedBook() {
        guard let book = scannedBook else { return }
        scannedBook = nil
        selectedRef = book
    }

    /// The pages Search opens, pushed on its stack (`SearchViewContent` puts these on the stack's first page).
    private func destinations(_ root: AnyView) -> some View {
        root
            .pushDestination(item: $selectedRef, onDismiss: focusSearchIfReturning) { ref in
                MediaDetailCover(
                    ref: ref,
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
            .pushDestination(item: $selectedFeaturedList, onDismiss: focusSearchIfReturning) { selection in
                let repositories = AppRepositories.current()
                ProfileListDetailView(
                    listId: selection.card.id,
                    featured: selection.card,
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
                .navigationTransition(.zoom(sourceID: selection.id, in: featuredZoom))
            }
    }

    /// Focus only after the page has gone back, so the search field is on screen.
    private func focusSearchIfReturning() {
        guard focusesSearchOnDismiss else { return }
        focusesSearchOnDismiss = false
        returnFocusRequest += 1
    }
}

/// Thin wrapper so `MediaDetailView` is only constructed when the page is actually opened.
private struct MediaDetailCover: View {
    let ref: MediaRef
    let mediaRepository: MediaRepository
    let trackingRepository: TrackingRepository
    let diaryRepository: DiaryRepository
    let listRepository: ListRepository
    let peopleRepository: PeopleRepository
    let currentUserId: Int?
    let selectedTab: AppTab
    let onSelectTab: (AppTab) -> Void
    let onUnauthorized: () -> Void

    var body: some View {
        MediaDetailView(
            ref: ref,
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
}

/// Your profile's backdrop, from holding it or from Settings › Profile: chosen in the Search tab, as Home's picture is.
struct ProfileBackdropSearchView: View {
    let profile: UserProfile?
    let mediaRepository: MediaRepository
    let profileRepository: ProfileRepository
    let onUnauthorized: () -> Void
    let onSaved: (ProfileBackdropSaveResponse) -> Void

    var body: some View {
        let repositories = AppRepositories.current()
        BackdropSearchView(
            title: "Profile Backdrop",
            mediaTypes: ProfileFavorites.backdropTypes,
            unsupportedNote: "can’t be your backdrop. Pick a movie, show or game.",
            mediaRepository: mediaRepository,
            trackingRepository: repositories.tracking,
            diaryRepository: repositories.diary,
            listRepository: repositories.lists,
            peopleRepository: repositories.people,
            socialRepository: repositories.social,
            currentUserId: profile?.id,
            selectedTab: .profile,
            currentBackdropURL: profile?.profileBackdropUrl,
            onUnauthorized: onUnauthorized
        ) { ref, url in
            onSaved(try await profileRepository.saveProfileBackdrop(ref: ref, backdropURL: url))
        }
    }
}

/// Holding Home's picture or your profile's: the Search tab itself, featured lists first, with only the kinds whose
/// backdrops it can show, to choose the title whose backdrop it does.
struct BackdropSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selectedMedia: MediaSummary?
    /// The kind of a picked title that has no backdrops to offer, for the message saying so: a list can hold other kinds
    /// beside the tab's own.
    @State private var unsupportedMediaType: String?
    /// Its own, so choosing a kind here doesn't change Library's.
    @State private var mediaLensStore = MediaLensStore(
        defaults: UserDefaults(suiteName: "BackdropSearch") ?? .standard
    )

    let title: String
    let mediaTypes: [String]
    /// What the message says after the kind's name when a title isn't one of `mediaTypes`.
    let unsupportedNote: String
    let mediaRepository: MediaRepository
    let trackingRepository: TrackingRepository
    let diaryRepository: DiaryRepository
    let listRepository: ListRepository
    let peopleRepository: PeopleRepository
    let socialRepository: SocialRepository
    let currentUserId: Int?
    let selectedTab: AppTab
    let currentBackdropURL: String?
    let onUnauthorized: () -> Void
    let save: (MediaRef, String) async throws -> Void

    var body: some View {
        SearchView(
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            diaryRepository: diaryRepository,
            listRepository: listRepository,
            peopleRepository: peopleRepository,
            socialRepository: socialRepository,
            mediaLensStore: mediaLensStore,
            currentUserId: currentUserId,
            selectedTab: selectedTab,
            onUnauthorized: onUnauthorized,
            picker: SearchPicker(title: title, mediaTypes: mediaTypes, onCancel: { dismiss() }, onPick: pick)
        )
        .fullScreenCover(item: $selectedMedia) { media in
            BackdropPickerView(
                ref: media.ref,
                currentBackdropURL: currentBackdropURL,
                mediaRepository: mediaRepository,
                onUnauthorized: onUnauthorized,
                saveAction: save
            ) {
                dismiss()
            }
        }
        .alert(
            "No Backdrops",
            isPresented: Binding(get: { unsupportedMediaType != nil }, set: { if !$0 { unsupportedMediaType = nil } }),
            presenting: unsupportedMediaType
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { mediaType in
            Text("\(MediaTypeTheme.theme(for: mediaType).displayName) \(unsupportedNote)")
        }
    }

    private func pick(_ media: MediaSummary) {
        if mediaTypes.contains(media.ref.mediaType) {
            selectedMedia = media
        } else {
            unsupportedMediaType = media.ref.mediaType
        }
    }
}

/// Hall of Fame's Add Favorite and Change Favorite: the Search tab's own search, every type you track.
/// Changing a pick also offers Remove.
struct HallOfFameSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mediaLensStore = MediaLensStore(
        defaults: UserDefaults(suiteName: "HallOfFameSearch") ?? .standard
    )

    let title: String
    let mediaRepository: MediaRepository
    let onUnauthorized: () -> Void
    let onSelect: (MediaSummary) -> Void
    var onRemove: (() -> Void)?

    var body: some View {
        SearchViewContent(
            mediaRepository: mediaRepository,
            mediaLensStore: mediaLensStore,
            title: title,
            onCancel: { dismiss() },
            onRemove: onRemove.map { remove in
                {
                    remove()
                    dismiss()
                }
            },
            onUnauthorized: onUnauthorized,
            onSelect: { media in
                onSelect(media)
                dismiss()
            }
        )
    }
}

/// The Search tab's search. Pickers wrap it too (Hall of Fame, backdrops, a list's Add Titles), so every place you
/// search for a title looks and works the same.
struct SearchViewContent: View {
    @State private var viewModel: SearchViewModel
    @State private var isSearchActive = false
    @State private var draftText = ""
    /// The type bar shows what's in while All is searched, and for a moment after, so the last ones are seen to land.
    @State private var showsLoadedTypes = false
    @State private var recentMedia: [MediaSummary] = []
    @State private var featuredStore: FeaturedListsStore?
    /// A type's lists page shows its art behind the field and the type bar, from under the status bar.
    @State private var featuredTop = FeaturedTopArt()
    @State private var searchBarHeight: CGFloat = 96
    @State private var selectedSearchType: String
    @State private var handledFindPeopleRequest = 0
    /// Tapping Search again on its first page puts the cursor in the box.
    @State private var reselectFocusRequest = 0
    @AppStorage("recentMedia") private var recentMediaData = "[]"

    let mediaLensStore: MediaLensStore
    let focusRequest: Int
    let findPeopleRequest: Int
    /// Only the Search tab has the Users lens.
    let includesUsers: Bool
    let supportedMediaTypes: [String]?
    let title: String
    /// A line under the title, saying what the picker is picking for.
    let subtitle: String?
    /// The round ✕ beside the box, which leaves searching. A picker opened on one title's search turns it off.
    let showsSearchDismiss: Bool
    let onCancel: (() -> Void)?
    /// A Remove button beside Cancel, for a picker that is changing something already picked.
    let onRemove: (() -> Void)?
    /// ✓ in the bar, for a picker that picks several titles and closes when you're done.
    let onDone: (() -> Void)?
    /// Picking several titles: each row says whether it's picked, and a tap (`onSelect`) picks it or takes it back.
    let isPicked: ((MediaSummary) -> Bool)?
    let onFeaturedList: (FeaturedListSelection) -> Void
    let onSelect: (MediaSummary) -> Void
    /// Scans a book, from the field while Books is picked.
    let onScanBook: (() -> Void)?
    /// A title or list opened from here is on screen: the search stays as it was for coming back to it.
    let isShowingPage: Bool
    /// Adds the pages the stack's first page opens (only the Search tab opens any).
    let rootDestinations: (AnyView) -> AnyView

    init(
        mediaRepository: MediaRepository,
        listRepository: ListRepository? = nil,
        socialRepository: SocialRepository? = nil,
        mediaLensStore: MediaLensStore,
        enabledMediaTypes: [String]? = nil,
        focusRequest: Int = 0,
        findPeopleRequest: Int = 0,
        supportedMediaTypes: [String]? = nil,
        title: String = "Search",
        subtitle: String? = nil,
        /// Typed into the box when it opens, so a picker can open already searching.
        initialQuery: String = "",
        showsSearchDismiss: Bool = true,
        onCancel: (() -> Void)? = nil,
        onRemove: (() -> Void)? = nil,
        onDone: (() -> Void)? = nil,
        isPicked: ((MediaSummary) -> Bool)? = nil,
        onUnauthorized: @escaping () -> Void,
        onFeaturedList: @escaping (FeaturedListSelection) -> Void = { _ in },
        onSelect: @escaping (MediaSummary) -> Void,
        onScanBook: (() -> Void)? = nil,
        isShowingPage: Bool = false,
        rootDestinations: @escaping (AnyView) -> AnyView = { $0 }
    ) {
        _viewModel = State(initialValue: SearchViewModel(
            mediaRepository: mediaRepository,
            socialRepository: socialRepository,
            rememberedMediaTypes: enabledMediaTypes,
            onUnauthorized: onUnauthorized
        ))
        _selectedSearchType = State(initialValue: SearchViewModel.openingTab(
            supportedMediaTypes: supportedMediaTypes, lastUsed: mediaLensStore.selectedMediaType
        ))
        _featuredStore = State(initialValue: listRepository.map {
            FeaturedListsStore(repository: $0, onUnauthorized: onUnauthorized)
        })
        self.mediaLensStore = mediaLensStore
        self.focusRequest = focusRequest
        self.findPeopleRequest = findPeopleRequest
        includesUsers = socialRepository != nil && supportedMediaTypes == nil
        self.supportedMediaTypes = supportedMediaTypes
        self.title = title
        self.subtitle = subtitle
        _draftText = State(initialValue: initialQuery)
        self.showsSearchDismiss = showsSearchDismiss
        self.onCancel = onCancel
        self.onRemove = onRemove
        self.onDone = onDone
        self.isPicked = isPicked
        self.onFeaturedList = onFeaturedList
        self.onSelect = onSelect
        self.onScanBook = onScanBook
        self.isShowingPage = isShowingPage
        self.rootDestinations = rootDestinations
    }

    var body: some View {
        ZStack {
            NavigationStack {
                VStack(spacing: 0) {
                    MediaSearchBar(
                        text: $draftText,
                        selectedMediaType: selectedMediaTypeBinding,
                        availableTypes: availableSearchTypes,
                        // One kind leaves nothing to pick between.
                        showsMediaLens: availableSearchTypes.count > 1,
                        onLensSelect: pickKind,
                        onSearch: { text in
                            search(text)
                        },
                        onClear: {
                            viewModel.clear()
                        },
                        isActive: isSearchActive,
                        isLoading: isSearchPending,
                        loadedTypes: loadedTypes,
                        showsDismiss: showsSearchDismiss,
                        // Out of searching: Recently opened gives way to the lists again.
                        onDismiss: {
                            isSearchActive = false
                        },
                        onFocusChange: { focused in
                            if focused {
                                isSearchActive = true
                            }
                        },
                        focusRequest: focusRequest + reselectFocusRequest,
                        onScan: SearchViewModel.showsBookScan(tab: selectedSearchType, opensPages: onScanBook != nil)
                            ? onScanBook : nil
                    )
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { searchBarHeight = $0 }

                    Group {
                        if selectedSearchType == SearchViewModel.usersScope {
                            UserSearchResults(query: viewModel.query, users: viewModel.users, isLoading: viewModel.isLoading)
                        } else {
                            SearchResultsSection(
                                query: viewModel.query,
                                selectedMediaType: selectedSearchType,
                                results: viewModel.results,
                                resultRevision: viewModel.resultRevision,
                                isLoading: viewModel.isLoading,
                                errorMessage: viewModel.errorMessage,
                                unavailableMediaTypes: viewModel.unavailableMediaTypes,
                                showsMediaTypes: selectedSearchType == APIConstants.allMedia,
                                isSearchActive: isSearchActive,
                                recentMedia: recentMedia,
                                featuredStore: featuredStore,
                                featuredTop: featuredTop,
                                enabledMediaTypes: viewModel.mediaTypes,
                                isPicked: isPicked,
                                onFeaturedList: onFeaturedList,
                                onPickKind: pickKind,
                                onRecentMedia: { media in
                                    saveRecentMedia(media)
                                    onSelect(media)
                                },
                                onSelect: { media in
                                    saveRecentMedia(media)
                                    onSelect(media)
                                }
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // Down past the type page's plate, which sits under the field and the type bar.
                .background(alignment: .top) {
                    LibraryBlurredTop(
                        url: showsTypeLists ? featuredTop.url : nil,
                        scroll: featuredTop.scroll,
                        height: searchBarHeight + FeaturedKindLayout.artBelowPage
                    )
                    .animation(.smooth(duration: 0.35), value: showsTypeLists)
                }
                .background(Color.black)
                .mediaLensAtmosphere(theme: currentTheme)
                .navigationTitle(title)
                .navigationSubtitle(subtitle ?? "")
                .navigationBarTitleDisplayMode(.inline)
                // The Search tab has no title: the box sits at the top (a picker keeps its bar and Cancel).
                .toolbar(isSearchTab && onCancel == nil ? .hidden : .automatic, for: .navigationBar)
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .toolbar {
                    if let onCancel {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel", action: onCancel)
                        }
                    }
                    if let onRemove {
                        ToolbarItem(placement: .destructiveAction) {
                            Button("Remove", role: .destructive, action: onRemove)
                        }
                    }
                    if let onDone {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(role: .confirm, action: onDone) {
                                Label("Done", systemImage: "checkmark")
                            }
                        }
                    }
                }
                .task {
                    if let supportedMediaTypes {
                        viewModel.mediaTypes = supportedMediaTypes
                    } else {
                        await viewModel.loadMeta()
                    }
                    validateSelectedMediaType()
                    loadRecentMedia()
                }
                .onChange(of: recentMediaData) { _, _ in loadRecentMedia() }
                // Initial too: Home's Find People can be what first opens the Search tab.
                .onChange(of: findPeopleRequest, initial: true) {
                    guard includesUsers, findPeopleRequest != handledFindPeopleRequest else { return }
                    handledFindPeopleRequest = findPeopleRequest
                    selectedMediaTypeBinding.wrappedValue = SearchViewModel.usersScope
                    Task { await searchCurrentQuery(mediaType: SearchViewModel.usersScope) }
                }
                .onReceive(NotificationCenter.default.publisher(for: .profileDidUpdate)) { notification in
                    guard allowsAllMediaSearch,
                          let profile = notification.userInfo?["profile"] as? UserProfile else { return }
                    viewModel.mediaTypes = SearchViewModel.enabledMediaTypes(from: profile.preferences.enabledMediaTypes)
                    validateSelectedMediaType()
                    loadRecentMedia()
                    Task { await searchCurrentQuery(mediaType: selectedSearchType) }
                }
                .onDisappear {
                    if !isShowingPage {
                        isSearchActive = false
                    }
                }
                .task(id: draftText) {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled else { return }
                    await viewModel.search(draftText, mediaType: selectedSearchType)
                }
                .task(id: isSearchPending) {
                    if !isSearchPending {
                        try? await Task.sleep(for: .milliseconds(700))
                        guard !Task.isCancelled else { return }
                    }
                    showsLoadedTypes = isSearchPending
                }
                .modifier(RootDestinations(add: rootDestinations))
                .navigationPage(.root) { reselectFocusRequest += 1 }
            }
            .background(Color.black)
        }
        // A picker (it has Cancel or ✓) chooses a title; only Search itself has hold menus on its posters.
        .environment(\.posterHoldMenusEnabled, onCancel == nil && onDone == nil)
    }

    private var currentTheme: MediaTypeTheme {
        mediaLensStore.theme(for: selectedSearchType)
    }

    /// The Search tab itself, or a picker that is all of it (a backdrop's): only they have the lists to show.
    private var isSearchTab: Bool {
        featuredStore != nil
    }

    /// One type's lists are on the page (not typing, not every kind, not people): their art shows behind the field.
    private var showsTypeLists: Bool {
        isSearchTab && !isSearchActive && draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && selectedSearchType != APIConstants.allMedia && selectedSearchType != SearchViewModel.usersScope
    }

    private var typedText: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// From the first letter typed until everything is in.
    private var isSearchPending: Bool {
        !typedText.isEmpty && (viewModel.isLoading || typedText != viewModel.query)
    }

    /// The types All's search has in, and People, which it doesn't search, along with the last of them.
    private var loadedTypes: Set<String>? {
        guard showsLoadedTypes, selectedSearchType == APIConstants.allMedia, !typedText.isEmpty,
              viewModel.errorMessage == nil else { return nil }
        guard typedText == viewModel.query else { return [] }
        return viewModel.arrivedMediaTypes.union(viewModel.isAnswered ? [SearchViewModel.usersScope] : [])
    }

    private var allowsAllMediaSearch: Bool {
        supportedMediaTypes == nil
    }

    private var availableSearchTypes: [String] {
        SearchViewModel.tabs(
            for: viewModel.mediaTypes, supportedMediaTypes: supportedMediaTypes, includesUsers: includesUsers
        )
    }

    private var selectedMediaTypeBinding: Binding<String> {
        Binding(
            get: { selectedSearchType },
            set: {
                selectedSearchType = $0
                // The lens store is shared with Library, which has no Users lens.
                if $0 != APIConstants.allMedia, $0 != SearchViewModel.usersScope {
                    mediaLensStore.setMediaType($0)
                }
                loadRecentMedia()
            }
        )
    }

    private func search(_ text: String, mediaType: String? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let type = mediaType ?? selectedSearchType
        Task { await viewModel.search(trimmed, mediaType: type) }
    }

    private func searchCurrentQuery(mediaType: String) async {
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        await viewModel.search(trimmed, mediaType: mediaType)
    }

    /// Picks a media type, from the picker or a big word on the opening page: the picker's lens slides to it, the
    /// page shows that type, and any typed text searches it.
    private func pickKind(_ mediaType: String) {
        // The picker has set it already; a big word on the lists hasn't.
        if selectedMediaTypeBinding.wrappedValue != mediaType {
            selectedMediaTypeBinding.wrappedValue = mediaType
        }
        Task { await searchCurrentQuery(mediaType: mediaType) }
    }

    private func validateSelectedMediaType() {
        if allowsAllMediaSearch {
            if selectedSearchType != APIConstants.allMedia,
               !(includesUsers && selectedSearchType == SearchViewModel.usersScope),
               !viewModel.mediaTypes.contains(selectedSearchType) {
                selectedSearchType = APIConstants.allMedia
            }
        } else {
            selectedSearchType = mediaLensStore.validateSelection(in: viewModel.mediaTypes)
        }
    }

    private func loadRecentMedia() {
        let enabled = supportedMediaTypes ?? viewModel.mediaTypes
        recentMedia = RecentMedia.decodeList(from: recentMediaData, supportedMediaTypes: enabled)
        if selectedSearchType != APIConstants.allMedia {
            recentMedia = recentMedia.filter { $0.ref.mediaType == selectedSearchType }
        }
    }

    private func saveRecentMedia(_ media: MediaSummary) {
        // Picking several titles isn't opening them: the titles on screen stay where they are under your finger.
        guard isPicked == nil else { return }
        var mediaItems = RecentMedia.decodeList(from: recentMediaData).filter { $0.ref != media.ref }
        mediaItems.insert(media, at: 0)
        mediaItems = Array(mediaItems.prefix(8))
        if let data = try? JSONEncoder().encode(mediaItems),
           let string = String(data: data, encoding: .utf8) {
            recentMediaData = string
            loadRecentMedia()
        }
    }
}

private struct RootDestinations: ViewModifier {
    let add: (AnyView) -> AnyView

    func body(content: Content) -> some View {
        add(AnyView(content))
    }
}

enum RecentMedia {
    static func decodeList(from string: String, supportedMediaTypes: [String]? = nil) -> [MediaSummary] {
        let media = (try? JSONDecoder().decode([MediaSummary].self, from: Data(string.utf8))) ?? []
        guard let supportedMediaTypes else { return media }
        return media.filter { supportedMediaTypes.contains($0.ref.mediaType) }
    }
}

private struct SearchResultsSection: View {
    private enum ContentPhase: Hashable {
        case error
        case results(Int)
        case loading
        case prompt
        case noResults
        case recent
        case featured(String)
    }

    let query: String
    let selectedMediaType: String
    let results: [MediaSummary]
    let resultRevision: Int
    let isLoading: Bool
    let errorMessage: String?
    let unavailableMediaTypes: [String]
    let showsMediaTypes: Bool
    let isSearchActive: Bool
    let recentMedia: [MediaSummary]
    let featuredStore: FeaturedListsStore?
    let featuredTop: FeaturedTopArt
    let enabledMediaTypes: [String]
    let isPicked: ((MediaSummary) -> Bool)?
    let onFeaturedList: (FeaturedListSelection) -> Void
    let onPickKind: (String) -> Void
    let onRecentMedia: (MediaSummary) -> Void
    let onSelect: (MediaSummary) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if !unavailableMediaTypes.isEmpty {
                MediaSearchWarning(mediaTypes: unavailableMediaTypes)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }

            ZStack {
                // Clear: the page behind is black, and a type's lists show their art through it.
                Color.clear

                content
                    .spineContentTransition(value: contentPhase)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let error = errorMessage {
            ContentUnavailableView("Search failed", systemImage: "exclamationmark.triangle", description: Text(error))
        } else if !results.isEmpty {
            SearchResultsList(
                results: results,
                query: query,
                showsMediaTypes: showsMediaTypes,
                isPicked: isPicked,
                onSelect: onSelect
            )
        } else {
            SearchEmptyState(
                query: query,
                selectedMediaType: selectedMediaType,
                isLoading: isLoading,
                showsMediaTypes: showsMediaTypes,
                isSearchActive: isSearchActive,
                recentMedia: recentMedia,
                featuredStore: featuredStore,
                featuredTop: featuredTop,
                enabledMediaTypes: enabledMediaTypes,
                isPicked: isPicked,
                onFeaturedList: onFeaturedList,
                onPickKind: onPickKind,
                onRecentMedia: onRecentMedia
            )
        }
    }

    private var contentPhase: ContentPhase {
        if errorMessage != nil { return .error }
        if !results.isEmpty { return .results(resultRevision) }
        if isLoading { return .loading }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .noResults }
        if featuredStore != nil, !isSearchActive { return .featured(selectedMediaType) }
        return recentMedia.isEmpty ? .prompt : .recent
    }
}

private struct SearchEmptyState: View {
    let query: String
    let selectedMediaType: String
    let isLoading: Bool
    let showsMediaTypes: Bool
    let isSearchActive: Bool
    let recentMedia: [MediaSummary]
    let featuredStore: FeaturedListsStore?
    let featuredTop: FeaturedTopArt
    let enabledMediaTypes: [String]
    let isPicked: ((MediaSummary) -> Bool)?
    let onFeaturedList: (FeaturedListSelection) -> Void
    let onPickKind: (String) -> Void
    let onRecentMedia: (MediaSummary) -> Void

    var body: some View {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isLoading {
            SearchNoResultsState(query: query, selectedMediaType: selectedMediaType)
        } else if let featuredStore, !isSearchActive {
            FeaturedLanding(
                store: featuredStore,
                selectedMediaType: selectedMediaType,
                enabledMediaTypes: enabledMediaTypes,
                top: featuredTop,
                onSelect: onFeaturedList,
                onPickKind: onPickKind
            )
        } else if recentMedia.isEmpty {
            ContentUnavailableView("Search Spine", systemImage: "magnifyingglass", description: Text("Enter a title to find media."))
        } else {
            // The titles you opened last, laid out exactly as results are: no heading, starting under the picker.
            SearchResultsList(
                results: recentMedia,
                query: "",
                showsMediaTypes: showsMediaTypes,
                isPicked: isPicked,
                onSelect: onRecentMedia
            )
        }
    }
}

// Unused since the featured shelves replaced it; remove once the list-media-types branch, which edits it, lands.
private struct FeaturedListsDiscovery: View {
    let lists: [CustomListSummary]
    let isLoading: Bool
    let errorMessage: String?
    let onSelect: (Int) -> Void

    var body: some View {
        if isLoading, lists.isEmpty {
            ProgressView("Loading featured lists…")
                .tint(.white)
        } else if let errorMessage, lists.isEmpty {
            ContentUnavailableView(
                "Could not load featured lists",
                systemImage: "exclamationmark.triangle",
                description: Text(errorMessage)
            )
        } else if lists.isEmpty {
            ContentUnavailableView(
                "Search Spine",
                systemImage: "magnifyingglass",
                description: Text("Enter a title to find media.")
            )
        } else {
            List {
                Section("Featured Lists") {
                    ForEach(lists) { list in
                        ProfileListRowContainer {
                            Button {
                                onSelect(list.id)
                            } label: {
                                ProfileListRow(list: list)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(
                                [list.name, list.mediaTypesLabel, "\(list.itemsCount.formatted()) items"]
                                    .compactMap { $0 }
                                    .joined(separator: ", ")
                            )
                            .accessibilityHint("Opens list")
                        }
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.black)
        }
    }
}

private struct SearchNoResultsState: View {
    let query: String
    let selectedMediaType: String

    var body: some View {
        ContentUnavailableView(
            selectedMediaType == APIConstants.allMedia
                ? "No media found"
                : "No \(MediaTypeTheme.theme(for: selectedMediaType).displayName.lowercased()) found",
            systemImage: "magnifyingglass",
            description: Text("No matches for \"\(query.trimmingCharacters(in: .whitespacesAndNewlines))\". Try another title or media type.")
        )
    }
}

private struct SearchResultsList: View {
    let results: [MediaSummary]
    let query: String
    let showsMediaTypes: Bool
    let isPicked: ((MediaSummary) -> Bool)?
    let onSelect: (MediaSummary) -> Void

    var body: some View {
        List {
            ForEach(results) { result in
                Button {
                    onSelect(result)
                } label: {
                    SearchResultRichRow(
                        result: result,
                        query: query,
                        showsKind: showsMediaTypes,
                        accessory: isPicked.map { .selection(isSelected: $0(result)) } ?? .chevron
                    )
                }
                .buttonStyle(.plain)
                .alignmentGuide(.listRowSeparatorLeading) { _ in SearchResultRichRow.artWidth + 14 }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 14))
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .scrollDismissesKeyboard(.interactively)
    }
}

/// What sits at a result row's end: a chevron for a title that opens, or a picker's circle (a plus, or a check once
/// the title is picked).
enum SearchResultAccessory {
    case chevron
    case selection(isSelected: Bool)
}

extension Text {
    /// Apple Music's "E" for explicit albums and songs, set inline with the text beside it.
    static var explicitBadge: Text {
        Text(Image(systemName: "e.square.fill")).accessibilityLabel("Explicit")
    }

    /// A song page's title followed by the "E", in the title's colour. The title is a fixed 33 pt, so
    /// the badge is a fixed size too and stays in proportion at every text size.
    static func explicitPageTitle(_ title: String) -> Text {
        Text("\(title) \(explicitBadge.font(.system(size: 20, weight: .semibold)))")
            .accessibilityLabel("\(title), Explicit")
    }
}

struct MediaTypeChip: View {
    let mediaType: String

    var body: some View {
        Text(MediaTypeTheme.theme(for: mediaType).displayName)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(.white.opacity(0.08), in: Capsule())
    }
}

struct MediaSearchWarning: View {
    let mediaTypes: [String]

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.yellow)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var message: String {
        Self.message(for: mediaTypes)
    }

    static func message(for mediaTypes: [String]) -> String {
        let names = mediaTypes.map { MediaTypeTheme.theme(for: $0).displayName }
        let unavailable: String
        if names.count == 1 {
            unavailable = names[0]
        } else {
            unavailable = "\(names.dropLast().joined(separator: ", ")) and \(names.last ?? "")"
        }
        return "\(unavailable) couldn’t be searched. Other results are shown."
    }
}

extension MediaSummary {
    var searchResultSubtitle: String? {
        if ref.mediaType == "music" {
            let text = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }

        let text = [subtitle, formattedReleaseDate]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        return text.isEmpty ? nil : text
    }

    private var formattedReleaseDate: String? {
        guard let releaseDate else { return nil }
        return SearchDateFormatter.string(from: releaseDate) ?? releaseDate
    }
}

private enum SearchDateFormatter {
    private static let input: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let output: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMMM d, yyyy"
        return formatter
    }()

    static func string(from raw: String) -> String? {
        let trimmed = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(10))
        guard let date = input.date(from: trimmed) else { return nil }
        return output.string(from: date)
    }
}

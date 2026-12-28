import SwiftUI

enum LibraryViewMode: String, CaseIterable, Identifiable {
    case grid = "Grid"
    case list = "List"

    var id: String { rawValue }
}

enum LibraryShelf: String, CaseIterable, Identifiable {
    case tracked = "Tracked"
    case planning = "Planning"
    case currentlyReading = "Currently Reading"
    case paused = "Paused"
    case didNotFinish = "Did Not Finish"
    case read = "Read"

    var id: String { rawValue }

    /// The section's name, in the words every type shares: Planning, Paused, Dropped and Completed, with the type's
    /// own word for In progress (TV-002, AN-000).
    func title(mediaType: String) -> String {
        switch self {
        case .tracked, .read: "Completed"
        case .planning: "Planning"
        case .currentlyReading: MediaRef.inProgressWord(mediaType: mediaType)
        case .paused: "Paused"
        case .didNotFinish: "Dropped"
        }
    }

    static func available(for mediaType: String) -> [LibraryShelf] {
        switch mediaType {
        case "book", "manga", "comic", "game":
            [.planning, .currentlyReading, .paused, .didNotFinish, .read]
        case "tv", "anime":
            // TV-002: Watching, Planning, Paused, Dropped and Completed, one card per show (TV-001) or title (AN-001).
            [.currentlyReading, .planning, .paused, .didNotFinish, .read]
        default:
            [.tracked, .planning]
        }
    }

    /// Whether the type's library is split by status, one section per status, with a section picker.
    static func usesStatusShelves(_ mediaType: String) -> Bool {
        ["book", "manga", "comic", "game", "tv", "anime"].contains(mediaType)
    }

    /// The section a media type opens on when the current one isn't one of its sections.
    static func defaultShelf(for mediaType: String) -> LibraryShelf {
        usesStatusShelves(mediaType) ? .currentlyReading : .tracked
    }

    /// A section another screen asked for, for the current type. A type without that section opens its first one: the
    /// Library link asks for Tracked, which TV, anime, books, manga, comics and games don't have (BK-001).
    static func resolved(_ requested: LibraryShelf, for mediaType: String) -> LibraryShelf {
        available(for: mediaType).contains(requested) ? requested : defaultShelf(for: mediaType)
    }

    /// TV-700: each empty TV section says what appears there.
    static func tvEmptyTitle(_ shelf: LibraryShelf) -> String {
        switch shelf {
        case .currentlyReading, .tracked: "No shows in Watching"
        case .planning: "No shows in Planning"
        case .paused: "No paused shows"
        case .didNotFinish: "No dropped shows"
        case .read: "No completed shows"
        }
    }

    static func tvEmptyMessage(_ shelf: LibraryShelf) -> String {
        switch shelf {
        case .currentlyReading, .tracked: "Shows you're watching will appear here."
        case .planning: "Shows you plan to watch will appear here."
        case .paused: "Shows you pause will appear here."
        case .didNotFinish: "Shows you drop will appear here."
        case .read: "Shows you finish, or are caught up on between seasons, will appear here."
        }
    }

    /// AN-000: each empty anime section says what appears there, as TV's do.
    static func animeEmptyTitle(_ shelf: LibraryShelf) -> String {
        switch shelf {
        case .currentlyReading, .tracked: "No anime in Watching"
        case .planning: "No anime in Planning"
        case .paused: "No paused anime"
        case .didNotFinish: "No dropped anime"
        case .read: "No completed anime"
        }
    }

    static func animeEmptyMessage(_ shelf: LibraryShelf) -> String {
        switch shelf {
        case .currentlyReading, .tracked: "Anime you're watching will appear here."
        case .planning: "Anime you plan to watch will appear here."
        case .paused: "Anime you pause will appear here."
        case .didNotFinish: "Anime you drop will appear here."
        case .read: "Anime you finish will appear here."
        }
    }

    var apiStatus: String {
        switch self {
        case .tracked: "tracked"
        case .planning: "Planning"
        case .currentlyReading: "In progress"
        case .paused: "Paused"
        case .didNotFinish: "Dropped"
        case .read: "Completed"
        }
    }

    func matches(status: String?) -> Bool {
        let normalized = status?.trimmingCharacters(in: .whitespacesAndNewlines)
        if self == .tracked {
            return normalized?.caseInsensitiveCompare("Planning") != .orderedSame
        }
        return normalized?.caseInsensitiveCompare(apiStatus) == .orderedSame
    }
}

@MainActor
@Observable
final class LibraryViewModel {
    private struct RequestScope: Equatable {
        let mediaType: String
        let filter: MediaFilterState
    }

    var mediaType = "movie"
    var mediaTypes: [String]
    var filter = MediaFilterState()
    var filterOptions: MediaFilterOptionsResponse = .empty
    var viewMode: LibraryViewMode = .grid
    var shelf: LibraryShelf = .tracked
    var items: [LibraryItem] = []
    var totalCount = 0
    var streamingPendingCount = 0
    var isBootstrapping = true
    var isLoadingInitial = false
    var isLoadingNextPage = false
    var errorMessage: String?
    var nextPageErrorMessage: String?
    var contentRevision = 0

    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let filterOptionsRepository: FilterOptionsRepository
    private let onUnauthorized: () -> Void
    private var nextPage: String?
    private var requestGeneration = 0
    private var didBootstrap = false
    private var presentedScope: RequestScope?

    init(
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        filterOptionsRepository: FilterOptionsRepository? = nil,
        enabledMediaTypes: [String]? = nil,
        selectedMediaType: String? = nil,
        onUnauthorized: @escaping () -> Void
    ) {
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.filterOptionsRepository = filterOptionsRepository ?? APIFilterOptionsRepository(client: AppEnvironment.apiClient)
        // The remembered types, so the picker opens right instead of on every type.
        mediaTypes = enabledMediaTypes.map(APIConstants.pickerMediaTypes(enabled:))
            ?? Self.libraryMediaTypes(from: APIConstants.fallbackMediaTypes)
        self.onUnauthorized = onUnauthorized
        // The remembered type and its own first status, so the page doesn't open on Movies' and then switch.
        if let selectedMediaType, mediaTypes.contains(selectedMediaType) {
            mediaType = selectedMediaType
        }
        shelf = LibraryShelf.defaultShelf(for: mediaType)
    }

    var hasMorePages: Bool {
        nextPage != nil
    }

    var paginationTaskID: String? {
        nextPage
    }

    var displayedItems: [LibraryItem] {
        items.filter { shelf.matches(status: $0.tracking.status) }
    }

    var availableShelves: [LibraryShelf] {
        LibraryShelf.available(for: mediaType)
    }

    var streamingPendingNote: String? {
        StreamingFilterCopy.pendingNote(pendingCount: streamingPendingCount, service: filter.service)
    }


    static func libraryMediaTypes(from mediaTypes: [String]) -> [String] {
        let filtered = mediaTypes.filter { !["episode", "season"].contains($0) }
        return filtered.isEmpty ? APIConstants.fallbackMediaTypes.filter { !["episode", "season"].contains($0) } : filtered
    }

    static func isPlanning(_ item: LibraryItem) -> Bool {
        hasStatus(item, "Planning")
    }

    static func hasStatus(_ item: LibraryItem, _ status: String) -> Bool {
        item.tracking.status?.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(status) == .orderedSame
    }

    private var statusFilter: String? {
        shelf.apiStatus
    }

    func bootstrap(selectedMediaType: String? = nil) async {
        guard !didBootstrap else { return }
        didBootstrap = true
        defer {
            if Task.isCancelled {
                didBootstrap = false
            } else {
                isBootstrapping = false
            }
        }
        await loadMeta(selectedMediaType: selectedMediaType)
        guard !Task.isCancelled else { return }
        await loadFilterOptions()
        guard !Task.isCancelled else { return }
        await reload()
    }

    func loadMeta(selectedMediaType: String? = nil) async {
        do {
            let meta = try await mediaRepository.meta()
            mediaTypes = meta.enabledMediaTypes.map(APIConstants.pickerMediaTypes(enabled:))
                ?? Self.libraryMediaTypes(from: meta.mediaTypes)
        } catch is CancellationError {
            return
        } catch {
            // Keep the types the picker opened on: the remembered ones, else every type.
        }

        if let selectedMediaType, mediaTypes.contains(selectedMediaType) {
            mediaType = selectedMediaType
        } else if !mediaTypes.contains(mediaType) {
            mediaType = mediaTypes.first ?? "movie"
        }
        if !availableShelves.contains(shelf) {
            shelf = LibraryShelf.defaultShelf(for: mediaType)
        }
    }

    /// After Settings saves: the picker offers only the types now on.
    func setEnabledMediaTypes(_ enabled: [String]) {
        mediaTypes = APIConstants.pickerMediaTypes(enabled: enabled)
    }

    func selectMediaType(_ type: String) async {
        guard mediaType != type else { return }
        mediaType = type
        if !availableShelves.contains(shelf) {
            shelf = LibraryShelf.defaultShelf(for: type)
        }
        filter.genres = []
        filter.languages = []
        filter.excludedGenres = []
        filter.excludedLanguages = []
        filter.year = nil
        filter.yearMin = nil
        filter.yearMax = nil
        if !StreamingFilterRules.supportsService(mediaType: type) {
            filter.service = .any
        }
        await loadFilterOptions(clearingUnconfirmedExternalSortOnFailure: true)
        guard !Task.isCancelled else { return }
        await reload()
    }

    /// The section changed, from its picker or another screen's link. A switch of media type already loads the
    /// section it moves to, so a change the shown request already covers loads nothing twice.
    func shelfDidChange() async {
        guard presentedScope != currentRequestScope else { return }
        await loadFilterOptions(clearingUnconfirmedExternalSortOnFailure: true)
        guard !Task.isCancelled else { return }
        await reload()
    }

    func reload() async {
        requestGeneration += 1
        let generation = requestGeneration
        let scope = currentRequestScope
        let preservesLastGoodContent = presentedScope == scope && !items.isEmpty

        if !preservesLastGoodContent {
            items = []
            totalCount = 0
            streamingPendingCount = 0
            nextPage = nil
        }
        presentedScope = scope
        errorMessage = nil
        nextPageErrorMessage = nil
        isLoadingInitial = true
        isLoadingNextPage = false
        defer {
            if generation == requestGeneration, scope == currentRequestScope {
                isLoadingInitial = false
            }
        }

        do {
            let response = try await trackingRepository.list(mediaType: scope.mediaType, page: nil, filter: scope.filter)
            guard generation == requestGeneration, scope == currentRequestScope else { return }
            apply(response, replacingItems: true)
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration, scope == currentRequestScope else { return }
            errorMessage = error.localizedDescription
            handleUnauthorized(error)
        }
    }

    /// After a write elsewhere, reloads every row already shown and swaps them in at once, keeping the grid's
    /// identity: `reload()` keeps only the first page, which would leave a Library scrolled past it blank.
    func refreshLoadedItems() async {
        let scope = currentRequestScope
        guard presentedScope == scope, !items.isEmpty, errorMessage == nil else {
            await reload()
            return
        }
        requestGeneration += 1
        let generation = requestGeneration
        // Requests this one supersedes can't clear their own flags.
        isLoadingInitial = false
        isLoadingNextPage = false
        nextPageErrorMessage = nil
        let isCurrent = { [weak self] in
            generation == self?.requestGeneration && scope == self?.currentRequestScope
        }

        do {
            let pages = try await PagedReload.pages(covering: items.count) { page in
                guard isCurrent() else { throw CancellationError() }
                return try await trackingRepository.list(mediaType: scope.mediaType, page: page, filter: scope.filter)
            }
            guard isCurrent(), let first = pages.first, let last = pages.last else { return }
            var seen = Set<LibraryItem.ID>()
            items = pages.flatMap(\.results).filter { seen.insert($0.id).inserted }
            totalCount = first.count
            streamingPendingCount = first.streaming?.pendingCount ?? 0
            nextPage = APIPageCursor.nextPage(from: last.next)
        } catch is CancellationError {
            return
        } catch {
            // The rows already shown stay; the next refresh or pull to refresh tries again.
            handleUnauthorized(error)
        }
    }

    func loadNextPageIfNeeded(currentItem: LibraryItem) async {
        let visibleItems = displayedItems
        // As far ahead as the artwork prefetch, so the next page's posters can be prefetched before they're reached.
        guard let thresholdIndex = visibleItems.index(visibleItems.endIndex, offsetBy: -ArtworkPrefetch.lookahead, limitedBy: visibleItems.startIndex) ?? visibleItems.indices.first,
              let currentIndex = visibleItems.firstIndex(where: { $0.id == currentItem.id }),
              currentIndex >= thresholdIndex else {
            return
        }
        await loadNextPage()
    }

    func loadNextPage() async {
        guard !isLoadingInitial, !isLoadingNextPage, let page = nextPage else { return }

        let generation = requestGeneration
        let scope = currentRequestScope
        isLoadingNextPage = true
        nextPageErrorMessage = nil
        defer {
            if generation == requestGeneration, scope == currentRequestScope {
                isLoadingNextPage = false
            }
        }

        do {
            let response = try await trackingRepository.list(mediaType: scope.mediaType, page: page, filter: scope.filter)
            guard generation == requestGeneration, scope == currentRequestScope else { return }
            apply(response, replacingItems: false)
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration, scope == currentRequestScope else { return }
            nextPageErrorMessage = error.localizedDescription
            handleUnauthorized(error)
        }
    }

    private func apply(_ response: PagedResponse<LibraryItem>, replacingItems: Bool) {
        totalCount = response.count
        streamingPendingCount = response.streaming?.pendingCount ?? 0
        nextPage = APIPageCursor.nextPage(from: response.next)

        if replacingItems {
            items = response.results
            contentRevision += 1
            return
        }

        let existingIDs = Set(items.map(\.id))
        items += response.results.filter { !existingIDs.contains($0.id) }
    }

    func loadFilterOptions(clearingUnconfirmedExternalSortOnFailure: Bool = false) async {
        prepareForScopeChangeIfNeeded()
        do {
            let scope = currentRequestScope
            let options = try await filterOptionsRepository.options(
                scope: .tracking(mediaType: scope.mediaType),
                filter: scope.filter
            )
            guard scope == currentRequestScope else { return }
            filterOptions = options
            if let sort = filter.sort,
               !options.sorts.contains(where: { $0.value == sort.rawValue }) {
                filter.sort = nil
                filter.direction = nil
            }
            let service = filter.service.pruned(toAvailable: options.streaming?.services ?? [])
            if service != filter.service {
                filter.service = service
            }
        } catch is CancellationError {
            return
        } catch {
            filterOptions = .empty
            if clearingUnconfirmedExternalSortOnFailure,
               filter.sort?.isExternalRating == true {
                filter.sort = nil
                filter.direction = nil
            }
        }
    }

    private var currentRequestScope: RequestScope {
        var requestFilter = filter
        requestFilter.status = statusFilter
        return RequestScope(mediaType: mediaType, filter: requestFilter)
    }

    private func prepareForScopeChangeIfNeeded() {
        let scope = currentRequestScope
        guard presentedScope != scope else { return }

        requestGeneration += 1
        presentedScope = scope
        items = []
        totalCount = 0
        streamingPendingCount = 0
        nextPage = nil
        errorMessage = nil
        nextPageErrorMessage = nil
        isLoadingInitial = true
        isLoadingNextPage = false
    }

    private func handleUnauthorized(_ error: Error) {
        if case APIError.unauthorized = error {
            onUnauthorized()
        }
    }
}

struct LibraryView: View {
    private struct ContentTransitionKey: Hashable {
        let phase: SpineContentPhase
        let revision: Int
        let mediaType: String
        let shelf: String
        let viewMode: String
    }

    @State private var viewModel: LibraryViewModel
    @State private var selectedGridMedia: MediaBrowsingSelection?
    /// How far the page has scrolled: only the plate and the art at the top read it, so scrolling redraws those.
    @State private var scroll = LibraryScroll()
    /// The first poster of the status shown: the art at the top of the page, and the plate's hint of color.
    @State private var headerArtURL: URL?
    @State private var headerAccentHex: String?
    @Binding private var requestedShelf: LibraryShelf?

    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let diaryRepository: DiaryRepository
    private let listRepository: ListRepository
    private let filterOptionsRepository: FilterOptionsRepository
    private let mediaLensStore: MediaLensStore
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void
    /// Opened from your profile (the AI tab has Library's place): a page on its stack, with a back button.
    private let isPushed: Bool

    @MainActor
    init(
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        diaryRepository: DiaryRepository,
        listRepository: ListRepository? = nil,
        filterOptionsRepository: FilterOptionsRepository? = nil,
        mediaLensStore: MediaLensStore? = nil,
        currentUserId: Int? = nil,
        enabledMediaTypes: [String]? = nil,
        requestedShelf: Binding<LibraryShelf?> = .constant(nil),
        selectedTab: AppTab = .library,
        onSelectTab: @escaping (AppTab) -> Void = { _ in },
        onUnauthorized: @escaping () -> Void = {},
        isPushed: Bool = false
    ) {
        self.isPushed = isPushed
        _requestedShelf = requestedShelf
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.diaryRepository = diaryRepository
        self.listRepository = listRepository ?? AppRepositories.current().lists
        self.filterOptionsRepository = filterOptionsRepository ?? AppRepositories.current().filterOptions
        self.mediaLensStore = mediaLensStore ?? MediaLensStore()
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: LibraryViewModel(
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            filterOptionsRepository: self.filterOptionsRepository,
            enabledMediaTypes: enabledMediaTypes,
            selectedMediaType: self.mediaLensStore.selectedMediaType,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        LibraryNavigation(isPushed: isPushed) {
            ZStack(alignment: .top) {
                // Black like Home and Lists: the posters bring the color.
                HomeDesign.Palette.pageBackground
                    .ignoresSafeArea()

                // The first poster of the status shown, blurred, from under the status bar down past the plate.
                LibraryBlurredTop(url: headerArtURL, scroll: scroll)

                ScrollView(showsIndicators: false) {
                    // A plain stack: the list and the grid are the page's only lazy stacks, one item per row or poster.
                    // The list nested in a lazy page stack was one item of it, and the two measuring each other ran
                    // at 100% CPU. Everything in a plain stack is built at once, so only the rows ask for the next
                    // page, as they come near the end (`loadNextPageIfNeeded`).
                    VStack(alignment: .leading, spacing: 0) {
                        content
                            .spineContentTransition(value: contentTransitionKey)
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 28)
                }
                // The page starts under the plate, and pull to refresh shows below it.
                .safeAreaInset(edge: .top, spacing: 0) {
                    Color.clear.frame(height: LibraryPlateLayout.contentTop)
                }
                .refreshable {
                    await viewModel.reload()
                }
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    // Past the art's height nothing up top changes, so the offset stops there.
                    min(geometry.contentOffset.y + geometry.contentInsets.top, LibraryPlateLayout.scrollCap)
                } action: { _, offset in
                    scroll.offset = offset
                }
                .modifier(LibraryTopEdge(isPushed: isPushed))

                // Behind the clock only: pushed, the top safe area also holds the back button's bar.
                if !isPushed {
                    DiaryTopSoftScrim()
                }

                plate
                    .padding(.horizontal, 14)
            }
            // Pushed, the bar keeps its back button; the plate sits under it.
            .toolbar(isPushed ? .visible : .hidden, for: .navigationBar)
            .sensoryFeedback(.selection, trigger: viewModel.shelf)
            .task {
                consumeRequestedShelf()
                await viewModel.bootstrap(selectedMediaType: mediaLensStore.selectedMediaType)
                validateSelectedMediaType()
            }
            .onChange(of: viewModel.contentRevision) {
                updateHeaderArt()
            }
            // A status that fails to load doesn't keep the last one's art.
            .onChange(of: viewModel.errorMessage) {
                guard viewModel.errorMessage != nil, viewModel.items.isEmpty else { return }
                updateHeaderArt()
            }
            .onChange(of: requestedShelf) {
                consumeRequestedShelf()
            }
            .onChange(of: viewModel.shelf) {
                Task { await viewModel.shelfDidChange() }
            }
            .onChange(of: mediaLensStore.selectedMediaType) {
                Task { await viewModel.selectMediaType(mediaLensStore.selectedMediaType) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .profileDidUpdate)) { notification in
                guard let profile = notification.userInfo?["profile"] as? UserProfile else { return }
                viewModel.setEnabledMediaTypes(profile.preferences.enabledMediaTypes)
                // Moving off a type just turned off reloads through the change above.
                mediaLensStore.validateSelection(in: viewModel.mediaTypes)
            }
            .onReceive(NotificationCenter.default.publisher(for: .letterboxdImportDidSucceed)) { _ in
                Task { await viewModel.reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .storygraphImportDidSucceed)) { _ in
                Task { await viewModel.reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .marginsImportDidSucceed)) { _ in
                Task { await viewModel.reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .goodreadsImportDidSucceed)) { _ in
                Task { await viewModel.reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .myAnimeListImportDidSucceed)) { _ in
                Task { await viewModel.reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .mediaStateDidChange)) { _ in
                Task { await viewModel.refreshLoadedItems() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .streamingPreferencesDidChange)) { _ in
                Task {
                    // Read first: loading options can drop a removed service, but the shown results were filtered by it.
                    let hadServiceFilter = viewModel.filter.service.isActive
                    await viewModel.loadFilterOptions()
                    guard !Task.isCancelled, hadServiceFilter else { return }
                    await viewModel.reload()
                }
            }
            .pushDestination(item: $selectedGridMedia) { selection in
                MediaDetailView(
                    ref: selection.ref,
                    browsingContext: selection.context,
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
            .navigationPage(isPushed ? .page : .root)
        }
    }

    private func consumeRequestedShelf() {
        guard let requestedShelf else { return }
        viewModel.shelf = LibraryShelf.resolved(requestedShelf, for: viewModel.mediaType)
        self.requestedShelf = nil
    }

    private var selectedMediaTypeBinding: Binding<String> {
        Binding(
            get: { mediaLensStore.selectedMediaType },
            set: { mediaLensStore.setMediaType($0) }
        )
    }

    private func validateSelectedMediaType() {
        viewModel.mediaType = mediaLensStore.validateSelection(in: viewModel.mediaTypes)
        if !viewModel.availableShelves.contains(viewModel.shelf) {
            viewModel.shelf = LibraryShelf.defaultShelf(for: viewModel.mediaType)
        }
    }

    /// The glass plate: "Library", the status as the title (it opens the status menu), the filter, the type bar.
    private var plate: some View {
        LibraryPlate(scroll: scroll, kicker: plateKicker, accentHex: headerAccentHex) {
            statusMenu
        } trailing: {
            MediaFilterButton(
                filter: $viewModel.filter,
                scope: .tracking(mediaType: viewModel.mediaType),
                options: viewModel.filterOptions,
                mediaTypes: viewModel.mediaTypes,
                onUnauthorized: onUnauthorized,
                viewMode: $viewModel.viewMode
            ) {
                Task {
                    await viewModel.loadFilterOptions()
                    guard !Task.isCancelled else { return }
                    await viewModel.reload()
                }
            }
        } bar: {
            MediaTypeBar(
                selectedType: selectedMediaTypeBinding,
                availableTypes: viewModel.mediaTypes
            )
        }
    }

    /// "Library", then how many titles the status shown holds once they've loaded. An empty status says so below,
    /// so it shows no count.
    private var plateKicker: String {
        guard viewModel.totalCount > 0 else { return "Library" }
        let count = ListCountWords.text(count: viewModel.totalCount, mediaTypes: [viewModel.mediaType], isPeople: false)
        return "Library · \(count)"
    }

    /// The status shown, as the title; a tap opens the type's statuses.
    private var statusMenu: some View {
        Menu {
            Picker("Status", selection: $viewModel.shelf) {
                ForEach(viewModel.availableShelves) { shelf in
                    Text(shelf.title(mediaType: viewModel.mediaType)).tag(shelf)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(viewModel.shelf.title(mediaType: viewModel.mediaType))
                    .font(.system(size: 30, weight: .black))
                    .tracking(-0.5)
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.22), radius: 5, y: 1)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                Image(systemName: "chevron.down")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.top, 3)
            }
            .frame(height: LibraryPlateLayout.titleHeight)
            .contentShape(Rectangle())
            .animation(.smooth(duration: 0.35), value: viewModel.shelf)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Status, \(viewModel.shelf.title(mediaType: viewModel.mediaType))")
        .accessibilityHint("Shows another status")
    }

    /// The art and the plate's color follow the first poster of the status, once its titles arrive. A status with
    /// nothing in it fades the art away.
    private func updateHeaderArt() {
        let first = viewModel.displayedItems.first?.media
        withAnimation(.smooth(duration: 0.6)) {
            headerArtURL = first?.displayPosterURL.flatMap(URL.init(string:))
            headerAccentHex = first?.posterAccentColor
        }
    }

    @ViewBuilder
    private var content: some View {
        let displayedItems = viewModel.displayedItems
        if viewModel.isBootstrapping || (viewModel.isLoadingInitial && viewModel.items.isEmpty) {
            LibrarySkeleton(mode: viewModel.viewMode, mediaType: viewModel.mediaType)
        } else if let error = viewModel.errorMessage, viewModel.items.isEmpty {
            LibraryStateCard(
                title: "Could not load library",
                systemImage: "exclamationmark.triangle",
                message: error,
                actionTitle: "Retry"
            ) {
                Task { await viewModel.reload() }
            }
        } else if let error = viewModel.nextPageErrorMessage, displayedItems.isEmpty {
            LibraryStateCard(
                title: "Could not load more library items",
                systemImage: "exclamationmark.triangle",
                message: error,
                actionTitle: "Retry"
            ) {
                Task { await viewModel.loadNextPage() }
            }
        } else if displayedItems.isEmpty, viewModel.hasMorePages || viewModel.isLoadingNextPage {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity, minHeight: 260)
                .task(id: viewModel.paginationTaskID) {
                    await viewModel.loadNextPage()
                }
        } else if displayedItems.isEmpty {
            streamingPendingNote
            LibraryStateCard(
                title: emptyTitle,
                systemImage: emptySystemImage,
                message: emptyMessage
            )
        } else {
            streamingPendingNote
            switch viewModel.viewMode {
            case .grid:
                libraryGrid(displayedItems)
            case .list:
                libraryList(displayedItems)
            }

            paginationFooter
        }
    }

    private var contentPhase: SpineContentPhase {
        let hasContent = !viewModel.displayedItems.isEmpty
        let hasPaginationError = viewModel.nextPageErrorMessage != nil
        return .resolve(
            isLoading: viewModel.isBootstrapping
                || viewModel.isLoadingInitial
                || (!hasContent && !hasPaginationError && (viewModel.hasMorePages || viewModel.isLoadingNextPage)),
            hasContent: hasContent,
            hasError: viewModel.errorMessage != nil || hasPaginationError
        )
    }

    private var contentTransitionKey: ContentTransitionKey {
        ContentTransitionKey(
            phase: contentPhase,
            revision: viewModel.contentRevision,
            mediaType: viewModel.mediaType,
            shelf: viewModel.shelf.rawValue,
            viewMode: viewModel.viewMode.rawValue
        )
    }

    @ViewBuilder
    private var streamingPendingNote: some View {
        if let note = viewModel.streamingPendingNote {
            StreamingFilterPendingNote(text: note)
                .padding(.bottom, 12)
        }
    }

    private var emptySystemImage: String {
        if viewModel.filter.service.isActive { return "play.tv" }
        return viewModel.shelf == .planning ? "bookmark" : "books.vertical"
    }

    private var emptyTitle: String {
        if viewModel.filter.service.isActive {
            return StreamingFilterCopy.emptyTitle(
                service: viewModel.filter.service,
                options: viewModel.filterOptions.streaming
            )
        }
        if viewModel.mediaType == "tv" {
            return LibraryShelf.tvEmptyTitle(viewModel.shelf)
        }
        if viewModel.mediaType == "anime" {
            return LibraryShelf.animeEmptyTitle(viewModel.shelf)
        }
        let mediaName = MediaTypeTheme.theme(for: viewModel.mediaType).displayName.lowercased()
        switch viewModel.shelf {
        case .tracked:
            return "No completed \(mediaName)"
        case .planning:
            return "No planned \(readingNoun ?? mediaName)"
        case .currentlyReading:
            return viewModel.mediaType == "game" ? "No games you're playing" : "No \(readingNoun ?? "books") you're reading"
        case .paused:
            return "No paused \(mediaName)"
        case .didNotFinish:
            return "No dropped \(readingNoun ?? mediaName)"
        case .read:
            return "No completed \(readingNoun ?? mediaName)"
        }
    }

    /// What a type tracked like a book is called in its empty sections.
    private var readingNoun: String? {
        switch viewModel.mediaType {
        case "book": "books"
        case "manga": "manga"
        case "comic": "comics"
        default: nil
        }
    }

    private var emptyMessage: String {
        if viewModel.filter.service.isActive {
            return StreamingFilterCopy.emptyMessage
        }
        if viewModel.mediaType == "game" { return "Games with this status will appear here." }
        if viewModel.mediaType == "tv" { return LibraryShelf.tvEmptyMessage(viewModel.shelf) }
        if viewModel.mediaType == "anime" { return LibraryShelf.animeEmptyMessage(viewModel.shelf) }
        switch viewModel.shelf {
        case .tracked:
            return "Consumed, logged, watched, read, or played media will appear here."
        case .planning:
            return readingNoun.map { "\($0.capitalized) saved for later will appear here." } ?? "Planning items stay separate from the rest of your library."
        case .currentlyReading:
            return "\((readingNoun ?? "books").capitalized) you're reading will appear here."
        case .paused:
            return "\((readingNoun ?? "books").capitalized) you pause will appear here."
        case .didNotFinish:
            return "\((readingNoun ?? "books").capitalized) you drop will appear here."
        case .read:
            return "\((readingNoun ?? "books").capitalized) you finish will appear here."
        }
    }

    private func libraryGrid(_ items: [LibraryItem]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
            ForEach(items) { item in
                Button {
                    selectedGridMedia = MediaBrowsingSelection(
                        ref: item.media.ref,
                        within: items.map(\.media.ref)
                    )
                } label: {
                    ZStack(alignment: .bottom) {
                        MediaArtwork(
                            url: item.media.displayPosterURL,
                            title: item.media.title,
                            slot: .tagGrid,
                            mediaType: item.media.ref.mediaType,
                            orientation: item.media.posterOrientation
                        )
                        .posterHoldMenu(item.media, viewer: item.holdViewer)
                        .shadow(color: .black.opacity(0.28), radius: 10, y: 5)

                        if let progressText = LibraryPosterBadge.gridText(for: item) {
                            PosterBadgeLabel(text: progressText)
                                .lineLimit(item.media.ref.isSeries ? 1 : nil)
                                .padding(5)
                        } else if let marks = LibraryPosterMarks.marks(for: item) {
                            PosterMarksPill(marks: marks)
                                .padding(5)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(gridAccessibilityLabel(item))
                .prefetchingArtwork(after: item, in: items) { $0.media.artworkRequest(slot: .tagGrid) }
                .task {
                    await viewModel.loadNextPageIfNeeded(currentItem: item)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func gridAccessibilityLabel(_ item: LibraryItem) -> String {
        let label = switch item.media.ref.mediaType {
        case "tv": "View \(item.media.title), \(TVLibraryCard.line(for: item))"
        case "anime": "View \(item.media.title), \(AnimeLibraryCard.line(for: item))"
        default: "View \(item.media.title)"
        }
        guard let marks = LibraryPosterMarks.marks(for: item) else { return label }
        return "\(label), \(marks.spokenText)"
    }

    private func libraryList(_ items: [LibraryItem]) -> some View {
        LazyVStack(spacing: 10) {
            ForEach(items) { item in
                NavigationLink {
                    mediaDestination(for: item)
                } label: {
                    LibraryListRow(item: item)
                }
                .buttonStyle(.plain)
                .prefetchingArtwork(after: item, in: items) { $0.media.artworkRequest(slot: .libraryRow) }
                .task {
                    await viewModel.loadNextPageIfNeeded(currentItem: item)
                }
            }
        }
    }

    @ViewBuilder
    private var paginationFooter: some View {
        VStack(spacing: 0) {
            Group {
                if viewModel.isLoadingNextPage {
                    ProgressView()
                        .tint(.white)
                } else if let error = viewModel.nextPageErrorMessage {
                    LibraryStateCard(
                        title: "Could not load more",
                        systemImage: "exclamationmark.triangle",
                        message: error,
                        actionTitle: "Retry"
                    ) {
                        Task { await viewModel.loadNextPage() }
                    }
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .spineContentTransition(value: paginationPhase)
        }
    }

    private var paginationPhase: String {
        if viewModel.isLoadingNextPage {
            return "loading"
        }
        if viewModel.nextPageErrorMessage != nil {
            return "error"
        }
        return viewModel.hasMorePages ? "available" : "empty"
    }

    private func mediaDestination(
        for item: LibraryItem,
        browsingContext: MediaBrowsingContext? = nil
    ) -> some View {
        MediaDetailView(
            ref: item.media.ref,
            browsingContext: browsingContext,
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
}

/// Library's own navigation stack as a tab; none when it's a page pushed on another stack.
private struct LibraryNavigation<Content: View>: View {
    let isPushed: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        if isPushed {
            content()
        } else {
            NavigationStack {
                content()
            }
        }
    }
}

/// Pushed, the plate sits under the back button, so posters end at the plate. As a tab they go on up to the clock.
private struct LibraryTopEdge: ViewModifier {
    let isPushed: Bool

    func body(content: Content) -> some View {
        if isPushed {
            content.modifier(LibraryPlateCleanTop())
        } else {
            content
        }
    }
}

/// Library as a page on your profile, for when the AI tab has taken Library's place. It opens on a status, once.
struct PushedLibraryView: View {
    @State private var requestedShelf: LibraryShelf?

    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let diaryRepository: DiaryRepository
    private let listRepository: ListRepository
    private let currentUserId: Int?
    private let enabledMediaTypes: [String]?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void

    init(
        shelf: LibraryShelf,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        diaryRepository: DiaryRepository,
        listRepository: ListRepository,
        currentUserId: Int?,
        enabledMediaTypes: [String]?,
        selectedTab: AppTab,
        onSelectTab: @escaping (AppTab) -> Void,
        onUnauthorized: @escaping () -> Void
    ) {
        _requestedShelf = State(initialValue: shelf)
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.diaryRepository = diaryRepository
        self.listRepository = listRepository
        self.currentUserId = currentUserId
        self.enabledMediaTypes = enabledMediaTypes
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
    }

    var body: some View {
        LibraryView(
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            diaryRepository: diaryRepository,
            listRepository: listRepository,
            currentUserId: currentUserId,
            enabledMediaTypes: enabledMediaTypes,
            requestedShelf: $requestedShelf,
            selectedTab: selectedTab,
            onSelectTab: onSelectTab,
            onUnauthorized: onUnauthorized,
            isPushed: true
        )
    }
}

/// The Liquid Glass capsule a poster's badge reads in, on Library's grid, with a soft dark tint so the poster shows
/// through less. The text keeps the default style, so it stays readable however light the poster is.
struct PosterBadgeLabel: View {
    let text: String
    /// Home's larger In progress posters draw it larger by the same amount: every measure, the space between the letters
    /// and the height included.
    var scale: CGFloat = 1

    var body: some View {
        Text(text)
            .font(.system(size: 9 * scale, weight: .black))
            .kerning(Self.kerning(scale: scale))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 6 * scale)
            .padding(.vertical, 4 * scale)
            .frame(minHeight: PosterMarksPill.progressPillHeight * scale)
            .glassEffect(.regular.tint(.black.opacity(0.3)), in: .capsule)
    }

    /// The system font sets its letters closer as it grows. This puts the space of the 9 pt text back, scaled.
    static func kerning(scale: CGFloat) -> CGFloat {
        guard scale != 1 else { return 0 }
        func advance(_ size: CGFloat) -> CGFloat {
            ("0" as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: .black)]).width
        }
        return advance(9) * scale - advance(9 * scale)
    }
}

/// The pill on a finished title's Library grid poster: your stars and heart in the progress pill's glass at 65% of its
/// height, drawn with the feed's glowing marks at 8 pt. Five stars and a heart come to 68 pt of the 70 a poster has.
struct PosterMarksPill: View {
    let marks: LibraryPosterMarks
    /// The pill against Library's grid poster: a smaller poster (Recent Activity's) draws it smaller by the same
    /// amount, so it sits on that poster as it does here.
    var scale: CGFloat = 1
    /// A height of its own, unscaled: Recent Activity gives it the progress pill's, so a row of pills lines up.
    var height: CGFloat?

    /// The progress pill's height.
    static let progressPillHeight: CGFloat = 19
    /// 65% of the progress pill's 19 pt.
    static let height: CGFloat = 12.35
    private static let markSize: CGFloat = 8
    /// The marks glow 30% less than on the feed.
    private static let glow = 0.7
    /// Each mark's ink at 8 pt, so the pill is as wide as what it draws.
    private static let starBox = CGSize(width: 9, height: 8.7)
    private static let heartBox = CGSize(width: 8.2, height: 7.6)

    var body: some View {
        HStack(spacing: 3.5 * scale) {
            if !marks.stars.isEmpty {
                HStack(spacing: 0.5 * scale) {
                    ForEach(Array(marks.stars.enumerated()), id: \.offset) { _, mark in
                        FeedMarkView(mark: mark, ink: .dark, size: Self.markSize * scale, glow: Self.glow)
                            .frame(width: Self.starBox.width * scale, height: Self.starBox.height * scale)
                    }
                }
            }
            if marks.liked {
                FeedMarkView(mark: .heart, ink: .dark, size: Self.markSize * scale, glow: Self.glow)
                    .frame(width: Self.heartBox.width * scale, height: Self.heartBox.height * scale)
            }
        }
        .padding(.horizontal, 5 * scale)
        .frame(height: height ?? Self.height * scale)
        .glassEffect(.regular.tint(.black.opacity(0.3)), in: .capsule)
    }
}

extension View {
    /// Library's stars-and-heart pill at a grid poster's foot, 5 pt in; nothing without marks. It takes no touches, so a
    /// tap or a hold on it reaches the poster, and the poster's own label speaks the marks.
    func posterMarksPill(_ marks: LibraryPosterMarks?, scale: CGFloat = 1) -> some View {
        overlay(alignment: .bottom) {
            if let marks {
                PosterMarksPill(marks: marks, scale: scale)
                    .padding(5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// What a finished title's Library grid poster shows: the title's own stars (a show's are the show's, TV-500) and your
/// heart, gold and pink on every poster. A title that isn't finished, or is finished with no stars and no heart, has
/// none.
struct LibraryPosterMarks {
    let stars: [FeedMark]
    let liked: Bool
    /// The stars as a number, to the half star the poster draws.
    let rating: Double

    static func marks(for item: LibraryItem) -> LibraryPosterMarks? {
        guard LibraryViewModel.hasStatus(item, "Completed") else { return nil }
        // Movies, music, books, games, manga and comics carry the heart on the row. A show's and an anime's is on your
        // own state, which every Library row carries, since the Library is always yours.
        let liked = item.tracking.liked ?? item.media.userState?.hasLiked ?? false
        return marks(rating: item.tracking.rating, liked: liked)
    }

    /// Stars and a heart to draw, or none when there are neither.
    static func marks(rating: String?, liked: Bool) -> LibraryPosterMarks? {
        let rating = rating ?? ""
        let stars = PostPageStyle.starSymbols(rating: rating).compactMap(FeedMark.init(starSymbol:))
        guard !stars.isEmpty || liked else { return nil }
        return LibraryPosterMarks(stars: stars, liked: liked, rating: Double(rating.ratingHalfSteps) / 2)
    }

    /// On a grid of titles that isn't your Library (a genre's, a list's, your likes, a person's, a studio's, a
    /// series'): your stars and heart on a title you've logged. A title you haven't logged has none, and neither does
    /// one you logged with no stars and no heart.
    static func marks(ifLogged state: UserMediaState?) -> LibraryPosterMarks? {
        guard let state, (state.diaryCount ?? 0) > 0 else { return nil }
        return marks(rating: state.rating, liked: state.hasLiked)
    }

    /// A poster's spoken name with its marks: "View Dune, 4.5 stars, liked".
    static func spoken(_ label: String, with marks: LibraryPosterMarks?) -> String {
        guard let marks else { return label }
        return "\(label), \(marks.spokenText)"
    }

    /// What VoiceOver adds to the poster's name: "4.5 stars, liked".
    var spokenText: String {
        var parts: [String] = []
        if !stars.isEmpty {
            parts.append(rating == 1 ? "1 star" : "\(rating.formatted()) stars")
        }
        if liked { parts.append("liked") }
        return parts.joined(separator: ", ")
    }
}

/// The short badge on a Library grid poster and a Home In progress card: where you stopped on a book, manga, comic,
/// game, show or anime you've started and haven't finished (BK-001, MC-006, AN-700). Anything planned or finished has
/// none.
enum LibraryPosterBadge {
    static let unfinishedStatuses = ["In progress", "Paused", "Dropped"]

    /// The badge on the Library grid's small poster, which has about 58 pt of room. A manga's or a comic's leaves out
    /// the unit, so it stays on one line at full size: "120/380", "12/54", "Ch. 120" (MC-006). A book's pages do the
    /// same: "212/448", "p. 212"; its percent stays as it is. Rows and Home have room for the words.
    static func gridText(for item: LibraryItem) -> String? {
        if item.media.ref.mediaType == "book", let text = text(for: item),
           text.hasSuffix(" pages") || text.hasSuffix(" page"),
           let space = text.lastIndex(of: " ") {
            let place = String(text[..<space])
            return place.contains("/") ? place : "p. \(place)"
        }
        guard item.media.ref.isSeries else { return text(for: item) }
        guard text(for: item) != nil, let progress = item.tracking.progress, let value = progress.value else { return nil }
        let place = ProgressPercent.text(value)
        if let total = progress.max { return "\(place)/\(ProgressPercent.text(total))" }
        return item.media.ref.mediaType == "comic" ? "Iss. \(place)" : "Ch. \(place)"
    }

    static func text(for item: LibraryItem) -> String? {
        switch item.media.ref.mediaType {
        case "tv":
            return TVLibraryCard.gridBadge(for: item)
        case "anime":
            return item.tracking.anime.flatMap(AnimeTrackingPresentation.gridBadge(for:))
        case "book", "manga", "comic":
            guard unfinishedStatuses.contains(item.tracking.status ?? "") else { return nil }
            return item.tracking.progress?.compactDisplayText(
                preferredMode: ProgressDisplayPreferences.mode(for: item.media.ref)
            )
        case "game":
            guard unfinishedStatuses.contains(item.tracking.status ?? ""),
                  let progress = item.tracking.game?.currentPlaythrough?.progress
            else { return nil }
            // A game can save an explicit 0, which isn't a place you stopped.
            let text = GameProgressValues(
                totalMinutes: progress.totalMinutes.flatMap { $0 > 0 ? $0 : nil },
                percentage: progress.percentage.flatMap { $0 > 0 ? $0 : nil }
            ).summary
            return text.isEmpty ? nil : text
        default:
            return nil
        }
    }
}

/// What a show's Library card says (TV-700), from the list variant of its TV state.
enum TVLibraryCard {
    /// The section's card line, such as "S2 E4 next · 13 of 20" or "Paused at S2 E3", else the section's name.
    static func line(
        for item: LibraryItem,
        today: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        if let tv = item.tracking.tv,
           let line = TVTrackingPresentation.cardLine(for: tv, today: today, calendar: calendar) {
            return line
        }
        return statusTitle(item.tracking.tv?.status ?? item.tracking.status)
    }

    /// The short badge on a grid poster: the episode up next while the show is Watching, Paused or Dropped and not
    /// caught up. It needs an episode watched in this pass: choosing Watching counts as started and sets an up next
    /// (TV-005), but with nothing watched there's nowhere you stopped (TV-700).
    static func gridBadge(for item: LibraryItem) -> String? {
        guard let tv = item.tracking.tv, !tv.caughtUp, (tv.watchedCount ?? 0) > 0,
              LibraryPosterBadge.unfinishedStatuses.contains(tv.status ?? "")
        else { return nil }
        return tv.upNextCode
    }

    /// A TV status by its section's name: "In progress" reads "Watching" (TV-002).
    static func statusTitle(_ status: String?) -> String {
        let shelf = LibraryShelf.available(for: "tv").first { $0.matches(status: status) }
        return shelf?.title(mediaType: "tv") ?? status ?? "Tracked"
    }
}

/// What an anime title's Library card says (AN-700), from the list variant of its state.
enum AnimeLibraryCard {
    /// The section's card line, such as "E8 next · 7 of 24" or "Paused at E8", else the section's name.
    static func line(
        for item: LibraryItem,
        today: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> String {
        if let anime = item.tracking.anime,
           let line = AnimeTrackingPresentation.cardLine(for: anime, today: today, calendar: calendar) {
            return line
        }
        return TVLibraryCard.statusTitle(item.tracking.anime?.status ?? item.tracking.status)
    }
}

private struct LibraryListRow: View {
    let item: LibraryItem

    var body: some View {
        HStack(spacing: 14) {
            MediaArtwork(
                url: item.media.displayPosterURL,
                title: item.media.title,
                slot: .libraryRow,
                mediaType: item.media.ref.mediaType,
                orientation: item.media.posterOrientation
            )
            .posterHoldMenu(item.media, viewer: item.holdViewer)
            .shadow(color: .black.opacity(0.24), radius: 8, y: 4)

            VStack(alignment: .leading, spacing: 6) {
                Text(item.media.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)

                Text(statusLine)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)

                let metadata = metadataText
                if !metadata.isEmpty {
                    Text(metadata)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.32))
        }
        .padding(10)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.white.opacity(0.08), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// TV and anime cards say where you are (TV-700, AN-700); other types show their status.
    private var statusLine: String {
        if item.media.ref.mediaType == "tv" { return TVLibraryCard.line(for: item) }
        if item.media.ref.isAnime { return AnimeLibraryCard.line(for: item) }
        return item.tracking.status.map(item.media.ref.trackingStatusLabel) ?? "Tracked"
    }

    private var metadataText: String {
        var parts: [String] = []
        if item.media.ref.mediaType == "tv" || item.media.ref.isAnime {
            // The title's own stars (TV-500, TV-504); counts are on the card line.
            if let stars = item.tracking.rating?.starCount { parts.append("\(stars) stars") }
            return parts.joined(separator: " - ")
        }
        if let stars = item.tracking.rating?.starCount {
            parts.append("\(stars) stars")
        }
        if item.media.ref.mediaType == "game" {
            let text = item.tracking.game?.currentPlaythrough?.progress.summary ?? ""
            if !text.isEmpty { parts.append(text) }
        } else if let progress = item.tracking.progress {
            if let progressText = progress.compactDisplayText(preferredMode: ProgressDisplayPreferences.mode(for: item.media.ref)) {
                parts.append(progressText)
            } else if item.media.ref.isSeries, LibraryViewModel.hasStatus(item, "Completed") {
                // The eye marks a series Read with no number (BK-001).
                parts.append("Complete")
            }
        } else if item.media.ref.mediaType == "book", LibraryViewModel.hasStatus(item, "Completed") {
            parts.append("Complete")
        }
        return parts.joined(separator: " - ")
    }
}

private struct LibrarySkeleton: View {
    let mode: LibraryViewMode
    let mediaType: String

    var body: some View {
        switch mode {
        case .grid:
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
                ForEach(0 ..< 12, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: PosterSlot.tagGrid.cornerRadius, style: .continuous)
                        .fill(.white.opacity(0.08))
                        .frame(width: gridArtworkSize.width, height: gridArtworkSize.height)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .list:
            LazyVStack(spacing: 10) {
                ForEach(0 ..< 6, id: \.self) { _ in
                    HStack(spacing: 14) {
                        RoundedRectangle(cornerRadius: PosterSlot.libraryRow.cornerRadius, style: .continuous)
                            .fill(.white.opacity(0.08))
                            .frame(width: listArtworkSize.width, height: listArtworkSize.height)

                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(.white.opacity(0.08))
                                .frame(height: 14)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(.white.opacity(0.06))
                                .frame(width: 130, height: 12)
                        }
                    }
                    .padding(10)
                    .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }

    private var gridArtworkSize: CGSize {
        PosterSlot.tagGrid.artworkSize(mediaType: mediaType, orientation: nil)
    }

    private var listArtworkSize: CGSize {
        PosterSlot.libraryRow.artworkSize(mediaType: mediaType, orientation: nil)
    }
}

private struct LibraryStateCard: View {
    let title: String
    let systemImage: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white.opacity(0.54))

            VStack(spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.58))
                    .multilineTextAlignment(.center)
            }

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .tint(.white.opacity(0.16))
            }
        }
        // No box: the message sits on the page.
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 18)
    }
}

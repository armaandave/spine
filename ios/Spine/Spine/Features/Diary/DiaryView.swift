import SwiftUI

@MainActor
@Observable
final class DiaryViewModel {
    var entries: [DiaryEntry] = [] {
        didSet {
            monthSections = DiaryMonthSection.sections(from: entries)
        }
    }
    private(set) var monthSections: [DiaryMonthSection] = []
    var filter: MediaFilterState
    var filterOptions: MediaFilterOptionsResponse = .empty
    /// The types the picker offers: those the user has on in Settings.
    private(set) var mediaTypes = APIConstants.fallbackMediaTypes
    var isBootstrapping = true
    var isLoading = false
    var isLoadingNextPage = false
    var isLoadingAllPages = false
    private var isRefreshing = false
    var errorMessage: String?
    var nextPageErrorMessage: String?
    var streamingPendingCount = 0

    var streamingPendingNote: String? {
        StreamingFilterCopy.pendingNote(pendingCount: streamingPendingCount, service: filter.service)
    }

    private let diaryRepository: DiaryRepository
    private let filterOptionsRepository: FilterOptionsRepository
    private let onUnauthorized: () -> Void
    private var nextPage: String?
    private var requestGeneration = 0
    private var didLoad = false
    private var isInitialLoadInFlight = false
    private var presentedFilter: MediaFilterState?

    var hasMorePages: Bool {
        nextPage != nil
    }

    /// More logs are there and nothing is loading. After a failed page, they wait for the next try.
    var canLoadRemainingPages: Bool {
        nextPage != nil && !isLoading && !isLoadingNextPage && !isLoadingAllPages && !isRefreshing
            && nextPageErrorMessage == nil
    }

    init(
        diaryRepository: DiaryRepository,
        filter: DiaryFilter? = nil,
        filterOptionsRepository: FilterOptionsRepository? = nil,
        enabledMediaTypes: [String]? = nil,
        onUnauthorized: @escaping () -> Void
    ) {
        self.diaryRepository = diaryRepository
        self.filterOptionsRepository = filterOptionsRepository ?? APIFilterOptionsRepository(client: AppEnvironment.apiClient)
        var mediaFilter = MediaFilterState()
        mediaFilter.tag = filter?.tag
        mediaFilter.itemId = filter?.itemId
        mediaFilter.hasReview = filter?.hasReview ?? false
        mediaFilter.liked = filter?.liked ?? false
        self.filter = mediaFilter
        // The remembered types, so the picker opens right instead of on every type.
        if let enabledMediaTypes {
            mediaTypes = APIConstants.pickerMediaTypes(enabled: enabledMediaTypes)
        }
        self.onUnauthorized = onUnauthorized
    }

    /// A diary narrowed by a full filter, such as a stats drill-down (`FilteredDiaryView`).
    init(
        diaryRepository: DiaryRepository,
        mediaFilter: MediaFilterState,
        filterOptionsRepository: FilterOptionsRepository? = nil,
        onUnauthorized: @escaping () -> Void
    ) {
        self.diaryRepository = diaryRepository
        self.filterOptionsRepository = filterOptionsRepository ?? APIFilterOptionsRepository(client: AppEnvironment.apiClient)
        filter = mediaFilter
        self.onUnauthorized = onUnauthorized
    }

    /// Offers only `types`. If the picked type was turned off, the diary goes back to All and this returns true.
    @discardableResult
    func setEnabledMediaTypes(_ types: [String]) -> Bool {
        mediaTypes = APIConstants.pickerMediaTypes(enabled: types)
        guard let selected = filter.mediaType, !mediaTypes.contains(selected) else { return false }
        filter.selectMediaType(nil)
        return true
    }

    func loadIfNeeded(loadsFilterOptions: Bool = false) async {
        guard !didLoad, !isInitialLoadInFlight else { return }
        isInitialLoadInFlight = true
        defer { isInitialLoadInFlight = false }

        if loadsFilterOptions {
            await loadFilterOptions()
            guard !Task.isCancelled else { return }
        }
        await load()
    }

    func load() async {
        requestGeneration += 1
        let generation = requestGeneration
        let requestFilter = diaryRequestFilter
        let preservesLastGoodContent = presentedFilter == requestFilter && !entries.isEmpty
        if !preservesLastGoodContent {
            entries = []
            nextPage = nil
            streamingPendingCount = 0
        }
        presentedFilter = requestFilter
        // Requests this one supersedes can't clear their own flags.
        isLoadingNextPage = false
        isLoadingAllPages = false
        isRefreshing = false
        isLoading = true
        errorMessage = nil
        nextPageErrorMessage = nil
        var wasCancelled = false
        defer {
            if generation == requestGeneration, requestFilter == diaryRequestFilter {
                isLoading = false
                if !wasCancelled {
                    isBootstrapping = false
                }
            }
        }

        do {
            let response = try await diaryRepository.page(filter: requestFilter, page: nil)
            guard generation == requestGeneration, requestFilter == diaryRequestFilter else { return }
            entries = response.results
            nextPage = APIPageCursor.nextPage(from: response.next)
            streamingPendingCount = response.streaming?.pendingCount ?? 0
            didLoad = true
        } catch is CancellationError {
            wasCancelled = true
            return
        } catch {
            guard generation == requestGeneration, requestFilter == diaryRequestFilter else { return }
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// After a write elsewhere, reloads every entry already shown, swapping each page in over its old rows as it
    /// comes: a new log shows with the first page, and `load()` would leave a diary scrolled past that page blank.
    func refreshLoadedEntries() async {
        let requestFilter = diaryRequestFilter
        guard didLoad, presentedFilter == requestFilter, !entries.isEmpty, errorMessage == nil else {
            await load()
            return
        }
        requestGeneration += 1
        let generation = requestGeneration
        // Requests this one supersedes can't clear their own flags.
        isLoading = false
        isLoadingNextPage = false
        isLoadingAllPages = false
        isRefreshing = true
        nextPageErrorMessage = nil
        let isCurrent = { [weak self] in
            generation == self?.requestGeneration && requestFilter == self?.diaryRequestFilter
        }
        defer {
            if generation == requestGeneration {
                isRefreshing = false
            }
        }

        do {
            var seen = Set<Int>()
            var fresh: [DiaryEntry] = []
            let pages = try await PagedReload.pages(covering: entries.count) { page in
                let response = try await diaryRepository.page(filter: requestFilter, page: page)
                guard isCurrent() else { throw CancellationError() }
                fresh += response.results.filter { seen.insert($0.id).inserted }
                entries = fresh + entriesBelow(fresh, ids: seen)
                // If a later page fails, the rest of the diary loads again from it: a log moved to an older date is there.
                nextPage = APIPageCursor.nextPage(from: response.next)
                return response
            }
            guard isCurrent(), let first = pages.first else { return }
            entries = fresh
            streamingPendingCount = first.streaming?.pendingCount ?? 0
        } catch is CancellationError {
            return
        } catch {
            // The entries already shown stay; the next refresh or pull to refresh tries again.
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// The shown entries whose pages haven't reloaded yet: those below the last reloaded one still on its old date (one
    /// on a new date can come from far below). A deleted log, or one moved to an older date, was above it and goes.
    private func entriesBelow(_ reloaded: [DiaryEntry], ids: Set<Int>) -> [DiaryEntry] {
        let end = reloaded.reversed().lazy.compactMap { entry in
            self.entries.firstIndex { $0.id == entry.id && $0.consumedAt == entry.consumedAt }
        }.first ?? -1
        return entries[(end + 1)...].filter { !ids.contains($0.id) }
    }

    func loadNextPageIfNeeded(currentEntry: DiaryEntry) async {
        guard let thresholdIndex = entries.index(entries.endIndex, offsetBy: -6, limitedBy: entries.startIndex) ?? entries.indices.first,
              let currentIndex = entries.firstIndex(where: { $0.id == currentEntry.id }),
              currentIndex >= thresholdIndex else {
            return
        }
        await loadNextPage()
    }

    func loadNextPage() async {
        guard !isLoading, !isLoadingNextPage, !isLoadingAllPages, !isRefreshing, let page = nextPage else { return }
        let generation = requestGeneration
        let requestFilter = diaryRequestFilter
        isLoadingNextPage = true
        nextPageErrorMessage = nil
        defer {
            if generation == requestGeneration, requestFilter == diaryRequestFilter {
                isLoadingNextPage = false
            }
        }

        do {
            let response = try await diaryRepository.page(filter: requestFilter, page: page)
            guard generation == requestGeneration, requestFilter == diaryRequestFilter else { return }
            let existingIDs = Set(entries.map(\.id))
            entries += response.results.filter { !existingIDs.contains($0.id) }
            nextPage = APIPageCursor.nextPage(from: response.next)
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration, requestFilter == diaryRequestFilter else { return }
            nextPageErrorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    func loadRemainingPages() async {
        guard !isLoading, !isLoadingNextPage, !isLoadingAllPages, !isRefreshing, nextPage != nil else { return }
        let generation = requestGeneration
        let requestFilter = diaryRequestFilter
        isLoadingAllPages = true
        nextPageErrorMessage = nil
        defer {
            if generation == requestGeneration, requestFilter == diaryRequestFilter {
                isLoadingAllPages = false
            }
        }

        do {
            while let page = nextPage {
                let response = try await diaryRepository.page(filter: requestFilter, page: page)
                guard generation == requestGeneration, requestFilter == diaryRequestFilter else { return }
                let existingIDs = Set(entries.map(\.id))
                entries += response.results.filter { !existingIDs.contains($0.id) }
                nextPage = APIPageCursor.nextPage(from: response.next)
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration, requestFilter == diaryRequestFilter else { return }
            nextPageErrorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    func loadFilterOptions() async {
        guard filter.itemId == nil else { return }
        prepareForFilterChangeIfNeeded()
        do {
            let requestFilter = diaryRequestFilter
            let options = try await filterOptionsRepository.options(scope: .diary, filter: requestFilter)
            guard requestFilter == diaryRequestFilter else { return }
            filterOptions = options
            let service = filter.service.pruned(toAvailable: options.streaming?.services ?? [])
            if service != filter.service {
                filter.service = service
            }
        } catch is CancellationError {
            return
        } catch {
            filterOptions = .empty
        }
    }

    private func prepareForFilterChangeIfNeeded() {
        let requestFilter = diaryRequestFilter
        guard presentedFilter != requestFilter else { return }

        requestGeneration += 1
        presentedFilter = requestFilter
        entries = []
        nextPage = nil
        streamingPendingCount = 0
        errorMessage = nil
        nextPageErrorMessage = nil
        isLoading = true
        isLoadingNextPage = false
        isLoadingAllPages = false
        isRefreshing = false
    }

    private var diaryRequestFilter: MediaFilterState {
        filter.diaryRequest
    }
}

struct MediaDiaryView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: DiaryViewModel

    private let title: String
    private let artworkOverride: DiaryEntryArtworkOverride
    private let diaryRepository: DiaryRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void

    init(
        title: String,
        itemId: Int,
        posterURL: String?,
        posterOrientation: PosterOrientation?,
        diaryRepository: DiaryRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        currentUserId: Int? = nil,
        selectedTab: AppTab = .diary,
        onSelectTab: @escaping (AppTab) -> Void = { _ in },
        onUnauthorized: @escaping () -> Void = {}
    ) {
        self.title = title
        self.artworkOverride = DiaryEntryArtworkOverride(url: posterURL, orientation: posterOrientation)
        self.diaryRepository = diaryRepository
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: DiaryViewModel(
            diaryRepository: diaryRepository,
            filter: DiaryFilter(itemId: itemId),
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        ZStack {
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    header

                    Group {
                        if viewModel.isBootstrapping || (viewModel.isLoading && viewModel.entries.isEmpty) {
                            ProgressView()
                                .tint(.white)
                                .frame(maxWidth: .infinity, minHeight: 320)
                        } else if let error = viewModel.errorMessage, viewModel.entries.isEmpty {
                            DiaryStateCard(
                                title: "Could not load logs",
                                systemImage: "exclamationmark.triangle",
                                message: error
                            )
                        } else if viewModel.entries.isEmpty {
                            DiaryStateCard(
                                title: "No logs",
                                systemImage: "calendar",
                                message: "Logs for this media will appear here."
                            )
                        } else {
                            DiaryEntryList(entries: viewModel.entries, artworkOverride: artworkOverride) { entry in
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
                            paginationFooter
                        }
                    }
                    .spineContentTransition(value: contentPhase)
                }
                .padding(.horizontal, 14)
                .padding(.top, 18)
                .padding(.bottom, 28)
            }
            .diaryPinnedHeaders()
            .refreshable {
                await viewModel.load()
            }
        }
        .background {
            // A faint wash of this title's artwork, like the Diary tab's.
            LogBackdrop(url: URL(string: artworkOverride.url ?? viewModel.entries.first?.media.displayPosterURL ?? ""))
        }
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden()
        .task {
            await viewModel.loadIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .letterboxdImportDidSucceed)) { _ in
            Task { await viewModel.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .storygraphImportDidSucceed)) { _ in
            Task { await viewModel.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .marginsImportDidSucceed)) { _ in
            Task { await viewModel.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .goodreadsImportDidSucceed)) { _ in
            Task { await viewModel.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .myAnimeListImportDidSucceed)) { _ in
            Task { await viewModel.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .diaryEntriesDidChange)) { _ in
            Task { await viewModel.refreshLoadedEntries() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaStateDidChange)) { _ in
            Task { await viewModel.refreshLoadedEntries() }
        }
        .navigationPage(.page)
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isBootstrapping || viewModel.isLoading,
            hasContent: !viewModel.entries.isEmpty,
            hasError: viewModel.errorMessage != nil
        )
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .bold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .contentShape(.circle)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Back")

                Text(title)
                    .font(.system(size: 32, weight: .black))
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }

        }
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private var paginationFooter: some View {
        VStack(spacing: 0) {
            Group {
                if viewModel.isLoadingNextPage {
                    ProgressView()
                        .tint(.white)
                } else if let error = viewModel.nextPageErrorMessage {
                    DiaryStateCard(title: "Could not load more", systemImage: "exclamationmark.triangle", message: error)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .spineContentTransition(value: paginationPhase)

            Color.clear
                .frame(height: 1)
        }
        .task {
            guard let last = viewModel.entries.last else { return }
            await viewModel.loadNextPageIfNeeded(currentEntry: last)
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
}

/// The Diary tab's two pages, switched from its title.
enum DiaryTabPage {
    case diary
    case activity
}

/// Where the diary is scrolled to, read when a month is tapped. A plain class, so scrolling redraws nothing.
private final class DiaryPlace {
    var offset: CGFloat = 0
    /// From the status bar to the tab bar.
    var pageHeight: CGFloat = 0
    /// The title's and the media bar's.
    var headerHeight: CGFloat = 0
    /// Where each month's first row was last drawn, from where month tabs pin.
    var firstRows: [String: CGFloat] = [:]
    var isJumping = false

    var showsHeader: Bool { offset < headerHeight }

    /// The month starts right under its tab, at the top of the page.
    func isAtTop(_ sectionID: String) -> Bool {
        firstRows[sectionID].map { abs($0 - DiaryMonthHeader.height) < 0.5 } ?? false
    }
}

struct DiaryView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewModel: DiaryViewModel
    @State private var monthDisplayMode: DiaryMonthDisplayMode = .expanded
    /// Counts the user's switches between the diary and the month index, for the haptic.
    @State private var monthSwitchCount = 0
    /// Once per diary: later changes come from Settings saves.
    @State private var hasCheckedEnabledMediaTypes = false
    /// The diary opens first on every launch; the title switches to Activity and back.
    @State private var page: DiaryTabPage = .diary
    /// Your Activity, made the first time it's shown.
    @State private var activityViewModel: ActivityFeedViewModel?
    /// The media bar picked a type on Activity: the diary loads it when it's shown again.
    @State private var diaryNeedsReload = false
    @State private var diaryPlace = DiaryPlace()
    @State private var monthIndexPosition = ScrollPosition(edge: .top)
    @State private var monthIndexMinHeight: CGFloat = 0

    private let username: String?
    private let diaryRepository: DiaryRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let activityRepository: ActivityRepository
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void

    init(
        username: String? = nil,
        diaryRepository: DiaryRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        activityRepository: ActivityRepository,
        currentUserId: Int? = nil,
        enabledMediaTypes: [String]? = nil,
        selectedTab: AppTab = .diary,
        onSelectTab: @escaping (AppTab) -> Void = { _ in },
        onUnauthorized: @escaping () -> Void = {}
    ) {
        self.username = username
        self.activityRepository = activityRepository
        self.diaryRepository = diaryRepository
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: DiaryViewModel(
            diaryRepository: diaryRepository,
            enabledMediaTypes: enabledMediaTypes,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if page == .activity {
                    activityScroll
                } else {
                    ScrollViewReader { diaryProxy in
                        ScrollViewReader { monthProxy in
                            ZStack {
                                diaryScroll(monthProxy: monthProxy)
                                    .opacity(monthDisplayMode == .expanded ? 1 : 0)
                                    .allowsHitTesting(monthDisplayMode == .expanded)
                                    .accessibilityHidden(monthDisplayMode != .expanded)
                                    .zIndex(monthDisplayMode == .expanded ? 1 : 0)

                                monthIndexScroll(diaryProxy: diaryProxy)
                                    .opacity(monthDisplayMode == .collapsed ? 1 : 0)
                                    .allowsHitTesting(monthDisplayMode == .collapsed)
                                    .accessibilityHidden(monthDisplayMode != .collapsed)
                                    .zIndex(monthDisplayMode == .collapsed ? 1 : 0)
                            }
                        }
                    }
                }
            }
            .background {
                // A faint wash of the newest row's artwork, like the log sheet's.
                LogBackdrop(url: URL(string: backdropURL ?? ""))
            }
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            // Only the user's own switches: a reload also returns to the diary, silently.
            .sensoryFeedback(.selection, trigger: monthSwitchCount)
            .sensoryFeedback(.selection, trigger: viewModel.filter.mediaType)
            .task {
                async let enabledTypes: Void = loadEnabledMediaTypes()
                await viewModel.loadIfNeeded(loadsFilterOptions: true)
                await enabledTypes
            }
            // The month index lists the months of the logs loaded so far, so the rest load quietly behind the first page.
            .onChange(of: viewModel.canLoadRemainingPages, initial: true) { _, canLoad in
                guard canLoad else { return }
                Task { await viewModel.loadRemainingPages() }
            }
            // Activity is read by your name: a new one (or the first, if it came late) starts it again.
            .onChange(of: username) { _, _ in
                activityViewModel = nil
                if page == .activity {
                    loadActivity()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .profileDidUpdate)) { notification in
                guard let profile = notification.userInfo?["profile"] as? UserProfile else { return }
                if viewModel.setEnabledMediaTypes(profile.preferences.enabledMediaTypes) {
                    Task {
                        await activityViewModel?.select(mediaType: nil)
                        await reloadDiary(loadsFilterOptions: true)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .letterboxdImportDidSucceed)) { _ in
                Task { await reloadDiary() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .storygraphImportDidSucceed)) { _ in
                Task { await reloadDiary() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .marginsImportDidSucceed)) { _ in
                Task { await reloadDiary() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .goodreadsImportDidSucceed)) { _ in
                Task { await reloadDiary() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .myAnimeListImportDidSucceed)) { _ in
                Task { await reloadDiary() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .diaryEntriesDidChange)) { _ in
                refreshAfterWrite()
            }
            .onReceive(NotificationCenter.default.publisher(for: .mediaStateDidChange)) { _ in
                refreshAfterWrite()
            }
            .onReceive(NotificationCenter.default.publisher(for: .streamingPreferencesDidChange)) { _ in
                Task {
                    // Read first: loading options can drop a removed service, but the shown results were filtered by it.
                    let hadServiceFilter = viewModel.filter.service.isActive
                    await viewModel.loadFilterOptions()
                    guard !Task.isCancelled, hadServiceFilter else { return }
                    await reloadDiary()
                }
            }
            .navigationPage(.root)
        }
    }

    private func diaryScroll(monthProxy: ScrollViewProxy) -> some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    mediaPicker
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { diaryPlace.headerHeight = $0 }
                diaryContent(monthProxy: monthProxy)
                    .spineContentTransition(value: contentPhase)
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 28)
        }
        .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, geometry in
            diaryPlace.offset = geometry.contentOffset.y + geometry.contentInsets.top
            diaryPlace.pageHeight = geometry.containerSize.height
        }
        .diaryPinnedHeaders()
        .refreshable {
            await reloadDiary()
        }
    }

    @ViewBuilder
    private func diaryContent(monthProxy: ScrollViewProxy) -> some View {
        if viewModel.isBootstrapping || (viewModel.isLoading && viewModel.entries.isEmpty) {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity, minHeight: 320)
        } else if let error = viewModel.errorMessage, viewModel.entries.isEmpty {
            DiaryStateCard(
                title: "Could not load diary",
                systemImage: "exclamationmark.triangle",
                message: error
            )
        } else if viewModel.entries.isEmpty {
            streamingPendingNote
            if viewModel.filter.service.isActive {
                DiaryStateCard(
                    title: StreamingFilterCopy.emptyTitle(
                        service: viewModel.filter.service,
                        options: viewModel.filterOptions.streaming
                    ),
                    systemImage: "play.tv",
                    message: StreamingFilterCopy.emptyMessage
                )
            } else {
                DiaryStateCard(
                    title: "No diary entries",
                    systemImage: "calendar",
                    message: "Logs you create from media pages will appear here."
                )
            }
        } else {
            streamingPendingNote
            DiaryEntryList(
                monthSections: viewModel.monthSections,
                onMonthHeaderTap: { showMonthIndex($0, proxy: monthProxy) },
                onFirstRowMove: { diaryPlace.firstRows[$0] = $1 }
            ) { entry in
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
            paginationFooter
        }
    }

    @ViewBuilder
    private var streamingPendingNote: some View {
        if let note = viewModel.streamingPendingNote {
            StreamingFilterPendingNote(text: note)
                .padding(.bottom, 12)
        }
    }

    private func monthIndexScroll(diaryProxy: ScrollViewProxy) -> some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0) {
                header
                mediaPicker
                DiaryMonthIndex(monthSections: viewModel.monthSections) { sectionID in
                    showDiary(sectionID, proxy: diaryProxy)
                }
                if viewModel.hasMorePages {
                    paginationStatus
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 28)
            .frame(minHeight: monthIndexMinHeight, alignment: .top)
        }
        .scrollPosition($monthIndexPosition)
        .diaryCleanTop()
    }

    private func showMonthIndex(_ sectionID: String, proxy: ScrollViewProxy) {
        // Only matters when loading the rest failed: the months still missing get another try.
        Task { await viewModel.loadRemainingPages() }
        if diaryPlace.showsHeader {
            // Both lists start with the title and the media bar: they stay where they are, even with too few months
            // to scroll that far.
            let offset = max(0, diaryPlace.offset)
            monthIndexMinHeight = diaryPlace.pageHeight + offset
            monthIndexPosition.scrollTo(y: offset)
        } else {
            // The month's whole year, from its heading. Undated logs have none.
            let section = viewModel.monthSections.first { $0.id == sectionID }
            scrollWithoutAnimation(proxy, to: DiaryDateFormatter.year(from: section?.titleDate) ?? sectionID)
        }
        withAnimation(monthTransitionAnimation) {
            monthDisplayMode = .collapsed
        }
        monthSwitchCount += 1
    }

    private func showDiary(_ sectionID: String, proxy: ScrollViewProxy) {
        guard !diaryPlace.isJumping else { return }
        diaryPlace.isJumping = true
        monthSwitchCount += 1
        Task {
            // The newest month is right under the media bar: with that still showing, the diary is already there.
            if !diaryPlace.showsHeader || sectionID != viewModel.monthSections.first?.id {
                await jump(to: sectionID, proxy: proxy)
            }
            withAnimation(monthTransitionAnimation) {
                monthDisplayMode = .expanded
            }
            diaryPlace.isJumping = false
        }
    }

    /// The diary only guesses the heights of the months it hasn't drawn, so a far jump can land months away. It goes
    /// again from where it landed, still behind the month list, until the month is at the top (usually twice) or the
    /// end of the diary keeps it lower.
    private func jump(to sectionID: String, proxy: ScrollViewProxy) async {
        diaryPlace.firstRows[sectionID] = nil
        var framesStill = 0
        for _ in 0..<10 {
            let offset = diaryPlace.offset
            scrollWithoutAnimation(proxy, to: sectionID)
            // A frame, for the list to draw where it landed.
            try? await Task.sleep(for: .milliseconds(16))
            framesStill = diaryPlace.offset == offset ? framesStill + 1 : 0
            if diaryPlace.isAtTop(sectionID) || framesStill == 3 { return }
        }
    }

    private func scrollWithoutAnimation(_ proxy: ScrollViewProxy, to id: String) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(id, anchor: .top)
        }
    }

    private var monthTransitionAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: SpineMotion.standardDuration)
    }

    private func reloadDiary(loadsFilterOptions: Bool = false) async {
        withAnimation(monthTransitionAnimation) {
            monthDisplayMode = .expanded
        }
        if loadsFilterOptions {
            await viewModel.loadFilterOptions()
            guard !Task.isCancelled else { return }
        }
        await viewModel.load()
    }

    private func loadEnabledMediaTypes() async {
        guard !hasCheckedEnabledMediaTypes,
              let enabled = try? await mediaRepository.meta().enabledMediaTypes else { return }
        hasCheckedEnabledMediaTypes = true
        if viewModel.setEnabledMediaTypes(enabled) {
            await activityViewModel?.select(mediaType: nil)
            await reloadDiary(loadsFilterOptions: true)
        }
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isBootstrapping || viewModel.isLoading,
            hasContent: !viewModel.entries.isEmpty,
            hasError: viewModel.errorMessage != nil
        )
    }

    private var header: some View {
        HStack(alignment: .center) {
            pageSwitch

            Spacer()

            // The filters are for logs; Activity has only the media bar. Hidden rather than gone, so the title stays put.
            MediaFilterButton(
                filter: $viewModel.filter,
                scope: .diary,
                options: viewModel.filterOptions,
                mediaTypes: viewModel.mediaTypes,
                surface: .glass,
                onUnauthorized: onUnauthorized
            ) {
                Task { await reloadDiary(loadsFilterOptions: true) }
            }
            .environment(\.colorScheme, .dark)
            .opacity(page == .diary ? 1 : 0)
            .allowsHitTesting(page == .diary)
            .accessibilityHidden(page != .diary)
        }
        .padding(.bottom, 14)
    }

    /// "Diary / Activity", as the profile's This Year / All Time: the page shown in full, the other dimmed, and a tap
    /// anywhere on it switches to the other.
    private var pageSwitch: some View {
        Button {
            show(page == .diary ? .activity : .diary)
        } label: {
            HStack(spacing: 0) {
                Text("Diary")
                    .opacity(page == .diary ? 1 : ProfileYearHeaderLayout.unchosen)
                Text(" / ")
                    .opacity(ProfileYearHeaderLayout.unchosen)
                Text("Activity")
                    .opacity(page == .activity ? 1 : ProfileYearHeaderLayout.unchosen)
            }
            .font(.system(size: 32, weight: .black))
            .foregroundStyle(.white)
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: page)
        .accessibilityLabel(page == .diary ? "Diary" : "Activity")
        .accessibilityHint(page == .diary ? "Shows your activity" : "Shows your diary")
    }

    private func show(_ next: DiaryTabPage) {
        guard next != page else { return }
        // Back from Activity, the diary is the list, not the month index it may have been on.
        monthDisplayMode = .expanded
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
            page = next
        }
        switch next {
        case .activity:
            loadActivity()
        case .diary:
            guard diaryNeedsReload else { return }
            diaryNeedsReload = false
            Task { await reloadDiary(loadsFilterOptions: true) }
        }
    }

    /// A log or a save made elsewhere. The page on screen refreshes now, the diary in place, keeping the scroll
    /// position and the month view; the other refreshes when it's next shown.
    private func refreshAfterWrite() {
        activityViewModel?.markStale()
        switch page {
        case .diary:
            Task { await viewModel.refreshLoadedEntries() }
        case .activity:
            diaryNeedsReload = true
            Task { await activityViewModel?.reloadIfStale() }
        }
    }

    /// Your Activity, made the first time it's shown, on the type the diary has: the type carries over.
    private func loadActivity() {
        if activityViewModel == nil, let username {
            activityViewModel = ActivityFeedViewModel(
                username: username,
                filter: .everything,
                pageSize: 40,
                activityRepository: activityRepository,
                onUnauthorized: onUnauthorized
            )
        }
        guard let activityViewModel else { return }
        let type = viewModel.filter.mediaType
        Task {
            await activityViewModel.select(mediaType: type)
            await activityViewModel.loadIfNeeded()
            await activityViewModel.reloadIfStale()
        }
    }

    private var mediaPicker: some View {
        MediaTypeBar(
            selectedType: selectedMediaTypeBinding,
            availableTypes: viewModel.mediaTypes,
            allowsEmptySelection: true,
            // The page ticks for every media type change, the filter sheet's too.
            playsHaptic: false
        ) { selectedType in
            let type = selectedType.isEmpty ? nil : selectedType
            viewModel.filter.selectMediaType(type)
            switch page {
            case .diary:
                Task { await reloadDiary(loadsFilterOptions: true) }
            case .activity:
                // One type for the tab: the diary takes it too, when it's next shown.
                diaryNeedsReload = true
                Task { await activityViewModel?.select(mediaType: type) }
            }
        }
        .padding(.bottom, 14)
    }

    private var activityScroll: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                header
                mediaPicker
                if let activityViewModel {
                    ActivityListContent(
                        viewModel: activityViewModel,
                        activityRepository: activityRepository,
                        diaryRepository: diaryRepository,
                        mediaRepository: mediaRepository,
                        trackingRepository: trackingRepository,
                        currentUserId: currentUserId,
                        selectedTab: selectedTab,
                        onSelectTab: onSelectTab,
                        onUnauthorized: onUnauthorized
                    )
                } else {
                    // Only before the signed-in user's name is known.
                    DiaryStateCard(
                        title: "Couldn't load activity",
                        systemImage: "exclamationmark.triangle",
                        message: "Try again in a moment."
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 28)
        }
        .diaryPinnedHeaders()
        .refreshable {
            await activityViewModel?.refresh()
        }
        // A write elsewhere marked it stale: back from a pushed page, or from another tab, it reloads.
        .onAppear {
            Task { await activityViewModel?.reloadIfStale() }
        }
    }

    private var backdropURL: String? {
        switch page {
        case .diary: viewModel.entries.first?.media.displayPosterURL
        case .activity: activityViewModel?.items.first?.media?.displayPosterURL
        }
    }

    private var selectedMediaTypeBinding: Binding<String> {
        Binding(
            get: { viewModel.filter.mediaType ?? "" },
            set: { viewModel.filter.selectMediaType($0.isEmpty ? nil : $0) }
        )
    }

    private var paginationFooter: some View {
        paginationStatus
            .task(id: viewModel.entries.last?.id) {
                guard let last = viewModel.entries.last else { return }
                await viewModel.loadNextPageIfNeeded(currentEntry: last)
            }
    }

    /// Below the diary and the month index: more logs on their way, or why they didn't come.
    private var paginationStatus: some View {
        Group {
            if viewModel.isLoadingNextPage || viewModel.isLoadingAllPages {
                ProgressView()
                    .tint(.white)
            } else if let error = viewModel.nextPageErrorMessage {
                DiaryStateCard(title: "Could not load more", systemImage: "exclamationmark.triangle", message: error)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, minHeight: 56)
    }
}

/// Blurs whatever scrolls under the status bar, fading out by the bottom of it, so the page's
/// backdrop shows through instead of a solid band. It ends where month headers pin, so it
/// never hazes a pinned header's title.
struct DiaryTopSoftScrim: View {
    private static let fade: CGFloat = 14

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.safeAreaInsets.top
            Rectangle()
                .fill(.ultraThinMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: max(0, height - Self.fade) / max(height, 1)),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .frame(height: height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(edges: .top)
        }
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

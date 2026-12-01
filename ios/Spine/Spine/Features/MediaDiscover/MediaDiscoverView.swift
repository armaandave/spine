import SwiftUI

@MainActor
@Observable
final class MediaDiscoverViewModel {
    var results: [MediaSummary] = []
    var isLoading = false
    var isLoadingNextPage = false
    var errorMessage: String?
    /// The server needs the user to choose their streaming services before a Service filter can work.
    var needsStreamingServices = false
    var totalCount = 0
    /// The filter sheet's choices. A genre, year or platform page narrows only by service (ST-302).
    var filter = MediaFilterState()
    /// The user's services for the filter sheet; until they load, the sheet has no Service section.
    var filterOptions: MediaFilterOptionsResponse = .empty

    private let mediaRepository: MediaRepository
    private let streamingRepository: StreamingRepository
    private let onUnauthorized: () -> Void
    private(set) var request: MediaDiscoverRequest
    private var nextPage: String?
    private var hasAttemptedInitialLoad = false
    /// Bumped by every load, so a response for earlier criteria is dropped.
    private var requestGeneration = 0

    init(
        request: MediaDiscoverRequest,
        mediaRepository: MediaRepository,
        streamingRepository: StreamingRepository = AppRepositories.current().streaming,
        onUnauthorized: @escaping () -> Void
    ) {
        self.request = request
        self.mediaRepository = mediaRepository
        self.streamingRepository = streamingRepository
        self.onUnauthorized = onUnauthorized
        filter.service = request.service
    }

    var hasMorePages: Bool {
        nextPage != nil
    }

    var isLoadingInitial: Bool {
        !hasAttemptedInitialLoad || isLoading
    }

    /// The results are narrowed to the user's services, or some of them.
    var filtersByService: Bool {
        request.service.isActive
    }

    /// The filter sheet was applied: another service starts the results over.
    func applyFilter() async {
        guard request.supportsServiceFilter, request.service != filter.service else { return }
        request.service = filter.service
        await reloadForNewCriteria()
    }

    /// The user's services, for the filter sheet's Service section. A service they no longer have leaves the filter.
    func loadFilterOptions() async {
        guard request.supportsServiceFilter else { return }
        do {
            let preferences = try await streamingRepository.preferences()
            let services = preferences.providers.map {
                StreamingFilterServiceOption(providerId: $0.providerId, label: $0.name, logoURL: $0.logoUrl)
            }
            filterOptions = MediaFilterOptionsResponse(
                sorts: [],
                genres: [],
                languages: [],
                years: [],
                streaming: StreamingFilterOptions(
                    available: true,
                    region: preferences.region,
                    regionName: preferences.regionName,
                    services: services
                )
            )
            filter.service = filter.service.pruned(toAvailable: services)
        } catch is CancellationError {
            return
        } catch {
            // The sheet keeps the services it had, or none; the results stay as they are.
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// The user edited their services: one they removed leaves the filter, and My services now means the new set.
    func streamingPreferencesDidChange() async {
        await loadFilterOptions()
        if request.service != filter.service {
            await applyFilter()
        } else if filtersByService {
            await load()
        }
    }

    func loadNextPageIfNeeded(currentItem: MediaSummary) async {
        guard shouldLoadNextPage(currentItem: currentItem) else { return }
        await loadNextPage()
    }

    /// Starts over from the first page. A load already in flight is superseded, not waited on.
    func load() async {
        requestGeneration += 1
        let generation = requestGeneration
        request.page = nil
        isLoading = true
        isLoadingNextPage = false
        errorMessage = nil
        needsStreamingServices = false
        defer {
            if generation == requestGeneration {
                isLoading = false
            }
        }

        do {
            let response = try await mediaRepository.discover(request)
            guard generation == requestGeneration else { return }
            results = response.results
            totalCount = response.count
            nextPage = Self.page(from: response.next)
            hasAttemptedInitialLoad = true
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration else { return }
            hasAttemptedInitialLoad = true
            needsStreamingServices = filtersByService && StreamingFilterRules.isChooseServicesError(error)
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// New criteria start from an empty grid, so an error or empty result is never hidden behind old results.
    private func reloadForNewCriteria() async {
        results = []
        totalCount = 0
        nextPage = nil
        await load()
    }

    func loadNextPage() async {
        guard let nextPage, !isLoadingNextPage else { return }
        let generation = requestGeneration
        request.page = nextPage
        isLoadingNextPage = true
        defer {
            if generation == requestGeneration {
                isLoadingNextPage = false
            }
        }

        do {
            let response = try await mediaRepository.discover(request)
            guard generation == requestGeneration else { return }
            let existing = Set(results.map(\.id))
            results += response.results.filter { !existing.contains($0.id) }
            totalCount = response.count
            self.nextPage = Self.page(from: response.next)
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration else { return }
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    private func shouldLoadNextPage(currentItem: MediaSummary) -> Bool {
        guard nextPage != nil,
              !isLoading,
              !isLoadingNextPage,
              let index = results.firstIndex(where: { $0.id == currentItem.id }) else { return false }
        // As far ahead as the artwork prefetch, so the next page's posters can be prefetched before they're reached.
        return index >= results.count - ArtworkPrefetch.lookahead
    }

    static func page(from urlString: String?) -> String? {
        guard let urlString,
              let components = URLComponents(string: urlString) else { return nil }
        return components.queryItems?.first(where: { $0.name == "page" })?.value
    }
}

struct MediaDiscoverView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: MediaDiscoverViewModel
    @State private var selectedMedia: MediaBrowsingSelection?
    @State private var isChoosingStreamingServices = false
    /// How far the page has scrolled: only the plate and the art at the top read it, so scrolling redraws those.
    @State private var scroll = LibraryScroll()
    /// The first poster: the art at the top of the page, and the plate's hint of color.
    @State private var headerArtURL: URL?
    @State private var headerAccentHex: String?

    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let diaryRepository: DiaryRepository
    private let listRepository: ListRepository
    private let streamingRepository: StreamingRepository
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void

    init(
        request: MediaDiscoverRequest,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        diaryRepository: DiaryRepository,
        listRepository: ListRepository = AppRepositories.current().lists,
        streamingRepository: StreamingRepository = AppRepositories.current().streaming,
        currentUserId: Int? = nil,
        selectedTab: AppTab = .home,
        onSelectTab: @escaping (AppTab) -> Void = { _ in },
        onUnauthorized: @escaping () -> Void = {}
    ) {
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.diaryRepository = diaryRepository
        self.listRepository = listRepository
        self.streamingRepository = streamingRepository
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: MediaDiscoverViewModel(
            request: request,
            mediaRepository: mediaRepository,
            streamingRepository: streamingRepository,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            // The first poster, blurred, from under the status bar down past the plate, as on Library.
            LibraryBlurredTop(url: headerArtURL, scroll: scroll)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    // The page starts under the plate.
                    Color.clear
                        .frame(height: DiscoverPlateLayout.contentTop)
                    content
                        .spineContentTransition(value: contentPhase)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 28)
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                // Past the art's height nothing up top changes, so the offset stops there.
                min(geometry.contentOffset.y + geometry.contentInsets.top, LibraryPlateLayout.scrollCap)
            } action: { _, offset in
                scroll.offset = offset
            }
            .scrollEdgeEffectHidden(true, for: .top)
            // Posters slide under the plate and are gone at its top edge, so none show between it and the buttons.
            .mask {
                GeometryReader { proxy in
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: DiscoverPlateLayout.fade)
                        Rectangle()
                    }
                    .padding(.top, proxy.safeAreaInsets.top + DiscoverPlateLayout.plateTop)
                    .ignoresSafeArea(edges: .top)
                }
            }

            plate
                .padding(.horizontal, 16)
                .padding(.top, DiscoverPlateLayout.plateTop)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                MediaDiscoverBackButton {
                    dismiss()
                }
            }
            // Only once your services have loaded: the sheet's one section is Service.
            if viewModel.request.supportsServiceFilter, viewModel.filterOptions.streaming != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    MediaFilterButton(
                        filter: $viewModel.filter,
                        scope: .discover(mediaType: viewModel.request.mediaType),
                        options: viewModel.filterOptions,
                        mediaTypes: [],
                        showsTagFilter: false,
                        surface: .toolbar,
                        onUnauthorized: onUnauthorized
                    ) {
                        Task { await viewModel.applyFilter() }
                    }
                }
            }
        }
        .task {
            if viewModel.results.isEmpty {
                await viewModel.load()
            }
        }
        .task {
            if viewModel.filterOptions.streaming == nil {
                await viewModel.loadFilterOptions()
            }
        }
        // Reloads empty the grid first: the art waits for the new first poster, or fades once the page ends empty.
        .onChange(of: viewModel.results.first?.displayPosterURL, initial: true) { _, poster in
            guard poster != nil || !viewModel.isLoading else { return }
            setHeaderArt(viewModel.results.first)
        }
        .onChange(of: viewModel.isLoading) {
            guard !viewModel.isLoading, viewModel.results.isEmpty else { return }
            setHeaderArt(nil)
        }
        .sheet(isPresented: $isChoosingStreamingServices) {
            StreamingServicesSheet(repository: streamingRepository, onUnauthorized: onUnauthorized)
        }
        .onReceive(NotificationCenter.default.publisher(for: .streamingPreferencesDidChange)) { _ in
            Task { await viewModel.streamingPreferencesDidChange() }
        }
        .background(Color.black)
        .pushDestination(item: $selectedMedia) { selection in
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
        .navigationPage(.exploring)
    }

    /// Library's glass plate: the media type, then the genre, year or platform as the title. As the page scrolls it
    /// condenses to a slim bar that keeps the title. Nothing on it takes touches, so a drag that starts on it scrolls
    /// the page.
    private var plate: some View {
        LibraryPlate(
            scroll: scroll,
            kicker: MediaTypeTheme.theme(for: viewModel.request.mediaType).displayName,
            accentHex: headerAccentHex,
            fullHeight: DiscoverPlateLayout.fullHeight
        ) {
            Text(viewModel.request.title)
                .font(.system(size: 30, weight: .black))
                .tracking(-0.5)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.22), radius: 5, y: 1)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.trailing, 18)
                .frame(height: LibraryPlateLayout.titleHeight)
                .accessibilityAddTraits(.isHeader)
        } trailing: {
            EmptyView()
        } bar: {
            EmptyView()
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoadingInitial, viewModel.results.isEmpty {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity, minHeight: 320)
        } else if viewModel.needsStreamingServices, viewModel.results.isEmpty {
            ContentUnavailableView {
                Label("Choose your streaming services", systemImage: "play.tv")
            } description: {
                Text("Pick the services you subscribe to and see what's streaming on them.")
            } actions: {
                Button("Choose Services") {
                    isChoosingStreamingServices = true
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
            }
            .padding(.top, 40)
        } else if let error = viewModel.errorMessage, viewModel.results.isEmpty {
            ContentUnavailableView("Could not load media", systemImage: "exclamationmark.triangle", description: Text(error))
                .padding(.top, 40)
        } else if viewModel.results.isEmpty, viewModel.filtersByService {
            ContentUnavailableView(
                StreamingFilterCopy.emptyTitle(
                    service: viewModel.request.service,
                    options: viewModel.filterOptions.streaming
                ),
                systemImage: "play.tv",
                description: Text(StreamingFilterCopy.emptyMessage)
            )
            .padding(.top, 40)
        } else if viewModel.results.isEmpty {
            ContentUnavailableView("No results", systemImage: "square.grid.2x2", description: Text("Try another media detail pill."))
                .padding(.top, 40)
        } else {
            grid
        }
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
            ForEach(viewModel.results) { media in
                let marks = LibraryPosterMarks.marks(ifLogged: media.userState)
                Button {
                    selectedMedia = MediaBrowsingSelection(
                        ref: media.ref,
                        within: viewModel.results.map(\.ref)
                    )
                } label: {
                    MediaArtwork(
                        url: media.displayPosterURL,
                        title: media.title,
                        slot: .tagGrid,
                        mediaType: media.ref.mediaType,
                        orientation: media.posterOrientation
                    )
                    .posterHoldMenu(media)
                    .shadow(color: .black.opacity(0.28), radius: 10, y: 5)
                    .posterMarksPill(marks)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LibraryPosterMarks.spoken("View \(media.title)", with: marks))
                .prefetchingArtwork(after: media, in: viewModel.results) { $0.artworkRequest(slot: .tagGrid) }
                .task {
                    await viewModel.loadNextPageIfNeeded(currentItem: media)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoadingInitial,
            hasContent: !viewModel.results.isEmpty,
            hasError: viewModel.errorMessage != nil
        )
    }

    private func setHeaderArt(_ first: MediaSummary?) {
        withAnimation(.smooth(duration: 0.6)) {
            headerArtURL = first?.displayPosterURL.flatMap(URL.init(string:))
            headerAccentHex = first?.posterAccentColor
        }
    }
}

/// The plate's place on the page: under the back and filter buttons, as on a list's page.
private enum DiscoverPlateLayout {
    /// The type and the title: Library's plate without its type bar.
    static let fullHeight: CGFloat = 96
    /// The plate's gap below the buttons.
    static let plateTop: CGFloat = 8
    /// The first row starts this far below the buttons: under the plate, after Library's gap.
    static let contentTop: CGFloat = plateTop + fullHeight + 16
    /// Scrolled posters fade out over this much at the plate's top edge.
    static let fade: CGFloat = 12
}

/// Goes in a toolbar item, which draws the glass around it; the frame keeps the whole circle tappable.
struct MediaDiscoverBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 17, weight: .bold))
                .frame(width: 38, height: 38)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Back")
    }
}

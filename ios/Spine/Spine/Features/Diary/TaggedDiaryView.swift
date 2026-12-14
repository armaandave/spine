import SwiftUI

enum TaggedDiaryTab: String, CaseIterable, Identifiable {
    case diary = "Diary"
    case grid = "Grid"

    var id: String { rawValue }
}

struct TaggedDiaryMedia: Identifiable {
    let entry: DiaryEntry

    var id: String { entry.media.ref.id }
    var media: DiaryMedia { entry.media }
}

@MainActor
@Observable
final class TaggedDiaryViewModel {
    var entries: [DiaryEntry] = []
    var filter = MediaFilterState()
    var isLoading = true
    var errorMessage: String?
    var selectedTab: TaggedDiaryTab = .diary
    /// The types the media bar and the filter sheet offer: those the signed-in user has on.
    let mediaTypes = APIConstants.pickerMediaTypes(enabled: SignedInUserCache().load()?.enabledMediaTypes ?? [])

    private let tag: String
    private let diaryRepository: DiaryRepository
    private let onUnauthorized: () -> Void
    /// Bumped by every load, so one asked for before the type changed is dropped when it lands.
    private var generation = 0

    init(tag: String, diaryRepository: DiaryRepository, onUnauthorized: @escaping () -> Void) {
        self.tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        self.diaryRepository = diaryRepository
        self.onUnauthorized = onUnauthorized
    }

    var media: [TaggedDiaryMedia] {
        Self.uniqueMedia(from: entries)
    }

    /// The media bar picked a type, nil for every type.
    func select(mediaType: String?) async {
        guard filter.mediaType != mediaType else { return }
        filter.selectMediaType(mediaType)
        entries = []
        await load()
    }

    func load() async {
        generation += 1
        let current = generation
        isLoading = true
        errorMessage = nil
        defer {
            if current == generation {
                isLoading = false
            }
        }

        do {
            var requestFilter = filter.diaryRequest
            requestFilter.tag = tag
            let loaded = try await diaryRepository.list(filter: requestFilter)
            guard current == generation else { return }
            entries = loaded
        } catch {
            guard current == generation else { return }
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    static func uniqueMedia(from entries: [DiaryEntry]) -> [TaggedDiaryMedia] {
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard seen.insert(entry.media.ref.id).inserted else { return nil }
            return TaggedDiaryMedia(entry: entry)
        }
    }
}

struct TaggedDiaryView: View {
    @State private var viewModel: TaggedDiaryViewModel

    private let tag: String
    private let diaryRepository: DiaryRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void

    init(
        tag: String,
        diaryRepository: DiaryRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        currentUserId: Int? = nil,
        selectedTab: AppTab = .diary,
        onSelectTab: @escaping (AppTab) -> Void = { _ in },
        onUnauthorized: @escaping () -> Void = {}
    ) {
        let trimmedTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        self.tag = trimmedTag
        self.diaryRepository = diaryRepository
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: TaggedDiaryViewModel(
            tag: trimmedTag,
            diaryRepository: diaryRepository,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        ZStack {
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    DiaryPageTitle(title: tag)
                    mediaBar
                    viewToggle
                    content
                        .spineContentTransition(value: contentPhase)
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .diaryPinnedHeaders()
            .refreshable {
                await viewModel.load()
            }
        }
        .background {
            // A faint wash of the newest log's artwork, like the Diary tab's.
            LogBackdrop(url: URL(string: viewModel.entries.first?.media.displayPosterURL ?? ""))
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                MediaFilterButton(
                    filter: $viewModel.filter,
                    scope: .diary,
                    mediaTypes: viewModel.mediaTypes,
                    showsTagFilter: false,
                    surface: .toolbar
                ) {
                    Task { await viewModel.load() }
                }
            }
        }
        .navigationPage(.page)
        .task {
            if viewModel.entries.isEmpty {
                await viewModel.load()
            }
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
            Task { await viewModel.load() }
        }
    }

    /// The same type as the filter sheet's. A tap goes through `select`, which empties the page and loads the type;
    /// a type picked in the sheet reaches the bar through `get`.
    private var mediaBar: some View {
        MediaTypeBar(
            selectedType: Binding(
                get: { viewModel.filter.mediaType ?? "" },
                set: { _ in }
            ),
            availableTypes: viewModel.mediaTypes,
            allowsEmptySelection: true
        ) { type in
            Task { await viewModel.select(mediaType: type.isEmpty ? nil : type) }
        }
        .padding(.bottom, 14)
    }

    private var viewToggle: some View {
        Picker("View", selection: $viewModel.selectedTab) {
            ForEach(TaggedDiaryTab.allCases) { tab in
                Text(tab.rawValue).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        // White on dark glass whatever the phone's appearance, like the month headers.
        .environment(\.colorScheme, .dark)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading, viewModel.entries.isEmpty {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity, minHeight: 320)
        } else if let error = viewModel.errorMessage, viewModel.entries.isEmpty {
            DiaryStateCard(
                title: "Could not load tag",
                systemImage: "exclamationmark.triangle",
                message: error
            )
        } else if viewModel.entries.isEmpty {
            DiaryStateCard(
                title: "No logs for \(tag)",
                systemImage: "tag",
                message: "Diary logs with this tag will appear here."
            )
        } else {
            switch viewModel.selectedTab {
            case .diary:
                DiaryEntryList(entries: viewModel.entries) { entry in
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
            case .grid:
                mediaGrid
            }
        }
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoading,
            hasContent: !viewModel.entries.isEmpty,
            hasError: viewModel.errorMessage != nil
        )
    }

    private var mediaGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
            ForEach(viewModel.media) { item in
                // The poster stands for the title's first log on the page: that log's own stars and heart.
                let marks = LibraryPosterMarks.marks(rating: item.entry.rating, liked: item.entry.liked)
                NavigationLink {
                    MediaDetailView(
                        ref: item.media.ref,
                        browsingContext: MediaBrowsingContext(
                            refs: viewModel.media.map(\.media.ref),
                            selected: item.media.ref
                        ),
                        mediaRepository: mediaRepository,
                        trackingRepository: trackingRepository,
                        diaryRepository: diaryRepository,
                        selectedTab: selectedTab,
                        onSelectTab: onSelectTab,
                        onUnauthorized: onUnauthorized
                    )
                } label: {
                    MediaArtwork(
                        url: item.media.displayPosterURL,
                        title: item.media.title,
                        slot: .tagGrid,
                        mediaType: item.media.ref.mediaType,
                        orientation: item.media.posterOrientation
                    )
                    .posterHoldMenu(item.media.summary)
                    .shadow(color: .black.opacity(0.28), radius: 10, y: 5)
                    .posterMarksPill(marks)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LibraryPosterMarks.spoken("View \(item.media.title)", with: marks))
                .prefetchingArtwork(after: item, in: viewModel.media) {
                    MediaArtwork.imageRequest(
                        url: $0.media.displayPosterURL,
                        slot: .tagGrid,
                        mediaType: $0.media.ref.mediaType,
                        orientation: $0.media.posterOrientation
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

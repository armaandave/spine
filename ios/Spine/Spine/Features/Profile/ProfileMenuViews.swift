import SwiftUI
import UIKit

@MainActor
@Observable
private final class ProfileDiaryFilterViewModel {
    var entries: [DiaryEntry] = []
    var isLoading = true
    var errorMessage: String?

    private var filter = MediaFilterState()
    private let diaryRepository: DiaryRepository
    private let onUnauthorized: () -> Void
    /// Bumped by every load, so one asked for before the type changed is dropped when it lands.
    private var generation = 0

    init(hasReview: Bool, diaryRepository: DiaryRepository, onUnauthorized: @escaping () -> Void) {
        self.diaryRepository = diaryRepository
        self.onUnauthorized = onUnauthorized
        filter.hasReview = hasReview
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
            let loaded = try await diaryRepository.list(filter: filter.diaryRequest)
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
}

struct ProfileReviewsView: View {
    @State private var viewModel: ProfileDiaryFilterViewModel

    private let isOwnProfile: Bool
    private let mediaTypes: [String]
    private let diaryRepository: DiaryRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void

    /// Your reviews, or with a username someone else's. `mediaTypes` are the owner's, for the media bar.
    init(
        username: String? = nil,
        mediaTypes: [String],
        diaryRepository: DiaryRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        currentUserId: Int? = nil,
        selectedTab: AppTab,
        onSelectTab: @escaping (AppTab) -> Void,
        onUnauthorized: @escaping () -> Void
    ) {
        let scopedDiaryRepository = username.map(diaryRepository.owned(by:)) ?? diaryRepository
        isOwnProfile = username == nil
        self.mediaTypes = mediaTypes
        self.diaryRepository = scopedDiaryRepository
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: ProfileDiaryFilterViewModel(
            hasReview: true,
            diaryRepository: scopedDiaryRepository,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        ProfileDiaryEntriesScreen(
            title: "Reviews",
            emptyTitle: "No reviews yet",
            emptyMessage: isOwnProfile ? "Reviews you write from media pages will appear here." : "Their reviews will appear here.",
            mediaTypes: mediaTypes,
            viewModel: viewModel,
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

struct ProfileLogsView: View {
    @State private var viewModel: ProfileDiaryFilterViewModel

    private let mediaTypes: [String]
    private let diaryRepository: DiaryRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void

    /// `mediaTypes` are the owner's, for the media bar.
    init(
        username: String,
        mediaTypes: [String],
        diaryRepository: DiaryRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        currentUserId: Int? = nil,
        selectedTab: AppTab,
        onSelectTab: @escaping (AppTab) -> Void,
        onUnauthorized: @escaping () -> Void
    ) {
        let scopedDiaryRepository = diaryRepository.owned(by: username)
        self.mediaTypes = mediaTypes
        self.diaryRepository = scopedDiaryRepository
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: ProfileDiaryFilterViewModel(
            hasReview: false,
            diaryRepository: scopedDiaryRepository,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        ProfileDiaryEntriesScreen(
            title: "Diary",
            emptyTitle: "No logs yet",
            emptyMessage: "Their logs will appear here.",
            mediaTypes: mediaTypes,
            viewModel: viewModel,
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

struct ProfileLikesView: View {
    @State private var viewModel: ProfileLikesViewModel
    /// The media bar's type, "" for every type.
    @State private var pickedType = ""

    private let mediaTypes: [String]
    private let diaryRepository: DiaryRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void
    private let isOwnProfile: Bool

    /// Your liked media, or with a username someone else's. `mediaTypes` are the owner's, for the media bar.
    init(
        username: String? = nil,
        mediaTypes: [String],
        profileRepository: ProfileRepository,
        diaryRepository: DiaryRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        currentUserId: Int? = nil,
        selectedTab: AppTab,
        onSelectTab: @escaping (AppTab) -> Void,
        onUnauthorized: @escaping () -> Void
    ) {
        isOwnProfile = username == nil
        self.mediaTypes = mediaTypes
        self.diaryRepository = diaryRepository
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: ProfileLikesViewModel(
            profileRepository: profileRepository,
            username: username,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        ZStack {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 16) {
                    MediaTypeBar(selectedType: $pickedType, availableTypes: mediaTypes, allowsEmptySelection: true)

                    let shown = Self.liked(viewModel.media, ofType: pickedType)
                    Group {
                        if viewModel.isLoading, viewModel.media.isEmpty {
                            ProgressView()
                                .tint(.white)
                                .frame(maxWidth: .infinity, minHeight: 320)
                        } else if let error = viewModel.errorMessage, viewModel.media.isEmpty {
                            DiaryStateCard(title: "Could not load likes", systemImage: "exclamationmark.triangle", message: error)
                        } else if shown.isEmpty {
                            DiaryStateCard(
                                title: "No liked media yet",
                                systemImage: "heart",
                                message: isOwnProfile ? "Media you like while logging will appear here." : "Media they like will appear here."
                            )
                        } else {
                            mediaGrid(shown)
                        }
                    }
                    .spineContentTransition(value: contentPhase)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .refreshable {
                await viewModel.load()
            }
        }
        .navigationTitle("Likes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task {
            if viewModel.media.isEmpty {
                await viewModel.load()
            }
        }
        .navigationPage(.page)
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoading,
            hasContent: !viewModel.media.isEmpty,
            hasError: viewModel.errorMessage != nil
        )
    }

    /// The likes of the media bar's type, all of them for ""; TV takes its seasons and episodes too.
    static func liked(_ media: [MediaSummary], ofType type: String) -> [MediaSummary] {
        guard !type.isEmpty else { return media }
        return media.filter { type == "tv" ? $0.ref.isTVFamily : $0.ref.mediaType == type }
    }

    private func mediaGrid(_ media: [MediaSummary]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
            ForEach(media) { item in
                let marks = LibraryPosterMarks.marks(ifLogged: item.userState)
                NavigationLink {
                    MediaDetailView(
                        ref: item.ref,
                        browsingContext: MediaBrowsingContext(
                            refs: media.map(\.ref),
                            selected: item.ref
                        ),
                        mediaRepository: mediaRepository,
                        trackingRepository: trackingRepository,
                        diaryRepository: diaryRepository,
                        currentUserId: currentUserId,
                        selectedTab: selectedTab,
                        onSelectTab: onSelectTab,
                        onUnauthorized: onUnauthorized
                    )
                } label: {
                    MediaArtwork(
                        url: item.displayPosterURL,
                        title: item.title,
                        slot: .tagGrid,
                        mediaType: item.ref.mediaType,
                        orientation: item.posterOrientation
                    )
                    .posterHoldMenu(item)
                    .shadow(color: .black.opacity(0.28), radius: 10, y: 5)
                    .posterMarksPill(marks)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(LibraryPosterMarks.spoken("View \(item.title)", with: marks))
                .prefetchingArtwork(after: item, in: media) { $0.artworkRequest(slot: .tagGrid) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
@Observable
private final class ProfileLikesViewModel {
    var media: [MediaSummary] = []
    var isLoading = true
    var errorMessage: String?

    private let profileRepository: ProfileRepository
    private let username: String?
    private let onUnauthorized: () -> Void

    init(profileRepository: ProfileRepository, username: String?, onUnauthorized: @escaping () -> Void) {
        self.profileRepository = profileRepository
        self.username = username
        self.onUnauthorized = onUnauthorized
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            media = try await profileRepository.likedMedia(username: username)
        } catch {
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }
}

private struct ProfileDiaryEntriesScreen: View {
    let title: String
    let emptyTitle: String
    let emptyMessage: String
    let mediaTypes: [String]
    let viewModel: ProfileDiaryFilterViewModel
    let diaryRepository: DiaryRepository
    let mediaRepository: MediaRepository
    let trackingRepository: TrackingRepository
    let currentUserId: Int?
    let selectedTab: AppTab
    let onSelectTab: (AppTab) -> Void
    let onUnauthorized: () -> Void

    /// The media bar's type, "" for every type.
    @State private var pickedType = ""

    var body: some View {
        ZStack {
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    DiaryPageTitle(title: title)
                    MediaTypeBar(selectedType: $pickedType, availableTypes: mediaTypes, allowsEmptySelection: true) { type in
                        Task { await viewModel.select(mediaType: type.isEmpty ? nil : type) }
                    }
                    .padding(.bottom, 14)

                    Group {
                        if viewModel.isLoading, viewModel.entries.isEmpty {
                            ProgressView()
                                .tint(.white)
                                .frame(maxWidth: .infinity, minHeight: 320)
                        } else if let error = viewModel.errorMessage, viewModel.entries.isEmpty {
                            DiaryStateCard(title: "Could not load \(title.lowercased())", systemImage: "exclamationmark.triangle", message: error)
                        } else if viewModel.entries.isEmpty {
                            DiaryStateCard(title: emptyTitle, systemImage: "text.bubble", message: emptyMessage)
                        } else {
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
                        }
                    }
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
        .task {
            if viewModel.entries.isEmpty {
                await viewModel.load()
            }
        }
        .navigationPage(.page)
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoading,
            hasContent: !viewModel.entries.isEmpty,
            hasError: viewModel.errorMessage != nil
        )
    }
}

@MainActor
@Observable
private final class ProfileTagsViewModel {
    var tags: [DiaryTagSuggestion] = []
    var isLoading = true
    var errorMessage: String?

    private let diaryRepository: DiaryRepository
    private let onUnauthorized: () -> Void

    init(diaryRepository: DiaryRepository, onUnauthorized: @escaping () -> Void) {
        self.diaryRepository = diaryRepository
        self.onUnauthorized = onUnauthorized
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            tags = try await diaryRepository.allTagsWithMedia(mine: true).sorted { lhs, rhs in
                if lhs.usageCount != rhs.usageCount {
                    return lhs.usageCount > rhs.usageCount
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        } catch {
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    func filteredTags(matching query: String) -> [DiaryTagSuggestion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return tags }
        return tags.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }
}

struct ProfileTagsView: View {
    @State private var viewModel: ProfileTagsViewModel
    @State private var searchText = ""
    @State private var isSearching = false
    @FocusState private var isSearchFocused: Bool

    private let diaryRepository: DiaryRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void
    private let isOwnProfile: Bool

    /// Your tags, or with a username someone else's.
    init(
        username: String? = nil,
        diaryRepository: DiaryRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        currentUserId: Int? = nil,
        selectedTab: AppTab,
        onSelectTab: @escaping (AppTab) -> Void,
        onUnauthorized: @escaping () -> Void
    ) {
        let scopedDiaryRepository = username.map(diaryRepository.owned(by:)) ?? diaryRepository
        isOwnProfile = username == nil
        self.diaryRepository = scopedDiaryRepository
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: ProfileTagsViewModel(diaryRepository: scopedDiaryRepository, onUnauthorized: onUnauthorized))
    }

    var body: some View {
        ZStack {
            HomeDesign.Palette.pageBackground
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Group {
                        if viewModel.isLoading, viewModel.tags.isEmpty {
                            ProgressView()
                                .tint(.white)
                                .frame(maxWidth: .infinity, minHeight: 320)
                        } else if let error = viewModel.errorMessage, viewModel.tags.isEmpty {
                            DiaryStateCard(title: "Could not load tags", systemImage: "exclamationmark.triangle", message: error)
                                .padding(.horizontal, 16)
                        } else if viewModel.tags.isEmpty {
                            DiaryStateCard(
                                title: "No tags yet",
                                systemImage: "tag",
                                message: isOwnProfile ? "Tags you add while logging will appear here." : "Tags on their logs will appear here."
                            )
                            .padding(.horizontal, 16)
                        } else {
                            tagsContent
                        }
                    }
                    .spineContentTransition(value: contentPhase)
                }
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.immediately)
            .refreshable {
                await viewModel.load()
            }
        }
        .navigationTitle("Tags")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The page's own big title stands in for the bar's.
            ToolbarItem(placement: .principal) {
                Color.clear.frame(width: 1, height: 1)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    toggleSearch()
                } label: {
                    Image(systemName: isSearching ? "xmark" : "magnifyingglass")
                }
                .accessibilityLabel(isSearching ? "Close search" : "Search tags")
            }
        }
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task {
            if viewModel.tags.isEmpty {
                await viewModel.load()
            }
        }
        .navigationPage(.page)
    }

    private func toggleSearch() {
        withAnimation(.smooth(duration: 0.35)) {
            isSearching.toggle()
        }
        if isSearching {
            isSearchFocused = true
        } else {
            searchText = ""
            isSearchFocused = false
        }
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoading,
            hasContent: !viewModel.tags.isEmpty,
            hasError: viewModel.errorMessage != nil
        )
    }

    @ViewBuilder
    private var tagsContent: some View {
        let filteredTags = viewModel.filteredTags(matching: searchText)

        VStack(alignment: .leading, spacing: 4) {
            Text("Tags")
                .font(HomePlastinate.Display.font(size: 32))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)

            Text(ProfileTagsSummary.line(for: searchText.isEmpty ? viewModel.tags : filteredTags))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.58))
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 16)

        if isSearching {
            ProfileTagSearchField(text: $searchText, isGlass: true)
                .focused($isSearchFocused)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .transition(.move(edge: .top).combined(with: .opacity))
        }

        if filteredTags.isEmpty {
            DiaryStateCard(
                title: "No matching tags",
                systemImage: "magnifyingglass",
                message: "Try another tag name."
            )
            .padding(.horizontal, 16)
            .padding(.top, 16)
        } else {
            LazyVStack(spacing: 0) {
                ForEach(filteredTags, id: \.name) { tag in
                    NavigationLink {
                        TaggedDiaryView(
                            tag: tag.name,
                            diaryRepository: diaryRepository,
                            mediaRepository: mediaRepository,
                            trackingRepository: trackingRepository,
                            currentUserId: currentUserId,
                            selectedTab: selectedTab,
                            onSelectTab: onSelectTab,
                            onUnauthorized: onUnauthorized
                        )
                    } label: {
                        ProfileTagRow(tag: tag)
                    }
                    .buttonStyle(DiaryRowButtonStyle())
                }
            }
            .padding(.top, 12)
        }
    }
}

/// "11 tags · 54 logs": how many tags the page shows and how many logs they're on.
enum ProfileTagsSummary {
    static func line(for tags: [DiaryTagSuggestion]) -> String {
        let logs = tags.reduce(0) { $0 + $1.usageCount }
        return "\(tags.count) \(tags.count == 1 ? "tag" : "tags") · \(logs) \(logs == 1 ? "log" : "logs")"
    }
}

private struct ProfileTagSearchField: View {
    @Binding var text: String
    var placeholder = "Search tags"
    /// The Lists page's slimmer glass capsule, 36 pt tall.
    var isGlass = false

    var body: some View {
        if isGlass {
            field
                .font(.system(size: 15, weight: .medium))
                .padding(.horizontal, 12)
                .frame(height: 36)
                .glassEffect(.regular, in: .capsule)
                .environment(\.colorScheme, .dark)
        } else {
            field
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 13)
                .frame(height: 44)
                .background(.white.opacity(0.08), in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(.white.opacity(0.08))
                }
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.white.opacity(0.54))

            TextField(placeholder, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(.white)
                .submitLabel(.search)

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.48))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear tag search")
            }
        }
    }
}

/// One tag: its newest logs' posters in a small stack, its name in the log page's tag chip, how many logs carry it.
private struct ProfileTagRow: View {
    let tag: DiaryTagSuggestion

    var body: some View {
        HStack(spacing: 14) {
            ProfileTagPosterStack(media: Array((tag.media ?? []).prefix(3)))

            PostTagChip(text: tag.name)

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                ListMediaTypeIcons(mediaTypes: tag.mediaTypes ?? [], size: 13)
                    .opacity(0.58)

                Text("\(tag.usageCount)")
                    .font(.system(size: 15, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.58))
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 76)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        let logs = "\(tag.name), \(tag.usageCount) \(tag.usageCount == 1 ? "log" : "logs")"
        guard let mediaTypes = tag.mediaTypes, !mediaTypes.isEmpty else { return logs }
        return "\(logs), \(ListMediaTypeIcons.names(mediaTypes))"
    }
}

/// Up to three posters overlapping left to right, the newest in front.
private struct ProfileTagPosterStack: View {
    let media: [MediaSummary]

    static let posterSize = CGSize(width: 36, height: 54)
    static let step: CGFloat = 20

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(Array(media.enumerated().reversed()), id: \.offset) { index, item in
                MediaArtwork(
                    url: item.displayPosterURL,
                    title: item.title,
                    slot: .diaryEntry,
                    mediaType: item.ref.mediaType,
                    orientation: item.posterOrientation
                )
                .frame(width: Self.posterSize.width, height: Self.posterSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.6), radius: 4, x: 3)
                .offset(x: CGFloat(index) * Self.step)
            }
        }
        // The same width for every row, however many posters it has, so the chips line up.
        .frame(width: Self.posterSize.width + Self.step * 2, height: Self.posterSize.height, alignment: .leading)
        .accessibilityHidden(true)
    }
}

@MainActor
@Observable
private final class ProfileListsViewModel {
    var lists: [CustomListSummary] = []
    /// The sort and filters, shared with every page of lists.
    var browse = ListBrowseStore.load()
    /// The media bar's types: those the signed-in user has on, as in the filter sheet.
    let mediaTypes = APIConstants.pickerMediaTypes(enabled: SignedInUserCache().load()?.enabledMediaTypes ?? [])
    var isLoading = true
    var isSaving = false
    var errorMessage: String?

    private let listRepository: ListRepository
    private let username: String?
    private let onUnauthorized: () -> Void
    private var hasLoaded = false
    private var requestGeneration = 0

    init(listRepository: ListRepository, username: String?, onUnauthorized: @escaping () -> Void) {
        self.listRepository = listRepository
        self.username = username
        self.onUnauthorized = onUnauthorized
    }

    func load() async {
        requestGeneration += 1
        let generation = requestGeneration
        isLoading = !hasLoaded
        errorMessage = nil
        defer {
            if generation == requestGeneration {
                isLoading = false
            }
        }

        do {
            let loadedLists = try await listRepository.lists(ownedBy: username, browse: browse)
            guard generation == requestGeneration else { return }
            lists = loadedLists
            hasLoaded = true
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

    /// Remembers the new sort and filters and loads the lists they pick.
    func browseChanged() {
        ListBrowseStore.save(browse)
        Task { await load() }
    }

    /// Picks up a choice made on another page of lists while this one was covered.
    func syncBrowse() {
        let saved = ListBrowseStore.load()
        guard saved != browse else { return }
        browse = saved
        Task { await load() }
    }

    /// Whether a filter, not just the sort, narrows the lists.
    var isFiltered: Bool {
        browse.listType != nil || browse.effectiveMediaType != nil || (username == nil && browse.visibility != nil)
    }

    func create(_ request: CustomListWriteRequest) async -> Bool {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        do {
            _ = try await listRepository.create(request)
            await load()
            return true
        } catch {
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
            return false
        }
    }
}

struct ProfileListsView: View {
    @State private var viewModel: ProfileListsViewModel
    @State private var searchText = ""
    @State private var presentedForm: ListComposerMode?
    @State private var pendingCreatedListID: Int?
    @State private var createdListDestination: ProfileCreatedListDestination?

    private let listRepository: ListRepository
    private let peopleRepository: PeopleRepository
    private let profileRepository: ProfileRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let diaryRepository: DiaryRepository
    private let activityRepository: ActivityRepository
    private let importCoordinator: LetterboxdImportCoordinator?
    private let storygraphImportCoordinator: StoryGraphImportCoordinator?
    private let goodreadsImportCoordinator: GoodreadsImportCoordinator?
    private let marginsImportCoordinator: MarginsImportCoordinator?
    private let myAnimeListImportCoordinator: MyAnimeListImportCoordinator?
    private let currentUserId: Int?
    private let onLogout: () -> Void
    private let onOpenDiary: () -> Void
    private let onOpenLibrary: (LibraryShelf) -> Void
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void
    private let username: String?
    private let avatarUrl: String?

    private var isOwnProfile: Bool { username == nil }

    /// Your lists, or with a username someone else's, read-only. `avatarUrl` is their picture.
    init(
        profileRepository: ProfileRepository,
        listRepository: ListRepository,
        peopleRepository: PeopleRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        diaryRepository: DiaryRepository,
        activityRepository: ActivityRepository,
        importCoordinator: LetterboxdImportCoordinator? = nil,
        storygraphImportCoordinator: StoryGraphImportCoordinator? = nil,
        goodreadsImportCoordinator: GoodreadsImportCoordinator? = nil,
        marginsImportCoordinator: MarginsImportCoordinator? = nil,
        myAnimeListImportCoordinator: MyAnimeListImportCoordinator? = nil,
        currentUserId: Int? = nil,
        onLogout: @escaping () -> Void = {},
        onOpenDiary: @escaping () -> Void = {},
        onOpenLibrary: @escaping (LibraryShelf) -> Void = { _ in },
        selectedTab: AppTab,
        onSelectTab: @escaping (AppTab) -> Void,
        username: String? = nil,
        avatarUrl: String? = nil,
        onUnauthorized: @escaping () -> Void
    ) {
        self.username = username
        self.avatarUrl = avatarUrl
        self.profileRepository = profileRepository
        self.listRepository = listRepository
        self.peopleRepository = peopleRepository
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.diaryRepository = diaryRepository
        self.activityRepository = activityRepository
        self.importCoordinator = importCoordinator
        self.storygraphImportCoordinator = storygraphImportCoordinator
        self.goodreadsImportCoordinator = goodreadsImportCoordinator
        self.marginsImportCoordinator = marginsImportCoordinator
        self.myAnimeListImportCoordinator = myAnimeListImportCoordinator
        self.currentUserId = currentUserId
        self.onLogout = onLogout
        self.onOpenDiary = onOpenDiary
        self.onOpenLibrary = onOpenLibrary
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: ProfileListsViewModel(
            listRepository: listRepository,
            username: username,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        ZStack {
            // Black like Home: the lists' own art brings the color.
            HomeDesign.Palette.pageBackground
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 12) {
                    // People lists hold no media, so there's no type to pick among them.
                    if viewModel.browse.listType != .people {
                        MediaTypeBar(
                            selectedType: Binding(
                                get: { viewModel.browse.mediaType ?? "" },
                                set: { viewModel.browse.mediaType = $0.isEmpty ? nil : $0 }
                            ),
                            availableTypes: viewModel.mediaTypes,
                            allowsEmptySelection: true
                        ) { _ in
                            viewModel.browseChanged()
                        }
                        .padding(.horizontal, 2)
                        .padding(.bottom, 2)
                    }

                    Group {
                        if viewModel.isLoading, viewModel.lists.isEmpty {
                            ProgressView()
                                .tint(.white)
                                .frame(maxWidth: .infinity, minHeight: 320)
                        } else if let error = viewModel.errorMessage, viewModel.lists.isEmpty {
                            DiaryStateCard(title: "Could not load lists", systemImage: "exclamationmark.triangle", message: error)
                        } else if viewModel.lists.isEmpty, viewModel.isFiltered {
                            DiaryStateCard(
                                title: "No matching lists",
                                systemImage: "line.3.horizontal.decrease.circle",
                                message: "No lists match these filters."
                            )
                        } else if viewModel.lists.isEmpty {
                            DiaryStateCard(
                                title: "No lists yet",
                                systemImage: "list.bullet.rectangle",
                                message: isOwnProfile ? "Custom lists you create will appear here." : "Their lists will appear here."
                            )
                        } else {
                            listsContent
                        }
                    }
                    .spineContentTransition(value: contentPhase)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .refreshable {
                await viewModel.load()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if !isOwnProfile {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 8) {
                        UserAvatar(urlString: avatarUrl, size: 26)
                        Text(title)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                ListFilterButton(
                    state: $viewModel.browse,
                    showsVisibility: isOwnProfile,
                    profileRepository: profileRepository
                ) {
                    viewModel.browseChanged()
                }
            }
            if isOwnProfile {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Media List", systemImage: "rectangle.stack") {
                            presentedForm = .create(.media)
                        }
                        Button("People List", systemImage: "person.2") {
                            presentedForm = .create(.people)
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Create list")
                    .disabled(viewModel.isLoading)
                }
            }
        }
        .onAppear {
            viewModel.syncBrowse()
        }
        .fullScreenCover(item: $presentedForm, onDismiss: openCreatedListIfNeeded) { mode in
            ListComposerView(
                mode: mode,
                listRepository: listRepository,
                mediaRepository: mediaRepository,
                peopleRepository: peopleRepository,
                currentUserId: currentUserId,
                onUnauthorized: onUnauthorized
            ) { listID, _ in
                pendingCreatedListID = listID
                Task { await viewModel.load() }
            }
        }
        .navigationDestination(item: $createdListDestination) { destination in
            listDetailDestination(listID: destination.id)
        }
        .task {
            if viewModel.lists.isEmpty {
                await viewModel.load()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .customListsDidChange)) { _ in
            Task { await viewModel.load() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaStateDidChange)) { _ in
            Task { await viewModel.load() }
        }
        .navigationPage(.page)
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoading,
            hasContent: !viewModel.lists.isEmpty,
            hasError: viewModel.errorMessage != nil
        )
    }

    @ViewBuilder
    private var listsContent: some View {
        ProfileTagSearchField(text: $searchText, placeholder: "Search lists", isGlass: true)
            .padding(.horizontal, 2)

        if filteredLists.isEmpty {
            DiaryStateCard(
                title: "No matching lists",
                systemImage: "magnifyingglass",
                message: "Try another list name."
            )
        } else {
            ForEach(filteredLists) { list in
                NavigationLink {
                    ProfileListDetailView(
                        listId: list.id,
                        profileRepository: profileRepository,
                        listRepository: listRepository,
                        peopleRepository: peopleRepository,
                        mediaRepository: mediaRepository,
                        trackingRepository: trackingRepository,
                        diaryRepository: diaryRepository,
                        activityRepository: activityRepository,
                        importCoordinator: importCoordinator,
                        storygraphImportCoordinator: storygraphImportCoordinator,
                        goodreadsImportCoordinator: goodreadsImportCoordinator,
                        marginsImportCoordinator: marginsImportCoordinator,
                        myAnimeListImportCoordinator: myAnimeListImportCoordinator,
                        currentUserId: currentUserId,
                        onLogout: onLogout,
                        onOpenDiary: onOpenDiary,
                        onOpenLibrary: onOpenLibrary,
                        selectedTab: selectedTab,
                        onSelectTab: onSelectTab,
                        onUnauthorized: onUnauthorized
                    )
                } label: {
                    CustomListRail(list: list, maker: isSomeoneElses(list) ? .person(list.owner) : nil)
                }
                .buttonStyle(CustomListRailButtonStyle())
                .accessibilityLabel(list.railAccessibilityLabel + (isSomeoneElses(list) ? ", by \(list.owner.username)" : ""))
                .accessibilityHint("Opens list")
            }
        }
    }

    /// "Lists", or "maya’s lists" on someone else's page, which says it once so no list there has to.
    private var title: String {
        username.map { "\($0)’s lists" } ?? "Lists"
    }

    /// On your own page, a list you collaborate on.
    private func isSomeoneElses(_ list: CustomListSummary) -> Bool {
        guard isOwnProfile, let currentUserId else { return false }
        return list.owner.id != currentUserId
    }

    private var filteredLists: [CustomListSummary] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return viewModel.lists }
        return viewModel.lists.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private func openCreatedListIfNeeded() {
        guard let listID = pendingCreatedListID else { return }
        pendingCreatedListID = nil
        createdListDestination = ProfileCreatedListDestination(id: listID)
    }

    private func listDetailDestination(listID: Int) -> some View {
        ProfileListDetailView(
            listId: listID,
            profileRepository: profileRepository,
            listRepository: listRepository,
            peopleRepository: peopleRepository,
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            diaryRepository: diaryRepository,
            activityRepository: activityRepository,
            importCoordinator: importCoordinator,
            storygraphImportCoordinator: storygraphImportCoordinator,
            goodreadsImportCoordinator: goodreadsImportCoordinator,
            marginsImportCoordinator: marginsImportCoordinator,
            myAnimeListImportCoordinator: myAnimeListImportCoordinator,
            currentUserId: currentUserId,
            onLogout: onLogout,
            onOpenDiary: onOpenDiary,
            onOpenLibrary: onOpenLibrary,
            selectedTab: selectedTab,
            onSelectTab: onSelectTab,
            onUnauthorized: onUnauthorized
        )
    }
}

private struct ProfileCreatedListDestination: Identifiable, Hashable {
    let id: Int
}

struct ProfileListRow: View {
    let list: CustomListSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Text(list.name)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(2)

                Spacer(minLength: 0)

                ListMediaTypeIcons(mediaTypes: list.mediaTypes, isPeople: list.listType == .people)
                    .opacity(0.52)
                    .padding(.top, 3)

                Text(countLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.52))
                    .lineLimit(1)
                    .padding(.top, 3)

                if list.isRanked {
                    Text("Ranked")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(.white.opacity(0.68))
                        .padding(.horizontal, 7)
                        .frame(height: 21)
                        .background(.white.opacity(0.1), in: Capsule())
                        .padding(.top, 1)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.24))
                    .padding(.top, 4)
            }

            CustomListPreviewStrip(list: list)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var countLabel: String {
        list.countLabel
    }
}

struct ProfileListRowContainer<PrimaryControl: View>: View {
    private let primaryControl: PrimaryControl

    init(@ViewBuilder primaryControl: () -> PrimaryControl) {
        self.primaryControl = primaryControl()
    }

    var body: some View {
        primaryControl
            .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(.white.opacity(0.045), lineWidth: 1)
        }
    }
}

extension CustomListSummary {
    var countLabel: String {
        let count = listType == .people ? entriesCount : itemsCount
        let noun = listType == .people
            ? (count == 1 ? "person" : "people")
            : (count == 1 ? "item" : "items")
        return "\(count.formatted()) \(noun)"
    }
}

@MainActor
@Observable
final class ProfileListDetailViewModel {
    var list: CustomListDetail?
    var filter = MediaFilterState()
    var filterOptions: MediaFilterOptionsResponse = .empty
    var filteredItems: [MediaSummary] = []
    var people: [PersonListEntry] = []
    var isLoading = true
    var isLoadingFilteredItems = false
    var isSaving = false
    var errorMessage: String?
    var nextPageErrorMessage: String?
    var streamingPendingCount = 0

    var streamingPendingNote: String? {
        StreamingFilterCopy.pendingNote(pendingCount: streamingPendingCount, service: filter.service)
    }

    private let listId: Int
    private let listRepository: ListRepository
    private let filterOptionsRepository: FilterOptionsRepository
    /// The list's likes and comments, set again by every load.
    private let engagement: PostEngagementModel?
    private let onUnauthorized: () -> Void
    private var nextPage: String?
    private var requestGeneration = 0

    init(
        listId: Int,
        listRepository: ListRepository,
        filterOptionsRepository: FilterOptionsRepository? = nil,
        engagement: PostEngagementModel? = nil,
        onUnauthorized: @escaping () -> Void
    ) {
        self.listId = listId
        self.listRepository = listRepository
        self.filterOptionsRepository = filterOptionsRepository ?? APIFilterOptionsRepository(client: AppEnvironment.apiClient)
        self.engagement = engagement
        self.onUnauthorized = onUnauthorized
    }

    var displayedItems: [MediaSummary] {
        filteredItems
    }

    var displayedPeople: [PersonListEntry] {
        people
    }

    func load() async {
        requestGeneration += 1
        let generation = requestGeneration
        isLoading = list == nil
        isLoadingFilteredItems = false
        errorMessage = nil
        nextPageErrorMessage = nil
        let requestFilter = filter
        defer {
            if generation == requestGeneration {
                isLoading = false
            }
        }

        do {
            let detail = try await listRepository.detail(id: listId)
            switch detail.listType {
            case .media:
                let response = try await listRepository.items(listId: listId, page: nil, filter: requestFilter)
                guard generation == requestGeneration, requestFilter == filter else { return }
                filteredItems = response.results
                people = []
                nextPage = APIPageCursor.nextPage(from: response.next)
                streamingPendingCount = response.streaming?.pendingCount ?? 0
                engagement?.seed(detail.engagement)
                list = detail.withItems(response.results)
                Task {
                    if await loadFilterOptions() {
                        await loadFilteredItems(reset: true)
                    }
                }
            case .people:
                let response = try await listRepository.people(listId: listId, page: nil)
                guard generation == requestGeneration else { return }
                filteredItems = []
                filter = MediaFilterState()
                filterOptions = .empty
                people = Self.deduplicatedPeople(response.results)
                nextPage = APIPageCursor.nextPage(from: response.next)
                engagement?.seed(detail.engagement)
                list = detail.withPeople(people)
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration, requestFilter == filter else { return }
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// After a write elsewhere (a title on the list marked watched, a person's page closed), reloads every row
    /// already shown and swaps them in at once. `load()` keeps only the first page, so a list scrolled past it
    /// would shrink under the user and go blank.
    func refreshLoadedItems() async {
        guard let current = list, errorMessage == nil else {
            await load()
            return
        }
        requestGeneration += 1
        let generation = requestGeneration
        let requestFilter = filter
        // A next-page request this one supersedes can't clear its own flag.
        isLoadingFilteredItems = false
        nextPageErrorMessage = nil
        let isCurrent = { [weak self] in
            generation == self?.requestGeneration && requestFilter == self?.filter
        }

        do {
            let detail = try await listRepository.detail(id: listId)
            guard isCurrent() else { return }
            switch current.listType {
            case .media:
                let pages = try await PagedReload.pages(covering: filteredItems.count) { page in
                    guard isCurrent() else { throw CancellationError() }
                    return try await listRepository.items(listId: listId, page: page, filter: requestFilter)
                }
                guard isCurrent(), let last = pages.last else { return }
                filteredItems = pages.reduce([]) { MediaSummary.appendingNewEntries($1.results, to: $0) }
                nextPage = APIPageCursor.nextPage(from: last.next)
                streamingPendingCount = pages.first?.streaming?.pendingCount ?? 0
                engagement?.seed(detail.engagement)
                list = detail.withItems(requestFilter.isActive ? current.items : filteredItems)
            case .people:
                let pages = try await PagedReload.pages(covering: people.count) { page in
                    guard isCurrent() else { throw CancellationError() }
                    return try await listRepository.people(listId: listId, page: page)
                }
                guard isCurrent(), let last = pages.last else { return }
                people = Self.deduplicatedPeople(pages.flatMap(\.results))
                nextPage = APIPageCursor.nextPage(from: last.next)
                engagement?.seed(detail.engagement)
                list = detail.withPeople(people)
            }
        } catch is CancellationError {
            return
        } catch {
            // The rows already shown stay; the next refresh or pull to refresh tries again.
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// Returns true when it dropped services the user no longer has from the filter, so the items need reloading.
    @discardableResult
    func loadFilterOptions() async -> Bool {
        guard list?.listType != .people else { return false }
        do {
            let options = try await filterOptionsRepository.options(scope: .list(id: listId), filter: filter)
            filterOptions = options
            let service = filter.service.pruned(toAvailable: options.streaming?.services ?? [])
            guard service != filter.service else { return false }
            filter.service = service
            return true
        } catch {
            filterOptions = .empty
            return false
        }
    }

    func loadFilteredItems(reset: Bool) async {
        guard list?.listType != .people else { return }
        if reset {
            requestGeneration += 1
            filteredItems = []
            nextPage = nil
            streamingPendingCount = 0
        }
        let generation = requestGeneration
        let requestFilter = filter
        isLoadingFilteredItems = true
        nextPageErrorMessage = nil
        defer {
            if generation == requestGeneration {
                isLoadingFilteredItems = false
            }
        }

        do {
            let response = try await listRepository.items(listId: listId, page: reset ? nil : nextPage, filter: requestFilter)
            guard generation == requestGeneration, requestFilter == filter else { return }
            if reset {
                filteredItems = response.results
                streamingPendingCount = response.streaming?.pendingCount ?? 0
            } else {
                filteredItems = MediaSummary.appendingNewEntries(response.results, to: filteredItems)
            }
            nextPage = APIPageCursor.nextPage(from: response.next)
            if !requestFilter.isActive || list?.items.isEmpty == true {
                list = list?.withItems(filteredItems)
            }
        } catch {
            guard generation == requestGeneration, requestFilter == filter else { return }
            nextPageErrorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// Takes the cell's index, not its item: a featured list can hold the same title more than once.
    func loadNextFilteredPageIfNeeded(currentIndex: Int) async {
        guard nextPage != nil, !isLoadingFilteredItems,
              // As far ahead as the artwork prefetch, so the next page's posters can be prefetched before they're reached.
              let thresholdIndex = filteredItems.index(filteredItems.endIndex, offsetBy: -ArtworkPrefetch.lookahead, limitedBy: filteredItems.startIndex) ?? filteredItems.indices.first,
              filteredItems.indices.contains(currentIndex),
              currentIndex >= thresholdIndex else {
            return
        }
        await loadFilteredItems(reset: false)
    }

    func loadNextPeoplePageIfNeeded(currentPerson: PersonListEntry) async {
        guard list?.listType == .people,
              nextPage != nil,
              !isLoadingFilteredItems,
              let thresholdIndex = people.index(people.endIndex, offsetBy: -8, limitedBy: people.startIndex) ?? people.indices.first,
              let currentIndex = people.firstIndex(where: { $0.entryId == currentPerson.entryId }),
              currentIndex >= thresholdIndex else {
            return
        }
        await loadNextPeoplePage()
    }

    func retryNextPage() async {
        if list?.listType == .people {
            await loadNextPeoplePage()
        } else {
            await loadFilteredItems(reset: false)
        }
    }

    private func loadNextPeoplePage() async {
        guard let page = nextPage, !isLoadingFilteredItems else { return }
        let generation = requestGeneration
        isLoadingFilteredItems = true
        nextPageErrorMessage = nil
        defer {
            if generation == requestGeneration {
                isLoadingFilteredItems = false
            }
        }

        do {
            let response = try await listRepository.people(listId: listId, page: page)
            guard generation == requestGeneration else { return }
            let existingIDs = Set(people.map(\.entryId))
            people += response.results.filter { !existingIDs.contains($0.entryId) }
            nextPage = APIPageCursor.nextPage(from: response.next)
            list = list?.withPeople(people)
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration else { return }
            nextPageErrorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    func loadAllItemsForEditing() async -> Bool {
        guard let currentList = list else { return false }
        if currentList.listType == .people {
            guard currentList.people.count < currentList.entriesCount else { return true }
        } else {
            guard currentList.items.count < currentList.itemsCount else { return true }
        }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        do {
            switch currentList.listType {
            case .media:
                var items: [MediaSummary] = []
                var page: String?
                repeat {
                    let response = try await listRepository.items(listId: listId, page: page, filter: MediaFilterState())
                    let existingIDs = Set(items.map(\.id))
                    items += response.results.filter { !existingIDs.contains($0.id) }
                    page = APIPageCursor.nextPage(from: response.next)
                } while page != nil
                list = currentList.withItems(items)
                if !filter.isActive {
                    filteredItems = items
                    nextPage = nil
                }
            case .people:
                var loadedPeople: [PersonListEntry] = []
                var page: String?
                repeat {
                    let response = try await listRepository.people(listId: listId, page: page)
                    let existingIDs = Set(loadedPeople.map(\.entryId))
                    loadedPeople += response.results.filter { !existingIDs.contains($0.entryId) }
                    page = APIPageCursor.nextPage(from: response.next)
                } while page != nil
                people = loadedPeople
                list = currentList.withPeople(loadedPeople)
                nextPage = nil
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
            return false
        }
    }

    func update(_ request: CustomListWriteRequest) async -> Bool {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        do {
            let previousList = list
            let updatedList = try await listRepository.update(id: listId, request)
            list = updatedList
            if updatedList.listType == .people {
                people = updatedList.people
                filteredItems = []
                nextPage = nil
            } else if !filter.isActive {
                filteredItems = updatedList.items
                nextPage = nil
            }
            CustomListChange.post(listId: listId, listType: updatedList.listType)
            // The PATCH response has no `featured` block and no entry notes, so a featured list reloads them.
            if previousList?.hasFeaturedDetails == true {
                await load()
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
            return false
        }
    }

    func deleteList() async -> Bool {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        do {
            try await listRepository.delete(id: listId)
            CustomListChange.post(listId: listId, listType: list?.listType ?? .media)
            return true
        } catch {
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
            return false
        }
    }

    func remove(_ item: MediaSummary) async {
        guard let itemId = item.ref.itemId else { return }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        do {
            try await listRepository.removeItem(listId: listId, itemId: itemId)
            await load()
        } catch {
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    func move(from source: IndexSet, to destination: Int) async {
        guard var items = list?.items else { return }
        items.move(fromOffsets: source, toOffset: destination)
        guard items.allSatisfy({ $0.ref.itemId != nil }) else { return }
        list = list?.withItems(items)
        if !filter.isActive {
            filteredItems = items
            nextPage = nil
        }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }

        do {
            let updatedList = try await listRepository.reorderItems(listId: listId, itemIds: items.compactMap(\.ref.itemId))
            list = updatedList
            if !filter.isActive {
                filteredItems = updatedList.items
            }
        } catch {
            errorMessage = error.localizedDescription
            await load()
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    private static func deduplicatedPeople(_ people: [PersonListEntry]) -> [PersonListEntry] {
        var seen = Set<Int>()
        return people.filter { seen.insert($0.entryId).inserted }
    }
}

extension MediaSummary {
    /// `existing` plus the rows of `page` it doesn't hold yet. A row is its title and its position, so a featured
    /// list's repeated title (an award won in three years is three rows) keeps every row, while a row that a
    /// shifted page sends again is dropped.
    static func appendingNewEntries(_ page: [MediaSummary], to existing: [MediaSummary]) -> [MediaSummary] {
        var seen = Set(existing.map(\.listEntryKey))
        return existing + page.filter { seen.insert($0.listEntryKey).inserted }
    }

    private var listEntryKey: String {
        "\(id)#\(position.map(String.init) ?? "")"
    }
}

private extension CustomListDetail {
    /// A featured block or an entry note, which only the list's own endpoints send.
    var hasFeaturedDetails: Bool {
        featured != nil || items.contains { $0.note != nil } || people.contains { $0.note != nil }
    }

    func withItems(_ items: [MediaSummary]) -> CustomListDetail {
        CustomListDetail(
            id: id,
            name: name,
            slug: slug,
            description: description,
            tags: tags,
            visibility: visibility,
            isRanked: isRanked,
            listType: listType,
            mediaTypes: mediaTypes,
            owner: owner,
            imageUrl: imageUrl,
            itemsCount: itemsCount,
            peopleCount: peopleCount,
            entriesCount: entriesCount,
            updatedAt: updatedAt,
            likeCount: likeCount,
            items: items,
            people: people,
            completion: completion,
            collaborators: collaborators,
            featured: featured,
            canShare: canShare,
            viewerHasLiked: viewerHasLiked,
            commentCount: commentCount
        )
    }

    func withPeople(_ people: [PersonListEntry]) -> CustomListDetail {
        CustomListDetail(
            id: id,
            name: name,
            slug: slug,
            description: description,
            tags: tags,
            visibility: visibility,
            isRanked: isRanked,
            listType: listType,
            mediaTypes: mediaTypes,
            owner: owner,
            imageUrl: imageUrl,
            itemsCount: itemsCount,
            peopleCount: peopleCount,
            entriesCount: entriesCount,
            updatedAt: updatedAt,
            likeCount: likeCount,
            items: items,
            people: people,
            completion: completion,
            collaborators: collaborators,
            featured: featured,
            canShare: canShare,
            viewerHasLiked: viewerHasLiked,
            commentCount: commentCount
        )
    }
}

struct ProfileListDetailView: View {
    @Environment(\.dismiss) private var dismiss
    /// Set while Search is choosing a title: a tap on one picks it.
    @Environment(\.pickSearchTitle) private var pickTitle
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var viewModel: ProfileListDetailViewModel
    @State private var presentedForm: ListComposerMode?
    @State private var selectedMedia: MediaBrowsingSelection?
    @State private var selectedPerson: PersonRef?
    @State private var isDeleteAlertPresented = false
    @State private var isSharing = false
    /// The list's likes and comments.
    @State private var engagement: PostEngagementModel
    @State private var isShowingComments = false
    /// The profile picked in the comments; it opens once they've closed.
    @State private var pickedCommenter: CommenterSelection?
    @State private var openedCommenter: CommenterSelection?
    @State private var actionsPress = ListActionsPress()
    @State private var topSafeAreaInset: CGFloat = 0
    @State private var statusBarHeight: CGFloat = 0
    @State private var listHeaderWidth: CGFloat = 0
    @State private var listHeaderHeight: CGFloat = 0
    /// How far the page has scrolled, so the blurred top of a list without a backdrop scrolls away with it.
    @State private var listScroll = ProfileListScroll()

    private let listRepository: ListRepository
    private let peopleRepository: PeopleRepository
    private let profileRepository: ProfileRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let diaryRepository: DiaryRepository
    private let activityRepository: ActivityRepository
    private let importCoordinator: LetterboxdImportCoordinator?
    private let storygraphImportCoordinator: StoryGraphImportCoordinator?
    private let goodreadsImportCoordinator: GoodreadsImportCoordinator?
    private let marginsImportCoordinator: MarginsImportCoordinator?
    private let myAnimeListImportCoordinator: MyAnimeListImportCoordinator?
    private let currentUserId: Int?
    private let onLogout: () -> Void
    private let onOpenDiary: () -> Void
    private let onOpenLibrary: (LibraryShelf) -> Void
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void
    /// The list opens with its comments over it, as a notification about one of them does.
    private let showsComments: Bool
    /// The featured card the list was opened from, for its metadata, live banner and source link.
    private let featured: FeaturedListCard?

    /// The list's own featured block, which is fresher than the tapped card (a card restored from the cache can
    /// still say live), else the tapped card until the list loads.
    private var featuredCard: FeaturedListCard? {
        viewModel.list?.featured ?? featured
    }

    init(
        listId: Int,
        showsComments: Bool = false,
        featured: FeaturedListCard? = nil,
        profileRepository: ProfileRepository,
        listRepository: ListRepository,
        peopleRepository: PeopleRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        diaryRepository: DiaryRepository,
        activityRepository: ActivityRepository,
        importCoordinator: LetterboxdImportCoordinator? = nil,
        storygraphImportCoordinator: StoryGraphImportCoordinator? = nil,
        goodreadsImportCoordinator: GoodreadsImportCoordinator? = nil,
        marginsImportCoordinator: MarginsImportCoordinator? = nil,
        myAnimeListImportCoordinator: MyAnimeListImportCoordinator? = nil,
        currentUserId: Int? = nil,
        onLogout: @escaping () -> Void = {},
        onOpenDiary: @escaping () -> Void = {},
        onOpenLibrary: @escaping (LibraryShelf) -> Void = { _ in },
        selectedTab: AppTab,
        onSelectTab: @escaping (AppTab) -> Void,
        onUnauthorized: @escaping () -> Void
    ) {
        self.profileRepository = profileRepository
        self.listRepository = listRepository
        self.peopleRepository = peopleRepository
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.diaryRepository = diaryRepository
        self.activityRepository = activityRepository
        self.importCoordinator = importCoordinator
        self.storygraphImportCoordinator = storygraphImportCoordinator
        self.goodreadsImportCoordinator = goodreadsImportCoordinator
        self.marginsImportCoordinator = marginsImportCoordinator
        self.myAnimeListImportCoordinator = myAnimeListImportCoordinator
        self.currentUserId = currentUserId
        self.onLogout = onLogout
        self.onOpenDiary = onOpenDiary
        self.onOpenLibrary = onOpenLibrary
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        self.featured = featured
        let engagement = PostEngagementModel(
            post: .list(listId),
            repository: activityRepository,
            onUnauthorized: onUnauthorized
        )
        _engagement = State(initialValue: engagement)
        self.showsComments = showsComments
        _viewModel = State(initialValue: ProfileListDetailViewModel(
            listId: listId,
            listRepository: listRepository,
            engagement: engagement,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        let headerArtwork = viewModel.list.flatMap { list in
            list.listType == .media
                ? CustomListBackdropSelection.artwork(from: list.items)
                : nil
        }
        // A real backdrop is the header's own strip. Without one, the first item, blurred, is the backdrop.
        let hasBackdrop = headerArtwork?.backdropURL != nil
        let blurredTopURL = hasBackdrop ? nil : viewModel.list.flatMap { firstArtURL($0, artwork: headerArtwork) }
        // Down to just past the plate, measured from the top of the safe area; it also reaches up under the status bar.
        let blurredTopHeight = CustomListHeaderLayout.topPadding(hasBackdrop: false, topSafeAreaInset: topSafeAreaInset)
            + listHeaderHeight + CustomListHeaderLayout.blurredTopBleed

        ZStack(alignment: .top) {
            // Black like Home and the post pages: the list's own art brings the color.
            HomeDesign.Palette.pageBackground
                .ignoresSafeArea()

            // Without a backdrop: the first item, blurred, fills the top of the page and bleeds off its top edge under
            // the status bar and the buttons. The glass plate sits on it, and it scrolls away with the plate.
            if let blurredTopURL {
                ProfileListBlurredTop(url: blurredTopURL, height: blurredTopHeight, scroll: listScroll)
            }

            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 14) {
                    Group {
                        if viewModel.isLoading, viewModel.list == nil {
                            ProgressView()
                                .tint(.white)
                                .frame(maxWidth: .infinity, minHeight: 320)
                                .padding(.horizontal, 14)
                                .padding(
                                    .top,
                                    CustomListHeaderLayout.topPadding(
                                        hasBackdrop: false,
                                        topSafeAreaInset: topSafeAreaInset
                                    ) + 12
                                )
                        } else if let error = viewModel.errorMessage, viewModel.list == nil {
                            DiaryStateCard(title: "Could not load list", systemImage: "exclamationmark.triangle", message: error)
                                .padding(.horizontal, 14)
                                .padding(
                                    .top,
                                    CustomListHeaderLayout.topPadding(
                                        hasBackdrop: false,
                                        topSafeAreaInset: topSafeAreaInset
                                    ) + 12
                                )
                        } else if let list = viewModel.list {
                            listHeader(list, artwork: headerArtwork)
                                .padding(
                                    .top,
                                    CustomListHeaderLayout.topPadding(
                                        hasBackdrop: hasBackdrop,
                                        topSafeAreaInset: topSafeAreaInset
                                    )
                                )
                            if list.listType == .people, viewModel.displayedPeople.isEmpty {
                                DiaryStateCard(
                                    title: "No people yet",
                                    systemImage: "person.2",
                                    message: "Add people from any person page."
                                )
                                .padding(.horizontal, 14)
                            } else if list.listType == .people {
                                peopleGrid(viewModel.displayedPeople)
                                    .padding(.horizontal, 14)
                                filteredPaginationFooter
                                    .padding(.horizontal, 14)
                            } else if viewModel.displayedItems.isEmpty {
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
                                    .padding(.horizontal, 14)
                                } else {
                                    DiaryStateCard(
                                        title: viewModel.filter.isActive ? "No matching items" : "No items yet",
                                        systemImage: "square.grid.2x2",
                                        message: viewModel.filter.isActive ? "Try changing or resetting the filters." : "Add items from any media detail page."
                                    )
                                    .padding(.horizontal, 14)
                                }
                            } else {
                                streamingPendingNote
                                mediaGrid(viewModel.displayedItems)
                                    .padding(.horizontal, 14)
                                filteredPaginationFooter
                                    .padding(.horizontal, 14)
                            }
                        }
                    }
                    .spineContentTransition(value: contentPhase)
                }
                .padding(.bottom, 28)
            }
            .refreshable {
                await viewModel.load()
            }
            .scrollContentBackground(.hidden)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                // Only the blurred top reads it. Once the top (and the status bar it reaches under, never 100 pt) is
                // off the screen the offset stops changing.
                guard blurredTopURL != nil else { return 0 }
                return min(geometry.contentOffset.y + geometry.contentInsets.top, blurredTopHeight + 100)
            } action: { _, offset in
                listScroll.offset = offset
            }
            .ignoresSafeArea(
                edges: CustomListHeaderLayout.ignoredSafeAreaEdges(
                    hasBackdrop: hasBackdrop
                )
            )

            if let list = viewModel.list {
                ProfileListPlateLayer(scroll: listScroll, plate: listPlate(list, scroll: listScroll))
                    .padding(.horizontal, 14)
            }

            topButtons
                .padding(.horizontal, 16)
                .padding(.top, topSafeAreaInset + CustomListHeaderLayout.topControlTopPadding)
                // The plate stops 13 pt under the buttons, where a list without a backdrop starts it.
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                    listScroll.pinLine = $0 + CustomListHeaderLayout.plateGap
                }
        }
        .navigationBarBackButtonHidden()
        .toolbar(.hidden, for: .navigationBar)
        // The status bar's real height, for where the backdrop's picture starts. (`topSafeAreaInset` reads 0 here,
        // since a background sits outside the safe area; the buttons and the header are laid out around that.)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { statusBarHeight = $0 }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: ProfileListTopSafeAreaInsetKey.self, value: proxy.safeAreaInsets.top)
            }
        }
        .onPreferenceChange(ProfileListTopSafeAreaInsetKey.self) { topSafeAreaInset = $0 }
        .pushDestination(item: $selectedMedia) { selection in
            MediaDetailView(
                ref: selection.ref,
                browsingContext: selection.context,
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
        .pushDestination(item: $selectedPerson, onDismiss: {
            Task { await viewModel.refreshLoadedItems() }
        }) { ref in
            PersonDetailView(
                ref: ref,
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
        .fullScreenCover(item: $presentedForm) { mode in
            ListComposerView(
                mode: mode,
                listRepository: listRepository,
                mediaRepository: mediaRepository,
                peopleRepository: peopleRepository,
                currentUserId: currentUserId,
                onUnauthorized: onUnauthorized
            ) { _, _ in
                Task { await viewModel.load() }
            }
        }
        .sheet(isPresented: $isSharing) {
            shareSheet
        }
        .sheet(isPresented: $isShowingComments, onDismiss: {
            openedCommenter = pickedCommenter
            pickedCommenter = nil
        }) {
            ListCommentsSheet(model: engagement) { username in
                pickedCommenter = CommenterSelection(username: username)
                isShowingComments = false
            }
        }
        // Back from a commenter's profile is back to the comments.
        .pushDestination(item: $openedCommenter, onDismiss: { isShowingComments = true }) { commenter in
            UserProfileDestination(username: commenter.username)
        }
        .alert("Delete List?", isPresented: $isDeleteAlertPresented) {
            Button("Delete", role: .destructive) {
                Task {
                    if await viewModel.deleteList() {
                        dismiss()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteConfirmationMessage)
        }
        .task {
            if viewModel.list == nil {
                await viewModel.load()
            }
            // Ready before the bubble is tapped.
            if engagement.engagement.commentCount > 0 {
                await engagement.loadCommentsIfNeeded()
            }
        }
        // Once the list is there, whichever try loaded it.
        .onChange(of: viewModel.list == nil) {
            isShowingComments = showsComments
        }
        .onReceive(NotificationCenter.default.publisher(for: .customListsDidChange)) { notification in
            guard CustomListChange.listId(from: notification) == viewModel.list?.id,
                  !viewModel.isSaving else { return }
            Task { await viewModel.refreshLoadedItems() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaStateDidChange)) { notification in
            guard let changedRef = notification.userInfo?["ref"] as? MediaRef else { return }
            let containsMedia = viewModel.displayedItems.contains { $0.ref.id == changedRef.id }
            let isViewingPerson = viewModel.list?.listType == .people && selectedPerson != nil
            guard containsMedia || isViewingPerson else { return }
            // In place: a title marked watched from this list mustn't cut it back to its first page.
            Task { await viewModel.refreshLoadedItems() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .streamingPreferencesDidChange)) { _ in
            guard viewModel.list?.listType == .media else { return }
            Task {
                // Read first: loading options can drop a removed service, but the shown results were filtered by it.
                let hadServiceFilter = viewModel.filter.service.isActive
                await viewModel.loadFilterOptions()
                guard !Task.isCancelled, hadServiceFilter else { return }
                await viewModel.loadFilteredItems(reset: true)
            }
        }
        .navigationPage(.page)
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoading,
            hasContent: viewModel.list != nil,
            hasError: viewModel.errorMessage != nil
        )
    }

    @ViewBuilder
    private var streamingPendingNote: some View {
        if let note = viewModel.streamingPendingNote {
            StreamingFilterPendingNote(text: note)
                .padding(.horizontal, 14)
        }
    }

    /// The share sheet over the list's first picture: its Stack link card and Story.
    @ViewBuilder
    private var shareSheet: some View {
        if let list = viewModel.list {
            let content = ListShareContent(list: list, items: list.items, people: list.people)
            ShareSheet(
                subject: "\(content.username)'s list \(content.name)",
                imageTitle: "\(content.name) · \(content.username)’s list",
                backdropURL: content.pictureURLs.first,
                accentHex: list.items.first?.posterAccentColor,
                draw: { await ListSharePicture.pictures(for: content) },
                makeLinkRequest: { card in
                    try await listRepository.share(listId: list.id, card: card)
                }
            )
        }
    }

    private var topButtons: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                ProfileListCircleIconButton(systemName: "chevron.left", label: "Back") {
                    dismiss()
                }

                Spacer()

                if let list = viewModel.list {
                    if list.listType == .media {
                    MediaFilterButton(
                        filter: $viewModel.filter,
                        scope: .list(id: list.id),
                        options: viewModel.filterOptions,
                        surface: .glass,
                        onUnauthorized: onUnauthorized
                    ) {
                        Task {
                            await viewModel.loadFilterOptions()
                            await viewModel.loadFilteredItems(reset: true)
                        }
                    }
                    }

                    if list.canShare {
                        ProfileListCircleIconButton(systemName: "square.and.arrow.up", label: "Share") {
                            isSharing = true
                        }
                    }

                    if list.canEdit(by: currentUserId) || list.canDelete(by: currentUserId) {
                    Menu {
                        if list.canEdit(by: currentUserId) {
                        Button("Edit List", systemImage: "slider.horizontal.3") {
                            Task {
                                if await viewModel.loadAllItemsForEditing(),
                                   let list = viewModel.list {
                                    presentedForm = .edit(list)
                                }
                            }
                        }
                        }
                        if list.canDelete(by: currentUserId) {
                        Button("Delete List", systemImage: "trash", role: .destructive) {
                            isDeleteAlertPresented = true
                        }
                        }
                    } label: {
                        ProfileListCircleIconLabel(systemName: "ellipsis")
                    }
                    .buttonStyle(.plain)
                    .contentShape(.circle)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .disabled(viewModel.isSaving)
                    }
                }
            }
        }
    }

    /// The top of a list: its backdrop across the page when it has one, nothing over it, then a glass plate lit from
    /// behind by the backdrop's blur. Without a backdrop the plate sits just under the top buttons, on the blurred
    /// first item the page draws behind it.
    private func listHeader(_ list: CustomListDetail, artwork: CustomListBackdropSelection.Artwork?) -> some View {
        // The same 3:2 backdrop strip as the media page.
        let stripHeight = BackdropLayout.stripHeight(width: listHeaderWidth, topInset: topSafeAreaInset)
        let backdropURL = artwork?.backdropURL
        let hasBackdrop = backdropURL != nil
        // Never above the header, even before the width (and so the strip's height) is measured.
        let plateTop = max(0, CustomListHeaderLayout.plateTop(hasBackdrop: hasBackdrop, stripHeight: stripHeight))
        // The plate's place in the page; the live plate is drawn over it (`ProfileListPlateLayer`) so it can stop under
        // the top buttons and condense there. This copy is invisible but still takes touches, so a drag that starts on
        // the plate scrolls the page and its owner and tags open as before; VoiceOver reads it in the page's order.
        return listPlate(list, scroll: nil)
            .opacity(0.001)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { listScroll.slotTop = $0 }
            .background {
                // Under a backdrop: its blur behind the glass, as wide as the page, fading in as the backdrop fades out.
                if let backdropURL, let lightURL = URL(string: backdropURL) {
                    ProfileListPlateLight(url: lightURL, rampIn: CustomListHeaderLayout.plateLightRampIn)
                        .padding(.horizontal, -14)
                        .padding(.top, -CustomListHeaderLayout.plateLightLead)
                        .padding(.bottom, -CustomListHeaderLayout.plateLightBleed)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, plateTop)
            // With the stack's 14, the grid starts 24 under the plate.
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .top) {
                if let backdropURL {
                    // The picture starts under the status bar and ends where the strip always has; the strip grown
                    // above it fills the status bar.
                    ProfileListBackdropArtwork(url: backdropURL, pictureTop: statusBarHeight - BackdropLayout.topOffset)
                        .frame(height: stripHeight)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                listHeaderWidth = size.width
                listHeaderHeight = size.height
            }
    }

    /// The list's art for its blurred top: the first cover; a people list's first photo.
    private func firstArtURL(_ list: CustomListDetail, artwork: CustomListBackdropSelection.Artwork?) -> URL? {
        let url = list.listType == .people ? viewModel.displayedPeople.first?.profileUrl : artwork?.urlString
        return url.flatMap(URL.init(string:))
    }

    /// The plate: who made the list, its name, its description and date, its tags, then its count beside the completion
    /// bar. With `scroll` it is the live plate that condenses as the page scrolls.
    private func listPlate(_ list: CustomListDetail, scroll: ProfileListScroll?) -> some View {
        let isOwnerCurrentUser = list.owner.id == currentUserId
        let description = descriptionText(list)

        return ProfileListPlate(
            scroll: scroll,
            name: list.name,
            hasBelow: description != nil || !list.tags.isEmpty
        ) {
            if let featured = featuredCard {
                FeaturedListLiveBanner(card: featured)
            }

            // "Spine & Netflix": a featured list's source sits beside its owner, as a co-author would.
            HStack(spacing: 8) {
                NavigationLink {
                    ProfileView(
                        profileRepository: profileRepository,
                        diaryRepository: diaryRepository,
                        mediaRepository: mediaRepository,
                        trackingRepository: trackingRepository,
                        activityRepository: activityRepository,
                        listRepository: listRepository,
                        peopleRepository: peopleRepository,
                        importCoordinator: importCoordinator,
                        storygraphImportCoordinator: storygraphImportCoordinator,
                        goodreadsImportCoordinator: goodreadsImportCoordinator,
                        marginsImportCoordinator: marginsImportCoordinator,
                        myAnimeListImportCoordinator: myAnimeListImportCoordinator,
                        currentUserId: currentUserId,
                        onLogout: onLogout,
                        onOpenDiary: onOpenDiary,
                        onOpenLibrary: onOpenLibrary,
                        selectedTab: selectedTab,
                        onSelectTab: onSelectTab,
                        username: isOwnerCurrentUser ? nil : list.owner.username,
                        isPushedProfile: true,
                        onUnauthorized: onUnauthorized
                    )
                } label: {
                    HStack(spacing: 9) {
                        SpineAsyncImage(
                            url: URL(string: list.owner.avatarUrl ?? ""),
                            thumbnailSize: CGSize(width: 22, height: 22)
                        ) { phase in
                            if case let .success(image) = phase {
                                image
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                Image(systemName: "person.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.54))
                            }
                        }
                        .frame(width: 22, height: 22)
                        .background(.white.opacity(0.12), in: Circle())
                        .clipShape(Circle())

                        Text(list.owner.username)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                    .frame(minHeight: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let source = featuredCard?.source, source.slug != nil {
                    Text("&")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                        .accessibilityHidden(true)
                    sourceLink(source)
                }
            }
        } below: {
            // The description comes before the tags.
            if let description {
                description
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.84))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !list.tags.isEmpty {
                tagRow(list.tags, owner: list.owner)
            }
        } meta: {
            // "24 films · Ranked", then the completion bar.
            HStack(spacing: 10) {
                Text(plateCountLabel(list))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.62))

                if list.listType == .media,
                   let completion = list.completion,
                   completion.isVisible {
                    CompletionBar(progress: completion)
                        .accessibilityLabel("\(list.name) completion")
                }
            }
        } actions: {
            ListActionsRow(model: engagement, press: actionsPress) {
                engagement.actionErrorMessage = nil
                isShowingComments = true
            }
        }
    }

    /// The description, then when the list is from, dimmer: one more sentence, or on a line of its own when the
    /// description doesn't end as a sentence. Your own lists have no date.
    private func descriptionText(_ list: CustomListDetail) -> Text? {
        let description = list.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let date: String? = if let featuredCard {
            ListDateWords.text(for: featuredCard)
        } else if let currentUserId, list.owner.id != currentUserId {
            ListDateWords.updated(FeaturedDate.parse(list.updatedAt))
        } else {
            nil
        }
        guard let date else { return description.isEmpty ? nil : Text(description) }
        let followsSentence = description.last.map { ".!?…".contains($0) } ?? false
        // The date stays in one piece.
        let dimmed = Text(date.replacingOccurrences(of: " ", with: "\u{A0}") + (followsSentence ? "." : ""))
            .foregroundStyle(.white.opacity(0.55))
        guard !description.isEmpty else { return dimmed }
        return Text("\(Text(description))\(followsSentence ? " " : "\n")\(dimmed)")
    }

    /// A featured list's source, opening its page of every list it made; each of those opens here as this one did.
    private func sourceLink(_ source: FeaturedSource) -> some View {
        NavigationLink {
            FeaturedSourceView(source: source, listRepository: listRepository, onUnauthorized: onUnauthorized) { list in
                ProfileListDetailView(
                    listId: list.id,
                    profileRepository: profileRepository,
                    listRepository: listRepository,
                    peopleRepository: peopleRepository,
                    mediaRepository: mediaRepository,
                    trackingRepository: trackingRepository,
                    diaryRepository: diaryRepository,
                    activityRepository: activityRepository,
                    importCoordinator: importCoordinator,
                    storygraphImportCoordinator: storygraphImportCoordinator,
                    goodreadsImportCoordinator: goodreadsImportCoordinator,
                    marginsImportCoordinator: marginsImportCoordinator,
                    myAnimeListImportCoordinator: myAnimeListImportCoordinator,
                    currentUserId: currentUserId,
                    onLogout: onLogout,
                    onOpenDiary: onOpenDiary,
                    onOpenLibrary: onOpenLibrary,
                    selectedTab: selectedTab,
                    onSelectTab: onSelectTab,
                    onUnauthorized: onUnauthorized
                )
            }
        } label: {
            HStack(spacing: 9) {
                FeaturedSourceIcon(name: source.shownName, iconURL: source.iconURL, side: 22, isRound: true)
                Text(source.shownName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
            }
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("With \(source.shownName)")
        .accessibilityHint("Shows every list from \(source.shownName)")
    }

    /// The list's tags, each opening the owner's lists with that tag, as a log's tags open its tag page. They wrap.
    private func tagRow(_ tags: [String], owner: UserSummary) -> some View {
        FlowLayout(spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                NavigationLink {
                    TaggedListsView(
                        tag: tag,
                        owner: owner,
                        profileRepository: profileRepository,
                        listRepository: listRepository,
                        peopleRepository: peopleRepository,
                        mediaRepository: mediaRepository,
                        trackingRepository: trackingRepository,
                        diaryRepository: diaryRepository,
                        activityRepository: activityRepository,
                        importCoordinator: importCoordinator,
                        storygraphImportCoordinator: storygraphImportCoordinator,
                        goodreadsImportCoordinator: goodreadsImportCoordinator,
                        marginsImportCoordinator: marginsImportCoordinator,
                        myAnimeListImportCoordinator: myAnimeListImportCoordinator,
                        currentUserId: currentUserId,
                        onLogout: onLogout,
                        onOpenDiary: onOpenDiary,
                        onOpenLibrary: onOpenLibrary,
                        selectedTab: selectedTab,
                        onSelectTab: onSelectTab,
                        onUnauthorized: onUnauthorized
                    )
                } label: {
                    PostTagChip(text: tag, isCompact: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tag: \(tag)")
                .accessibilityHint("Shows lists with this tag")
            }
        }
    }

    private func mediaGrid(_ items: [MediaSummary]) -> some View {
        // Top-aligned, so a cell with a note doesn't push its poster below its neighbours'.
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 4), spacing: 10) {
            // By index, not id: a featured list can hold the same title more than once (an award won in three
            // years is three rows).
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                let marks = LibraryPosterMarks.marks(ifLogged: item.userState)
                Button {
                    if let pickTitle {
                        pickTitle(item)
                    } else {
                        selectedMedia = MediaBrowsingSelection(ref: item.ref, within: items.map(\.ref))
                    }
                } label: {
                    VStack(spacing: 5) {
                        MediaArtwork(
                            url: item.displayPosterURL,
                            title: item.title,
                            slot: .tagGrid,
                            mediaType: item.ref.mediaType,
                            orientation: item.posterOrientation
                        )
                        .posterHoldMenu(item, viewer: item.userState) {
                            if viewModel.list?.canEdit(by: currentUserId) == true, item.ref.itemId != nil {
                                Button("Remove from This List", systemImage: "minus.circle", role: .destructive) {
                                    Task { await viewModel.remove(item) }
                                }
                            }
                        }
                        .shadow(color: .black.opacity(0.28), radius: 10, y: 5)
                        .posterMarksPill(marks)
                        // The rank says the list is ranked; quiet, under its poster.
                        PosterLines(
                            number: viewModel.list?.isRanked == true ? item.shownRank ?? item.position : nil,
                            mark: item.posterMark,
                            markPlaces: item.markPlaces,
                            fact: item.fact
                        )
                    }
                }
                .buttonStyle(.plain)
                .accessibilityValue(marks?.spokenText ?? "")
                .prefetchingArtwork(at: index, in: items) { $0.artworkRequest(slot: .tagGrid) }
                // Keyed by the item too, so a cell that a filter change gives another item checks again.
                .task(id: item.id) {
                    await viewModel.loadNextFilteredPageIfNeeded(currentIndex: index)
                }
            }
        }
    }

    private func peopleGrid(_ people: [PersonListEntry]) -> some View {
        let isAccessibilitySize = dynamicTypeSize.isAccessibilitySize
        let columnCount = PeopleListGridLayout.columnCount(isAccessibilitySize: isAccessibilitySize)
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: isAccessibilitySize ? 12 : 8, alignment: .top),
            count: columnCount
        )

        return LazyVGrid(columns: columns, spacing: isAccessibilitySize ? 18 : 14) {
            ForEach(people, id: \.entryId) { person in
                VStack(spacing: 7) {
                    Button {
                        selectedPerson = person.ref
                    } label: {
                        VStack(spacing: 7) {
                            ZStack(alignment: .topLeading) {
                                PersonArtwork(
                                    urlString: person.profileUrl,
                                    name: person.name,
                                    size: PeopleListGridLayout.artworkSize(
                                        isAccessibilitySize: isAccessibilitySize
                                    )
                                )
                                .shadow(color: .black.opacity(0.28), radius: 10, y: 5)

                                if viewModel.list?.isRanked == true, let position = person.position {
                                    Text("#\(position)")
                                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                                        .foregroundStyle(.black)
                                        .padding(.horizontal, 7)
                                        .frame(height: 22)
                                        .background(.white, in: Capsule())
                                }
                            }

                            Text(person.name)
                                .font(.system(size: isAccessibilitySize ? 14 : 12, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white.opacity(0.94))
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity)

                            if let department = person.knownForDepartment {
                                Text(department)
                                    .font(.system(size: isAccessibilitySize ? 11 : 10, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.5))
                                    .lineLimit(1)
                            }

                            if let fact = personFact(person) {
                                Text(fact)
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.5))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(personAccessibilityLabel(person))
                    .accessibilityHint("Opens person details")

                }
                .task {
                    await viewModel.loadNextPeoplePageIfNeeded(currentPerson: person)
                }
            }
        }
    }

    /// A featured person's one fact under their name ("2019"), if any.
    private func personFact(_ person: PersonListEntry) -> String? {
        guard let fact = person.fact?.trimmingCharacters(in: .whitespacesAndNewlines), !fact.isEmpty else { return nil }
        return fact
    }

    /// "24 films · Ranked", "18 books", "8 people".
    private func plateCountLabel(_ list: CustomListDetail) -> String {
        let isPeople = list.listType == .people
        let count = ListCountWords.text(
            count: isPeople ? list.entriesCount : list.itemsCount,
            mediaTypes: list.mediaTypes,
            isPeople: isPeople
        )
        return list.isRanked ? "\(count) · Ranked" : count
    }

    private func personAccessibilityLabel(_ person: PersonListEntry) -> String {
        let rank = viewModel.list?.isRanked == true
            ? person.position.map { "Rank \($0), " } ?? ""
            : ""
        let department = person.knownForDepartment.map { ", \($0)" } ?? ""
        let fact = personFact(person).map { ", \($0)" } ?? ""
        return "\(rank)\(person.name)\(department)\(fact)"
    }

    private var deleteConfirmationMessage: String {
        if viewModel.list?.listType == .people {
            return "This removes the list. The people themselves are unaffected."
        }
        return "This removes the list. Items stay in your library."
    }

    @ViewBuilder
    private var filteredPaginationFooter: some View {
        Group {
            if viewModel.isLoadingFilteredItems {
                ProgressView()
                    .tint(.white)
            } else if let error = viewModel.nextPageErrorMessage {
                VStack(spacing: 10) {
                    DiaryStateCard(title: "Could not load more", systemImage: "exclamationmark.triangle", message: error)
                    Button("Retry") {
                        Task { await viewModel.retryNextPage() }
                    }
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .background(.white, in: Capsule())
                }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .spineContentTransition(value: filteredPaginationPhase)
    }

    private var filteredPaginationPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoadingFilteredItems,
            hasContent: false,
            hasError: viewModel.nextPageErrorMessage != nil
        )
    }
}

/// Someone whose picture was tapped in a list's comments.
private struct CommenterSelection: Identifiable {
    let username: String

    var id: String { username }
}

enum CustomListBackdropSelection {
    /// What the list header shows, in the media page's order: a backdrop, else a blurred cover.
    enum Artwork: Equatable {
        case backdrop(String)
        /// No item has a backdrop (book, music and comic lists), so the first cover is blurred instead.
        case blurredCover(String)

        var urlString: String {
            switch self {
            case let .backdrop(url), let .blurredCover(url): url
            }
        }

        /// A real backdrop, which takes the top of the page; nil for a blurred cover.
        var backdropURL: String? {
            if case let .backdrop(url) = self { url } else { nil }
        }
    }

    /// Every media type whose detail page has a backdrop (the server resolves the same ones).
    static let mediaTypes: Set<String> = ["movie", "tv", "game", "anime", "manga"]

    static func artwork(from items: [MediaSummary]) -> Artwork? {
        if let url = artworkURL(from: items) {
            return .backdrop(url)
        }
        return items.lazy.compactMap { nonBlank($0.displayPosterURL) }.first.map(Artwork.blurredCover)
    }

    static func artworkURL(from items: [MediaSummary]) -> String? {
        items.lazy.compactMap { item -> String? in
            guard mediaTypes.contains(item.ref.mediaType) else { return nil }
            return nonBlank(item.displayBackdropURL)
        }.first
    }

    private static func nonBlank(_ url: String?) -> String? {
        let url = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        return url?.isEmpty == false ? url : nil
    }
}

enum CustomListHeaderLayout {
    static let topControlTopPadding: CGFloat = 6
    static let topControlSize: CGFloat = 38

    static func ignoredSafeAreaEdges(hasBackdrop: Bool) -> Edge.Set {
        hasBackdrop ? .top : []
    }

    static func topPadding(hasBackdrop: Bool, topSafeAreaInset: CGFloat) -> CGFloat {
        hasBackdrop
            ? BackdropLayout.topOffset
            : topSafeAreaInset + topControlTopPadding + topControlSize
    }

    /// How far the glass plate reaches up into the faded foot of a backdrop.
    static let plateOverlap: CGFloat = 32
    /// The air between the top buttons and the plate when there's no backdrop.
    static let plateGap: CGFloat = 13

    /// Where the plate starts in the header: over the last 32 pt of the backdrop, or 13 pt under the buttons.
    static func plateTop(hasBackdrop: Bool, stripHeight: CGFloat) -> CGFloat {
        hasBackdrop ? stripHeight - plateOverlap : plateGap
    }

    /// Under a backdrop, the light behind the plate: it starts 6 pt above the plate, fades in over 63 pt as the
    /// backdrop fades out, and reaches 30 pt below the plate, fading out.
    static let plateLightLead: CGFloat = 6
    static let plateLightRampIn: CGFloat = 63
    static let plateLightBleed: CGFloat = 30

    /// Without a backdrop, how far the blurred first item reaches below the header before it has faded out.
    static let blurredTopBleed: CGFloat = 70
}

enum PeopleListGridLayout {
    static func columnCount(isAccessibilitySize: Bool) -> Int {
        isAccessibilitySize ? 2 : 4
    }

    static func artworkSize(isAccessibilitySize: Bool) -> CGFloat {
        isAccessibilitySize ? 104 : 76
    }
}

private struct ProfileListTopSafeAreaInsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct ProfileListCircleIconButton: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ProfileListCircleIconLabel(systemName: systemName)
        }
        .buttonStyle(.plain)
        .contentShape(.circle)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(label)
    }
}

private struct ProfileListCircleIconLabel: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 17, weight: .bold))
            .frame(
                width: CustomListHeaderLayout.topControlSize,
                height: CustomListHeaderLayout.topControlSize
            )
    }
}

/// The list's backdrop across the top of the page, uncovered: a light shade under the status bar, then the image
/// fading into the black page over its last 40%. With a strip grown from its own top (`TopStripLoader`), the picture
/// starts `pictureTop` down the frame, under the status bar, and still ends at the frame's bottom (cropped wider than
/// 3:2 to fit, so no more of it goes under the plate); a busy top gets no strip, and the picture fills the frame as it
/// always has. The shade stays where it always has.
private struct ProfileListBackdropArtwork: View {
    let url: String
    let pictureTop: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let pictureHeight = max(0, proxy.size.height - pictureTop)
            TopStripLoader(
                request: TopStrip.request(url: URL(string: url), size: CGSize(width: width, height: pictureHeight))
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
                        SpineAsyncImage(url: URL(string: url)) { phase in
                            if case let .success(image) = phase {
                                image
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: width, height: proxy.size.height)
                                    .clipped()
                            } else {
                                Color.clear
                            }
                        }
                        .frame(width: width, height: proxy.size.height)
                    }
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The picture, the light shade over the whole frame, and the picture fading out over its last 40%, the picture
    /// starting `top` down the frame and `pictureHeight` tall.
    private func layers<Picture: View>(
        top: CGFloat,
        pictureHeight: CGFloat,
        @ViewBuilder picture: () -> Picture
    ) -> some View {
        ZStack(alignment: .top) {
            picture()

            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.25), location: 0),
                    .init(color: .black.opacity(0), location: 0.22),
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
                        .init(color: .white, location: 0.6),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: pictureHeight)
            }
        }
    }
}

/// How far a list's page has scrolled. Only the blurred top and the glass plate read it, so scrolling redraws those
/// and not the whole page.
@MainActor
@Observable
private final class ProfileListScroll {
    var offset: CGFloat = 0
    /// On the screen: the top of the plate's place in the page (nil until measured), the line under the top buttons
    /// where the plate stops, and the top of the layer the plate is drawn in.
    var slotTop: CGFloat?
    var pinLine: CGFloat = 0
    var layerTop: CGFloat = 0

    /// How far the page has scrolled the plate's place past the buttons.
    var pastPin: CGFloat {
        slotTop.map { pinLine - $0 } ?? 0
    }
}

/// A list's glass plate, condensing like Library's: once it reaches the top buttons it stays under them and shrinks
/// to a slim bar with only the name and the count row. The owner, description, tags, heart and comments fold away in the
/// first third of the scroll and the name scales down to 0.62. Without `scroll` it is the plate at rest.
private struct ProfileListPlate<Top: View, Below: View, Meta: View, Actions: View>: View {
    let scroll: ProfileListScroll?
    let name: String
    /// The description or tags; without either, nothing sits between the name and the count row.
    let hasBelow: Bool
    private let top: Top
    private let below: Below
    private let meta: Meta
    private let actions: Actions

    /// Each part's own height, which it shrinks from.
    @State private var topHeight: CGFloat?
    @State private var nameHeight: CGFloat?
    @State private var belowHeight: CGFloat?
    @State private var metaHeight: CGFloat?
    @State private var actionsHeight: CGFloat?

    init(
        scroll: ProfileListScroll?,
        name: String,
        hasBelow: Bool,
        @ViewBuilder top: () -> Top,
        @ViewBuilder below: () -> Below,
        @ViewBuilder meta: () -> Meta,
        @ViewBuilder actions: () -> Actions
    ) {
        self.scroll = scroll
        self.name = name
        self.hasBelow = hasBelow
        self.top = top()
        self.below = below()
        self.meta = meta()
        self.actions = actions()
    }

    /// How much the plate shrinks from full to slim, from its parts' own heights and the padding it drops.
    private var shrink: CGFloat {
        let meta = metaHeight ?? 44
        return (topHeight ?? 0)
            + (hasBelow ? belowHeight ?? 0 : 0)
            + (nameHeight ?? 0) * (1 - 0.62)
            + max(44 - meta, 0)
            + (actionsHeight ?? 0)
            + (10 - 4) + (20 - 11) + (9 - 11)
    }

    /// The scroll it takes to condense: Library's 110 pt for its 78 pt of shrinking, kept in proportion, so the page
    /// slides under the plate as it does there.
    private var collapseDistance: CGFloat {
        let libraryRatio = LibraryPlateLayout.collapseDistance
            / (LibraryPlateLayout.fullHeight - LibraryPlateLayout.slimHeight)
        return max(LibraryPlateLayout.collapseDistance, shrink * libraryRatio)
    }

    var body: some View {
        // 0 with the plate full, 1 once it has condensed to its slim bar; it starts once the plate reaches the buttons.
        let progress = min(max((scroll?.pastPin ?? 0) / collapseDistance, 0), 1)
        let eased = progress * progress * (3 - 2 * progress)
        // What folds away goes in the first third of the scroll.
        let fold = max(0, 1 - progress * 3)
        let scale = LibraryPlateLayout.mix(1, 0.62, eased)
        let shape = RoundedRectangle(cornerRadius: LibraryPlateLayout.mix(24, 22, eased), style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                top
            }
            .padding(.bottom, 10)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topHeight = $0 }
            .frame(height: topHeight.map { $0 * (1 - eased) }, alignment: .bottom)
            .opacity(fold)
            .allowsHitTesting(fold > 0)

            Text(name)
                .font(.system(size: 30, weight: .black))
                .tracking(-0.5)
                .foregroundStyle(.white)
                .lineLimit(3)
                .minimumScaleFactor(0.72)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { nameHeight = $0 }
                .scaleEffect(scale, anchor: .topLeading)
                .frame(height: nameHeight.map { $0 * scale }, alignment: .top)

            if hasBelow {
                VStack(alignment: .leading, spacing: 10) {
                    below
                }
                .padding(.top, 10)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { belowHeight = $0 }
                .frame(height: belowHeight.map { $0 * (1 - eased) }, alignment: .top)
                .opacity(fold)
                .allowsHitTesting(fold > 0)
            }

            // The row keeps the 44 pt the old completion button gave it, so the plate's height didn't change with
            // the bar; the slim bar drops that.
            meta
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { metaHeight = $0 }
                .frame(minHeight: LibraryPlateLayout.mix(44, 0, eased))
                .padding(.top, LibraryPlateLayout.mix(10, 4, eased))

            actions
                .padding(.bottom, 9)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionsHeight = $0 }
                .frame(height: actionsHeight.map { $0 * (1 - eased) }, alignment: .top)
                .opacity(fold)
                .allowsHitTesting(fold > 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, LibraryPlateLayout.mix(20, 11, eased))
        // The meta row's 44 pt already holds 11 under its words.
        .padding(.bottom, LibraryPlateLayout.mix(9, 11, eased))
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(shape)
        // Behind the content, not around it: glass turns the black in what it holds, like the buttons' shadows, grey.
        .background {
            Color.clear.glassEffect(.regular, in: shape)
        }
        // The page is always dark; light glass would wash out the white text.
        .environment(\.colorScheme, .dark)
    }
}

/// The layer the live plate is drawn in, over the page and under the top buttons: the plate sits on its place in the
/// page and stays under the buttons once the page has scrolled it there.
private struct ProfileListPlateLayer<Plate: View>: View {
    let scroll: ProfileListScroll
    let plate: Plate

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { scroll.layerTop = $0 }
            .overlay(alignment: .top) {
                if let slotTop = scroll.slotTop {
                    plate
                        .offset(y: max(slotTop, scroll.pinLine) - scroll.layerTop)
                        // Until it's held under the buttons, touches go through to the page and the copy in it, so
                        // drags on the plate scroll. Held there it takes them, as Library's slim bar does.
                        .allowsHitTesting(scroll.pastPin > 1)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// A list without a backdrop: its first item, baked blurred, as the backdrop. It runs `height` down from the top of the
/// safe area and up under the status bar, under a dark wash, solid down to 55% of its height, then fades into the black
/// page. It moves up with the page, and stretches with it when the page is pulled down.
private struct ProfileListBlurredTop: View {
    let url: URL
    let height: CGFloat
    let scroll: ProfileListScroll

    var body: some View {
        Color.clear
            .frame(height: height + max(-scroll.offset, 0))
            .frame(maxWidth: .infinity)
            .background(alignment: .bottom) {
                art
                    .ignoresSafeArea(edges: .top)
            }
            .offset(y: -max(scroll.offset, 0))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var art: some View {
        BlurredArtBackground(url: url, accentHex: nil, style: .listTop, baseOpacity: 0)
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.4), location: 0),
                        .init(color: .black.opacity(0.18), location: 0.45),
                        .init(color: .black.opacity(0.32), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0),
                        .init(color: .white, location: 0.55),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
    }
}

/// The list's backdrop, baked blurred, behind the glass plate so the plate takes the list's own colors: it fades in
/// over `rampIn` points at its top and out over its last 120, whatever the plate's height.
private struct ProfileListPlateLight: View {
    let url: URL
    let rampIn: CGFloat

    private static let rampOut: CGFloat = 120

    var body: some View {
        BlurredArtBackground(url: url, accentHex: nil, style: .plate, baseOpacity: 0)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                        .frame(height: rampIn)
                    Color.white
                    LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.rampOut)
                }
            }
    }
}

private enum CustomListFormMode: Identifiable {
    case create
    case edit(CustomListDetail)

    var id: String {
        switch self {
        case .create: "create"
        case let .edit(list): "edit-\(list.id)"
        }
    }

    var title: String {
        switch self {
        case .create: "New List"
        case .edit: "Edit List"
        }
    }
}

private struct CustomListFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var description: String
    @State private var visibility: String
    @State private var isRanked: Bool
    @State private var errorMessage: String?

    let mode: CustomListFormMode
    let currentList: CustomListDetail?
    let isSaving: Bool
    let onDeleteItem: (MediaSummary) async -> Void
    let onMoveItem: (IndexSet, Int) async -> Void
    let onSave: (CustomListWriteRequest) async -> Bool

    init(
        mode: CustomListFormMode,
        currentList: CustomListDetail? = nil,
        isSaving: Bool,
        onDeleteItem: @escaping (MediaSummary) async -> Void = { _ in },
        onMoveItem: @escaping (IndexSet, Int) async -> Void = { _, _ in },
        onSave: @escaping (CustomListWriteRequest) async -> Bool
    ) {
        self.mode = mode
        self.currentList = currentList
        self.isSaving = isSaving
        self.onDeleteItem = onDeleteItem
        self.onMoveItem = onMoveItem
        self.onSave = onSave
        switch mode {
        case .create:
            _name = State(initialValue: "")
            _description = State(initialValue: "")
            _visibility = State(initialValue: "private")
            _isRanked = State(initialValue: false)
        case let .edit(list):
            _name = State(initialValue: list.name)
            _description = State(initialValue: list.description)
            _visibility = State(initialValue: list.visibility)
            _isRanked = State(initialValue: list.isRanked)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    detailsSection
                    settingsSection

                    if let editableList, !editableList.items.isEmpty {
                        editableItemsSection(editableList)
                    }

                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.red)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 24)
                .padding(.bottom, 34)
            }
            .background(Color.black)
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            await save()
                        }
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Save")
                        }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                }
            }
        }
    }

    private var detailsSection: some View {
        VStack(spacing: 0) {
            TextField("Name", text: $name)
                .font(.system(size: 15, weight: .semibold))
                .padding(.vertical, 13)

            Divider()
                .overlay(.white.opacity(0.12))

            TextField("Description", text: $description, axis: .vertical)
                .font(.system(size: 15, weight: .medium))
                .lineLimit(3, reservesSpace: true)
                .padding(.vertical, 13)
        }
        .padding(.horizontal, 14)
        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var settingsSection: some View {
        VStack(spacing: 0) {
            Picker("Visibility", selection: $visibility) {
                Text("Public").tag("public")
                Text("Private").tag("private")
            }
            .font(.system(size: 15, weight: .semibold))
            .padding(.vertical, 9)

            Divider()
                .overlay(.white.opacity(0.12))

            Toggle("Ranked", isOn: $isRanked)
                .font(.system(size: 15, weight: .semibold))
                .padding(.vertical, 9)
        }
        .padding(.horizontal, 14)
        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var editableList: CustomListDetail? {
        switch mode {
        case .create:
            nil
        case let .edit(list):
            currentList ?? list
        }
    }

    @ViewBuilder
    private func editableItemsSection(_ list: CustomListDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Items")
                .font(.system(size: 15, weight: .heavy))
                .foregroundStyle(.white.opacity(0.52))
                .padding(.horizontal, 2)

            if isRanked {
                CustomListRankedReorderRows(
                    items: list.items,
                    isSaving: isSaving,
                    onDeleteItem: onDeleteItem,
                    onMoveItem: onMoveItem
                )
            } else {
                VStack(spacing: 8) {
                    ForEach(list.items) { item in
                        CustomListEditableItemRow(
                            item: item,
                            isRanked: isRanked,
                            showsDeleteButton: true,
                            onDelete: {
                                Task { await onDeleteItem(item) }
                            }
                        )
                        .frame(height: CustomListReorderMath.rowHeight)
                    }
                }
            }
        }
        .disabled(isSaving)
    }

    private func save() async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        errorMessage = nil
        let request = CustomListWriteRequest(
            name: trimmedName,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            visibility: visibility,
            isRanked: isRanked
        )
        if await onSave(request) {
            dismiss()
        } else {
            errorMessage = "Could not save list."
        }
    }
}

private struct CustomListRankedReorderRows: View {
    let items: [MediaSummary]
    let isSaving: Bool
    let onDeleteItem: (MediaSummary) async -> Void
    let onMoveItem: (IndexSet, Int) async -> Void

    @State private var draggedItemId: String?
    @State private var sourceIndex: Int?
    @State private var dragTranslation = 0.0
    @State private var targetIndex: Int?

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                CustomListEditableItemRow(
                    item: item,
                    isRanked: true,
                    showsDeleteButton: true,
                    showsReorderHandle: true,
                    onDelete: {
                        Task { await onDeleteItem(item) }
                    },
                    onReorderChanged: { value in
                        handleReorderChanged(value, item: item, at: index)
                    },
                    onReorderEnded: { value in
                        handleReorderEnded(value)
                    }
                )
                .frame(height: CustomListReorderMath.rowHeight)
                .offset(
                    x: 0,
                    y: Double(index) * CustomListReorderMath.rowHeight
                        + CustomListReorderMath.rowOffset(
                            for: index,
                            sourceIndex: sourceIndex,
                            targetIndex: targetIndex,
                            activeTranslation: dragTranslation,
                            rowHeight: CustomListReorderMath.rowHeight
                        )
                )
                .zIndex(draggedItemId == item.id ? 10 : 0)
                .shadow(color: draggedItemId == item.id ? .black.opacity(0.26) : .clear, radius: 12, y: 6)
                .transaction { transaction in
                    if draggedItemId == item.id {
                        transaction.animation = nil
                    }
                }
                .animation(draggedItemId == item.id ? nil : .snappy(duration: 0.14), value: targetIndex)
            }
        }
        .frame(height: Double(items.count) * CustomListReorderMath.rowHeight, alignment: .topLeading)
        .disabled(isSaving)
    }

    private func handleReorderChanged(_ value: DragGesture.Value, item: MediaSummary, at index: Int) {
        if draggedItemId == nil {
            draggedItemId = item.id
            sourceIndex = index
            targetIndex = index
            UIImpactFeedbackGenerator(style: .light).prepare()
        }
        guard let sourceIndex else { return }
        let translation = CustomListReorderMath.clampedTranslation(
            Double(value.translation.height),
            sourceIndex: sourceIndex,
            count: items.count
        )
        let nextTargetIndex = CustomListReorderMath.targetIndex(
            from: sourceIndex,
            translation: translation,
            count: items.count
        )
        dragTranslation = translation
        if nextTargetIndex != targetIndex {
            targetIndex = nextTargetIndex
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func handleReorderEnded(_ value: DragGesture.Value) {
        guard let sourceIndex else { resetDrag(); return }
        let destination = CustomListReorderMath.destination(
            from: sourceIndex,
            translation: Double(value.translation.height),
            count: items.count
        )
        resetDrag()
        guard destination != sourceIndex else { return }
        Task {
            await onMoveItem(IndexSet(integer: sourceIndex), destination)
        }
    }

    private func resetDrag() {
        draggedItemId = nil
        sourceIndex = nil
        dragTranslation = 0
        targetIndex = nil
    }
}

private struct CustomListEditableItemRow: View {
    let item: MediaSummary
    let isRanked: Bool
    var showsDeleteButton = false
    var showsReorderHandle = false
    var onDelete: () -> Void = {}
    var onReorderChanged: (DragGesture.Value) -> Void = { _ in }
    var onReorderEnded: (DragGesture.Value) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 12) {
            MediaArtwork(
                url: item.displayPosterURL,
                title: item.title,
                slot: .diaryRow,
                mediaType: item.ref.mediaType,
                orientation: item.posterOrientation
            )
            .scaleEffect(0.75)
            .frame(width: 42, height: 63)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(2)

                if isRanked, let position = item.position {
                    Text("#\(position)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }

            Spacer(minLength: 8)

            if showsDeleteButton {
                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.red.opacity(0.78))
                        .frame(width: 36, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(item.title)")
            }

            if showsReorderHandle {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.52))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged(onReorderChanged)
                            .onEnded(onReorderEnded)
                    )
                    .accessibilityLabel("Reorder \(item.title)")
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
        .listRowBackground(Color.white.opacity(0.055))
    }
}

enum CustomListReorderMath {
    static let rowHeight = 79.0

    static func clampedTranslation(
        _ translation: Double,
        sourceIndex: Int,
        count: Int,
        rowHeight: Double = rowHeight
    ) -> Double {
        guard count > 1 else { return 0 }
        let minTranslation = -Double(sourceIndex) * rowHeight
        let maxTranslation = Double(count - sourceIndex - 1) * rowHeight
        return min(max(translation, minTranslation), maxTranslation)
    }

    static func targetIndex(
        from sourceIndex: Int,
        translation: Double,
        count: Int,
        rowHeight: Double = rowHeight
    ) -> Int {
        guard count > 1 else { return sourceIndex }
        let clamped = clampedTranslation(
            translation,
            sourceIndex: sourceIndex,
            count: count,
            rowHeight: rowHeight
        )
        return min(
            max(sourceIndex + Int((clamped / rowHeight).rounded()), 0),
            count - 1
        )
    }

    static func destination(
        from sourceIndex: Int,
        translation: Double,
        count: Int,
        rowHeight: Double = rowHeight
    ) -> Int {
        let targetIndex = Self.targetIndex(
            from: sourceIndex,
            translation: translation,
            count: count,
            rowHeight: rowHeight
        )
        return targetIndex > sourceIndex ? targetIndex + 1 : targetIndex
    }

    static func rowOffset(
        for index: Int,
        sourceIndex: Int?,
        targetIndex: Int?,
        activeTranslation: Double,
        rowHeight: Double = rowHeight
    ) -> Double {
        guard let sourceIndex, let targetIndex else { return 0 }
        if index == sourceIndex {
            return activeTranslation
        }
        if targetIndex > sourceIndex, index > sourceIndex, index <= targetIndex {
            return -rowHeight
        }
        if targetIndex < sourceIndex, index >= targetIndex, index < sourceIndex {
            return rowHeight
        }
        return 0
    }
}

import SwiftUI

struct ListMediaPickerView: View {
    private enum ResultsPhase: Hashable {
        case error
        case loading
        case results
        case prompt
        case recent
        case noResults
    }

    @Environment(\.dismiss) private var dismiss

    private let viewModel: ListComposerViewModel

    @State private var searchViewModel: SearchViewModel
    @State private var selectedSearchType = APIConstants.allMedia
    @State private var searchText = ""
    @AppStorage("recentMedia") private var recentMediaData = "[]"

    init(
        viewModel: ListComposerViewModel,
        mediaRepository: MediaRepository,
        onUnauthorized: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        _searchViewModel = State(initialValue: SearchViewModel(
            mediaRepository: mediaRepository,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        // A sheet over the editor (half height first, so the list stays in view and each pick lands where you
        // can see it): the Search tab's own field, type bar and result rows.
        NavigationStack {
            VStack(spacing: 0) {
                MediaSearchBar(
                    text: $searchText,
                    selectedMediaType: selectedMediaTypeBinding,
                    availableTypes: SearchViewModel.allSearchScopes(from: searchViewModel.mediaTypes),
                    onLensSelect: searchSelectedMediaType,
                    onSearch: searchSubmittedText,
                    onClear: searchViewModel.clear
                )

                if !searchViewModel.unavailableMediaTypes.isEmpty {
                    MediaSearchWarning(mediaTypes: searchViewModel.unavailableMediaTypes)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 6)
                }

                ScrollView(showsIndicators: false) {
                    resultsContent
                        .frame(maxWidth: .infinity, alignment: .top)
                        .spineContentTransition(value: resultsPhase)
                        .padding(.bottom, 28)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("Add Titles")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) {
                        dismiss()
                    } label: {
                        Label("Done", systemImage: "checkmark")
                    }
                    .accessibilityLabel("Done adding titles, \(viewModel.draft.items.count) in the list")
                }
            }
        }
        .task {
            await searchViewModel.loadMeta()
            validateSelectedMediaType()
        }
        .task(id: searchText) {
            await searchAfterDebounce()
        }
        .onReceive(NotificationCenter.default.publisher(for: .profileDidUpdate)) { notification in
            guard let profile = notification.userInfo?["profile"] as? UserProfile else { return }
            searchViewModel.mediaTypes = SearchViewModel.enabledMediaTypes(from: profile.preferences.enabledMediaTypes)
            validateSelectedMediaType()
            Task { await searchViewModel.search(searchText, mediaType: selectedSearchType) }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var resultsContent: some View {
        if let error = searchViewModel.errorMessage {
            ContentUnavailableView("Search failed", systemImage: "exclamationmark.triangle", description: Text(error))
                .frame(minHeight: 260)
        } else if searchViewModel.isLoading && searchViewModel.results.isEmpty {
            ProgressView("Searching…")
                .tint(.white)
                .frame(maxWidth: .infinity, minHeight: 260)
        } else if !searchViewModel.results.isEmpty {
            searchRows(searchViewModel.results)
        } else if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if recentMedia.isEmpty {
                ContentUnavailableView(
                    "Search Spine",
                    systemImage: "magnifyingglass",
                    description: Text("Search for a film, show, book, album or game to add it.")
                )
                .frame(minHeight: 260)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recent")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                        .padding(.top, 6)
                    searchRows(recentMedia)
                }
            }
        } else {
            ContentUnavailableView(
                selectedSearchType == APIConstants.allMedia ? "No media found" : "No results",
                systemImage: "magnifyingglass",
                description: Text("Try another title or media type.")
            )
            .frame(minHeight: 260)
        }
    }

    private var resultsPhase: ResultsPhase {
        if searchViewModel.errorMessage != nil { return .error }
        if searchViewModel.isLoading && searchViewModel.results.isEmpty { return .loading }
        if !searchViewModel.results.isEmpty { return .results }
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return recentMedia.isEmpty ? .prompt : .recent
        }
        return .noResults
    }

    private func searchRows(_ items: [MediaSummary]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                Button {
                    viewModel.toggleSelection(item)
                    saveRecentMedia(item)
                } label: {
                    SearchResultRow(
                        result: item,
                        showsMediaType: selectedSearchType == APIConstants.allMedia,
                        accessory: .selection(isSelected: viewModel.contains(item))
                    )
                    // Picking titles for a list: no hold menus.
                    .environment(\.posterHoldMenusEnabled, false)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(viewModel.contains(item) ? "Remove" : "Add") \(item.title)")

                if item.id != items.last?.id {
                    Divider()
                        .overlay(.white.opacity(0.08))
                        .padding(.leading, 84)
                }
            }
        }
    }

    private var selectedMediaTypeBinding: Binding<String> {
        Binding(
            get: { selectedSearchType },
            set: { selectedSearchType = $0 }
        )
    }

    private var recentMedia: [MediaSummary] {
        let enabled = Set(searchViewModel.mediaTypes)
        return RecentMedia.decodeList(from: recentMediaData)
            .filter { enabled.contains($0.ref.mediaType) }
            .filter {
                selectedSearchType == APIConstants.allMedia || $0.ref.mediaType == selectedSearchType
            }
    }

    private func searchSelectedMediaType(_ mediaType: String) {
        Task {
            let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            await searchViewModel.search(trimmed, mediaType: mediaType)
        }
    }

    private func searchSubmittedText(_ text: String) {
        Task {
            await searchViewModel.search(text, mediaType: selectedSearchType)
        }
    }

    private func searchAfterDebounce() async {
        do {
            try await Task.sleep(for: .milliseconds(300))
            try Task.checkCancellation()
        } catch {
            return
        }

        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchViewModel.clear()
            return
        }
        await searchViewModel.search(trimmed, mediaType: selectedSearchType)
    }

    private func validateSelectedMediaType() {
        let available = searchViewModel.mediaTypes
        if selectedSearchType != APIConstants.allMedia, !available.contains(selectedSearchType) {
            selectedSearchType = APIConstants.allMedia
        }
    }

    private func saveRecentMedia(_ media: MediaSummary) {
        var items = RecentMedia.decodeList(from: recentMediaData).filter { $0.ref != media.ref }
        items.insert(media, at: 0)
        items = Array(items.prefix(8))
        if let data = try? JSONEncoder().encode(items),
           let value = String(data: data, encoding: .utf8) {
            recentMediaData = value
        }
    }
}

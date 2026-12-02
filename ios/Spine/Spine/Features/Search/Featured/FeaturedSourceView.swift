import SwiftUI

/// A source's page (Netflix, the Oscars), opened from the "Spine & Netflix" line on a featured list: its icon as a
/// profile picture, its name, then every featured list it made (live ones first) as the Lists page shows lists.
/// `listPage` is the page a list opens.
struct FeaturedSourceView<ListPage: View>: View {
    @State private var viewModel: FeaturedSourceViewModel

    private let source: FeaturedSource
    private let listPage: (CustomListSummary) -> ListPage

    init(
        source: FeaturedSource,
        listRepository: ListRepository,
        onUnauthorized: @escaping () -> Void,
        @ViewBuilder listPage: @escaping (CustomListSummary) -> ListPage
    ) {
        self.source = source
        self.listPage = listPage
        _viewModel = State(initialValue: FeaturedSourceViewModel(
            slug: source.slug ?? "",
            listRepository: listRepository,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        ZStack {
            // Black like the Lists page, whose glass rails this page shares.
            HomeDesign.Palette.pageBackground
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 12) {
                    header
                        .padding(.bottom, 14)

                    Group {
                        if let lists = viewModel.profile?.lists {
                            ForEach(lists) { list in
                                NavigationLink {
                                    listPage(list)
                                } label: {
                                    CustomListRail(list: list)
                                }
                                .buttonStyle(CustomListRailButtonStyle())
                                .accessibilityLabel(list.railAccessibilityLabel)
                                .accessibilityHint("Opens list")
                            }
                        } else if let error = viewModel.errorMessage {
                            DiaryStateCard(title: "Could not load lists", systemImage: "exclamationmark.triangle", message: error)
                        } else {
                            ProgressView()
                                .tint(.white)
                                .frame(maxWidth: .infinity, minHeight: 320)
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
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task {
            if viewModel.profile == nil {
                await viewModel.load()
            }
        }
        .navigationPage(.page)
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.profile == nil && viewModel.errorMessage == nil,
            hasContent: viewModel.profile != nil,
            hasError: viewModel.errorMessage != nil
        )
    }

    /// The icon, name and list count, shown from the list's source until the page loads.
    private var header: some View {
        let name = viewModel.profile?.name ?? source.shownName
        return VStack(spacing: 14) {
            FeaturedSourceIcon(name: name, iconURL: viewModel.profile?.iconURL ?? source.iconURL, side: 96, isRound: true)
                .shadow(color: .black.opacity(0.44), radius: 22, y: 12)

            VStack(spacing: 2) {
                Text(name)
                    .font(.system(size: 34, weight: .black))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.72)
                if let count = viewModel.profile?.count {
                    Text(count == 1 ? "1 list" : "\(count.formatted()) lists")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.62))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

@MainActor
@Observable
final class FeaturedSourceViewModel {
    var profile: FeaturedSourceProfile?
    var errorMessage: String?

    private let slug: String
    private let listRepository: ListRepository
    private let onUnauthorized: () -> Void

    init(slug: String, listRepository: ListRepository, onUnauthorized: @escaping () -> Void) {
        self.slug = slug
        self.listRepository = listRepository
        self.onUnauthorized = onUnauthorized
    }

    /// A failed reload keeps the lists shown.
    func load() async {
        errorMessage = nil
        do {
            profile = try await listRepository.featuredSource(slug: slug)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }
}

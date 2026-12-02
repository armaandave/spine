import SwiftUI

/// A source's page (Netflix, the Oscars), opened from the "Spine & Netflix" line on a featured list: its icon as a
/// profile picture, its name, and every featured list it made, live ones first. `listPage` is the page a list opens.
struct FeaturedSourceView<ListPage: View>: View {
    @State private var viewModel: FeaturedSourceViewModel
    @State private var selection: FeaturedListSelection?
    @State private var scroll = LibraryScroll()
    @Namespace private var zoom

    private let source: FeaturedSource
    private let listPage: (FeaturedListCard) -> ListPage

    init(
        source: FeaturedSource,
        listRepository: ListRepository,
        onUnauthorized: @escaping () -> Void,
        @ViewBuilder listPage: @escaping (FeaturedListCard) -> ListPage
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
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                header
                    .padding(.top, 12)
                    .padding(.bottom, 26)
                lists
            }
            .padding(.bottom, 28)
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            // Past the art's reach nothing up top changes, so the offset stops there.
            min(geometry.contentOffset.y + geometry.contentInsets.top, LibraryPlateLayout.scrollCap)
        } action: { _, offset in
            scroll.offset = offset
        }
        .refreshable {
            await viewModel.load()
        }
        .background(alignment: .top) {
            LibraryBlurredTop(url: FeaturedTopArt.firstArtURL(viewModel.profile?.lists ?? []), scroll: scroll)
        }
        .background(Color.black)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .environment(\.featuredZoomNamespace, zoom)
        .task {
            if viewModel.profile == nil {
                await viewModel.load()
            }
        }
        .pushDestination(item: $selection) { selection in
            listPage(selection.card)
                .navigationTransition(.zoom(sourceID: selection.id, in: zoom))
        }
        .navigationPage(.page)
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
        .padding(.horizontal, 20)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var lists: some View {
        if let profile = viewModel.profile {
            LazyVStack(spacing: 0) {
                ForEach(profile.lists) { card in
                    FeaturedListButton(card: card, sourceKey: "source/\(profile.slug)", onSelect: { selection = $0 }) {
                        FeaturedKindRow(card: card, showsSource: false)
                    }
                }
            }
        } else if let error = viewModel.errorMessage {
            FeaturedErrorState(message: error) {
                Task { await viewModel.load() }
            }
        } else {
            ProgressView()
                .tint(.white)
                .padding(.top, 40)
        }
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

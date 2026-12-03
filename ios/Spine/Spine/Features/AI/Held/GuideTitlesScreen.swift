import SwiftUI

/// The page behind a grid's "+N" or a wall: every title the answer was made of, in Stats' own show-all grid, loaded a page
/// at a time from the server. A poster opens its title.
struct GuideTitlesScreen: View {
    let route: GuideTitlesRoute

    @State private var viewModel: StatsTitlesPageModel<GuideTitle>
    @State private var opened: MediaRef?
    @Environment(\.titlePageBuilder) private var titlePages

    init(route: GuideTitlesRoute) {
        self.route = route
        // The server pages by number; the model reads the next page from a link, so the number goes in one.
        _viewModel = State(initialValue: StatsTitlesPageModel<GuideTitle>(
            expectedTotal: route.total,
            onUnauthorized: {},
            fetch: { page, _ in
                let loaded = try await route.loadPage(page.flatMap(Int.init) ?? 1)
                return .init(count: loaded.count, next: loaded.next.map { "?page=\($0)" }, results: loaded.results)
            }
        ))
    }

    var body: some View {
        StatsTitlesGridContent(
            viewModel: viewModel,
            title: route.heading ?? "Titles",
            caption: nil,
            emptyTitle: "Nothing here",
            emptyMessage: "The titles he found will appear here.",
            gridID: "guide\(route.turnID)"
        ) { held in
            StatsPosterMarkCell(
                media: held.media, accessibilityText: GuideHeldCards.spokenWords(for: held), action: { opened = held.media.ref }
            ) {
                GuidePosterPill(held: held)
            }
        }
        .pushDestination(item: $opened) { ref in
            if let titlePages { titlePages.build(ref, nil) }
        }
        .navigationPage(.page)
    }
}

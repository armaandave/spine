import SwiftUI

/// The lit poster's way from the title page's first rail to the lists page.
@Observable
final class LitPosterFlight {
    /// Where it sits in the rail, in the window. Only read as it takes off, so scrolling the page redraws nothing.
    @ObservationIgnored var rail = CGRect.zero
    /// It's on its way, so the rail keeps its place empty.
    var isAway = false
}

/// The lists a title is in, last on its page: the best featured ones and the first of the community's, three lit rails at
/// most. From four lists a bar over them opens them all.
struct MediaListsSection: View {
    let lists: MediaLists
    let poster: LitPoster
    let viewerId: Int?
    let flight: LitPosterFlight
    let onSeeAll: () -> Void
    let listPage: (MediaListRow) -> ProfileListDetailView

    @State private var openedList: MediaListRow?

    var body: some View {
        let rails = lists.highlights
        if !rails.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                if !lists.hasMore {
                    SectionLabel(title: "Lists")
                }

                VStack(spacing: 10) {
                    if lists.hasMore {
                        allLists
                    }

                    ForEach(rails) { row in
                        let isFirst = row.id == rails.first?.id
                        LitRailButton(
                            row: row,
                            poster: poster,
                            viewerId: viewerId,
                            glows: false,
                            isLitAway: isFirst && flight.isAway,
                            onLitMove: isFirst ? { flight.rail = $0 } : nil
                        ) {
                            openedList = row
                        }
                    }
                }
            }
            .pushDestination(item: $openedList, destination: listPage)
        }
    }

    /// "Lists", then how many, as the first of the stack of glass.
    private var allLists: some View {
        Button(action: onSeeAll) {
            HStack(spacing: 7) {
                Text("Lists")
                    .foregroundStyle(.white)
                Spacer(minLength: 12)
                Text(lists.count.formatted())
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.72))
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.42))
            }
            .font(.system(size: 15, weight: .semibold))
            // The rails' own.
            .padding(.leading, LitRailLayout.inset)
            .padding(.trailing, 18)
            .frame(height: 38)
            // Taller to the finger than to the eye.
            .contentShape(Rectangle().inset(by: -3))
        }
        .buttonStyle(.plain)
        .glassEffect(.clear.interactive(), in: .capsule)
        // The page is always dark; light glass would wash out the white text.
        .environment(\.colorScheme, .dark)
        .accessibilityLabel("See all \(lists.count.formatted()) lists")
        .accessibilityIdentifier("media-lists.see-all")
    }
}

/// A lit rail that opens its list.
struct LitRailButton: View {
    let row: MediaListRow
    let poster: LitPoster
    let viewerId: Int?
    let glows: Bool
    var isLitAway = false
    var onLitMove: ((CGRect) -> Void)?
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            LitRail(
                row: row,
                poster: poster,
                viewerId: viewerId,
                glows: glows,
                isLitAway: isLitAway,
                onLitMove: onLitMove
            )
        }
        .buttonStyle(CustomListRailButtonStyle())
        .accessibilityLabel(row.spokenLabel(viewerId: viewerId))
        .accessibilityHint("Opens list")
    }
}

extension View {
    /// Loads the lists a title is in once its page has loaded, again on the way back from another page, and when one of
    /// your lists changes.
    func loadsMediaLists(_ viewModel: MediaDetailViewModel) -> some View {
        task(id: viewModel.detail == nil ? nil : viewModel.ref.id) {
            guard viewModel.detail != nil else { return }
            await viewModel.loadLists()
        }
        .onReceive(NotificationCenter.default.publisher(for: .customListsDidChange)) { _ in
            guard viewModel.detail != nil else { return }
            Task { await viewModel.loadLists() }
        }
    }
}

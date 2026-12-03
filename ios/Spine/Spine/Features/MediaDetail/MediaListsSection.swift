import SwiftUI

/// The lit poster's way between the title page's first rail and the lists page.
@Observable
final class LitPosterFlight {
    /// Where it sits in the rail, in the window. Only read as it takes off and lands, so scrolling the page redraws
    /// nothing.
    @ObservationIgnored var rail = CGRect.zero
    /// It's on the lists page or on its way, so the rail keeps its place empty.
    var isAway = false
}

/// The lists a title is in, last on its page: the best featured list and the first of the community's, as lit rails.
/// From three lists the header opens them all.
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
                header

                VStack(spacing: 10) {
                    ForEach(rails) { row in
                        let isFirst = row.id == rails.first?.id
                        LitRailButton(
                            row: row,
                            poster: poster,
                            viewerId: viewerId,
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

    @ViewBuilder
    private var header: some View {
        let title = "Lists (\(lists.count.formatted()))"
        if lists.hasMore {
            Button(action: onSeeAll) {
                HStack(spacing: 6) {
                    SectionLabel(title: title)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(.white.opacity(0.42))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // A bigger tap target than the label, without moving the section.
            .padding(.vertical, -14)
            .accessibilityLabel("See all \(lists.count.formatted()) lists")
            .accessibilityIdentifier("media-lists.see-all")
        } else {
            SectionLabel(title: title)
        }
    }
}

/// A lit rail that opens its list.
struct LitRailButton: View {
    let row: MediaListRow
    let poster: LitPoster
    let viewerId: Int?
    var isLitAway = false
    var onLitMove: ((CGRect) -> Void)?
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            LitRail(row: row, poster: poster, viewerId: viewerId, isLitAway: isLitAway, onLitMove: onLitMove)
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

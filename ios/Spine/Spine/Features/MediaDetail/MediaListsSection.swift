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
/// most. From four lists the others are behind the last of them, and open on a page of their own.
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
                SectionLabel(title: "Lists")

                VStack(spacing: 10) {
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

                    if lists.hasMore {
                        otherLists(lists.count - rails.count)
                            // Close under the last rail, which is in front of them.
                            .padding(.top, -8)
                    }
                }
            }
            .pushDestination(item: $openedList, destination: listPage)
        }
    }

    private func otherLists(_ count: Int) -> some View {
        let shown = min(count, RailsBehind.feet.count - 1)
        return Button(action: onSeeAll) {
            HStack(spacing: 7) {
                Text("\(count.formatted()) more")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                Image(systemName: "chevron.right")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.42))
            }
            .frame(maxWidth: .infinity)
            .frame(height: RailsBehind.feet[1])
            .frame(height: RailsBehind.feet[shown], alignment: .top)
            .background { RailsBehind(count: shown) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("See all \(lists.count.formatted()) lists")
        .accessibilityIdentifier("media-lists.see-all")
    }
}

/// One or two more lists behind a rail, as far as they show: their feet, each a little lower and narrower than the one in
/// front.
private struct RailsBehind: View {
    let count: Int

    /// How far below the rail each one's foot is. The first is the rail itself.
    nonisolated static let feet: [CGFloat] = [0, 40, 48]

    var body: some View {
        ZStack {
            ForEach(Array(1 ... count), id: \.self) { place in
                let foot = Card(place: place).subtracting(Card(place: place - 1))
                foot
                    .fill(.white.opacity(0.085))
                    .overlay {
                        // The light on a glass card's edge, which catches most at the bottom.
                        Card(place: place)
                            .stroke(
                                LinearGradient(
                                    colors: [.white.opacity(0.06), .white.opacity(0.3)], startPoint: .top, endPoint: .bottom
                                ),
                                lineWidth: 1.2
                            )
                            .clipShape(foot)
                    }
                    .opacity(place == 1 ? 1 : 0.5)
            }
        }
    }

    /// A card that many places back, as tall as it needs to be to go on up behind the one in front.
    private nonisolated struct Card: Shape {
        let place: Int

        func path(in rect: CGRect) -> Path {
            let back = CGFloat(place)
            let foot = rect.minY + RailsBehind.feet[place]
            return RoundedRectangle(cornerRadius: LitRailLayout.cornerRadius - 2 * back, style: .continuous)
                .path(in: CGRect(x: 14 * back, y: foot - 100, width: rect.width - 28 * back, height: 100))
        }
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

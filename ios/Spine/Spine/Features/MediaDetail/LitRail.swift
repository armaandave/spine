import SwiftUI

/// A title's poster as its page shows it, for the rails it's lit in.
struct LitPoster: Equatable {
    let url: String?
    let title: String
    let mediaType: String
    let orientation: PosterOrientation?
}

extension LitPoster {
    init(detail: MediaDetail) {
        url = detail.displayPosterURL
        title = detail.displayTitle
        mediaType = detail.ref.mediaType
        orientation = detail.posterOrientation
    }
}

/// Where a lit rail's posters sit: the list as if scrolled until this title is in the middle, or as near it as the
/// list's ends let it come. The first place starts the rail and the last ends it.
nonisolated enum LitRailLayout {
    static let posterWidth = PosterSlot.listRail.size.width
    static let spacing: CGFloat = 6
    static let inset: CGFloat = 16

    // Top to bottom: the list's name, then the posters.
    static let nameTop: CGFloat = 13
    static let nameHeight: CGFloat = 24
    static let nameToPosters: CGFloat = 12
    static let postersBottom: CGFloat = 14

    /// The whole rail, as tall as the tallest of its posters needs: albums are lower than films.
    @MainActor
    static func height(of row: MediaListRow, poster: LitPoster) -> CGFloat {
        let others = row.items.enumerated().filter { $0.offset != row.index }.map { _, item in
            PosterSlot.listRail.artworkSize(mediaType: item.ref.mediaType, orientation: item.posterOrientation).height
        }
        let lit = PosterSlot.listRail.artworkSize(mediaType: poster.mediaType, orientation: poster.orientation).height
        return nameTop + nameHeight + nameToPosters + others.reduce(lit, max) + postersBottom
    }

    /// The x of the first of the rail's own posters, which `before` others of the list come before.
    static func firstX(index: Int, before: Int, count: Int, width: CGFloat) -> CGFloat {
        let pitch = posterWidth + spacing
        let centered = inset + CGFloat(before + index) * pitch - (width - posterWidth) / 2
        let end = 2 * inset + CGFloat(count) * pitch - spacing - width
        let scrolled = min(max(centered, 0), max(end, 0))
        return inset + CGFloat(before) * pitch - scrolled
    }
}

/// A list a title is in, as if scrolled to it: this title lit among the titles around it, which are dimmed, and where it
/// stands.
struct LitRail: View {
    let row: MediaListRow
    let poster: LitPoster
    let viewerId: Int?

    private static let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: LitRailLayout.nameToPosters) {
            header
                .frame(height: LitRailLayout.nameHeight)
                .padding(.leading, LitRailLayout.inset)
                .padding(.trailing, 18)
            posters
        }
        .padding(.top, LitRailLayout.nameTop)
        .padding(.bottom, LitRailLayout.postersBottom)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(Self.shape)
        // Clear glass: regular glass lets only about a third of the light behind it through.
        .glassEffect(.clear, in: Self.shape)
        .contentShape(Self.shape)
        // The page is always dark; light glass would wash out the white text.
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        HStack(spacing: 0) {
            if let source = row.featured?.source {
                FeaturedSourceIcon(name: source.shownName, iconURL: source.iconURL, side: 24)
                    .padding(.trailing, 9)
            } else if let owner = row.owner {
                UserAvatar(urlString: owner.avatarUrl, size: 24)
                    .padding(.trailing, 9)
            }

            Text(row.name)
                .font(.system(size: 17, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(.white)
                .lineLimit(1)

            if let name = row.ownerName(viewerId: viewerId) {
                CappedWidth(maxWidth: 116) {
                    Text(name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.56))
                        .lineLimit(1)
                }
                .padding(.leading, 8)
                // A long list name gives way first.
                .layoutPriority(1)
            }

            Spacer(minLength: 12)

            HStack(spacing: 7) {
                if row.won == true {
                    Image(systemName: "trophy.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(PosterLines.gold)
                }
                Text(row.standing)
                    .font(.system(size: 15, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.72))
            }
            .fixedSize()
            .layoutPriority(1)
        }
    }

    private var posters: some View {
        let here = row.items.indices.contains(row.index) ? row.items[row.index].id : nil
        return LitRailStrip(index: row.index, before: row.before, count: row.itemsCount) {
            // By place: an award can go to the same title more than once, and it's lit each time.
            ForEach(Array(row.items.enumerated()), id: \.offset) { index, item in
                if index == row.index || item.id == here {
                    lit
                        .zIndex(1)
                } else {
                    MediaArtwork(
                        url: item.displayPosterURL,
                        title: item.title,
                        slot: .listRail,
                        mediaType: item.ref.mediaType,
                        orientation: item.posterOrientation
                    )
                    .opacity(0.38)
                }
            }
        }
    }

    private var lit: some View {
        MediaArtwork(
            url: poster.url,
            title: poster.title,
            slot: .listRail,
            mediaType: poster.mediaType,
            orientation: poster.orientation
        )
        .shadow(color: .black.opacity(0.45), radius: 9, y: 6)
    }
}

/// The posters in a row as wide as the rail, at their places (`LitRailLayout`). Albums among films sit in the middle of
/// the row's height.
private struct LitRailStrip: Layout {
    let index: Int
    let before: Int
    let count: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(
            width: proposal.width ?? 0,
            height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let first = LitRailLayout.firstX(index: index, before: before, count: count, width: bounds.width)
        for (place, subview) in subviews.enumerated() {
            let x = first + CGFloat(place) * (LitRailLayout.posterWidth + LitRailLayout.spacing)
            subview.place(
                at: CGPoint(x: bounds.minX + x, y: bounds.midY),
                anchor: .leading,
                proposal: .unspecified
            )
        }
    }
}

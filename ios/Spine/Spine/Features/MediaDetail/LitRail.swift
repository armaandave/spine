import SwiftUI

/// A title's poster as its page shows it, for the rails and the lists page it's lit in.
struct LitPoster: Equatable {
    let url: String?
    let title: String
    let mediaType: String
    let orientation: PosterOrientation?

    init(detail: MediaDetail) {
        url = detail.displayPosterURL
        title = detail.displayTitle
        mediaType = detail.ref.mediaType
        orientation = detail.posterOrientation
    }

    /// An album's cover.
    var isSquare: Bool { PosterSlot.usesSquareArtwork(mediaType: mediaType, orientation: orientation) }
}

/// Where a lit rail's posters sit: the list as if scrolled until this title is in the middle, or as near it as the
/// list's ends let it come. The first place starts the rail and the last ends it.
nonisolated enum LitRailLayout {
    static let posterWidth = PosterSlot.listRail.size.width
    static let spacing: CGFloat = 6
    static let inset: CGFloat = 16

    /// The x of the first of the rail's own posters, which `before` others of the list come before.
    static func firstX(index: Int, before: Int, count: Int, width: CGFloat) -> CGFloat {
        let pitch = posterWidth + spacing
        let centered = inset + CGFloat(before + index) * pitch - (width - posterWidth) / 2
        let end = 2 * inset + CGFloat(count) * pitch - spacing - width
        let scrolled = min(max(centered, 0), max(end, 0))
        return inset + CGFloat(before) * pitch - scrolled
    }
}

/// A list a title is in, as if scrolled to it: this title lit and ringed among the titles around it, and where it
/// stands. A featured list glows in the title's own colors, one of the community's in those of its maker's picture.
struct LitRail: View {
    let row: MediaListRow
    let poster: LitPoster
    let viewerId: Int?
    /// The lit poster has gone to the lists page, so its place is empty.
    var isLitAway = false
    /// Where the lit poster is in the window, as it moves.
    var onLitMove: ((CGRect) -> Void)?

    private static let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
                .frame(height: 24)
                .padding(.leading, LitRailLayout.inset)
                .padding(.trailing, 18)
            posters
        }
        .padding(.top, 13)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(Self.shape)
        // Clear glass: regular glass lets only about a third of the light behind it through.
        .glassEffect(.clear, in: Self.shape)
        .background { glow }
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
                if index == row.index {
                    lit
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onLitMove?($0) }
                        .opacity(isLitAway ? 0 : 1)
                        .zIndex(1)
                } else if item.id == here {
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
        .overlay { LitRing(corner: PosterSlot.listRail.cornerRadius, width: 1.5) }
        .shadow(color: .black.opacity(0.45), radius: 9, y: 6)
    }

    /// The title's poster, or the maker's picture. A maker without one gives no color.
    private var glow: some View {
        LitRailGlow(
            url: (row.owner == nil ? poster.url : row.owner?.avatarUrl).flatMap(URL.init(string:)),
            brightness: row.owner == nil ? 0.095 : 0.175
        )
        .clipShape(Self.shape)
    }
}

/// A picture's colors behind a rail's glass. They stay hidden until the picture's brightness is known, then fade in as
/// strongly as makes every rail about equally bright, so a pale picture never washes out the white words.
private struct LitRailGlow: View {
    let url: URL?
    let brightness: Double

    @State private var measured: Double?

    /// A picture measured before lights its rail at once, so rails don't light up one by one as they scroll in.
    private var luma: Double? {
        measured ?? url.flatMap { ArtLuma.remembered(key: $0.absoluteString) }
    }

    var body: some View {
        BlurredArtBackground(
            url: url,
            accentHex: nil,
            style: .card,
            onMeasured: { measured = $0 },
            artOpacity: luma.map { min(1, brightness / max($0, 0.01)) } ?? 0,
            baseOpacity: 0
        )
        // The glass greys them a little.
        .saturation(1.7)
        .animation(.easeOut(duration: 0.35), value: luma)
        // A new picture is measured afresh, so it never shows at the last one's strength.
        .onChange(of: url) { measured = nil }
    }
}

/// The white line round a lit poster: `width` outside its edge, and half a point over it, so nothing shows between them.
struct LitRing: View {
    let corner: CGFloat
    let width: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: corner + width, style: .continuous)
            .strokeBorder(Color(white: 0.97), lineWidth: width + 0.5)
            .padding(-width)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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

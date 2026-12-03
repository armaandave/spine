import SwiftUI

/// What sits on a title's poster, one thing at most: how far they are in it, else their stars and heart, else how many
/// times they have finished it. Each is the pill Library and Stats draw on their own posters.
struct GuidePosterPill: View {
    let held: GuideTitle
    /// The pill against a Library poster: set smaller where the poster is smaller.
    var scale: CGFloat = 1

    var body: some View {
        if let badge = held.badge {
            PosterBadgeLabel(text: badge)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        } else if let marks = held.posterMarks {
            PosterMarksPill(marks: marks, scale: scale)
        } else if let times = held.times {
            StatsTimesPill(times: times, scale: scale)
        }
    }
}

/// A title's poster in the guide's grid: Stats' Top grid cell without its rank. It fills the cell it is given, the title's
/// pill sits at its foot, and a hold gives the poster's menu. Square art stands on the cell's bottom.
struct GuideTitleCell: View {
    let held: GuideTitle
    let size: CGSize
    let action: () -> Void

    var body: some View {
        let media = held.media
        let isSquare = PosterSlot.usesSquareArtwork(mediaType: media.ref.mediaType, orientation: media.posterOrientation)
        Button(action: action) {
            MediaArtwork(
                url: media.displayPosterURL,
                title: media.displayTitle,
                slot: StatsTopGridMetrics.slot,
                mediaType: media.ref.mediaType,
                orientation: media.posterOrientation,
                sizeOverride: CGSize(width: size.width, height: isSquare ? size.width : size.width * 1.5)
            )
            .posterHoldMenu(media)
            // Top-trailing: the pill owns the bottom.
            .overlay(alignment: .topTrailing) {
                if let season = StatsRatedPosterCell.seasonTag(for: media.ref) {
                    StatsPosterSeasonTag(text: season)
                }
            }
            .shadow(color: .black.opacity(0.28), radius: 6, y: 3)
            .overlay(alignment: .bottom) {
                GuidePosterPill(held: held, scale: min(1, size.width / PosterSlot.tagGrid.size.width))
                    .padding(5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(width: size.width, height: size.height, alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(GuideHeldCards.spokenWords(for: held))
        .accessibilityAddTraits(.isButton)
    }
}

/// The grid's last cell when there are more titles than fit: "+30", on the poster's own shape, opening the page with all
/// of them.
struct GuideMoreCell: View {
    let count: Int
    let size: CGSize
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: StatsTopGridMetrics.slot.cornerRadius, style: .continuous)
        Button(action: action) {
            Text("+\(count.formatted())")
                .font(.system(size: 13, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 4)
                .frame(width: size.width, height: size.height)
                .background(shape.fill(Color.white.opacity(0.08)))
                .overlay { shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5) }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count.formatted()) more titles")
        .accessibilityHint("Opens all of them")
        .accessibilityAddTraits(.isButton)
    }
}

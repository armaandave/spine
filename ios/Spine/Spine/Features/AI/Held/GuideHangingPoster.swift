import SwiftUI

/// A poster as Home's closed row draws one, at the width it is given: the corners and the hairline ring are the closed
/// row's, shrunk with the poster, and its shadow is baked in. A hold on it gives the poster's menu.
struct GuideHangingPoster: View {
    let media: MediaSummary
    let width: CGFloat

    var body: some View {
        let slot = PosterSlot.homeCarousel
        let natural = slot.artworkSize(mediaType: media.ref.mediaType, orientation: media.posterOrientation)
        let scale = width / slot.size.width
        MediaArtwork(
            url: media.displayPosterURL,
            title: media.displayTitle,
            slot: slot,
            mediaType: media.ref.mediaType,
            orientation: media.posterOrientation,
            placeholderFill: TileStyle.artBase
        )
        .posterHoldMenu(media)
        .modifier(PosterLook(scale: scale, onScreenRadius: HomeDesign.Metric.stripCorner, artSize: natural))
        .frame(width: natural.width, height: natural.height)
        .scaleEffect(scale, anchor: .topLeading)
        // A scale effect doesn't change what a view takes in its stack, so the poster says its scaled size itself.
        .frame(width: natural.width * scale, height: natural.height * scale, alignment: .topLeading)
    }
}

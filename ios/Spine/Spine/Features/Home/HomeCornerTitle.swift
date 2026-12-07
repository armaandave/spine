import SwiftUI

/// The name of the title Home's picture is from, round the top right corner of the screen (`ScreenCornerTitle`). It stays
/// on the glass, not on the page, so it goes as soon as the page scrolls, and while a tile is open (the picture is gone
/// then too).
struct HomeCornerTitle: View {
    let art: HomeTopArtModel
    let glow: HomeGlowModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let open = glow.isOpen
        ScreenCornerTitle(title: art.art?.title, screenWidth: glow.screenWidth, topInset: glow.contentTopInset)
            .opacity(open ? 0 : 1)
            .animation(TileMotion.openProgress(swiped: glow.isSwipeOpen, reduceMotion: reduceMotion), value: open)
            .modifier(HomeCornerScrollFade(glow: glow))
            .accessibilityHidden(open)
    }
}

/// Gone by the time the page has moved 40 points, as the status bar's own fade comes in. Its own modifier, so a scroll
/// redraws only this.
private struct HomeCornerScrollFade: ViewModifier {
    let glow: HomeGlowModel

    func body(content: Content) -> some View {
        content.opacity(1 - min(1, glow.scrollOffset / 40))
    }
}

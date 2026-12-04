import SwiftUI
import UIKit

/// The name of the title Home's picture is from, bent round the top right corner of the screen between the glass and the
/// battery (`CornerLettering`). Not the left corner: iOS writes "◀ Safari" there, right up to the glass, when another app
/// opened this one, and an app can't know when it does. It stays on the glass, not on the page, so it goes as soon as the
/// page scrolls, and while a tile is open (the picture is gone then too). A screen with square corners has none, nor
/// has one with no room (`HomeCornerSpec`).
struct HomeCornerTitle: View {
    let art: HomeTopArtModel
    let glow: HomeGlowModel

    @State private var radius: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let open = glow.isOpen
        let title = art.art?.title
        ZStack(alignment: .topTrailing) {
            ScreenCornerReader { radius = $0 }
            if let title, radius > 0, let topInset = glow.contentTopInset,
               let spec = HomeCornerSpec(width: glow.screenWidth, topInset: topInset) {
                HomeCornerLetters(title: title, radius: radius, spec: spec)
                    .id(title)
                    .transition(.opacity)
            }
        }
        .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: title)
        .opacity(open ? 0 : 1)
        .animation(TileMotion.openProgress(swiped: glow.isSwipeOpen, reduceMotion: reduceMotion), value: open)
        .modifier(HomeCornerScrollFade(glow: glow))
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title.map { "Picture from \($0)" } ?? "")
        .accessibilityHidden(title == nil || open)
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

/// The letters themselves: worked out once for a title and a screen.
private struct HomeCornerLetters: View {
    let title: String
    let radius: CGFloat
    let spec: HomeCornerSpec

    @State private var outline: Path?

    var body: some View {
        // The outline is measured from the screen's corner, which is this view's.
        (outline ?? Path())
            .offsetBy(dx: spec.room, dy: 0)
            .fill(HomePlastinate.Ink.bone)
            .frame(width: spec.room, height: spec.room)
            .shadow(color: .black.opacity(0.5), radius: 3)
            .onChange(of: [radius, spec.room], initial: true) {
                outline = CornerLettering.path(title, radius: radius, room: spec.room, style: spec.style).map(Path.init)
            }
    }
}

/// The letters' size and room. The size is in points and the same on every phone, so it's the same size to the eye: a
/// bigger phone has room for a longer title, not bigger letters.
nonisolated struct HomeCornerSpec {
    let style: CornerLetteringStyle
    /// How far back along the top the letters may run, from the screen's side: to 10 points from the Dynamic Island (126
    /// wide, in the middle), or short of the widest notch.
    let room: CGFloat

    /// Nil where the letters have no room: on the notched phones with the battery deepest in the corner (the minis, whose
    /// status bar is 50 points tall, and the 11 Pros, 44), and on a small phone with Display Zoom on, which has no straight
    /// edge left beside the corner.
    init?(width: CGFloat, topInset: CGFloat) {
        guard width >= 375, topInset > 44, topInset != 50 else { return nil }
        // The status bar is at least 59 points tall round a Dynamic Island, and at most 50 beside a notch, where the battery
        // sits so far into the corner that the letters go closer to the glass and don't grow.
        let hasIsland = topInset > 50
        style = CornerLetteringStyle(
            edgeGap: hasIsland ? 4.5 : 3,
            capHeight: 4.2,
            swell: hasIsland ? 1.1 : 0,
            swellSpan: 60,
            tracking: 0.8,
            smallestScale: 0.85,
            font: { UIFont.systemFont(ofSize: $0, weight: .bold, width: .expanded) as CTFont }
        )
        room = width / 2 - (hasIsland ? 73 : 117)
    }
}

/// Reports the radius the screen's own corners are cut to, 0 for square ones. UIKit works it out: a view that fills the
/// window, with corners concentric to it, has the display's.
private struct ScreenCornerReader: UIViewRepresentable {
    let onRead: (CGFloat) -> Void

    func makeUIView(context: Context) -> Reader {
        let view = Reader()
        view.isUserInteractionEnabled = false
        view.cornerConfiguration = .corners(radius: .containerConcentric())
        return view
    }

    func updateUIView(_ view: Reader, context: Context) {
        view.onRead = onRead
    }

    final class Reader: UIView {
        var onRead: (CGFloat) -> Void = { _ in }
        private var last: CGFloat = 0

        override func layoutSubviews() {
            super.layoutSubviews()
            let radius = effectiveRadius(corner: .topRight)
            guard radius != last else { return }
            last = radius
            DispatchQueue.main.async { [self] in onRead(radius) }
        }
    }
}

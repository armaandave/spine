import SwiftUI
import UIKit

/// The name of the title Home's picture is from, bent round the top right corner of the screen between the glass and the
/// battery (`CornerLettering`). Not the left corner: iOS writes "◀ Safari" there, right up to the glass, when another app
/// opened this one, and an app can't know when it does. It stays on the glass, not on the page, so it goes as soon as the
/// page scrolls, and while a tile is open (the picture is gone then too). Only on phones with a Dynamic Island: beside a
/// notch the battery sits right in the corner, with no room for letters behind it.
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
            if let title, radius > 0, HomeCornerSpec.hasIsland(topInset: glow.contentTopInset) {
                HomeCornerLetters(title: title, radius: radius, room: HomeCornerSpec.room(width: glow.screenWidth))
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
    let room: CGFloat

    @State private var outline: Path?

    var body: some View {
        // The outline is measured from the screen's corner, which is this view's.
        (outline ?? Path())
            .offsetBy(dx: room, dy: 0)
            .fill(HomePlastinate.Ink.bone)
            .frame(width: room, height: room)
            .shadow(color: .black.opacity(0.5), radius: 3)
            .onChange(of: [radius, room], initial: true) {
                outline = CornerLettering.path(title, radius: radius, room: room, style: HomeCornerSpec.style).map(Path.init)
            }
    }
}

nonisolated enum HomeCornerSpec {
    static let style = CornerLetteringStyle(
        edgeGap: 4.5,
        capHeight: 7,
        swell: 1.8,
        swellSpan: 85,
        tracking: 1.2,
        smallestScale: 0.75,
        font: { UIFont.systemFont(ofSize: $0, weight: .bold, width: .expanded) as CTFont }
    )

    /// How far back along the top the letters may run: up to the Dynamic Island (126 points wide, in the middle), with 10
    /// points between.
    static func room(width: CGFloat) -> CGFloat {
        width / 2 - 73
    }

    /// The status bar is at least 59 points tall round a Dynamic Island, and at most 50 beside a notch.
    static func hasIsland(topInset: CGFloat?) -> Bool {
        (topInset ?? 0) > 50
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

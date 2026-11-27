import SwiftUI

/// The seam: a thin glowing line that is there only while a tile is open. It glides to the edge that tile's posters came
/// from, runs 360 pt long and soft; it fades out as the tile closes (the closed row has no seam: the lines that grow out
/// of the mark hold it together). Idle it breathes.
///
/// The line and its glow are drawn once into a texture (`SeamTexture`), and everything that moves is a transform or an
/// opacity of that texture, so nothing is drawn again as it breathes or glides. The breath is one repeating animation
/// of an opacity: no body runs for it. It lives in a view of its own, so the section's body never reads any of it.
struct HomeSeam: View {
    let state: HomeTilesState
    let contentWidth: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    var body: some View {
        let open = state.open
        let isOpen = open != nil
        let pad = SeamTexture.padding
        // Reduce Motion holds it still.
        let breath = reduceMotion || breathing ? 1 : SeamTexture.lowOpacity
        let breathAnimation: Animation? = reduceMotion
            ? nil : .easeInOut(duration: SeamTexture.breathDuration).repeatForever(autoreverses: true)
        SeamTexture()
            .opacity(breath)
            .animation(breathAnimation, value: breathing)
            .offset(
                x: TileGeometry.seamLeft(open: open?.index, contentWidth: contentWidth) - pad,
                y: TileGeometry.seamOpenTop - pad
            )
            .opacity(isOpen ? TileGeometry.seamOpenOpacity : 0)
            // Takes no room: it is wider than nothing, and the section measures its own width to lay out the row.
            .frame(width: 0, height: 0, alignment: .topLeading)
            .animation(TileMotion.frame(closing: !isOpen, reduceMotion: reduceMotion), value: open)
            .onAppear {
                // Restarted on every appearance: a repeating animation does not survive the view leaving the screen.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { breathing = false }
                DispatchQueue.main.async { breathing = true }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The line: white, brightening over its first stretch and fading out at the bottom, with two white glows round it. Drawn
/// once, with room round it for the glow, into a texture.
private struct SeamTexture: View {
    /// What the texture adds on every side of the line, for the glow.
    static let padding: CGFloat = 14
    /// The breath goes between this and 1, over 3 s each way (6 s round).
    static let lowOpacity: Double = 0.72
    static let breathDuration: Double = 3

    var body: some View {
        Rectangle()
            .fill(LinearGradient(
                stops: [
                    .init(color: .white.opacity(TileGeometry.seamLineStart), location: 0),
                    .init(color: .white.opacity(0.95), location: TileGeometry.seamLineRamp),
                    .init(color: .white.opacity(0.95), location: 0.84),
                    .init(color: .white.opacity(0), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            ))
            .frame(width: TileGeometry.seamWidth, height: TileGeometry.seamOpenHeight)
            .shadow(color: .white.opacity(0.5), radius: 3)
            .shadow(color: .white.opacity(0.28), radius: 8)
            .padding(Self.padding)
            .drawingGroup()
    }
}

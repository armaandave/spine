import SwiftUI

/// The glass rail a post sits on: a faint white fill, a half-point white ring inside its edge and a one-point highlight
/// along its top, radius 20. It is drawn as flat shapes, not as live glass or a blur: the page behind the feed is already
/// the picture's blurred colors, so a live blur would show almost nothing more, and a row that repeats can't afford one.
struct GlassRailSurface: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: HomeFeedSpec.railRadius, style: .continuous)
        shape
            .fill(Color.white.opacity(0.07))
            .overlay { shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5) }
            .overlay { FeedCardTopHighlight().fill(Color.white.opacity(0.10)) }
            .allowsHitTesting(false)
    }
}

/// A rail dims a little and sinks a hair while pressed, like the other glass buttons.
struct GlassRailPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                RoundedRectangle(cornerRadius: HomeFeedSpec.railRadius, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.07 : 0))
                    .allowsHitTesting(false)
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.99 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

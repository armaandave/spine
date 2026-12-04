import SwiftUI

/// Which of a list's buttons is under a finger. The plate is drawn twice, a still copy in the page taking the touches and
/// the one that shows over it, so the press is shared.
@MainActor
@Observable
final class ListActionsPress {
    var like = false
    var comments = false
}

/// A list's likes and comments on the last line of its plate: two small glass circles, each with its count beside it. The
/// bubble opens the comments (`ListCommentsSheet`).
struct ListActionsRow: View {
    let model: PostEngagementModel
    @Bindable var press: ListActionsPress
    let onOpenComments: () -> Void

    private static let ink = Color.white.opacity(0.9)
    private static let rim = StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
    private static let likeHaptic = UIImpactFeedbackGenerator(style: .medium)

    var body: some View {
        let engagement = model.engagement
        let heart = HomeDesign.Palette.heart
        HStack(spacing: 14) {
            button(count: engagement.likeCount, isPressed: $press.like, action: toggleLike) {
                HeartShape()
                    .fill(heart.opacity(engagement.hasLiked ? 1 : 0))
                    .stroke(engagement.hasLiked ? heart : Self.ink, style: Self.rim)
            }
            .accessibilityLabel(engagement.hasLiked ? "Unlike" : "Like")
            .accessibilityValue(engagement.likeCount == 1 ? "1 like" : "\(engagement.likeCount.formatted()) likes")
            .accessibilityIdentifier("list.like")

            button(count: engagement.commentCount, isPressed: $press.comments, action: onOpenComments) {
                CommentBubbleShape()
                    .stroke(Self.ink, style: Self.rim)
            }
            .accessibilityLabel("Comments")
            .accessibilityValue(PostCommentsSection.countText(engagement.commentCount))
            .accessibilityIdentifier("list.comments")

            if let error = model.actionErrorMessage {
                Text(error)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
        }
        .animation(.smooth(duration: 0.25), value: engagement)
        .onChange(of: press.like) { _, pressed in
            if pressed { Self.likeHaptic.prepare() }
        }
    }

    private func button(
        count: Int,
        isPressed: Binding<Bool>,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> some View
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                icon()
                    .frame(width: 15, height: 15)
                    .frame(width: 36, height: 36)
                    .background { ListActionCircle() }
                    .scaleEffect(isPressed.wrappedValue ? 0.9 : 1)
                    .animation(.smooth(duration: 0.2), value: isPressed.wrappedValue)
                Text(count.formatted())
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.8))
                    .contentTransition(.opacity)
            }
            // Easier to hit than it looks.
            .padding(5)
            .contentShape(Rectangle())
            .padding(-5)
        }
        .buttonStyle(ListActionButtonStyle(isPressed: isPressed))
    }

    private func toggleLike() {
        // On the tap itself, so it never waits on the server.
        Self.likeHaptic.impactOccurred(intensity: model.engagement.hasLiked ? 0.6 : 1)
        Task { await model.toggleLike() }
    }
}

/// A circle of clear glass standing a little off the plate: nothing inside it but the plate, a bright rim, and a soft
/// shadow. Drawn, because the system's clear glass still tints what's under it.
private struct ListActionCircle: View {
    var body: some View {
        Circle()
            // Light caught just inside the rim.
            .fill(RadialGradient(
                stops: [
                    .init(color: .white.opacity(0), location: 0.72),
                    .init(color: .white.opacity(0.12), location: 1)
                ],
                center: .center,
                startRadius: 0,
                endRadius: 18
            ))
            // Brightest at the top left, where the light comes from, and again where it leaves at the bottom right.
            .strokeBorder(
                AngularGradient(
                    stops: [
                        .init(color: .white.opacity(0.2), location: 0),
                        .init(color: .white.opacity(0.6), location: 0.125),
                        .init(color: .white.opacity(0.2), location: 0.3),
                        .init(color: .white.opacity(0.2), location: 0.45),
                        .init(color: .white.opacity(0.95), location: 0.66),
                        .init(color: .white.opacity(0.2), location: 0.9),
                        .init(color: .white.opacity(0.2), location: 1)
                    ],
                    center: .center
                ),
                lineWidth: 1
            )
            .background {
                // Only around the circle: the glass itself stays clear.
                Circle()
                    .fill(.black.opacity(0.5))
                    .blur(radius: 5)
                    .offset(y: 4)
                    .overlay { Circle().blendMode(.destinationOut) }
                    .compositingGroup()
            }
    }
}

private struct ListActionButtonStyle: ButtonStyle {
    @Binding var isPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in
                isPressed = pressed
            }
    }
}

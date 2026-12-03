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
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { await model.toggleLike() }
    }
}

/// A circle of glass standing a little off the plate: lit from above, a bright edge on top, a soft shadow under it. Drawn,
/// because the plate is already glass and glass on glass goes flat.
private struct ListActionCircle: View {
    var body: some View {
        Circle()
            .fill(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.07)], startPoint: .top, endPoint: .bottom))
            // Light caught inside the bottom edge.
            .fill(RadialGradient(
                colors: [.white.opacity(0.16), .clear],
                center: UnitPoint(x: 0.5, y: 1.1),
                startRadius: 0,
                endRadius: 20
            ))
            .strokeBorder(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.75), location: 0),
                        .init(color: .white.opacity(0.1), location: 0.5),
                        .init(color: .white.opacity(0.35), location: 1)
                    ],
                    startPoint: UnitPoint(x: 0.3, y: 0),
                    endPoint: UnitPoint(x: 0.7, y: 1)
                ),
                lineWidth: 0.75
            )
            .background {
                Circle()
                    .fill(.black.opacity(0.45))
                    .blur(radius: 5)
                    .offset(y: 4)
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

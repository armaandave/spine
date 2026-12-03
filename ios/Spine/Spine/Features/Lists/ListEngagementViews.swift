import SwiftUI

/// Under a list's plate: the heart and the comment bubble, each a glass circle with its count beside it. The bubble
/// opens the comments over the list (`ListCommentsSheet`), which grow out of it.
struct ListActionsRow: View {
    let model: PostEngagementModel
    /// Ties the bubble to the sheet that grows out of it.
    let zoom: Namespace.ID
    let onOpenComments: () -> Void

    static let commentsZoomID = "list-comments"

    var body: some View {
        HStack(spacing: 18) {
            ListLikeButton(model: model)

            ListActionButton(
                count: model.engagement.commentCount,
                label: "Comments",
                value: PostCommentsSection.countText(model.engagement.commentCount),
                action: onOpenComments
            ) {
                CommentBubbleShape()
                    .stroke(.primary, style: ListActionButtonSpec.rim)
                    .frame(width: 18, height: 18)
            }
            .matchedTransitionSource(id: Self.commentsZoomID, in: zoom)
            .accessibilityIdentifier("list.comments")

            if let error = model.actionErrorMessage {
                Text(error)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        // The first like or comment makes room for its count.
        .animation(.snappy(duration: 0.3), value: model.engagement)
        // The page is always dark; light glass would wash out the white icons.
        .environment(\.colorScheme, .dark)
    }
}

enum ListActionButtonSpec {
    static let side: CGFloat = 42
    /// The heart's and the bubble's outline.
    static let rim = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
}

/// A glass circle with a count beside it; with nothing to count it's only the circle. Tapping the count is tapping the
/// button.
private struct ListActionButton<Icon: View>: View {
    let count: Int
    let label: String
    let value: String
    let action: () -> Void
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                icon
                    .frame(width: ListActionButtonSpec.side, height: ListActionButtonSpec.side)
            }
            .buttonStyle(.plain)
            .contentShape(.circle)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel(label)
            .accessibilityValue(value)

            if count > 0 {
                Button(action: action) {
                    Text(count.formatted())
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.84))
                        .contentTransition(.numericText(value: Double(count)))
                        .padding(.leading, 9)
                        .frame(minHeight: ListActionButtonSpec.side)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .move(edge: .leading)))
                .accessibilityHidden(true)
            }
        }
    }
}

/// Liking fills the heart from its middle, squeezes it and lets it spring back, and throws a few little hearts.
private struct ListLikeButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Counts likes made here, so a list that loads already liked doesn't play it.
    @State private var likes = 0

    let model: PostEngagementModel

    var body: some View {
        let hasLiked = model.engagement.hasLiked
        let heart = HomeDesign.Palette.heart
        ListActionButton(
            count: model.engagement.likeCount,
            label: hasLiked ? "Unlike" : "Like",
            value: model.engagement.likeCount == 1 ? "1 like" : "\(model.engagement.likeCount.formatted()) likes",
            action: toggle
        ) {
            ZStack {
                HeartShape()
                    .stroke(.primary, style: ListActionButtonSpec.rim)
                    .opacity(hasLiked ? 0 : 1)
                HeartShape()
                    .fill(heart)
                    .scaleEffect(hasLiked ? 1 : 0.01)
                    .opacity(hasLiked ? 1 : 0)
                HeartShape()
                    .stroke(heart, style: ListActionButtonSpec.rim)
                    .opacity(hasLiked ? 1 : 0)
            }
            .frame(width: 19, height: 19)
            .keyframeAnimator(initialValue: 1, trigger: likes) { view, scale in
                view.scaleEffect(scale)
            } keyframes: { _ in
                CubicKeyframe(0.62, duration: 0.09)
                SpringKeyframe(1.3, duration: 0.2, spring: .snappy)
                SpringKeyframe(1, duration: 0.4, spring: .bouncy(extraBounce: 0.2))
            }
            // Pink behind the heart rather than tinting the glass: changing the tint rebuilds the glass, and the heart
            // would blink out for a moment.
            .background {
                Circle()
                    .fill(heart.opacity(0.24))
                    .frame(width: ListActionButtonSpec.side, height: ListActionButtonSpec.side)
                    .opacity(hasLiked ? 1 : 0)
            }
            .animation(.snappy(duration: 0.22), value: hasLiked)
        }
        .background(alignment: .leading) {
            if !reduceMotion {
                ListLikeBurst(trigger: likes)
                    .frame(width: ListActionButtonSpec.side, height: ListActionButtonSpec.side)
            }
        }
        .accessibilityIdentifier("list.like")
    }

    private func toggle() {
        guard !model.isChangingLike else { return }
        let isLiking = !model.engagement.hasLiked
        // On the tap itself, so it never waits on the server.
        UIImpactFeedbackGenerator(style: isLiking ? .medium : .light).impactOccurred()
        if isLiking { likes += 1 }
        Task { await model.toggleLike() }
    }
}

/// Little hearts that fly out from behind the glass and fade, once each time `trigger` goes up.
private struct ListLikeBurst: View {
    let trigger: Int

    private struct Heart: Identifiable {
        let id: Int
        /// In degrees, 0 up and clockwise.
        let angle: Double
        let distance: CGFloat
        let side: CGFloat
        let tilt: Double
    }

    private struct Flight {
        var travel: CGFloat = 0
        var scale: CGFloat = 0.2
        var opacity: Double = 0
    }

    private static let hearts = [
        // None to the right, where the count is.
        Heart(id: 0, angle: -8, distance: 42, side: 11, tilt: -10),
        Heart(id: 1, angle: 36, distance: 37, side: 8, tilt: 22),
        Heart(id: 2, angle: 144, distance: 36, side: 8, tilt: -18),
        Heart(id: 3, angle: 190, distance: 39, side: 9, tilt: 12),
        Heart(id: 4, angle: 232, distance: 34, side: 7, tilt: 26),
        Heart(id: 5, angle: 272, distance: 29, side: 8, tilt: -14),
        Heart(id: 6, angle: 314, distance: 38, side: 7, tilt: -24),
    ]

    var body: some View {
        ZStack {
            ForEach(Self.hearts) { heart in
                let radians = heart.angle * .pi / 180
                HeartShape()
                    .fill(HomeDesign.Palette.heart)
                    .frame(width: heart.side, height: heart.side)
                    .rotationEffect(.degrees(heart.tilt))
                    .keyframeAnimator(initialValue: Flight(), trigger: trigger) { view, flight in
                        view
                            .scaleEffect(flight.scale)
                            .opacity(flight.opacity)
                            .offset(
                                x: sin(radians) * heart.distance * flight.travel,
                                y: -cos(radians) * heart.distance * flight.travel
                            )
                    } keyframes: { _ in
                        KeyframeTrack(\.travel) {
                            LinearKeyframe(0.35, duration: 0.1)
                            SpringKeyframe(1, duration: 0.55, spring: .smooth)
                        }
                        KeyframeTrack(\.scale) {
                            LinearKeyframe(0.2, duration: 0.1)
                            SpringKeyframe(1, duration: 0.25, spring: .bouncy)
                            CubicKeyframe(0.5, duration: 0.3)
                        }
                        KeyframeTrack(\.opacity) {
                            LinearKeyframe(0, duration: 0.08)
                            LinearKeyframe(1, duration: 0.06)
                            LinearKeyframe(1, duration: 0.2)
                            LinearKeyframe(0, duration: 0.31)
                        }
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A list's comments, over the list: a long list never has to be scrolled through to reach them. It opens half height
/// to read, with the comment box at the bottom; a list nobody has commented on opens ready to type.
struct ListCommentsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFocused: Bool

    let model: PostEngagementModel
    /// Someone's picture was tapped: the list's page closes this and opens their profile.
    let onOpenProfile: (String) -> Void

    private var isEmpty: Bool {
        model.comments.isEmpty && model.engagement.commentCount == 0
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        PostCommentsSection(model: model, showsCount: false, onOpenProfile: onOpenProfile)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            // A comment just sent springs in.
                            .animation(.bouncy(duration: 0.4), value: model.sentCount)

                        Color.clear
                            .frame(height: 1)
                            .id("post-end")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.sentCount) {
                    PostCommentsSection.scrollToSent(model, with: proxy)
                }
            }
            .overlay {
                if isEmpty {
                    emptyState
                        .transition(.opacity)
                }
            }
            .animation(.smooth(duration: 0.25), value: isEmpty)
            .safeAreaBar(edge: .bottom) {
                PostCommentBar(model: model, isFocused: $isFocused, showsLike: false)
            }
            .navigationTitle("Comments")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) {
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            if isEmpty { isFocused = true }
        }
        .task {
            await model.loadComments()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            CommentBubbleShape()
                .stroke(.white.opacity(0.3), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                .frame(width: 34, height: 34)
            Text("No comments yet")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.56))
        }
        .accessibilityElement(children: .combine)
    }
}

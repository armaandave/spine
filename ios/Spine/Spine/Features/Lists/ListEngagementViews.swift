import SwiftUI

/// A list's likes and comments, small, on the last line of its plate. The bubble opens the comments over the list
/// (`ListCommentsSheet`).
struct ListActionsRow: View {
    let model: PostEngagementModel
    let onOpenComments: () -> Void

    private static let ink = Color.white.opacity(0.72)
    private static let rim = StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)

    var body: some View {
        let engagement = model.engagement
        let heart = HomeDesign.Palette.heart
        HStack(spacing: 14) {
            button(count: engagement.likeCount, action: toggleLike) {
                HeartShape()
                    .fill(heart.opacity(engagement.hasLiked ? 1 : 0))
                    .stroke(engagement.hasLiked ? heart : Self.ink, style: Self.rim)
            }
            .accessibilityLabel(engagement.hasLiked ? "Unlike" : "Like")
            .accessibilityValue(engagement.likeCount == 1 ? "1 like" : "\(engagement.likeCount.formatted()) likes")
            .accessibilityIdentifier("list.like")

            button(count: engagement.commentCount, action: onOpenComments) {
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

    private func button(count: Int, action: @escaping () -> Void, @ViewBuilder icon: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                icon()
                    .frame(width: 15, height: 15)
                Text(count.formatted())
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Self.ink)
                    .contentTransition(.opacity)
            }
            // Easier to hit than it looks.
            .padding(.horizontal, 7)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
            .padding(.horizontal, -7)
            .padding(.vertical, -11)
        }
        .buttonStyle(.plain)
    }

    private func toggleLike() {
        guard !model.isChangingLike else { return }
        // On the tap itself, so it never waits on the server.
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task { await model.toggleLike() }
    }
}

/// A list's comments, over the list: a long list never has to be scrolled through to reach them. It opens half height
/// to read, with the comment box at the bottom; a list nobody has commented on opens as little more than the box, ready
/// to type.
struct ListCommentsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFocused: Bool

    let model: PostEngagementModel
    /// Someone's picture was tapped: the list's page closes this and opens their profile.
    let onOpenProfile: (String) -> Void
    /// Settled as it opens: the first comment sent doesn't resize it.
    @State private var detents: Set<PresentationDetent>

    init(model: PostEngagementModel, onOpenProfile: @escaping (String) -> Void) {
        self.model = model
        self.onOpenProfile = onOpenProfile
        // Without a taller size to go to, the keyboard lifts the small sheet instead of stretching it up the screen.
        _detents = State(initialValue: model.engagement.commentCount == 0 ? [.height(220)] : [.medium, .large])
    }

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
        .presentationDetents(detents)
        .presentationDragIndicator(.visible)
        // One solid color: the system's glass turns opaque as the keyboard lifts the sheet.
        .presentationBackground(Color(white: 0.11))
        .background {
            if isEmpty {
                EarlyKeyboard()
                    .frame(width: 1, height: 1)
                    .accessibilityHidden(true)
            }
        }
        .onAppear {
            if isEmpty { isFocused = true }
        }
        .task {
            await model.loadComments()
        }
    }

    private var emptyState: some View {
        Text("No comments yet")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white.opacity(0.5))
    }
}

/// Raises the keyboard along with the sheet it's in. SwiftUI's own focus waits for the sheet to finish opening; the
/// comment box takes the keyboard over then.
private struct EarlyKeyboard: UIViewRepresentable {
    func makeUIView(context _: Context) -> AutofocusTextField {
        let field = AutofocusTextField()
        field.tintColor = .clear
        return field
    }

    func updateUIView(_: AutofocusTextField, context _: Context) {}
}

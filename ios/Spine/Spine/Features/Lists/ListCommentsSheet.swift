import SwiftUI
import UIKit

/// A list's comments, full screen over the list: a long list never has to be scrolled through to reach them. One swipe
/// down closes it. A list nobody has commented on opens ready to type.
struct ListCommentsSheet: View {
    /// One solid color from the first frame: the system's glass darkens as the sheet settles.
    static let background = Color(white: 0.09)

    @Environment(\.dismiss) private var dismiss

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

                        Color.clear
                            .frame(height: 1)
                            .id("post-end")
                    }
                    .padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.sentCount) {
                    PostCommentsSection.scrollToSent(model, with: proxy)
                }
            }
            .overlay {
                if isEmpty {
                    Text("No comments yet")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.5))
                        .allowsHitTesting(false)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ListCommentBar(model: model, focusesOnOpen: isEmpty)
            }
            .background(Self.background)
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
        .presentationDragIndicator(.visible)
        .presentationBackground(Self.background)
        .task {
            await model.loadComments()
        }
        .onDisappear {
            // Closed before writing anything: the next comment isn't a reply.
            if model.draft.isEmpty {
                model.cancelReply()
            }
            // The list's page shows this too, for its heart.
            model.actionErrorMessage = nil
        }
    }
}

/// The comment box at the bottom, or on top of the keyboard.
private struct ListCommentBar: View {
    @Bindable var model: PostEngagementModel
    let focusesOnOpen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = model.actionErrorMessage {
                Text(error)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.red)
            }

            if let replyingTo = model.replyingTo {
                HStack(spacing: 6) {
                    Text("Replying to \(Text(replyingTo.user.username).bold().foregroundStyle(.white))")
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button {
                        model.cancelReply()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white.opacity(0.7))
                            .frame(width: 32, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel reply")
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.leading, 4)
            }

            CommentTextBox(
                text: $model.draft,
                focusesOnOpen: focusesOnOpen,
                focusRequest: model.replyRequestCount
            )
            .background(alignment: .topLeading) {
                if model.draft.isEmpty {
                    Text(model.replyingTo == nil ? "Add a comment…" : "Add a reply…")
                        .font(.system(size: CommentTextBox.fontSize))
                        .foregroundStyle(.white.opacity(0.4))
                        .padding(.leading, CommentTextBox.insets.left)
                        .padding(.top, CommentTextBox.insets.top)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                sendButton
            }
            .background(.white.opacity(0.1), in: .rect(cornerRadius: 21))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background {
            // Down behind the keyboard too: its glass would show the comments under it.
            ListCommentsSheet.background
                .ignoresSafeArea(.all, edges: .bottom)
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 0.5)
        }
        .sensoryFeedback(.success, trigger: model.sentCount)
    }

    private var sendButton: some View {
        Button {
            Task { await model.send() }
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(model.canSend ? .black : .white.opacity(0.35))
                .frame(width: 32, height: 32)
                .background(.white.opacity(model.canSend ? 1 : 0.1), in: .circle)
                .padding(5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canSend)
        .animation(.smooth(duration: 0.15), value: model.canSend)
        .accessibilityLabel("Send comment")
        .accessibilityIdentifier("list.comment-send")
    }
}

/// The text box itself, growing to five lines and then scrolling. It takes the keyboard on its own once it's in a window:
/// SwiftUI's focus, set as a sheet opens, comes late or not at all.
private struct CommentTextBox: UIViewRepresentable {
    static let fontSize: CGFloat = 16
    /// Room on the right for the send button.
    static let insets = UIEdgeInsets(top: 11, left: 16, bottom: 11, right: 46)
    private static let maxLines: CGFloat = 5

    @Binding var text: String
    let focusesOnOpen: Bool
    /// Changing this value focuses the box again.
    let focusRequest: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, focusRequest: focusRequest)
    }

    func makeUIView(context: Context) -> CommentTextView {
        let view = CommentTextView()
        view.focusesOnOpen = focusesOnOpen
        view.delegate = context.coordinator
        view.font = .systemFont(ofSize: Self.fontSize)
        view.textColor = .white
        view.tintColor = .white
        view.backgroundColor = .clear
        view.keyboardAppearance = .dark
        view.textContainerInset = Self.insets
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.accessibilityLabel = "Comment"
        view.accessibilityIdentifier = "list.comment-field"
        view.text = text
        return view
    }

    func updateUIView(_ view: CommentTextView, context: Context) {
        context.coordinator.text = $text
        if view.text != text {
            view.text = text
        }
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            view.becomeFirstResponder()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: CommentTextView, context _: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width < .infinity else { return nil }
        let height = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let lineHeight = view.font?.lineHeight ?? Self.fontSize
        let maxHeight = ceil(lineHeight * Self.maxLines + Self.insets.top + Self.insets.bottom)
        view.isScrollEnabled = height > maxHeight
        return CGSize(width: width, height: min(height, maxHeight))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        var focusRequest: Int

        init(text: Binding<String>, focusRequest: Int) {
            self.text = text
            self.focusRequest = focusRequest
        }

        func textViewDidChange(_ view: UITextView) {
            text.wrappedValue = view.text
        }
    }
}

private final class CommentTextView: UITextView {
    var focusesOnOpen = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, focusesOnOpen else { return }
        focusesOnOpen = false
        // One main-queue hop, so the window has finished attaching.
        DispatchQueue.main.async { [weak self] in
            self?.becomeFirstResponder()
        }
    }
}

import SwiftUI

/// What they can answer: up to three glass capsules in one centred row, exactly as Ask Spine's prompts are. They fade in one
/// after another once his line is said. When three don't fit side by side the first two show, and when two don't, the first.
struct GuideReplies: View {
    let replies: [GuideReply]
    var onReply: (GuideReply) -> Void

    private static let spacing: CGFloat = 8

    /// What the shown set is, so a new set replaces the old one as a whole.
    private var signature: String {
        replies.map(\.text).joined(separator: "|")
    }

    var body: some View {
        ZStack {
            if !replies.isEmpty {
                ViewThatFits(in: .horizontal) {
                    row(3)
                    row(2)
                    row(1)
                }
                .id(signature)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.2), value: signature)
    }

    /// The first `count` answers side by side.
    private func row(_ count: Int) -> some View {
        HStack(spacing: Self.spacing) {
            ForEach(Array(replies.prefix(count).enumerated()), id: \.offset) { index, reply in
                GuideReplyButton(text: reply.text, index: index) { onReply(reply) }
            }
        }
    }
}

/// One answer: a glass capsule on the button itself, as Ask Spine's prompts are. It fades in a moment after the one before it.
private struct GuideReplyButton: View {
    let text: String
    let index: Int
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 40)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .opacity(arrived ? 1 : 0)
        .onAppear {
            withAnimation(.easeOut(duration: 0.25).delay(reduceMotion ? 0 : Double(index) * 0.05)) { arrived = true }
        }
    }
}

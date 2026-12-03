import SwiftUI

/// The things he offers you to say, under his line: up to three quiet glass pills that arrive together. On an older page
/// the replies are gone and one small way back down takes their place.
struct GuideRepliesRow: View {
    let replies: [GuideReply]
    /// This is an older page: show the way back down instead.
    let showsLatest: Bool
    var onReply: (GuideReply) -> Void
    var onLatest: () -> Void

    /// What the shown set is, so a new set replaces the old one as a whole.
    private var signature: String {
        showsLatest ? "latest" : replies.map(\.text).joined(separator: "|")
    }

    var body: some View {
        ZStack {
            if showsLatest {
                GuidePill(text: "latest", systemImage: "chevron.down", index: 0, action: onLatest)
                    .id(signature)
                    .transition(.opacity)
            } else if !replies.isEmpty {
                row
                    .id(signature)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .animation(.easeOut(duration: 0.2), value: signature)
    }

    private var row: some View {
        ViewThatFits(in: .horizontal) {
            pills.padding(.horizontal, 16)
            GuideScrollingPills { pills }
        }
    }

    private var pills: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(Array(replies.enumerated()), id: \.offset) { index, reply in
                    GuidePill(text: reply.text, systemImage: nil, index: index) { onReply(reply) }
                }
            }
        }
    }
}

/// Replies too long to sit side by side in one row: they scroll sideways, and the edge that has more behind it fades out
/// instead of cutting a pill in half.
private struct GuideScrollingPills<Content: View>: View {
    @ViewBuilder var content: Content

    @State private var hiddenBefore = false
    @State private var hiddenAfter = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            content.padding(.horizontal, 16)
        }
        .onScrollGeometryChange(for: [Bool].self) { geometry in
            let offset = geometry.contentOffset.x + geometry.contentInsets.leading
            return [offset > 1, offset + geometry.containerSize.width < geometry.contentSize.width - 1]
        } action: { _, edges in
            hiddenBefore = edges[0]
            hiddenAfter = edges[1]
        }
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [hiddenBefore ? .clear : .black, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 28)
                Rectangle()
                LinearGradient(colors: [.black, hiddenAfter ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 44)
            }
        }
        .animation(.easeOut(duration: 0.15), value: hiddenBefore)
        .animation(.easeOut(duration: 0.15), value: hiddenAfter)
    }
}

/// One quiet reply: a slim Liquid Glass capsule. It rises in a moment after the one before it.
private struct GuidePill: View {
    let text: String
    let systemImage: String?
    let index: Int
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .bold))
                }
                Text(text)
                    .lineLimit(1)
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .frame(height: 34)
        }
        .buttonStyle(.plain)
        .contentShape(.capsule)
        .glassEffect(.regular.interactive(), in: .capsule)
        .opacity(arrived ? 1 : 0)
        .offset(y: arrived || reduceMotion ? 0 : 8)
        .onAppear {
            withAnimation(.smooth(duration: 0.35).delay(reduceMotion ? 0 : Double(index) * 0.06)) { arrived = true }
        }
    }
}

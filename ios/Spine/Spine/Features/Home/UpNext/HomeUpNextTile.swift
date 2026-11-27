import SwiftUI

/// Home's Up next, under the closed row: one slim glass capsule, 52 pt tall and fully rounded, with no art inside. "Up
/// next ›" over how many are coming up on the left, and the next posters, soonest first, on the right. Its left edge is a
/// little right of the cord and its words start where Friends' and the posts' do. The whole capsule opens the Up next
/// page. It shows only once something is coming up.
struct HomeUpNextBlock: View {
    let model: HomeUpNextModel
    // A closure the page rebuilds every time it runs: it says nothing new (`StableInput`).
    @StableInput var onOpen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var taps = 0

    var body: some View {
        let items = model.items
        Group {
            if !items.isEmpty {
                Button {
                    taps += 1
                    onOpen()
                } label: {
                    UpNextCapsuleFace(items: items)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityLabel("Up next")
                .accessibilityValue(UpNextPresentation.tileValue(items, today: Date()))
                .accessibilityHint("Shows what's coming up")
                .accessibilityIdentifier("home.upNext")
                .padding(.leading, UpNextCapsuleSpec.left)
                .padding(.trailing, HomeDesign.Metric.pageMargin)
                .padding(.top, HomeSectionSpec.rowToNext)
                .transition(.opacity)
            } else if model.holdsPlace {
                // Its place while the first read is on its way: the capsule with its heading and quiet posters.
                UpNextCapsuleFace(items: [])
                    .glassEffect(.regular, in: .capsule)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Loading Up next")
                    .padding(.leading, UpNextCapsuleSpec.left)
                    .padding(.trailing, HomeDesign.Metric.pageMargin)
                    .padding(.top, HomeSectionSpec.rowToNext)
                    .transition(.opacity)
            }
        }
        .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: items.isEmpty)
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        // Dark glass whatever the phone is set to.
        .environment(\.colorScheme, .dark)
    }
}

/// The numbers of the capsule, from the Home board's F1.
private enum UpNextCapsuleSpec {
    static let height = HomeSectionSpec.upNextHeight
    /// 10 pt right of the cord.
    static let left = HomeSectionSpec.cordX + HomeSectionSpec.capsuleFromCord
    /// The words start where Friends' do.
    static let textInset = HomeSectionSpec.contentLeft - left
    static let posterRightInset: CGFloat = 12
    static let maxPosters = 3
    static let poster = CGSize(width: 28, height: 42)
    static let posterGap: CGFloat = 6
    static let radius: CGFloat = 5
}

private struct UpNextCapsuleFace: View {
    let items: [UpNextItem]

    var body: some View {
        let shown = Array(items.prefix(UpNextCapsuleSpec.maxPosters))
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text("Up next")
                        .font(.system(size: 16, weight: .heavy))
                        .tracking(-0.3)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .heavy))
                }
                .foregroundStyle(.white)
                Text(UpNextPresentation.countLine(items.count))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
                    .opacity(items.isEmpty ? 0 : 1)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: UpNextCapsuleSpec.posterGap) {
                if items.isEmpty {
                    ForEach(0 ..< UpNextCapsuleSpec.maxPosters, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: UpNextCapsuleSpec.radius, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                            .frame(width: UpNextCapsuleSpec.poster.width, height: UpNextCapsuleSpec.poster.height)
                    }
                } else {
                    ForEach(shown) { item in
                        UpNextCapsulePoster(item: item)
                    }
                }
            }
            .fixedSize()
        }
        .padding(.leading, UpNextCapsuleSpec.textInset)
        .padding(.trailing, UpNextCapsuleSpec.posterRightInset)
        .frame(maxWidth: .infinity)
        .frame(height: UpNextCapsuleSpec.height)
        .contentShape(Capsule())
        .dynamicTypeSize(...HomeDesign.Text.maxCategory)
    }
}

/// One small poster of the capsule, whole, with a half-point white ring.
private struct UpNextCapsulePoster: View {
    let item: UpNextItem

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: UpNextCapsuleSpec.radius, style: .continuous)
        let size = UpNextCapsuleSpec.poster
        SpineAsyncImage(
            url: URL(string: item.media.displayPosterURL ?? ""),
            thumbnailSize: size
        ) { phase in
            if case let .success(image) = phase {
                image
                    .resizable()
                    .scaledToFill()
            } else {
                TileStyle.artBase
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.35), radius: 5, y: 4)
        .accessibilityHidden(true)
    }
}

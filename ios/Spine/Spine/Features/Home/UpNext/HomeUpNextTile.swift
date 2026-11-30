import SwiftUI

/// Home's Up next, under the closed row: one small glass plate (the app's glass, radius 20, no art inside) with "Up next ›"
/// and under it the next posters, soonest first, and nothing else. It hangs off the cord like a post's rail: its left edge
/// where the rails' is, with a branch of two or three hairlines from the cord to it. Its words start where Friends' do.
/// The whole plate opens the Up next page. It shows only once something is coming up.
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
                    UpNextPlateFace(items: items)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: UpNextPlateSpec.radius))
                .accessibilityLabel("Up next")
                .accessibilityValue(UpNextPresentation.tileValue(items, today: Date()))
                .accessibilityHint("Shows what's coming up")
                .accessibilityIdentifier("home.upNext")
                .padding(.leading, UpNextPlateSpec.left)
                .padding(.trailing, HomeDesign.Metric.pageMargin)
                .background(alignment: .topLeading) { UpNextBranch() }
                .padding(.top, HomeSectionSpec.rowToNext)
                .transition(.opacity)
            } else if model.holdsPlace {
                // Its place while the first read is on its way: the plate with its heading and quiet posters.
                UpNextPlateFace(items: [])
                    .glassEffect(.regular, in: .rect(cornerRadius: UpNextPlateSpec.radius))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Loading Up next")
                    .padding(.leading, UpNextPlateSpec.left)
                    .padding(.trailing, HomeDesign.Metric.pageMargin)
                    .background(alignment: .topLeading) { UpNextBranch() }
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

/// The numbers of the plate, from the round 5 board's "Glass plate" at 60 % of its size, with only its heading and
/// posters left.
private enum UpNextPlateSpec {
    static let height = HomeSectionSpec.upNextHeight
    static let radius: CGFloat = 20
    /// Where the posts' rails start, 16 pt right of the cord.
    static let left = HomeFeedSpec.railLeft
    /// The words start where Friends' do.
    static let textInset = HomeSectionSpec.contentLeft - left
    static let verticalPadding: CGFloat = 10
    static let headingSize: CGFloat = 18
    static let chevronSize: CGFloat = 11
    static let headingHeight: CGFloat = 20
    static let headingToPosters: CGFloat = 6
    static let maxPosters = 5
    /// As tall as the posters and the dates under them were.
    static let poster = CGSize(width: 36, height: 54)
    static let posterGap: CGFloat = 12
    static let radiusPoster: CGFloat = 4
    /// The branch's landings spread as a rail's do: it is only 14 pt from the cord.
    static let branchSpread: CGFloat = 30
}

/// The plate's branch: two or three hairlines from the cord to the plate's left edge at its middle, drawn as a post's
/// are (`FeedBranch`), always the same ones. The cord itself runs past behind it (`HomeTopLines`).
private struct UpNextBranch: View {
    var body: some View {
        let branch = FeedBranch.lines(
            id: 0, title: "Up next", centerY: UpNextPlateSpec.height / 2, posterHeight: UpNextPlateSpec.branchSpread,
            startX: FeedBranch.startX, endX: UpNextPlateSpec.left
        )
        Canvas { context, _ in
            for line in branch {
                context.stroke(line.path, with: .color(HomePlastinate.Ink.ivory.opacity(line.opacity)), lineWidth: line.width)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct UpNextPlateFace: View {
    let items: [UpNextItem]

    var body: some View {
        let shown = Array(items.prefix(UpNextPlateSpec.maxPosters))
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("Up next")
                    .font(HomePlastinate.Display.font(size: UpNextPlateSpec.headingSize, weight: 800))
                    .tracking(-0.3)
                Image(systemName: "chevron.right")
                    .font(.system(size: UpNextPlateSpec.chevronSize, weight: .heavy))
            }
            .foregroundStyle(HomePlastinate.Ink.bone)
            .lineLimit(1)
            .frame(height: UpNextPlateSpec.headingHeight)

            HStack(alignment: .top, spacing: UpNextPlateSpec.posterGap) {
                if items.isEmpty {
                    ForEach(0 ..< UpNextPlateSpec.maxPosters, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: UpNextPlateSpec.radiusPoster, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                            .frame(width: UpNextPlateSpec.poster.width, height: UpNextPlateSpec.poster.height)
                    }
                } else {
                    ForEach(shown) { item in
                        UpNextPlatePoster(item: item)
                    }
                }
            }
            .padding(.top, UpNextPlateSpec.headingToPosters)
        }
        .padding(.leading, UpNextPlateSpec.textInset)
        .padding(.vertical, UpNextPlateSpec.verticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: UpNextPlateSpec.height, alignment: .top)
        .contentShape(RoundedRectangle(cornerRadius: UpNextPlateSpec.radius, style: .continuous))
        .dynamicTypeSize(...HomeDesign.Text.maxCategory)
    }
}

/// One small poster of the plate, whole, with a half-point white ring.
private struct UpNextPlatePoster: View {
    let item: UpNextItem

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: UpNextPlateSpec.radiusPoster, style: .continuous)
        let size = UpNextPlateSpec.poster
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
        .accessibilityHidden(true)
    }
}

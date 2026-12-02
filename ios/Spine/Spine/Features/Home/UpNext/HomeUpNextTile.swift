import SwiftUI

/// Home's Up next, under the closed row: one slim glass plate (the app's glass, radius 20) holding the next posters,
/// soonest first, with "UP NEXT ›" in small white caps in its bottom-right corner. The plate hangs off the cord like a post's
/// rail: its left edge where the rails' is, with a branch of two or three hairlines from the cord to its middle. The
/// posters start where Friends' words do. The whole plate is one button that opens the Up next page. It shows only once
/// something is coming up.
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
                    UpNextPlateFace(items: items, interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Up next")
                .accessibilityValue(UpNextPresentation.tileValue(items, today: Date()))
                .accessibilityHint("Shows what's coming up")
                .accessibilityIdentifier("home.upNext")
                .padding(.leading, UpNextPlateSpec.left)
                .padding(.trailing, HomeDesign.Metric.pageMargin + UpNextPlateSpec.trim(count: items.count))
                .background(alignment: .topLeading) { UpNextBranch() }
                .padding(.top, HomeSectionSpec.rowToNext)
                .transition(.opacity)
            } else if model.holdsPlace {
                // Its place while the first read is on its way: the plate with quiet posters.
                UpNextPlateFace(items: [])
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

/// The numbers of the plate: the round 6 board's slim plate of posters, with its words moved into its corner.
private enum UpNextPlateSpec {
    static let plateHeight = HomeSectionSpec.upNextHeight
    static let radius: CGFloat = 20
    /// Where the posts' rails start, 16 pt right of the cord.
    static let left = HomeFeedSpec.railLeft
    /// The posters start where Friends' words do.
    static let textInset = HomeSectionSpec.contentLeft - left
    static let maxPosters = 5
    /// As tall as the posters and the dates under them were.
    static let poster = CGSize(width: 36, height: 54)
    static let posterGap: CGFloat = 12
    /// The plate is full width with all five posters, and one poster's room narrower for each one it doesn't have, so
    /// "Up next ›" keeps the same distance from the last poster.
    static func trim(count: Int) -> CGFloat {
        CGFloat(maxPosters - min(max(count, 1), maxPosters)) * (poster.width + posterGap)
    }
    static let radiusPoster: CGFloat = 4
    /// "UP NEXT ›" sits this far in from the plate's right edge, its foot level with the posters' feet.
    static let labelRightInset: CGFloat = 14
    static let labelBottomInset = (plateHeight - poster.height) / 2
    static let labelChevronSize: CGFloat = 11
    static let labelChevronGap: CGFloat = 3
    /// The branch's landings spread as a rail's do: it is only 14 pt from the cord.
    static let branchSpread: CGFloat = 30
    /// The branch lands on the plate's middle.
    static let branchY = plateHeight / 2
}

/// The plate's branch: two or three hairlines from the cord to the plate's left edge at its middle, drawn as a post's
/// are (`FeedBranch`), always the same ones. The cord itself runs past behind it (`HomeTopLines`).
private struct UpNextBranch: View {
    var body: some View {
        let branch = FeedBranch.lines(
            id: 0, title: "Up next", centerY: UpNextPlateSpec.branchY, posterHeight: UpNextPlateSpec.branchSpread,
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

/// The glass plate with the posters and, in its bottom-right corner, "UP NEXT ›" in the closed row's small caps, white.
/// `interactive` lights the glass where it is pressed (the loaded plate, which is a button); the placeholder's stays
/// still.
private struct UpNextPlateFace: View {
    let items: [UpNextItem]
    var interactive = false

    var body: some View {
        let shown = Array(items.prefix(UpNextPlateSpec.maxPosters))
        HStack(spacing: UpNextPlateSpec.posterGap) {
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
        .padding(.leading, UpNextPlateSpec.textInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: UpNextPlateSpec.plateHeight)
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: UpNextPlateSpec.labelChevronGap) {
                Text("Up next")
                    .font(HomePlastinate.Text.label)
                Image(systemName: "chevron.right")
                    .font(.system(size: UpNextPlateSpec.labelChevronSize, weight: .bold))
            }
            .foregroundStyle(HomePlastinate.Ink.bone)
            .lineLimit(1)
            .padding(.trailing, UpNextPlateSpec.labelRightInset)
            .padding(.bottom, UpNextPlateSpec.labelBottomInset)
        }
        .contentShape(RoundedRectangle(cornerRadius: UpNextPlateSpec.radius, style: .continuous))
        .glassEffect(interactive ? .regular.interactive() : .regular, in: .rect(cornerRadius: UpNextPlateSpec.radius))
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

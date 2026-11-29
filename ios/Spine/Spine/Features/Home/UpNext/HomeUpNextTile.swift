import SwiftUI

/// Home's Up next, under the closed row: one small glass plate (the app's glass, radius 20, no art inside). A heading row
/// ("Up next ›" and, at the right, how many are coming up in small caps), and under it the next posters, soonest first,
/// each with its date and its episode under it. Its left edge is a little right of the cord and its words start where
/// Friends' and the posts' do. The whole plate opens the Up next page. It shows only once something is coming up.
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

/// The numbers of the plate, from the round 5 board's "Glass plate" at 60 % of its size.
private enum UpNextPlateSpec {
    static let height = HomeSectionSpec.upNextHeight
    static let radius: CGFloat = 20
    /// 10 pt right of the cord.
    static let left = HomeSectionSpec.cordX + HomeSectionSpec.capsuleFromCord
    /// The words start where Friends' do.
    static let textInset = HomeSectionSpec.contentLeft - left
    static let verticalPadding: CGFloat = 10
    static let headingHeight: CGFloat = 16
    static let headingToPosters: CGFloat = 6
    /// The count's right edge is this far from the plate's right edge.
    static let countInset: CGFloat = 16
    static let maxPosters = 5
    static let poster = CGSize(width: 28, height: 42)
    static let posterGap: CGFloat = 14
    static let radiusPoster: CGFloat = 3
    static let posterToDate: CGFloat = 2
    static let dateLine: CGFloat = 11
    static let codeLine: CGFloat = 9
}

private struct UpNextPlateFace: View {
    let items: [UpNextItem]

    var body: some View {
        let shown = Array(items.prefix(UpNextPlateSpec.maxPosters))
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 3) {
                    Text("Up next")
                        .font(HomePlastinate.Display.font(size: 15, weight: 800))
                        .tracking(-0.3)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .heavy))
                }
                .foregroundStyle(HomePlastinate.Ink.bone)
                Spacer(minLength: 8)
                Text(UpNextPresentation.countLine(items.count).uppercased())
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(9 * 0.1)
                    .foregroundStyle(HomePlastinate.Ink.ink2)
                    .opacity(items.isEmpty ? 0 : 1)
                    .padding(.trailing, UpNextPlateSpec.countInset)
            }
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
                        VStack(spacing: 0) {
                            UpNextPlatePoster(item: item)
                            Text(UpNextPresentation.shortDate(item.airing.airDate))
                                .font(.system(size: 9.5, weight: .bold))
                                .monospacedDigit()
                                .foregroundStyle(HomePlastinate.Ink.bone)
                                .frame(height: UpNextPlateSpec.dateLine)
                                .padding(.top, UpNextPlateSpec.posterToDate)
                            Text(UpNextPresentation.episodeCode(for: item).uppercased())
                                .font(.system(size: 8, weight: .semibold))
                                .tracking(8 * 0.08)
                                .monospacedDigit()
                                .foregroundStyle(HomePlastinate.Ink.ink2)
                                .frame(height: UpNextPlateSpec.codeLine)
                        }
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: UpNextPlateSpec.poster.width)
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

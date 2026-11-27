import SwiftUI

/// Home's Up next block, under the closed row: an open block, no tile and no box. "Up next ›" in the display type at the
/// content's left (the cord runs to its left), the count in small caps at the right margin, and the next three posters
/// soonest first, each with its date and its episode under it. One tap anywhere on it opens the Up next page. It shows
/// only once something is coming up.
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
                    UpNextBlockFace(items: items)
                }
                .buttonStyle(UpNextPressStyle())
                .accessibilityLabel("Up next")
                .accessibilityValue(UpNextPresentation.tileValue(items, today: Date()))
                .accessibilityHint("Shows what's coming up")
                .accessibilityIdentifier("home.upNext")
                .padding(.top, HomeSectionSpec.rowToUpNext)
                .transition(.opacity)
            } else if model.holdsPlace {
                // Its place while the first read is on its way: its heading and three quiet posters.
                UpNextBlockFace(items: [])
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Loading Up next")
                    .padding(.top, HomeSectionSpec.rowToUpNext)
                    .transition(.opacity)
            }
        }
        .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: items.isEmpty)
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
    }
}

/// The numbers of the block, from the design.
private enum UpNextBlockSpec {
    static let height = HomeSectionSpec.upNextHeight
    static let maxPosters = 3
    static let poster = CGSize(width: 64, height: 96)
    static let posterStep: CGFloat = 96
    static let posterTop: CGFloat = 56
    static let dateTop: CGFloat = 160
    static let codeTop: CGFloat = 176
    static let countTop: CGFloat = 14
    static let radius: CGFloat = 4
}

private struct UpNextBlockFace: View {
    let items: [UpNextItem]

    var body: some View {
        let shown = Array(items.prefix(UpNextBlockSpec.maxPosters))
        ZStack(alignment: .topLeading) {
            HStack(spacing: 5) {
                Text("Up next")
                    .font(HomePlastinate.Display.font(size: HomePlastinate.Text.sectionSize))
                    .tracking(HomePlastinate.Text.sectionTracking)
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .heavy))
                    .padding(.top, 3)
            }
            .foregroundStyle(HomePlastinate.Ink.bone)
            .frame(height: HomePlastinate.Text.sectionLine)
            .padding(.leading, HomeSectionSpec.contentLeft)

            Text(UpNextPresentation.countLine(items.count).uppercased())
                .font(HomePlastinate.Text.caps)
                .tracking(HomePlastinate.Text.capsTracking)
                .foregroundStyle(HomePlastinate.Ink.ink2)
                .opacity(items.isEmpty ? 0 : 1)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, HomeDesign.Metric.pageMargin)
                .padding(.top, UpNextBlockSpec.countTop)

            ForEach(0 ..< UpNextBlockSpec.maxPosters, id: \.self) { index in
                let x = HomeSectionSpec.contentLeft + CGFloat(index) * UpNextBlockSpec.posterStep
                if index < shown.count {
                    let item = shown[index]
                    UpNextBlockPoster(item: item)
                        .offset(x: x, y: UpNextBlockSpec.posterTop)
                    Text(UpNextPresentation.shortDate(item.airing.airDate))
                        .font(.system(size: 12, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(HomePlastinate.Ink.bone)
                        .lineLimit(1)
                        .frame(width: UpNextBlockSpec.poster.width, height: 16)
                        .offset(x: x, y: UpNextBlockSpec.dateTop)
                    Text(UpNextPresentation.episodeCode(for: item).uppercased())
                        .font(.system(size: 10.5, weight: .semibold))
                        .tracking(10.5 * 0.08)
                        .monospacedDigit()
                        .foregroundStyle(HomePlastinate.Ink.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: UpNextBlockSpec.poster.width, height: 14)
                        .offset(x: x, y: UpNextBlockSpec.codeTop)
                } else if items.isEmpty {
                    RoundedRectangle(cornerRadius: UpNextBlockSpec.radius, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                        .frame(width: UpNextBlockSpec.poster.width, height: UpNextBlockSpec.poster.height)
                        .offset(x: x, y: UpNextBlockSpec.posterTop)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: UpNextBlockSpec.height, alignment: .top)
        .contentShape(Rectangle())
        .dynamicTypeSize(...HomeDesign.Text.maxCategory)
    }
}

/// One poster of the block: whole, a half-point ring and a soft shadow, as the closed row's.
private struct UpNextBlockPoster: View {
    let item: UpNextItem

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: UpNextBlockSpec.radius, style: .continuous)
        let size = UpNextBlockSpec.poster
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
        .overlay { shape.strokeBorder(HomePlastinate.Ink.ring, lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.4), radius: 7, y: 6)
        .accessibilityHidden(true)
    }
}

/// Dims a little while pressed; the push is the rest of the feedback.
private struct UpNextPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed && !reduceMotion ? 0.7 : 1)
            .animation(.easeOut(duration: 0.18), value: configuration.isPressed)
    }
}

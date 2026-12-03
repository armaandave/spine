import SketchedSpine
import SwiftUI

/// The posters he offers to choose between, one on each arm, each with the one short line that tells it from the others.
/// Tapping a poster is the answer: the others let go of theirs and that one slides to the middle and stays in his grip,
/// a little smaller. On a page that is no longer the newest, a tap opens the title instead.
struct GuideChoiceView: View {
    let choices: [GuideChoice]
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open
    /// The poster tapped on this page, so the others let go at once, before the stage says which was picked.
    @State private var tapped: Int?
    /// The line under a poster grows with the text size, so the rows are laid out with it.
    @ScaledMetric(relativeTo: .footnote) private var lineHeight: CGFloat = 16

    var body: some View {
        let plan = GuideChoicePlan.make(count: choices.count, area: context.area, lineHeight: lineHeight)
        let lines = GuideHeldCards.choiceLines(for: choices)
        let picked = context.picked ?? tapped
        VStack(spacing: GuideChoicePlan.rowGap) {
            ForEach(plan.rows, id: \.lowerBound) { row in
                HStack(alignment: .top, spacing: GuideChoicePlan.gap) {
                    ForEach(row, id: \.self) { index in
                        let choice = choices[index]
                        GuideChoicePoster(
                            choice: choice,
                            line: lines[index],
                            width: plan.posterWidth,
                            holdID: "\(context.turnID)-choice-\(choice.pick)",
                            guide: context.guide,
                            fate: .make(choice.pick, picked: picked),
                            slide: picked == choice.pick ? plan.slide(of: index, width: context.area.width) : .zero,
                            isCurrent: context.isCurrent
                        ) { select(choice) }
                    }
                }
            }
        }
        .frame(width: context.area.width, height: context.area.height, alignment: .bottom)
        .sensoryFeedback(.impact(weight: .light), trigger: tapped)
    }

    /// The newest page takes the pick; an older one opens the title.
    private func select(_ choice: GuideChoice) {
        guard context.picked == nil, tapped == nil else { return }
        if context.isCurrent {
            tapped = choice.pick
            context.onPick(choice)
        } else {
            open(.title(choice.media.ref))
        }
    }
}

/// What has become of a poster he offered.
nonisolated enum GuideChoiceFate: Equatable {
    /// Nothing has been picked yet.
    case offered
    /// This is the one that was picked: it stays in his grip, in the middle.
    case picked
    /// Another was picked: he lets go of this one.
    case letGo

    static func make(_ pick: Int, picked: Int?) -> GuideChoiceFate {
        guard let picked else { return .offered }
        return pick == picked ? .picked : .letGo
    }
}

/// One poster he offers: the poster as Home's closed row draws it, and its line under it, on its own strand.
private struct GuideChoicePoster: View {
    let choice: GuideChoice
    let line: String
    let width: CGFloat
    let holdID: String
    let guide: Guide
    let fate: GuideChoiceFate
    /// How far the picked poster hangs from where it was offered.
    let slide: CGSize
    let isCurrent: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GuideHeld(guide: guide, id: holdID) {
            Button(action: action) {
                VStack(spacing: GuideChoicePlan.lineGap) {
                    GuideHangingPoster(media: choice.media, width: width)
                    Text(line)
                        .font(HomePlastinate.Text.label)
                        .foregroundStyle(HomePlastinate.Ink.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .dynamicTypeSize(...HomeDesign.Text.maxCategory)
                        .frame(width: width)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The strand holds the poster's top edge, so the picked one draws in a little from there.
            .scaleEffect(fate == .picked ? 0.9 : fate == .letGo ? 0.92 : 1, anchor: .top)
            .offset(y: fate == .letGo ? 12 : 0)
            .opacity(fate == .letGo ? 0 : 1)
            .animation(HomeDesign.Motion.transform(reduceMotion: reduceMotion), value: fate)
        }
        .guideHold(holdID, isHeld: fate != .letGo)
        // After the hold, so his hands are told the new place and take the poster there. It is not animated: the place
        // changes at once and his hands carry the poster to it.
        .offset(slide)
        .allowsHitTesting(fate == .offered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(choice.media.displayTitle), \(line)")
        .accessibilityHint(fate != .offered ? "" : isCurrent ? "Picks this one" : "Opens the title")
        .accessibilityAddTraits(.isButton)
        .accessibilityHidden(fate == .letGo)
        .accessibilityAction { action() }
    }
}

import SketchedSpine
import SwiftUI

/// The posters he offers to choose between, one on each arm, each with the one short line that tells it from the others.
/// Tapping a poster is the answer: the others let go of theirs and that one slides to the middle and stays in his grip,
/// a little smaller. When the card that answers arrives, that poster is carried to the card's poster place, at the size the
/// card draws it, and its line fades (`GuideOfferContext.handoff`). On a page that is no longer the newest, a tap opens
/// the title instead.
struct GuideChoiceView: View {
    let choices: [GuideChoice]
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open
    /// The poster tapped on this page, so the others let go at once, before the stage says which was picked.
    @State private var tapped: Int?

    var body: some View {
        let plan = GuideChoicePlan.make(count: choices.count, area: context.area)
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
                            handoff: picked == choice.pick ? context.handoff : nil,
                            handoffPale: context.handoffPale,
                            landed: picked == choice.pick && context.landed,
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
    /// Where the card's poster is, in the stage's space, once the picked poster is on its way to it.
    let handoff: CGRect?
    /// The card it is going to is pale, so the poster goes pale on the way.
    let handoffPale: Bool
    /// It has landed: the card's own poster is on it, so he lets go of it, and its strand is drawn back up into him.
    let landed: Bool
    let isCurrent: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the poster stands in the stage when it hangs where it was offered, measured outside what moves it.
    @State private var natural: CGRect?

    /// The picked poster is on its way to the card's.
    private var isHanding: Bool { fate == .picked && handoff != nil }

    /// How far the poster hangs from where it was offered: to the middle of the room, and, once the card has said where its
    /// poster is, to that: its top centre, which is where the strand holds it, lands on the card poster's top centre.
    private var travel: CGSize {
        guard fate == .picked else { return slide }
        guard let handoff, let natural else { return slide }
        return CGSize(width: handoff.midX - natural.midX, height: handoff.minY - natural.minY)
    }

    /// The picked poster draws in a little from its strand, and, on its way to the card, at the size the card draws it.
    private var scale: CGFloat {
        switch fate {
        case .offered: 1
        case .letGo: 0.92
        case .picked:
            if let handoff, handoff.width > 0, width > 0 { handoff.width / width } else { 0.9 }
        }
    }

    var body: some View {
        GuideHeld(guide: guide, id: holdID) {
            Button(action: action) {
                VStack(spacing: GuideChoicePlan.lineGap) {
                    GuideHangingPoster(media: choice.media, width: width)
                        .modifier(HandoffPallor(isOn: isHanding && handoffPale, reduceMotion: reduceMotion))
                    Text(line)
                        .font(HomePlastinate.Text.label)
                        .foregroundStyle(HomePlastinate.Ink.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .dynamicTypeSize(...HomeDesign.Text.maxCategory)
                        .frame(width: width, height: GuideChoicePlan.lineHeight)
                        .opacity(isHanding ? 0 : 1)
                        .animation(.easeOut(duration: 0.15), value: isHanding)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(GuideHeldButtonStyle())
            // The strand holds the poster's top edge, so the picked one draws in a little from there.
            .scaleEffect(scale, anchor: .top)
            .offset(y: fate == .letGo ? 12 : 0)
            .opacity(fate == .letGo ? 0 : 1)
            .animation(HomeDesign.Motion.transform(reduceMotion: reduceMotion), value: fate)
            // Carried on the pace of his hands, which take it as far as the card and settle there.
            .animation(
                reduceMotion ? HomeDesign.Motion.reduced : .spring(response: 0.5, dampingFraction: 0.75),
                value: isHanding
            )
        }
        .guideHold(holdID, isHeld: fate != .letGo, handsOver: landed)
        // After the hold, so his hands are told the new place and take the poster there. It is not animated: the place
        // changes at once and his hands carry the poster to it.
        .offset(travel)
        // Outside the offset, so it is where the poster was offered.
        .background {
            Color.clear.onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(GuideStageSpace.name))
            } action: { natural = $0 }
        }
        .allowsHitTesting(fate == .offered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(choice.media.displayTitle), \(line)")
        .accessibilityHint(fate != .offered ? "" : isCurrent ? "Picks this one" : "Opens the title")
        .accessibilityAddTraits(.isButton)
        .accessibilityHidden(fate == .letGo)
        .accessibilityAction { action() }
    }
}

/// The poster on its way to a pale card goes pale as it travels, so it is not bright when it lands.
private struct HandoffPallor: ViewModifier {
    let isOn: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .saturation(isOn ? HeldPallor.saturation : 1)
            .brightness(isOn ? HeldPallor.darkening : 0)
            .animation(
                reduceMotion ? HomeDesign.Motion.reduced : .easeOut(duration: GuideOfferContext.handoffDuration * 0.9),
                value: isOn
            )
    }
}

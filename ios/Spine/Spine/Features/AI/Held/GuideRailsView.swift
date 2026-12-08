import SketchedSpine
import SwiftUI

/// One to three rails he holds: posts as Home's feed draws them, or one title and where the person stands on it. They are
/// the feed's own rail, one under the other. He grips the top one; each of the others hangs from the one above it by two
/// short strands. One rail alone is never smaller than the feed's rail with a stars line, and rails together are all as tall
/// as the tallest (`GuidePostPlan`). When the room is too small for them they shrink together, give up the lines under each
/// title and then some of the rails (`GuideRailsPlan`) before anything is cut off.
///
/// A change that waits for the green check is drawn pale and takes its colour when it is saved (`FeedPostRail.HeldLook`).
/// The top rail also says where its poster is (`GuideCardPosterKey`), so a poster he picked can be carried to it.
struct GuideRailsView: View {
    /// Names the hold: "posts" or "title".
    let kind: String
    let rails: [GuideRail]
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open

    var body: some View {
        let plan = GuideRailsPlan.make(cards: rails.map(\.card), area: context.area)
        VStack(spacing: HomeFeedSpec.postGap * plan.scale) {
            // A rail is known by its place, not its post, so the same view carries a change from waiting to saved.
            ForEach(plan.layouts.indices, id: \.self) { index in
                held(index, plan: plan)
            }
        }
        .frame(width: context.area.width, height: context.area.height, alignment: .bottom)
    }

    /// The name of the hold of the rail at `index`: the first keeps the page's own, so one rail alone is named as it always
    /// was.
    private func holdID(_ index: Int) -> String {
        index == 0 ? "\(context.turnID)-\(kind)" : "\(context.turnID)-\(kind)-\(index)"
    }

    @ViewBuilder
    private func held(_ index: Int, plan: GuideRailsPlan) -> some View {
        let id = holdID(index)
        let scale = plan.scale
        let layout = plan.layouts[index]
        let isFirst = index == 0
        GuideHeld(guide: context.guide, id: id) {
            railContent(index, plan: plan)
        }
        .guideHold(id, grips: GuideHeldLayout.cornerGrips, hangsFrom: isFirst ? nil : holdID(index - 1))
        // A fan of a day's titles has no one poster to land on.
        .guideCardPoster(
            offset: CGPoint(x: (layout.railLeft + HomeFeedSpec.railPadding) * scale, y: HomeFeedSpec.railPaddingY * scale),
            size: CGSize(width: layout.posterSize.width * scale, height: layout.posterSize.height * scale),
            isOn: isFirst && plan.cards[index].art.fanCount <= 1
        )
    }

    /// A rail at the size the plan gives it, and under the last one the "+N more" line when some are left out.
    private func railContent(_ index: Int, plan: GuideRailsPlan) -> some View {
        let width = context.area.width
        let layout = plan.layouts[index]
        let rail = rails[index]
        let more = index == plan.layouts.count - 1 ? plan.more : nil
        let height = layout.height + (more == nil ? 0 : HomeFeedSpec.postGap + GuideRailsPlan.moreHeight)
        let look = FeedPostRail.HeldLook(
            isPale: context.state == .waiting, hidesPoster: index == 0 && context.landing
        )
        return VStack(spacing: HomeFeedSpec.postGap) {
            FeedPostRail(
                model: plan.cards[index], layout: layout, header: rail.header, rewatchTimes: rail.rewatchTimes,
                animatesSaving: true, held: look
            ) { _ in
                if let destination = rail.destination { open(destination) }
            }
            .frame(width: width, height: layout.height)
            if let more {
                // As the media page says "+N more".
                Text("+\(more) more")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.44))
                    .frame(width: width, height: GuideRailsPlan.moreHeight)
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .scaleEffect(plan.scale, anchor: .topLeading)
        .frame(width: width * plan.scale, height: height * plan.scale, alignment: .topLeading)
    }
}

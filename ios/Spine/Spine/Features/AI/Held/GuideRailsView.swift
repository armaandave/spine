import SwiftUI

/// One to three rails he holds: posts as Home's feed draws them. They are the feed's own rail, one under the other, hung
/// from three strands to the top one as one card. One rail alone is never smaller than the feed's rail with a stars line, and
/// rails together are all as tall as the tallest (`GuidePostPlan`). They are planned once for the room with the keyboard down
/// and shrink with it; when even that room is too small they give up the lines under each title and then some of the rails
/// (`GuideRailsPlan`) before anything is cut off.
struct GuideRailsView: View {
    /// Names the hold: "posts" or "title".
    let kind: String
    let rails: [GuideRail]
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open

    var body: some View {
        let plan = GuideRailsPlan.make(cards: rails.map(\.card), area: context.bigArea)
        // The keyboard takes the room down, and the card with it: planned once, scaled by what is left.
        let fit = GuideHeldLayout.scale(toFit: CGSize(width: plan.size.width * plan.scale, height: plan.size.height * plan.scale), in: context.area)
        let scale = plan.scale * fit
        VStack(spacing: HomeFeedSpec.postGap) {
            // A rail is known by its place, not its post, so the same view carries a change from waiting to saved.
            ForEach(plan.layouts.indices, id: \.self) { index in
                railContent(index, plan: plan)
            }
        }
        .frame(width: context.area.width, alignment: .top)
        .scaleEffect(scale, anchor: .top)
        .frame(width: context.area.width, height: plan.size.height * scale, alignment: .top)
        .guideGrip("\(context.turnID)-\(kind)", shape: .card)
    }

    /// A rail at the size the plan gives it, and under the last one the "+N more" line when some are left out.
    private func railContent(_ index: Int, plan: GuideRailsPlan) -> some View {
        let width = context.area.width
        let layout = plan.layouts[index]
        let rail = rails[index]
        let more = index == plan.layouts.count - 1 ? plan.more : nil
        let height = layout.height + (more == nil ? 0 : HomeFeedSpec.postGap + GuideRailsPlan.moreHeight)
        return VStack(spacing: HomeFeedSpec.postGap) {
            FeedPostRail(
                model: plan.cards[index], layout: layout, header: rail.header, rewatchTimes: rail.rewatchTimes,
                animatesSaving: true, held: FeedPostRail.HeldLook(isPale: false, hidesPoster: false)
            ) { _ in
                if let destination = rail.destination { open(destination) }
            }
            .frame(width: width, height: layout.height)
            // Each rail opens its own page, so each is the thing its page zooms out of.
            .guideZoomSource(rail.destination)
            if let more {
                // As the media page says "+N more".
                Text("+\(more) more")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.44))
                    .frame(width: width, height: GuideRailsPlan.moreHeight)
            }
        }
        .frame(width: width, height: height, alignment: .top)
    }
}

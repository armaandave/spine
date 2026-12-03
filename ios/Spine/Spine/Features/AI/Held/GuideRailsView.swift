import SketchedSpine
import SwiftUI

/// One to three rails he holds: posts as Home's feed draws them, or one title and where the person stands on it. They are
/// the feed's own rail, one under the other, hanging from his strands as one thing. One rail alone is never smaller than
/// the feed's rail with a stars line, and rails together are all as tall as the tallest (`GuidePostPlan`). When the room
/// is too small for them they shrink together, give up the lines under each title and then some of the rails
/// (`GuideRailsPlan`) before anything is cut off.
struct GuideRailsView: View {
    /// Names the hold: "posts" or "title".
    let kind: String
    let rails: [GuideRail]
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open

    var body: some View {
        let width = context.area.width
        let plan = GuideRailsPlan.make(cards: rails.map(\.card), area: context.area)
        let id = "\(context.turnID)-\(kind)"
        GuideHeld(guide: context.guide, id: id) {
            VStack(spacing: HomeFeedSpec.postGap) {
                // A rail is known by its place, not its post, so the same view carries a change from waiting to saved.
                ForEach(plan.layouts.indices, id: \.self) { index in
                    let rail = rails[index]
                    FeedPostRail(
                        model: plan.cards[index], layout: plan.layouts[index], header: rail.header,
                        rewatchTimes: rail.rewatchTimes, animatesSaving: true
                    ) { _ in
                        if let destination = rail.destination { open(destination) }
                    }
                    .frame(width: width, height: plan.layouts[index].height)
                }
                if let more = plan.more {
                    // As the media page says "+N more".
                    Text("+\(more) more")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.44))
                        .frame(width: width, height: GuideRailsPlan.moreHeight)
                }
            }
            .frame(width: plan.size.width, height: plan.size.height, alignment: .top)
            .scaleEffect(plan.scale, anchor: .topLeading)
            .frame(width: plan.size.width * plan.scale, height: plan.size.height * plan.scale, alignment: .topLeading)
        }
        .guideHold(id, grips: GuideHeldLayout.cornerGrips)
        .frame(width: context.area.width, height: context.area.height, alignment: .bottom)
    }
}

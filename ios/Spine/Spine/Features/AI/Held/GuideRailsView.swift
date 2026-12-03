import SketchedSpine
import SwiftUI

/// One to three rails he holds: posts as Home's feed draws them, or one title and where the person stands on it. They are
/// the feed's own rail, one under the other, hanging from his strands as one thing. One rail alone is never smaller than
/// the feed's rail with a stars line, and rails together are all as tall as the tallest (`GuidePostPlan`). When the room
/// is too small for them they shrink together before anything is cut off.
struct GuideRailsView: View {
    /// Names the hold: "posts" or "title".
    let kind: String
    let rails: [GuideRail]
    let context: GuideOfferContext

    @Environment(\.guideOpen) private var open

    var body: some View {
        let width = GuideHeldLayout.width(in: context.area)
        let layouts = GuidePostPlan.layouts(for: rails.map(\.card), width: width)
        let natural = CGSize(
            width: width,
            height: layouts.reduce(0) { $0 + $1.height } + HomeFeedSpec.postGap * CGFloat(max(rails.count - 1, 0))
        )
        let scale = GuideHeldLayout.scale(toFit: natural, in: context.area)
        let id = "\(context.turnID)-\(kind)"
        GuideHeld(guide: context.guide, id: id) {
            VStack(spacing: HomeFeedSpec.postGap) {
                // A rail is known by its place, not its post, so the same view carries a change from waiting to saved.
                ForEach(Array(zip(rails, layouts).enumerated()), id: \.offset) { _, pair in
                    let (rail, layout) = pair
                    FeedPostRail(
                        model: rail.card, layout: layout, header: rail.header, rewatchTimes: rail.rewatchTimes,
                        animatesSaving: true
                    ) { _ in
                        if let destination = rail.destination { open(destination) }
                    }
                    .frame(width: width, height: layout.height)
                }
            }
            .frame(width: natural.width, height: natural.height, alignment: .top)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: natural.width * scale, height: natural.height * scale, alignment: .topLeading)
        }
        .guideHold(id, grips: GuideHeldLayout.cornerGrips)
        .frame(width: context.area.width, height: context.area.height, alignment: .bottom)
    }
}

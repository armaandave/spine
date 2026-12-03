import SketchedSpine
import SwiftUI

/// What the stage gives the thing he holds: who he is, how much room there is, and what a tap does.
struct GuideOfferContext {
    let guide: Guide
    /// Names this page's holds, so two pages never share one.
    let turnID: Int
    let state: GuideTurn.State
    /// The newest page: its choices can be picked. An older page's things still open their own pages.
    let isCurrent: Bool
    /// The room between his arms and the dialogue.
    let area: CGSize
    let onPick: (GuideChoice) -> Void
}

/// The one thing he holds, drawn with the app's own pieces and laid out in the room it is given. Each piece is wrapped in
/// `GuideHeld` and marked with `guideHold`, so his arms know where it hangs.
struct GuideOfferView: View {
    let offer: GuideOffer
    let context: GuideOfferContext

    var body: some View {
        // The held things' own track draws these.
        Text(offer.signature).font(.footnote).foregroundStyle(.secondary)
    }
}

/// The places of what he holds, in the stage's `GuideStageSpace`.
struct GuideHoldsKey: PreferenceKey {
    static let defaultValue: [Guide.Hold] = []
    static func reduce(value: inout [Guide.Hold], nextValue: () -> [Guide.Hold]) {
        value += nextValue()
    }
}

/// The stage's coordinate space, which his places are measured in.
enum GuideStageSpace {
    static let name = "guideStage"
}

extension View {
    /// Tells the stage where this hangs. Goes outside `GuideHeld`, so it measures the place, not the flight to it.
    func guideHold(_ id: String, grips: [CGPoint] = [CGPoint(x: 0.5, y: 0)]) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: GuideHoldsKey.self,
                    value: [Guide.Hold(id: id, rest: proxy.frame(in: .named(GuideStageSpace.name)), grips: grips)]
                )
            }
        }
    }
}

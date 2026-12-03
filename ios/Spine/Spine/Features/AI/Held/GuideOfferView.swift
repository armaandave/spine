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
    /// The room between his arms and the dialogue, as wide as the stage.
    var area: CGSize
    let onPick: (GuideChoice) -> Void
    /// A page is about to open over the stage.
    let onOpen: () -> Void
    /// Which of a choice's posters was picked (its `GuideChoice.pick`), once one has been: the others let go of theirs and
    /// leave, and that one stays in his grip. The stage sets it when it sends the pick and keeps it while he thinks, until the
    /// card arrives.
    var picked: Int?
    /// One page of everything behind a grid's "+N", counting from 1. It tells the app when the session has ended, as
    /// the rest of the stage's requests do.
    var loadTitles: (Int) async throws -> GuideTitlesPage = { _ in throw CancellationError() }
}

extension GuideOfferContext {
    /// The room with the app's side margins inside it, which is what the things he holds are drawn in.
    var inset: GuideOfferContext {
        var inner = self
        inner.area = CGSize(width: max(area.width - 2 * HomeDesign.Metric.pageMargin, 0), height: area.height)
        return inner
    }
}

/// The one thing he holds, drawn with the app's own pieces and laid out in the room it is given. Each piece is wrapped in
/// `GuideHeld` and marked with `guideHold`, so his arms know where it hangs.
struct GuideOfferView: View {
    let offer: GuideOffer
    let context: GuideOfferContext

    var body: some View {
        let inner = context.inset
        Group {
            switch offer {
            case let .posts(posts):
                GuideRailsView(kind: "posts", rails: GuideHeldCards.rails(for: posts, state: context.state), context: inner)
            case let .title(held):
                GuideRailsView(kind: "title", rails: [GuideHeldCards.rail(for: held)], context: inner)
            case let .titles(titles):
                GuideTitlesView(titles: titles, context: inner)
            case let .list(held):
                GuideListView(held: held, context: inner)
            case let .choice(choices):
                GuideChoiceView(choices: choices, context: inner)
            case let .suggest(suggestions):
                GuideSuggestView(suggestions: suggestions, context: inner)
            }
        }
        // Whatever he holds hangs at the bottom of the room: he comes down to the highest of the things, and a thing in the
        // middle would leave an empty band under it.
        .frame(width: context.area.width, height: context.area.height, alignment: .bottom)
        .guideOpensPages(onOpen: context.onOpen)
    }
}

/// The places of what he holds, in the stage's `GuideStageSpace`.
struct GuideHoldsKey: PreferenceKey {
    static let defaultValue: [Guide.Hold] = []
    static func reduce(value: inout [Guide.Hold], nextValue: () -> [Guide.Hold]) {
        value += nextValue()
    }
}

/// The title whose art lights the stage while suggestions are on screen: the one the carousel is on, else the one the row
/// rests on.
struct GuideGlowKey: PreferenceKey {
    static let defaultValue: MediaSummary? = nil
    static func reduce(value: inout MediaSummary?, nextValue: () -> MediaSummary?) {
        value = nextValue() ?? value
    }
}

/// The stage's coordinate space, which his places are measured in.
enum GuideStageSpace {
    static let name = "guideStage"
}

extension View {
    /// Tells the stage where this hangs. Goes outside `GuideHeld`, so it measures the place, not the flight to it. With
    /// `isHeld` off it tells the stage nothing, and his strands let go of it.
    func guideHold(_ id: String, grips: [CGPoint] = [CGPoint(x: 0.5, y: 0)], isHeld: Bool = true) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: GuideHoldsKey.self,
                    value: isHeld
                        ? [Guide.Hold(id: id, rest: proxy.frame(in: .named(GuideStageSpace.name)), grips: grips)]
                        : []
                )
            }
        }
    }
}

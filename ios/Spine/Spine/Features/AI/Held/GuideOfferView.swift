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
    /// Where the poster of the card that answers a pick stands, in the stage's space, once that card has said so
    /// (`GuideCardPosterKey`). It goes on the choice page's context: the poster he picked is carried there, at the size the
    /// card draws it, and its line fades. Nil while nothing is landing.
    var handoff: CGRect?
    /// The card that answers the pick is a change that waits, which is drawn pale: the poster on its way takes the same pallor
    /// as it goes, so it is not bright when it lands on a pale card. Read with `handoff`.
    var handoffPale = false
    /// On the card's page while a picked poster is on its way to it: the card draws its own poster clear, so the poster that
    /// is coming slides into a gap. When it turns false the card's poster fades in (`landingFade`) over the one that landed.
    var landing = false
    /// On the choice page whose poster was picked, once that poster has landed in the card's place: the card's own poster is
    /// fading in over it, and he lets go of it, his strand drawn back up into him. It is drawn until the page goes.
    var landed = false
    /// One page of everything behind a grid's "+N", counting from 1. It tells the app when the session has ended, as
    /// the rest of the stage's requests do.
    var loadTitles: (Int) async throws -> GuideTitlesPage = { _ in throw CancellationError() }

    /// How long his hands take to carry a picked poster to the card's place from when `handoff` is set: his offset spring
    /// has all but arrived (98 %) by then. Then `landing` turns false.
    static let handoffDuration: TimeInterval = 0.5
    /// How long the card's own poster takes to appear once `landing` is false. The page of the choice stays this long
    /// after that, so the fade is over a poster that is still there and there is no dip.
    static let landingFade: TimeInterval = 0.12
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

/// Where the poster of the card he now holds stands, in the stage's `GuideStageSpace`, once the card is drawn: the place a
/// poster he picked is carried to. A card with no single poster to land on (a grid, a list, a fan of a day's titles) never
/// sets it.
struct GuideCardPosterKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = value ?? nextValue()
    }
}

/// The poster the suggestions' carousel is on, while the carousel is open, and whether it is being swiped or still gliding.
struct GuideCarouselFront: Equatable {
    /// The suggestion's `GuideSuggestion.id`.
    let mediaID: String
    let isMoving: Bool
}

/// The carousel's front poster while it is open, else nothing.
struct GuideFrontKey: PreferenceKey {
    static let defaultValue: GuideCarouselFront? = nil
    static func reduce(value: inout GuideCarouselFront?, nextValue: () -> GuideCarouselFront?) {
        value = value ?? nextValue()
    }
}

/// The stage's coordinate space, which his places are measured in.
enum GuideStageSpace {
    static let name = "guideStage"
}

extension View {
    /// Tells the stage where this hangs. Goes outside `GuideHeld`, so it measures the place, not the flight to it. With
    /// `isHeld` off it tells the stage nothing, and his strands let go of it. A thing that names the one it `hangsFrom` is
    /// not gripped by him: two short strands run to it from that one. A thing that `follows` is moved by something else (a
    /// carousel under a finger): his strands go where its places and grips go, at once. A thing that `handsOver` has been
    /// carried to a place that now belongs to another thing: he lets go of it at once, his strand opening its fingers and
    /// drawn back up into him, and it stays where it is for as long as it is drawn.
    func guideHold(
        _ id: String, grips: [CGPoint] = [CGPoint(x: 0.5, y: 0)], isHeld: Bool = true, hangsFrom: String? = nil,
        follows: Bool = false, handsOver: Bool = false
    ) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: GuideHoldsKey.self,
                    value: isHeld
                        ? [Guide.Hold(
                            id: id, rest: proxy.frame(in: .named(GuideStageSpace.name)), grips: grips, hangsFrom: hangsFrom,
                            follows: follows, handsOver: handsOver
                        )]
                        : []
                )
            }
        }
    }

    /// Tells the stage where the poster of this card stands: `offset` and `size` say where in this view, in points as they
    /// are on screen. Goes outside `GuideHeld`, like `guideHold`, so it is the poster's place and not its flight.
    func guideCardPoster(offset: CGPoint, size: CGSize, isOn: Bool = true) -> some View {
        background {
            GeometryReader { proxy in
                let frame = proxy.frame(in: .named(GuideStageSpace.name))
                Color.clear.preference(
                    key: GuideCardPosterKey.self,
                    value: isOn
                        ? CGRect(x: frame.minX + offset.x, y: frame.minY + offset.y, width: size.width, height: size.height)
                        : nil
                )
            }
        }
    }
}

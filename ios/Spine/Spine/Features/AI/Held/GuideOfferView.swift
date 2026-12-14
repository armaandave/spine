import SwiftUI

/// What the stage gives the thing he holds: how much room there is, how small the keyboard has made him, and what a tap does.
struct GuideOfferContext {
    /// Names this page's holds, so two pages never share one.
    let turnID: Int
    let state: GuideTurn.State
    /// The newest page: its choices can be picked. An older page's things still open their own pages.
    let isCurrent: Bool
    /// The room under the mark, as wide as the stage, as it is now.
    var area: CGSize
    /// The same room with the keyboard down: what a card is planned for once, and then only scaled as the room shrinks.
    var bigArea: CGSize
    /// 0 with the keyboard down, 1 with it up, and between while it moves: the one number every size is worked out from.
    var small: CGFloat
    let onPick: (GuideChoice) -> Void
    /// A page is about to open over the stage.
    let onOpen: () -> Void
    /// One page of everything behind a grid's "+N", counting from 1.
    var loadTitles: (Int) async throws -> GuideTitlesPage = { _ in throw CancellationError() }
}

extension GuideOfferContext {
    /// The room with the app's side margins inside it, which is what the things he holds are drawn in.
    var inset: GuideOfferContext {
        var inner = self
        inner.area = CGSize(width: max(area.width - 2 * HomeDesign.Metric.pageMargin, 0), height: area.height)
        inner.bigArea = CGSize(width: max(bigArea.width - 2 * HomeDesign.Metric.pageMargin, 0), height: bigArea.height)
        return inner
    }
}

/// The one thing he holds, drawn with the app's own pieces: a row of posters or one card, laid out in the room it is given.
/// Each piece tells the stage where it hangs (`guideGrip`), so his strands know where to end.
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
                GuideRow(items: [GuideRowItem(title: held, foot: .name(held.media.displayTitle))], context: inner, cap: 190)
            case let .titles(titles):
                GuideTitlesRow(titles: titles, context: inner)
            case let .list(held):
                GuideListView(held: held, context: inner)
            case let .choice(choices):
                GuideChoiceRow(choices: choices, context: inner)
            case let .suggest(suggestions):
                GuideSuggestView(suggestions: suggestions, context: inner)
            }
        }
        .frame(width: context.area.width, alignment: .top)
        .guideOpensPages(onOpen: context.onOpen)
    }
}

/// What the strands hold, in the stage's `GuideStageSpace`: the places of what he holds on the page on screen.
struct GuideGripsKey: PreferenceKey {
    static let defaultValue: [GuideGrip] = []
    static func reduce(value: inout [GuideGrip], nextValue: () -> [GuideGrip]) {
        value += nextValue()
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

/// The stage's coordinate space, which the strands' ends are measured in.
enum GuideStageSpace {
    static let name = "guideStage"
}

extension View {
    /// Tells the stage where this hangs: the top edge of it is where a strand ends.
    func guideGrip(_ id: String, shape: GuideGrip.Shape, isHeld: Bool = true) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: GuideGripsKey.self,
                    value: isHeld ? [GuideGrip(id: id, rect: proxy.frame(in: .named(GuideStageSpace.name)), shape: shape)] : []
                )
            }
        }
    }
}

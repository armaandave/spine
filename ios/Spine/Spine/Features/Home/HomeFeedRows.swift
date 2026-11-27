import SwiftUI

/// The feed's rows under the page top: a day word before each day's first post, then one post per entry. The body is a
/// single `ForEach`, which the lazy stack flattens, so each row is its own lazy child with a stable id and a fixed
/// height (the post's, the spacing under it included, so the cord through the left edge is continuous). This view reads
/// `HomeFeedModel.entries` and the phone's width and nothing else, so a feed that changes redraws these rows and never
/// the page.
struct HomeFeedRows: View {
    let model: HomeFeedModel
    let glow: HomeGlowModel
    /// The post's item id: the page looks the current row up when the tap lands. Rebuilt every time the page runs, and
    /// no different for it (`StableInput`).
    @StableInput var onOpen: (Int) -> Void

    var body: some View {
        let entries = model.entries
        let rows = FeedRows.make(entries: entries, width: glow.screenWidth)
        ForEach(rows) { row in
            switch row.kind {
            case let .day(label):
                FeedDayWord(label: label)
                    .frame(height: row.height, alignment: .top)
            case let .post(card, layout, cardIndex, _):
                FeedPostRow(model: card, layout: layout, rowHeight: row.height, onOpen: onOpen)
                    .equatable()
                    .frame(height: row.height, alignment: .top)
                    .prefetchingFeedCards(at: cardIndex, in: entries)
                    .onAppear { model.cardAppeared(card) }
                    .task { await model.loadNextPageIfNeeded(cardID: card.id) }
            }
        }
    }
}

/// A day's word ("Today", "Yesterday", "Monday", "Nov 18") in the display type, standing alone: no rule and no line to it,
/// only the cord running past on the left.
struct FeedDayWord: View {
    let label: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            FeedRowLines()
            Text(label)
                .font(HomePlastinate.Display.font(size: HomePlastinate.Text.dayWordSize))
                .tracking(HomePlastinate.Text.dayWordTracking)
                .foregroundStyle(HomePlastinate.Ink.bone)
                .lineLimit(1)
                .frame(height: HomePlastinate.Text.dayWordLine)
                .padding(.leading, HomeSectionSpec.contentLeft)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// What follows the last card: the next page's spinner, or its error with a retry. Its own view, so a page loading
/// redraws only this.
struct HomeFeedFooter: View {
    let feed: ActivityFeedViewModel

    var body: some View {
        if feed.isLoadingNextPage {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity, minHeight: 60)
        } else if let error = feed.nextPageErrorMessage {
            VStack(spacing: 8) {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.52))
                    .multilineTextAlignment(.center)

                Button("Retry") {
                    Task { await feed.loadNextPage() }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.86))
            }
            .frame(maxWidth: .infinity, minHeight: 60)
        }
    }
}

import SwiftUI

/// The lists a title is in, last on its page, on a spine like Home's: the mark sits where they start, the bones come out
/// of its tail, bend to the left edge and run down past every list and off the screen. Each list hangs on them as a post
/// of the feed does. The featured ones come first, and the community's after a wider gap.
struct MediaListsSection: View {
    private typealias Layout = MediaListsLayout

    let lists: MediaLists
    let poster: LitPoster
    let viewerId: Int?
    let listPage: (MediaListRow) -> ProfileListDetailView

    /// The title's color, as its ratings have it. The mark wears it, as Home's wears its picture's.
    @State private var tint: Color?
    @State private var openedList: MediaListRow?

    init(
        lists: MediaLists,
        poster: LitPoster,
        viewerId: Int?,
        listPage: @escaping (MediaListRow) -> ProfileListDetailView
    ) {
        self.lists = lists
        self.poster = poster
        self.viewerId = viewerId
        self.listPage = listPage
        _tint = State(initialValue: MediaPageTint.known(poster.url))
    }

    var body: some View {
        let rows = Layout.rows(of: lists, poster: poster)
        if let first = rows.first, let last = rows.last {
            LazyVStack(spacing: 0) {
                mark
                    .frame(height: Layout.bendEnd, alignment: .top)

                ForEach(rows) { row in
                    card(row.list)
                        .frame(height: row.height, alignment: .top)
                        .background(alignment: .leading) {
                            // The first row's are in the drawing that bends down to it.
                            if row.id != first.id {
                                FeedRowLines(top: row.top, height: row.height, branch: Layout.branch(to: row))
                                    .frame(width: Layout.linesWidth)
                            }
                        }
                }
            }
            .background(alignment: .top) {
                MediaListsTopLines(tint: tint ?? .white, branch: Layout.branch(to: first, below: Layout.bendEnd))
                    .frame(height: Layout.bendEnd + first.height)
            }
            .background(alignment: .bottomLeading) {
                // On under the page's own end, however far it's pulled up.
                FeedRowLines(top: last.top + last.height, height: Layout.runOff)
                    .frame(width: Layout.linesWidth, height: Layout.runOff)
                    .offset(y: Layout.runOff)
            }
            // The spine is measured across the whole page.
            .padding(.horizontal, -Layout.pageMargin)
            .task(id: poster.url) {
                tint = MediaPageTint.known(poster.url)
                if tint == nil {
                    let loaded = await MediaPageTint.load(poster.url)
                    withAnimation(.easeInOut(duration: 0.4)) { tint = loaded }
                }
            }
            .pushDestination(item: $openedList, destination: listPage)
        }
    }

    private var mark: some View {
        HomeMark(color: tint ?? .white, glow: tint ?? .white)
            .frame(width: Layout.mark.width, height: Layout.mark.height)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Lists")
            .accessibilityAddTraits(.isHeader)
    }

    private func card(_ list: MediaListRow) -> some View {
        Button {
            openedList = list
        } label: {
            LitRail(row: list, poster: poster, viewerId: viewerId)
        }
        .buttonStyle(CustomListRailButtonStyle())
        .accessibilityLabel(list.spokenLabel(viewerId: viewerId))
        .accessibilityHint("Opens list")
        .padding(.leading, HomeFeedSpec.railLeft)
        .padding(.trailing, Layout.pageMargin)
    }
}

/// The bones out of the mark's tail, around the bend and down past the first list, and that list's branch. The other rows
/// draw their own, as the feed's do.
private struct MediaListsTopLines: View {
    private typealias Layout = MediaListsLayout

    let tint: Color
    let branch: [HomeLine]

    var body: some View {
        Canvas { context, size in
            let tail = CGPoint(x: size.width / 2, y: Layout.mark.height - HomeSpineTop.tailLift)
            let start = CGPoint(x: tail.x, y: tail.y - HomeLineGeometry.insideMark)
            let spine = HomeSpineTop.layers(HomeSpineTop.Key(
                start: start, tip: HomeLineGeometry.insideMark + HomeSpineTop.tailLift, tailY: tail.y,
                centerX: tail.x, edgeX: HomeSectionSpec.cordX, bendStart: Layout.bendStart, bendEnd: Layout.bendEnd,
                endY: size.height, open: 0, fadedAbove: false
            ))
            // The bend starts much sooner under the mark than Home's, so the mark's color runs on through it.
            HomeStrand.strokeSpine(
                spine, start: start, cutY: Layout.bendEnd, bottom: size.height, above: 1, tint: tint, in: &context
            )
            for line in branch {
                context.stroke(
                    line.path, with: .color(HomePlastinate.Ink.ivory.opacity(line.opacity)), lineWidth: line.width
                )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Where the mark, the bend and the lists go. It's all known before anything is drawn: the bones only meet from row to row
/// if each row knows how far down the spine it is.
enum MediaListsLayout {
    /// A list and the room under it.
    struct Row: Identifiable {
        let list: MediaListRow
        /// How far down the spine it starts, counted from the end of the first row.
        let top: CGFloat
        let railHeight: CGFloat
        let height: CGFloat

        var id: Int { list.id }
    }

    static let pageMargin: CGFloat = 14
    /// The mark is as big as in Home's title, and the bend is as tall as Home's.
    static let mark = CGSize(width: HomeHeaderLayout.markWidth, height: HomeHeaderLayout.markHeight)
    static let bendStart = (mark.height + 24).rounded()
    static let bendEnd = bendStart + HomeSectionSpec.bendEnd(rowTop: 0) - HomeSectionSpec.bendStart(rowTop: 0)
    static let gap: CGFloat = 8
    /// What the last featured list adds before the first of the community's.
    static let kindGap: CGFloat = 16
    /// Wide enough for the bones and the branches.
    static let linesWidth = HomeFeedSpec.railLeft + 2
    static let runOff: CGFloat = 600

    /// Every list's row, each starting where the one before it ends.
    static func rows(of lists: MediaLists, poster: LitPoster) -> [Row] {
        let featured = lists.featured.results
        var rows: [Row] = []
        for (index, list) in (featured + lists.community.results).enumerated() {
            let railHeight = LitRailLayout.height(of: list, poster: poster)
            let endsFeatured = index == featured.count - 1 && !lists.community.results.isEmpty
            let height = railHeight + gap + (endsFeatured ? kindGap : 0)
            let top = rows.last.map { $0.top + $0.height } ?? -height
            rows.append(Row(list: list, top: top, railHeight: railHeight, height: height))
        }
        return rows
    }

    /// The hairlines from the bones to the middle of a row's rail, landing as a feed post's do.
    static func branch(to row: Row, below top: CGFloat = 0) -> [HomeLine] {
        FeedBranch.lines(
            id: row.id, title: row.list.name, centerY: top + row.railHeight / 2, posterHeight: 30,
            endX: HomeFeedSpec.railLeft
        )
    }
}

extension View {
    /// Loads the lists a title is in once its page has loaded, again on the way back from another page, and when one of
    /// your lists changes.
    func loadsMediaLists(_ viewModel: MediaDetailViewModel) -> some View {
        task(id: viewModel.detail == nil ? nil : viewModel.ref.id) {
            guard viewModel.detail != nil else { return }
            await viewModel.loadLists()
        }
        .onReceive(NotificationCenter.default.publisher(for: .customListsDidChange)) { _ in
            guard viewModel.detail != nil else { return }
            Task { await viewModel.loadLists() }
        }
    }
}

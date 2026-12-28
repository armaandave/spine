import SwiftUI
import XCTest
@testable import Spine

/// SW-703: the pill on an In progress poster, on a profile and on Home.
@MainActor
final class InProgressPosterBadgeTests: XCTestCase {
    func testAPlaceWithATotalIsAWholePercentRoundedDown() {
        XCTAssertEqual(percent(book(pages: 212, of: 448)), 47)
        XCTAssertEqual(percent(series("manga", value: 120, max: 380)), 31)
        XCTAssertEqual(percent(series("comic", value: 12, max: 54)), 22)
        XCTAssertEqual(percent(show(watched: 13, aired: 20)), 65)
        XCTAssertEqual(percent(anime(watched: 7, aired: 24)), 29)
        XCTAssertEqual(percent(book(pages: 29, of: 100)), 29, "Exact, not 28.999…")
        XCTAssertEqual(percent(book(pages: 1, of: 448)), 1, "Started never reads 0%")
        XCTAssertEqual(percent(book(pages: 447, of: 448)), 99, "Unfinished never reads 100%")
    }

    func testAPercentYouTrackByIsShownAsSaved() {
        XCTAssertEqual(
            percent(book(ProgressState(kind: "percentage", value: Decimal(string: "28.7"), max: 100, unit: "percent"))),
            Decimal(string: "28.7")
        )
        let paged = book(ProgressState(
            kind: "pages", value: 128, max: 300, unit: "page", percentageExact: Decimal(string: "42.5")
        ))
        XCTAssertEqual(percent(paged), 42, "Read by pages: the page's share")
        ProgressDisplayPreferences.setMode(.percentage, for: paged.media.ref)
        defer { ProgressDisplayPreferences.removeMode(for: paged.media.ref) }
        XCTAssertEqual(percent(paged), Decimal(string: "42.5"), "Read by percent: what was saved")
        XCTAssertEqual(percent(game(minutes: 750, completion: Decimal(string: "40.25"))), Decimal(string: "40.25"))
    }

    func testNoTotalKeepsLibrarysGridBadge() {
        let items = [
            book(pages: 212, of: nil),
            series("manga", value: 120, max: nil),
            series("comic", value: 12, max: nil),
            game(minutes: 750, completion: nil),
        ]
        for item in items {
            let mediaType = item.media.ref.mediaType
            XCTAssertNil(percent(item), mediaType)
            XCTAssertNotNil(LibraryPosterBadge.gridText(for: item), mediaType)
            XCTAssertEqual(InProgressPosterBadge.text(for: item), LibraryPosterBadge.gridText(for: item), mediaType)
        }
    }

    func testATitleLibraryGivesNoBadgeHasNoPill() {
        XCTAssertNil(text(book(pages: 0, of: 448)), "Not started")
        XCTAssertNil(text(show(watched: 0, aired: 20)), "Watching with nothing watched (TV-700)")
        XCTAssertNil(text(game(minutes: nil, completion: nil)))
        XCTAssertNil(text(item("movie")))
    }

    func testHomesInProgressPostersCarryTheSamePillAndTrendingsNone() {
        let items = [
            show(watched: 13, aired: 20),
            anime(watched: 7, aired: 24),
            book(pages: 212, of: 448),
            series("manga", value: 120, max: nil),
            game(minutes: 750, completion: Decimal(string: "40.25")),
            show(watched: 0, aired: 20),
        ]
        let model = HomeTilesModel()
        model.inProgress = items
        XCTAssertEqual(model.inProgressPosters.map(\.badge), items.map(InProgressPosterBadge.text(for:)))
        XCTAssertEqual(model.inProgressPosters.map(\.spokenTitle), [
            "Title, 65%", "Title, 29%", "Title, 47%", "Title, Ch. 120", "Title, 40.25%", "Title",
        ])

        model.inProgress[0] = show(watched: 14, aired: 20)
        XCTAssertEqual(model.inProgressPosters[0].badge, "70%", "A tick on Home moves its pill")

        model.trending = [TrendingTitle(
            key: "t", media: items[0].media, people: [], includesYou: false, averageRating: nil, lastDay: nil
        )]
        XCTAssertEqual(model.trendingPosters.map(\.badge), [nil])
    }

    func testHomesPillIsProfilesScaledAsThePostersAre() {
        let scale = TilePosterArt.badgeScale
        XCTAssertEqual(scale, 1.2, accuracy: 0.0001)
        XCTAssertEqual(HomeDesign.Metric.stripPoster.height, PosterSlot.profileRail.size.height * scale, accuracy: 0.0001)
        for text in ["6%", "47%", "42.5%", "Ch. 120", "12h"] {
            let profile = SizeProbe.size(of: PosterBadgeLabel(text: text).lineLimit(1))
            let home = SizeProbe.size(of: PosterBadgeLabel(text: text, scale: scale).lineLimit(1))
            XCTAssertEqual(profile.height, PosterMarksPill.progressPillHeight, accuracy: 0.01, text)
            XCTAssertEqual(home.height, profile.height * scale, accuracy: 0.01, text)
            // A text's width is rounded up to the pixel, a third of a point.
            XCTAssertEqual(home.width, profile.width * scale, accuracy: 0.4, text)
        }
    }

    private func percent(_ item: Spine.LibraryItem) -> Decimal? {
        InProgressPosterBadge.percent(for: item)
    }

    private func text(_ item: Spine.LibraryItem) -> String? {
        InProgressPosterBadge.text(for: item)
    }

    private func book(pages: Decimal, of total: Decimal?) -> Spine.LibraryItem {
        book(ProgressState(kind: "pages", value: pages, max: total, unit: "page"))
    }

    private func book(_ progress: ProgressState) -> Spine.LibraryItem {
        item("book", progress: progress)
    }

    private func series(_ mediaType: String, value: Decimal, max: Decimal?) -> Spine.LibraryItem {
        item(mediaType, progress: ProgressState(
            kind: "count", value: value, max: max, unit: mediaType == "manga" ? "chapter" : "issue"
        ))
    }

    private func show(watched: Int, aired: Int) -> Spine.LibraryItem {
        item("tv", tv: TVShowState(
            status: "In progress",
            started: true,
            watchedCount: watched,
            airedCount: aired,
            upNext: TVEpisodePointer(seasonNumber: 2, episodeNumber: 4)
        ))
    }

    private func anime(watched: Int, aired: Int) -> Spine.LibraryItem {
        item("anime", anime: AnimeState(
            status: "In progress",
            started: true,
            watchedCount: watched,
            airedCount: aired,
            upNext: AnimeEpisodePointer(episodeNumber: 8)
        ))
    }

    private func game(minutes: Int?, completion: Decimal?) -> Spine.LibraryItem {
        let playthrough = GamePlaythroughState(
            id: 1, status: "In progress", origin: "live", startDate: nil, endDate: nil, totalMinutes: minutes,
            percentage: nil, percentageExact: completion, completionDiaryEntryId: nil, isReplay: false
        )
        return item("game", game: GameTrackingState(
            currentPlaythrough: playthrough, playHistory: [], undatedCompletion: nil, statusSource: nil,
            completionDates: [], completedPlaythroughCount: 0, lifetimeCompletionCount: 0, isReplaying: false,
            canRemoveTracking: false, availableActions: [], actionReasons: [:], importedLifetimeMinutes: nil,
            importedLifetimeSource: nil
        ))
    }

    private func item(
        _ mediaType: String,
        progress: ProgressState? = nil,
        game: GameTrackingState? = nil,
        tv: TVShowState? = nil,
        anime: AnimeState? = nil
    ) -> Spine.LibraryItem {
        Spine.LibraryItem(
            media: MediaSummary(
                ref: MediaRef(
                    itemId: nil,
                    source: "test",
                    mediaType: mediaType,
                    mediaId: "in-progress-pill",
                    seasonNumber: nil,
                    episodeNumber: nil
                ),
                title: "Title",
                posterUrl: nil,
                posterOrientation: .portrait
            ),
            tracking: TrackingState(
                trackingId: 1,
                status: "In progress",
                rating: nil,
                progress: progress,
                repeats: nil,
                startDate: nil,
                endDate: nil,
                notes: nil,
                updatedAt: nil,
                game: game,
                tv: tv,
                anime: anime
            )
        )
    }
}

/// Asks a view for its size as SwiftUI lays it out, before a hosting view rounds it to the pixel.
struct SizeProbe: Layout {
    let report: (CGSize) -> Void

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(.unspecified)
        report(size)
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: .unspecified)
    }

    @MainActor
    static func size(of view: some View) -> CGSize {
        var size = CGSize.zero
        _ = UIHostingController(rootView: SizeProbe { size = $0 }.callAsFunction { view })
            .sizeThatFits(in: CGSize(width: 1000, height: 1000))
        return size
    }
}

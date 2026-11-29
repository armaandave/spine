import XCTest
@testable import Spine

/// The page top and the rail's state: a title a write finishes leaves In progress at once, the Friends row's people and
/// their order, and the header that squeezes as a tile opens.
@MainActor
final class HomeTopTests: XCTestCase {
    private var activity: HomeRecordingActivityRepository!
    private var tracking: HomeRecordingTrackingRepository!
    private var social: FriendsSocialRepository!

    override func setUp() async throws {
        try await super.setUp()
        activity = HomeRecordingActivityRepository()
        tracking = HomeRecordingTrackingRepository()
        social = FriendsSocialRepository()
    }

    // MARK: Fixtures

    private func makeHome(extras: Bool = false, enabled: [String] = ["book"]) -> HomeViewModel {
        HomeViewModel(
            profileRepository: SurfacesProfileRepository(profile: TVTrackingSurfacesTests.profile(enabled: enabled)),
            trackingRepository: tracking,
            activityRepository: activity,
            mediaRepository: SurfacesMediaRepository(),
            diaryRepository: SurfacesDiaryRepository(),
            socialRepository: social,
            loadsTileExtras: extras,
            onUnauthorized: {}
        )
    }

    private func book(_ id: String, status: String = "In progress", pages: Int = 100) -> Spine.LibraryItem {
        InProgressUpdatesTests.item(
            "book", id, "Book \(id)", tracking: InProgressUpdatesTests.bookTracking(status: status, pages: pages)
        )
    }

    private func anime(_ id: String, status: String = "In progress", caughtUp: Bool = false, finished: Bool = false, upNext: Int? = 2) -> Spine.LibraryItem {
        let state = AnimeState(
            version: 1, inLibrary: true, status: status, started: true, finished: finished, caughtUp: caughtUp,
            upNext: upNext.map { AnimeEpisodePointer(episodeNumber: $0) }
        )
        return Spine.LibraryItem(
            media: MediaSummary(
                ref: MediaRef(itemId: nil, source: "mal", mediaType: "anime", mediaId: id, seasonNumber: nil, episodeNumber: nil),
                title: "Anime \(id)", posterUrl: nil, posterOrientation: .portrait
            ),
            tracking: TrackingState(
                trackingId: 5, status: status, rating: nil, progress: nil, repeats: nil, startDate: nil, endDate: nil,
                notes: nil, updatedAt: nil, anime: state
            )
        )
    }

    private func user(_ id: Int, _ name: String) -> SocialUser {
        SocialUser(id: id, username: name, displayName: name, avatarUrl: nil, isPrivate: false, viewerRelationship: nil)
    }

    private func post(_ id: Int, by actor: Int, _ name: String) throws -> ActivityItem {
        try FeedTestItems.item(id: id, objectID: id * 10, actorID: actor, username: name, mediaID: "\(id)", title: "Movie \(id)")
    }

    // MARK: What stays in In progress

    func testATitleStaysWhileItIsInProgressAndLeavesWhenAnythingElse() {
        XCTAssertTrue(InProgressRailMembership.stays(book("b1")))
        XCTAssertFalse(InProgressRailMembership.stays(book("b1", status: "Completed")))
        XCTAssertFalse(InProgressRailMembership.stays(book("b1", status: "Paused")))
        XCTAssertFalse(InProgressRailMembership.stays(book("b1", status: "Dropped")))
    }

    func testAShowLeavesWhenItIsFinishedOrCaughtUpOrChangedAndStaysWhenItHasMoreToWatch() {
        let watching = TVTrackingSurfacesTests.crown(watched: 4)
        XCTAssertTrue(InProgressRailMembership.stays(watching))
        // The next season starting is still In progress.
        XCTAssertTrue(InProgressRailMembership.stays(TVTrackingSurfacesTests.crown(watched: 20, upNext: (3, 1))))

        let completed = TVTrackingSurfacesTests.showItem(
            "1396", "The Crown",
            tv: TVTrackingSurfacesTests.showState(status: "Completed", watched: 10, aired: 10, finished: true)
        )
        XCTAssertFalse(InProgressRailMembership.stays(completed))
        let caughtUp = TVTrackingSurfacesTests.showItem(
            "1396", "The Crown",
            tv: TVTrackingSurfacesTests.showState(status: "In progress", watched: 6, aired: 6, caughtUp: true)
        )
        XCTAssertFalse(InProgressRailMembership.stays(caughtUp))
        let paused = TVTrackingSurfacesTests.showItem(
            "1396", "The Crown", tv: TVTrackingSurfacesTests.showState(status: "Paused", watched: 4, aired: 10, upNext: (2, 5))
        )
        XCTAssertFalse(InProgressRailMembership.stays(paused))
        // Not caught up but nothing aired is up next: the server's list leaves it out, so a write answer drops it too.
        let nothingOut = TVTrackingSurfacesTests.showItem(
            "1396", "The Crown", tv: TVTrackingSurfacesTests.showState(status: "In progress", watched: 6, aired: 6)
        )
        XCTAssertFalse(InProgressRailMembership.stays(nothingOut))
    }

    func testAnAnimeLeavesWhenItIsFinishedOrCaughtUp() {
        XCTAssertTrue(InProgressRailMembership.stays(anime("1")))
        XCTAssertFalse(InProgressRailMembership.stays(anime("1", status: "Completed", finished: true)))
        XCTAssertFalse(InProgressRailMembership.stays(anime("1", caughtUp: true)))
        XCTAssertFalse(InProgressRailMembership.stays(anime("1", status: "Dropped")))
        XCTAssertFalse(InProgressRailMembership.stays(anime("1", upNext: nil)))
    }

    // MARK: A write that finishes a title

    func testAQuickActionThatFinishesATitleRemovesItAtOnceAndTheFocusMovesToANeighbor() async throws {
        let items = [book("b1"), book("b2"), book("b3")]
        let home = makeHome()
        home.inProgressItems = items
        let ids = home.tiles.ids(for: .inProgress)
        home.tilesState.sync(ids, for: .inProgress)
        home.tilesState.openTile(.inProgress)
        home.tilesState.focus(ids[1])
        XCTAssertEqual(home.tiles.subtitle(for: .inProgress), "3 titles")

        // The server answers the page write with the book finished.
        tracking.bookResult = InProgressUpdatesTests.bookTracking(status: "Completed", pages: 476)
        let outcome = await home.runQuickAction(items[1])

        XCTAssertEqual(outcome, .saved)
        XCTAssertEqual(home.tiles.inProgress.map(\.id), [ids[0], ids[2]], "It left the rail without a reload")
        XCTAssertEqual(tracking.listCalls, 0, "...and without asking the server")
        XCTAssertEqual(home.tiles.subtitle(for: .inProgress), "2 titles")
        home.tilesState.sync(home.tiles.ids(for: .inProgress), for: .inProgress)
        XCTAssertEqual(home.tilesState.open, .inProgress)
        XCTAssertEqual(home.tilesState.focusID, ids[2], "The tile follows to the title after the one that left")
        XCTAssertTrue(home.inProgressNeedsReload, "The rail still re-sorts on its next visit")
    }

    func testAQuickActionThatKeepsATitleInProgressKeepsItsCard() async {
        let items = [book("b1"), book("b2")]
        let home = makeHome()
        home.inProgressItems = items
        tracking.bookResult = InProgressUpdatesTests.bookTracking(status: "In progress", pages: 120)

        _ = await home.runQuickAction(items[0])

        XCTAssertEqual(home.tiles.inProgress.map(\.id), items.map(\.id))
    }

    func testFinishingFromTheUpdateSheetAndPausingBothTakeTheCardOffTheRail() {
        let items = [book("b1"), book("b2"), book("b3")]
        let home = makeHome()
        home.inProgressItems = items

        home.progressUpdates.onUpdate(items[0].id, UserMediaState(isTracked: true, status: "Completed"))
        XCTAssertEqual(home.tiles.inProgress.map(\.id), [items[1].id, items[2].id])

        home.progressUpdates.onUpdate(items[1].id, UserMediaState(isTracked: true, status: "Paused"))
        XCTAssertEqual(home.tiles.inProgress.map(\.id), [items[2].id])

        // A save that only moves the progress leaves the card where it is.
        home.progressUpdates.onUpdate(
            items[2].id,
            UserMediaState(isTracked: true, status: "In progress", progress: ProgressState(kind: "pages", value: 200, max: 476, unit: "page"))
        )
        XCTAssertEqual(home.tiles.inProgress.map(\.id), [items[2].id])
        XCTAssertEqual(home.tiles.inProgress.first?.tracking.progress?.value, 200)
    }

    func testTheLastTitleLeavingEmptiesTheRailAndClosesAnOpenTile() async {
        let only = book("b1")
        let home = makeHome()
        await home.loadInProgress()
        home.inProgressItems = [only]
        home.tilesState.sync(home.tiles.ids(for: .inProgress), for: .inProgress)
        home.tilesState.openTile(.inProgress)

        home.progressUpdates.onUpdate(only.id, UserMediaState(isTracked: true, status: "Completed"))
        home.tilesState.sync(home.tiles.ids(for: .inProgress), for: .inProgress)

        XCTAssertTrue(home.tiles.inProgress.isEmpty)
        XCTAssertNil(home.tilesState.open)
        XCTAssertEqual(home.tiles.face(for: .inProgress), .offer("Find something"))
    }

    func testAShowSheetTickThatCatchesUpTheShowLeavesWhileAMidSeasonTickStays() throws {
        let crown = TVTrackingSurfacesTests.crown(watched: 4)
        let other = TVTrackingSurfacesTests.showItem(
            "99", "Other", tv: TVTrackingSurfacesTests.showState(status: "In progress", watched: 2, aired: 10, upNext: (1, 3))
        )
        let home = makeHome(enabled: ["tv"])
        home.inProgressItems = [crown, other]

        home.continueWatching.onUpdate(other.id, TVTrackingSurfacesTests.showState(status: "In progress", watched: 3, aired: 10, upNext: (1, 4)))
        XCTAssertEqual(home.tiles.inProgress.map(\.id), [crown.id, other.id])

        home.continueWatching.onUpdate(crown.id, TVTrackingSurfacesTests.showState(status: "In progress", watched: 10, aired: 10, caughtUp: true))
        XCTAssertEqual(home.tiles.inProgress.map(\.id), [other.id], "Caught up: it is not on the server's list either")

        home.continueWatching.onUpdate(other.id, TVTrackingSurfacesTests.showState(status: "Completed", watched: 10, aired: 10, finished: true))
        XCTAssertTrue(home.tiles.inProgress.isEmpty)
    }

    func testAnAnimeSheetTickThatFinishesTheAnimeLeaves() {
        let one = anime("1")
        let two = anime("2")
        let home = makeHome(enabled: ["anime"])
        home.inProgressItems = [one, two]

        home.continueWatching.onAnimeUpdate(
            one.media.ref,
            AnimeState(version: 2, inLibrary: true, status: "In progress", started: true, upNext: AnimeEpisodePointer(episodeNumber: 2))
        )
        XCTAssertEqual(home.tiles.inProgress.map(\.id), [one.id, two.id])

        home.continueWatching.onAnimeUpdate(
            one.media.ref,
            AnimeState(version: 3, inLibrary: true, status: "Completed", started: true, finished: true)
        )
        XCTAssertEqual(home.tiles.inProgress.map(\.id), [two.id])
    }

    func testFinishingOnATitlesPageTakesItOffTheRailBeforeTheReloadComesBack() async {
        let items = [book("b1"), book("b2")]
        let home = makeHome()
        home.inProgressItems = items
        // The title's page finished the first book: the tracking read says so.
        tracking.seasonStates["b1|-1"] = InProgressUpdatesTests.bookTracking(status: "Completed", pages: 476)
        tracking.items["book"] = [items[1]]

        await home.mediaStateDidChange(origin: UUID(), ref: items[0].media.ref)

        XCTAssertEqual(tracking.detailCalls, [items[0].media.ref])
        XCTAssertEqual(home.tiles.inProgress.map(\.id), [items[1].id])
    }

    func testATitlesPageThatLeavesItInProgressKeepsItsCardAndAWriteForNoCardReadsNothing() async {
        let items = [book("b1"), book("b2")]
        let home = makeHome()
        home.inProgressItems = items
        tracking.seasonStates["b1|-1"] = InProgressUpdatesTests.bookTracking(status: "In progress", pages: 300)
        tracking.items["book"] = items

        await home.mediaStateDidChange(origin: UUID(), ref: items[0].media.ref)
        XCTAssertEqual(home.tiles.inProgress.map(\.id), items.map(\.id))

        await home.mediaStateDidChange(origin: UUID(), ref: InProgressUpdatesTests.ref("book", "elsewhere"))
        XCTAssertEqual(tracking.detailCalls.count, 1, "A title that is not on the rail is not read")
    }

    func testHomesOwnWriteIsStillSkippedWhenItEchoes() async {
        let items = [book("b1")]
        let home = makeHome()
        home.inProgressItems = items
        await home.mediaStateDidChange(origin: home.continueWatching.changeOrigin, ref: items[0].media.ref)
        XCTAssertTrue(tracking.detailCalls.isEmpty)
        XCTAssertEqual(tracking.listCalls, 0)
    }

    // MARK: Friends

    func testFriendsWithAPostInTheFeedComeFirstNewestPostFirstThenTheRestAsListed() throws {
        let following = [user(1, "ana"), user(2, "bo"), user(3, "cy"), user(4, "di")]
        let feed = [try post(10, by: 3, "cy"), try post(11, by: 1, "ana"), try post(12, by: 3, "cy")]

        let faces = HomeFriendsModel.order(following, feed: feed)

        XCTAssertEqual(faces.map(\.username), ["cy", "ana", "bo", "di"])
        XCTAssertEqual(HomeFriendsModel.order(following, feed: []).map(\.username), ["ana", "bo", "cy", "di"])
        XCTAssertTrue(HomeFriendsModel.order([], feed: feed).isEmpty)
    }

    func testTheFriendsRowLoadsWithHomeFollowsTheFeedsOrderAndRefreshesOnAFollowChange() async throws {
        social.following = [user(1, "ana"), user(2, "bo")]
        activity.feedPages[nil] = ActivityCursorResponse(nextCursor: nil, previousCursor: nil, results: [try post(10, by: 2, "bo")])
        let home = makeHome(extras: true)
        XCTAssertTrue(home.friends.faces.isEmpty, "Nothing shows until it has loaded")

        await home.load()
        XCTAssertEqual(home.friends.faces.map(\.username), ["bo", "ana"])
        XCTAssertEqual(social.followListCalls, 1)

        social.following = [user(1, "ana"), user(2, "bo"), user(5, "ed")]
        await home.followsDidChange()
        XCTAssertEqual(home.friends.faces.map(\.username), ["bo", "ana", "ed"])
        XCTAssertEqual(social.followListCalls, 2)

        await home.reload()
        XCTAssertEqual(social.followListCalls, 3, "A pull to refresh reads it again")
    }

    func testAFriendsReadThatFailsLeavesTheRowAsItWasAndHomeWithoutExtrasReadsNothing() async {
        social.following = [user(1, "ana")]
        let home = makeHome(extras: true)
        await home.load()
        XCTAssertEqual(home.friends.faces.map(\.username), ["ana"])

        social.failure = APIError.httpStatus(500, nil)
        await home.loadFriends()
        XCTAssertEqual(home.friends.faces.map(\.username), ["ana"])

        let plain = makeHome(extras: false)
        await plain.load()
        XCTAssertTrue(plain.friends.faces.isEmpty)
        XCTAssertEqual(social.followListCalls, 2, "Only the home that makes the extra reads asked")
    }

    func testTheFriendsAreAskedForThePeopleYouFollowNotYourFollowers() async {
        social.following = [user(1, "ana")]
        let home = makeHome(extras: true)
        await home.load()
        XCTAssertEqual(social.lastFollowers, false)
        XCTAssertEqual(social.lastUsername, home.profile?.username)
    }

    // MARK: The page top, as the source says it

    func testTheFacesAre22PointsWithAOnePointRingAndFivePointsBetween() {
        typealias S = HomeFriendsSpec
        XCTAssertEqual(S.faceSide, 22)
        XCTAssertEqual(S.gap, 5)
        XCTAssertEqual(S.ring, 1)
        // Shorter than the Friends heading's 26 pt line, so the faces sit on its center line.
        XCTAssertLessThan(S.faceSide, HomePlastinate.Text.friendsLine)
    }

    func testTheHeaderGivesItsRoomToAnOpenTileAndAnimatesWithTheTilesCurve() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Spine/Features/Home", isDirectory: true)
        let top = try String(contentsOf: sources.appendingPathComponent("HomeTop.swift"), encoding: .utf8)
        XCTAssertTrue(top.contains("TileMotion.frame(closing: !open, reduceMotion: reduceMotion)"), "under the tile's own curve, opening and closing")
        XCTAssertTrue(top.contains("HomeHeaderLayout.openHeight"), "open, the tile starts where it always did")
        // HomeTop's own body does not read the open tile, or opening one would redraw the whole page top.
        let body = try XCTUnwrap(top.range(of: "var body: some View {"))
        let end = try XCTUnwrap(top.range(of: "enum Phase: Equatable"))
        XCTAssertFalse(String(top[body.upperBound ..< end.lowerBound]).contains("tilesState.open"))
    }

    // MARK: The picture, header and closed row, where the design puts them

    func testTheHeaderIsCenteredOnThePageAndHangsItsLinesFromTheMark() {
        let layout = HomeHeaderLayout(width: 430, topInset: 0)
        XCTAssertEqual(layout.wordTop, 231, accuracy: 0.001)
        XCTAssertEqual(layout.baseline, 299.8, accuracy: 0.001)
        XCTAssertEqual(layout.unit, 43.2 / 528, accuracy: 0.00001)
        XCTAssertEqual(layout.dateTop, 211, accuracy: 0.001)
        XCTAssertEqual(layout.avatarTop, 165, accuracy: 0.001)
        XCTAssertEqual(layout.rowTop, layout.tail.y + 72, accuracy: 0.001, "the posters sit 72 pt under the prongs")
        XCTAssertEqual(layout.rowTop, 391.3, accuracy: 0.1)
        // The word's ink, from the "H"'s left edge to the "e"'s right edge, is centered on the page.
        let inkLeft = layout.hLeft + HomeHeaderLayout.hInk.minX
        let inkRight = layout.meLeft + HomeHeaderLayout.meInk.maxX
        XCTAssertEqual((inkLeft + inkRight) / 2, 215, accuracy: 0.01)
        // So the mark sits left of the middle, by how much the word needs, and the avatar and date are on the middle.
        XCTAssertLessThan(layout.markRect.midX, 215)
        XCTAssertEqual(layout.avatarLeft + HomeHeaderLayout.avatarSize / 2, 215, accuracy: 0.001)
        // "H" ends a point before the mark and "me" starts a point after it.
        XCTAssertEqual(layout.hLeft + HomeHeaderLayout.hBoxWidth, layout.markRect.minX - 1, accuracy: 0.001)
        XCTAssertEqual(layout.meLeft, layout.markRect.maxX + 1, accuracy: 0.001)
        // Everything that hangs off the mark moves with it.
        XCTAssertEqual(layout.leftWing.x, layout.markRect.midX - 318 * layout.unit, accuracy: 0.001)
        XCTAssertEqual(layout.rightWing.x, layout.markRect.midX + 318 * layout.unit, accuracy: 0.001)
        XCTAssertEqual(layout.tail.x, layout.markRect.midX, accuracy: 0.001)
        XCTAssertEqual(layout.leftWing.y, 301, accuracy: 0.1)
        XCTAssertEqual(layout.tail.y, 319.3, accuracy: 0.1)
    }

    func testTheWordStaysCenteredAndTheHeaderMovesWithTheStatusBarAtEveryWidth() {
        for width in [375.0, 393, 402, 430, 440] {
            let layout = HomeHeaderLayout(width: width, topInset: 59)
            let inkLeft = layout.hLeft + HomeHeaderLayout.hInk.minX
            let inkRight = layout.meLeft + HomeHeaderLayout.meInk.maxX
            XCTAssertEqual((inkLeft + inkRight) / 2, width / 2, accuracy: 0.01, "\(width)")
            XCTAssertEqual(layout.wordTop + 59, 231 * width / 430, accuracy: 0.001, "\(width)")
            XCTAssertGreaterThan(layout.avatarTop, 0, "\(width)")
            XCTAssertEqual(layout.restHeight, layout.rowTop)
        }
    }

    func testThePictureStripIsTwoThirdsOfTheWidthAndTheMeltRunsTheWholePage() {
        XCTAssertEqual(HomeTopArtSpec.stripHeight(width: 430), 286.67, accuracy: 0.01)
        XCTAssertEqual(HomeBackdropArt.meltTop(0), -220)
        XCTAssertEqual(HomeBackdropArt.meltTop(3), 1100)
        // Enough copies to reach past the bottom of any page, however long the feed grows.
        for height in [900.0, 2600, 12000] {
            let copies = HomeBackdropArt.meltCopies(pageHeight: height)
            XCTAssertGreaterThanOrEqual(HomeBackdropArt.meltTop(copies - 1) + HomeBackdropArt.meltSize.height, height)
        }
        XCTAssertEqual(HomeBackdropArt.meltCopies(pageHeight: 0), 0)
        // Darker down the page, 0.55 to 0.28, and no darker than that past 2,600 pt.
        XCTAssertEqual(HomeBackdropArt.meltBrightness(top: 0), 0.55, accuracy: 0.0001)
        XCTAssertEqual(HomeBackdropArt.meltBrightness(top: 2600), 0.28, accuracy: 0.0001)
        XCTAssertEqual(HomeBackdropArt.meltBrightness(top: 9000), 0.28, accuracy: 0.0001)
        // The first copy is solid; the rest fade in over the one before and alternate between upright and flipped.
        XCTAssertEqual(HomeBackdropArt.meltVariant(0), .solid)
        XCTAssertEqual(
            (1 ... 4).map(HomeBackdropArt.meltVariant),
            [.fadedInFlipped, .fadedIn, .fadedInFlipped, .fadedIn]
        )
    }

    func testTheMeltCopiesOverlapByExactlyTheWidthTheyFadeInOver() {
        let overlap = HomeBackdropArt.meltSize.height - HomeBackdropArt.meltStep
        XCTAssertEqual(overlap, 260)
        // A later copy's alpha rises from 0 at its top to 1 where the copy before it ends.
        let fade = overlap / HomeBackdropArt.meltSize.height
        XCTAssertEqual(HomeMeltProcessor.alpha(variant: .fadedIn, at: 0), 0)
        XCTAssertEqual(HomeMeltProcessor.alpha(variant: .fadedIn, at: Double(fade)), 1, accuracy: 0.0001)
        XCTAssertEqual(HomeMeltProcessor.alpha(variant: .fadedInFlipped, at: 0.9), 1)
        XCTAssertEqual(HomeMeltProcessor.alpha(variant: .solid, at: 0), 1)
        // The strip is solid down to 40 % of its height and nothing at the bottom.
        XCTAssertEqual(HomeStripProcessor.alpha(at: 0.4), 1)
        XCTAssertEqual(HomeStripProcessor.alpha(at: 1), 0, accuracy: 0.0001)
        XCTAssertEqual(HomeStripProcessor.light(at: 0.55), 1)
        XCTAssertEqual(HomeStripProcessor.light(at: 1), 0.6, accuracy: 0.0001)
    }

    func testTheClosedRowGroupsAreAsWideAsTheDesignSaysAtEveryWidth() {
        for (screen, poster) in [(430.0, 55.67), (393, 49.5)] {
            let content = screen - 32
            XCTAssertEqual(HomeDesign.Metric.stripPosterWidth(contentWidth: content), poster, accuracy: 0.01, "\(screen)")
        }
    }

    func testTheUpNextPlatesWordsAreTheDesignsShortDateAndEpisodeCode() {
        XCTAssertEqual(UpNextPresentation.shortDate("2026-11-27"), "11/27")
        XCTAssertEqual(UpNextPresentation.shortDate("2026-12-05"), "12/5")
        XCTAssertEqual(UpNextPresentation.shortDate("later"), "")
    }

    func testTheGapsUnderTheClosedRowAreTightened() {
        XCTAssertEqual(HomeSectionSpec.rowToNext, 44)
        XCTAssertEqual(HomeSectionSpec.upNextToFriends, 28)
        XCTAssertEqual(HomeFeedSpec.friendsToFirstDay, 16)
        XCTAssertEqual(HomeFeedSpec.dayWordToPost, 10)
        XCTAssertEqual(HomeFeedSpec.postGap, 10, "between rails")
        // A day's last rail to the next day's label.
        XCTAssertEqual(HomeFeedSpec.postGap + HomeFeedSpec.dayEndGap, 22)
        XCTAssertEqual(HomeFeedSpec.railLeft, 44)
        // The plate: 10 + 16 + 6 + 42 + 2 + 11 + 9 + 10.
        XCTAssertEqual(HomeSectionSpec.upNextHeight, 106)
    }
}

// MARK: - Test doubles

private final class FriendsSocialRepository: SocialRepository, @unchecked Sendable {
    var following: [SocialUser] = []
    var failure: Error?
    private(set) var followListCalls = 0
    private(set) var lastFollowers: Bool?
    private(set) var lastUsername: String?

    func followList(username: String, followers: Bool, page: String?) async throws -> PagedResponse<SocialUser> {
        followListCalls += 1
        lastFollowers = followers
        lastUsername = username
        if let failure { throw failure }
        return PagedResponse(count: following.count, next: nil, previous: nil, results: following)
    }

    func searchUsers(query: String) async throws -> [SocialUser] { fatalError("Not used") }
    func follow(username: String) async throws -> FollowState { fatalError("Not used") }
    func unfollow(username: String) async throws { fatalError("Not used") }
    func followRequests() async throws -> [FollowRequest] { fatalError("Not used") }
    func answerFollowRequest(id: Int, accept: Bool) async throws { fatalError("Not used") }
    func removeFollower(username: String) async throws { fatalError("Not used") }
    func block(username: String) async throws { fatalError("Not used") }
    func unblock(username: String) async throws { fatalError("Not used") }
    func report(username: String) async throws { fatalError("Not used") }
    func registerPushDevice(_ registration: PushDeviceRegistration) async throws { fatalError("Not used") }
    func unregisterPushDevice(token: String) async throws { fatalError("Not used") }
}
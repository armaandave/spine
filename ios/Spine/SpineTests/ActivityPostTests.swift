import XCTest
@testable import Spine

final class ActivityPostTests: XCTestCase {
    private func activity(_ json: String) throws -> ActivityItem {
        try JSONDecoder.api.decode(ActivityItem.self, from: Data(json.utf8))
    }

    private func log(
        id: Int = 7,
        day: String = "2026-11-01",
        hasLiked: Bool = false,
        likeCount: Int = 2,
        commentCount: Int = 1,
        rating: String? = "4.5",
        liked: Bool = true,
        isRewatch: Bool = false,
        mediaType: String = "movie"
    ) throws -> ActivityItem {
        try activity("""
        {
          "id": \(id), "type": "diary_created", "created_at": "2026-11-01T12:00:00Z", "consumed_at": "\(day)",
          "actor": {"id": 2, "username": "maya", "display_name": "Maya", "avatar_url": null},
          "media": {"ref": {"source": "tmdb", "media_type": "\(mediaType)", "media_id": "1"}, "title": "Past Lives"},
          "person": null,
          "object": {
            "type": "diary", "id": \(id), "rating": \(rating.map { "\"\($0)\"" } ?? "null"), "liked": \(liked),
            "is_rewatch": \(isRewatch)
          },
          "viewer": {"can_view": true, "has_liked": \(hasLiked)},
          "like_count": \(likeCount), "comment_count": \(commentCount),
          "review_title": "", "review": "Wrecked me.", "contains_spoilers": true
        }
        """)
    }

    private func progress(
        id: Int = 9,
        day: String = "2026-11-01",
        summary: String = "watched 4 episodes",
        mediaId: String = "2"
    ) throws -> ActivityItem {
        try activity("""
        {
          "id": -\(id), "type": "progress_updated", "created_at": "2026-11-01T12:00:00Z", "consumed_at": "\(day)",
          "actor": {"id": 3, "username": "jonah", "display_name": "Jonah", "avatar_url": null},
          "media": {"ref": {"source": "tmdb", "media_type": "tv", "media_id": "\(mediaId)"}, "title": "Severance"},
          "person": null,
          "object": {"type": "progress_day", "id": \(id), "summary": "\(summary)", "label": "4 episodes"},
          "viewer": {"can_view": true, "has_liked": false},
          "like_count": 0, "comment_count": 0
        }
        """)
    }

    // MARK: The wire shape

    func testALogDecodesItsReviewAndEngagement() throws {
        let item = try log(hasLiked: true)

        XCTAssertEqual(item.post, .log(7))
        XCTAssertEqual(item.engagement, PostEngagement(hasLiked: true, likeCount: 2, commentCount: 1))
        XCTAssertEqual(item.review, "Wrecked me.")
        XCTAssertEqual(item.containsSpoilers, true)
        XCTAssertEqual(ActivityFeedPresentation.reviewText(for: item), "Wrecked me.")
        // The author's own heart on the title isn't a like of the post.
        XCTAssertEqual(item.object.liked, true)
    }

    func testAnOlderServersPostHasNoLikesOrReview() throws {
        let item = try activity("""
        {
          "id": 7, "type": "diary_created", "created_at": null,
          "actor": {"id": 2, "username": "maya", "display_name": "Maya", "avatar_url": null},
          "media": null, "person": null,
          "object": {"type": "diary", "id": 7}
        }
        """)

        XCTAssertEqual(item.engagement, PostEngagement(hasLiked: false, likeCount: 0, commentCount: 0))
        XCTAssertNil(ActivityFeedPresentation.reviewText(for: item))
    }

    func testAProgressPostOpensItsOwnPage() throws {
        let item = try progress()

        XCTAssertEqual(item.post, .progress(9))
        XCTAssertEqual(ActivityDestination.resolve(item), .progress(9))
        XCTAssertEqual(ActivityFeedPresentation.destinationHint(for: item), "Opens this progress")
    }

    func testAProgressPostsDetailIsItsSummary() throws {
        XCTAssertEqual(ActivityFeedPresentation.progressHeadline(for: try progress()), "Watched 4 episodes")
        XCTAssertEqual(
            ActivityFeedPresentation.progressHeadline(for: try progress(summary: "started reading")),
            "Started reading"
        )
    }

    // MARK: Rows

    func testALogsMarksAreItsStarsAndHeartWithNoReviewMark() throws {
        let summary = ActivityFeedPresentation.ratingSummary(for: try log())

        XCTAssertEqual(summary.starSymbols.count, 5)
        XCTAssertEqual(summary.starSymbols.last, "star.leadinghalf.filled")
        XCTAssertTrue(summary.liked)
        XCTAssertFalse(summary.hasReview, "The review has its own line")
    }

    func testAPostsPageCountsItsComments() {
        XCTAssertEqual(PostCommentsSection.countText(1), "1 comment")
        XCTAssertEqual(PostCommentsSection.countText(3), "3 comments")
    }

    func testAFeedRowReadsOutItsCounts() {
        XCTAssertEqual(
            PostEngagementSummary.accessibilityText(for: PostEngagement(hasLiked: false, likeCount: 1, commentCount: 3)),
            "1 like, 3 comments"
        )
        XCTAssertEqual(
            PostEngagementSummary.accessibilityText(for: PostEngagement(hasLiked: false, likeCount: 0, commentCount: 1)),
            "0 likes, 1 comment"
        )
    }

    func testTheRewatchMarkShowsOnlyOnARewatch() throws {
        XCTAssertFalse(ActivityFeedPresentation.isRewatch(try log()))
        XCTAssertTrue(ActivityFeedPresentation.isRewatch(try log(isRewatch: true)))
        XCTAssertFalse(ActivityFeedPresentation.isRewatch(try progress()))
    }

    func testALogWithMarksShowsThemUnderItsTitle() throws {
        XCTAssertNil(ActivityFeedPresentation.statusText(for: try log()))
        XCTAssertNil(ActivityFeedPresentation.statusText(for: try log(rating: nil, liked: true)))
        XCTAssertNil(ActivityFeedPresentation.statusText(for: try log(rating: nil, liked: false, isRewatch: true)))
    }

    func testAPostWithNoMarksSaysWhatItIsUnderItsTitle() throws {
        XCTAssertEqual(ActivityFeedPresentation.statusText(for: try progress()), "Watched 4 episodes")
        XCTAssertEqual(ActivityFeedPresentation.statusText(for: try progress(summary: "started reading")), "Started reading")
        XCTAssertEqual(ActivityFeedPresentation.statusText(for: try log(rating: nil, liked: false)), "Logged a movie")
        XCTAssertEqual(
            ActivityFeedPresentation.statusText(for: try log(rating: nil, liked: false, mediaType: "music")),
            "Listened to an album"
        )
    }

    // MARK: The feed

    @MainActor
    private func loadedFeed(_ items: [ActivityItem], repository: FakePostRepository) async -> ActivityFeedViewModel {
        repository.feed = items
        let viewModel = ActivityFeedViewModel(username: nil, activityRepository: repository, onUnauthorized: {})
        await viewModel.load()
        return viewModel
    }

    @MainActor
    func testAPostsPageUpdatesTheFeedInPlace() async throws {
        let viewModel = await loadedFeed([try log(), try progress()], repository: FakePostRepository())

        viewModel.apply(PostEngagement(hasLiked: true, likeCount: 1, commentCount: 3), to: .progress(9))

        XCTAssertEqual(viewModel.items[1].engagement.commentCount, 3)
        XCTAssertEqual(viewModel.items[0].engagement.commentCount, 1, "other posts stay as they were")
    }

    @MainActor
    func testARefreshDuringAPageLoadDropsThatPage() async throws {
        let repository = FakePostRepository()
        let viewModel = ActivityFeedViewModel(username: nil, activityRepository: repository, onUnauthorized: {})
        repository.feedResponses = [
            ActivityCursorResponse(nextCursor: "https://example.com/?cursor=two", previousCursor: nil, results: [try log(id: 1)]),
            ActivityCursorResponse(nextCursor: nil, previousCursor: nil, results: [try log(id: 2)]),
            ActivityCursorResponse(nextCursor: nil, previousCursor: nil, results: [try log(id: 3)]),
        ]
        await viewModel.load()
        repository.beforeFeedResponse = { [weak viewModel] in
            repository.beforeFeedResponse = nil
            await viewModel?.load()
        }

        await viewModel.loadNextPage()

        XCTAssertEqual(viewModel.items.map(\.id), [3], "The refreshed first page stands; the older page 2 is dropped")
    }

    // MARK: A post's page

    private func comment(
        _ id: Int,
        by username: String = "maya",
        canDelete: Bool = true,
        replyingTo parentId: Int? = nil
    ) -> PostComment {
        PostComment(
            id: id,
            user: UserSummary(id: id, username: username, displayName: username, avatarUrl: nil),
            body: "Comment \(id)",
            createdAt: "2026-11-01T12:00:00Z",
            canDelete: canDelete,
            parentId: parentId
        )
    }

    @MainActor
    private func model(_ repository: FakePostRepository) -> PostEngagementModel {
        PostEngagementModel(post: .log(7), repository: repository, onUnauthorized: {})
    }

    @MainActor
    func testSendingAddsTheCommentClearsTheBoxAndTellsTheFeed() async {
        let repository = FakePostRepository()
        repository.nextComment = comment(5)
        let model = model(repository)
        model.seed(PostEngagement(hasLiked: false, likeCount: 0, commentCount: 0))
        model.draft = "  Finally!  "
        let told = expectation(forNotification: .activityPostDidChange, object: nil) { notification in
            ActivityPostChange.parse(notification)?.engagement.commentCount == 1
        }

        await model.send()

        XCTAssertEqual(repository.sent, ["Finally!"])
        XCTAssertEqual(model.comments.map(\.id), [5])
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.sentCount, 1)
        await fulfillment(of: [told], timeout: 1)
    }

    @MainActor
    func testWhatsTypedWhileSendingIsKept() async {
        let repository = FakePostRepository()
        repository.nextComment = comment(5)
        let model = model(repository)
        model.draft = "First"
        repository.whileAdding = { model.draft = "Second" }

        await model.send()

        XCTAssertEqual(repository.sent, ["First"])
        XCTAssertEqual(model.draft, "Second")
    }

    @MainActor
    func testASlowLoadDoesntEraseACommentJustSent() async {
        let repository = FakePostRepository()
        repository.nextComment = comment(5)
        repository.comments = [comment(1)]
        let model = model(repository)
        model.draft = "Sent before the load came back"
        repository.whileLoadingComments = { await model.send() }

        await model.loadComments()

        XCTAssertEqual(model.comments.map(\.id), [1, 5])
        XCTAssertEqual(model.engagement.commentCount, 2)
    }

    @MainActor
    func testACommentOfYoursSomeoneDeletedGoesOnTheNextLoad() async {
        let repository = FakePostRepository()
        repository.nextComment = comment(5)
        let model = model(repository)
        model.draft = "Gone soon"
        await model.send()

        await model.loadComments()

        XCTAssertEqual(model.comments.map(\.id), [])
        XCTAssertEqual(model.engagement.commentCount, 0)
    }

    @MainActor
    func testASpoilerLogBlursOthersCommentsButNotYourOwn() async {
        let repository = FakePostRepository()
        repository.comments = [comment(1)]
        repository.nextComment = comment(5)
        let model = model(repository)
        await model.loadComments()
        model.draft = "No spoilers, watching tonight"
        await model.send()

        let threads = model.spoilerThreads()
        XCTAssertEqual(threads.blurred.map(\.comment.id), [1])
        XCTAssertEqual(threads.sent.map(\.comment.id), [5])
    }

    @MainActor
    func testCommentsLoadOnReturnIfLeavingCancelledThem() async {
        let repository = FakePostRepository()
        repository.commentsError = CancellationError()
        let model = model(repository)

        await model.loadCommentsIfNeeded()
        XCTAssertNil(model.commentsErrorMessage, "Leaving the page isn't a failure")

        repository.commentsError = nil
        repository.comments = [comment(1)]
        await model.loadCommentsIfNeeded()
        XCTAssertEqual(model.comments.map(\.id), [1])

        repository.comments = []
        await model.loadCommentsIfNeeded()
        XCTAssertEqual(model.comments.map(\.id), [1], "Once loaded, coming back doesn't load them again")
    }

    @MainActor
    func testAFailedSendKeepsTheDraft() async {
        let repository = FakePostRepository()
        repository.nextComment = nil
        let model = model(repository)
        model.draft = "Keep me"

        await model.send()

        XCTAssertEqual(model.draft, "Keep me")
        XCTAssertNotNil(model.actionErrorMessage)
        XCTAssertTrue(model.comments.isEmpty)
    }

    /// The failed send may have posted, so the draft goes again under the same ID; the next comment has its own.
    @MainActor
    func testADraftThatCameBackIsSentUnderTheSameID() async {
        let repository = FakePostRepository()
        let model = model(repository)
        model.draft = "Finally"
        await model.send()
        model.draft = "Finally!"
        await model.send()
        repository.nextComment = comment(5)
        await model.send()
        model.draft = "Another"
        await model.send()

        XCTAssertEqual(repository.mutationIds.count, 4)
        XCTAssertEqual(Set(repository.mutationIds.prefix(3)).count, 1)
        XCTAssertNotEqual(repository.mutationIds[3], repository.mutationIds[2])
    }

    @MainActor
    func testADraftChangedAfterItPostedShowsThePostedCommentAndGoesNextAsItsOwn() async {
        let repository = FakePostRepository()
        let model = model(repository)
        model.draft = "Finally"
        await model.send()
        repository.addError = APIError.httpStatus(409, #"{"error": {"code": "mutation_reused", "message": "Already posted."}}"#)
        repository.comments = [comment(5)]
        model.draft = "Finally!"
        await model.send()

        XCTAssertEqual(model.comments.map(\.id), [5])
        XCTAssertEqual(model.draft, "Finally!")
        XCTAssertEqual(model.actionErrorMessage, "Already posted.")

        await model.send()
        XCTAssertEqual(repository.mutationIds[0], repository.mutationIds[1])
        XCTAssertNotEqual(repository.mutationIds[1], repository.mutationIds[2])
    }

    @MainActor
    func testAnEmptyDraftCantBeSent() async {
        let repository = FakePostRepository()
        let model = model(repository)
        model.draft = "   "

        XCTAssertFalse(model.canSend)
        await model.send()

        XCTAssertTrue(repository.sent.isEmpty)
    }

    @MainActor
    func testLoadingCommentsCorrectsTheCount() async {
        let repository = FakePostRepository()
        repository.comments = [comment(1), comment(2)]
        let model = model(repository)
        model.seed(PostEngagement(hasLiked: false, likeCount: 0, commentCount: 5))

        await model.loadComments()

        XCTAssertEqual(model.comments.map(\.id), [1, 2])
        XCTAssertEqual(model.engagement.commentCount, 2)
    }

    @MainActor
    func testDeletingRemovesTheComment() async {
        let repository = FakePostRepository()
        repository.comments = [comment(1), comment(2)]
        let model = model(repository)
        await model.loadComments()

        await model.delete(comment(1))

        XCTAssertEqual(repository.deleted, [1])
        XCTAssertEqual(model.comments.map(\.id), [2])
        XCTAssertEqual(model.engagement.commentCount, 1)
    }

    // MARK: Replies

    func testACommentDecodesWhatItReplies() throws {
        let json = """
        {"id": 3, "user": {"id": 1, "username": "maya", "display_name": "Maya", "avatar_url": null},
         "body": "", "created_at": null, "can_delete": false, "parent_id": 1, "is_deleted": true}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(PostComment.self, from: Data(json.utf8))

        XCTAssertEqual(decoded.parentId, 1)
        XCTAssertTrue(decoded.deleted)
    }

    func testRepliesGroupUnderTheirComment() {
        let threads = PostCommentThread.threads(from: [
            comment(1), comment(2, replyingTo: 1), comment(3), comment(4, replyingTo: 1), comment(5, replyingTo: 99),
        ])

        XCTAssertEqual(threads.map(\.id), [1, 3, 5], "a reply whose comment isn't here stands on its own")
        XCTAssertEqual(threads[0].replies.map(\.id), [2, 4])
    }

    @MainActor
    func testAReplySendsItsCommentAndOpensItsThread() async {
        let repository = FakePostRepository()
        repository.comments = [comment(1)]
        repository.nextComment = comment(5, replyingTo: 1)
        let model = model(repository)
        await model.loadComments()

        model.reply(to: comment(1))
        XCTAssertEqual(model.replyRequestCount, 1, "the box takes the keyboard")
        XCTAssertEqual(model.draft, "", "a reply to a comment needs no name")
        model.draft = "Same"
        await model.send()

        XCTAssertEqual(repository.sentParents, [1])
        XCTAssertNil(model.replyingTo)
        XCTAssertTrue(model.expandedThreads.contains(1), "so your reply is in view")
        XCTAssertEqual(model.engagement.commentCount, 2)
    }

    @MainActor
    func testReplyingToAReplyNamesItsAuthor() {
        let model = model(FakePostRepository())

        model.reply(to: comment(2, by: "sam", replyingTo: 1))
        XCTAssertEqual(model.draft, "@sam ")

        model.reply(to: comment(2, by: "sam", replyingTo: 1))
        XCTAssertEqual(model.draft, "@sam ", "not named twice")

        model.cancelReply()
        XCTAssertNil(model.replyingTo)
        XCTAssertEqual(model.draft, "", "the name goes with the reply")
    }

    @MainActor
    func testReplyingToSomeoneElseSwapsTheName() {
        let model = model(FakePostRepository())
        model.reply(to: comment(2, by: "sam", replyingTo: 1))
        model.draft += "agreed"

        model.reply(to: comment(3, by: "joe", replyingTo: 1))
        XCTAssertEqual(model.draft, "@joe agreed")

        model.reply(to: comment(1, by: "maya"))
        XCTAssertEqual(model.draft, "agreed", "a top-level comment needs no name")
        XCTAssertEqual(model.replyingTo?.id, 1)
    }

    @MainActor
    func testCancellingAReplyKeepsWhatWasTyped() {
        let model = model(FakePostRepository())
        model.reply(to: comment(2, by: "sam", replyingTo: 1))
        model.draft += "agreed"

        model.cancelReply()

        XCTAssertEqual(model.draft, "agreed")
    }

    @MainActor
    func testAFailedReplyStaysAReply() async {
        let repository = FakePostRepository()
        let model = model(repository)
        model.reply(to: comment(1))
        model.draft = "Same"

        await model.send()

        XCTAssertEqual(model.replyingTo?.id, 1)
        XCTAssertEqual(model.draft, "Same")
    }

    @MainActor
    func testDeletingACommentWithRepliesLeavesAPlaceholder() async {
        let repository = FakePostRepository()
        repository.comments = [comment(1), comment(2, replyingTo: 1)]
        let model = model(repository)
        await model.loadComments()

        await model.delete(comment(1))

        XCTAssertEqual(model.comments.map(\.id), [1, 2])
        XCTAssertTrue(model.comments[0].deleted)
        XCTAssertFalse(model.comments[0].canDelete)
        XCTAssertEqual(model.engagement.commentCount, 1)

        await model.delete(comment(2, replyingTo: 1))

        XCTAssertTrue(model.comments.isEmpty, "the placeholder goes with its last reply")
        XCTAssertEqual(model.engagement.commentCount, 0)
    }

    @MainActor
    func testAPlaceholderDoesntCount() async {
        let repository = FakePostRepository()
        var deleted = comment(1)
        deleted.isDeleted = true
        repository.comments = [deleted, comment(2, replyingTo: 1)]
        let model = model(repository)

        await model.loadComments()

        XCTAssertEqual(model.engagement.commentCount, 1)
    }

    @MainActor
    func testSendingAfterAFailedLoadKeepsThePostsCount() async {
        let repository = FakePostRepository()
        repository.commentsError = URLError(.timedOut)
        repository.nextComment = comment(9)
        let model = model(repository)
        model.seed(PostEngagement(hasLiked: false, likeCount: 0, commentCount: 5))
        await model.loadComments()

        model.draft = "Hi"
        await model.send()

        XCTAssertEqual(model.comments.map(\.id), [9])
        XCTAssertEqual(model.engagement.commentCount, 6)
        XCTAssertNotNil(model.commentsErrorMessage, "the retry stays until the others load")
    }

    @MainActor
    func testAFailedLikeKeepsACommentSentMeanwhile() async {
        let repository = FakePostRepository()
        repository.nextComment = comment(9)
        let model = model(repository)
        model.seed(PostEngagement(hasLiked: false, likeCount: 3, commentCount: 2))
        model.draft = "Hi"
        repository.whileLiking = { await model.send() }
        repository.likeResult = .failure(URLError(.timedOut))

        await model.toggleLike()

        XCTAssertEqual(model.engagement, PostEngagement(hasLiked: false, likeCount: 3, commentCount: 3))
    }

    func testTheProfileRailShowsADaysLogOverItsProgress() throws {
        let newestProgress = try progress(mediaId: "1")
        let log = try log(mediaType: "tv")

        XCTAssertEqual(ProfileRecentActivityRailModel.items(from: [newestProgress, log]).map(\.id), [log.id])
    }

    func testTheProfileRailKeepsANewerDaysProgressOverAnOlderLog() throws {
        let newestProgress = try progress(day: "2026-11-02", mediaId: "1")
        let log = try log(mediaType: "tv")

        XCTAssertEqual(ProfileRecentActivityRailModel.items(from: [newestProgress, log]).map(\.id), [newestProgress.id])
    }

    @MainActor
    func testAFailedLikeOnThePageGoesBack() async {
        let repository = FakePostRepository()
        repository.likeResult = .failure(URLError(.timedOut))
        let model = model(repository)
        model.seed(PostEngagement(hasLiked: false, likeCount: 3, commentCount: 0))

        await model.toggleLike()

        XCTAssertEqual(model.engagement, PostEngagement(hasLiked: false, likeCount: 3, commentCount: 0))
        XCTAssertNotNil(model.actionErrorMessage)
    }

    // MARK: Tags on someone else's log

    @MainActor
    func testATagOnSomeoneElsesLogOpensTheirTagPage() {
        let repository = OwnerRecordingDiaryRepository()
        let maya = UserSummary(id: 2, username: "maya", displayName: "Maya", avatarUrl: nil)

        _ = DiaryLogDetailView.tagRepository(for: maya, base: repository, currentUserId: 1)

        XCTAssertEqual(repository.owners, ["maya"])
    }

    @MainActor
    func testATagOnYourOwnLogStaysYours() {
        let repository = OwnerRecordingDiaryRepository()
        let me = UserSummary(id: 1, username: "me", displayName: "Me", avatarUrl: nil)

        _ = DiaryLogDetailView.tagRepository(for: me, base: repository, currentUserId: 1)

        XCTAssertTrue(repository.owners.isEmpty)
    }
}

private final class FakePostRepository: ActivityRepository {
    var feed: [ActivityItem] = []
    /// Answered in order, when a test scripts its pages; otherwise `feed`.
    var feedResponses: [ActivityCursorResponse] = []
    var beforeFeedResponse: (() async -> Void)?
    var commentsError: Error?
    var whileLoadingComments: (() async -> Void)?
    var whileAdding: (() -> Void)?
    var whileLiking: (() async -> Void)?
    var likeResult: Result<LikeState, Error> = .success(LikeState(liked: true, likeCount: 1))
    var likes: [(post: ActivityPostRef, liked: Bool)] = []
    var comments: [PostComment] = []
    var nextComment: PostComment?
    var sent: [String] = []
    var sentParents: [Int?] = []
    var addError: Error = URLError(.notConnectedToInternet)
    var mutationIds: [UUID] = []
    var deleted: [Int] = []

    func userActivity(username _: String, limit _: Int) async throws -> [ActivityItem] {
        []
    }

    func feedPage(pageSize _: Int, cursorLink _: String?) async throws -> ActivityCursorResponse {
        guard !feedResponses.isEmpty else {
            return ActivityCursorResponse(nextCursor: nil, previousCursor: nil, results: feed)
        }
        let response = feedResponses.removeFirst()
        await beforeFeedResponse?()
        return response
    }

    func setLike(post: ActivityPostRef, liked: Bool) async throws -> LikeState {
        likes.append((post, liked))
        await whileLiking?()
        return try likeResult.get()
    }

    func comments(post _: ActivityPostRef) async throws -> [PostComment] {
        if let commentsError {
            throw commentsError
        }
        await whileLoadingComments?()
        return comments
    }

    func addComment(post _: ActivityPostRef, body: String, parentId: Int?, mutationId: UUID) async throws -> PostComment {
        mutationIds.append(mutationId)
        guard let nextComment else { throw addError }
        whileAdding?()
        sent.append(body)
        sentParents.append(parentId)
        return nextComment
    }

    func deleteComment(id: Int) async throws {
        deleted.append(id)
    }
}

/// Only `owned(by:)` is ever called; the rest of the protocol is out of these tests' way.
private final class OwnerRecordingDiaryRepository: DiaryRepository {
    var owners: [String] = []

    func owned(by username: String) -> DiaryRepository {
        owners.append(username)
        return self
    }

    func list(tag _: String?) async throws -> [DiaryEntry] {
        []
    }

    func detail(id _: Int) async throws -> DiaryEntry {
        throw URLError(.badURL)
    }

    func create(_: DiaryEntryWriteRequest) async throws -> DiaryEntry {
        throw URLError(.badURL)
    }

    func setLike(entryId _: Int, liked _: Bool) async throws -> LikeState {
        throw URLError(.badURL)
    }

    func tags(query _: String) async throws -> [DiaryTagSuggestion] {
        []
    }
}

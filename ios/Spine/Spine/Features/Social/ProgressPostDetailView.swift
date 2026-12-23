import SwiftUI

@MainActor
@Observable
final class ProgressPostDetailViewModel {
    private(set) var activity: ActivityItem?
    private(set) var mediaDetail: MediaDetail?
    /// The title's details are on their way (they decide whether the title is a logo).
    private(set) var isLoadingMediaDetail = false
    private(set) var isLoading = true
    private(set) var errorMessage: String?
    let engagement: PostEngagementModel
    /// Edit and Delete, for your own row (AC-9); made once the row has loaded.
    private(set) var editor: ProgressRowEditor?
    /// What the page offers its viewer, as the server said.
    var controls: ProgressRowControls { ProgressRowControls(activity: activity) }

    private let progressId: Int
    private let activityRepository: ActivityRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository?
    private let onUnauthorized: () -> Void
    /// The feed card this page was opened from; nil from anywhere else.
    private let feedCard: FeedCardModel?
    /// Where the person stood at the end of this day, loaded here when the card did not bring it (or there is no
    /// card), and whether this day is their newest on the title.
    private var standing: FeedStanding?
    private var isNewestOfTitle: Bool?
    @ObservationIgnored private var standings: FriendStandings?
    @ObservationIgnored private var standingTask: Task<Void, Never>?

    /// What the page says about the day: the card's own model when it has one, else the same presenter run on the
    /// page's own row and the standing loaded here.
    var pageContent: ProgressPageContent? {
        activity.map {
            ProgressPageContent(model: ProgressPageContent.model(
                for: $0, card: feedCard, standing: standing, isNewestOfTitle: isNewestOfTitle
            ))
        }
    }

    init(
        progressId: Int,
        activityRepository: ActivityRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository? = nil,
        feedCard: FeedCardModel? = nil,
        onUnauthorized: @escaping () -> Void
    ) {
        self.progressId = progressId
        self.trackingRepository = trackingRepository
        self.feedCard = feedCard
        self.activityRepository = activityRepository
        self.mediaRepository = mediaRepository
        self.onUnauthorized = onUnauthorized
        engagement = PostEngagementModel(
            post: .progress(progressId),
            repository: activityRepository,
            onUnauthorized: onUnauthorized
        )
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let loaded = try await activityRepository.progressPost(id: progressId)
            // Shown right away: the title's details only add artwork, and can be slow to arrive.
            isLoadingMediaDetail = loaded.media?.ref != nil
            defer { isLoadingMediaDetail = false }
            activity = loaded
            engagement.seed(loaded.engagement)
            if let media = loaded.media, let trackingRepository {
                editor = ProgressRowEditor(
                    progressId: progressId,
                    media: media,
                    activityRepository: activityRepository,
                    trackingRepository: trackingRepository,
                    mediaRepository: mediaRepository,
                    onUnauthorized: onUnauthorized
                )
            }
            standingTask?.cancel()
            standingTask = Task { [weak self] in await self?.loadStanding(for: loaded) }
            if let ref = loaded.media?.ref {
                mediaDetail = try? await mediaRepository.detail(ref: ref)
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
        }
    }

    /// Where the person stood at the end of this day, from the lists the feed reads (`FriendStandings`), when the page
    /// was not opened from a card that already had it. Their recent activity is read first to see whether this is
    /// their newest day on the title, as on the feed: the newest is drawn from their list, an older day from where it
    /// ended. Anything that fails leaves the page with just the day's own amount.
    private func loadStanding(for loaded: ActivityItem) async {
        guard let trackingRepository,
              FriendStandings.want(for: loaded) != nil,
              !ProgressPageContent.hasStanding(feedCard)
        else { return }
        let recent = (try? await activityRepository.userActivity(username: loaded.actor.username, limit: 50)) ?? []
        guard !Task.isCancelled else { return }
        let newest = ProgressPageContent.isNewestOfTitle(loaded, among: recent)
        isNewestOfTitle = newest
        let provider = FriendStandings(
            trackingRepository: trackingRepository,
            seasonPages: mediaRepository,
            onUnauthorized: onUnauthorized
        )
        provider.setOnChange { [weak self] in
            guard let self else { return }
            standing = standings?.standing(for: loaded, isNewestOfTitle: newest)
        }
        standings = provider
        provider.prepare(for: [loaded])
    }
}

/// A day's progress on its own page, on the same `PostPage` as a log's: the title, who it was, what they did, then its
/// likes and comments.
struct ProgressPostDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: ProgressPostDetailViewModel
    @State private var presentedRef: MediaRef?
    @State private var isEditing = false
    @State private var isDeleteConfirmationPresented = false

    private let diaryRepository: DiaryRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let currentUserId: Int?
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void

    init(
        progressId: Int,
        activityRepository: ActivityRepository,
        diaryRepository: DiaryRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        currentUserId: Int? = nil,
        selectedTab: AppTab = .home,
        feedCard: FeedCardModel? = nil,
        onSelectTab: @escaping (AppTab) -> Void = { _ in },
        onUnauthorized: @escaping () -> Void = {}
    ) {
        self.diaryRepository = diaryRepository
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.currentUserId = currentUserId
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: ProgressPostDetailViewModel(
            progressId: progressId,
            activityRepository: activityRepository,
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            feedCard: feedCard,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        // Edit and Delete only for your own book, manga, comic or game row: the server says what the page offers (AC-9).
        PostPage(
            item: viewModel.activity,
            author: viewModel.activity?.actor,
            isLoading: viewModel.isLoading,
            errorTitle: "Could not load this",
            errorMessage: viewModel.errorMessage,
            artURL: pageArtURL,
            accentHex: pageAccentHex,
            engagement: viewModel.engagement,
            // The day itself; older servers send only when it was saved.
            date: viewModel.activity.flatMap { $0.consumedAt ?? $0.createdAt },
            spoilerLogId: viewModel.activity.flatMap { isSpoilerMarked($0) ? SpoilerReveals.id(progress: $0.object.id) : nil },
            showsEdit: viewModel.controls.showsEdit,
            showsDelete: viewModel.controls.showsDelete,
            isBusy: viewModel.editor?.isDeleting == true,
            onEdit: { isEditing = true },
            onDelete: { isDeleteConfirmationPresented = true }
        ) { activity in
            if let media = activity.media {
                hero(media)
            }
        } middle: { activity in
            daySection(activity)
        }
        .task {
            if viewModel.activity == nil {
                await viewModel.load()
            }
            if viewModel.activity != nil {
                await viewModel.engagement.loadCommentsIfNeeded()
            }
        }
        .sheet(isPresented: $isEditing, onDismiss: leaveIfChanged) {
            if let editor = viewModel.editor, let activity = viewModel.activity, let media = activity.media {
                let edit = activity.viewer?.edit
                ProgressRowEditSheet(
                    title: media.displayTitle,
                    edit: edit,
                    mediaType: media.ref.mediaType,
                    note: activity.viewer?.canEditNote == true ? activity.progressNote : nil,
                    onSave: { input, date, note in
                        await editor.save(input: input, date: date, edit: edit, note: note)
                    }
                )
            }
        }
        .confirmationDialog(
            hasNote ? "Delete this note?" : "Delete this day's progress?",
            isPresented: $isDeleteConfirmationPresented,
            titleVisibility: .visible
        ) {
            if hasNote {
                Button("Delete Note", role: .destructive) {
                    Task {
                        await viewModel.editor?.deleteNote()
                        leaveIfChanged()
                    }
                }
            }
            if viewModel.activity?.viewer?.canDelete == true {
                Button(hasNote ? "Delete Note and Progress" : "Delete", role: .destructive) {
                    Task {
                        await viewModel.editor?.delete()
                        leaveIfChanged()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if hasNote {
                Text("Its likes and comments go too. Deleting only the note keeps the progress.")
            } else {
                Text("This takes back what you saved that day and puts your place back where it was.")
            }
        }
        .alert(
            "Couldn't delete",
            isPresented: Binding(
                get: { viewModel.editor?.deleteErrorMessage != nil },
                set: { if !$0 { viewModel.editor?.deleteErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.editor?.deleteErrorMessage ?? "")
        }
        .pushDestination(item: $presentedRef) { ref in
            MediaDetailView(
                ref: ref,
                mediaRepository: mediaRepository,
                trackingRepository: trackingRepository,
                diaryRepository: diaryRepository,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: onSelectTab,
                onUnauthorized: onUnauthorized
            )
        }
        .navigationPage(.post)
    }

    private var hasNote: Bool { viewModel.activity?.viewer?.canDeleteNote == true }

    /// The viewer's own words are never blurred.
    private func isSpoilerMarked(_ activity: ActivityItem) -> Bool {
        activity.progressNote?.containsSpoilers == true && activity.actor.id != currentUserId
    }

    /// An edit or a delete went through: Stats, the list and Home were told, and the row may be gone, so the page closes.
    private func leaveIfChanged() {
        if viewModel.editor?.didChange == true {
            dismiss()
        }
    }

    /// The art behind the whole page: the card's own art for the title, which the title's details never replace, so the
    /// page does not change tint when they arrive.
    private var pageArtURL: URL? {
        viewModel.activity?.media.flatMap(PostPageStyle.artURL(for:))
    }

    private var pageAccentHex: String? {
        PostPageStyle.accentHex(
            summary: viewModel.activity?.media?.posterAccentColor,
            detail: viewModel.mediaDetail?.posterAccentColor
        )
    }

    /// The day's own part of the page: what the card says under its title, then its bar.
    @ViewBuilder
    private func daySection(_ activity: ActivityItem) -> some View {
        let page = viewModel.pageContent
        if let page, page.hasHeadline {
            headline(page, activity: activity)
        } else {
            Text(ActivityFeedPresentation.progressHeadline(for: activity))
                .font(.system(size: 21, weight: .heavy))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }

        // The bar the day's card draws, once the person's place on the title is known.
        if let page, let meter = page.meter {
            PostProgressMeterView(meter: meter, art: page.art)
        }

        if let words = activity.progressNote?.words {
            SpoilerCover(
                entryId: SpoilerReveals.id(progress: activity.object.id),
                isMarked: isSpoilerMarked(activity),
                blur: 8,
                fontSize: 15
            ) {
                PostReviewBody(text: words)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// What the card says under its title, with room to say all of it: the amount in the poster's accent (or "Started"),
    /// the status pills beside it, then where the person stands in a muted line, even next to pills.
    private func headline(_ page: ProgressPageContent, activity: ActivityItem) -> some View {
        let ink = ArtInk.dark
        let accent = ink.accent(posterAccentHex: page.art.accentHex)
        let lead = HStack(alignment: .center, spacing: 10) {
            if let amount = page.amount {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(amount)
                        .font(.system(size: 21, weight: .heavy))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(2)
                    if let pages = page.pages {
                        Text(PercentPages.text(pages))
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                }
            }
            if page.isStart {
                Text("Started")
                    .font(.system(size: 21, weight: .heavy))
                    .foregroundStyle(accent)
            }
            if let words = page.words {
                Text(words)
                    .font(.system(size: 21, weight: .heavy))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        let pills = HStack(alignment: .center, spacing: 10) {
            ForEach(page.pills, id: \.self) { FeedStatusPill(word: $0, ink: ink) }
        }
        return VStack(alignment: .leading, spacing: 8) {
            // Beside each other when they fit; a long amount with two pills drops the pills under it.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 10) { lead; pills }
                VStack(alignment: .leading, spacing: 8) { lead; pills }
            }

            if page.isStart {
                // Which verb it was: "Started reading".
                Text(ActivityFeedPresentation.progressHeadline(for: activity))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
            }

            if let standing = page.standing {
                Text(standing)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(page.spokenHeadline)
    }

    private func hero(_ media: MediaSummary) -> some View {
        let page = viewModel.pageContent
        return PostHero(
            posterURL: viewModel.mediaDetail?.displayPosterURL ?? media.displayPosterURL,
            posterTitle: media.title,
            mediaType: media.ref.mediaType,
            orientation: viewModel.mediaDetail?.posterOrientation ?? media.posterOrientation,
            title: PostHero.titleParts(page?.title ?? media.displayTitle).title,
            detail: viewModel.mediaDetail,
            // "S2 E7", "E7", "Season 2": which part of the show the day was, in the year's place; otherwise the year
            // and length, as on a log.
            lines: PostHeroFacts.lines(displayTitle: media.displayTitle, detail: viewModel.mediaDetail, tag: page?.tag),
            isLoadingDetail: viewModel.isLoadingMediaDetail,
            onOpen: { presentedRef = media.ref }
        )
    }
}

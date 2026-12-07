import SwiftUI

extension MediaFriend {
    /// Words to read on the card. A spoiler's words wait behind its log.
    var showsReview: Bool { !review.isEmpty && !containsSpoilers }
    var hidesReview: Bool { !review.isEmpty && containsSpoilers }

    /// Where they stand when there's no log to show, in the words the title's own page uses.
    func standingLabel(for ref: MediaRef) -> String? {
        guard diaryEntryId == nil, let status else { return nil }
        switch (status, ref.mediaType) {
        case ("In progress", "book"), ("In progress", "manga"), ("In progress", "comic"), ("In progress", "game"),
             ("In progress", "music"):
            return ref.trackingStatusLabel(status)
        case ("In progress", _):
            return "Watching"
        case ("Completed", "season"), ("Completed", "episode"):
            return "Watched"
        default:
            return ref.trackingStatusLabel(status)
        }
    }

    /// What a log says with no review to read: "Logged Oct 14".
    var logLine: String? {
        guard diaryEntryId != nil, !showsReview else { return nil }
        guard let date = ActivityTimestampFormatter.logDateText(from: consumedAt) else { return "Logged" }
        return "Logged \(["Today", "Yesterday"].contains(date) ? date.lowercased() : date)"
    }
}

/// The marks on a friend's card, in the order the card draws them: the stars as glyphs (whole and half, none empty),
/// then a heart, the rewatch arrow and the spoiler eye.
struct FriendCardMarks: Equatable {
    var stars: [FeedMark] = []
    var liked = false
    var rewatch = false
    var spoiler = false

    var isEmpty: Bool { stars.isEmpty && !liked && !rewatch && !spoiler }
}

/// What a card says under the name: their review, else their log date, else where they stand.
enum FriendCardLine: Equatable {
    case review(title: String?, text: String)
    /// "Logged Oct 14".
    case plain(String)
    /// Progress with no status, as the dim half of a status line: "5 of 10 episodes".
    case detail(String)
    /// The status word, then how far they are: "Watching · 5 of 10 episodes".
    case status(word: String, progress: String?)
}

extension MediaFriend {
    var cardMarks: FriendCardMarks {
        FriendCardMarks(
            stars: (rating.map { PostPageStyle.starSymbols(rating: $0) } ?? []).compactMap(FeedMark.init(starSymbol:)),
            liked: liked,
            rewatch: isRewatch,
            spoiler: hidesReview
        )
    }

    func cardLine(for ref: MediaRef) -> FriendCardLine? {
        if showsReview {
            return .review(title: reviewTitle.flatMap { $0.isEmpty ? nil : $0 }, text: review)
        }
        if let logLine { return .plain(logLine) }
        if let standing = standingLabel(for: ref) { return .status(word: standing, progress: progressLabel) }
        return progressLabel.map(FriendCardLine.detail)
    }

    /// The card the rail draws: a wide one for a review (a spoiler's words blurred), else a slim one whose marks say the
    /// rest.
    func railCard(for ref: MediaRef) -> FriendRailCard {
        if hidesReview {
            return .review(title: reviewTitle.flatMap { $0.isEmpty ? nil : $0 }, text: review, isSpoiler: true)
        }
        switch cardLine(for: ref) {
        case let .review(title, text)?:
            return .review(title: title, text: text, isSpoiler: false)
        case let .status(word, progress)? where status != "Completed":
            // In progress says how far; paused and stopped say so.
            return .slim(note: status == "In progress" ? progress ?? word : word)
        case let .detail(progress)?:
            return .slim(note: progress)
        default:
            // Logged or finished: the marks, or the eye when there are none, say it.
            return .slim(note: nil)
        }
    }
}

/// A card in the rail. Every card is the rail's height; only a review takes the full width.
enum FriendRailCard: Equatable {
    /// A spoiler's words are blurred; its log has them behind a reveal.
    case review(title: String?, text: String, isSpoiler: Bool)
    /// Photo, name and marks. `note` says where someone who hasn't finished stands: "5 of 10 episodes", "Paused".
    case slim(note: String?)
}

extension [MediaFriend] {
    /// Their ratings in the shape the ratings chart reads, or nil when none of them rated.
    var ratingStats: CommunityStats? {
        let ratings = compactMap(\.rating)
        let values = ratings.compactMap(Double.init)
        guard !values.isEmpty else { return nil }
        return CommunityStats(
            averageRating: String(format: "%.2f", values.reduce(0, +) / Double(values.count)),
            ratingCount: values.count,
            diaryCount: 0,
            reviewCount: 0,
            likedCount: 0,
            ratingDistribution: Dictionary(grouping: ratings) { $0 }.map { rating, same in
                RatingDistributionBucket(rating: rating, count: same.count)
            }
        )
    }
}

struct MediaFriendsSection: View {
    let ref: MediaRef
    let friends: [MediaFriend]
    let onSeeAll: () -> Void
    let onSelect: (MediaFriend) -> Void

    /// From three friends the rail needs a swipe to see them all, so the header opens the full list.
    static func linksToFullList(count: Int) -> Bool { count >= 3 }

    var body: some View {
        if !friends.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                header

                GlassEffectContainer(spacing: 4) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 10) {
                            ForEach(friends) { friend in
                                MediaFriendCard(friend: friend, ref: ref, isCompact: true) {
                                    onSelect(friend)
                                }
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .scrollClipDisabled()
                }
            }
            // The page is always dark; light-mode glass would wash out the white text.
            .environment(\.colorScheme, .dark)
        }
    }

    @ViewBuilder
    private var header: some View {
        let count = friends.count
        let title = "Friends (\(count.formatted()))"
        if Self.linksToFullList(count: count) {
            Button(action: onSeeAll) {
                HStack(spacing: 3) {
                    SectionLabel(title: title)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white.opacity(0.58))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // A bigger tap target than the label, without moving the section.
            .padding(.vertical, -10)
            .accessibilityLabel("See all \(count.formatted()) friends")
        } else {
            SectionLabel(title: title)
        }
    }
}

/// Every friend on one page, under the chart of their ratings.
struct MediaFriendsListView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var presentedLog: PresentedDiaryEntry?
    @State private var presentedFriend: UserSummary?

    let detail: MediaDetail
    let friends: [MediaFriend]
    let diaryRepository: DiaryRepository
    let mediaRepository: MediaRepository
    let trackingRepository: TrackingRepository
    let currentUserId: Int?
    let selectedTab: AppTab
    let onSelectTab: (AppTab) -> Void
    let onUnauthorized: () -> Void
    let onProfileClosed: () -> Void

    var body: some View {
        ZStack {
            SpinePageBackground()
            ScrollView(showsIndicators: false) {
                GlassEffectContainer(spacing: 4) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let stats = friends.ratingStats {
                        SpineRatingDistributionSection(
                            community: stats,
                            reviewCount: 0,
                            posterURL: detail.displayPosterURL,
                            people: RatingChartPerson.people(viewerRating: nil, viewerAvatarURL: nil, friends: friends)
                        ) {}
                            .padding(.bottom, 8)
                    }
                    ForEach(friends) { friend in
                        MediaFriendCard(friend: friend, ref: detail.ref, isCompact: false) {
                            if let entryId = friend.diaryEntryId {
                                presentedLog = PresentedDiaryEntry(id: entryId)
                            } else {
                                presentedFriend = friend.user
                            }
                        }
                    }
                }
                }
                .padding(.horizontal, 14)
                .padding(.top, 14)
                .padding(.bottom, 40)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            header
        }
        .toolbar(.hidden, for: .navigationBar)
        .pushDestination(item: $presentedLog) { log in
            DiaryLogDetailView(
                entryId: log.id,
                diaryRepository: diaryRepository,
                mediaRepository: mediaRepository,
                trackingRepository: trackingRepository,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: onSelectTab,
                onUnauthorized: onUnauthorized
            )
        }
        .pushDestination(item: $presentedFriend, onDismiss: onProfileClosed) { friend in
            UserProfileDestination(username: friend.username)
        }
        .navigationPage(.page)
    }

    /// As the reviews page's header draws it.
    private var header: some View {
        HStack(spacing: 12) {
            PageHeaderBackButton { dismiss() }

            poster
                .frame(width: 40, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text("\(friends.count.formatted()) \(friends.count == 1 ? "friend" : "friends") on…")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.56))
                Text(detail.displayTitle)
                    .font(.system(size: 19, weight: .heavy))
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(.white.opacity(0.08))
                .frame(height: 1)
        }
    }

    private var poster: some View {
        SpineAsyncImage(url: detail.displayPosterURL.flatMap(URL.init(string:))) { phase in
            switch phase {
            case let .success(image):
                image
                    .resizable()
                    .scaledToFill()
            default:
                Color.white.opacity(0.08)
            }
        }
        .accessibilityHidden(true)
    }
}

/// One glass card per friend: photo and name, their marks, then what they wrote, when they logged, or how far they are.
/// In the rail every card is 110 tall. A review card is only as wide as it needs, up to 244; a card with just the photo,
/// name and marks is half again as wide as those need, up to 176. On the full list it is the page's width with all of it.
private struct MediaFriendCard: View {
    let friend: MediaFriend
    let ref: MediaRef
    let isCompact: Bool
    let onSelect: () -> Void

    private static let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
    private static let railHeight: CGFloat = 110

    var body: some View {
        Button(action: onSelect) {
            card
                .glassEffect(.regular, in: Self.shape)
                .overlay(alignment: .top) { specular }
                .contentShape(Self.shape)
        }
        .buttonStyle(.plain)
        .accessibilityHint(friend.diaryEntryId == nil ? "Opens their profile" : "Opens their log")
    }

    @ViewBuilder
    private var card: some View {
        if isCompact {
            switch friend.railCard(for: ref) {
            case let .review(title, text, isSpoiler):
                CappedWidth(maxWidth: 244 - 28) {
                    VStack(alignment: .leading, spacing: 5) {
                        topRow(marks: railMarks, avatarSize: 30, nameSize: 13, markSize: 10)
                        if isSpoiler {
                            railReview(title: title, text: text)
                                .blur(radius: 5)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("Review contains spoilers")
                        } else {
                            railReview(title: title, text: text)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: Self.railHeight)
            case let .slim(note):
                slimCard(note: note)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                topRow(marks: friend.cardMarks, avatarSize: 40, nameSize: 15, markSize: 12)
                if let line = friend.cardLine(for: ref) {
                    lineView(line)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
        }
    }

    /// Their marks without the spoiler eye: in the rail a spoiler shows as blurred words instead.
    private var railMarks: FriendCardMarks {
        var marks = friend.cardMarks
        marks.spoiler = false
        return marks
    }

    /// Photo, name, then their marks, where they stand, or the eye when they finished it with no marks.
    private func slimCard(note: String?) -> some View {
        let marks = railMarks
        let card = CappedWidth(maxWidth: 117 - 24) {
            VStack(spacing: 3) {
                UserAvatar(urlString: friend.user.avatarUrl, size: 28)
                Text(friend.user.displayName)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                // At 8 pt every mark at once (five stars, heart and rewatch, about 79 pt) fits the 93 pt inside. A
                // spoiler review gets the wide card, so no spoiler eye comes here.
                HStack(spacing: 4) {
                    if !marks.isEmpty {
                        marksRow(marks, size: 8, spacing: 4)
                    }
                    if let note {
                        Text(note)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.58))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    } else if marks.isEmpty {
                        Image(systemName: "eye.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.78))
                            .accessibilityLabel(friend.diaryEntryId == nil ? ref.trackingStatusLabel("Completed") : "Logged")
                    }
                }
                .frame(height: 12)
            }
        }
        .padding(.horizontal, 12)
        // Half again as wide as its photo, name and marks need, up to 176.
        return ScaledWidth(scale: 1.5) { card }
            .frame(height: Self.railHeight)
    }

    /// Their review on one line, its title first; the whole of it is on the full list and their log.
    private func railReview(title: String?, text: String) -> some View {
        let words = Text(text).foregroundStyle(.white.opacity(0.84))
        let line = if let title {
            Text("\(Text(title).bold().foregroundStyle(.white.opacity(0.94)))  \(words)")
        } else {
            words
        }
        return line
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
    }

    /// The top edge's catch of light: white in the middle, clear at both ends, 20 pt in from the corners.
    private var specular: some View {
        Rectangle()
            .fill(
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0), location: 0),
                        .init(color: .white.opacity(0.75), location: 0.5),
                        .init(color: .white.opacity(0), location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(height: 1)
            .padding(.horizontal, 20)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func topRow(marks: FriendCardMarks, avatarSize: CGFloat, nameSize: CGFloat, markSize: CGFloat) -> some View {
        HStack(spacing: avatarSize < 40 ? 10 : 12) {
            UserAvatar(urlString: friend.user.avatarUrl, size: avatarSize)
            VStack(alignment: .leading, spacing: avatarSize < 40 ? 1 : 4) {
                Text(friend.user.displayName)
                    .font(.system(size: nameSize, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if !marks.isEmpty {
                    marksRow(marks, size: markSize)
                }
            }
        }
        .frame(height: avatarSize, alignment: .leading)
    }

    /// The stars as glyphs, then a heart, the rewatch arrow and the spoiler eye: the app's own glowing marks.
    private func marksRow(_ marks: FriendCardMarks, size: CGFloat, spacing: CGFloat = 8) -> some View {
        HStack(spacing: spacing) {
            if !marks.stars.isEmpty {
                HStack(spacing: size < 12 ? 1 : 1.5) {
                    ForEach(Array(marks.stars.enumerated()), id: \.offset) { _, mark in
                        FeedMarkView(mark: mark, ink: .dark, size: size)
                    }
                }
            }
            if marks.liked { FeedMarkView(mark: .heart, ink: .dark, size: size) }
            if marks.rewatch { FeedMarkView(mark: .rewatch, ink: .dark, size: size) }
            if marks.spoiler { FeedMarkView(mark: .spoiler, ink: .dark, size: size + 2) }
        }
        .frame(height: size + 4, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            [
                friend.rating?.starCount.map { "Rated \($0) out of 5 stars" },
                marks.liked ? "Liked" : nil,
                marks.rewatch ? ref.repeatLabel : nil,
                marks.spoiler ? "Review contains spoilers" : nil,
            ]
            .compactMap { $0 }
            .joined(separator: ", ")
        )
    }

    @ViewBuilder
    private func lineView(_ line: FriendCardLine) -> some View {
        switch line {
        case let .review(title, text):
            VStack(alignment: .leading, spacing: 0) {
                if let title {
                    Text(title)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.94))
                }
                Text(text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.84))
            }
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
        case let .plain(text):
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.58))
                .lineLimit(1)
        case let .detail(text):
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
        case let .status(word, progress):
            HStack(spacing: 0) {
                Text(word)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.90))
                if let progress {
                    Text(" · \(progress)")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
            .lineLimit(1)
        }
    }
}

/// Its content at the content's own width, but never wider than `maxWidth`, where longer text wraps or truncates. The
/// rail's scroll view proposes no width, so `frame(maxWidth:)` alone would let a review run on in one line.
struct CappedWidth: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? maxWidth, maxWidth)
        return subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Its content `scale` times as wide as the content's own width, the content centered in it.
private struct ScaledWidth: Layout {
    let scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let size = subviews.first?.sizeThatFits(.unspecified) else { return .zero }
        return CGSize(width: size.width * scale, height: proposal.height ?? size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let size = subview.sizeThatFits(.unspecified)
        subview.place(
            at: CGPoint(x: bounds.midX, y: bounds.midY),
            anchor: .center,
            proposal: ProposedViewSize(width: size.width, height: bounds.height)
        )
    }
}

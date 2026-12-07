import Nuke
import SwiftUI

/// The page a log and a day's progress share, so the two can only differ in their middle: the poster-tinted background,
/// Back and who posted it (with Edit and Delete for the owner), the hero, the date and how long ago under the middle, the
/// comments and the comment bar. Each page brings its own hero (`PostHero`) and middle, and its own
/// sheets and dialogs, and sets itself up with `navigationPage(.post)` (the swipe back, the hidden bottom bar, the Home
/// button's return).
struct PostPage<Item, Hero: View, Middle: View>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var topSafeAreaInset: CGFloat = 0
    @FocusState private var isCommentFocused: Bool

    private let item: Item?
    /// Who posted it, beside Back once the post has loaded.
    private let author: UserSummary?
    private let isLoading: Bool
    private let errorTitle: String
    private let errorMessage: String?
    private let artURL: URL?
    private let accentHex: String?
    private let engagement: PostEngagementModel
    private let date: String?
    private let dateNote: String?
    /// A log marked as spoilers whose comments are blurred until its reveal; nil when none are.
    private let spoilerLogId: Int?
    private let showsEdit: Bool
    private let showsDelete: Bool
    private let isBusy: Bool
    private let onEdit: () -> Void
    private let onDelete: () -> Void
    /// Opens the share sheet; nil shows no share button.
    private let onShare: (() -> Void)?
    private let hero: (Item) -> Hero
    private let middle: (Item) -> Middle

    init(
        item: Item?,
        author: UserSummary?,
        isLoading: Bool,
        errorTitle: String,
        errorMessage: String?,
        artURL: URL?,
        accentHex: String?,
        engagement: PostEngagementModel,
        date: String?,
        dateNote: String? = nil,
        spoilerLogId: Int? = nil,
        showsEdit: Bool,
        showsDelete: Bool,
        isBusy: Bool,
        onEdit: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onShare: (() -> Void)? = nil,
        @ViewBuilder hero: @escaping (Item) -> Hero,
        @ViewBuilder middle: @escaping (Item) -> Middle
    ) {
        self.item = item
        self.author = author
        self.isLoading = isLoading
        self.errorTitle = errorTitle
        self.errorMessage = errorMessage
        self.artURL = artURL
        self.accentHex = accentHex
        self.engagement = engagement
        self.date = date
        self.dateNote = dateNote
        self.spoilerLogId = spoilerLogId
        self.showsEdit = showsEdit
        self.showsDelete = showsDelete
        self.isBusy = isBusy
        self.onEdit = onEdit
        self.onDelete = onDelete
        self.onShare = onShare
        self.hero = hero
        self.middle = middle
    }

    var body: some View {
        ZStack(alignment: .top) {
            PostPageBackground(url: artURL, accentHex: accentHex)

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    Group {
                        if isLoading, item == nil {
                            ProgressView()
                                .tint(.white)
                                .frame(maxWidth: .infinity, minHeight: 520)
                        } else if let item {
                            content(item)
                        } else if let errorMessage {
                            ContentUnavailableView(errorTitle, systemImage: "exclamationmark.triangle", description: Text(errorMessage))
                                .foregroundStyle(.white)
                                .padding()
                        }
                    }
                    .spineContentTransition(value: contentPhase)
                    .padding(.bottom, 24)
                }
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.immediately)
                .scrollEdgeEffectStyle(.hard, for: .bottom)
                .ignoresSafeArea(edges: .top)
                .onChange(of: engagement.sentCount) {
                    PostCommentsSection.scrollToSent(engagement, with: proxy)
                }
            }

            topButtons
        }
        .safeAreaBar(edge: .bottom) {
            if item != nil {
                PostCommentBar(model: engagement, isFocused: $isCommentFocused)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topSafeAreaInset = $0 }
        .navigationBarBackButtonHidden()
        // The buttons are drawn by the page, so no navigation bar adds an inset of its own.
        .toolbar(.hidden, for: .navigationBar)
    }

    private var contentPhase: SpineContentPhase {
        .resolve(isLoading: isLoading, hasContent: item != nil, hasError: errorMessage != nil)
    }

    /// The hero, then the page's own middle, the date and the comments.
    private func content(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            hero(item)

            VStack(alignment: .leading, spacing: 16) {
                middle(item)

                PostDateLines(date: date, note: dateNote)

                PostCommentsSection(model: engagement, spoilerLogId: spoilerLogId)
                    .padding(.top, 8)

                Color.clear
                    .frame(height: 1)
                    .id("post-end")
            }
        }
        .padding(.horizontal, 16)
        // The back button ends 50 pt below the safe area; the artwork starts 18 pt under it, whatever its shape.
        .padding(.top, topSafeAreaInset + 68)
    }

    /// Back and who posted it, then Share, Edit and Delete when the page offers them: one row at one inset.
    private var topButtons: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .bold))
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.plain)
                .contentShape(.circle)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Back")

                if let author {
                    PostAuthorButton(user: author)
                }

                Spacer()

                if let onShare, item != nil {
                    Button(action: onShare) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 16, weight: .bold))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.plain)
                    .contentShape(.circle)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Share")
                }

                if showsEdit {
                    Button(action: onEdit) {
                        Text("Edit")
                            .font(.system(size: 14, weight: .heavy))
                            .padding(.horizontal, 13)
                            .frame(height: 38)
                    }
                    .buttonStyle(.plain)
                    .contentShape(.capsule)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .disabled(isBusy)
                }

                if showsDelete {
                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 16, weight: .bold))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.plain)
                    .contentShape(.circle)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Delete")
                    .disabled(isBusy)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }
}

/// Who posted it, beside Back: their photo and name in the same glass as Edit. Opens their profile.
struct PostAuthorButton: View {
    let user: UserSummary

    var body: some View {
        NavigationLink {
            UserProfileDestination(username: user.username)
        } label: {
            HStack(spacing: 8) {
                UserAvatar(urlString: user.avatarUrl, size: 26)

                Text(user.username)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(.leading, 6)
            .padding(.trailing, 14)
            .frame(height: 38)
            // The whole capsule takes the tap, not only the photo and the name.
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .contentShape(.capsule)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel(user.username)
        .accessibilityHint("Opens \(user.username)'s profile")
    }
}

/// The top of a post page: the poster, and beside it, down to the poster's bottom edge, the title (its logo when the
/// title has one), who made it, and its year with how long it is. Tapping it opens the title.
///
/// The words beside the poster wait until the title is known to be a logo or text, then appear together, so a title
/// never shows as text and then turns into its logo. A logo is downloaded before it shows (one already in the image
/// cache shows at once); if that takes too long the title stays text.
struct PostHero: View {
    let posterURL: String?
    let posterTitle: String
    let mediaType: String
    let orientation: PosterOrientation?
    let title: String
    let detail: MediaDetail?
    /// Under the title: who made it ("Directed by Ryan Coogler"), then the year and length ("2025 · 2h 18m"), or a
    /// day's episode tag ("S2 E7").
    let lines: PostHeroFacts.Lines
    /// The title's details are still on the way, so whether it has a logo isn't known yet.
    let isLoadingDetail: Bool
    let onOpen: () -> Void

    /// How long the words wait for the details and the logo before showing the title as text.
    static let titleWait: Duration = .seconds(1.5)

    enum TitleArt: Equatable {
        case pending
        case logo
        case text
    }

    @State private var titleArt: TitleArt

    init(
        posterURL: String?,
        posterTitle: String,
        mediaType: String,
        orientation: PosterOrientation?,
        title: String,
        detail: MediaDetail?,
        lines: PostHeroFacts.Lines,
        isLoadingDetail: Bool = false,
        onOpen: @escaping () -> Void
    ) {
        self.posterURL = posterURL
        self.posterTitle = posterTitle
        self.mediaType = mediaType
        self.orientation = orientation
        self.title = title
        self.detail = detail
        self.lines = lines
        self.isLoadingDetail = isLoadingDetail
        self.onOpen = onOpen
        _titleArt = State(initialValue: Self.titleArt(
            isLoadingDetail: isLoadingDetail,
            logoRequest: Self.logoRequest(for: detail),
            isLogoCached: { ImagePipeline.shared.cache.cachedImage(for: $0) != nil }
        ))
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            PostHeroPoster(url: posterURL, title: posterTitle, mediaType: mediaType, orientation: orientation)
                // Once the title has loaded: your own state for it, whoever's post this is.
                .posterHoldMenu(ifAny: detail?.listSummary)

            VStack(alignment: .leading, spacing: 6) {
                if titleArt == .logo, let detail {
                    MediaTitleDisplay(
                        detail: detail,
                        title: title,
                        showsLogo: .constant(true),
                        font: PostPageStyle.titleFont,
                        lineLimit: 4,
                        minimumScaleFactor: 0.72,
                        maxLogoHeight: 48,
                        alignment: .leading,
                        onTap: onOpen,
                        onLongPress: nil
                    )
                } else {
                    PostHeroTitle(text: title)
                }

                PostHeroLines(lines: lines)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 2)
            .opacity(titleArt == .pending ? 0 : 1)
            .animation(.easeOut(duration: 0.18), value: titleArt)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .accessibilityLabel("View \(title)")
        .accessibilityAddTraits(.isButton)
        // Settles again whenever the details finish or bring a different logo.
        .task(id: "\(isLoadingDetail) \(Self.logoRequest(for: detail)?.url?.absoluteString ?? "")") {
            await settleTitleArt()
        }
        .task {
            try? await Task.sleep(for: Self.titleWait)
            if titleArt == .pending { titleArt = .text }
        }
    }

    /// Settles a pending title once the details are in: its logo, downloaded first, or its text.
    private func settleTitleArt() async {
        guard titleArt == .pending, !isLoadingDetail else { return }
        guard let request = Self.logoRequest(for: detail) else {
            titleArt = .text
            return
        }
        do {
            _ = try await ImagePipeline.shared.image(for: request)
            if titleArt == .pending { titleArt = .logo }
        } catch {
            if !Task.isCancelled, titleArt == .pending { titleArt = .text }
        }
    }

    /// The request the title's logo loads with: the same one `MediaTitleDisplay` asks for, so a logo downloaded here is
    /// the one it finds in the cache.
    static func logoRequest(for detail: MediaDetail?) -> ImageRequest? {
        guard let detail, supportsTitleLogo(detail), let logo = detail.displayLogoURL, let url = URL(string: logo) else {
            return nil
        }
        return SpineImagePipeline.request(url: url, thumbnailSize: nil)
    }

    /// What the title starts as: text when the details are in and have no logo, the logo when it's already cached, and
    /// pending (the words hidden) while the details or the logo are still coming.
    static func titleArt(isLoadingDetail: Bool, logoRequest: ImageRequest?, isLogoCached: (ImageRequest) -> Bool) -> TitleArt {
        if isLoadingDetail { return .pending }
        guard let logoRequest else { return .text }
        return isLogoCached(logoRequest) ? .logo : .pending
    }

    /// A title without the "(2000)" at its end, and that year.
    static func titleParts(_ title: String) -> (title: String, year: String?) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")") else { return (trimmed, nil) }
        let suffix = String(trimmed.suffix(6))
        guard suffix.first == "(", suffix.last == ")" else { return (trimmed, nil) }
        let year = String(suffix.dropFirst().dropLast())
        guard year.count == 4, year.allSatisfy(\.isNumber) else { return (trimmed, nil) }
        return (String(trimmed.dropLast(7)), year)
    }
}

/// The two lines under a post page's title: "Directed by" in grey and the names brighter, then the year in grey and
/// the length brighter ("2023 · 1h 46m"). Either line is left out when it has nothing to say.
struct PostHeroLines: View {
    let lines: PostHeroFacts.Lines

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let maker = lines.maker {
                Text(Self.styled([
                    (PostHeroFacts.words(for: maker.role) + "\u{00A0}", .white.opacity(0.6), .medium),
                    (PostHeroFacts.words(for: maker), .white.opacity(0.92), .semibold),
                ]))
                .lineLimit(2)
            }
            if let yearLine {
                Text(Self.styled(yearLine))
                    .lineLimit(2)
            }
        }
        .font(PostPageStyle.subtitleFont)
    }

    private var yearLine: [(String, Color, Font.Weight)]? {
        let length = lines.length.map(PostHeroFacts.words(for:)).flatMap { $0.isEmpty ? nil : $0 }
        switch (lines.lead, length) {
        case let (lead?, length?):
            return [("\(lead) · ", .white.opacity(0.6), .semibold), (length, .white.opacity(0.85), .semibold)]
        case let (lead?, nil):
            return [(lead, .white.opacity(0.6), .semibold)]
        case let (nil, length?):
            return [(length, .white.opacity(0.85), .semibold)]
        case (nil, nil):
            return nil
        }
    }

    private static func styled(_ runs: [(String, Color, Font.Weight)]) -> AttributedString {
        runs.reduce(into: AttributedString()) { text, run in
            var part = AttributedString(run.0)
            part.foregroundColor = run.1
            part.font = .system(size: PostPageStyle.subtitleSize, weight: run.2)
            text += part
        }
    }
}

/// Under a post's own part: a calendar, the day it was for ("Mar 14, 2023") and, from the next day on, how long ago that
/// was ("3 years, 7 months and 27 days ago") under the date. A game log's "At completion" line comes first.
struct PostDateLines: View {
    /// The day as the server sends it ("2023-03-14").
    let date: String?
    var note: String?

    var body: some View {
        let day = DiaryLogFormat.dateLabel(date)
        if note != nil || day != nil {
            VStack(alignment: .leading, spacing: 2) {
                if let note {
                    Text(note)
                        .font(PostPageStyle.loggedFont)
                        .foregroundStyle(.white.opacity(0.72))
                }
                if let day {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "calendar")
                            .font(.system(size: 12, weight: .semibold))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(day)
                                .font(PostPageStyle.loggedFont)
                            if let age = DiaryLogFormat.ageLabel(date) {
                                Text(age)
                                    .font(PostPageStyle.timeFont)
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                        }
                    }
                    .foregroundStyle(.white.opacity(0.72))
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

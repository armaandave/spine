import SwiftUI

/// Builds the page a push or a notification opens, so the notifications page can open one without carrying every
/// page's dependencies. `AppShellView` provides it.
struct PushRouteBuilder {
    let build: (PushRoute) -> AnyView
}

private struct PushRouteBuilderKey: EnvironmentKey {
    static let defaultValue: PushRouteBuilder? = nil
}

extension EnvironmentValues {
    var pushRouteBuilder: PushRouteBuilder? {
        get { self[PushRouteBuilderKey.self] }
        set { self[PushRouteBuilderKey.self] = newValue }
    }
}

@MainActor
@Observable
final class NotificationsViewModel {
    var lines: [AppNotification] = []
    var isLoading = true
    var isLoadingNextPage = false
    var errorMessage: String?

    private let repository: SocialRepository
    private let onUnauthorized: () -> Void
    private var nextPage: String?

    init(repository: SocialRepository, onUnauthorized: @escaping () -> Void) {
        self.repository = repository
        self.onUnauthorized = onUnauthorized
    }

    /// Loads the newest page, then marks everything seen: the lines keep their dots until the next load, so what's new
    /// this time stays marked while it's read.
    func load() async {
        isLoading = lines.isEmpty
        errorMessage = nil
        defer { isLoading = false }
        do {
            var loaded = try await repository.notifications(page: nil)
            // A page can come back empty when the server left out lines it can't draw; read on.
            while loaded.results.isEmpty, let next = loaded.next {
                loaded = try await repository.notifications(page: next)
            }
            lines = loaded.results
            nextPage = loaded.next
            if lines.contains(where: { !$0.seen }) {
                try await repository.markNotificationsSeen()
            }
            PushNotifications.setBadge(0)
            NotificationCenter.default.post(name: .notificationsDidChange, object: nil)
        } catch is CancellationError {
            return
        } catch {
            if lines.isEmpty {
                errorMessage = error.localizedDescription
            }
            handleUnauthorized(error)
        }
    }

    func loadNextPageIfNeeded(after line: AppNotification) async {
        guard line.id == lines.last?.id, let nextPage, !isLoadingNextPage else { return }
        isLoadingNextPage = true
        defer { isLoadingNextPage = false }
        do {
            var loaded = try await repository.notifications(page: nextPage)
            while loaded.results.isEmpty, let next = loaded.next {
                loaded = try await repository.notifications(page: next)
            }
            var seen = Set(lines.map(\.id))
            lines += loaded.results.filter { seen.insert($0.id).inserted }
            self.nextPage = loaded.next
        } catch {
            handleUnauthorized(error)
        }
    }

    private func handleUnauthorized(_ error: Error) {
        if case APIError.unauthorized = error {
            onUnauthorized()
        }
    }
}

/// Follows, likes and comments, newest first. A tap opens the profile, post or list it's about.
struct NotificationsView: View {
    @State private var viewModel: NotificationsViewModel
    @State private var opened: PushRoute?
    @Environment(\.pushRouteBuilder) private var routeBuilder
    @Environment(\.dismiss) private var dismiss

    init(repository: SocialRepository, onUnauthorized: @escaping () -> Void) {
        _viewModel = State(initialValue: NotificationsViewModel(repository: repository, onUnauthorized: onUnauthorized))
    }

    var body: some View {
        ZStack {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                content
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 96)
            }
            .refreshable {
                await viewModel.load()
            }
        }
        // Its own header, not the navigation bar: Home and Profile hide theirs, and a bar that comes with a page shows at
        // once, over the page before, while the page is still sliding in. Drawn in the page, it slides in with it.
        .safeAreaInset(edge: .top, spacing: 0) {
            header
        }
        .navigationTitle("Notifications")
        .toolbar(.hidden, for: .navigationBar)
        .task {
            await viewModel.load()
        }
        .pushDestination(item: $opened) { route in
            if let routeBuilder {
                routeBuilder.build(route)
            }
        }
        .navigationPage(.page)
    }

    /// Back and the title, where the navigation bar would be, on the page's black, which also covers the status bar.
    private var header: some View {
        ZStack {
            Text("Notifications")
                .font(.headline)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            HStack {
                PageHeaderBackButton { dismiss() }
                Spacer()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(SpinePalette.pageBackground.ignoresSafeArea(edges: .top))
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity, minHeight: 360)
        } else if let error = viewModel.errorMessage {
            ContentUnavailableView {
                Label("Could not load", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Retry") {
                    Task { await viewModel.load() }
                }
            }
            .foregroundStyle(.white)
            .frame(minHeight: 360)
        } else if viewModel.lines.isEmpty {
            ContentUnavailableView(
                "No notifications yet",
                systemImage: "bell",
                description: Text("New followers, likes and comments show up here.")
            )
            .foregroundStyle(.white)
            .frame(minHeight: 360)
        } else {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(sections) { section in
                    if let title = section.title {
                        NotificationsSectionTitle(title: title)
                            .padding(.top, section.id == sections.first?.id ? 4 : 18)
                    }
                    ForEach(section.lines) { line in
                        NotificationCard(line: line) {
                            opened = line.pushRoute
                        }
                        .task {
                            await viewModel.loadNextPageIfNeeded(after: line)
                        }
                    }
                }

                if viewModel.isLoadingNextPage {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity, minHeight: 60)
                }
            }
        }
    }

    /// What's new since the last visit, then the rest. With nothing new, one untitled section.
    private var sections: [NotificationsSection] {
        let new = viewModel.lines.filter { !$0.seen }
        let earlier = viewModel.lines.filter(\.seen)
        guard !new.isEmpty else { return [NotificationsSection(id: "all", title: nil, lines: earlier)] }
        return [
            NotificationsSection(id: "new", title: "New", lines: new),
            NotificationsSection(id: "earlier", title: "Earlier", lines: earlier),
        ].filter { !$0.lines.isEmpty }
    }
}

private struct NotificationsSection: Identifiable {
    let id: String
    let title: String?
    let lines: [AppNotification]
}

/// "NEW" and "EARLIER", in the profile's section title style.
private struct NotificationsSectionTitle: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 13, weight: .black))
            .foregroundStyle(.white.opacity(0.58))
            .tracking(0.8)
            .padding(.leading, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One notification as a glass card, like the profile's list rails: who did it, with a small glyph for what they did,
/// the sentence and how long ago, and the post's poster. The poster, blurred, lights the glass from behind.
private struct NotificationCard: View {
    let line: AppNotification
    let onOpen: () -> Void

    private static let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
    private static let avatar: CGFloat = 44
    private static let poster = CGSize(width: 42, height: 63)

    private var posterURL: URL? {
        line.posterUrl.flatMap(URL.init(string:))
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                avatar

                VStack(alignment: .leading, spacing: 4) {
                    Text(sentence)
                        .font(.system(size: 15))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.leading)
                        .lineLimit(4)
                    if let time = ActivityTimestampFormatter.shortText(from: line.createdAt) {
                        Text(time)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let posterURL {
                    SpineAsyncImage(url: posterURL, thumbnailSize: Self.poster) { phase in
                        if case let .success(image) = phase {
                            image
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.white.opacity(0.08)
                        }
                    }
                    .frame(width: Self.poster.width, height: Self.poster.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .contentShape(Self.shape)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: Self.shape)
        .background { art }
        // The page is always dark; light glass would wash out the white text.
        .environment(\.colorScheme, .dark)
        .disabled(line.pushRoute == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
    }

    /// Who did it, with a small glyph for what: a heart for likes, a bubble for comments, a person for follows.
    private var avatar: some View {
        UserAvatar(urlString: line.actors.first?.avatarUrl, size: Self.avatar)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: glyph)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(line.kind == "like" ? HomeDesign.Palette.heart : .white)
                    .frame(width: 20, height: 20)
                    .background(Color(white: 0.12), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
                    .offset(x: 3, y: 3)
                    .accessibilityHidden(true)
            }
    }

    private var glyph: String {
        switch line.kind {
        case "like": "heart.fill"
        case "comment", "reply": "bubble.left.fill"
        default: "person.fill"
        }
    }

    /// The poster (or, for a follow, the person's photo), blurred and dimmed behind the card for the glass to bend.
    private var art: some View {
        BlurredArtBackground(
            url: posterURL ?? line.actors.first?.avatarUrl.flatMap(URL.init(string:)),
            accentHex: nil,
            style: .card,
            artOpacity: 0.55,
            baseOpacity: 0
        )
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, -2)
    }

    /// The backend's sentence with its people and title in bold.
    private var sentence: AttributedString {
        var text = AttributedString(line.text)
        for part in line.bold {
            if let range = text.range(of: part) {
                text[range].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return text
    }

    private var accessibilityText: String {
        let time = ActivityTimestampFormatter.shortText(from: line.createdAt).map { ", \($0)" } ?? ""
        return (line.seen ? "" : "New. ") + line.text + time
    }
}

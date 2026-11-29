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
            let loaded = try await repository.notifications(page: nil)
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
            let loaded = try await repository.notifications(page: nextPage)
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
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(SpinePalette.pageBackground, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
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
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(viewModel.lines) { line in
                    NotificationRow(line: line) {
                        opened = line.pushRoute
                    }
                    .task {
                        await viewModel.loadNextPageIfNeeded(after: line)
                    }
                    if line.id != viewModel.lines.last?.id {
                        ActivityFeedDivider()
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
}

/// A dot while unseen, who did it, the sentence with its time, and the post's poster when it has one.
private struct NotificationRow: View {
    let line: AppNotification
    let onOpen: () -> Void

    private static let avatar: CGFloat = 40
    private static let poster = CGSize(width: 36, height: 54)

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Circle()
                    .fill(line.seen ? Color.clear : Color.accentColor)
                    .frame(width: 8, height: 8)

                UserAvatar(urlString: line.actors.first?.avatarUrl, size: Self.avatar)

                Text(sentence)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let poster = line.posterUrl.flatMap(URL.init(string:)) {
                    SpineAsyncImage(url: poster, thumbnailSize: Self.poster) { phase in
                        if case let .success(image) = phase {
                            image
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.white.opacity(0.08)
                        }
                    }
                    .frame(width: Self.poster.width, height: Self.poster.height)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(line.pushRoute == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(.isButton)
    }

    /// The backend's sentence with its people and title in bold, then how long ago in grey.
    private var sentence: AttributedString {
        var text = AttributedString(line.text)
        for part in line.bold {
            if let range = text.range(of: part) {
                text[range].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        if let time = ActivityTimestampFormatter.shortText(from: line.createdAt) {
            var suffix = AttributedString("  \(time)")
            suffix.foregroundColor = .white.opacity(0.45)
            text += suffix
        }
        return text
    }

    private var accessibilityText: String {
        let time = ActivityTimestampFormatter.shortText(from: line.createdAt).map { ", \($0)" } ?? ""
        return (line.seen ? "" : "New. ") + line.text + time
    }
}

/// Home's bell: opens the notifications page, with a dot while something there is unseen.
struct NotificationBell: View {
    let unseen: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "bell")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                .frame(width: 36, height: 36)
                .overlay(alignment: .topTrailing) {
                    if unseen > 0 {
                        Circle()
                            .fill(.red)
                            .frame(width: 9, height: 9)
                            .offset(x: -6, y: 6)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.snappy, value: unseen > 0)
        .accessibilityLabel(unseen > 0 ? "Notifications, \(unseen) new" : "Notifications")
    }
}

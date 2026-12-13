import SwiftUI
import UserNotifications

@MainActor
@Observable
final class NotificationSettingsViewModel {
    var settings: NotificationSettings?
    var errorMessage: String?
    var saveErrorMessage: String?
    /// iOS has notifications off for the app: the switches can't bring any back until they're on there.
    var isOffInSettings = false
    /// Counts the switches you move, for their tick: loading the page moves none.
    var switchMoves = 0

    private let repository: SocialRepository
    private let onUnauthorized: () -> Void

    init(repository: SocialRepository, onUnauthorized: @escaping () -> Void) {
        self.repository = repository
        self.onUnauthorized = onUnauthorized
    }

    func load() async {
        errorMessage = nil
        if PushNotifications.isAvailable {
            isOffInSettings = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        }
        do {
            settings = try await repository.notificationSettings()
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
            handleUnauthorized(error)
        }
    }

    /// Saves a switch as soon as it moves; a failed save puts it back.
    func set(_ keyPath: WritableKeyPath<NotificationSettings, Bool>, to value: Bool) async {
        guard let before = settings else { return }
        var after = before
        after[keyPath: keyPath] = value
        settings = after
        switchMoves += 1
        do {
            settings = try await repository.updateNotificationSettings(after)
        } catch {
            settings = before
            handleUnauthorized(error)
            if !(error is CancellationError) {
                saveErrorMessage = error.localizedDescription
            }
        }
    }

    private func handleUnauthorized(_ error: Error) {
        if case APIError.unauthorized = error {
            onUnauthorized()
        }
    }
}

/// Settings › Notifications: which pushes come to this phone, each switch saving as it moves. The notifications page lists
/// everything either way. When iOS has Spine's notifications off, a card at the top says so and opens iOS Settings.
struct NotificationSettingsView: View {
    @State private var viewModel: NotificationSettingsViewModel

    init(repository: SocialRepository, onUnauthorized: @escaping () -> Void) {
        _viewModel = State(initialValue: NotificationSettingsViewModel(
            repository: repository,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        SettingsPage(title: "Notifications") {
            content
        }
        .task {
            await viewModel.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await viewModel.load() }
        }
        .sensoryFeedback(.selection, trigger: viewModel.switchMoves)
        .alert("Couldn't save", isPresented: saveErrorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.saveErrorMessage ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isOffInSettings {
            offInSettingsCard
            SettingsGroupGap()
        }

        if let settings = viewModel.settings {
            SettingsMenuHeading(title: "Push notifications")
            SettingsMenuGroup {
                toggle(\.follows, settings: settings, title: "Follows", detail: "New followers and follow requests", systemName: "person.badge.plus")
                toggle(\.comments, settings: settings, title: "Comments", detail: "On your posts, and replies to yours", systemName: "bubble.left")
                toggle(\.likes, settings: settings, title: "Likes", detail: "On your logs, progress and lists", systemName: "heart", showsDivider: false)
            }
            SettingsFootnote(text: "Your notifications page lists everything, whichever of these are on.")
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
            .frame(maxWidth: .infinity, minHeight: 320)
        } else {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity, minHeight: 320)
        }
    }

    /// iOS has the app's notifications off: none of the switches can send anything until they're on there.
    private var offInSettingsCard: some View {
        SettingsMenuGroup {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "bell.slash.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 26, height: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Notifications are off for Spine")
                        .font(SettingsRowText.title)
                        .foregroundStyle(SettingsRowText.titleColor)
                    Text("Turn them on in iOS Settings to get these.")
                        .font(SettingsRowText.detail)
                        .foregroundStyle(SettingsRowText.detailColor)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .settingsRowDivider(true)

            Button {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                HStack {
                    Text("Open Settings")
                        .font(SettingsRowText.title)
                        .foregroundStyle(SettingsRowText.titleColor)
                    Spacer(minLength: 12)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.3))
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 50)
                .contentShape(Rectangle())
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
        }
    }

    private func toggle(
        _ keyPath: WritableKeyPath<NotificationSettings, Bool>,
        settings: NotificationSettings,
        title: String,
        detail: String,
        systemName: String,
        showsDivider: Bool = true
    ) -> some View {
        SettingsToggleRow(
            title: title,
            detail: detail,
            isOn: Binding(
                get: { settings[keyPath: keyPath] },
                set: { value in Task { await viewModel.set(keyPath, to: value) } }
            ),
            showsDivider: showsDivider
        ) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white.opacity(settings[keyPath: keyPath] ? 0.92 : 0.38))
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
        }
    }

    private var saveErrorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.saveErrorMessage != nil },
            set: { if !$0 { viewModel.saveErrorMessage = nil } }
        )
    }
}

/// The Settings row that opens Notifications, naming the kinds that are on ("Follows, Comments, Likes").
struct NotificationSettingsLink: View {
    let repository: SocialRepository
    let onUnauthorized: () -> Void
    @State private var settings: NotificationSettings?

    var body: some View {
        NavigationLink {
            NotificationSettingsView(repository: repository, onUnauthorized: onUnauthorized)
        } label: {
            SettingsMenuRow(title: "Notifications", value: settings.map(Self.summary) ?? "")
        }
        // Again on every return, so a switch changed on the page shows here.
        .onAppear {
            Task {
                // Only a hint on the row: if this fails, the row has no value.
                if let loaded = try? await repository.notificationSettings() {
                    settings = loaded
                }
            }
        }
    }

    nonisolated static func summary(_ settings: NotificationSettings) -> String {
        let on = [(settings.follows, "Follows"), (settings.comments, "Comments"), (settings.likes, "Likes")]
            .filter(\.0)
            .map(\.1)
        return on.isEmpty ? "Off" : on.joined(separator: ", ")
    }
}

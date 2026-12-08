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

/// Settings › Notifications: which pushes come to this phone. The notifications page lists everything either way.
struct NotificationSettingsView: View {
    @State private var viewModel: NotificationSettingsViewModel

    init(repository: SocialRepository, onUnauthorized: @escaping () -> Void) {
        _viewModel = State(initialValue: NotificationSettingsViewModel(
            repository: repository,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        ZStack {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 28) {
                    content
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 36)
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await viewModel.load()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await viewModel.load() }
        }
        .alert("Couldn't save", isPresented: saveErrorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.saveErrorMessage ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isOffInSettings {
            SettingsGroup(title: "Off in iOS Settings") {
                SettingsCard {
                    Button {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        SettingsNavigationRow(
                            title: "Turn On Notifications",
                            detail: "Spine can't send any until they're on in Settings.",
                            systemName: "bell.slash.fill"
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        if let settings = viewModel.settings {
            SettingsGroup(title: "Push notifications") {
                SettingsCard {
                    toggle(\.follows, settings: settings, title: "Follows", detail: "New followers and follow requests", systemName: "person.badge.plus")
                    SettingsDivider()
                    toggle(\.comments, settings: settings, title: "Comments", detail: "Comments on your posts and replies to yours", systemName: "bubble.left.fill")
                    SettingsDivider()
                    toggle(\.likes, settings: settings, title: "Likes", detail: "Likes on your logs, progress and lists", systemName: "heart.fill")
                }
            }
            Text("Notifications on your profile lists everything, whichever of these are on.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.46))
                .padding(.horizontal, 3)
                .padding(.top, -16)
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

    private func toggle(
        _ keyPath: WritableKeyPath<NotificationSettings, Bool>,
        settings: NotificationSettings,
        title: String,
        detail: String,
        systemName: String
    ) -> some View {
        Toggle(isOn: Binding(
            get: { settings[keyPath: keyPath] },
            set: { value in Task { await viewModel.set(keyPath, to: value) } }
        )) {
            SettingsControlLabel(title: title, detail: detail, systemName: systemName)
        }
        .tint(.green)
        .padding(16)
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

import SwiftUI
import UIKit
import UserNotifications

/// Follow pushes: asks permission the first time someone is signed in, sends this phone's token to the
/// backend, and turns a tapped push into a route for the app shell to open.
@MainActor
@Observable
final class PushNotifications: NSObject, UNUserNotificationCenterDelegate {
    var pendingRoute: PushRoute?

    private var deviceToken: String?
    private var repository: SocialRepository?

    /// Debug builds (Spine Dev) are signed for Apple's sandbox; TestFlight builds for production.
    private static var environment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }

    /// Only TestFlight builds are signed for push (the `aps-environment` entitlement, on Release only): Spine Dev's
    /// wildcard profile can't carry it. Spine Dev doesn't ask for permission, so the one-time prompt isn't spent on
    /// notifications that can't arrive; its notifications page works all the same.
    static var isAvailable: Bool {
        #if DEBUG
        false
        #else
        true
        #endif
    }

    /// The number on the app's icon: what the notifications page hasn't shown yet.
    static func setBadge(_ count: Int) {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().setBadgeCount(max(count, 0))
    }

    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asks once, then registers on every launch so a changed token reaches the backend.
    func signedIn(repository: SocialRepository) async {
        guard Self.isAvailable else { return }
        self.repository = repository
        let center = UNUserNotificationCenter.current()
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
            status = await center.notificationSettings().authorizationStatus
        }
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        UIApplication.shared.registerForRemoteNotifications()
        await sendToken()
    }

    /// Stops pushes to this phone before the session ends, while the request can still be signed.
    func signOut() async {
        defer { repository = nil }
        guard let deviceToken, let repository else { return }
        try? await repository.unregisterPushDevice(token: deviceToken)
    }

    func didRegister(deviceToken data: Data) {
        deviceToken = data.map { String(format: "%02x", $0) }.joined()
        Task { await sendToken() }
    }

    private func sendToken() async {
        guard let deviceToken, let repository, let bundleId = Bundle.main.bundleIdentifier else { return }
        try? await repository.registerPushDevice(PushDeviceRegistration(
            token: deviceToken,
            bundleId: bundleId,
            environment: Self.environment
        ))
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // The profile's Notifications number catches up while the app is open.
        await MainActor.run {
            NotificationCenter.default.post(name: .notificationsDidChange, object: nil)
        }
        return [.banner, .list, .sound, .badge]
    }

    /// Stays on the main actor: iOS closes the app when a tapped push is answered from any other thread.
    func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let route = PushRoute(userInfo: response.notification.request.content.userInfo) else { return }
        pendingRoute = route
    }
}

final class SpineAppDelegate: NSObject, UIApplicationDelegate {
    let push = PushNotifications()

    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        push.install()
        return true
    }

    func application(_: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        push.didRegister(deviceToken: deviceToken)
    }
}

extension PushRoute: Identifiable {
    var id: String {
        switch self {
        case let .profile(username): "profile:\(username)"
        case .followRequests: "follow_requests"
        case let .log(entryId): "log:\(entryId)"
        case let .sharedLog(resolution): "shared_log:\(resolution.entryId ?? 0):\(resolution.listId ?? 0)"
        case let .progress(id): "progress:\(id)"
        case let .list(id, showsComments): "list:\(id):\(showsComments)"
        case let .media(ref): "media:\(ref.id)"
        case let .importRun(id): "import:\(id)"
        }
    }
}

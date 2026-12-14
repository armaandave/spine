import ActivityKit
import Foundation

/// Starts, moves and ends an import's Live Activity. Spine Dev moves it itself while it's open (it can't get pushes);
/// TestFlight builds also hand its push token to the server, which moves it while the app is closed.
@MainActor
enum ImportLiveActivity {
    private static var startedAt: [String: Date] = [:]

    static func started(source: ImportSourceKind, taskId: String, repository: ImportRepository) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // One import per source at a time: an earlier one still up is over.
        for activity in Activity<ImportActivityAttributes>.activities where activity.attributes.source == source.key {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        startedAt[taskId] = .now
        let attributes = ImportActivityAttributes(
            source: source.key,
            sourceName: source.name,
            singularNoun: source.noun(1),
            pluralNoun: source.noun(2),
            taskId: taskId
        )
        let state = ImportActivityAttributes.ContentState(matched: 0, total: 0, minutesLeft: nil, phase: "running")
        let pushType: PushType? = PushNotifications.isAvailable ? .token : nil
        guard let activity = try? Activity.request(
            attributes: attributes,
            content: ActivityContent(state: state, staleDate: nil),
            pushType: pushType
        ) else { return }
        guard pushType != nil else { return }
        Task {
            for await tokenData in activity.pushTokenUpdates {
                let token = tokenData.map { String(format: "%02x", $0) }.joined()
                try? await repository.registerLiveActivity(
                    taskId: taskId,
                    registration: LiveActivityRegistration(
                        token: token,
                        environment: environment,
                        bundleId: Bundle.main.bundleIdentifier ?? ""
                    )
                )
            }
        }
    }

    static func update(taskId: String, run: ImportRun?) {
        guard let activity = activity(for: taskId), let run else { return }
        let elapsed = Date.now.timeIntervalSince(startedAt[taskId] ?? run.createdDate ?? .now)
        let state = ImportActivityAttributes.ContentState(
            matched: run.matched,
            total: run.total ?? 0,
            minutesLeft: ImportProgressMath.minutesLeft(matched: run.matched, total: run.total, elapsed: elapsed),
            phase: "running"
        )
        guard state != activity.content.state else { return }
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    static func finish(taskId: String, run: ImportRun?, failed: Bool) {
        startedAt[taskId] = nil
        guard let activity = activity(for: taskId) else { return }
        let state = ImportActivityAttributes.ContentState(
            matched: run?.matched ?? activity.content.state.matched,
            total: run?.total ?? activity.content.state.total,
            minutesLeft: nil,
            phase: failed ? "failed" : "done"
        )
        Task {
            await activity.end(
                ActivityContent(state: state, staleDate: nil),
                dismissalPolicy: .after(.now.addingTimeInterval(60 * 60))
            )
        }
    }

    /// Takes down the source's activity that still says it's running, once nothing will move it again: the import was
    /// put away (Done, signing out, an import the server no longer knows), or, `unlessPushed`, the app stopped
    /// following it and the server can't move it either (Spine Dev gets no pushes).
    static func drop(source: ImportSourceKind, unlessPushed: Bool = false) {
        if unlessPushed, PushNotifications.isAvailable { return }
        for activity in Activity<ImportActivityAttributes>.activities
        where activity.attributes.source == source.key && activity.activityState == .active {
            startedAt[activity.attributes.taskId] = nil
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private static func activity(for taskId: String) -> Activity<ImportActivityAttributes>? {
        Activity<ImportActivityAttributes>.activities.first { $0.attributes.taskId == taskId }
    }

    /// Debug builds (Spine Dev) are signed for Apple's sandbox; TestFlight builds for production.
    private static var environment: String {
        #if DEBUG
        "sandbox"
        #else
        "production"
        #endif
    }
}

nonisolated enum ImportProgressMath {
    /// Minutes left at the pace so far, rounded up; nil until there's enough of it done to tell.
    static func minutesLeft(matched: Int, total: Int?, elapsed: TimeInterval) -> Int? {
        guard let total, total > 0, matched < total, elapsed > 0 else { return nil }
        guard matched >= max(3, total / 20) else { return nil }
        let remaining = elapsed / Double(matched) * Double(total - matched)
        return max(1, Int((remaining / 60).rounded(.up)))
    }

    /// How much of the file is done, 0 to 1; 0 until the server knows how many titles it has.
    static func fraction(matched: Int, total: Int?) -> Double {
        guard let total, total > 0 else { return 0 }
        return min(1, max(0, Double(matched) / Double(total)))
    }
}

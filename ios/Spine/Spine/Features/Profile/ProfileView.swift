import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class ProfileViewModel {
    var profile: UserProfile?
    var recentActivityItems: [ActivityItem] = []
    var inProgressItems: [LibraryItem] = []
    /// The This Year section under the menu; nil until it loads, and on a restricted profile.
    var year: ProfileYear?
    /// The signature beside the @handle (STAT-313); nil until it loads, and on a restricted profile.
    var ratings: ProfileRatings?
    /// The lists tagged "profile" under Recent Activity; nil until they load, and on a restricted profile.
    var pinnedLists: [CustomListSummary]?
    var isLoading = true
    var isLoadingInProgress = false
    var isLoadingActivity = false
    var errorMessage: String?
    var activityErrorMessage: String?
    var inProgressErrorMessage: String?
    var hofErrorMessage: String?
    /// What the Follow button on someone else's profile says.
    var followState = FollowState.none
    var socialMessage: SocialActionMessage?
    /// How many notifications you haven't seen, on your own profile's Notifications row (and the app's badge).
    var unseenNotifications = 0

    private let profileRepository: ProfileRepository
    private let trackingRepository: TrackingRepository
    private let activityRepository: ActivityRepository
    private let socialRepository: SocialRepository
    /// Nil leaves the pinned lists out.
    private let listRepository: ListRepository?
    private let onUnauthorized: () -> Void
    private let username: String?
    private var requestGeneration = 0
    /// Pull to refresh asks for a new wall; every other load keeps this session's.
    private var dealsNewWall = false
    /// A save or a log elsewhere changed what the rail says. It reloads when the cover that made the change closes,
    /// not for every write, so nothing walks the history while a title's page is still open.
    private var isStale = false

    init(
        profileRepository: ProfileRepository,
        trackingRepository: TrackingRepository,
        activityRepository: ActivityRepository,
        socialRepository: SocialRepository? = nil,
        listRepository: ListRepository? = nil,
        username: String? = nil,
        onUnauthorized: @escaping () -> Void
    ) {
        self.profileRepository = profileRepository
        self.trackingRepository = trackingRepository
        self.activityRepository = activityRepository
        self.socialRepository = socialRepository ?? AppRepositories.current().social
        self.listRepository = listRepository
        self.username = username
        self.onUnauthorized = onUnauthorized
    }

    /// Someone else's private account you don't follow, or one you block: only its header shows.
    var isRestricted: Bool {
        profile?.isRestricted ?? false
    }

    /// The signed-in user's own profile refreshes each time it appears, so changes made elsewhere show up.
    /// Another user's profile loads once.
    func loadOnAppear() async {
        guard username == nil || profile == nil else { return }
        await load()
    }

    func load() async {
        requestGeneration += 1
        let generation = requestGeneration
        isStale = false
        // Placeholders show only on the first load; a refresh keeps what's on screen until new data arrives.
        let isFirstLoad = profile == nil
        isLoading = isFirstLoad
        errorMessage = nil
        isLoadingInProgress = false
        isLoadingActivity = false
        defer {
            if generation == requestGeneration {
                isLoading = false
            }
        }

        do {
            let loadedProfile: UserProfile
            if let username {
                loadedProfile = try await profileRepository.profile(username: username)
            } else {
                loadedProfile = try await profileRepository.me()
            }
            guard generation == requestGeneration else { return }
            profile = loadedProfile
            followState = FollowState(relationship: loadedProfile.viewerRelationship)
            if !loadedProfile.isRestricted {
                isLoadingInProgress = isFirstLoad
                isLoadingActivity = isFirstLoad
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration else { return }
            errorMessage = error.localizedDescription
            if case APIError.unauthorized = error {
                onUnauthorized()
            }
            return
        }

        guard !isRestricted else {
            inProgressItems = []
            recentActivityItems = []
            year = nil
            ratings = nil
            pinnedLists = nil
            return
        }
        // The signature sits in the hero: it loads alongside the sections below, never ahead of them.
        async let ratingsLoaded: Void = loadRatings(generation: generation)
        await loadInProgressItems(generation: generation)
        await loadRecentActivity(generation: generation)
        await loadPinnedLists(generation: generation)
        await loadYear(generation: generation)
        await ratingsLoaded
    }

    /// Your own profile's Notifications row: read when the profile opens, when the app comes back, and when a push
    /// lands or the page is seen. A read that fails leaves the number as it was.
    func loadUnseenNotifications() async {
        guard username == nil,
              let count = try? await socialRepository.unseenNotificationCount(),
              !Task.isCancelled else { return }
        unseenNotifications = count
        PushNotifications.setBadge(count)
    }

    /// A list was made, edited or deleted: its tags may have changed.
    func reloadPinnedLists() async {
        guard !isRestricted else { return }
        await loadPinnedLists(generation: requestGeneration)
    }

    func block() async {
        let blocked = await socialAction { [self] in
            guard let username else { return }
            try await socialRepository.block(username: username)
        }
        if blocked {
            // Blocking ends follows both ways.
            NotificationCenter.default.post(name: .followsDidChange, object: nil)
        }
        await load()
    }

    func unblock() async {
        await socialAction { [self] in
            guard let username else { return }
            try await socialRepository.unblock(username: username)
        }
        await load()
    }

    func report() async {
        let sent = await socialAction { [self] in
            guard let username else { return }
            try await socialRepository.report(username: username)
        }
        if sent {
            socialMessage = SocialActionMessage(title: "Report sent", message: "Thanks for letting us know.")
        }
    }

    func removeFollower() async {
        await socialAction { [self] in
            guard let username else { return }
            try await socialRepository.removeFollower(username: username)
        }
        await load()
    }

    @discardableResult
    private func socialAction(_ action: () async throws -> Void) async -> Bool {
        do {
            try await action()
            return true
        } catch is CancellationError {
            return false
        } catch {
            socialMessage = SocialActionMessage(title: "Couldn't update", message: error.localizedDescription)
            handleUnauthorized(error)
            return false
        }
    }

    func reload() async {
        await load()
    }

    /// Pull to refresh: everything reloads, and the This Year wall is dealt again.
    func pullToRefresh() async {
        dealsNewWall = true
        // A load that stops before the wall (a failed fetch, a newer load) leaves no new deal for a later one.
        defer { dealsNewWall = false }
        await load()
    }

    func markStale() {
        isStale = true
    }

    /// Reloads when something changed since the last load; the title and person covers call it as they close.
    func reloadIfStale() async {
        guard isStale else { return }
        await load()
    }

    private func loadRecentActivity(generation: Int) async {
        guard let username = profile?.username else {
            recentActivityItems = []
            activityErrorMessage = nil
            isLoadingActivity = false
            return
        }

        defer {
            if generation == requestGeneration {
                isLoadingActivity = false
            }
        }

        do {
            let activity = try await activityRepository.userActivity(
                username: username,
                limit: ProfileRecentActivityRailModel.fetchLimit
            )
            guard generation == requestGeneration else { return }
            recentActivityItems = activity
            activityErrorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration else { return }
            activityErrorMessage = error.localizedDescription
            handleUnauthorized(error)
        }
    }

    private func loadInProgressItems(generation: Int) async {
        let mediaTypes = InProgressLibraryLoader.mediaTypes(from: profile)
        guard !mediaTypes.isEmpty else {
            inProgressItems = []
            inProgressErrorMessage = nil
            isLoadingInProgress = false
            return
        }

        defer {
            if generation == requestGeneration {
                isLoadingInProgress = false
            }
        }

        do {
            let items = try await InProgressLibraryLoader.load(
                mediaTypes: mediaTypes,
                trackingRepository: username.map(trackingRepository.owned(by:)) ?? trackingRepository,
                limit: 8
            )
            guard generation == requestGeneration else { return }
            inProgressItems = items
            inProgressErrorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration else { return }
            inProgressErrorMessage = error.localizedDescription
            handleUnauthorized(error)
        }
    }

    /// This year's numbers, the Stats page's own (STAT-312). The section sits last and is extra: a failed load keeps
    /// what's on screen, and on a first load the section stays hidden.
    private func loadYear(generation: Int) async {
        let dealsNew = dealsNewWall
        dealsNewWall = false
        do {
            let loaded = try await profileRepository.statsYear(username: username)
            guard generation == requestGeneration else { return }
            // The session's wall: the same one each time the profile shows, until pull to refresh or the next launch.
            let key = "\(profile?.username ?? username ?? "")/\(loaded.year)"
            year = loaded.withPosters(ProfileYearWallSession.shared.posters(for: key, from: loaded.posters, dealNew: dealsNew))
        } catch is CancellationError {
            return
        } catch {
            handleUnauthorized(error)
        }
    }

    /// The owner's lists tagged "profile" that you may see, the last edited three. They are extra: a failed load keeps
    /// what's on screen, and on a first load the section stays hidden.
    private func loadPinnedLists(generation: Int) async {
        guard let listRepository, let owner = profile?.username else { return }
        do {
            let response = try await listRepository.tagged(
                ProfilePinnedLists.tag,
                owner: owner,
                page: nil,
                browse: ProfilePinnedLists.browse
            )
            guard generation == requestGeneration else { return }
            pinnedLists = ProfilePinnedLists.pinned(from: response.results)
        } catch is CancellationError {
            return
        } catch {
            handleUnauthorized(error)
        }
    }

    /// The signature's ratings, the Stats page's own (STAT-313). It is extra: a failed load keeps what's on screen, and
    /// on a first load the signature stays hidden.
    private func loadRatings(generation: Int) async {
        do {
            let loaded = try await profileRepository.statsRatings(username: username)
            guard generation == requestGeneration else { return }
            ratings = loaded
        } catch is CancellationError {
            return
        } catch {
            handleUnauthorized(error)
        }
    }

    private func handleUnauthorized(_ error: Error) {
        if case APIError.unauthorized = error {
            onUnauthorized()
        }
    }

    /// Takes a pick off the Hall of Fame from the profile's long-press menu: gone at once, back if the save fails.
    func removeHallOfFamePick(_ item: MediaSummary) async {
        guard let profile else { return }
        let before = profile.hallOfFamePicks
        let remaining = before.filter { $0.id != item.id }
        self.profile = profile.replacingHallOfFame(remaining)
        hofErrorMessage = nil

        do {
            let saved = try await profileRepository.saveHallOfFame(refs: remaining.map(\.ref))
            self.profile = self.profile?.replacingHallOfFame(saved)
        } catch {
            self.profile = self.profile?.replacingHallOfFame(before)
            hofErrorMessage = error.localizedDescription
            handleUnauthorized(error)
        }
    }
}

/// The rows of Settings › Logging. Quick log date is gone (TV-901): it only ever dated TV fills, which stay undated
/// (TV-301). Its stored value is kept and saved back unchanged.
enum LoggingSettingsRow: String, CaseIterable, Identifiable {
    case weekStarts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .weekStarts: "Week starts"
        }
    }

    var systemName: String {
        switch self {
        case .weekStarts: "calendar"
        }
    }
}

@MainActor
@Observable
final class ProfileSettingsViewModel {
    var profile: UserProfile?
    var settingsOptions = SettingsOptions(dateFormats: [], timeFormats: [], weekStartDays: [], quickWatchDates: [])
    var mediaTypes: [String] = []
    var displayName = ""
    var username = ""
    var bio = ""
    var pronouns = ""
    var location = ""
    var isPrivate = false
    var enabledMediaTypes: Set<String> = []
    var dateFormat = "Y-m-d"
    var timeFormat = "H:i"
    var weekStartDay = "monday"
    var quickWatchDate = "current_date"
    var releaseNotificationsEnabled = true
    var dailyDigestEnabled = true
    var aiEnabled = false
    var aiSaveError: String?
    var oldPassword = ""
    var newPassword = ""
    var newPasswordConfirm = ""
    var isLoadingOptions = false
    var isSavingProfile = false
    var isSavingAvatar = false
    var isSavingPreferences = false
    var isSavingPassword = false
    var errorMessage: String?
    var successMessage: String?
    var fieldErrors: [String: String] = [:]

    private let profileRepository: ProfileRepository
    private let mediaRepository: MediaRepository
    private let onUnauthorized: () -> Void

    init(profileRepository: ProfileRepository, mediaRepository: MediaRepository, onUnauthorized: @escaping () -> Void) {
        self.profileRepository = profileRepository
        self.mediaRepository = mediaRepository
        self.onUnauthorized = onUnauthorized
    }

    func load(profile: UserProfile?) {
        self.profile = profile
        guard let profile else { return }
        displayName = profile.displayName
        username = profile.username
        bio = profile.bio ?? ""
        pronouns = profile.pronouns ?? ""
        location = profile.location ?? ""
        isPrivate = profile.isPrivate
        enabledMediaTypes = Set(profile.preferences.enabledMediaTypes)
        dateFormat = profile.preferences.dateFormat ?? "Y-m-d"
        timeFormat = profile.preferences.timeFormat ?? "H:i"
        weekStartDay = profile.preferences.weekStartDay ?? "monday"
        quickWatchDate = profile.preferences.quickWatchDate ?? "current_date"
        releaseNotificationsEnabled = profile.preferences.releaseNotificationsEnabled
        dailyDigestEnabled = profile.preferences.dailyDigestEnabled
        aiEnabled = profile.preferences.aiEnabled ?? false
    }

    /// Seeds the form once. Settings' root reappears after every pushed page, and the profile it was
    /// opened with can still be the pre-save copy then, so reloading would undo what was just saved.
    func loadIfNeeded(profile: UserProfile?) {
        guard self.profile == nil else { return }
        load(profile: profile)
    }

    func loadOptions() async {
        guard mediaTypes.isEmpty else { return }
        isLoadingOptions = true
        defer { isLoadingOptions = false }

        do {
            let meta = try await mediaRepository.meta()
            // Seasons and episodes follow TV, so they get no toggle of their own.
            mediaTypes = meta.mediaTypes.filter { !["episode", "season"].contains($0) }
            settingsOptions = meta.settingsOptions ?? settingsOptions
        } catch {
            mediaTypes = Array(Set(APIConstants.fallbackMediaTypes).union(enabledMediaTypes)).sorted()
        }
    }

    var hasProfileChanges: Bool {
        guard let profile else { return false }
        return displayName != profile.displayName
            || username != profile.username
            || bio != (profile.bio ?? "")
            || pronouns != (profile.pronouns ?? "")
            || location != (profile.location ?? "")
            || isPrivate != profile.isPrivate
    }

    var hasPreferenceChanges: Bool {
        guard let profile else { return false }
        let preferences = profile.preferences
        return enabledMediaTypes != Set(preferences.enabledMediaTypes)
            || dateFormat != (preferences.dateFormat ?? "Y-m-d")
            || timeFormat != (preferences.timeFormat ?? "H:i")
            || weekStartDay != (preferences.weekStartDay ?? "monday")
            || quickWatchDate != (preferences.quickWatchDate ?? "current_date")
            || releaseNotificationsEnabled != preferences.releaseNotificationsEnabled
            || dailyDigestEnabled != preferences.dailyDigestEnabled
    }

    @discardableResult
    func saveProfile() async -> UserProfile? {
        let trimmedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUsername.isEmpty else {
            fieldErrors = ["username": "Username is required."]
            return nil
        }

        isSavingProfile = true
        clearMessages()
        defer { isSavingProfile = false }

        do {
            let updated = try await profileRepository.updateProfile(ProfileUpdateRequest(
                username: trimmedUsername,
                displayName: displayName,
                bio: bio,
                pronouns: pronouns,
                location: location,
                isPrivate: isPrivate
            ))
            apply(updated, message: "Profile updated.")
            return updated
        } catch {
            handle(error)
            return nil
        }
    }

    @discardableResult
    func saveAvatar(from item: PhotosPickerItem?) async -> UserProfile? {
        guard let item else { return nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { return nil }
            let type = item.supportedContentTypes.first
            let mimeType = type?.preferredMIMEType ?? "image/jpeg"
            let fileExtension = type?.preferredFilenameExtension ?? "jpg"
            return await uploadAvatar(imageData: data, fileName: "avatar.\(fileExtension)", mimeType: mimeType)
        } catch {
            handle(error)
            return nil
        }
    }

    @discardableResult
    func uploadAvatar(imageData: Data, fileName: String, mimeType: String) async -> UserProfile? {
        isSavingAvatar = true
        clearMessages()
        defer { isSavingAvatar = false }

        do {
            let avatarUrl = try await profileRepository.uploadAvatar(imageData: imageData, fileName: fileName, mimeType: mimeType)
            guard let updated = profile?.replacingAvatarUrl(avatarUrl) else { return nil }
            apply(updated, message: "Photo updated.")
            return updated
        } catch {
            handle(error)
            return nil
        }
    }

    @discardableResult
    func removeAvatar() async -> UserProfile? {
        isSavingAvatar = true
        clearMessages()
        defer { isSavingAvatar = false }

        do {
            let avatarUrl = try await profileRepository.deleteAvatar()
            guard let updated = profile?.replacingAvatarUrl(avatarUrl) else { return nil }
            apply(updated, message: "Photo removed.")
            return updated
        } catch {
            handle(error)
            return nil
        }
    }

    @discardableResult
    func savePreferences() async -> UserProfile? {
        guard !enabledMediaTypes.isEmpty else {
            fieldErrors = ["enabled_media_types": "Enable at least one media type."]
            return nil
        }

        isSavingPreferences = true
        clearMessages()
        defer { isSavingPreferences = false }

        do {
            let preferences = try await profileRepository.updatePreferences(PreferencesUpdateRequest(
                enabledMediaTypes: enabledMediaTypes.sorted(),
                dateFormat: dateFormat,
                timeFormat: timeFormat,
                weekStartDay: weekStartDay,
                quickWatchDate: quickWatchDate,
                releaseNotificationsEnabled: releaseNotificationsEnabled,
                dailyDigestEnabled: dailyDigestEnabled
            ))
            guard let updated = profile?.replacingPreferences(preferences) else { return nil }
            apply(updated, message: "Preferences updated.")
            return updated
        } catch {
            handle(error)
            return nil
        }
    }

    /// Saves the AI switch as soon as it moves, on its own; a failed save puts it back.
    @discardableResult
    func setAIEnabled(_ enabled: Bool) async -> UserProfile? {
        let before = aiEnabled
        aiEnabled = enabled
        do {
            let preferences = try await profileRepository.updatePreferences(PreferencesUpdateRequest(aiEnabled: enabled))
            guard let updated = profile?.replacingPreferences(preferences) else { return nil }
            // Only the switch: other pages' unsaved edits stay as they are.
            profile = updated
            aiEnabled = preferences.aiEnabled ?? enabled
            NotificationCenter.default.post(name: .profileDidUpdate, object: nil, userInfo: ["profile": updated])
            return updated
        } catch {
            aiEnabled = before
            if case APIError.unauthorized = error {
                onUnauthorized()
            } else if !(error is CancellationError) {
                aiSaveError = error.localizedDescription
            }
            return nil
        }
    }

    func changePassword() async -> Bool {
        guard newPassword == newPasswordConfirm else {
            fieldErrors = ["new_password_confirm": "Passwords do not match."]
            return false
        }
        guard newPassword.count >= 8 else {
            fieldErrors = ["new_password": "Password must be at least 8 characters."]
            return false
        }

        isSavingPassword = true
        clearMessages()
        defer { isSavingPassword = false }

        do {
            try await profileRepository.changePassword(PasswordChangeRequest(
                oldPassword: oldPassword,
                newPassword: newPassword,
                newPasswordConfirm: newPasswordConfirm
            ))
            oldPassword = ""
            newPassword = ""
            newPasswordConfirm = ""
            successMessage = "Password updated."
            return true
        } catch {
            handle(error)
            return false
        }
    }

    private func apply(_ updated: UserProfile, message: String) {
        profile = updated
        load(profile: updated)
        successMessage = message
        NotificationCenter.default.post(name: .profileDidUpdate, object: nil, userInfo: ["profile": updated])
    }

    private func clearMessages() {
        errorMessage = nil
        successMessage = nil
        fieldErrors = [:]
    }

    private func handle(_ error: Error) {
        fieldErrors = APIValidationMessages.fieldErrors(from: error)
        errorMessage = fieldErrors.isEmpty ? error.localizedDescription : fieldErrors.values.joined(separator: "\n")
        if case APIError.unauthorized = error {
            onUnauthorized()
        }
    }
}

enum APIValidationMessages {
    static func fieldErrors(from error: Error) -> [String: String] {
        guard case let APIError.httpStatus(_, body) = error,
              let data = body?.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return [:]
        }
        if let error = json["error"] as? [String: Any],
           let fields = error["fields"] as? [String: Any] {
            return flatten(fields)
        }
        return flatten(json)
    }

    private static func flatten(_ fields: [String: Any]) -> [String: String] {
        fields.compactMapValues { value in
            if let messages = value as? [String] {
                return messages.first
            }
            if let messages = value as? [Any] {
                return messages.first.map { String(describing: $0) }
            }
            return value as? String
        }
    }
}

private struct ProfileTopSafeAreaInsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private let profileElementSpacing: CGFloat = 8

struct ProfileView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var viewModel: ProfileViewModel
    @State private var selectedRef: MediaRef?
    @State private var selectedPerson: PersonRef?
    /// A Recent activity poster's log or day of progress.
    @State private var selectedPost: ActivityPostRef?
    @State private var isSettingsPresented = false
    @State private var isSharing = false
    @State private var isHallOfFameEditorPresented = false
    /// Only the hero reads it, so scrolling redraws the header, not the whole page.
    @State private var heroScroll = ProfileHeroScroll()
    @State private var profileLock = TitleLock()
    @State private var handleLock = TitleLock()
    @State private var topSafeAreaInset: CGFloat = 0
    @State private var statusBarHeight: CGFloat = 0
    @State private var screenWidth: CGFloat = 0
    @State private var isProfileBackdropSearchPresented = false
    @State private var pendingSocialAction: ProfileSocialAction?

    private let profileRepository: ProfileRepository
    private let mediaRepository: MediaRepository
    private let trackingRepository: TrackingRepository
    private let activityRepository: ActivityRepository
    private let diaryRepository: DiaryRepository
    private let listRepository: ListRepository
    private let peopleRepository: PeopleRepository
    private let streamingRepository: StreamingRepository
    private let socialRepository: SocialRepository
    private let importCoordinator: LetterboxdImportCoordinator?
    private let storygraphImportCoordinator: StoryGraphImportCoordinator?
    private let goodreadsImportCoordinator: GoodreadsImportCoordinator?
    private let marginsImportCoordinator: MarginsImportCoordinator?
    private let myAnimeListImportCoordinator: MyAnimeListImportCoordinator?
    private let currentUserId: Int?
    private let onLogout: () -> Void
    private let onOpenDiary: () -> Void
    private let onOpenLibrary: (LibraryShelf) -> Void
    private let selectedTab: AppTab
    private let onSelectTab: (AppTab) -> Void
    private let onUnauthorized: () -> Void
    private let username: String?
    private let isPushedProfile: Bool
    /// The AI tab has Library's place: Library opens as a page here.
    private let opensLibraryHere: Bool

    private var isOwnProfile: Bool {
        username == nil
    }

    init(
        profileRepository: ProfileRepository,
        diaryRepository: DiaryRepository,
        mediaRepository: MediaRepository,
        trackingRepository: TrackingRepository,
        activityRepository: ActivityRepository,
        listRepository: ListRepository,
        peopleRepository: PeopleRepository,
        streamingRepository: StreamingRepository = AppRepositories.current().streaming,
        socialRepository: SocialRepository = AppRepositories.current().social,
        importCoordinator: LetterboxdImportCoordinator? = nil,
        storygraphImportCoordinator: StoryGraphImportCoordinator? = nil,
        goodreadsImportCoordinator: GoodreadsImportCoordinator? = nil,
        marginsImportCoordinator: MarginsImportCoordinator? = nil,
        myAnimeListImportCoordinator: MyAnimeListImportCoordinator? = nil,
        currentUserId: Int? = nil,
        onLogout: @escaping () -> Void,
        onOpenDiary: @escaping () -> Void,
        onOpenLibrary: @escaping (LibraryShelf) -> Void,
        selectedTab: AppTab = .profile,
        onSelectTab: @escaping (AppTab) -> Void = { _ in },
        username: String? = nil,
        isPushedProfile: Bool = false,
        opensLibraryHere: Bool = false,
        onUnauthorized: @escaping () -> Void = {}
    ) {
        _viewModel = State(initialValue: ProfileViewModel(
            profileRepository: profileRepository,
            trackingRepository: trackingRepository,
            activityRepository: activityRepository,
            socialRepository: socialRepository,
            listRepository: listRepository,
            username: username,
            onUnauthorized: onUnauthorized
        ))
        self.profileRepository = profileRepository
        self.mediaRepository = mediaRepository
        self.trackingRepository = trackingRepository
        self.activityRepository = activityRepository
        self.diaryRepository = diaryRepository
        self.listRepository = listRepository
        self.peopleRepository = peopleRepository
        self.streamingRepository = streamingRepository
        self.socialRepository = socialRepository
        self.importCoordinator = importCoordinator
        self.storygraphImportCoordinator = storygraphImportCoordinator
        self.goodreadsImportCoordinator = goodreadsImportCoordinator
        self.marginsImportCoordinator = marginsImportCoordinator
        self.myAnimeListImportCoordinator = myAnimeListImportCoordinator
        self.currentUserId = currentUserId
        self.onLogout = onLogout
        self.onOpenDiary = onOpenDiary
        self.onOpenLibrary = onOpenLibrary
        self.selectedTab = selectedTab
        self.onSelectTab = onSelectTab
        self.onUnauthorized = onUnauthorized
        self.username = username
        self.isPushedProfile = isPushedProfile
        self.opensLibraryHere = opensLibraryHere
    }

    var body: some View {
        if isOwnProfile && !isPushedProfile {
            NavigationStack {
                profileScreen
            }
        } else {
            profileScreen
        }
    }

    private var profileScreen: some View {
        profileContent
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .task {
                await viewModel.loadOnAppear()
            }
            .modifier(ProfileNotificationsCount(viewModel: viewModel))
            .onReceive(NotificationCenter.default.publisher(for: .letterboxdImportDidSucceed)) { _ in
                Swift.Task<Void, Never> { await viewModel.reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .storygraphImportDidSucceed)) { _ in
                Swift.Task<Void, Never> { await viewModel.reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .goodreadsImportDidSucceed)) { _ in
                Swift.Task<Void, Never> { await viewModel.reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .marginsImportDidSucceed)) { _ in
                Swift.Task<Void, Never> { await viewModel.reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .myAnimeListImportDidSucceed)) { _ in
                Swift.Task<Void, Never> { await viewModel.reload() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .customListsDidChange)) { _ in
                Swift.Task<Void, Never> { await viewModel.reloadPinnedLists() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .mediaStateDidChange)) { _ in
                if selectedRef == nil && selectedPerson == nil && selectedPost == nil {
                    // A change from another tab: nothing of the profile is open, so reload as before.
                    Swift.Task<Void, Never> { await viewModel.reload() }
                } else {
                    viewModel.markStale()
                }
            }
            .pushDestination(item: $selectedRef, onDismiss: {
                // A save made on the page it opened reloads here when that page goes back.
                Swift.Task<Void, Never> { await viewModel.reloadIfStale() }
            }) { ref in
                MediaDetailView(
                    ref: ref,
                    mediaRepository: mediaRepository,
                    trackingRepository: trackingRepository,
                    diaryRepository: diaryRepository,
                    listRepository: listRepository,
                    peopleRepository: peopleRepository,
                    currentUserId: currentUserId ?? viewModel.profile?.id,
                    selectedTab: selectedTab,
                    onSelectTab: onSelectTab,
                    onUnauthorized: onUnauthorized
                )
            }
            .pushDestination(item: $selectedPerson, onDismiss: {
                Swift.Task<Void, Never> { await viewModel.reloadIfStale() }
            }) { ref in
                PersonDetailView(
                    ref: ref,
                    peopleRepository: peopleRepository,
                    mediaRepository: mediaRepository,
                    trackingRepository: trackingRepository,
                    diaryRepository: diaryRepository,
                    listRepository: listRepository,
                    currentUserId: currentUserId ?? viewModel.profile?.id,
                    selectedTab: selectedTab,
                    onSelectTab: onSelectTab,
                    onUnauthorized: onUnauthorized
                )
            }
            .pushDestination(item: $selectedPost, onDismiss: {
                // An edit or delete made on the post reloads here when it goes back.
                Swift.Task<Void, Never> { await viewModel.reloadIfStale() }
            }) { post in
                switch post {
                case let .log(id):
                    DiaryLogDetailView(
                        entryId: id,
                        diaryRepository: diaryRepository,
                        mediaRepository: mediaRepository,
                        trackingRepository: trackingRepository,
                        currentUserId: currentUserId ?? viewModel.profile?.id,
                        selectedTab: selectedTab,
                        onSelectTab: onSelectTab,
                        onUnauthorized: onUnauthorized
                    )
                case let .progress(id):
                    ProgressPostDetailView(
                        progressId: id,
                        activityRepository: activityRepository,
                        diaryRepository: diaryRepository,
                        mediaRepository: mediaRepository,
                        trackingRepository: trackingRepository,
                        currentUserId: currentUserId ?? viewModel.profile?.id,
                        selectedTab: selectedTab,
                        onSelectTab: onSelectTab,
                        onUnauthorized: onUnauthorized
                    )
                case .list:
                    EmptyView()
                }
            }
            .sheet(isPresented: $isSharing) {
                shareSheet
            }
            .sheet(isPresented: $isSettingsPresented) {
                if let importCoordinator,
                   let storygraphImportCoordinator,
                   let goodreadsImportCoordinator,
                   let marginsImportCoordinator,
                   let myAnimeListImportCoordinator {
                    ProfileSettingsSheet(
                        profile: viewModel.profile,
                        profileRepository: profileRepository,
                        mediaRepository: mediaRepository,
                        streamingRepository: streamingRepository,
                        socialRepository: socialRepository,
                        onProfileUpdated: { updated in
                            viewModel.profile = updated
                            Swift.Task<Void, Never> { await viewModel.reload() }
                        },
                        onUnauthorized: onUnauthorized,
                        importCoordinator: importCoordinator,
                        storygraphImportCoordinator: storygraphImportCoordinator,
                        goodreadsImportCoordinator: goodreadsImportCoordinator,
                        marginsImportCoordinator: marginsImportCoordinator,
                        myAnimeListImportCoordinator: myAnimeListImportCoordinator,
                        onLogout: onLogout
                    )
                }
            }
            .sheet(isPresented: $isHallOfFameEditorPresented) {
                if let profile = viewModel.profile {
                    NavigationStack {
                        HallOfFameEditorView(
                            profile: profile,
                            profileRepository: profileRepository,
                            mediaRepository: mediaRepository,
                            onUnauthorized: onUnauthorized
                        ) { picks in
                            viewModel.profile = viewModel.profile?.replacingHallOfFame(picks)
                        }
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done", systemImage: "checkmark") {
                                    isHallOfFameEditorPresented = false
                                }
                            }
                        }
                    }
                    .preferredColorScheme(.dark)
                }
            }
            .fullScreenCover(isPresented: $isProfileBackdropSearchPresented) {
                ProfileBackdropSearchView(
                    mediaRepository: mediaRepository,
                    profileRepository: profileRepository,
                    currentBackdropURL: viewModel.profile?.profileBackdropUrl,
                    onUnauthorized: onUnauthorized
                ) { response in
                    applyProfileBackdrop(response)
                }
            }
            .confirmationDialog(
                pendingSocialAction?.title(username: viewModel.profile?.username ?? "") ?? "",
                isPresented: pendingSocialActionBinding,
                titleVisibility: .visible,
                presenting: pendingSocialAction
            ) { action in
                Button(action.confirmTitle, role: .destructive) {
                    Swift.Task<Void, Never> { await perform(action) }
                }
            } message: { action in
                Text(action.message(displayName: viewModel.profile?.displayName ?? ""))
            }
            .alert(
                viewModel.socialMessage?.title ?? "",
                isPresented: socialMessageBinding,
                presenting: viewModel.socialMessage
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { message in
                Text(message.message)
            }
            .alert("Hall of Fame Update Failed", isPresented: hofErrorBinding) {
                Button("OK") {
                    viewModel.hofErrorMessage = nil
                }
            } message: {
                Text(viewModel.hofErrorMessage ?? "")
            }
            .navigationPage(isPushedProfile ? .page : .root)
    }

    private var profileContent: some View {
        ZStack(alignment: .top) {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                Group {
                    if viewModel.isLoading, viewModel.profile == nil {
                        ProgressView()
                            .tint(.white)
                            .frame(maxWidth: .infinity, minHeight: 520)
                    } else if let error = viewModel.errorMessage, viewModel.profile == nil {
                        ContentUnavailableView("Could not load profile", systemImage: "exclamationmark.triangle", description: Text(error))
                            .foregroundStyle(.white)
                            .padding(.top, 120)
                    } else if let profile = viewModel.profile {
                        VStack(alignment: .leading, spacing: 0) {
                            ProfileHeroScrollReader(
                                scroll: heroScroll,
                                foldDistance: heroFoldDistance(profile),
                                reduceMotion: reduceMotion
                            ) { collapse in
                                hero(profile, collapseProgress: collapse)
                            }
                            if profile.isRestricted {
                                restrictedCard(profile)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 20)
                            } else {
                                inProgressSection
                                    .padding(.horizontal, 16)
                                    .padding(.top, 20)
                                activitySection
                                    .padding(.horizontal, 16)
                                    .padding(.top, 20)
                                pinnedListsSection
                                profileMenuSection(profile)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 20)
                                    // Over the This Year wall, whose top tucks under the Stats row.
                                    .zIndex(1)
                                if let year = viewModel.year, year.titles > 0 {
                                    ProfileYearSection(year: year, pictureURL: profileBackdropURL(from: profile)) { mediaType, period in
                                        statsView(profile, period: period, mediaType: mediaType)
                                    }
                                    .padding(.horizontal, 16)
                                }
                            }
                        }
                        .padding(.bottom, 100)
                    }
                }
                .spineContentTransition(value: contentPhase)
            }
            .scrollContentBackground(.hidden)
            .ignoresSafeArea(edges: .top)
            .refreshable {
                await viewModel.pullToRefresh()
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, geometry.contentOffset.y)
            } action: { _, offset in
                heroScroll.offset = offset
            }

            if let profile = viewModel.profile {
                ScreenCornerTitle(
                    title: ProfileFavorites.backdropTitle(for: profile),
                    screenWidth: screenWidth,
                    topInset: statusBarHeight > 0 ? statusBarHeight : nil
                )
                .modifier(ProfileCornerScrollFade(scroll: heroScroll))

                ProfileLockLayer(
                    avatarLock: profileLock,
                    handleLock: handleLock,
                    username: profile.username,
                    avatarURL: profile.avatarUrl,
                    topInset: topSafeAreaInset,
                    leftButtonsWidth: (isPushedProfile ? 16 + 42 : 0) + (canShare ? (isPushedProfile ? 8 : 16) + 38 : 0),
                    rightButtonsWidth: 16 + 38
                ) { shown in
                    // Gray in the page, white in the bar.
                    handleLine(
                        profile,
                        backdropURL: profileBackdropURL(from: profile),
                        linksToStats: false,
                        textOpacity: 0.62 + 0.38 * shown
                    )
                }
            }

            HStack(spacing: 8) {
                if isPushedProfile {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 18, weight: .heavy))
                            .frame(width: 42, height: 42)
                    }
                    .buttonStyle(.plain)
                    .contentShape(.circle)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Back")
                }
                if canShare {
                    shareButton
                }
            }
            .padding(.top, topSafeAreaInset + 6)
            .padding(.leading, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            if isOwnProfile {
                settingsButton
                    .padding(.top, topSafeAreaInset + 6)
                    .padding(.trailing, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            } else if let profile = viewModel.profile {
                moreMenu(profile)
                    .padding(.top, topSafeAreaInset + 6)
                    .padding(.trailing, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .coordinateSpace(.named(TitleLock.space))
        // The status bar's real height, for where the backdrop's picture starts. (`topSafeAreaInset` reads 0 here,
        // since a background sits outside the safe area; the buttons and the hero are laid out around that.)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { statusBarHeight = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: ProfileTopSafeAreaInsetKey.self, value: proxy.safeAreaInsets.top)
            }
        }
        .onPreferenceChange(ProfileTopSafeAreaInsetKey.self) { topSafeAreaInset = $0 }
    }

    private var hofErrorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.hofErrorMessage != nil && !isHallOfFameEditorPresented },
            set: { if !$0 { viewModel.hofErrorMessage = nil } }
        )
    }

    /// Your own profile, public or private; someone else's only while it's public.
    private var canShare: Bool {
        guard let profile = viewModel.profile else { return false }
        if isOwnProfile { return true }
        return !profile.isPrivate && !profile.isRestricted && !profile.viewerRelationship.blocked
    }

    private var shareButton: some View {
        Button {
            isSharing = true
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 16, weight: .bold))
                .frame(width: 38, height: 38)
        }
        .buttonStyle(.plain)
        .contentShape(.circle)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Share")
    }

    /// The share sheet over the profile's own picture: its Crown link card and Story.
    @ViewBuilder
    private var shareSheet: some View {
        if let profile = viewModel.profile {
            let content = ProfileShareContent(profile: profile, ratings: viewModel.ratings?.ratings)
            ShareSheet(
                subject: "\(content.name)'s profile",
                imageTitle: "\(content.name) (@\(content.username)) on Spine",
                backdropURL: content.backdropURL,
                accentHex: nil,
                draw: { await ProfileSharePicture.pictures(for: content) },
                makeLinkRequest: { card in
                    try await profileRepository.share(username: profile.username, card: card)
                }
            )
        }
    }

    private var settingsButton: some View {
        Button {
            isSettingsPresented = true
        } label: {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 16, weight: .bold))
                .frame(width: 38, height: 38)
        }
        .buttonStyle(.plain)
        .contentShape(.circle)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("Settings")
    }

    /// Someone else's profile: Remove Follower (when they follow you), Block or Unblock, and Report.
    private func moreMenu(_ profile: UserProfile) -> some View {
        Menu {
            if profile.viewerRelationship.followedBy {
                Button {
                    pendingSocialAction = .removeFollower
                } label: {
                    Label("Remove Follower", systemImage: "person.badge.minus")
                }
            }
            if profile.viewerRelationship.blocked {
                Button {
                    Swift.Task<Void, Never> { await viewModel.unblock() }
                } label: {
                    Label("Unblock", systemImage: "hand.raised.slash")
                }
            } else {
                Button(role: .destructive) {
                    pendingSocialAction = .block
                } label: {
                    Label("Block", systemImage: "hand.raised")
                }
            }
            Button(role: .destructive) {
                pendingSocialAction = .report
            } label: {
                Label("Report", systemImage: "exclamationmark.bubble")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .bold))
                .frame(width: 38, height: 38)
        }
        .buttonStyle(.plain)
        .contentShape(.circle)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("More")
        .accessibilityIdentifier("profile.more")
    }

    private func perform(_ action: ProfileSocialAction) async {
        switch action {
        case .block: await viewModel.block()
        case .report: await viewModel.report()
        case .removeFollower: await viewModel.removeFollower()
        }
    }

    private var pendingSocialActionBinding: Binding<Bool> {
        Binding(
            get: { pendingSocialAction != nil },
            set: { if !$0 { pendingSocialAction = nil } }
        )
    }

    private var socialMessageBinding: Binding<Bool> {
        Binding(
            get: { viewModel.socialMessage != nil },
            set: { if !$0 { viewModel.socialMessage = nil } }
        )
    }

    private func restrictedCard(_ profile: UserProfile) -> some View {
        if profile.viewerRelationship.blocked {
            return EmptyProfileCard(title: "You blocked @\(profile.username)", systemName: "hand.raised")
        }
        return EmptyProfileCard(
            title: viewModel.followState == .requested
                ? "Requested. Their logs and lists show once they approve."
                : "This account is private. Follow to see their logs and lists.",
            systemName: "lock.fill"
        )
    }

    /// The hero's top padding, above the room kept over the avatar.
    private func heroTopPadding(_ profile: UserProfile) -> CGFloat {
        profileBackdropURL(from: profile) == nil
            ? topSafeAreaInset + 28
            : topSafeAreaInset + 74 + ProfileHeroBackdropLayout.contentTopOffset
    }

    /// The crown has folded into the avatar by the time the avatar locks at the top.
    private func heroFoldDistance(_ profile: UserProfile) -> CGFloat {
        let avatarTop = heroTopPadding(profile) + HallOfFameCrownLayout.avatarTopClearance(collapseProgress: 0)
        return max(1, avatarTop - ProfileLockLayout.line(topInset: topSafeAreaInset))
    }

    private func hero(_ profile: UserProfile, collapseProgress: CGFloat) -> some View {
        let allSlots = favoriteSlots(from: profile)
        let backdropURL = profileBackdropURL(from: profile)
        let topClearance = HallOfFameCrownLayout.avatarTopClearance(collapseProgress: 0)
        let crownHeight = ProfileHeroBackdropLayout.crownHeight + topClearance

        return VStack(spacing: profileElementSpacing) {
            VStack(spacing: 8) {
                // With no favorites to fan out, only the avatar shows, in the same place as on every profile.
                if allSlots.isEmpty {
                    avatar(profile)
                        .profileLockSlot(profileLock, topInset: topSafeAreaInset)
                        .profileLockHidden(profileLock)
                        .padding(.top, topClearance)
                        .padding(.bottom, 8)

                    if isOwnProfile, !profile.isRestricted {
                        Button("Add Favorites", systemImage: "plus") {
                            isHallOfFameEditorPresented = true
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .padding(.bottom, 4)
                    }
                } else {
                    ZStack(alignment: .top) {
                        HallOfFameCrownView(
                            slots: allSlots,
                            collapseProgress: collapseProgress,
                            onTap: { slot in
                                if let item = slot.item {
                                    selectedRef = item.ref
                                }
                            },
                            menu: isOwnProfile ? HallOfFameCrownMenu(
                                onEdit: { isHallOfFameEditorPresented = true },
                                onRemove: { slot in
                                    guard let item = slot.item else { return }
                                    Swift.Task<Void, Never> { await viewModel.removeHallOfFamePick(item) }
                                }
                            ) : nil
                        )
                        .offset(y: -21 * collapseProgress)
                        .zIndex(0)

                        avatar(profile)
                            .profileLockSlot(profileLock, topInset: topSafeAreaInset)
                            .zIndex(1)
                    }
                    // The folded crown sits behind the avatar, so it goes with it.
                    .profileLockHidden(profileLock)
                    .padding(.top, topClearance)
                    .frame(height: crownHeight)
                    .padding(.bottom, HallOfFameCrownLayout.nameOffset(for: allSlots, collapseProgress: 0))
                }
            }

            VStack(spacing: 0) {
                Text(profile.displayName)
                    .font(.system(size: 34, weight: .black))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.72)
                    .shadow(color: .black.opacity(backdropURL == nil ? 0 : 0.32), radius: 12, y: 6)

                handleLine(profile, backdropURL: backdropURL, linksToStats: true)
                    .titleLockSlot(handleLock, isLogo: true, topInset: topSafeAreaInset)
            }
            .padding(.top, 3)

            if let location = profile.location?.trimmedNonEmpty {
                Label(location, systemImage: "mappin.and.ellipse")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.56))
                    .shadow(color: .black.opacity(backdropURL == nil ? 0 : 0.22), radius: 8, y: 4)
            }

            if let bio = profile.bio?.trimmedNonEmpty {
                Text(bio)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(.horizontal, 10)
                    .shadow(color: .black.opacity(backdropURL == nil ? 0 : 0.22), radius: 8, y: 4)
            }

            if !isOwnProfile, !profile.viewerRelationship.blocked {
                FollowButton(
                    username: profile.username,
                    isPrivate: profile.isPrivate,
                    followedBy: profile.viewerRelationship.followedBy,
                    state: $viewModel.followState,
                    repository: socialRepository,
                    size: .profile,
                    onChange: { _ in
                        Swift.Task<Void, Never> { await viewModel.reload() }
                    },
                    onUnauthorized: onUnauthorized
                )
                // Room around it, so the names, the button and the counts read as separate rows.
                .padding(.top, 10)
                .padding(.bottom, 8)
            }

            statsGrid(profile)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, heroTopPadding(profile))
        .background(alignment: .top) {
            if let backdropURL {
                ProfileBackdropArtwork(urlString: backdropURL, pictureTop: statusBarHeight - BackdropLayout.topOffset)
                    .frame(height: topSafeAreaInset + ProfileHeroBackdropLayout.backdropHeight)
                    .offset(y: BackdropLayout.topOffset)
                    .onLongPressGesture {
                        guard isOwnProfile else { return }
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        isProfileBackdropSearchPresented = true
                    }
            }
        }
    }

    /// The @handle, its ratings signature and the private lock: under the name, and held at the top once scrolled past.
    private func handleLine(
        _ profile: UserProfile,
        backdropURL: String?,
        linksToStats: Bool,
        textOpacity: Double = 0.62
    ) -> some View {
        HStack(spacing: 8) {
            // The signature sits right after the @handle, where a badge would go (STAT-313).
            HStack(spacing: ProfileSignatureGeometry.gap) {
                Text("@\(profile.username)")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if let ratings = viewModel.ratings?.ratings, ProfileSignatureGeometry.shows(ratings) {
                    Group {
                        if linksToStats {
                            NavigationLink {
                                statsView(profile)
                            } label: {
                                ProfileRatingsSignature(ratings: ratings, pictureURL: backdropURL)
                            }
                            .buttonStyle(.plain)
                        } else {
                            ProfileRatingsSignature(ratings: ratings, pictureURL: backdropURL)
                        }
                    }
                    // Its 44 pt tap area, taken back out so the line keeps the @handle's own height.
                    .padding(.vertical, -ProfileSignatureGeometry.tapInset)
                }
            }
            if profile.isPrivate {
                Image(systemName: "lock.fill")
                    .accessibilityLabel("Private")
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.white.opacity(textOpacity))
        .shadow(color: .black.opacity(backdropURL == nil ? 0 : 0.26), radius: 8, y: 4)
    }

    private func profileBackdropURL(from profile: UserProfile) -> String? {
        ProfileFavorites.backdropURL(for: profile)
    }

    private func applyProfileBackdrop(_ response: ProfileBackdropSaveResponse) {
        guard let updated = viewModel.profile?.replacingProfileBackdrop(response) else { return }
        viewModel.profile = updated
    }

    private func avatar(_ profile: UserProfile) -> some View {
        ProfileAvatarCircle(url: profile.avatarUrl, diameter: HallOfFameCrownLayout.avatarDiameter)
            .accessibilityLabel(profile.displayName)
    }

    /// The profile's backdrop. With a strip grown from its own top (`TopStripLoader`), the picture starts `pictureTop`
    /// down the frame, under the status bar, the strip above it, and ends where it always has; a busy top gets no strip
    /// and the picture fills the frame as it always has. Its shade and fade are the same either way.
    private struct ProfileBackdropArtwork: View {
        let urlString: String
        let pictureTop: CGFloat

        var body: some View {
            ZStack {
                GeometryReader { proxy in
                    let pictureSize = CGSize(width: proxy.size.width, height: max(0, proxy.size.height - pictureTop))
                    TopStripLoader(request: TopStrip.request(url: URL(string: urlString), size: pictureSize)) { result in
                        switch result {
                        case .loading:
                            Color.clear
                        case let .strip(image):
                            TopStripImage(image: image, pictureTop: pictureTop, size: proxy.size)
                        case .none:
                            SpineAsyncImage(url: URL(string: urlString)) { phase in
                                switch phase {
                                case let .success(image):
                                    image
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: proxy.size.width, height: proxy.size.height)
                                        .clipped()
                                default:
                                    Color.clear
                                }
                            }
                        }
                    }
                }

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.42), location: 0),
                        .init(color: .black.opacity(0.18), location: 0.36),
                        .init(color: .clear, location: 0.72),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .white, location: 0),
                        .init(color: .white, location: 0.52),
                        .init(color: .white.opacity(0.35), location: 0.78),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .clipped()
        }
    }

    private enum ProfileHeroBackdropLayout {
        static let backdropHeight: CGFloat = 352.34375
        static let contentTopOffset: CGFloat = 44
        static let crownHeight: CGFloat = 286
    }

    /// Logs, Followers, Following and Lists. A restricted profile shows its counts but opens none of them.
    private func statsGrid(_ profile: UserProfile) -> some View {
        let counts = profile.counts
        return GlassEffectContainer(spacing: 3.5) {
            HStack(spacing: 7) {
                if isOwnProfile {
                    Button(action: onOpenDiary) {
                        ProfileStatChip(
                            value: counts.diaryEntries,
                            title: "Logs",
                            systemName: "calendar",
                            isInteractive: true
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("profile.logs")
                    .accessibilityHint("Opens Diary")
                } else if !profile.isRestricted {
                    NavigationLink {
                        profileDiaryView(profile)
                    } label: {
                        ProfileStatChip(
                            value: counts.diaryEntries,
                            title: "Logs",
                            systemName: "calendar",
                            isInteractive: true
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("profile.logs")
                } else {
                    ProfileStatChip(value: counts.diaryEntries, title: "Logs", systemName: "calendar")
                }

                followChip(profile, followers: true)
                followChip(profile, followers: false)

                if !profile.isRestricted {
                    NavigationLink {
                        profileListsView(profile)
                    } label: {
                        ProfileStatChip(
                            value: counts.lists,
                            title: "Lists",
                            systemName: "list.bullet.rectangle",
                            isInteractive: true
                        )
                    }
                    .buttonStyle(.plain)
                } else {
                    ProfileStatChip(value: counts.lists, title: "Lists", systemName: "list.bullet.rectangle")
                }
            }
        }
    }

    @ViewBuilder
    private func followChip(_ profile: UserProfile, followers: Bool) -> some View {
        let chip = ProfileStatChip(
            value: followers ? profile.counts.followers : profile.counts.following,
            title: followers ? "Followers" : "Following",
            systemName: followers ? "person.2" : "person.crop.circle.badge.checkmark",
            isInteractive: !profile.isRestricted
        )
        if profile.isRestricted {
            chip
        } else {
            NavigationLink {
                FollowListView(
                    username: profile.username,
                    showsFollowers: followers,
                    isOwnProfile: isOwnProfile,
                    currentUserId: currentUserId ?? (isOwnProfile ? profile.id : nil),
                    repository: socialRepository,
                    onUnauthorized: onUnauthorized
                )
            } label: {
                chip
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(followers ? "profile.followers" : "profile.following")
        }
    }

    private func profileListsView(_ profile: UserProfile) -> some View {
        ProfileListsView(
            profileRepository: profileRepository,
            listRepository: listRepository,
            peopleRepository: peopleRepository,
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            diaryRepository: diaryRepository,
            activityRepository: activityRepository,
            importCoordinator: importCoordinator,
            storygraphImportCoordinator: storygraphImportCoordinator,
            goodreadsImportCoordinator: goodreadsImportCoordinator,
            marginsImportCoordinator: marginsImportCoordinator,
            myAnimeListImportCoordinator: myAnimeListImportCoordinator,
            currentUserId: currentUserId ?? viewModel.profile?.id,
            onLogout: onLogout,
            onOpenDiary: onOpenDiary,
            onOpenLibrary: onOpenLibrary,
            selectedTab: selectedTab,
            onSelectTab: onSelectTab,
            username: username,
            avatarUrl: profile.avatarUrl,
            onUnauthorized: onUnauthorized
        )
    }

    /// Someone else's logs, read-only. Your own Logs open the Diary tab.
    private func profileDiaryView(_ profile: UserProfile) -> some View {
        ProfileLogsView(
            username: profile.username,
            mediaTypes: Self.mediaBarTypes(of: profile),
            diaryRepository: diaryRepository,
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            currentUserId: currentUserId,
            selectedTab: selectedTab,
            onSelectTab: onSelectTab,
            onUnauthorized: onUnauthorized
        )
    }

    private var activitySection: some View {
        ProfileSection(title: "Recent activity") {
            Group {
                if viewModel.isLoadingActivity, viewModel.recentActivityItems.isEmpty {
                    ProfileRailLoadingView()
                } else if let activityError = viewModel.activityErrorMessage, viewModel.recentActivityItems.isEmpty {
                    EmptyProfileCard(title: activityError, systemName: "exclamationmark.triangle")
                } else if ProfileRecentActivityRailModel.items(from: viewModel.recentActivityItems).isEmpty {
                    EmptyProfileCard(title: "No activity yet", systemName: "bolt")
                } else {
                    RecentActivityRail(items: viewModel.recentActivityItems) { item in
                        // A poster opens what it shows: that log or that day's progress.
                        if let post = item.activity.post {
                            selectedPost = post
                            return
                        }
                        switch item.subject {
                        case let .media(media):
                            selectedRef = media.ref
                        case let .person(person):
                            selectedPerson = person.ref
                        }
                    }
                }
            }
            .spineContentTransition(value: activityPhase)
        }
    }

    /// Up to three lists tagged "profile". With none, your own profile says how to pin one; someone else's leaves the
    /// section out.
    @ViewBuilder
    private var pinnedListsSection: some View {
        if let lists = viewModel.pinnedLists, !lists.isEmpty || isOwnProfile {
            ProfileSection(title: "Pinned lists") {
                if lists.isEmpty {
                    EmptyProfileCard(title: "Tag a list “profile” to pin it here", systemName: "pin")
                } else {
                    VStack(spacing: 12) {
                        ForEach(lists) { list in
                            NavigationLink {
                                listDetailView(listId: list.id)
                            } label: {
                                CustomListRail(list: list, showsDescription: true)
                            }
                            .buttonStyle(CustomListRailButtonStyle())
                            .accessibilityLabel(
                                [list.railAccessibilityLabel, list.railDescription].compactMap { $0 }.joined(separator: ", ")
                            )
                            .accessibilityHint("Opens list")
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
        }
    }

    private func listDetailView(listId: Int) -> some View {
        ProfileListDetailView(
            listId: listId,
            profileRepository: profileRepository,
            listRepository: listRepository,
            peopleRepository: peopleRepository,
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            diaryRepository: diaryRepository,
            activityRepository: activityRepository,
            importCoordinator: importCoordinator,
            storygraphImportCoordinator: storygraphImportCoordinator,
            goodreadsImportCoordinator: goodreadsImportCoordinator,
            marginsImportCoordinator: marginsImportCoordinator,
            myAnimeListImportCoordinator: myAnimeListImportCoordinator,
            currentUserId: currentUserId ?? viewModel.profile?.id,
            onLogout: onLogout,
            onOpenDiary: onOpenDiary,
            onOpenLibrary: onOpenLibrary,
            selectedTab: selectedTab,
            onSelectTab: onSelectTab,
            onUnauthorized: onUnauthorized
        )
    }

    private func profileMenuSection(_ profile: UserProfile) -> some View {
        let shape = RoundedRectangle(cornerRadius: ProfileMenuRow.groupCornerRadius, style: .continuous)
        let destinations = ProfileMenuDestination.allCases.filter { isOwnProfile || $0.opensForOtherUsers }

        return VStack(spacing: 0) {
            ForEach(Array(destinations.enumerated()), id: \.element) { index, destination in
                profileMenuLink(
                    destination,
                    profile: profile,
                    count: destination == .notifications
                        ? (viewModel.unseenNotifications > 0 ? viewModel.unseenNotifications : nil)
                        : destination.count(from: profile.counts),
                    showsDivider: index != destinations.count - 1
                )
            }
        }
        .clipShape(shape)
        .modifier(ProfileMenuGroupSurface(shape: shape))
    }

    /// Library opens the Library tab, or a Library page here when the AI tab has taken Library's place.
    @ViewBuilder
    private func libraryLink(title: String, count: Int?, showsDivider: Bool) -> some View {
        if opensLibraryHere {
            NavigationLink {
                PushedLibraryView(
                    shelf: .tracked,
                    mediaRepository: mediaRepository,
                    trackingRepository: trackingRepository,
                    diaryRepository: diaryRepository,
                    listRepository: listRepository,
                    currentUserId: currentUserId ?? viewModel.profile?.id,
                    enabledMediaTypes: viewModel.profile?.preferences.enabledMediaTypes,
                    selectedTab: selectedTab,
                    onSelectTab: onSelectTab,
                    onUnauthorized: onUnauthorized
                )
            } label: {
                ProfileMenuRow(title: title, count: count, showsDivider: showsDivider)
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
        } else {
            Button {
                onOpenLibrary(.tracked)
            } label: {
                ProfileMenuRow(title: title, count: count, showsDivider: showsDivider)
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
        }
    }

    @ViewBuilder
    private func profileMenuLink(
        _ destination: ProfileMenuDestination,
        profile: UserProfile,
        count: Int?,
        showsDivider: Bool
    ) -> some View {
        switch destination {
        case .notifications:
            NavigationLink {
                NotificationsView(repository: socialRepository, onUnauthorized: onUnauthorized)
            } label: {
                ProfileMenuRow(title: destination.title, count: count, showsDivider: showsDivider)
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
        case .library:
            libraryLink(title: destination.title, count: count, showsDivider: showsDivider)
        case .diary:
            if isOwnProfile {
                Button {
                    onOpenDiary()
                } label: {
                    ProfileMenuRow(title: destination.title, count: count, showsDivider: showsDivider)
                }
                .buttonStyle(ProfileMenuRowButtonStyle())
            } else {
                NavigationLink {
                    profileDiaryView(profile)
                } label: {
                    ProfileMenuRow(title: destination.title, count: count, showsDivider: showsDivider)
                }
                .buttonStyle(ProfileMenuRowButtonStyle())
            }
        case .activity:
            NavigationLink {
                ActivityListView(
                    username: profile.username,
                    mediaTypes: Self.mediaBarTypes(of: profile),
                    activityRepository: activityRepository,
                    diaryRepository: diaryRepository,
                    mediaRepository: mediaRepository,
                    trackingRepository: trackingRepository,
                    currentUserId: currentUserId ?? viewModel.profile?.id,
                    selectedTab: selectedTab,
                    onSelectTab: onSelectTab,
                    onUnauthorized: onUnauthorized
                )
            } label: {
                ProfileMenuRow(title: destination.title, count: count, showsDivider: showsDivider)
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
        case .stats:
            NavigationLink {
                statsView(profile)
            } label: {
                ProfileMenuRow(title: destination.title, count: nil, showsDivider: showsDivider)
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
        case .reviews:
            NavigationLink {
                ProfileReviewsView(
                    username: username,
                    mediaTypes: Self.mediaBarTypes(of: profile),
                    diaryRepository: diaryRepository,
                    mediaRepository: mediaRepository,
                    trackingRepository: trackingRepository,
                    currentUserId: currentUserId ?? viewModel.profile?.id,
                    selectedTab: selectedTab,
                    onSelectTab: onSelectTab,
                    onUnauthorized: onUnauthorized
                )
            } label: {
                ProfileMenuRow(title: destination.title, count: count, showsDivider: showsDivider)
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
        case .lists:
            NavigationLink {
                profileListsView(profile)
            } label: {
                ProfileMenuRow(title: destination.title, count: count, showsDivider: showsDivider)
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
        case .likes:
            NavigationLink {
                ProfileLikesView(
                    username: username,
                    mediaTypes: Self.mediaBarTypes(of: profile),
                    profileRepository: profileRepository,
                    diaryRepository: diaryRepository,
                    mediaRepository: mediaRepository,
                    trackingRepository: trackingRepository,
                    currentUserId: currentUserId ?? viewModel.profile?.id,
                    selectedTab: selectedTab,
                    onSelectTab: onSelectTab,
                    onUnauthorized: onUnauthorized
                )
            } label: {
                ProfileMenuRow(title: destination.title, count: count, showsDivider: showsDivider)
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
        case .tags:
            NavigationLink {
                ProfileTagsView(
                    username: username,
                    diaryRepository: diaryRepository,
                    mediaRepository: mediaRepository,
                    trackingRepository: trackingRepository,
                    currentUserId: currentUserId ?? viewModel.profile?.id,
                    selectedTab: selectedTab,
                    onSelectTab: onSelectTab,
                    onUnauthorized: onUnauthorized
                )
            } label: {
                ProfileMenuRow(title: destination.title, count: count, showsDivider: showsDivider)
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
        }
    }

    /// The media bar on the profile's pages offers the owner's types: on someone else's pages their switches decide.
    private static func mediaBarTypes(of profile: UserProfile) -> [String] {
        APIConstants.pickerMediaTypes(enabled: profile.preferences.enabledMediaTypes)
    }

    /// The Stats page: All Time from the menu, or a year and type from the This Year section.
    private func statsView(_ profile: UserProfile, period: StatsPeriod = .allTime, mediaType: String? = nil) -> some View {
        StatsView(
            profileRepository: profileRepository,
            mediaRepository: mediaRepository,
            trackingRepository: trackingRepository,
            diaryRepository: diaryRepository,
            listRepository: listRepository,
            currentUserId: currentUserId ?? viewModel.profile?.id,
            selectedTab: selectedTab,
            onSelectTab: onSelectTab,
            username: username,
            activityUsername: profile.username,
            enabledMediaTypes: isOwnProfile ? viewModel.profile?.preferences.enabledMediaTypes : nil,
            selectedPeriod: period,
            selectedMediaType: mediaType,
            onUnauthorized: onUnauthorized
        )
    }

    private var inProgressSection: some View {
        ProfileSection(title: "In progress") {
            Group {
                if viewModel.isLoadingInProgress, viewModel.inProgressItems.isEmpty {
                    ProfileRailLoadingView()
                } else if let inProgressError = viewModel.inProgressErrorMessage, viewModel.inProgressItems.isEmpty {
                    EmptyProfileCard(title: inProgressError, systemName: "exclamationmark.triangle")
                } else if viewModel.inProgressItems.isEmpty {
                    EmptyProfileCard(title: "Nothing in progress yet", systemName: "play.circle")
                } else {
                    InProgressRail(items: viewModel.inProgressItems, isOwnProfile: isOwnProfile) { item in
                        selectedRef = item.media.ref
                    }
                }
            }
            .spineContentTransition(value: inProgressPhase)
        }
    }

    private var contentPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoading,
            hasContent: viewModel.profile != nil,
            hasError: viewModel.errorMessage != nil
        )
    }

    private var activityPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoadingActivity,
            hasContent: !viewModel.recentActivityItems.isEmpty,
            hasError: viewModel.activityErrorMessage != nil
        )
    }

    private var inProgressPhase: SpineContentPhase {
        .resolve(
            isLoading: viewModel.isLoadingInProgress,
            hasContent: !viewModel.inProgressItems.isEmpty,
            hasError: viewModel.inProgressErrorMessage != nil
        )
    }

    private func favoriteSlots(from profile: UserProfile) -> [FavoriteSlot] {
        ProfileFavorites.slots(from: profile.hallOfFamePicks, enabledMediaTypes: profile.preferences.enabledMediaTypes)
    }
}

enum ProfileFavorites {
    /// The profile's picture: the one they chose, else their Hall of Fame film's backdrop.
    static func backdropURL(for profile: UserProfile) -> String? {
        if let profileBackdropUrl = profile.profileBackdropUrl?.trimmedNonEmpty {
            return profileBackdropUrl
        }
        guard let movie = profile.hallOfFamePicks.first(where: { $0.ref.mediaType == "movie" }) else { return nil }
        return movie.displayBackdropURL
    }

    /// The name of the title the profile's picture is from, for the screen's corner: nil when there's no picture, or a
    /// chosen one saved before the app kept which title it was from.
    static func backdropTitle(for profile: UserProfile) -> String? {
        guard backdropURL(for: profile) != nil else { return nil }
        if profile.profileBackdropUrl?.trimmedNonEmpty != nil {
            return profile.profileBackdropItem?.displayTitle
        }
        return profile.hallOfFamePicks.first(where: { $0.ref.mediaType == "movie" })?.displayTitle
    }

    /// The types a Hall of Fame pick can be, in the order pickers list them.
    static let mediaTypes = ["movie", "tv", "anime", "manga", "game", "book", "comic", "music"]

    /// The crown's cards: the picks of the owner's turned-on types, in crown order.
    static func slots(from picks: [MediaSummary], enabledMediaTypes: [String] = []) -> [FavoriteSlot] {
        visible(picks, enabledMediaTypes: enabledMediaTypes).map { item in
            FavoriteSlot(id: item.id, title: item.title, item: item)
        }
    }

    /// Picks the crown shows. Picks of a type the owner turned off stay saved, hidden until it's back on.
    static func visible(_ picks: [MediaSummary], enabledMediaTypes: [String]) -> [MediaSummary] {
        let types = pickTypes(enabledMediaTypes: enabledMediaTypes)
        return picks.filter { types.contains($0.ref.mediaType) }
    }

    /// The owner's turned-on types a pick can be; none listed (an old payload) means every type.
    static func pickTypes(enabledMediaTypes: [String]) -> [String] {
        let enabled = mediaTypes.filter { enabledMediaTypes.contains($0) }
        return enabled.isEmpty ? mediaTypes : enabled
    }
}

/// The Hall of Fame editor's list reads left to right across the crown.
enum HallOfFameOrder {
    static let limit = 8
}

struct FavoriteSlot: Identifiable {
    let id: String
    let title: String
    let item: MediaSummary?
}

/// How far the profile has scrolled, for the hero's collapse. Only `ProfileHeroScrollReader` reads it.
@Observable
final class ProfileHeroScroll {
    var offset: CGFloat = 0
}

/// The corner title goes by the time the page has moved 40 points, as on Home. Its own modifier, so a scroll redraws only
/// this.
private struct ProfileCornerScrollFade: ViewModifier {
    let scroll: ProfileHeroScroll

    func body(content: Content) -> some View {
        content.opacity(1 - min(1, scroll.offset / 40))
    }
}

/// The hero, redrawn as the page scrolls; the rest of the page isn't, so the This Year wall below doesn't redraw on
/// every frame.
private struct ProfileHeroScrollReader<Content: View>: View {
    let scroll: ProfileHeroScroll
    let foldDistance: CGFloat
    let reduceMotion: Bool
    @ViewBuilder let content: (_ collapseProgress: CGFloat) -> Content

    var body: some View {
        content(reduceMotion ? 0 : ProfileHeroCollapse.progress(for: scroll.offset, over: foldDistance))
    }
}

enum ProfileHeroCollapse {
    /// Eased at both ends, over the scroll it takes the avatar to reach the top.
    static func progress(for scrollOffset: CGFloat, over distance: CGFloat) -> CGFloat {
        let progress = min(1, max(0, scrollOffset / distance))
        return progress * progress * (3 - 2 * progress)
    }
}

private struct ProfileStatChip: View {
    private static let cornerRadius: CGFloat = 10.5

    let value: Int
    let title: String
    let systemName: String
    var isInteractive = false

    var body: some View {
        glassSurface
            .overlay {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .strokeBorder(.white.opacity(0.18), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.12), radius: 3.5, y: 1.75)
            .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(value.formatted()) \(title)")
    }

    @ViewBuilder
    private var glassSurface: some View {
        if isInteractive {
            content
                .glassEffect(
                    .regular.tint(.white.opacity(0.06)).interactive(),
                    in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                )
        } else {
            content
                .glassEffect(
                    .regular.tint(.white.opacity(0.06)),
                    in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                )
        }
    }

    private var content: some View {
        VStack(spacing: 2.5) {
            HStack(spacing: 3.5) {
                Image(systemName: systemName)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.56))

                Text(value.formatted())
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.94))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                    .contentTransition(.numericText())
            }

            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(
            .black.opacity(0.15),
            in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        )
    }
}

/// Keeps your own profile's Notifications number current: when the profile opens, when the app comes back, and when a
/// push lands or the page is seen.
private struct ProfileNotificationsCount: ViewModifier {
    let viewModel: ProfileViewModel

    func body(content: Content) -> some View {
        content
            .task {
                await viewModel.loadUnseenNotifications()
            }
            .onReceive(NotificationCenter.default.publisher(for: .notificationsDidChange)) { _ in
                Swift.Task<Void, Never> { await viewModel.loadUnseenNotifications() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                Swift.Task<Void, Never> { await viewModel.loadUnseenNotifications() }
            }
    }
}

enum ProfileMenuDestination: CaseIterable, Hashable {
    case library
    case diary
    case activity
    case reviews
    case lists
    case likes
    case tags
    /// Your own profile only; its number is what you haven't seen yet.
    case notifications
    case stats

    var title: String {
        switch self {
        case .notifications: "Notifications"
        case .library: "Library"
        case .diary: "Diary"
        case .activity: "Activity"
        case .stats: "Stats"
        case .reviews: "Reviews"
        case .lists: "Lists"
        case .likes: "Likes"
        case .tags: "Tags"
        }
    }

    /// Library opens the Library tab, which shows only your own titles; Notifications are only yours.
    var opensForOtherUsers: Bool {
        self != .library && self != .notifications
    }

    func count(from counts: ProfileCounts) -> Int? {
        switch self {
        case .notifications: nil
        case .library: counts.libraryItems
        case .diary: counts.diaryEntries
        case .activity: counts.activity
        case .stats: nil
        case .reviews: counts.reviews
        case .lists: counts.lists
        case .likes: counts.likedItems
        case .tags: counts.tags
        }
    }
}

struct ProfileMenuRow: View {
    static let groupCornerRadius: CGFloat = 22
    static let horizontalPadding: CGFloat = 16
    static let minimumHeight: CGFloat = 48

    let title: String
    let count: Int?
    var showsDivider = true

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
                .minimumScaleFactor(0.78)

            Spacer(minLength: 12)

            if let count {
                Text(count.formatted())
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white.opacity(0.42))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white.opacity(0.26))
        }
        .frame(minHeight: Self.minimumHeight)
        .padding(.horizontal, Self.horizontalPadding)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle()
                    .fill(.white.opacity(0.12))
                    .frame(height: 0.5)
                    .padding(.leading, Self.horizontalPadding)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
    }
}

/// Inset-grouped surface for the profile menu: Liquid Glass on iOS 26, a
/// lighter dark card with a faint border before that.
struct ProfileMenuGroupSurface: ViewModifier {
    let shape: RoundedRectangle

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(.white.opacity(0.06), in: shape)
                .overlay {
                    shape.strokeBorder(.white.opacity(0.06), lineWidth: 1)
                }
        }
    }
}

/// Fills the whole row while pressed; the group clips it to its rounded corners.
struct ProfileMenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ProfileMenuRowPressHighlight(configuration: configuration)
    }
}

struct ProfileMenuRowPressHighlight: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let configuration: ButtonStyleConfiguration

    var body: some View {
        configuration.label
            .background {
                Color.white
                    .opacity(configuration.isPressed ? 0.12 : 0)
            }
            .animation(
                configuration.isPressed ? nil : SpineMotion.animation(reduceMotion: reduceMotion),
                value: configuration.isPressed
            )
    }
}

private struct ProfileSection<Content: View>: View {
    let title: String
    let action: (() -> Void)?
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        action: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.action = action
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: profileElementSpacing) {
            HStack {
                if let action {
                    Button(action: action) {
                        HStack(spacing: 3) {
                            sectionTitle
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white.opacity(0.58))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title)
                } else {
                    sectionTitle
                }
                Spacer()
            }

            content()
        }
    }

    private var sectionTitle: some View {
        SectionLabel(title: title)
    }
}

struct ProfileRecentActivityRailItem: Identifiable {
    enum Subject {
        case media(MediaSummary)
        case person(ActivityPersonSnapshot)
    }

    let activity: ActivityItem
    let subject: Subject

    var id: Int { activity.id }
}

enum ProfileRecentActivityRailModel {
    /// Each title once, at its newest activity, so a show watched every day fills one poster, not the rail. A show's
    /// season and episode logs count as the show (activity contract AC-1). A log takes the place of that day's progress.
    static func items(from activities: [ActivityItem]) -> [ProfileRecentActivityRailItem] {
        var items: [ProfileRecentActivityRailItem] = []
        var titleIndexes: [String: Int] = [:]
        for activity in activities {
            // A pause, a stop or a pick-up with nothing told isn't a caption for a poster (it is a row on the list).
            if ActivityListPresentation.isStatusOnly(activity) { continue }
            if let person = activity.person {
                items.append(ProfileRecentActivityRailItem(activity: activity, subject: .person(person)))
            } else if let media = activity.media {
                let title = (media.ref.parentTVRef ?? media.ref).id
                let item = ProfileRecentActivityRailItem(activity: activity, subject: .media(media))
                if let index = titleIndexes[title] {
                    if isLog(activity, replacingProgress: items[index].activity) {
                        items[index] = item
                    }
                } else {
                    titleIndexes[title] = items.count
                    items.append(item)
                }
            }
        }
        return items
    }

    private static func isLog(_ activity: ActivityItem, replacingProgress kept: ActivityItem) -> Bool {
        guard case .log = activity.post, case .progress = kept.post else { return false }
        return activity.consumedAt?.prefix(10) == kept.consumedAt?.prefix(10)
    }

    /// Activity the rail asks for: more than it shows, so repeated titles still leave it full.
    static let fetchLimit = 24

    static let minimumSpacing: CGFloat = 4

    static func visibleCount(width: CGFloat, itemCount: Int) -> Int {
        let itemWidth = PosterSlot.profileRail.size.width
        return max(1, min(min(6, itemCount), Int((width + minimumSpacing) / (itemWidth + minimumSpacing))))
    }

    /// The tallest artwork among the shown items, so a rail of square album covers isn't padded to poster height.
    static func artworkHeight(for items: [ProfileRecentActivityRailItem]) -> CGFloat {
        let heights = items.map { item in
            switch item.subject {
            case let .media(media):
                PosterSlot.profileRail.artworkSize(mediaType: media.ref.mediaType, orientation: media.posterOrientation).height
            case .person:
                PosterSlot.profileRail.size.height
            }
        }
        return heights.max() ?? PosterSlot.profileRail.size.height
    }
}

/// The pill on a Recent Activity poster: what that day of progress added, short enough for the rail's 70 pt poster.
/// Only a day that moved forward has one; a start, a status move or a log has none.
enum RecentActivityBadge {
    static func text(for activity: ActivityItem) -> String? {
        let object = activity.object
        guard object.type == "progress_day",
              let told = ToldAmount.parse(label: object.label, unit: object.unit, amount: object.amount, percent: object.percent)
        else { return nil }
        let amount = told.amount
        switch told.unit {
        case .pages: return "+\(number(amount)) p."
        case .chapters: return "+\(number(amount)) ch."
        case .issues: return "+\(number(amount)) iss."
        case .episodes: return "+\(number(amount)) \(amount == 1 ? "ep" : "eps")"
        case .percent: return "+\(ProgressPercent.text(Decimal(amount)))%"
        case .minutes: return "+\(time(minutes: amount))"
        }
    }

    /// A log's stars and heart, in Library's stars pill (SW-702). A log with neither has no pill.
    static func marks(for activity: ActivityItem) -> LibraryPosterMarks? {
        guard case .log = activity.post else { return nil }
        return LibraryPosterMarks.marks(rating: activity.object.rating, liked: activity.object.liked == true)
    }

    /// Library's stars pill sized to the rail's smaller poster. Its height is the progress pill's, so every pill in the
    /// rail has the same height and top edge.
    static let marksScale = PosterSlot.profileRail.size.width / PosterSlot.tagGrid.size.width

    /// "2h 30m", "2h" or "45m"; from 10 hours up, whole hours ("13h" for 12h 45m), so it stays on one line.
    private static func time(minutes: Double) -> String {
        if minutes >= 600 { return "\(Int((minutes / 60).rounded()))h" }
        let total = Int(minutes.rounded())
        let hours = total / 60
        let rest = total % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() ? Int(value).formatted() : ProgressPercent.text(Decimal(value))
    }
}

/// The pill on an In progress poster: how far through the title its owner is, as a percent (SW-703). A title with no
/// total to count toward (a book read by pages with no page count, a manga or comic still coming out, a game with only
/// hours) keeps Library's grid badge, and a title Library gives no badge has no pill.
enum InProgressPosterBadge {
    static func text(for item: LibraryItem) -> String? {
        guard let place = LibraryPosterBadge.gridText(for: item) else { return nil }
        return percent(for: item).map { "\(ProgressPercent.text($0))%" } ?? place
    }

    /// A book read by percent and a game's completion as saved; pages, chapters, issues and episodes as their share of
    /// the total.
    static func percent(for item: LibraryItem) -> Decimal? {
        let tracking = item.tracking
        switch item.media.ref.mediaType {
        case "book":
            guard let progress = tracking.progress else { return nil }
            if progress.mode == .percentage || ProgressDisplayPreferences.mode(for: item.media.ref) == .percentage {
                return progress.savedPercentage
            }
            return share(progress.value(in: .pages), of: progress.max)
        case "manga", "comic":
            return share(tracking.progress?.value, of: tracking.progress?.max)
        case "tv":
            return share(tracking.tv?.watchedCount.map { Decimal($0) }, of: tracking.tv?.airedCount.map { Decimal($0) })
        case "anime":
            return share(tracking.anime?.watchedCount.map { Decimal($0) }, of: tracking.anime?.airedCount.map { Decimal($0) })
        case "game":
            return tracking.game?.currentPlaythrough?.completion.flatMap { $0 > 0 ? $0 : nil }
        default:
            return nil
        }
    }

    /// A whole percent, rounded down and kept from 1 to 99, so a started title never reads 0% and an unfinished one
    /// never reads 100%.
    private static func share(_ place: Decimal?, of total: Decimal?) -> Decimal? {
        guard let place, let total, place > 0, total > 0 else { return nil }
        var exact = place * 100 / total
        var whole = Decimal()
        NSDecimalRound(&whole, &exact, 0, .down)
        return min(99, max(1, whole))
    }
}

private struct RecentActivityRail: View {
    let items: [ActivityItem]
    let action: (ProfileRecentActivityRailItem) -> Void
    @State private var width: CGFloat?

    private var visibleItems: [ProfileRecentActivityRailItem] {
        ProfileRecentActivityRailModel.items(from: items)
    }

    /// The items that fit the rail's width; all of them until it's measured.
    private var shownItems: [ProfileRecentActivityRailItem] {
        guard let width else { return visibleItems }
        return Array(visibleItems.prefix(ProfileRecentActivityRailModel.visibleCount(width: width, itemCount: visibleItems.count)))
    }

    var body: some View {
        GeometryReader { proxy in
            let itemWidth = PosterSlot.profileRail.size.width
            let minimumSpacing = ProfileRecentActivityRailModel.minimumSpacing
            let visibleCount = ProfileRecentActivityRailModel.visibleCount(width: proxy.size.width, itemCount: visibleItems.count)
            let spacing = visibleCount > 1
                ? min(10, max(minimumSpacing, (proxy.size.width - itemWidth * CGFloat(visibleCount)) / CGFloat(visibleCount - 1)))
                : 0
            HStack(alignment: .top, spacing: spacing) {
                ForEach(Array(visibleItems.prefix(visibleCount))) { item in
                    RecentActivityPoster(item: item) {
                        action(item)
                    }
                    .frame(width: itemWidth)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: ProfileRecentActivityRailModel.artworkHeight(for: shownItems))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// The own profile's In progress rail: three to five posters that fit the width, each opening its title's page. Home's
/// cards are where progress is updated (TV-701).
private struct InProgressRail: View {
    let items: [LibraryItem]
    /// The rows' tracking is yours: the hold menus read it too. A friend's rows carry theirs.
    let isOwnProfile: Bool
    let action: (LibraryItem) -> Void

    var body: some View {
        GeometryReader { proxy in
            let spacing: CGFloat = 10
            let itemWidth = PosterSlot.profileRail.size.width
            let visibleCount = max(3, min(5, Int((proxy.size.width + spacing) / (itemWidth + spacing))))
            HStack(alignment: .top, spacing: spacing) {
                ForEach(Array(items.prefix(visibleCount))) { item in
                    InProgressPoster(item: item, viewer: isOwnProfile ? item.holdViewer : item.media.userState) {
                        action(item)
                    }
                    .frame(width: itemWidth)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: PosterSlot.profileRail.size.height)
    }
}

private struct InProgressPoster: View {
    let item: LibraryItem
    /// Your state for the title, for the poster's hold menu.
    let viewer: UserMediaState?
    let action: () -> Void

    var body: some View {
        let badge = InProgressPosterBadge.text(for: item)
        Button(action: action) {
            ZStack(alignment: .bottom) {
                MediaArtwork(
                    url: item.media.displayPosterURL,
                    title: item.media.title,
                    slot: .profileRail,
                    mediaType: item.media.ref.mediaType,
                    orientation: item.media.posterOrientation
                )
                .posterHoldMenu(item.media, viewer: viewer)

                if let badge {
                    PosterBadgeLabel(text: badge)
                        .lineLimit(1)
                        .padding(5)
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge.map { "View \(item.media.title), \($0)" } ?? "View \(item.media.title)")
    }
}

private struct ProfileRailLoadingView: View {
    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<5, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(.white.opacity(0.08))
                    .frame(width: PosterSlot.profileRail.size.width, height: PosterSlot.profileRail.size.height)
            }
            Spacer(minLength: 0)
        }
        .redacted(reason: .placeholder)
    }
}

private struct RecentActivityPoster: View {
    let item: ProfileRecentActivityRailItem
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            subjectContent
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(accessibilityHint)
    }

    @ViewBuilder
    private var subjectContent: some View {
        switch item.subject {
        case let .media(media):
            ZStack(alignment: .bottom) {
                MediaArtwork(
                    url: media.displayPosterURL,
                    title: media.title,
                    slot: .profileRail,
                    mediaType: media.ref.mediaType,
                    orientation: media.posterOrientation
                )
                .posterHoldMenu(media)

                if let badge = RecentActivityBadge.text(for: item.activity) {
                    PosterBadgeLabel(text: badge)
                        .lineLimit(1)
                        .padding(5)
                } else if let marks = RecentActivityBadge.marks(for: item.activity) {
                    PosterMarksPill(marks: marks, scale: RecentActivityBadge.marksScale, height: PosterMarksPill.progressPillHeight)
                        .padding(5)
                }
            }
        case let .person(person):
            VStack(alignment: .center, spacing: 3) {
                PersonArtwork(
                    urlString: person.profileUrl,
                    name: person.name,
                    size: 64
                )
                Text(person.name)
                    .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(width: PosterSlot.profileRail.size.width, height: 25, alignment: .top)
                if let department = ActivityFeedPresentation.clean(person.knownForDepartment) {
                    Text(department)
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                        .frame(width: PosterSlot.profileRail.size.width)
                }
                if let listName = ActivityFeedPresentation.listName(for: item.activity) {
                    Text(listName)
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                        .frame(width: PosterSlot.profileRail.size.width)
                }
            }
        }
    }

    private var accessibilityLabel: String {
        switch item.subject {
        case let .media(media):
            if RecentActivityBadge.text(for: item.activity) != nil, let told = item.activity.object.label {
                "View \(media.title), \(told)"
            } else if let marks = RecentActivityBadge.marks(for: item.activity) {
                "View \(media.title), \(marks.spokenText)"
            } else {
                "View \(media.title)"
            }
        case let .person(person):
            "View \(person.name)"
        }
    }

    private var accessibilityHint: String {
        switch (item.activity.post, item.subject) {
        case (.log?, _):
            "Opens the log"
        case (.progress?, _):
            "Opens the day's progress"
        case (_, .media):
            "Opens media details"
        case (_, .person):
            "Opens person details"
        }
    }
}

private struct EmptyProfileCard: View {
    let title: String
    let systemName: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .bold))
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(3)
        }
        .foregroundStyle(.white.opacity(0.48))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private enum ImportStatusSource: Hashable, Identifiable {
    case letterboxd
    case storygraph
    case goodreads
    case margins
    case myAnimeList

    var id: Self { self }
}

private struct ProfileSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: ProfileSettingsViewModel
    @State private var importStatusSource: ImportStatusSource?
    @State private var isLogoutConfirmationPresented = false
    /// The Hall of Fame page's last save, handed to the profile once you leave the page.
    @State private var savedHallOfFame: [MediaSummary]?

    let profile: UserProfile?
    let onProfileUpdated: (UserProfile) -> Void
    let importCoordinator: LetterboxdImportCoordinator
    let storygraphImportCoordinator: StoryGraphImportCoordinator
    let goodreadsImportCoordinator: GoodreadsImportCoordinator
    let marginsImportCoordinator: MarginsImportCoordinator
    let myAnimeListImportCoordinator: MyAnimeListImportCoordinator
    let onLogout: () -> Void
    private let profileRepository: ProfileRepository
    private let mediaRepository: MediaRepository
    private let streamingRepository: StreamingRepository
    private let socialRepository: SocialRepository
    private let onUnauthorized: () -> Void

    init(
        profile: UserProfile?,
        profileRepository: ProfileRepository,
        mediaRepository: MediaRepository,
        streamingRepository: StreamingRepository,
        socialRepository: SocialRepository,
        onProfileUpdated: @escaping (UserProfile) -> Void,
        onUnauthorized: @escaping () -> Void,
        importCoordinator: LetterboxdImportCoordinator,
        storygraphImportCoordinator: StoryGraphImportCoordinator,
        goodreadsImportCoordinator: GoodreadsImportCoordinator,
        marginsImportCoordinator: MarginsImportCoordinator,
        myAnimeListImportCoordinator: MyAnimeListImportCoordinator,
        onLogout: @escaping () -> Void
    ) {
        self.profile = profile
        self.onProfileUpdated = onProfileUpdated
        self.importCoordinator = importCoordinator
        self.storygraphImportCoordinator = storygraphImportCoordinator
        self.goodreadsImportCoordinator = goodreadsImportCoordinator
        self.marginsImportCoordinator = marginsImportCoordinator
        self.myAnimeListImportCoordinator = myAnimeListImportCoordinator
        self.onLogout = onLogout
        self.profileRepository = profileRepository
        self.mediaRepository = mediaRepository
        self.streamingRepository = streamingRepository
        self.socialRepository = socialRepository
        self.onUnauthorized = onUnauthorized
        _viewModel = State(initialValue: ProfileSettingsViewModel(
            profileRepository: profileRepository,
            mediaRepository: mediaRepository,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                SpinePageBackground()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 28) {
                        if let currentProfile {
                            settingsHero(currentProfile)
                            accountLinks(currentProfile)
                        }

                        SettingsGroup(title: "Imports") {
                            SettingsCard {
                                importSectionContent
                            }
                        }

                        SettingsGroup(title: "Spine") {
                            SettingsCard {
                                NavigationLink {
                                    SettingsAboutView()
                                } label: {
                                    SettingsNavigationRow(
                                        title: "About Spine",
                                        detail: "Version, service, and data credits",
                                        systemName: "info.circle.fill"
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Button(role: .destructive) {
                            isLogoutConfirmationPresented = true
                        } label: {
                            Label {
                                Text("Sign Out")
                            } icon: {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                                .font(.headline)
                                .foregroundStyle(.red.opacity(0.9))
                                .frame(maxWidth: .infinity, minHeight: 24)
                        }
                        .tint(.red.opacity(0.09))
                        .buttonStyle(.bordered)
                        .controlSize(.large)

                        Text("Your library stays on your Spine account.")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.38))
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 36)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            // Keyed on the profile so a form opened before the profile loaded fills in when it arrives.
            .task(id: profile?.id) {
                viewModel.loadIfNeeded(profile: profile)
                await viewModel.loadOptions()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .fullScreenCover(item: $importStatusSource) { source in
                switch source {
                case .letterboxd:
                    LetterboxdImportUploadView(
                        coordinator: importCoordinator,
                        onDone: { importStatusSource = nil }
                    )
                case .storygraph:
                    StoryGraphImportUploadView(
                        coordinator: storygraphImportCoordinator,
                        onDone: { importStatusSource = nil }
                    )
                case .goodreads:
                    GoodreadsImportUploadView(
                        coordinator: goodreadsImportCoordinator,
                        onDone: { importStatusSource = nil }
                    )
                case .margins:
                    MarginsImportUploadView(
                        coordinator: marginsImportCoordinator,
                        onDone: { importStatusSource = nil }
                    )
                case .myAnimeList:
                    MyAnimeListImportUploadView(
                        coordinator: myAnimeListImportCoordinator,
                        onDone: { importStatusSource = nil }
                    )
                }
            }
            .confirmationDialog(
                "Sign out of Spine?",
                isPresented: $isLogoutConfirmationPresented,
                titleVisibility: .visible
            ) {
                Button("Sign Out", role: .destructive) {
                    dismiss()
                    onLogout()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("You can sign in again at any time.")
            }
        }
        .preferredColorScheme(.dark)
        .tint(.white)
    }

    private var currentProfile: UserProfile? {
        viewModel.profile ?? profile
    }

    private func settingsHero(_ profile: UserProfile) -> some View {
        let backdropURL = profile.profileBackdropUrl?.trimmedNonEmpty ?? profile.profileBackdropItem?.displayBackdropURL
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)

        return GeometryReader { proxy in
            ZStack(alignment: .bottomLeading) {
                if let backdropURL {
                    SpineAsyncImage(url: URL(string: backdropURL)) { phase in
                        if case let .success(image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            SettingsHeroFallback()
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                } else {
                    SettingsHeroFallback()
                }

                LinearGradient(
                    colors: [.clear, .black.opacity(0.84)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                HStack(alignment: .bottom, spacing: 14) {
                    SettingsAvatar(profile: profile, size: 74)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(profile.displayName)
                            .font(.title2.bold())
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text("@\(profile.username)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.58))

                        Label(profile.isPrivate ? "Private" : "Public", systemImage: profile.isPrivate ? "lock.fill" : "globe")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.78))
                    }

                    Spacer(minLength: 0)
                }
                .padding(18)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 210)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 1) }
        .accessibilityElement(children: .combine)
    }

    private func hallOfFameLink(_ profile: UserProfile) -> some View {
        let current = savedHallOfFame.map(profile.replacingHallOfFame) ?? profile
        let count = current.hallOfFamePicks.count

        return NavigationLink {
            HallOfFameEditorView(
                profile: current,
                profileRepository: profileRepository,
                mediaRepository: mediaRepository,
                onUnauthorized: onUnauthorized
            ) { picks in
                savedHallOfFame = picks
            }
            .onDisappear {
                if let savedHallOfFame {
                    onProfileUpdated(profile.replacingHallOfFame(savedHallOfFame))
                }
            }
        } label: {
            SettingsNavigationRow(
                title: "Hall of Fame",
                detail: count == 0 ? "Pick the favorites on your profile" : "\(count) of \(HallOfFameOrder.limit) favorites",
                systemName: "crown.fill"
            )
        }
        .buttonStyle(.plain)
    }

    private func accountLinks(_ profile: UserProfile) -> some View {
        SettingsGroup(title: "Your space") {
            SettingsCard {
                VStack(spacing: 0) {
                    NavigationLink {
                        SettingsProfileView(
                            viewModel: viewModel,
                            fallbackProfile: profile,
                            profileRepository: profileRepository,
                            mediaRepository: mediaRepository,
                            onProfileUpdated: onProfileUpdated,
                            onUnauthorized: onUnauthorized
                        )
                    } label: {
                        SettingsNavigationRow(
                            title: "Profile",
                            detail: "Photo, name, bio, and privacy",
                            systemName: "person.crop.circle.fill"
                        )
                    }
                    .buttonStyle(.plain)

                    SettingsDivider()

                    hallOfFameLink(profile)

                    SettingsDivider()

                    NavigationLink {
                        SettingsPreferencesView(viewModel: viewModel, onProfileUpdated: onProfileUpdated)
                    } label: {
                        SettingsNavigationRow(
                            title: "Media & preferences",
                            detail: "Media types and logging",
                            systemName: "slider.horizontal.3"
                        )
                    }
                    .buttonStyle(.plain)

                    SettingsDivider()

                    StreamingServicesSettingsLink(repository: streamingRepository, onUnauthorized: onUnauthorized)

                    SettingsDivider()

                    NotificationSettingsLink(repository: socialRepository, onUnauthorized: onUnauthorized)

                    SettingsDivider()

                    NavigationLink {
                        AISettingsView(viewModel: viewModel, onProfileUpdated: onProfileUpdated)
                    } label: {
                        SettingsNavigationRow(
                            title: "AI",
                            detail: "A chat that logs and finds things for you",
                            systemName: "sparkles"
                        )
                    }
                    .buttonStyle(.plain)

                    SettingsDivider()

                    NavigationLink {
                        SettingsPasswordView(viewModel: viewModel)
                    } label: {
                        SettingsNavigationRow(
                            title: "Password",
                            detail: "Update your sign-in password",
                            systemName: "key.fill"
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var importSectionContent: some View {
        if importCoordinator.phase == .idle &&
            storygraphImportCoordinator.phase == .idle &&
            goodreadsImportCoordinator.phase == .idle &&
            marginsImportCoordinator.phase == .idle &&
            myAnimeListImportCoordinator.phase == .idle {
            NavigationLink {
                LetterboxdImportView(coordinator: importCoordinator)
            } label: {
                SettingsNavigationRow(
                    title: "Letterboxd",
                    detail: "Movies, diary, lists, and likes",
                    importSource: "Letterboxd"
                )
            }
            .buttonStyle(.plain)

            NavigationLink {
                MyAnimeListImportView(coordinator: myAnimeListImportCoordinator)
            } label: {
                SettingsNavigationRow(
                    title: "MyAnimeList",
                    detail: "Anime, manga, and watch history",
                    importSource: "MyAnimeList"
                )
            }
            .buttonStyle(.plain)

            NavigationLink {
                StoryGraphImportView(coordinator: storygraphImportCoordinator)
            } label: {
                SettingsNavigationRow(
                    title: "StoryGraph",
                    detail: "Books and reading history",
                    importSource: "StoryGraph"
                )
            }
            .buttonStyle(.plain)

            NavigationLink {
                GoodreadsImportView(coordinator: goodreadsImportCoordinator)
            } label: {
                SettingsNavigationRow(
                    title: "Goodreads",
                    detail: "Books and reading history",
                    importSource: "Goodreads"
                )
            }
            .buttonStyle(.plain)

            NavigationLink {
                MarginsImportView(coordinator: marginsImportCoordinator)
            } label: {
                SettingsNavigationRow(
                    title: "Margins",
                    detail: "Books and reading history",
                    importSource: "Margins"
                )
            }
            .buttonStyle(.plain)
        } else if importCoordinator.phase != .idle {
            VStack(alignment: .leading, spacing: 12) {
                letterboxdImportStatus
            }
            .padding(16)
        } else if myAnimeListImportCoordinator.phase != .idle {
            VStack(alignment: .leading, spacing: 12) {
                myAnimeListImportStatus
            }
            .padding(16)
        } else if storygraphImportCoordinator.phase != .idle {
            VStack(alignment: .leading, spacing: 12) {
                storygraphImportStatus
            }
            .padding(16)
        } else if marginsImportCoordinator.phase != .idle {
            VStack(alignment: .leading, spacing: 12) {
                marginsImportStatus
            }
            .padding(16)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                goodreadsImportStatus
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private var letterboxdImportStatus: some View {
        switch importCoordinator.phase {
        case .idle:
            EmptyView()
        case let .uploading(_, progress):
            Button {
                importStatusSource = .letterboxd
            } label: {
                HStack(spacing: 12) {
                    ProgressView(value: progress)
                        .frame(width: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Uploading...")
                        Text("Tap for details")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case let .processing(_, statusLabel, _):
            Button {
                importStatusSource = .letterboxd
            } label: {
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(statusLabel)
                        Text("Tap for details")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            letterboxdCheckStatusButton
        case let .succeeded(message):
            importResultRow(systemName: "checkmark.circle.fill", message: message)
            Button("Dismiss") {
                importCoordinator.clearFinishedJob()
            }
        case let .failed(message):
            importResultRow(systemName: "exclamationmark.triangle.fill", message: message)
            if importCoordinator.canCheckStatus {
                letterboxdCheckStatusButton
            }
            NavigationLink {
                LetterboxdImportView(coordinator: importCoordinator)
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
            }
            Button("Dismiss") {
                importCoordinator.clearFinishedJob()
            }
        }
    }

    @ViewBuilder
    private var myAnimeListImportStatus: some View {
        switch myAnimeListImportCoordinator.phase {
        case .idle:
            EmptyView()
        case let .uploading(_, progress):
            Button {
                importStatusSource = .myAnimeList
            } label: {
                HStack(spacing: 12) {
                    ProgressView(value: progress)
                        .frame(width: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Uploading...")
                        Text("Tap for details")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case let .processing(_, statusLabel, _):
            Button {
                importStatusSource = .myAnimeList
            } label: {
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(statusLabel)
                        Text("Tap for details")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            myAnimeListCheckStatusButton
        case let .succeeded(message):
            importResultRow(systemName: "checkmark.circle.fill", message: message)
            Button("Dismiss") {
                myAnimeListImportCoordinator.clearFinishedJob()
            }
        case let .failed(message):
            importResultRow(systemName: "exclamationmark.triangle.fill", message: message)
            if myAnimeListImportCoordinator.canCheckStatus {
                myAnimeListCheckStatusButton
            }
            NavigationLink {
                MyAnimeListImportView(coordinator: myAnimeListImportCoordinator)
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
            }
            Button("Dismiss") {
                myAnimeListImportCoordinator.clearFinishedJob()
            }
        }
    }

    @ViewBuilder
    private var storygraphImportStatus: some View {
        switch storygraphImportCoordinator.phase {
        case .idle:
            EmptyView()
        case let .uploading(_, progress):
            Button {
                importStatusSource = .storygraph
            } label: {
                HStack(spacing: 12) {
                    ProgressView(value: progress)
                        .frame(width: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Uploading...")
                        Text("Tap for details")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case let .processing(_, statusLabel, _):
            Button {
                importStatusSource = .storygraph
            } label: {
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(statusLabel)
                        Text("Tap for details")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            storygraphCheckStatusButton
        case let .succeeded(message):
            importResultRow(systemName: "checkmark.circle.fill", message: message)
            Button("Dismiss") {
                storygraphImportCoordinator.clearFinishedJob()
            }
        case let .failed(message):
            importResultRow(systemName: "exclamationmark.triangle.fill", message: message)
            if storygraphImportCoordinator.canCheckStatus {
                storygraphCheckStatusButton
            }
            NavigationLink {
                StoryGraphImportView(coordinator: storygraphImportCoordinator)
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
            }
            Button("Dismiss") {
                storygraphImportCoordinator.clearFinishedJob()
            }
        }
    }

    @ViewBuilder
    private var goodreadsImportStatus: some View {
        switch goodreadsImportCoordinator.phase {
        // Sorting shelves never outlives its screen, whose ✕ cancels the import.
        case .idle, .sortingShelves:
            EmptyView()
        case let .uploading(_, progress):
            Button {
                importStatusSource = .goodreads
            } label: {
                HStack(spacing: 12) {
                    ProgressView(value: progress)
                        .frame(width: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Uploading...")
                        Text("Tap for details")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case let .processing(_, statusLabel, _):
            Button {
                importStatusSource = .goodreads
            } label: {
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(statusLabel)
                        Text("Tap for details")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            goodreadsCheckStatusButton
        case let .succeeded(message):
            importResultRow(systemName: "checkmark.circle.fill", message: message)
            if !goodreadsImportCoordinator.problems.isEmpty {
                Button("\(goodreadsImportCoordinator.problems.count) to check") {
                    importStatusSource = .goodreads
                }
            }
            Button("Dismiss") {
                goodreadsImportCoordinator.clearFinishedJob()
            }
        case let .failed(message):
            importResultRow(systemName: "exclamationmark.triangle.fill", message: message)
            if goodreadsImportCoordinator.canCheckStatus {
                goodreadsCheckStatusButton
            }
            NavigationLink {
                GoodreadsImportView(coordinator: goodreadsImportCoordinator)
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
            }
            Button("Dismiss") {
                goodreadsImportCoordinator.clearFinishedJob()
            }
        }
    }

    @ViewBuilder
    private var marginsImportStatus: some View {
        switch marginsImportCoordinator.phase {
        case .idle:
            EmptyView()
        case let .uploading(_, progress):
            Button {
                importStatusSource = .margins
            } label: {
                HStack(spacing: 12) {
                    ProgressView(value: progress)
                        .frame(width: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Uploading...")
                        Text("Tap for details")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        case let .processing(_, statusLabel, _):
            Button {
                importStatusSource = .margins
            } label: {
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(statusLabel)
                        Text("Tap for details")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            marginsCheckStatusButton
        case let .succeeded(message):
            // The summary lists every book the import couldn't match, one per line; show all of it.
            importResultRow(systemName: "checkmark.circle.fill", message: message, lineLimit: nil)
            Button("Dismiss") {
                marginsImportCoordinator.clearFinishedJob()
            }
        case let .failed(message):
            importResultRow(systemName: "exclamationmark.triangle.fill", message: message)
            if marginsImportCoordinator.canCheckStatus {
                marginsCheckStatusButton
            }
            NavigationLink {
                MarginsImportView(coordinator: marginsImportCoordinator)
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
            }
            Button("Dismiss") {
                marginsImportCoordinator.clearFinishedJob()
            }
        }
    }

    private var letterboxdCheckStatusButton: some View {
        Button {
            importCoordinator.checkStatusOnce()
        } label: {
            if importCoordinator.isCheckingStatus {
                Label("Checking Status", systemImage: "clock.arrow.circlepath")
            } else {
                Label("Check Status", systemImage: "arrow.clockwise")
            }
        }
        .disabled(importCoordinator.isCheckingStatus)
    }

    private var myAnimeListCheckStatusButton: some View {
        Button {
            myAnimeListImportCoordinator.checkStatusOnce()
        } label: {
            if myAnimeListImportCoordinator.isCheckingStatus {
                Label("Checking Status", systemImage: "clock.arrow.circlepath")
            } else {
                Label("Check Status", systemImage: "arrow.clockwise")
            }
        }
        .disabled(myAnimeListImportCoordinator.isCheckingStatus)
    }

    private var storygraphCheckStatusButton: some View {
        Button {
            storygraphImportCoordinator.checkStatusOnce()
        } label: {
            if storygraphImportCoordinator.isCheckingStatus {
                Label("Checking Status", systemImage: "clock.arrow.circlepath")
            } else {
                Label("Check Status", systemImage: "arrow.clockwise")
            }
        }
        .disabled(storygraphImportCoordinator.isCheckingStatus)
    }

    private var goodreadsCheckStatusButton: some View {
        Button {
            goodreadsImportCoordinator.checkStatusOnce()
        } label: {
            if goodreadsImportCoordinator.isCheckingStatus {
                Label("Checking Status", systemImage: "clock.arrow.circlepath")
            } else {
                Label("Check Status", systemImage: "arrow.clockwise")
            }
        }
        .disabled(goodreadsImportCoordinator.isCheckingStatus)
    }

    private var marginsCheckStatusButton: some View {
        Button {
            marginsImportCoordinator.checkStatusOnce()
        } label: {
            if marginsImportCoordinator.isCheckingStatus {
                Label("Checking Status", systemImage: "clock.arrow.circlepath")
            } else {
                Label("Check Status", systemImage: "arrow.clockwise")
            }
        }
        .disabled(marginsImportCoordinator.isCheckingStatus)
    }

    private func importResultRow(systemName: String, message: String, lineLimit: Int? = 2) -> some View {
        Label {
            Text(message)
                .lineLimit(lineLimit)
        } icon: {
            Image(systemName: systemName)
                .foregroundStyle(.white)
        }
    }
}

private struct SettingsProfileView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: ProfileSettingsViewModel
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isBackdropSearchPresented = false

    let fallbackProfile: UserProfile
    let profileRepository: ProfileRepository
    let mediaRepository: MediaRepository
    let onProfileUpdated: (UserProfile) -> Void
    let onUnauthorized: () -> Void

    private var profile: UserProfile {
        viewModel.profile ?? fallbackProfile
    }

    var body: some View {
        ZStack {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    profilePhotoSection
                    identitySection
                    privacySection
                    SettingsStatusMessage(viewModel: viewModel)

                    SettingsSaveButton(
                        title: "Save Profile",
                        isSaving: viewModel.isSavingProfile,
                        isDisabled: !viewModel.hasProfileChanges
                    ) {
                        if let updated = await viewModel.saveProfile() {
                            onProfileUpdated(updated)
                            dismiss()
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 36)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: selectedPhotoItem) { _, item in
            Task {
                if let updated = await viewModel.saveAvatar(from: item) {
                    onProfileUpdated(updated)
                }
                selectedPhotoItem = nil
            }
        }
        .fullScreenCover(isPresented: $isBackdropSearchPresented) {
            ProfileBackdropSearchView(
                mediaRepository: mediaRepository,
                profileRepository: profileRepository,
                currentBackdropURL: profile.profileBackdropUrl,
                onUnauthorized: onUnauthorized
            ) { response in
                applyBackdrop(response)
            }
        }
    }

    private var profilePhotoSection: some View {
        let isSavingAvatar = viewModel.isSavingAvatar

        return SettingsGroup(title: "How you appear") {
            SettingsCard {
                VStack(spacing: 18) {
                    HStack(spacing: 16) {
                        SettingsAvatar(profile: profile, size: 82)

                        VStack(alignment: .leading, spacing: 10) {
                            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                Label(isSavingAvatar ? "Uploading" : "Change Photo", systemImage: "camera.fill")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .disabled(viewModel.isSavingAvatar)

                            if profile.avatarUrl != nil {
                                Button("Remove Photo", role: .destructive) {
                                    Task {
                                        if let updated = await viewModel.removeAvatar() {
                                            onProfileUpdated(updated)
                                        }
                                    }
                                }
                                .font(.subheadline.weight(.semibold))
                                .disabled(viewModel.isSavingAvatar)
                            }
                        }

                        Spacer(minLength: 0)
                    }

                    SettingsDivider()

                    Button {
                        isBackdropSearchPresented = true
                    } label: {
                        SettingsActionRow(
                            title: "Choose Profile Backdrop",
                            systemName: "photo.on.rectangle.angled"
                        )
                    }
                    .buttonStyle(.plain)

                    if profile.profileBackdropUrl != nil {
                        SettingsDivider()

                        Button(role: .destructive) {
                            Task { await removeBackdrop() }
                        } label: {
                            SettingsActionRow(
                                title: "Remove Profile Backdrop",
                                systemName: "trash.fill",
                                tint: .red
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
        }
    }

    private var identitySection: some View {
        SettingsGroup(title: "Identity") {
            SettingsCard {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsTextField(title: "Display name", text: $viewModel.displayName)
                        SettingsFieldError(viewModel: viewModel, keys: ["display_name", "displayName"])
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsTextField(title: "Username", text: $viewModel.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SettingsFieldError(viewModel: viewModel, keys: ["username"])
                    }
                    if let email = profile.email?.trimmedNonEmpty {
                        SettingsReadOnlyField(title: "Email", value: email)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsTextField(title: "Location", text: $viewModel.location)
                        SettingsFieldError(viewModel: viewModel, keys: ["location"])
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        SettingsTextField(title: "Bio", text: $viewModel.bio, axis: .vertical)
                        SettingsFieldError(viewModel: viewModel, keys: ["bio"])
                    }
                }
                .padding(16)
            }
        }
    }

    private var privacySection: some View {
        SettingsGroup(title: "Privacy") {
            SettingsCard {
                Toggle(isOn: $viewModel.isPrivate) {
                    SettingsControlLabel(
                        title: "Private Account",
                        detail: "You approve new followers.",
                        systemName: "lock.fill"
                    )
                }
                .tint(.green)
                .padding(16)

                SettingsFieldError(viewModel: viewModel, keys: ["is_private", "profile_private"])
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
    }

    private func applyBackdrop(_ response: ProfileBackdropSaveResponse) {
        let updated = profile.replacingProfileBackdrop(response)
        viewModel.load(profile: updated)
        onProfileUpdated(updated)
    }

    private func removeBackdrop() async {
        do {
            applyBackdrop(try await profileRepository.clearProfileBackdrop())
        } catch {
            viewModel.errorMessage = error.localizedDescription
        }
    }
}

private struct SettingsPreferencesView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: ProfileSettingsViewModel
    let onProfileUpdated: (UserProfile) -> Void

    var body: some View {
        ZStack {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    mediaTypesSection
                    loggingSection
                    SettingsStatusMessage(viewModel: viewModel)

                    SettingsSaveButton(
                        title: "Save Preferences",
                        isSaving: viewModel.isSavingPreferences,
                        isDisabled: !viewModel.hasPreferenceChanges
                    ) {
                        if let updated = await viewModel.savePreferences() {
                            onProfileUpdated(updated)
                            dismiss()
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 36)
            }
        }
        .navigationTitle("Media & Preferences")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var mediaTypesSection: some View {
        SettingsGroup(title: "Your media") {
            SettingsCard {
                if viewModel.isLoadingOptions {
                    ProgressView("Loading media types")
                        .frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    ForEach(viewModel.mediaTypes, id: \.self) { mediaType in
                        let theme = MediaTypeTheme.theme(for: mediaType)
                        Toggle(isOn: Binding(
                            get: { viewModel.enabledMediaTypes.contains(mediaType) },
                            set: { enabled in
                                if enabled {
                                    viewModel.enabledMediaTypes.insert(mediaType)
                                } else {
                                    viewModel.enabledMediaTypes.remove(mediaType)
                                }
                            }
                        )) {
                            HStack(spacing: 12) {
                                MediaTypeGlyph(theme: theme, size: 16)
                                    .opacity(0.85)
                                    .frame(width: 24, height: 28)
                                    .accessibilityHidden(true)
                                Text(theme.displayName)
                                    .foregroundStyle(.white)
                            }
                        }
                        .tint(.green)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        if mediaType != viewModel.mediaTypes.last {
                            SettingsDivider()
                        }
                    }
                }

                SettingsFieldError(viewModel: viewModel, keys: ["enabled_media_types"])
            }
        }
    }

    private var loggingSection: some View {
        SettingsGroup(title: "Logging") {
            SettingsCard {
                ForEach(LoggingSettingsRow.allCases) { row in
                    switch row {
                    case .weekStarts:
                        SettingsChoicePicker(
                            title: row.title,
                            systemName: row.systemName,
                            selection: $viewModel.weekStartDay,
                            choices: viewModel.settingsOptions.weekStartDays
                        )
                    }
                }
            }
        }
    }
}

private struct SettingsPasswordView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: ProfileSettingsViewModel

    var body: some View {
        ZStack {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 10) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(.white)

                        Text("Keep your account secure.")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)

                        Text("Use at least eight characters for your new password.")
                            .font(.body)
                            .foregroundStyle(.white.opacity(0.52))
                    }

                    SettingsCard {
                        VStack(spacing: 14) {
                            SettingsSecureField(title: "Current password", text: $viewModel.oldPassword)
                            SettingsFieldError(viewModel: viewModel, keys: ["old_password"])
                            SettingsSecureField(title: "New password", text: $viewModel.newPassword)
                            SettingsFieldError(viewModel: viewModel, keys: ["new_password"])
                            SettingsSecureField(title: "Confirm new password", text: $viewModel.newPasswordConfirm)
                            SettingsFieldError(viewModel: viewModel, keys: ["new_password_confirm"])
                        }
                        .padding(16)
                    }

                    SettingsStatusMessage(viewModel: viewModel)

                    SettingsSaveButton(
                        title: "Update Password",
                        isSaving: viewModel.isSavingPassword,
                        isDisabled: viewModel.oldPassword.isEmpty || viewModel.newPassword.isEmpty || viewModel.newPasswordConfirm.isEmpty
                    ) {
                        if await viewModel.changePassword() {
                            dismiss()
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 36)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("Password")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SettingsAboutView: View {
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }

    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    }

    var body: some View {
        ZStack {
            SpinePageBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(spacing: 10) {
                        SpineWordmark()
                            .frame(maxWidth: .infinity)

                        Text("One home for everything you watch, read, play, and hear.")
                            .font(.title3.bold())
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.vertical, 12)

                    SettingsGroup(title: "App") {
                        SettingsCard {
                            VStack(spacing: 0) {
                                SettingsValueRow(title: "Version", value: "\(version) (\(build))")
                                SettingsDivider()
                                SettingsValueRow(title: "API Service", value: AppConfig.apiBaseURL.host() ?? AppConfig.apiBaseURL.absoluteString)
                                SettingsDivider()
                                SettingsValueRow(title: "API Path", value: AppConfig.apiPrefix)
                            }
                        }
                    }

                    SettingsGroup(title: "Data sources") {
                        SettingsCard {
                            VStack(spacing: 0) {
                                SettingsCreditLink(
                                    title: "Apple Music",
                                    detail: "Music metadata and album artwork",
                                    url: URL(string: "https://music.apple.com/")!
                                )
                                SettingsDivider()
                                SettingsCreditLink(
                                    title: "MusicBrainz",
                                    detail: "Music metadata",
                                    url: URL(string: "https://musicbrainz.org/")!
                                )
                                SettingsDivider()
                                SettingsCreditLink(
                                    title: "Cover Art Archive",
                                    detail: "Album artwork",
                                    url: URL(string: "https://coverartarchive.org/")!
                                )
                                SettingsDivider()
                                SettingsCreditLink(
                                    title: "Steam",
                                    detail: "Game review data",
                                    url: URL(string: "https://store.steampowered.com/")!
                                )
                                SettingsDivider()
                                SettingsCreditLink(
                                    title: "TMDB",
                                    detail: "This product uses the TMDB API but is not endorsed or certified by TMDB.",
                                    url: URL(string: "https://www.themoviedb.org/")!
                                )
                                SettingsDivider()
                                SettingsCreditLink(
                                    title: "JustWatch",
                                    detail: "Where to watch data",
                                    url: URL(string: "https://www.justwatch.com")!
                                )
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Apple and Apple Music are trademarks of Apple Inc., registered in the U.S. and other countries.")
                        Text("©2026 Valve Corporation. Steam and the Steam logo are trademarks or registered trademarks of Valve Corporation.")
                    }
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.38))
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)
                .padding(.bottom, 36)
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white.opacity(0.46))
                .padding(.leading, 3)

            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        VStack(spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
    }
}

struct SettingsNavigationRow: View {
    let title: String
    let detail: String
    var systemName: String = ""
    var importSource: String?

    var body: some View {
        HStack(spacing: 12) {
            if let importSource {
                SettingsImportLogo(source: importSource)
            } else {
                SettingsIcon(systemName: systemName)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.46))
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(.white.opacity(0.28))
        }
        .padding(14)
        .contentShape(Rectangle())
    }
}

private struct SettingsActionRow: View {
    let title: String
    let systemName: String
    var tint: Color = .white

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 24)
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(.white.opacity(0.26))
        }
        .contentShape(Rectangle())
    }
}

struct SettingsControlLabel: View {
    let title: String
    let detail: String
    let systemName: String

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(systemName: systemName)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.46))
            }
        }
    }
}

private struct SettingsIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 19, weight: .regular))
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: 24, height: 28)
            .accessibilityHidden(true)
    }
}

struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(.white.opacity(0.075))
            .frame(height: 1)
            .padding(.leading, 50)
    }
}

struct SettingsAvatar: View {
    let profile: UserProfile
    let size: CGFloat

    var body: some View {
        SpineAsyncImage(url: URL(string: profile.avatarUrl ?? "")) { phase in
            if case let .success(image) = phase {
                image.resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundStyle(.white.opacity(0.34))
                    .padding(size * 0.1)
            }
        }
        .frame(width: size, height: size)
        .background(.white.opacity(0.08), in: Circle())
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(.white.opacity(0.24), lineWidth: 1) }
        .accessibilityLabel(profile.displayName)
    }
}

private struct SettingsHeroFallback: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.33, green: 0.22, blue: 0.52),
                    Color(red: 0.08, green: 0.23, blue: 0.27),
                    SpinePalette.pageBackground,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 76, weight: .bold))
                .foregroundStyle(.white.opacity(0.09))
                .offset(x: 100, y: -22)
        }
    }
}

private struct SettingsTextField: View {
    let title: String
    @Binding var text: String
    var axis: Axis = .horizontal

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased())
                .font(.caption2.bold())
                .tracking(0.7)
                .foregroundStyle(.white.opacity(0.42))
            TextField(title, text: $text, axis: axis)
                .lineLimit(axis == .vertical ? 3...6 : 1...1)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.white.opacity(0.09), lineWidth: 1)
                }
        }
    }
}

private struct SettingsSecureField: View {
    let title: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased())
                .font(.caption2.bold())
                .tracking(0.7)
                .foregroundStyle(.white.opacity(0.42))
            SecureField(title, text: $text)
                .textContentType(.password)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.white.opacity(0.09), lineWidth: 1)
                }
        }
    }
}

private struct SettingsReadOnlyField: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased())
                .font(.caption2.bold())
                .tracking(0.7)
                .foregroundStyle(.white.opacity(0.42))
            Text(value)
                .foregroundStyle(.white.opacity(0.55))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

private struct SettingsFieldError: View {
    let viewModel: ProfileSettingsViewModel
    let keys: [String]

    var body: some View {
        if let message = keys.lazy.compactMap({ viewModel.fieldErrors[$0] }).first {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.red)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct SettingsStatusMessage: View {
    let viewModel: ProfileSettingsViewModel

    var body: some View {
        if let error = viewModel.errorMessage?.trimmedNonEmpty {
            SettingsMessageCard(message: error, systemName: "exclamationmark.triangle.fill", tint: .red)
        } else if let success = viewModel.successMessage?.trimmedNonEmpty {
            SettingsMessageCard(message: success, systemName: "checkmark.circle.fill", tint: .green)
        }
    }
}

struct SettingsMessageCard: View {
    let message: String
    let systemName: String
    let tint: Color

    var body: some View {
        Label {
            Text(message)
        } icon: {
            Image(systemName: systemName)
                .foregroundStyle(.white)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct SettingsSaveButton: View {
    let title: String
    let isSaving: Bool
    let isDisabled: Bool
    let action: () async -> Void

    var body: some View {
        Button {
            Task { await action() }
        } label: {
            HStack(spacing: 10) {
                if isSaving {
                    ProgressView()
                        .tint(.black)
                }
                Text(isSaving ? "Saving" : title)
            }
            .font(.headline)
            .foregroundStyle(isDisabled ? .white.opacity(0.38) : .black)
            .frame(maxWidth: .infinity, minHeight: 24)
        }
        .tint(isDisabled ? .white.opacity(0.08) : .white)
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(isDisabled || isSaving)
    }
}

private struct SettingsChoicePicker: View {
    let title: String
    let systemName: String
    @Binding var selection: String
    let choices: [PreferenceChoice]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                label
                Spacer(minLength: 8)
                menu
            }
            VStack(alignment: .leading, spacing: 10) {
                label
                menu
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(14)
    }

    private var label: some View {
        HStack(spacing: 12) {
            SettingsIcon(systemName: systemName)
            Text(title)
                .foregroundStyle(.white)
                .fixedSize()
        }
    }

    private var menu: some View {
        Menu {
            Picker(title, selection: $selection) {
                if choices.isEmpty {
                    Text(selection).tag(selection)
                } else {
                    ForEach(choices) { choice in
                        Text(choice.label).tag(choice.value)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(choices.first(where: { $0.value == selection })?.label ?? selection)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
            }
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.62))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(title)
    }
}

private struct SettingsValueRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
            Spacer()
            Text(value)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.48))
                .multilineTextAlignment(.trailing)
        }
        .padding(16)
    }
}

private struct SettingsCreditLink: View {
    let title: String
    let detail: String
    let url: URL

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.46))
                }
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption.bold())
                    .foregroundStyle(.white.opacity(0.38))
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private extension String {
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var profileSlotTitle: String {
        replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .map { $0.capitalized }
            .joined(separator: " ")
    }
}

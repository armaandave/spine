import SwiftUI

struct AppShellView: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(PushNotifications.self) private var push: PushNotifications?
    @State private var selectedTab: AppTab
    @State private var searchFocusRequest = 0
    @State private var findPeopleRequest = 0
    @State private var requestedLibraryShelf: LibraryShelf?
    @State private var mediaLensStore = MediaLensStore()
    @State private var profileTabImage = ProfileTabImage.fallback
    @State private var appNavigationState = AppNavigationState()
    /// What tapped pushes and share links opened, on top of everything here.
    @State private var openedPages = OpenedPages()
    @Environment(ShareLinkInbox.self) private var links
    /// What every poster's hold menu runs through. A page opened on top has its own.
    @State private var posterHold: PosterHoldController
    /// What you did today on each title: Home's tiles and every media page's Your Tracking bar read it.
    @State private var todayStore: HomeTodayStore

    let session: AppSession

    @MainActor
    init(session: AppSession) {
        self.session = session
        _selectedTab = State(initialValue: session.signedInEntryPoint == .search ? .search : .home)
        _posterHold = State(initialValue: Self.makePosterHold(session))
        _todayStore = State(initialValue: HomeTodayStore(
            activityRepository: session.repositories.activity,
            onUnauthorized: { Task { await session.logout() } }
        ))
    }

    private static func makePosterHold(_ session: AppSession) -> PosterHoldController {
        PosterHoldController(
            mediaRepository: session.repositories.media,
            trackingRepository: session.repositories.tracking,
            diaryRepository: session.repositories.diary,
            listRepository: session.repositories.lists,
            peopleRepository: session.repositories.people,
            onUnauthorized: { Task { await session.logout() } }
        )
    }

    private var currentUserId: Int? {
        if case let .signedIn(user) = session.state {
            return user?.id
        }
        return nil
    }

    private var currentUsername: String? {
        if case let .signedIn(user) = session.state {
            return user?.username
        }
        return nil
    }

    /// The media types the user has on, as last remembered, so type pickers open on them.
    private var currentUserMediaTypes: [String]? {
        if case let .signedIn(user) = session.state {
            return user?.enabledMediaTypes
        }
        return nil
    }

    /// The AI chat is on: its tab takes Library's place in the center, and Library opens from Profile.
    private var isAIEnabled: Bool {
        if case let .signedIn(user?) = session.state {
            return user.aiEnabled == true
        }
        return false
    }

    private var askSpineRepository: AIRepository? {
        isAIEnabled ? session.repositories.ai : nil
    }

    private var currentUserAvatarURL: URL? {
        guard case let .signedIn(user?) = session.state,
              let avatarUrl = user.avatarUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !avatarUrl.isEmpty else { return nil }
        return URL(string: avatarUrl)
    }

    private var tabSelection: Binding<AppTab> {
        Binding(
            get: { selectedTab },
            set: { tab in
                if tab == selectedTab {
                    appNavigationState.reselectTab()
                }
                selectedTab = tab
            }
        )
    }

    var body: some View {
        TabView(selection: tabSelection) {
            HomeView(
                profileRepository: session.repositories.profile,
                mediaRepository: session.repositories.media,
                trackingRepository: session.repositories.tracking,
                diaryRepository: session.repositories.diary,
                activityRepository: session.repositories.activity,
                listRepository: session.repositories.lists,
                peopleRepository: session.repositories.people,
                currentUserId: currentUserId,
                enabledMediaTypes: currentUserMediaTypes,
                selectedTab: selectedTab,
                todayStore: todayStore,
                onSelectTab: { selectedTab = $0 },
                onFindPeople: {
                    findPeopleRequest += 1
                    selectedTab = .search
                },
                onUnauthorized: unauthorized
            )
            .ignoresSafeArea(.container, edges: .bottom)
            .background { TabBarImageConfigurator(showsAI: isAIEnabled) }
            .tabItem {
                Image(systemName: "house")
                    .environment(\.symbolVariants, .none)
                    .accessibilityLabel("Home")
            }
            .tag(AppTab.home)

            LazyTab(isSelected: selectedTab == .search) {
                SearchView(
                    mediaRepository: session.repositories.media,
                    trackingRepository: session.repositories.tracking,
                    diaryRepository: session.repositories.diary,
                    listRepository: session.repositories.lists,
                    peopleRepository: session.repositories.people,
                    socialRepository: session.repositories.social,
                    mediaLensStore: mediaLensStore,
                    currentUserId: currentUserId,
                    enabledMediaTypes: currentUserMediaTypes,
                    selectedTab: selectedTab,
                    focusRequest: searchFocusRequest,
                    findPeopleRequest: findPeopleRequest,
                    onSelectTab: { selectedTab = $0 },
                    onUnauthorized: unauthorized
                )
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .background { TabBarImageConfigurator(showsAI: isAIEnabled) }
            .tabItem {
                Image(systemName: "magnifyingglass")
                    .accessibilityLabel("Search")
            }
            .tag(AppTab.search)

            if isAIEnabled {
                LazyTab(isSelected: selectedTab == .ai) {
                    AIChatView(
                        repository: session.repositories.ai,
                        enabledMediaTypes: currentUserMediaTypes,
                        selectedTab: selectedTab,
                        onUnauthorized: unauthorized
                    )
                }
                // The chat's box sits on the tab bar, so this tab keeps the bottom safe area.
                .background { TabBarImageConfigurator(showsAI: isAIEnabled) }
                .tabItem {
                    Image("TabSpine")
                        .accessibilityLabel("Ask Spine")
                }
                .tag(AppTab.ai)
            } else {
                LazyTab(isSelected: selectedTab == .library) {
                    LibraryView(
                        mediaRepository: session.repositories.media,
                        trackingRepository: session.repositories.tracking,
                        diaryRepository: session.repositories.diary,
                        listRepository: session.repositories.lists,
                        mediaLensStore: mediaLensStore,
                        currentUserId: currentUserId,
                        enabledMediaTypes: currentUserMediaTypes,
                        requestedShelf: $requestedLibraryShelf,
                        selectedTab: selectedTab,
                        onSelectTab: { selectedTab = $0 },
                        onUnauthorized: unauthorized
                    )
                }
                .ignoresSafeArea(.container, edges: .bottom)
                .background { TabBarImageConfigurator(showsAI: isAIEnabled) }
                .tabItem {
                    Image(systemName: "books.vertical")
                        .environment(\.symbolVariants, .none)
                        .accessibilityLabel("Library")
                }
                .tag(AppTab.library)
            }

            LazyTab(isSelected: selectedTab == .diary) {
                DiaryView(
                    username: currentUsername,
                    diaryRepository: session.repositories.diary,
                    mediaRepository: session.repositories.media,
                    trackingRepository: session.repositories.tracking,
                    activityRepository: session.repositories.activity,
                    currentUserId: currentUserId,
                    enabledMediaTypes: currentUserMediaTypes,
                    selectedTab: selectedTab,
                    onSelectTab: { selectedTab = $0 },
                    onUnauthorized: unauthorized
                )
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .background { TabBarImageConfigurator(showsAI: isAIEnabled) }
            .tabItem {
                Image(systemName: "calendar")
                    .environment(\.symbolVariants, .none)
                    .accessibilityLabel("Diary")
            }
            .tag(AppTab.diary)

            LazyTab(isSelected: selectedTab == .profile) {
                ProfileView(
                    profileRepository: session.repositories.profile,
                    diaryRepository: session.repositories.diary,
                    mediaRepository: session.repositories.media,
                    trackingRepository: session.repositories.tracking,
                    activityRepository: session.repositories.activity,
                    listRepository: session.repositories.lists,
                    peopleRepository: session.repositories.people,
                    streamingRepository: session.repositories.streaming,
                    socialRepository: session.repositories.social,
                    importRepository: session.repositories.imports,
                    importCoordinator: session.letterboxdImportCoordinator,
                    storygraphImportCoordinator: session.storygraphImportCoordinator,
                    goodreadsImportCoordinator: session.goodreadsImportCoordinator,
                    marginsImportCoordinator: session.marginsImportCoordinator,
                    myAnimeListImportCoordinator: session.myAnimeListImportCoordinator,
                    currentUserId: currentUserId,
                    onLogout: logout,
                    onOpenDiary: {
                        selectedTab = .diary
                    },
                    onOpenLibrary: { shelf in
                        requestedLibraryShelf = shelf
                        selectedTab = .library
                    },
                    selectedTab: selectedTab,
                    onSelectTab: { selectedTab = $0 },
                    opensLibraryHere: isAIEnabled,
                    onUnauthorized: unauthorized
                )
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .background { TabBarImageConfigurator(showsAI: isAIEnabled) }
            .tabItem {
                Image(uiImage: profileTabImage)
                    .accessibilityLabel("Profile")
            }
            .tag(AppTab.profile)
        }
        .tint(.white)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .tabBarMinimizeBehavior(.never)
        .environment(\.appNavigationState, appNavigationState)
        .environment(\.userProfileBuilder, profileBuilder)
        .environment(\.pushRouteBuilder, routeBuilder)
        .environment(posterHold)
        .environment(todayStore)
        .environment(\.titlePageBuilder, titlePageBuilder)
        .environment(\.askSpineRepository, askSpineRepository)
        .posterHoldHost(posterHold)
        .onChange(of: push?.pendingRoute, initial: true) {
            openPendingPushRoute()
        }
        .onChange(of: links.pendingURL, initial: true) {
            openPendingLink()
        }
        // A cold launch from a tapped push or link gets it before the profile has loaded.
        .onChange(of: currentUserId) {
            openPendingPushRoute()
            openPendingLink()
        }
        // Signed out: the pages are windows of their own, so they don't go with this view.
        .onDisappear {
            openedPages.closeAll()
        }
        .task(id: currentUserId) {
            guard currentUserId != nil else { return }
            await push?.signedIn(repository: session.repositories.social)
        }
        .onChange(of: appNavigationState.returnHomeRequest) {
            selectedTab = .home
        }
        .onChange(of: selectedTab, initial: true) {
            appNavigationState.selectedTab = selectedTab
        }
        // The center tab changed under you: stay on it.
        .onChange(of: isAIEnabled) {
            if selectedTab == .library, isAIEnabled {
                selectedTab = .ai
            } else if selectedTab == .ai, !isAIEnabled {
                selectedTab = .library
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .profileDidUpdate)) { notification in
            guard let profile = notification.userInfo?["profile"] as? UserProfile else { return }
            session.profileDidUpdate(profile)
        }
        .onChange(of: scenePhase) {
            openedPages.scenePhase = scenePhase
            guard scenePhase == .active else { return }
            session.letterboxdImportCoordinator.resumeIfNeeded()
            session.storygraphImportCoordinator.resumeIfNeeded()
            session.goodreadsImportCoordinator.resumeIfNeeded()
            session.marginsImportCoordinator.resumeIfNeeded()
            session.myAnimeListImportCoordinator.resumeIfNeeded()
        }
        .task {
            guard session.signedInEntryPoint == .search else { return }
            session.markSignedInEntryPointHandled()
            await Task.yield()
            searchFocusRequest += 1
        }
        .task(id: currentUserAvatarURL) {
            await loadProfileTabImage(from: currentUserAvatarURL)
        }
    }

    private func loadProfileTabImage(from url: URL?) async {
        profileTabImage = ProfileTabImage.fallback
        guard let url else { return }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            try Task.checkCancellation()
            guard let response = response as? HTTPURLResponse,
                  (200 ... 299).contains(response.statusCode),
                  let image = ProfileTabImage.avatar(from: data, scale: displayScale) else { return }
            profileTabImage = image
        } catch is CancellationError {
            return
        } catch {
            return
        }
    }

    private func unauthorized() {
        Task { await session.logout() }
    }

    private func openPendingPushRoute() {
        guard let route = push?.pendingRoute, currentUserId != nil else { return }
        push?.pendingRoute = nil
        // After SwiftUI's update, not in it: a page opened in it while the keyboard is up starts the open sheet over.
        Task { open(route) }
    }

    /// Opens a share link: a profile or a title's page; a log or a list when you can see it, else the card it was sent
    /// with.
    private func openPendingLink() {
        guard let url = links.pendingURL, currentUserId != nil else { return }
        links.pendingURL = nil
        Task {
            do {
                let resolution = try await session.repositories.diary.resolveShareLink(url)
                if let username = resolution.profile {
                    open(.profile(username: username))
                } else if let ref = resolution.media {
                    open(.media(ref))
                } else if let listId = resolution.listId, resolution.canView == true {
                    open(.list(id: listId))
                } else if let entryId = resolution.entryId {
                    open(resolution.canView == true ? .log(entryId: entryId) : .sharedLog(resolution))
                } else if resolution.pictureUrl != nil {
                    open(.sharedLog(resolution))
                } else {
                    say("This link doesn't open anything you can see.")
                }
            } catch APIError.unauthorized {
                unauthorized()
            } catch let APIError.httpStatus(code, _) where code == 410 {
                say(url.pathComponents.contains("list") ? "This list was deleted." : "This log was deleted.")
            } catch {
                say("This link doesn't open anything you can see.")
            }
        }
    }

    private func say(_ message: String) {
        // Signed out while the link was being looked up.
        guard currentUserId != nil else { return }
        openedPages.say(message)
    }

    private func logout() {
        Task {
            await push?.signOut()
            await session.logout()
        }
    }

    /// Someone's profile, pushed from any page: your own username opens your own profile.
    private var profileBuilder: UserProfileBuilder {
        UserProfileBuilder { username in
            AnyView(ProfileView(
                profileRepository: session.repositories.profile,
                diaryRepository: session.repositories.diary,
                mediaRepository: session.repositories.media,
                trackingRepository: session.repositories.tracking,
                activityRepository: session.repositories.activity,
                listRepository: session.repositories.lists,
                peopleRepository: session.repositories.people,
                streamingRepository: session.repositories.streaming,
                socialRepository: session.repositories.social,
                importRepository: session.repositories.imports,
                importCoordinator: session.letterboxdImportCoordinator,
                storygraphImportCoordinator: session.storygraphImportCoordinator,
                goodreadsImportCoordinator: session.goodreadsImportCoordinator,
                marginsImportCoordinator: session.marginsImportCoordinator,
                myAnimeListImportCoordinator: session.myAnimeListImportCoordinator,
                currentUserId: currentUserId,
                onLogout: logout,
                onOpenDiary: {
                    selectedTab = .diary
                },
                onOpenLibrary: { shelf in
                    requestedLibraryShelf = shelf
                    selectedTab = .library
                },
                selectedTab: selectedTab,
                onSelectTab: { selectedTab = $0 },
                username: username == currentUsername ? nil : username,
                isPushedProfile: true,
                opensLibraryHere: isAIEnabled,
                onUnauthorized: unauthorized
            ))
        }
    }

    /// A title's page, pushed from any page by a poster's hold menu, with what the page should open on it.
    private var titlePageBuilder: TitlePageBuilder {
        TitlePageBuilder { ref, handoff in
            AnyView(MediaDetailView(
                ref: ref,
                mediaRepository: session.repositories.media,
                musicRepository: session.repositories.music,
                trackingRepository: session.repositories.tracking,
                diaryRepository: session.repositories.diary,
                listRepository: session.repositories.lists,
                peopleRepository: session.repositories.people,
                companyRepository: session.repositories.companies,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: { selectedTab = $0 },
                onUnauthorized: unauthorized,
                railHandoff: handoff
            ))
        }
    }

    /// Opens what a tapped push or share link is for, on top of whatever is open, with everything pages take from this
    /// view.
    private func open(_ route: PushRoute) {
        // Signed out while the link was being looked up.
        guard currentUserId != nil else { return }
        let posterHold = Self.makePosterHold(session)
        openedPages.open {
            pushRouteDestination(route)
                .environment(\.userProfileBuilder, profileBuilder)
                .environment(\.pushRouteBuilder, routeBuilder)
                .environment(posterHold)
                .environment(todayStore)
                .environment(\.titlePageBuilder, titlePageBuilder)
                .environment(\.askSpineRepository, askSpineRepository)
                .posterHoldHost(posterHold)
        }
    }

    /// The page on a stack of its own. The profile, post and list pages' own Back closes it.
    @ViewBuilder
    private func pushRouteDestination(_ route: PushRoute) -> some View {
        NavigationStack {
            if hasNoBackOfItsOwn(route) {
                routePage(route)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            ClosePageButton()
                        }
                    }
            } else {
                routePage(route)
            }
        }
    }

    /// Follow requests and an import's screen open with a close button.
    private func hasNoBackOfItsOwn(_ route: PushRoute) -> Bool {
        switch route {
        case .followRequests, .importRun: true
        default: false
        }
    }

    /// The page a push, a share link or a notification opens, pushed from any page.
    private var routeBuilder: PushRouteBuilder {
        PushRouteBuilder { route in
            AnyView(routePage(route))
        }
    }

    /// A page that switches tabs closes the pages pushes and share links opened over the tabs first.
    private func selectTabClosingRoute(_ tab: AppTab) {
        openedPages.closeAll()
        selectedTab = tab
    }

    @ViewBuilder
    private func routePage(_ route: PushRoute) -> some View {
        let repositories = session.repositories
        switch route {
        case let .profile(username):
            profileBuilder.build(username)
        case .followRequests:
            FollowListView(
                username: currentUsername ?? "",
                showsFollowers: true,
                isOwnProfile: true,
                currentUserId: currentUserId,
                repository: repositories.social,
                onUnauthorized: unauthorized
            )
        case let .log(entryId):
            DiaryLogDetailView(
                entryId: entryId,
                diaryRepository: repositories.diary,
                mediaRepository: repositories.media,
                trackingRepository: repositories.tracking,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: selectTabClosingRoute,
                onUnauthorized: unauthorized
            )
        case let .sharedLog(resolution):
            SharedLogPictureView(resolution: resolution)
        case let .progress(id):
            ProgressPostDetailView(
                progressId: id,
                activityRepository: repositories.activity,
                diaryRepository: repositories.diary,
                mediaRepository: repositories.media,
                trackingRepository: repositories.tracking,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: selectTabClosingRoute,
                onUnauthorized: unauthorized
            )
        case let .media(ref):
            MediaDetailView(
                ref: ref,
                mediaRepository: repositories.media,
                trackingRepository: repositories.tracking,
                diaryRepository: repositories.diary,
                listRepository: repositories.lists,
                peopleRepository: repositories.people,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: selectTabClosingRoute,
                onUnauthorized: unauthorized
            )
        case let .list(id, showsComments):
            ProfileListDetailView(
                listId: id,
                showsComments: showsComments,
                profileRepository: repositories.profile,
                listRepository: repositories.lists,
                peopleRepository: repositories.people,
                mediaRepository: repositories.media,
                trackingRepository: repositories.tracking,
                diaryRepository: repositories.diary,
                activityRepository: repositories.activity,
                currentUserId: currentUserId,
                selectedTab: selectedTab,
                onSelectTab: selectTabClosingRoute,
                onUnauthorized: unauthorized
            )
        case let .importRun(id):
            ImportRunRoutePage(
                runId: id,
                repository: repositories.imports,
                mediaRepository: repositories.media,
                onUnauthorized: unauthorized
            )
        }
    }
}

private struct ClosePageButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button(role: .close) {
            dismiss()
        }
    }
}

enum ProfileTabImage {
    static let fallback = UIImage(systemName: "person.crop.circle")!
        .withRenderingMode(.alwaysTemplate)

    static func avatar(from data: Data, scale: CGFloat) -> UIImage? {
        guard let source = UIImage(data: data),
              source.size.width > 0,
              source.size.height > 0 else { return nil }

        let size = CGSize(width: 30, height: 30)
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(scale, 1)
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).addClip()
            let ratio = max(size.width / source.size.width, size.height / source.size.height)
            let drawSize = CGSize(width: source.size.width * ratio, height: source.size.height * ratio)
            source.draw(in: CGRect(
                x: (size.width - drawSize.width) / 2,
                y: (size.height - drawSize.height) / 2,
                width: drawSize.width,
                height: drawSize.height
            ))
        }
        guard image.cgImage != nil else { return nil }
        return image.withRenderingMode(.alwaysOriginal)
    }
}

enum AppTab: Hashable {
    case home
    case search
    case library
    /// The AI chat, in Library's place when AI is on.
    case ai
    case diary
    case profile
}

struct TabBarImageConfigurator: UIViewControllerRepresentable {
    /// The center tab is the AI chat's.
    var showsAI = false

    func makeUIViewController(context: Context) -> ImageViewController {
        ImageViewController()
    }

    func updateUIViewController(_ controller: ImageViewController, context: Context) {
        controller.showsAI = showsAI
        DispatchQueue.main.async { [weak controller] in
            controller?.configureImages()
        }
    }

    final class ImageViewController: UIViewController {
        var showsAI = false

        func configureImages() {
            // SwiftUI must retain its delegate to update selection and load lazy tabs.
            guard let tabBarController else { return }
            NativeTabImages.configure(items: tabBarController.tabBar.items ?? [], showsAI: showsAI)
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            configureImages()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            configureImages()
        }
    }
}

enum NativeTabImages {
    // Supply both images together. UIKit owns the selector and image transitions.
    private static let pairs: [(image: UIImage?, selectedImage: UIImage?)] = [
        (UIImage(systemName: "house"), UIImage(systemName: "house.fill")),
        (UIImage(systemName: "magnifyingglass"), UIImage(named: "TabSearchFilled")?.withRenderingMode(.alwaysTemplate)),
        (UIImage(systemName: "books.vertical"), UIImage(systemName: "books.vertical.fill")),
    ]

    /// The AI tab's Spine vertebra: only its outline until selected, then the logo itself.
    /// The outline's arms are thicker than the logo's, so there is room for them to be hollow.
    private static let aiPair: (image: UIImage?, selectedImage: UIImage?) = (
        UIImage(named: "TabSpine")?.withRenderingMode(.alwaysTemplate),
        UIImage(named: "TabSpineFilled")?.withRenderingMode(.alwaysTemplate)
    )

    static func configure(items: [UITabBarItem], showsAI: Bool = false) {
        var shown = pairs
        if showsAI {
            shown[2] = aiPair
        }
        for (index, item) in items.enumerated() {
            if index < shown.count {
                let pair = shown[index]
                if item.image != pair.image {
                    item.image = pair.image
                }
                if item.selectedImage != pair.selectedImage {
                    item.selectedImage = pair.selectedImage
                }
            } else if item.selectedImage != item.image {
                // Diary keeps its shape; Profile keeps its original avatar rendering.
                item.selectedImage = item.image
            }
        }
    }
}

private struct LazyTab<Content: View>: View {
    let isSelected: Bool
    @ViewBuilder let content: () -> Content

    @State private var hasLoaded = false

    var body: some View {
        Group {
            if isLoaded {
                content()
            } else {
                Color.clear
            }
        }
        .onChange(of: isSelected, initial: true) {
            if isSelected {
                hasLoaded = true
            }
        }
    }

    private var isLoaded: Bool {
        isSelected || hasLoaded
    }
}

#Preview {
    AppShellView(session: AppSession(repositories: .live()))
}

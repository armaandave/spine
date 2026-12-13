import SwiftUI

/// Streaming Services settings: the user's streaming country and the services they use (ST-100 to ST-103). Every choice
/// saves on its own once the taps stop for a moment, and a failed save puts the choices back to what the server has.
@MainActor
@Observable
final class StreamingServicesViewModel {
    static let maxServices = 100
    /// The server's default country (ST-100), for a user who turned availability off and has no device region.
    static let defaultRegion = "US"

    private(set) var saved: StreamingPreferences?
    private(set) var regions: [StreamingRegion] = []
    /// The selected country's catalog, popular first.
    private(set) var catalog: [StreamingProvider] = []
    private(set) var selectedRegion: String?
    private(set) var selectedProviderIds: [Int] = []
    private(set) var isLoading = false
    private(set) var isLoadingRegions = false
    private(set) var isLoadingCatalog = false
    private(set) var isSaving = false
    /// The preferences could not be loaded, so there is nothing to edit.
    private(set) var loadErrorMessage: String?
    private(set) var regionsErrorMessage: String?
    private(set) var catalogErrorMessage: String?
    /// A failed save, or a choice over the limit.
    var errorMessage: String?

    /// The country `catalog` belongs to.
    private var catalogRegion: String?
    /// Every service seen so far, so selections missing from the current catalog can still be shown.
    private var knownProviders: [Int: StreamingProvider] = [:]
    private var catalogGeneration = 0
    /// The pause before the latest choices save. Each new choice starts it over.
    private var pendingSave: Task<Void, Never>?

    private let repository: StreamingRepository
    private let onUnauthorized: () -> Void
    private let deviceRegion: String?
    /// How long choices wait before they save, so quick taps go as one save.
    private let saveDelay: Duration

    init(
        repository: StreamingRepository,
        onUnauthorized: @escaping () -> Void,
        deviceRegion: String? = APIClient.regionHeaderValue(),
        saveDelay: Duration = .milliseconds(600)
    ) {
        self.repository = repository
        self.onUnauthorized = onUnauthorized
        self.deviceRegion = deviceRegion
        self.saveDelay = saveDelay
    }

    /// Loads what the screen still lacks. Leaving the screen (opening the country list) cancels its loads, so
    /// coming back finishes them.
    func loadIfNeeded() async {
        if saved == nil {
            guard !isLoading else { return }
            await load()
        } else if !isCatalogLoaded, !isLoadingCatalog {
            await loadCatalog()
        }
    }

    func load() async {
        isLoading = true
        loadErrorMessage = nil
        let preferences: StreamingPreferences
        do {
            preferences = try await repository.preferences()
        } catch {
            isLoading = false
            guard !(error is CancellationError) else { return }
            loadErrorMessage = error.localizedDescription
            handleUnauthorized(error)
            return
        }
        apply(preferences)
        isLoading = false

        async let regionsLoad: Void = loadRegions()
        async let catalogLoad: Void = loadCatalog()
        _ = await (regionsLoad, catalogLoad)
    }

    func loadRegionsIfNeeded() async {
        guard regions.isEmpty else { return }
        await loadRegions()
    }

    func loadRegions() async {
        guard !isLoadingRegions else { return }
        isLoadingRegions = true
        regionsErrorMessage = nil
        defer { isLoadingRegions = false }

        do {
            regions = try await repository.regions()
        } catch is CancellationError {
            return
        } catch {
            regionsErrorMessage = error.localizedDescription
            handleUnauthorized(error)
        }
    }

    /// Loads the selected country's catalog. A response for a country the user has since left is dropped.
    func loadCatalog() async {
        guard let region = selectedRegion else { return }
        catalogGeneration += 1
        let generation = catalogGeneration
        isLoadingCatalog = true
        catalogErrorMessage = nil

        do {
            let providers = try await repository.providers(region: region)
            guard generation == catalogGeneration else { return }
            catalog = providers
            catalogRegion = region
            remember(providers)
            // Saving accepts saved services this country doesn't list (ST-101) but rejects unsaved ones.
            let allowedIDs = Set(providers.map(\.id)).union(saved?.providerIds ?? [])
            selectedProviderIds.removeAll { !allowedIDs.contains($0) }
        } catch {
            guard generation == catalogGeneration else { return }
            if !(error is CancellationError) {
                catalogErrorMessage = error.localizedDescription
                handleUnauthorized(error)
            }
        }
        isLoadingCatalog = false
    }

    /// Changing country keeps the saved services (ST-101) and saves the new country. Unsaved picks it doesn't list are
    /// dropped when its catalog loads, before the save.
    func selectRegion(_ code: String) async {
        guard code != selectedRegion else { return }
        selectedRegion = code
        catalog = []
        catalogRegion = nil
        errorMessage = nil
        await loadCatalog()
        await save()
    }

    /// Chooses or un-chooses a service. It saves once the taps stop for a moment.
    func toggle(_ provider: StreamingProvider) {
        errorMessage = nil
        remember([provider])
        if let index = selectedProviderIds.firstIndex(of: provider.id) {
            selectedProviderIds.remove(at: index)
        } else if selectedProviderIds.count >= Self.maxServices {
            errorMessage = "You can choose up to \(Self.maxServices) services."
            return
        } else {
            selectedProviderIds.append(provider.id)
        }
        scheduleSave()
    }

    func isSelected(_ provider: StreamingProvider) -> Bool {
        selectedProviderIds.contains(provider.id)
    }

    /// Whether `catalog` is the selected country's.
    var isCatalogLoaded: Bool {
        catalogRegion != nil && catalogRegion == selectedRegion
    }

    var hasChanges: Bool {
        guard let saved else { return false }
        let savedRegion = saved.enabled ? saved.region : nil
        return selectedRegion != savedRegion || Set(selectedProviderIds) != Set(saved.providerIds)
    }

    var canSave: Bool {
        hasChanges && selectedRegion != nil
    }

    /// Saves the country and services now, then again if they changed while it was out, until the server has what's
    /// chosen. Each save tells the screens that show availability to reload. A failed save puts the choices back to
    /// what the server has and says why.
    @discardableResult
    func save() async -> Bool {
        pendingSave?.cancel()
        pendingSave = nil
        // The save that's out sends these choices too once it's back.
        guard !isSaving else { return false }
        isSaving = true
        defer { isSaving = false }

        var didSave = false
        // A choice made while a save is out waits out its own pause, then saves.
        while pendingSave == nil, canSave, let region = selectedRegion {
            let request = StreamingPreferencesUpdateRequest(region: region, providerIds: selectedProviderIds)
            do {
                let updated = try await repository.savePreferences(request)
                if request == currentRequest {
                    apply(updated)
                } else {
                    // Choices made while it was out stay, for the next save.
                    saved = updated
                    remember(updated.providers)
                }
                NotificationCenter.default.post(name: .streamingPreferencesDidChange, object: updated)
                didSave = true
            } catch is CancellationError {
                return didSave
            } catch {
                let fieldErrors = APIValidationMessages.fieldErrors(from: error)
                errorMessage = fieldErrors.isEmpty
                    ? error.localizedDescription
                    : fieldErrors.keys.sorted().compactMap { fieldErrors[$0] }.joined(separator: "\n")
                revertToSaved()
                handleUnauthorized(error)
                return false
            }
        }
        return didSave
    }

    /// Saves choices still waiting out their pause right away, as the screen goes. The save finishes without it.
    func saveNow() {
        guard pendingSave != nil else { return }
        Task { await save() }
    }

    /// The selected services: those in the country's catalog first, popular first, then any it doesn't list.
    var selectedProviders: [StreamingProvider] {
        let selected = Set(selectedProviderIds)
        let inCatalog = catalog.filter { selected.contains($0.id) }
        let inCatalogIDs = Set(inCatalog.map(\.id))
        return inCatalog + selectedProviderIds.filter { !inCatalogIDs.contains($0) }.map(provider(for:))
    }

    /// Selected services the country's catalog doesn't list. They stay selected so they can be removed (ST-101).
    /// Empty until the catalog for the selected country has loaded.
    var selectedProvidersMissingFromCatalog: [StreamingProvider] {
        guard isCatalogLoaded else { return [] }
        let catalogIDs = Set(catalog.map(\.id))
        return selectedProviderIds.filter { !catalogIDs.contains($0) }.map(provider(for:))
    }

    /// "Your services" for a search: the selected services whose names match, in `selectedProviders` order.
    func chosenServices(matching query: String) -> [StreamingProvider] {
        selectedProviders.filter { Self.name(of: $0, matches: query) }
    }

    /// "All services" for a search: the country's services you haven't chosen whose names match, popular first.
    func unchosenServices(matching query: String) -> [StreamingProvider] {
        let selected = Set(selectedProviderIds)
        return catalog.filter { !selected.contains($0.id) && Self.name(of: $0, matches: query) }
    }

    func regions(matching query: String) -> [StreamingRegion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return regions }
        return regions.filter {
            $0.name.localizedStandardContains(trimmed) || $0.code.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    var selectedRegionName: String {
        selectedRegion.map(regionName(for:)) ?? "Not set"
    }

    func regionName(for code: String) -> String {
        let savedName = saved?.region == code ? saved?.regionName : nil
        return StreamingRegion.displayName(code: code, serverName: regions.first { $0.code == code }?.name ?? savedName)
    }

    /// Saves once the choices have been still for `saveDelay`.
    private func scheduleSave() {
        pendingSave?.cancel()
        let delay = saveDelay
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            // Past the pause: a new choice now starts a new pause instead of cancelling this save.
            pendingSave = nil
            await save()
        }
    }

    /// After a failed save: the server's country and services again, and that country's catalog.
    private func revertToSaved() {
        pendingSave?.cancel()
        pendingSave = nil
        guard let saved else { return }
        let region = selectedRegion
        apply(saved)
        guard selectedRegion != region else { return }
        catalog = []
        catalogRegion = nil
        Task { await loadCatalog() }
    }

    /// What a save would send now.
    private var currentRequest: StreamingPreferencesUpdateRequest? {
        selectedRegion.map { StreamingPreferencesUpdateRequest(region: $0, providerIds: selectedProviderIds) }
    }

    private static func name(of provider: StreamingProvider, matches query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || provider.name.localizedStandardContains(trimmed)
    }

    private func apply(_ preferences: StreamingPreferences) {
        saved = preferences
        remember(preferences.providers)
        selectedProviderIds = preferences.providerIds
        let savedRegion = preferences.enabled ? preferences.region : nil
        selectedRegion = savedRegion ?? deviceRegion ?? Self.defaultRegion
    }

    private func provider(for id: Int) -> StreamingProvider {
        knownProviders[id] ?? StreamingProvider(providerId: id, name: "Service \(id)", logoUrl: nil, displayPriority: nil)
    }

    private func remember(_ providers: [StreamingProvider]) {
        for provider in providers {
            knownProviders[provider.id] = provider
        }
    }

    private func handleUnauthorized(_ error: Error) {
        if case APIError.unauthorized = error {
            onUnauthorized()
        }
    }
}

/// The Streaming Services row in Settings, summarizing the user's services ("Netflix, Hulu +2").
struct StreamingServicesSettingsLink: View {
    let repository: StreamingRepository
    let onUnauthorized: () -> Void
    @State private var summary: String?

    var body: some View {
        NavigationLink {
            StreamingServicesView(repository: repository, onUnauthorized: onUnauthorized)
        } label: {
            SettingsMenuRow(title: "Streaming Services", value: summary ?? "")
        }
        .task {
            guard summary == nil else { return }
            // Only a hint on the row: if this fails, the row keeps its generic detail.
            if let preferences = try? await repository.preferences() {
                summary = preferences.servicesSummary
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .streamingPreferencesDidChange)) { notification in
            if let preferences = notification.object as? StreamingPreferences {
                summary = preferences.servicesSummary
            }
        }
    }
}

/// Streaming Services on its own, as a sheet from a page that filters by your services. Choices save as they're made,
/// so it only needs a close button.
struct StreamingServicesSheet: View {
    @Environment(\.dismiss) private var dismiss

    let repository: StreamingRepository
    let onUnauthorized: () -> Void

    var body: some View {
        NavigationStack {
            StreamingServicesView(repository: repository, onUnauthorized: onUnauthorized)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .accessibilityLabel("Close")
                    }
                }
        }
        .preferredColorScheme(.dark)
        .tint(.white)
    }
}

/// Settings › Streaming Services: the country, then the services you chose, then every other service the country lists.
/// A tap chooses or un-chooses a service and moves it between the two groups; the choices save a moment after the last
/// tap, and a failed save puts them back with a "Couldn't save" alert. The search filters both groups.
struct StreamingServicesView: View {
    @State private var viewModel: StreamingServicesViewModel
    @State private var query = ""
    /// Taps on services, for their tick.
    @State private var taps = 0

    init(repository: StreamingRepository, onUnauthorized: @escaping () -> Void) {
        _viewModel = State(initialValue: StreamingServicesViewModel(
            repository: repository,
            onUnauthorized: onUnauthorized
        ))
    }

    var body: some View {
        SettingsPage(title: "Streaming Services") {
            content
        }
        // Pushed from the filter sheet a toolbar button opens, the page would take the toolbar's large symbols.
        .imageScale(.medium)
        .task {
            await viewModel.loadIfNeeded()
        }
        // Leaving right after a tap still saves it.
        .onDisappear {
            viewModel.saveNow()
        }
        .sensoryFeedback(.selection, trigger: taps)
        .sensoryFeedback(.error, trigger: viewModel.errorMessage) { _, message in message != nil }
        .alert("Couldn't save", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if let saved = viewModel.saved {
            country(isOn: saved.enabled)
            SettingsGroupGap()
            yourServices
            allServices

            JustWatchCredit()
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
        } else if let message = viewModel.loadErrorMessage, !viewModel.isLoading {
            ContentUnavailableView {
                Label("Could not load", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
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

    @ViewBuilder
    private func country(isOn: Bool) -> some View {
        SettingsMenuGroup {
            NavigationLink {
                StreamingCountryPickerView(viewModel: viewModel)
            } label: {
                SettingsMenuRow(title: "Country", value: viewModel.selectedRegionName, showsDivider: false)
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
        }
        SettingsFootnote(text: isOn
            ? "Where to Watch shows what's streaming on your services here. Your services are private."
            : "Where to Watch is off for your account. Choosing a service turns it on for this country.")
    }

    /// The services you chose. While searching, only those that match, and the group goes when none do.
    @ViewBuilder
    private var yourServices: some View {
        let chosen = viewModel.chosenServices(matching: query)
        if !chosen.isEmpty || !isSearching {
            SettingsMenuHeading(title: "Your services")
            StreamingListGroup {
                if chosen.isEmpty {
                    StreamingCalmLine(text: "None yet. Pick yours below.")
                } else {
                    let missing = Set(viewModel.selectedProvidersMissingFromCatalog.map(\.id))
                    ForEach(chosen) { provider in
                        serviceRow(
                            provider,
                            isChosen: true,
                            note: missing.contains(provider.id) ? "Not listed in \(viewModel.selectedRegionName)" : nil,
                            showsDivider: provider.id != chosen.last?.id
                        )
                        .transition(.asymmetric(insertion: .push(from: .bottom), removal: .opacity))
                    }
                }
            }
            SettingsGroupGap()
        }
    }

    /// The search, then the country's services you haven't chosen.
    @ViewBuilder
    private var allServices: some View {
        let unchosen = viewModel.isCatalogLoaded ? viewModel.unchosenServices(matching: query) : []
        let note = allServicesNote(unchosen: unchosen)

        SettingsMenuHeading(title: "All services")
        StreamingListGroup {
            StreamingSearchRow(
                prompt: "Search services",
                text: $query,
                glyphWidth: Self.logoSize,
                showsDivider: !viewModel.isCatalogLoaded || !unchosen.isEmpty || note != nil
            )

            if let message = viewModel.catalogErrorMessage, !viewModel.isCatalogLoaded {
                catalogError(message)
            } else if !viewModel.isCatalogLoaded {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else if let note {
                StreamingCalmLine(text: note)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(unchosen) { provider in
                        serviceRow(provider, isChosen: false, note: nil, showsDivider: provider.id != unchosen.last?.id)
                            .transition(.asymmetric(insertion: .push(from: .top), removal: .opacity))
                    }
                }
            }
        }
    }

    /// The grey line under the search when there are no services to list there and something needs saying.
    private func allServicesNote(unchosen: [StreamingProvider]) -> String? {
        guard viewModel.isCatalogLoaded, unchosen.isEmpty else { return nil }
        if isSearching {
            let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            return viewModel.chosenServices(matching: typed).isEmpty ? "No services match “\(typed)”." : nil
        }
        return viewModel.catalog.isEmpty ? "No services are listed for \(viewModel.selectedRegionName)." : nil
    }

    @ViewBuilder
    private func catalogError(_ message: String) -> some View {
        StreamingCalmLine(text: message)
            .settingsRowDivider(true)

        Button {
            Task { await viewModel.loadCatalog() }
        } label: {
            HStack(spacing: 12) {
                Text("Try Again")
                    .font(SettingsRowText.title)
                    .foregroundStyle(SettingsRowText.titleColor)
                Spacer(minLength: 12)
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.3))
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(ProfileMenuRowButtonStyle())
    }

    private static let logoSize: CGFloat = 30
    private static let logoSpacing: CGFloat = 12

    private func serviceRow(_ provider: StreamingProvider, isChosen: Bool, note: String?, showsDivider: Bool) -> some View {
        Button {
            taps += 1
            withAnimation(.snappy(duration: 0.3)) {
                viewModel.toggle(provider)
            }
        } label: {
            HStack(spacing: Self.logoSpacing) {
                StreamingProviderLogo(url: provider.logoUrl, name: provider.name, size: Self.logoSize)

                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.name)
                        .font(SettingsRowText.title)
                        .foregroundStyle(SettingsRowText.titleColor)
                        .lineLimit(2)
                    if let note {
                        Text(note)
                            .font(SettingsRowText.detail)
                            .foregroundStyle(SettingsRowText.detailColor)
                    }
                }

                Spacer(minLength: 12)

                if isChosen {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, .white)
                } else {
                    Image(systemName: "circle")
                        .font(.system(size: 20))
                        .foregroundStyle(.white.opacity(0.3))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
            // The hairline starts at the name, past the logo.
            .settingsRowDivider(showsDivider, leading: 16 + Self.logoSize + Self.logoSpacing)
        }
        .buttonStyle(ProfileMenuRowButtonStyle())
        .accessibilityLabel(note.map { "\(provider.name), \($0)" } ?? provider.name)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var isSearching: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )
    }
}

/// Settings › Streaming Services › Country: a search, then every country with a check on yours. A tap chooses the
/// country, saves it and goes back.
private struct StreamingCountryPickerView: View {
    @Environment(\.dismiss) private var dismiss
    let viewModel: StreamingServicesViewModel
    @State private var query = ""
    /// The country just tapped, for its tick.
    @State private var picked: String?

    var body: some View {
        SettingsPage(title: "Country") {
            content
        }
        .imageScale(.medium)
        .task {
            await viewModel.loadRegionsIfNeeded()
        }
        .sensoryFeedback(.selection, trigger: picked)
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.regions.isEmpty {
            if let message = viewModel.regionsErrorMessage, !viewModel.isLoadingRegions {
                ContentUnavailableView {
                    Label("Could not load", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Retry") {
                        Task { await viewModel.loadRegions() }
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 320)
            } else {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity, minHeight: 320)
            }
        } else {
            let regions = viewModel.regions(matching: query)
            StreamingListGroup {
                StreamingSearchRow(prompt: "Search countries", text: $query, showsDivider: true)

                if regions.isEmpty {
                    StreamingCalmLine(text: "No countries match “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”.")
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(regions) { region in
                            row(region, showsDivider: region.id != regions.last?.id)
                        }
                    }
                }
            }
        }
    }

    private func row(_ region: StreamingRegion, showsDivider: Bool) -> some View {
        let isSelected = region.code == viewModel.selectedRegion

        return Button {
            picked = region.code
            Task { await viewModel.selectRegion(region.code) }
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Text(region.name)
                    .font(SettingsRowText.title)
                    .foregroundStyle(SettingsRowText.titleColor)
                    .lineLimit(1)
                Spacer(minLength: 12)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
            .settingsRowDivider(showsDivider)
        }
        .buttonStyle(ProfileMenuRowButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A slim search line as a group's first row: the magnifier, the words, and a clear button once something's typed.
private struct StreamingSearchRow: View {
    let prompt: String
    @Binding var text: String
    /// The magnifier's column. The services page gives it the logos' width, so what you type lines up with the names.
    var glyphWidth: CGFloat = 20
    let showsDivider: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white.opacity(0.42))
                .frame(width: glyphWidth)
                .accessibilityHidden(true)

            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(.white.opacity(0.36)))
                .font(.system(size: 17))
                .foregroundStyle(.white.opacity(0.9))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.white.opacity(0.42))
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, text.isEmpty ? 16 : 8)
        .frame(height: 44)
        .settingsRowDivider(showsDivider)
    }
}

/// `SettingsMenuGroup` for a list that can run thousands of points (a country's services, the countries). Liquid Glass
/// draws nothing for a surface that tall, so the glass behind these rows is at most `glassHeight` and follows the part of
/// the group on screen, inside the group: its rounded ends show at the group's own top and bottom and are off screen in
/// between. A short list gets glass of its own size.
private struct StreamingListGroup<Content: View>: View {
    @ViewBuilder let content: Content

    /// Taller than the screen with room past both edges, and short enough for the glass to draw.
    nonisolated private static var glassHeight: CGFloat { 2000 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ProfileMenuRow.groupCornerRadius, style: .continuous)
        VStack(spacing: 0) {
            content
        }
        .clipShape(shape)
        .background {
            GeometryReader { group in
                let groupHeight = group.size.height
                Color.clear
                    .frame(height: min(groupHeight, Self.glassHeight))
                    .modifier(ProfileMenuGroupSurface(shape: shape))
                    // Read in the render pass, so scrolling moves the glass without laying anything out.
                    .visualEffect { glass, proxy in
                        glass.offset(y: Self.glassTop(proxy, groupHeight: groupHeight))
                    }
            }
        }
    }

    /// The glass's top in the group: centered on what the page shows, never past the group's ends.
    nonisolated private static func glassTop(_ proxy: GeometryProxy, groupHeight: CGFloat) -> CGFloat {
        let lowest = groupHeight - glassHeight
        guard lowest > 0, let visible = proxy.bounds(of: .scrollView(axis: .vertical)) else { return 0 }
        return min(max(visible.midY - glassHeight / 2, 0), lowest)
    }
}

/// One calm grey line in a group, where rows would be.
private struct StreamingCalmLine: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 16))
            .foregroundStyle(.white.opacity(0.5))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
    }
}

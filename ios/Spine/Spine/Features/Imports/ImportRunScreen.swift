import SwiftUI

/// One import: Importing while it runs (posters landing, the count rolling up), then the screen it finished on, with
/// what came in and the titles to check. Opened for the import this phone is running (`job`), or from History (`runId`).
struct ImportRunScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var detail: ImportRun?
    @State private var loadError: String?
    @State private var picking: ImportUnmatched?
    @State private var savingId: Int?
    @State private var resolveError: String?

    let source: ImportSourceKind
    /// The phone's own import for this source, when this screen follows it live.
    let job: (any ImportJob)?
    /// Goodreads asks about its own shelves before it uploads.
    let goodreads: GoodreadsImportCoordinator?
    let runId: Int?
    let repository: ImportRepository
    let mediaRepository: MediaRepository
    let onUnauthorized: () -> Void
    /// The source page reloads its History when a title is put on a film here.
    var onChange: () -> Void = {}

    var body: some View {
        ZStack {
            ImportPalette.page.ignoresSafeArea()
            content
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        // While the file uploads, leaving or letting the phone lock would stop it, so the screen stays and stays awake.
        // Goodreads' shelves have their own ✕ and Import.
        .navigationBarBackButtonHidden(holdsScreen)
        .interactiveDismissDisabled(holdsScreen)
        .onChange(of: isUploading, initial: true) { _, uploading in
            UIApplication.shared.isIdleTimerDisabled = uploading
        }
        .task(id: loadKey) { await load() }
        .sheet(item: $picking) { entry in
            ImportTitlePicker(
                source: source,
                entry: entry,
                mediaRepository: mediaRepository,
                onUnauthorized: onUnauthorized
            ) { title in
                Task { await resolve(entry, to: title) }
            }
        }
        .alert("Couldn't put it on that title", isPresented: resolveErrorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(resolveError ?? "")
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            // Seen: the source page goes back to its ways in, and History has this import.
            if case .succeeded = job?.jobState { job?.clearFinishedJob() }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch liveState {
        case let .uploading(progress):
            ImportingContent(
                source: source,
                matched: 0,
                total: nil,
                posters: [],
                status: "Uploading \(job?.lastFileName ?? "your file"). Keep Spine open until it's sent.",
                fraction: progress
            )
        case .sortingShelves:
            if let goodreads {
                GoodreadsShelvesView(coordinator: goodreads) {
                    goodreads.clearFinishedJob()
                    dismiss()
                }
            }
        case let .failed(message):
            failure(message)
        case .running, .none:
            if let run = shownRun {
                if run.isRunning {
                    ImportingContent(
                        source: source,
                        matched: run.matched,
                        total: run.total,
                        posters: run.posterURLs,
                        status: run.total == nil ? "Reading your file" : nil
                    )
                } else if run.hasFailed {
                    failure(run.message ?? "This import didn't finish.")
                } else {
                    done(run)
                }
            } else if case .running = liveState {
                // Uploaded, before the first check on it.
                ImportingContent(source: source, matched: 0, total: nil, posters: [], status: "Reading your file")
            } else if let loadError {
                ContentUnavailableView("Couldn't load this import", systemImage: "exclamationmark.triangle", description: Text(loadError))
            } else {
                ProgressView().tint(.white)
            }
        }
    }

    // MARK: Done

    private func done(_ run: ImportRun) -> some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                if !run.posters.isEmpty {
                    ImportPosterWall(posters: run.posterURLs)
                        .padding(.bottom, 22)
                }

                HStack(alignment: .bottom, spacing: 10) {
                    ImportBigNumber(value: run.matched)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(source.noun(run.matched)) came in")
                            .font(.system(size: 17, weight: .semibold))
                        Text(whenLine(run))
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .padding(.bottom, 14)
                }
                .padding(.horizontal, 14)
                .accessibilityElement(children: .combine)

                Rectangle()
                    .fill(.white.opacity(0.7))
                    .frame(height: 1)
                    .padding(.horizontal, 18)

                counts(run)
                    .padding(.horizontal, 18)
                    .padding(.top, 18)

                checks(run)
                    .padding(.horizontal, 18)
                    .padding(.top, 24)

                if let notes = run.notes, !notes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Notes")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.62))
                        ForEach(notes, id: \.self) { note in
                            Text(note)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.72))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 28)
                }
            }
            .padding(.bottom, 40)
        }
        .ignoresSafeArea(edges: .top)
    }

    private func counts(_ run: ImportRun) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .leading), count: 4), alignment: .leading, spacing: 14) {
            ForEach(source.countKinds, id: \.self) { kind in
                let value = kind.value(in: run.counts)
                VStack(alignment: .leading, spacing: 0) {
                    Text(value.formatted())
                        .font(HomePlastinate.Display.font(size: 22, weight: 800))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(value)))
                    Text(kind.label(value))
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(2)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .animation(.snappy, value: run.counts)
    }

    @ViewBuilder
    private func checks(_ run: ImportRun) -> some View {
        let entries = run.unmatched ?? []
        if entries.isEmpty {
            if run.unmatched != nil {
                Label(source.everyFoundWords, systemImage: "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.62))
            }
        } else {
            let left = entries.filter { $0.resolved == nil }.count
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("To check")
                        .font(.system(size: 17, weight: .semibold))
                    Spacer()
                    if left > 0 {
                        Text(left.formatted())
                            .font(.system(size: 17, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.62))
                            .contentTransition(.numericText(value: Double(left)))
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white.opacity(0.62))
                            .accessibilityLabel("All checked")
                    }
                }
                .padding(.bottom, 4)

                ForEach(entries) { entry in
                    ImportCheckRow(source: source, entry: entry, isSaving: savingId == entry.id) {
                        picking = entry
                    }
                }
            }
            .animation(.snappy, value: entries)
        }
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.white.opacity(0.7))
            Text("This import didn't finish")
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.62))
                .multilineTextAlignment(.center)
            if let job, case .failed = job.jobState {
                VStack(spacing: 10) {
                    Button {
                        job.retryLastImport()
                    } label: {
                        Text("Try Again")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Button("Done") {
                        job.clearFinishedJob()
                        dismiss()
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .buttonStyle(.glass)
                }
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: State

    private enum LiveState {
        case uploading(Double)
        case sortingShelves
        case failed(String)
        case running
    }

    /// The live import's own states that come before the server has a run to show.
    private var liveState: LiveState? {
        guard let job else { return nil }
        switch job.jobState {
        case let .uploading(progress): return .uploading(progress)
        case .sortingShelves: return .sortingShelves
        case let .failed(message): return .failed(message)
        case .processing: return .running
        case .idle, .succeeded: return nil
        }
    }

    /// The run to draw: the detail once it's loaded (it has the titles to check), else what the live import knows.
    private var shownRun: ImportRun? {
        if let detail, detail.isRunning == false || job == nil { return detail }
        return job?.run ?? detail
    }

    /// Changes when the details are worth loading again: the run is known, the live import finished, or the screen
    /// stopped following it (a History row of this phone's import, once it ends).
    private var loadKey: String {
        let id = runId ?? job?.run?.id
        let finished = job.map { if case .succeeded = $0.jobState { true } else { false } } ?? false
        return "\(id.map(String.init) ?? "-")|\(finished)|\(job != nil)"
    }

    private var isUploading: Bool {
        if case .uploading = liveState { return true }
        return false
    }

    private var holdsScreen: Bool {
        switch liveState {
        case .uploading, .sortingShelves: true
        default: false
        }
    }

    private var title: String {
        if case .sortingShelves = liveState { return "Your Shelves" }
        return source.name
    }

    private func whenLine(_ run: ImportRun) -> String {
        let day = (run.finishedDate ?? run.createdDate).map { ImportDates.dayLabel($0) } ?? ""
        guard let minutes = run.minutes else { return day }
        return "\(day) · \(minutes) \(minutes == 1 ? "minute" : "minutes")"
    }

    /// History opens an import by its id; the live one loads its details once it has finished. One still running
    /// without this phone following it checks back every few seconds. A check that doesn't get through is tried again,
    /// waiting longer each time, until the server answers.
    private func load() async {
        guard let id = runId ?? job?.run?.id else { return }
        if job != nil {
            guard case .succeeded = job?.jobState else { return }
        }
        var wait: Duration = .seconds(2)
        while !Task.isCancelled {
            do {
                let run = try await repository.importRun(id: id)
                detail = run
                loadError = nil
                guard run.isRunning, job == nil else { return }
                wait = .seconds(2)
            } catch is CancellationError {
                return
            } catch {
                if case APIError.unauthorized = error {
                    onUnauthorized()
                    return
                }
                if detail == nil { loadError = error.localizedDescription }
                if case APIError.httpStatus(404, _) = error { return }
                wait = min(wait * 2, .seconds(30))
            }
            try? await Task.sleep(for: wait)
        }
    }

    private func resolve(_ entry: ImportUnmatched, to title: MediaSummary) async {
        if entry.resolved?.ref.sameTitle(as: title.ref) == true { return }
        savingId = entry.id
        defer { savingId = nil }
        do {
            let response = try await repository.resolveUnmatched(id: entry.id, title: title)
            var updated = detail ?? response.run
            updated.matched = response.run.matched
            updated.toCheck = response.run.toCheck
            updated.counts = response.run.counts
            updated.unmatched = (detail?.unmatched ?? []).map { $0.id == response.unmatched.id ? response.unmatched : $0 }
            withAnimation(.snappy) { detail = updated }
            NotificationCenter.default.post(name: source.didImportNotification, object: nil)
            onChange()
        } catch is CancellationError {
            return
        } catch {
            if case APIError.unauthorized = error { onUnauthorized() }
            resolveError = error.localizedDescription
        }
    }

    private var resolveErrorBinding: Binding<Bool> {
        Binding(get: { resolveError != nil }, set: { if !$0 { resolveError = nil } })
    }
}

/// An import opened from the push that says it's done: its screen, once the import says which service it came from.
struct ImportRunRoutePage: View {
    @State private var source: ImportSourceKind?
    @State private var loadError: String?

    let runId: Int
    let repository: ImportRepository
    let mediaRepository: MediaRepository
    let onUnauthorized: () -> Void

    var body: some View {
        if let source {
            ImportRunScreen(
                source: source,
                job: nil,
                goodreads: nil,
                runId: runId,
                repository: repository,
                mediaRepository: mediaRepository,
                onUnauthorized: onUnauthorized
            )
        } else {
            ZStack {
                ImportPalette.page.ignoresSafeArea()
                if let loadError {
                    ContentUnavailableView("Couldn't load this import", systemImage: "exclamationmark.triangle", description: Text(loadError))
                } else {
                    ProgressView().tint(.white)
                }
            }
            .task {
                do {
                    let run = try await repository.importRun(id: runId)
                    guard let kind = ImportSourceKind(rawValue: run.source) else {
                        loadError = "This app doesn't know that import yet."
                        return
                    }
                    source = kind
                } catch is CancellationError {
                    return
                } catch {
                    if case APIError.unauthorized = error { onUnauthorized() }
                    loadError = error.localizedDescription
                }
            }
        }
    }
}

extension MediaRef {
    /// The same title, whichever page the ref came from (only some carry Spine's own item id).
    func sameTitle(as other: MediaRef) -> Bool {
        source == other.source && mediaType == other.mediaType && mediaId == other.mediaId
    }
}

/// Choose Film: Spine's own Search as a picker, already searching the exact title on the title's own tab. Picking a
/// film puts what the import file had on it there, and the sheet closes.
struct ImportTitlePicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mediaLensStore: MediaLensStore
    @State private var picked: MediaRef?

    let source: ImportSourceKind
    let entry: ImportUnmatched
    let mediaRepository: MediaRepository
    let onUnauthorized: () -> Void
    let onPick: (MediaSummary) -> Void

    init(
        source: ImportSourceKind,
        entry: ImportUnmatched,
        mediaRepository: MediaRepository,
        onUnauthorized: @escaping () -> Void,
        onPick: @escaping (MediaSummary) -> Void
    ) {
        self.source = source
        self.entry = entry
        self.mediaRepository = mediaRepository
        self.onUnauthorized = onUnauthorized
        self.onPick = onPick
        let store = MediaLensStore(defaults: UserDefaults(suiteName: "ImportTitlePicker") ?? .standard)
        store.setMediaType(entry.mediaType)
        _mediaLensStore = State(initialValue: store)
        _picked = State(initialValue: entry.resolved?.ref)
    }

    var body: some View {
        SearchViewContent(
            mediaRepository: mediaRepository,
            mediaLensStore: mediaLensStore,
            supportedMediaTypes: [entry.mediaType],
            title: source.chooseTitle,
            subtitle: subtitle,
            initialQuery: entry.title,
            showsSearchDismiss: false,
            onCancel: { dismiss() },
            isPicked: { item in picked.map { item.ref.sameTitle(as: $0) } ?? false },
            onUnauthorized: onUnauthorized,
            onSelect: { item in
                guard picked.map({ item.ref.sameTitle(as: $0) }) != true else {
                    dismiss()
                    return
                }
                picked = item.ref
                onPick(item)
                Task {
                    // Long enough to see the plus turn into a check.
                    try? await Task.sleep(for: .milliseconds(350))
                    dismiss()
                }
            }
        )
    }

    private var subtitle: String {
        let name = entry.year.map { "\(entry.title) (\($0))" } ?? entry.title
        return "\(name) on \(source.name)"
    }
}

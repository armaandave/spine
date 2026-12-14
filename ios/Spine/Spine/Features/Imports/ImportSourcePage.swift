import SwiftUI
import UniformTypeIdentifiers

/// A source's own page: what an import brings, Add new only or Replace (Replace shows what it would remove), the ways
/// in, and History: every import from this source, each opening the screen it finished on.
struct ImportSourcePage: View {
    @State private var mode: ImportMode = .new
    @State private var runs: [ImportRun]?
    @State private var preview: ImportReplacePreview?
    @State private var pendingWayIn: WayIn?
    @State private var isReplaceConfirmationPresented = false
    @State private var isFileImporterPresented = false
    @State private var isSignInSheetPresented = false
    @State private var isSignInFailurePresented = false
    @State private var downloadedExport: URL?
    @State private var didSignInFail = false
    @State private var showsImport = false
    @State private var openedRun: ImportRun?

    let source: ImportSourceKind
    let jobs: ImportJobs
    /// What Settings already knows about this source: its newest import, and imports from before History.
    let summary: ImportSourceSummary?
    let repository: ImportRepository
    let mediaRepository: MediaRepository
    let onUnauthorized: () -> Void
    /// Settings refreshes its row once an import here finishes.
    var onChange: () -> Void = {}

    private enum WayIn { case signIn, upload }

    private var job: any ImportJob { jobs.job(for: source) }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                top
                    .frame(height: 380)

                Picker("Import mode", selection: $mode.animation(.snappy)) {
                    Text("Add new only").tag(ImportMode.new)
                    Text("Replace").tag(ImportMode.overwrite)
                }
                .pickerStyle(.segmented)
                .disabled(job.jobState.isBusy)
                .padding(.horizontal, 18)
                .padding(.top, 14)

                ZStack(alignment: .topLeading) {
                    Text(source.addNewWords)
                        .foregroundStyle(.white.opacity(0.72))
                        .opacity(mode == .new ? 1 : 0)
                    Text(source.replaceWords)
                        .foregroundStyle(.white.opacity(0.86))
                        .opacity(mode == .overwrite ? 1 : 0)
                }
                .font(.system(size: 15))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
                .padding(.horizontal, 20)
                .padding(.top, 14)

                waysIn
                    .padding(.top, 18)

                history
                    .padding(.top, 40)
            }
            .padding(.bottom, 48)
        }
        .background(alignment: .top) { backdrop }
        .background(ImportPalette.page.ignoresSafeArea())
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { Task { await refresh() } }
        .task(id: mode) {
            guard mode == .overwrite, preview == nil else { return }
            await loadPreview()
        }
        .onChange(of: job.jobState) { _, state in
            switch state {
            case .succeeded, .failed, .idle:
                Task { await refresh() }
                onChange()
            case .uploading, .sortingShelves, .processing:
                break
            }
        }
        .confirmationDialog(source.replaceConfirmation, isPresented: $isReplaceConfirmationPresented, titleVisibility: .visible) {
            Button("Replace", role: .destructive) { open(pendingWayIn) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $isSignInSheetPresented, onDismiss: finishSignIn) {
            LetterboxdSignInSheet(
                onExport: { fileURL in
                    downloadedExport = fileURL
                    isSignInSheetPresented = false
                },
                onFailure: {
                    didSignInFail = true
                    isSignInSheetPresented = false
                }
            )
        }
        .alert("Couldn't get your data", isPresented: $isSignInFailurePresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Letterboxd didn't send your data. Try again, or export it yourself and upload the ZIP file.")
        }
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: source.fileTypes,
            allowsMultipleSelection: false,
            onCompletion: handleFile
        )
        .navigationDestination(isPresented: $showsImport) {
            runScreen(runId: nil, live: true)
        }
        .navigationDestination(item: $openedRun) { run in
            runScreen(runId: run.id, live: isLive(run))
        }
    }

    // MARK: Top

    /// Add new only: the source and what it brings. Replace: its titles come into focus, what Replace removes dims and
    /// what was logged in Spine stays lit, with how many it removes.
    private var top: some View {
        let wall = mode == .overwrite ? replaceWall : nil
        return ZStack(alignment: .bottom) {
            if let wall {
                wall
                    .transition(.opacity)
            } else {
                VStack(spacing: 0) {
                    SettingsImportLogo(source: source.name, size: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.45), radius: 16, y: 12)
                    Text(source.headline)
                        .font(HomePlastinate.Display.font(size: 30))
                        .tracking(-0.6)
                        .multilineTextAlignment(.center)
                        .padding(.top, 18)
                    Text(source.brings)
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                        .padding(.top, 10)
                }
                .padding(.horizontal, 32)
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .offset(y: -10)))
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var replaceWall: AnyView? {
        // Nothing to remove: Replace brings the file in as Add new only would, so the page stays as it is.
        guard let preview, preview.scope != "file", let titles = preview.titles, titles > 0, !preview.posters.isEmpty else {
            return nil
        }
        let noun = source.noun(titles)
        let what = preview.scope == "all" ? "\(noun) in your library" : "\(noun) from your \(source.name) imports"
        let keeps = preview.scope == "all" ? "Every one goes, then the file comes in" : "What you logged in Spine stays"
        return AnyView(
            VStack(alignment: .leading, spacing: 16) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1.25), count: 5), spacing: 1.25) {
                    ForEach(Array(preview.posters.prefix(15).enumerated()), id: \.offset) { _, poster in
                        Color.clear
                            .aspectRatio(2 / 3, contentMode: .fit)
                            .overlay {
                                SpineAsyncImage(url: URL(string: poster.url), thumbnailSize: CGSize(width: 170, height: 255)) { phase in
                                    if case let .success(image) = phase {
                                        image.resizable().scaledToFill()
                                    } else {
                                        Color.white.opacity(0.06)
                                    }
                                }
                            }
                            .clipped()
                        .brightness(poster.removed ? -0.62 : 0)
                        .saturation(poster.removed ? 0.35 : 1)
                        .overlay { Rectangle().strokeBorder(.white.opacity(poster.removed ? 0 : 0.55), lineWidth: 1) }
                    }
                }
                .frame(maxHeight: 300, alignment: .bottom)
                .clipped()
                .accessibilityHidden(true)

                HStack(spacing: 14) {
                    Text(titles.formatted())
                        .font(HomePlastinate.Display.font(size: 64))
                        .monospacedDigit()
                        .tracking(-2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(what)
                            .font(.system(size: 17, weight: .semibold))
                        Text(keeps)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.62))
                    }
                }
                .padding(.horizontal, 18)
                .accessibilityElement(children: .combine)
            }
        )
    }

    // MARK: Ways in

    @ViewBuilder
    private var waysIn: some View {
        if job.jobState.isBusy {
            Button {
                showsImport = true
            } label: {
                HStack(spacing: 12) {
                    ProgressView().tint(.white)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Importing")
                            .font(.system(size: 17, weight: .semibold))
                        Text(busyLine)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.3))
                }
                .padding(.horizontal, 16)
                .frame(height: 64)
                .contentShape(Rectangle())
            }
            .buttonStyle(ProfileMenuRowButtonStyle())
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .modifier(ProfileMenuGroupSurface(shape: RoundedRectangle(cornerRadius: 22, style: .continuous)))
            .padding(.horizontal, 18)
        } else {
            VStack(spacing: 12) {
                Group {
                    if source.fetchesData {
                        primaryButton("Sign in to \(source.name)", systemImage: "person.crop.circle") { begin(.signIn) }
                        Button { begin(.upload) } label: {
                            Label("Upload the \(source.fileWord)", systemImage: "square.and.arrow.up")
                                .font(.system(size: 17, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.glass)
                    } else {
                        primaryButton("Upload the \(source.fileWord)", systemImage: "square.and.arrow.up") { begin(.upload) }
                    }
                }
                .disabled(otherImport != nil)
                .opacity(otherImport != nil ? 0.4 : 1)

                Text(otherImport.map { "Your \($0.name) import is still going. This one can start once it's done." } ?? source.how)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.58))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)

                Link(destination: source.linkURL) {
                    Label {
                        Text(source.linkTitle)
                    } icon: {
                        Image(systemName: "arrow.up.right")
                    }
                    .labelStyle(TrailingIconLabelStyle())
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .frame(minHeight: 32)
                }
            }
            .padding(.horizontal, 18)
        }
    }

    private func primaryButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(.white, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    /// Imports go one at a time: another source's import still going holds this one's ways in until it's done.
    private var otherImport: ImportSourceKind? {
        ImportSourceKind.allCases.first { $0 != source && jobs.job(for: $0).jobState.isBusy }
    }

    private var busyLine: String {
        switch job.jobState {
        case .uploading: return "Uploading your file"
        case .sortingShelves: return "Your shelves are waiting"
        default:
            guard let run = job.run, let total = run.total, total > 0 else { return "Reading your file" }
            return "\(run.matched.formatted()) of \(total.formatted()) \(source.noun(total))"
        }
    }

    // MARK: History

    @ViewBuilder
    private var history: some View {
        let rows = runs ?? summary?.lastRun.map { [$0] } ?? []
        let earlier = rows.isEmpty ? summary?.earlier : nil
        if !rows.isEmpty || earlier != nil {
            VStack(alignment: .leading, spacing: 8) {
                Text("History")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.horizontal, 2)

                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, run in
                        Button {
                            openedRun = run
                        } label: {
                            historyRow(day: day(run), info: info(run), showsChevron: true, showsDivider: index < rows.count - 1)
                        }
                        .buttonStyle(ProfileMenuRowButtonStyle())
                    }
                    if let earlier {
                        historyRow(
                            day: earlier.date.flatMap(ImportDates.date(from:)).map { "Before \(ImportDates.dayLabel($0))" } ?? "Earlier imports",
                            info: "\(earlier.titles.formatted()) \(source.noun(earlier.titles))",
                            showsChevron: false,
                            showsDivider: false
                        )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .modifier(ProfileMenuGroupSurface(shape: RoundedRectangle(cornerRadius: 24, style: .continuous)))
            }
            .padding(.horizontal, 18)
        }
    }

    private func historyRow(day: String, info: String, showsChevron: Bool, showsDivider: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(day)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                Text(info)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.3))
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 64)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle().fill(.white.opacity(0.12)).frame(height: 0.5).padding(.leading, 16)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func day(_ run: ImportRun) -> String {
        (run.finishedDate ?? run.createdDate).map { ImportDates.dayLabel($0) } ?? "Import"
    }

    private func info(_ run: ImportRun) -> String {
        if run.isRunning {
            guard let total = run.total, total > 0 else { return "Importing" }
            return "Importing · \(run.matched.formatted()) of \(total.formatted())"
        }
        if run.hasFailed { return "Didn't finish" }
        let found = "\(run.matched.formatted()) \(source.noun(run.matched))"
        return run.toCheck > 0 ? "\(found) · \(run.toCheck.formatted()) to check" : found
    }

    // MARK: Backdrop

    /// The source's titles, blurred, behind the top of the page.
    private var backdrop: some View {
        let urls = backdropPosters
        return ZStack(alignment: .top) {
            if urls.isEmpty {
                SettingsImportLogo(source: source.name, size: 220)
                    .blur(radius: 60)
                    .saturation(1.5)
                    .opacity(0.35)
                    .offset(y: 40)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 4), spacing: 0) {
                    ForEach(Array(urls.prefix(24).enumerated()), id: \.offset) { _, url in
                        Color.clear
                            .aspectRatio(2 / 3, contentMode: .fit)
                            .overlay {
                                SpineAsyncImage(url: url, thumbnailSize: CGSize(width: 120, height: 180)) { phase in
                                    if case let .success(image) = phase {
                                        image.resizable().scaledToFill()
                                    } else {
                                        Color.clear
                                    }
                                }
                            }
                            .clipped()
                    }
                }
                .padding(-24)
                .blur(radius: 14)
                .saturation(1.35)
                .opacity(0.36)
            }
            LinearGradient(
                stops: [
                    .init(color: ImportPalette.page.opacity(0.16), location: 0),
                    .init(color: ImportPalette.page.opacity(0.4), location: 0.3),
                    .init(color: ImportPalette.page.opacity(0.8), location: 0.56),
                    .init(color: ImportPalette.page.opacity(0.9), location: 0.8),
                    .init(color: ImportPalette.page, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .frame(height: 880, alignment: .top)
        .clipped()
        .ignoresSafeArea(edges: .top)
        .accessibilityHidden(true)
    }

    private var backdropPosters: [URL] {
        let candidates: [[String]] = [
            runs?.first(where: { !$0.posters.isEmpty })?.posters ?? [],
            summary?.lastRun?.posters ?? [],
            summary?.earlier?.posters ?? [],
            preview?.posters.map(\.url) ?? [],
        ]
        return (candidates.first { !$0.isEmpty } ?? []).compactMap(URL.init(string:))
    }

    // MARK: Actions

    private func runScreen(runId: Int?, live: Bool) -> some View {
        ImportRunScreen(
            source: source,
            job: live ? job : nil,
            goodreads: source == .goodreads ? jobs.goodreads : nil,
            runId: runId,
            repository: repository,
            mediaRepository: mediaRepository,
            onUnauthorized: onUnauthorized,
            onChange: {
                Task { await loadHistory() }
                onChange()
            }
        )
    }

    /// A History row for the import this phone is running follows it live.
    private func isLive(_ run: ImportRun) -> Bool {
        run.isRunning && job.run?.id == run.id && job.jobState.isBusy
    }

    private func begin(_ wayIn: WayIn) {
        guard otherImport == nil else { return }
        pendingWayIn = wayIn
        if mode == .overwrite {
            isReplaceConfirmationPresented = true
        } else {
            open(wayIn)
        }
    }

    private func open(_ wayIn: WayIn?) {
        switch wayIn {
        case .signIn: isSignInSheetPresented = true
        case .upload: isFileImporterPresented = true
        case nil: break
        }
    }

    private func finishSignIn() {
        if let downloadedExport {
            self.downloadedExport = nil
            job.startImport(fileURL: downloadedExport, mode: mode)
            showsImport = true
        } else if didSignInFail {
            didSignInFail = false
            isSignInFailurePresented = true
        }
    }

    private func handleFile(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }
            job.startImport(fileURL: url, mode: mode)
            showsImport = true
        case let .failure(error):
            job.failBeforeUpload(message: error.localizedDescription)
            showsImport = true
        }
    }

    /// History, and the Replace count if it was shown: an import here changes what Replace would remove.
    private func refresh() async {
        await loadHistory()
        if preview != nil { await loadPreview() }
    }

    private func loadPreview() async {
        if let fresh = try? await repository.replacePreview(source: source.key) {
            preview = fresh
        }
    }

    private func loadHistory() async {
        do {
            runs = try await repository.importRuns(source: source.key)
        } catch is CancellationError {
            return
        } catch {
            if case APIError.unauthorized = error { onUnauthorized() }
        }
    }
}

/// Text first, then its icon: "Open Letterboxd Data Settings ↗".
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.title
            configuration.icon.imageScale(.small)
        }
    }
}

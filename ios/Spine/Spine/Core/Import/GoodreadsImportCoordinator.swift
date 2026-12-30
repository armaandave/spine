import Foundation

enum GoodreadsImportJobPhase: Equatable {
    case idle
    case uploading(fileName: String, progress: Double)
    /// Waiting for them to say what the books on their own shelves are.
    case sortingShelves
    case processing(taskId: String, statusLabel: String, startedAt: Date)
    case succeeded(message: String)
    case failed(message: String)
}

extension Notification.Name {
    static let goodreadsImportDidSucceed = Notification.Name("goodreadsImportDidSucceed")
}

@MainActor
@Observable
final class GoodreadsImportCoordinator {
    var phase: GoodreadsImportJobPhase = .idle
    var uploadFileSize: Int64?
    var lastFileName: String?
    var isCheckingStatus = false
    /// The server's record of the import on screen: how far it has got, then what came in.
    var run: ImportRun?
    /// The file's own shelves, each with our guess until they change it.
    var shelves: [GoodreadsShelf] = []
    /// What to check after the finished import, such as a book it couldn't find, a line each.
    private(set) var problems: [String] = []

    @ObservationIgnored var onUnauthorized: (() -> Void)?
    /// Consulted before a running import is resumed. The session says no until a request has got through, because
    /// there's no point polling a server the app can't reach yet. nil means always.
    @ObservationIgnored var canResume: (() -> Bool)?

    @ObservationIgnored private let importRepository: ImportRepository
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let uploadKey: ImportUploadKey
    @ObservationIgnored private let pollInterval: Duration
    @ObservationIgnored private let timeout: TimeInterval
    @ObservationIgnored private var uploadTask: Task<Void, Never>?
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var lastFileURL: URL?
    @ObservationIgnored private var lastMode: ImportMode = .new
    /// The file whose shelves they sorted, kept until it has imported so that a retry doesn't ask again.
    @ObservationIgnored private var sortedFile: (data: Data, name: String, size: Int64?)?

    init(
        importRepository: ImportRepository,
        defaults: UserDefaults = .standard,
        pollInterval: Duration = .seconds(2),
        timeout: TimeInterval = 30 * 60
    ) {
        self.importRepository = importRepository
        self.defaults = defaults
        uploadKey = ImportUploadKey(source: "goodreads", defaults: defaults)
        self.pollInterval = pollInterval
        self.timeout = timeout
    }

    var isUploadBlockingDismiss: Bool {
        if case .uploading = phase { return true }
        return false
    }

    var hasProcessingJob: Bool {
        if case .processing = phase { return true }
        return false
    }

    var canCheckStatus: Bool {
        persistedJob != nil || currentProcessingJob != nil
    }

    func startImport(fileURL: URL, mode: ImportMode) {
        run = nil
        uploadTask?.cancel()
        pollingTask?.cancel()
        clearPersistedJob() // this import replaces any earlier one
        clearShelves()
        lastFileURL = fileURL
        lastMode = mode
        uploadTask = Task { [weak self] in
            await self?.runImport(fileURL: fileURL, mode: mode)
        }
    }

    /// Imports the file with each shelf's books as they're set now.
    func importSortedShelves() {
        guard let sortedFile else { return }
        run = nil
        uploadTask?.cancel()
        pollingTask?.cancel()
        pollingTask = nil
        clearPersistedJob() // a retry replaces the import that failed or timed out
        phase = .uploading(fileName: sortedFile.name, progress: 0)
        let statuses = Dictionary(shelves.map { ($0.name, $0.status) }, uniquingKeysWith: { first, _ in first })
        uploadTask = Task { [weak self, lastMode] in
            await self?.reportingFailure {
                try await self?.upload(sortedFile, mode: lastMode, shelfStatuses: statuses)
            }
        }
    }

    func retryLastImport() {
        if sortedFile != nil {
            importSortedShelves()
            return
        }
        guard let lastFileURL else { return }
        startImport(fileURL: lastFileURL, mode: lastMode)
    }

    func cancelUploadFailure() {
        ImportLiveActivity.drop(source: .goodreads)
        run = nil
        uploadTask?.cancel()
        pollingTask?.cancel()
        pollingTask = nil
        clearPersistedJob()
        uploadKey.forget()
        clearShelves()
        uploadFileSize = nil
        phase = .idle
    }

    func resumeIfNeeded() {
        guard canResume?() ?? true else { return }
        if case let .processing(taskId, _, startedAt) = phase, pollingTask == nil {
            startPolling(taskId: taskId, startedAt: startedAt)
            return
        }

        guard let job = persistedJob else { return }
        guard !hasProcessingJob else { return }

        // However long it has been, only the server knows how the import went. `poll` asks it first, and
        // a failure already on screen stays there until it answers.
        let isShowingFailure = if case .failed = phase { true } else { false }
        if !isShowingFailure {
            phase = .processing(taskId: job.taskId, statusLabel: Self.statusLabel(for: "PENDING"), startedAt: job.startedAt)
        }
        startPolling(taskId: job.taskId, startedAt: job.startedAt)
    }

    func checkStatusOnce() {
        guard let job = persistedJob ?? currentProcessingJob else { return }
        Task {
            isCheckingStatus = true
            defer { isCheckingStatus = false }
            do {
                let task = try await importRepository.importTaskStatus(taskId: job.taskId)
                handle(task: task, taskId: job.taskId, startedAt: job.startedAt)
            } catch is CancellationError {
                // Not a failure of the import: the request was cancelled, or belonged to a session that has ended.
                return
            } catch {
                if Self.isUnknownJob(error) {
                    forgetUnknownJob()
                    return
                }
                if case APIError.unauthorized = error {
                    phase = .failed(message: error.localizedDescription)
                    onUnauthorized?()
                    return
                }
                // A running poll keeps asking, so one check that didn't work doesn't end the import.
                if pollingTask == nil {
                    phase = .failed(message: error.localizedDescription)
                }
            }
        }
    }

    func clearFinishedJob() {
        ImportLiveActivity.drop(source: .goodreads)
        run = nil
        pollingTask?.cancel()
        uploadTask?.cancel()
        clearPersistedJob()
        uploadKey.forget()
        clearShelves()
        uploadFileSize = nil
        lastFileName = nil
        phase = .idle
    }

    private func runImport(fileURL: URL, mode: ImportMode) async {
        guard fileURL.pathExtension.lowercased() == "csv" else {
            phase = .failed(message: "Please upload the .csv export from Goodreads, not a ZIP file.")
            return
        }

        await reportingFailure {
            let file = try await Self.readFile(fileURL)
            lastFileName = file.name
            uploadFileSize = file.size
            phase = .uploading(fileName: file.name, progress: 0)

            let shelves = try await importRepository.goodreadsShelves(fileData: file.data, fileName: file.name)
            try Task.checkCancellation()
            guard shelves.isEmpty else {
                self.shelves = shelves
                sortedFile = file
                phase = .sortingShelves
                return
            }
            try await upload(file, mode: mode, shelfStatuses: [:])
        }
    }

    private func upload(
        _ file: (data: Data, name: String, size: Int64?),
        mode: ImportMode,
        shelfStatuses: [String: String]
    ) async throws {
        let response = try await importRepository.queueGoodreadsImport(
            fileData: file.data,
            fileName: file.name,
            mode: mode,
            shelfStatuses: shelfStatuses,
            uploadId: uploadKey.id(fileData: file.data, mode: mode, answers: shelfStatuses),
            progressHandler: { [weak self] progress in
                guard let self else { return }
                self.phase = .uploading(fileName: file.name, progress: progress)
            }
        )

        let startedAt = Date()
        persist(taskId: response.taskId, mode: mode, startedAt: startedAt)
        phase = .processing(taskId: response.taskId, statusLabel: Self.statusLabel(for: response.status), startedAt: startedAt)
        ImportLiveActivity.started(source: .goodreads, taskId: response.taskId, repository: importRepository)
        startPolling(taskId: response.taskId, startedAt: startedAt)
    }

    private func reportingFailure(_ work: () async throws -> Void) async {
        do {
            try await work()
        } catch is CancellationError {
            // Whoever cancelled the upload (a restarted import, `cancelUploadFailure`, `clearFinishedJob`) has
            // already put the phase where it wants it; a cancellation isn't an import that failed.
            return
        } catch {
            phase = .failed(message: error.localizedDescription)
            if case APIError.unauthorized = error {
                onUnauthorized?()
            }
        }
    }

    private func startPolling(taskId: String, startedAt: Date) {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            await self?.poll(taskId: taskId, startedAt: startedAt)
        }
    }

    private func poll(taskId: String, startedAt: Date) async {
        while !Task.isCancelled {
            do {
                let task = try await importRepository.importTaskStatus(taskId: taskId)
                if handle(task: task, taskId: taskId, startedAt: startedAt) {
                    pollingTask = nil
                    return
                }
            } catch is CancellationError {
                // Cancelled by `clearFinishedJob` or a newer poll: the phase and `pollingTask` are theirs now.
                return
            } catch {
                if case APIError.unauthorized = error {
                    phase = .failed(message: error.localizedDescription)
                    pollingTask = nil
                    onUnauthorized?()
                    return
                }
                if Self.isUnknownJob(error) {
                    forgetUnknownJob()
                    return
                }
                // A status check that didn't work says nothing about the import, which keeps running on the server.
            }

            if Date().timeIntervalSince(startedAt) >= timeout {
                ImportLiveActivity.drop(source: .goodreads, unlessPushed: true)
                phase = .failed(message: Self.timeoutMessage)
                pollingTask = nil
                return
            }

            do {
                try await Task.sleep(for: pollInterval)
            } catch {
                return
            }
        }
    }

    @discardableResult
    private func handle(task: ImportTaskStatus, taskId: String, startedAt: Date) -> Bool {
        if let latest = task.run { run = latest }
        // The server's record says when an import stopped on the way (its worker restarted), whatever the task says.
        var status = task.status.uppercased()
        if status != "SUCCESS", status != "FAILURE", task.run?.hasFailed == true { status = "FAILURE" }
        switch status {
        case "SUCCESS":
            ImportLiveActivity.finish(taskId: taskId, run: run, failed: false)
            clearPersistedJob()
            uploadKey.forget()
            clearShelves()
            problems = task.problems ?? []
            phase = .succeeded(message: (task.summary ?? task.result)?.trimmedNonEmpty ?? "Goodreads import complete.")
            NotificationCenter.default.post(
                name: .goodreadsImportDidSucceed,
                object: self,
                userInfo: ["taskId": taskId],
            )
            return true
        case "FAILURE":
            ImportLiveActivity.finish(taskId: taskId, run: run, failed: true)
            clearPersistedJob()
            uploadKey.forget()
            phase = .failed(message: task.result?.trimmedNonEmpty ?? run?.message?.trimmedNonEmpty ?? "Goodreads import failed.")
            return true
        default:
            ImportLiveActivity.update(taskId: taskId, run: run)
            if Date().timeIntervalSince(startedAt) >= timeout {
                ImportLiveActivity.drop(source: .goodreads, unlessPushed: true)
                phase = .failed(message: Self.timeoutMessage)
            } else {
                phase = .processing(taskId: taskId, statusLabel: Self.statusLabel(for: task.status), startedAt: startedAt)
            }
            return false
        }
    }

    private static func statusLabel(for status: String) -> String {
        switch status.uppercased() {
        case "PENDING", "QUEUED":
            "Queued..."
        case "STARTED":
            "Importing books and diary entries..."
        case "SUCCESS":
            "Import complete."
        case "FAILURE":
            "Import failed."
        default:
            "Import status: \(status)"
        }
    }

    private static let timeoutMessage = "Import is taking longer than expected. Check back later - it may still complete on the server."
    private static let unknownJobMessage = "We can't find this import anymore. If your diary doesn't show it, try again."

    /// The server records every import when it's queued and keeps the record for a week, so a 404 is a definite
    /// answer: asking again won't help, and it doesn't mean the import failed.
    private static func isUnknownJob(_ error: Error) -> Bool {
        if case APIError.httpStatus(404, _) = error {
            return true
        }
        return false
    }

    private func forgetUnknownJob() {
        ImportLiveActivity.drop(source: .goodreads)
        pollingTask?.cancel()
        pollingTask = nil
        clearPersistedJob()
        uploadKey.forget()
        phase = .failed(message: Self.unknownJobMessage)
    }

    private nonisolated static func readFile(_ url: URL) async throws -> (data: Data, name: String, size: Int64?) {
        try await Task.detached(priority: .userInitiated) {
            let didStartAccessing = url.startAccessingSecurityScopedResource()
            defer {
                if didStartAccessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let trimmedFileName = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            let fileName = trimmedFileName.isEmpty ? "goodreads_library_export.csv" : trimmedFileName
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            return (try Data(contentsOf: url), fileName, values?.fileSize.map(Int64.init))
        }.value
    }

    private var currentProcessingJob: PersistedJob? {
        if case let .processing(taskId, _, startedAt) = phase {
            return PersistedJob(taskId: taskId, mode: lastMode, startedAt: startedAt)
        }
        return nil
    }

    private var persistedJob: PersistedJob? {
        guard let taskId = defaults.string(forKey: Keys.taskId),
              let modeRaw = defaults.string(forKey: Keys.mode),
              let mode = ImportMode(rawValue: modeRaw)
        else { return nil }
        let startedAt = Date(timeIntervalSince1970: defaults.double(forKey: Keys.startedAt))
        return PersistedJob(taskId: taskId, mode: mode, startedAt: startedAt)
    }

    private func persist(taskId: String, mode: ImportMode, startedAt: Date) {
        defaults.set(taskId, forKey: Keys.taskId)
        defaults.set(mode.rawValue, forKey: Keys.mode)
        defaults.set(startedAt.timeIntervalSince1970, forKey: Keys.startedAt)
    }

    private func clearPersistedJob() {
        defaults.removeObject(forKey: Keys.taskId)
        defaults.removeObject(forKey: Keys.mode)
        defaults.removeObject(forKey: Keys.startedAt)
    }

    private func clearShelves() {
        shelves = []
        sortedFile = nil
        problems = []
    }

    private struct PersistedJob {
        let taskId: String
        let mode: ImportMode
        let startedAt: Date
    }

    private enum Keys {
        static let taskId = "goodreadsImport.taskId"
        static let mode = "goodreadsImport.mode"
        static let startedAt = "goodreadsImport.startedAt"
    }
}

private extension String {
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

import SwiftUI

/// Picks the copy of a book you hold: an edition, a page count you type, or one found by scanning
/// (docs/book-editions-contract.md).
@MainActor
@Observable
final class BookEditionViewModel {
    /// A scanned copy still missing its page count, kept while you type it.
    enum Draft: Equatable {
        case edition(BookEdition)
        /// Nobody lists this ISBN.
        case isbn(String)
    }

    enum Lookup: Equatable {
        case none
        case looking
        case failed(isbn: String, message: String)
        case otherBook(edition: BookEdition, book: BookScanResult.Book)
    }

    private(set) var current: BookEditionState
    private(set) var editions: [BookEdition] = []
    private(set) var isLoading = true
    private(set) var loadError: String?
    private(set) var saveError: String?
    private(set) var isSaving = false
    /// The edition being saved, so its row can say so.
    private(set) var savingID: String?
    private(set) var draft: Draft?
    private(set) var lookup = Lookup.none
    var pagesText: String

    private let ref: MediaRef
    private let mediaRepository: MediaRepository
    private let onUnauthorized: () -> Void
    private let onSaved: (BookEditionState) -> Void

    init(
        ref: MediaRef,
        current: BookEditionState,
        mediaRepository: MediaRepository,
        onUnauthorized: @escaping () -> Void,
        onSaved: @escaping (BookEditionState) -> Void
    ) {
        self.ref = ref
        self.current = current
        self.mediaRepository = mediaRepository
        self.onUnauthorized = onUnauthorized
        self.onSaved = onSaved
        pagesText = current.customPages.map(String.init) ?? ""
    }

    func load() async {
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            let list = try await mediaRepository.bookEditions(ref: ref)
            editions = list.editions
        } catch {
            loadError = message(for: error)
        }
    }

    // MARK: Pages

    /// The length that stands with none typed.
    var listedPages: Int? {
        switch draft {
        case let .edition(edition): edition.pages
        case .isbn: nil
        case nil: current.editionPages ?? current.defaultPages
        }
    }

    /// The length typed, or nil for none, or for the one that stands anyway.
    private var customPages: Int? {
        let pages = Int(pagesText)
        return pages == listedPages ? nil : pages
    }

    var canSavePages: Bool {
        guard !isSaving else { return false }
        if !pagesText.isEmpty, !(1 ... 99_999).contains(Int(pagesText) ?? 0) { return false }
        return draft == nil ? customPages != current.customPages : customPages != nil
    }

    func savePages() async -> Bool {
        guard canSavePages else { return false }
        let request: BookEditionSaveRequest
        switch draft {
        case let .edition(edition):
            request = .init(edition: .init(source: edition.source, id: edition.id), customPages: customPages)
        case let .isbn(isbn):
            request = .init(isbn: isbn, customPages: customPages)
        case nil:
            if let source = current.source, let id = current.id {
                request = .init(edition: .init(source: source, id: id), customPages: customPages)
            } else if let customPages {
                request = .init(isbn: current.isbn13 ?? current.isbn10, customPages: customPages)
            } else {
                return await useDefault()
            }
        }
        return await save { try await self.mediaRepository.saveBookEdition(ref: self.ref, request: request) }
    }

    // MARK: Editions

    func isHeld(_ edition: BookEdition) -> Bool {
        draft == nil && edition.source == current.source && edition.id == current.id
    }

    func choose(_ edition: BookEdition) async -> Bool {
        savingID = edition.id
        defer { savingID = nil }
        let request = BookEditionSaveRequest(edition: .init(source: edition.source, id: edition.id))
        return await save { try await self.mediaRepository.saveBookEdition(ref: self.ref, request: request) }
    }

    /// Back to the book as Spine lists it.
    func useDefault() async -> Bool {
        await save { try await self.mediaRepository.clearBookEdition(ref: self.ref) }
    }

    private func save(_ write: () async throws -> BookEditionState) async -> Bool {
        guard !isSaving else { return false }
        isSaving = true
        saveError = nil
        defer { isSaving = false }
        do {
            let saved = try await write()
            current = saved
            draft = nil
            onSaved(saved)
            return true
        } catch {
            saveError = message(for: error)
            return false
        }
    }

    // MARK: Scanning

    enum ScanEnd {
        /// The copy is saved.
        case saved
        /// The sheet asks for its page count.
        case needsPages
        /// The scanner has something to say, or keeps looking.
        case stay
    }

    func lookUp(_ isbn: String) async -> ScanEnd {
        guard lookup != .looking else { return .stay }
        lookup = .looking
        do {
            let result = try await mediaRepository.scanBook(ref: ref, isbn: isbn)
            guard let edition = result.edition else {
                return needsPages(.isbn(result.isbn13 ?? result.isbn10 ?? isbn))
            }
            if result.status == .otherBook, let book = result.book {
                lookup = .otherBook(edition: edition, book: book)
                return .stay
            }
            return await use(edition, isbn: isbn)
        } catch {
            lookup = .failed(isbn: isbn, message: message(for: error))
            return .stay
        }
    }

    /// Holds a scanned edition, or asks for its page count when it has none.
    func use(_ edition: BookEdition, isbn: String) async -> ScanEnd {
        guard edition.pages != nil else { return needsPages(.edition(edition)) }
        lookup = .looking
        if await choose(edition) {
            lookup = .none
            return .saved
        }
        lookup = .failed(isbn: isbn, message: saveError ?? "")
        saveError = nil
        return .stay
    }

    func scanAgain() { lookup = .none }

    private func needsPages(_ draft: Draft) -> ScanEnd {
        lookup = .none
        self.draft = draft
        pagesText = ""
        return .needsPages
    }

    private func message(for error: Error) -> String {
        if case APIError.unauthorized = error { onUnauthorized() }
        return error.localizedDescription
    }
}

struct BookEditionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: BookEditionViewModel
    @State private var isScanning = false
    @FocusState private var isTypingPages: Bool
    let title: String
    let onOpenBook: (MediaRef) -> Void

    init(
        ref: MediaRef,
        title: String,
        current: BookEditionState,
        mediaRepository: MediaRepository,
        onUnauthorized: @escaping () -> Void,
        onSaved: @escaping (BookEditionState) -> Void,
        onOpenBook: @escaping (MediaRef) -> Void
    ) {
        self.title = title
        self.onOpenBook = onOpenBook
        _viewModel = State(initialValue: BookEditionViewModel(
            ref: ref,
            current: current,
            mediaRepository: mediaRepository,
            onUnauthorized: onUnauthorized,
            onSaved: onSaved
        ))
    }

    var body: some View {
        NavigationStack {
            List {
                pagesSection
                editionsSection
            }
            .disabled(viewModel.isSaving)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom) {
                if !isTypingPages { scanButton }
            }
            .navigationTitle("Edition")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                        .disabled(viewModel.isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if viewModel.isSaving, viewModel.savingID == nil {
                        ProgressView()
                    } else if viewModel.canSavePages {
                        Button(role: .confirm) { finish { await viewModel.savePages() } }
                            .accessibilityLabel("Save pages")
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(viewModel.isSaving || viewModel.draft != nil)
        .task { await viewModel.load() }
        .fullScreenCover(isPresented: $isScanning, onDismiss: typePagesIfMissing) {
            BookScannerView(viewModel: viewModel, title: title) {
                finished()
            } onOpenBook: { book in
                onOpenBook(book)
                dismiss()
            }
        }
    }

    private var pagesSection: some View {
        Section {
            Button { finish { await viewModel.useDefault() } } label: {
                HStack {
                    Text("Default")
                    Spacer()
                    trailing(
                        pages: viewModel.current.defaultPages,
                        isHeld: viewModel.current.isDefault && viewModel.draft == nil
                    )
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!viewModel.current.isDefault || viewModel.draft != nil)

            HStack {
                Text("Custom pages")
                TextField(viewModel.listedPages.map(String.init) ?? "Pages", text: $viewModel.pagesText)
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .focused($isTypingPages)
                    .accessibilityLabel("Custom pages")
                    .accessibilityIdentifier("edition.pages")
                    .onChange(of: viewModel.pagesText) { _, text in
                        let digits = String(text.filter { $0.isASCII && $0.isNumber }.prefix(5))
                        if digits != text { viewModel.pagesText = digits }
                    }
            }
            .contentShape(.rect)
            .onTapGesture { isTypingPages = true }
        } footer: {
            if let error = viewModel.saveError {
                Text(error).foregroundStyle(.red)
            } else if let draft = viewModel.draft {
                Text(Self.request(for: draft))
            }
        }
    }

    @ViewBuilder
    private var editionsSection: some View {
        if !viewModel.editions.isEmpty {
            Section("Editions") {
                ForEach(viewModel.editions) { edition in
                    Button { finish { await viewModel.choose(edition) } } label: {
                        row(edition)
                    }
                    .buttonStyle(.plain)
                }
            }
        } else if viewModel.isLoading {
            Section("Editions") {
                ProgressView().frame(maxWidth: .infinity, minHeight: 84)
            }
        } else if let error = viewModel.loadError {
            Section("Editions") {
                Text(error).foregroundStyle(.secondary)
                Button("Try again") { Task { await viewModel.load() } }
            }
        } else {
            Section("Editions") {
                Text("None listed").foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ edition: BookEdition) -> some View {
        HStack(spacing: 12) {
            MediaArtwork(url: edition.image, title: "", slot: .diaryEntry, mediaType: "book")
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(edition.editionFormat ?? "Edition")
                    .lineLimit(2)
                if !edition.subtitle.isEmpty {
                    Text(edition.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if viewModel.savingID == edition.id {
                ProgressView()
            } else {
                trailing(pages: edition.pages, isHeld: viewModel.isHeld(edition))
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// The length, and a checkmark on the copy held, whose place is kept on every row so the lengths line up.
    private func trailing(pages: Int?, isHeld: Bool) -> some View {
        HStack(spacing: 8) {
            if let pages {
                Text("\(pages)p")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "checkmark")
                .font(.subheadline.weight(.semibold))
                .opacity(isHeld ? 1 : 0)
                .accessibilityHidden(!isHeld)
                .accessibilityLabel("Current")
        }
    }

    private var scanButton: some View {
        Button { isScanning = true } label: {
            Label("Scan book", systemImage: "barcode.viewfinder")
                .font(.headline)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 38)
        }
        .buttonStyle(.glassProminent)
        .tint(.white)
        .disabled(viewModel.isSaving)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .accessibilityIdentifier("edition.scan")
    }

    private static func request(for draft: BookEditionViewModel.Draft) -> String {
        switch draft {
        case let .edition(edition):
            let name = [edition.editionFormat, edition.publisher].compactMap { $0 }.joined(separator: ", ")
            return "\(name.isEmpty ? "This edition" : name) has no page count. Type the last page's number."
        case let .isbn(isbn):
            return "Nobody lists \(isbn). Type the last page's number."
        }
    }

    private func finish(_ save: @escaping () async -> Bool) {
        isTypingPages = false
        Task {
            if await save() {
                finished()
            } else if viewModel.saveError != nil {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }

    private func finished() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
    }

    private func typePagesIfMissing() {
        if viewModel.draft != nil { isTypingPages = true }
    }
}

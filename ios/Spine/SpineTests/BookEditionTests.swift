import XCTest
@testable import Spine

/// The copy of a book you hold (docs/book-editions-contract.md).
@MainActor
final class BookEditionTests: XCTestCase {
    private let ref = MediaRef(
        itemId: nil, source: "hardcover", mediaType: "book", mediaId: "427393", seasonNumber: nil, episodeNumber: nil
    )
    private var repository: EditionRepository!
    private var saved: [BookEditionState] = []

    override func setUp() async throws {
        try await super.setUp()
        repository = EditionRepository()
        saved = []
    }

    // MARK: ISBNs

    func testAnISBNPassesItsCheckDigitInEitherForm() {
        XCTAssertEqual(BookISBN.normalized("978-0-593-09823-3"), "9780593098233")
        XCTAssertEqual(BookISBN.normalized("0-441-17269-5"), "0441172695")
        XCTAssertEqual(BookISBN.normalized("ISBN 0-8044-2957-x"), "080442957X")
        XCTAssertNil(BookISBN.normalized("9780593098234"), "A misread digit")
        XCTAssertNil(BookISBN.normalized("5012345678900"), "Another product's barcode")
        XCTAssertNil(BookISBN.normalized("97805930982"))
    }

    func testACopyrightPageGivesThePaperCopysISBN() {
        XCTAssertEqual(
            BookISBN.find(in: "Ebook ISBN: 9780441172696 (ebook)\nISBN 978-0-593-09823-3 (paperback)\n1 3 5 7 9"),
            "9780593098233"
        )
        XCTAssertEqual(BookISBN.find(in: "First Ace printing\nISBN: 0-441-17269-5\nACE is a trademark"), "0441172695")
        XCTAssertNil(BookISBN.find(in: "Call 0441172695 to order"), "Ten digits need the word ISBN")
        XCTAssertNil(BookISBN.find(in: "Copyright © 1969 by Frank Herbert"))
    }

    // MARK: The wire

    func testReadsTheServersCopyAndScan() throws {
        let state = try decode(BookEditionState.self, """
        {"is_default": false, "source": "hardcover", "id": "31491103", "edition_format": "Paperback",
         "publisher": "Ace", "isbn_13": "9780593098233", "isbn_10": "0593098234", "release_date": "1969-07-01",
         "image": null, "edition_pages": 354, "custom_pages": 281, "total_pages": 281, "default_pages": 304}
        """)
        XCTAssertEqual(state.isbn13, "9780593098233")
        XCTAssertEqual(state.label, "Paperback · 281p")
        let scan = try decode(BookScanResult.self, """
        {"isbn_13": "9780441172696", "isbn_10": null, "status": "other_book", "edition": null,
         "book": {"source": "hardcover", "media_id": "5", "title": "Children of Dune", "author": null, "image": null}}
        """)
        XCTAssertEqual(scan.status, .otherBook)
        XCTAssertEqual(scan.book?.ref.mediaId, "5")
    }

    // MARK: Picking

    func testTypedPagesKeepTheEditionHeldAndClearingThemKeepsItToo() async {
        let viewModel = make(state(id: "1", editionPages: 354))
        XCTAssertFalse(viewModel.canSavePages)

        viewModel.pagesText = "281"
        let typed = await viewModel.savePages()
        XCTAssertTrue(typed)
        XCTAssertEqual(repository.saves.last, .init(edition: .init(source: "hardcover", id: "1"), customPages: 281))
        XCTAssertEqual(saved.count, 1)

        viewModel.pagesText = ""
        let cleared = await viewModel.savePages()
        XCTAssertTrue(cleared)
        XCTAssertEqual(repository.saves.last, .init(edition: .init(source: "hardcover", id: "1")))
    }

    func testClearingATypedLengthAloneGoesBackToTheDefault() async {
        let viewModel = make(state(customPages: 281))
        viewModel.pagesText = ""
        let cleared = await viewModel.savePages()
        XCTAssertTrue(cleared)
        XCTAssertEqual(repository.clears, 1)
        XCTAssertEqual(repository.saves, [])
    }

    func testTypingTheLengthThatStandsAnywayIsNothingToSave() {
        let viewModel = make(state())
        for text in ["304", "0"] {
            viewModel.pagesText = text
            XCTAssertFalse(viewModel.canSavePages, text)
        }
    }

    // MARK: Scanning

    func testAScanOfThisBookSavesItsEdition() async {
        repository.scan = scan(.matched, edition: edition(pages: 281))
        let end = await make(state()).lookUp("9780593098233")
        XCTAssertEqual(end, .saved)
        XCTAssertEqual(repository.saves, [.init(edition: .init(source: "openlibrary", id: "OL1M"))])
        XCTAssertEqual(saved.count, 1)
    }

    func testAScannedEditionWithNoLengthIsKeptUntilItsPagesAreTyped() async {
        repository.scan = scan(.matched, edition: edition(pages: nil))
        let viewModel = make(state(customPages: 300))
        let end = await viewModel.lookUp("9780593098233")
        XCTAssertEqual(end, .needsPages)
        XCTAssertEqual(viewModel.pagesText, "")
        XCTAssertFalse(viewModel.canSavePages)

        viewModel.pagesText = "281"
        _ = await viewModel.savePages()
        XCTAssertEqual(repository.saves, [.init(edition: .init(source: "openlibrary", id: "OL1M"), customPages: 281)])
    }

    func testABookNobodyListsKeepsItsISBNWithThePagesTyped() async {
        repository.scan = scan(.notFound, edition: nil)
        let viewModel = make(state())
        let end = await viewModel.lookUp("9780593098233")
        XCTAssertEqual(end, .needsPages)

        viewModel.pagesText = "304"
        _ = await viewModel.savePages()
        XCTAssertEqual(repository.saves, [.init(isbn: "9780593098233", customPages: 304)])
    }

    func testAnotherBookIsNeverSavedWithoutAsking() async {
        repository.scan = scan(.otherBook, edition: edition(pages: 400))
        let viewModel = make(state())
        let end = await viewModel.lookUp("9780593098233")
        XCTAssertEqual(end, .stay)
        XCTAssertEqual(repository.saves, [])
        guard case .otherBook = viewModel.lookup else { return XCTFail("\(viewModel.lookup)") }

        let used = await viewModel.use(edition(pages: 400), isbn: "9780593098233")
        XCTAssertEqual(used, .saved)
    }

    func testAFailedLookupCanBeTriedAgain() async {
        let viewModel = make(state())
        let failed = await viewModel.lookUp("9780593098233")
        XCTAssertEqual(failed, .stay)
        guard case .failed = viewModel.lookup else { return XCTFail("\(viewModel.lookup)") }

        repository.scan = scan(.matched, edition: edition(pages: 281))
        viewModel.scanAgain()
        let end = await viewModel.lookUp("9780593098233")
        XCTAssertEqual(end, .saved)
    }

    // MARK: Scanning from Search

    func testOnlyBooksCanBeScannedAndOnlyWhereATitleOpensItsPage() {
        for tab in SearchViewModel.tabs(for: APIConstants.fallbackMediaTypes, supportedMediaTypes: nil, includesUsers: true) {
            XCTAssertEqual(SearchViewModel.showsBookScan(tab: tab, opensPages: true), tab == "book", tab)
            XCTAssertFalse(SearchViewModel.showsBookScan(tab: tab, opensPages: false), tab)
        }
    }

    func testAScanFromSearchHoldsTheEditionAndOpensItsBookWithOrWithoutALength() async {
        for pages in [281, nil] {
            repository.saves = []
            repository.scan = found(edition(pages: pages))
            let model = SearchBookScanModel(mediaRepository: repository, onUnauthorized: {})
            let end = await model.lookUp("9780593098233")
            XCTAssertEqual(end, .open(ref))
            XCTAssertEqual(repository.savedRefs.last, ref)
            XCTAssertEqual(repository.saves, [.init(edition: .init(source: "openlibrary", id: "OL1M"))])
            XCTAssertEqual(model.lookup, .none)
        }
    }

    func testScanningTheCopyAlreadyHeldOpensItAndKeepsItsTypedPages() async {
        var held = edition(pages: 354)
        held.isSelected = true
        repository.scan = found(held)
        let end = await SearchBookScanModel(mediaRepository: repository, onUnauthorized: {}).lookUp("9780593098233")
        XCTAssertEqual(end, .open(ref))
        XCTAssertEqual(repository.saves, [])
    }

    func testABookNobodyListsIsSaidAndCanBeScannedAgain() async {
        repository.scan = scan(.notFound, edition: nil)
        let model = SearchBookScanModel(mediaRepository: repository, onUnauthorized: {})
        let end = await model.lookUp("9780593098233")
        XCTAssertEqual(end, .stay)
        XCTAssertEqual(model.lookup, .notFound(isbn: "9780593098233"))
        XCTAssertEqual(repository.saves, [])

        repository.scan = found(edition(pages: 281))
        model.scanAgain()
        let again = await model.lookUp("9780593098233")
        XCTAssertEqual(again, .open(ref))
    }

    func testAScanFromSearchThatFailsOpensNothing() async {
        let model = SearchBookScanModel(mediaRepository: repository, onUnauthorized: {})
        let end = await model.lookUp("9780593098233")
        XCTAssertEqual(end, .stay)
        guard case .failed = model.lookup else { return XCTFail("\(model.lookup)") }
    }

    func testReadsTheServersScanFromSearch() throws {
        let scan = try decode(BookScanResult.self, """
        {"isbn_13": "9780441172696", "isbn_10": null, "status": "found",
         "edition": {"source": "hardcover", "id": "2", "title": "Dune Messiah", "edition_format": null, "pages": null,
                     "isbn_13": "9780441172696", "isbn_10": null, "publisher": null, "release_date": null,
                     "image": null, "users_count": 9, "language": null, "is_selected": true},
         "book": {"source": "hardcover", "media_type": "book", "media_id": "427393", "title": "Dune Messiah",
                  "author": "Frank Herbert", "image": null}}
        """)
        XCTAssertEqual(scan.status, .found)
        XCTAssertEqual(scan.book?.ref, ref)
        XCTAssertEqual(scan.edition?.isSelected, true)
    }

    // MARK: The cover

    func testThePickerOpensOnTheEditionsCoverAndHasNothingToReset() async {
        repository.covers = [cover("book"), cover("ace", isSelected: true, isEdition: true, isDefault: true)]
        let picker = await openPicker()
        XCTAssertEqual(picker.selectedPosterURL, "ace")
        XCTAssertEqual(picker.filteredPosters.map(\.url), ["ace", "book"])
        XCTAssertNil(picker.resetTarget)
    }

    func testThePickerNeverMarksACoverThatIsntTheOneShown() async {
        repository.covers = [cover("book"), cover("other")]
        let picker = await openPicker()
        XCTAssertNil(picker.selectedPosterURL)
        XCTAssertFalse(picker.canSave)
    }

    func testCustomizingAndResettingTheCoverLeaveTheEditionAlone() async {
        let held = state(id: "1", editionPages: 354, customPages: 281)
        let page = page(held, pages: 281, cover: "ace")
        var savedCover: PosterSaveResponse?
        repository.covers = [
            cover("book"), cover("ace", isEdition: true, isDefault: true), cover("mine", isSelected: true),
        ]
        let picker = await openPicker { savedCover = $0 }
        XCTAssertEqual(picker.selectedPosterURL, "mine")
        XCTAssertEqual(picker.resetTarget?.url, "ace")

        picker.selectedPosterURL = "book"
        await picker.save()
        XCTAssertEqual(savedCover.map(page.replacingPoster)?.displayPosterURL, "book")
        XCTAssertEqual(savedCover.map(page.replacingPoster)?.bookEdition, held)

        await picker.reset()
        XCTAssertEqual(repository.resets, 1)
        XCTAssertEqual(savedCover.map(page.replacingPoster)?.displayPosterURL, "ace")
        XCTAssertEqual(savedCover.map(page.replacingPoster)?.bookEdition, held)
        XCTAssertEqual(repository.saves, [])
        XCTAssertEqual(repository.clears, 0)
    }

    // MARK: The page

    func testThePageTakesTheNewCopyAtOnceAndTheRestWhenItReloads() async {
        repository.page = page(state(), pages: 304, cover: nil)
        let viewModel = MediaDetailViewModel(
            ref: ref,
            mediaRepository: repository,
            trackingRepository: SurfacesTrackingRepository(),
            diaryRepository: SurfacesDiaryRepository(),
            onUnauthorized: {}
        )
        await viewModel.load()

        let picked = state(id: "1", editionPages: 354)
        repository.page = page(picked, pages: 354, cover: "https://example.com/ace.jpg")
        viewModel.applyEditionSave(picked)
        XCTAssertEqual(viewModel.detail?.bookEdition, picked)
        XCTAssertEqual(viewModel.detail?.details?["number_of_pages"], .number(354))

        await viewModel.refreshFinished()
        XCTAssertEqual(viewModel.detail?.displayPosterURL, "https://example.com/ace.jpg")
    }

    // MARK: Helpers

    private func page(_ edition: BookEditionState, pages: Double, cover: String?) -> MediaDetail {
        MediaDetail(
            ref: ref,
            title: "Dune Messiah",
            details: ["number_of_pages": .number(pages)],
            customPosterUrl: cover,
            bookEdition: edition
        )
    }

    private func openPicker(onSaved: @escaping (PosterSaveResponse) -> Void = { _ in }) async -> PosterPickerViewModel {
        let picker = PosterPickerViewModel(ref: ref, mediaRepository: repository, onUnauthorized: {}, onSaved: onSaved)
        await picker.load()
        return picker
    }

    private func cover(
        _ url: String, isSelected: Bool = false, isEdition: Bool = false, isDefault: Bool = false
    ) -> PosterOption {
        PosterOption(
            url: url, thumbnailUrl: nil, width: 0, height: 0, aspectRatio: nil, voteAverage: 0, voteCount: 0,
            language: nil, isOriginal: url == "book", isSelected: isSelected, isEdition: isEdition, isDefault: isDefault
        )
    }

    private func found(_ edition: BookEdition) -> BookScanResult {
        BookScanResult(
            isbn13: "9780593098233", isbn10: nil, status: .found, edition: edition,
            book: .init(source: ref.source, mediaId: ref.mediaId, title: "Dune Messiah", author: nil, image: nil)
        )
    }

    private func make(_ current: BookEditionState) -> BookEditionViewModel {
        BookEditionViewModel(ref: ref, current: current, mediaRepository: repository, onUnauthorized: {}) {
            self.saved.append($0)
        }
    }

    private func state(id: String? = nil, editionPages: Int? = nil, customPages: Int? = nil) -> BookEditionState {
        EditionRepository.state(id: id, editionPages: editionPages, customPages: customPages)
    }

    private func edition(pages: Int?) -> BookEdition {
        BookEdition(
            source: "openlibrary", id: "OL1M", title: "Dune Messiah", editionFormat: "Paperback", pages: pages,
            isbn13: "9780593098233", isbn10: nil, publisher: "Ace", releaseDate: "June 1987", image: nil, language: nil
        )
    }

    private func scan(_ status: BookScanResult.Status, edition: BookEdition?) -> BookScanResult {
        BookScanResult(
            isbn13: "9780593098233", isbn10: nil, status: status, edition: edition,
            book: edition.map { .init(source: $0.source, mediaId: $0.id, title: $0.title, author: nil, image: nil) }
        )
    }

    private func decode<Value: Decodable>(_ type: Value.Type, _ json: String) throws -> Value {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: Data(json.utf8))
    }
}

private final class EditionRepository: MediaRepository {
    var saves: [BookEditionSaveRequest] = []
    var savedRefs: [MediaRef] = []
    var covers: [PosterOption] = []
    var resets = 0
    var clears = 0
    var scan: BookScanResult?
    var page: MediaDetail?

    static func state(id: String? = nil, editionPages: Int? = nil, customPages: Int? = nil) -> BookEditionState {
        BookEditionState(
            isDefault: id == nil && customPages == nil, source: id == nil ? nil : "hardcover", id: id,
            editionFormat: "Paperback", publisher: nil, isbn13: nil, isbn10: nil, releaseDate: nil, image: nil,
            editionPages: editionPages, customPages: customPages,
            totalPages: customPages ?? editionPages ?? 304, defaultPages: 304
        )
    }

    func saveBookEdition(ref: MediaRef, request: BookEditionSaveRequest) async throws -> BookEditionState {
        saves.append(request)
        savedRefs.append(ref)
        return Self.state(
            id: request.edition?.id,
            editionPages: request.edition == nil ? nil : 354,
            customPages: request.customPages
        )
    }

    func clearBookEdition(ref _: MediaRef) async throws -> BookEditionState {
        clears += 1
        return Self.state()
    }

    func scanBook(ref _: MediaRef, isbn _: String) async throws -> BookScanResult {
        guard let scan else { throw URLError(.notConnectedToInternet) }
        return scan
    }

    func findBook(isbn _: String) async throws -> BookScanResult {
        guard let scan else { throw URLError(.notConnectedToInternet) }
        return scan
    }

    func resetPoster(ref _: MediaRef) async throws -> PosterSaveResponse {
        resets += 1
        return PosterSaveResponse(posterUrl: "ace", customPosterUrl: "ace", posterAccentColor: nil)
    }

    func meta() async throws -> MetaResponse { fatalError("Not used") }
    func search(query _: String, mediaType _: String) async throws -> [MediaSummary] { fatalError("Not used") }
    func detail(ref: MediaRef) async throws -> MediaDetail { page ?? MediaDetail(ref: ref, title: "") }
    func reviews(ref _: MediaRef) async throws -> [MediaReview] { [] }
    func posters(ref _: MediaRef) async throws -> [PosterOption] { covers }
    func savePoster(ref _: MediaRef, posterURL: String) async throws -> PosterSaveResponse {
        PosterSaveResponse(posterUrl: posterURL, customPosterUrl: posterURL, posterAccentColor: nil)
    }
    func backdrops(ref _: MediaRef) async throws -> [PosterOption] { fatalError("Not used") }
    func saveBackdrop(ref _: MediaRef, backdropURL _: String) async throws -> BackdropSaveResponse { fatalError("Not used") }
    func homePicture() async throws -> HomePictureResponse { fatalError("Not used") }
    func setHomePicture(ref _: MediaRef, backdropURL _: String) async throws -> HomePictureResponse { fatalError("Not used") }
    func logos(ref _: MediaRef) async throws -> [LogoOption] { fatalError("Not used") }
    func saveLogo(ref _: MediaRef, logoURL _: String) async throws -> LogoSaveResponse { fatalError("Not used") }
}

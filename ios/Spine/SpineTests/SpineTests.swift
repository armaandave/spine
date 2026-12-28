import XCTest
import UIKit
import SwiftUI
@testable import Spine

final class SpineTests: XCTestCase {
    func testMangaCreatorCreditsOpenSharedPeoplePages() {
        let creator = CreditPerson(
            id: "106705",
            name: "Hajime Isayama",
            personSource: "anilist",
            role: "Story & Art",
            character: nil,
            imageUrl: "https://example.com/isayama.jpg"
        )
        let detail = MediaDetail(
            ref: MediaRef(
                itemId: nil,
                source: "mal",
                mediaType: "manga",
                mediaId: "23390",
                seasonNumber: nil,
                episodeNumber: nil
            ),
            title: "Attack on Titan",
            details: [
                "authors": .array([.string("Hajime Isayama")]),
            ],
            crew: [creator]
        )

        XCTAssertEqual(
            creator.personRef,
            PersonRef(source: "anilist", id: "106705")
        )
        XCTAssertEqual(
            MediaCreditPresentation.make(for: detail)?.people.first?.personRef,
            creator.personRef
        )
    }

    func testPersonFilmographySupportsManga() {
        let manga = MediaSummary(
            ref: MediaRef(
                itemId: nil,
                source: "mal",
                mediaType: "manga",
                mediaId: "23390",
                seasonNumber: nil,
                episodeNumber: nil
            ),
            title: "Attack on Titan",
            roles: ["Story & Art"],
            creditRoles: ["Story & Art"]
        )

        XCTAssertEqual(FilmographyType.available(in: [manga]), [.manga])
    }

    func testAnimeVoiceActorOpensSharedPersonWhileCharacterDoesNot() {
        let voiceActor = CreditPerson(
            id: "110665",
            name: "Yuki Kaji",
            personSource: "anilist",
            role: nil,
            character: "Eren Yeager",
            imageUrl: "https://example.com/kaji.jpg"
        )
        let character = CreditPerson(
            id: "character:1",
            name: "Eren Yeager",
            role: "Main",
            character: nil,
            imageUrl: "https://example.com/eren.jpg"
        )

        XCTAssertEqual(
            voiceActor.personRef,
            PersonRef(source: "anilist", id: "110665")
        )
        XCTAssertNil(character.personRef)
    }

    func testPersonFilmographySupportsAnimeAndPrioritizesVoiceActing() {
        let anime = MediaSummary(
            ref: MediaRef(
                itemId: nil,
                source: "mal",
                mediaType: "anime",
                mediaId: "16498",
                seasonNumber: nil,
                episodeNumber: nil
            ),
            title: "Attack on Titan",
            roles: ["Key Animation", "Voice Actor"],
            creditRoles: ["Key Animation", "Voice Actor"]
        )

        XCTAssertEqual(FilmographyType.available(in: [anime]), [.anime])
        XCTAssertEqual(FilmographyType.anime.title, "Anime")
        XCTAssertEqual(anime.ref, MediaRef(
            itemId: nil,
            source: "mal",
            mediaType: "anime",
            mediaId: "16498",
            seasonNumber: nil,
            episodeNumber: nil
        ))
        XCTAssertEqual(
            FilmographyCreditGroup.groups(
                from: [anime],
                knownForDepartment: "Voice Acting"
            ).map(\.role),
            ["Voice Actor", "Key Animation"]
        )
    }

    func testAppRepositoriesExposeInjectedMusicRepository() async {
        let repositories = fakeRepositories(auth: FakeAuthRepository(hasStoredTokens: false))
        let album = MediaRef(
            itemId: nil,
            source: "musicbrainz",
            mediaType: "music",
            mediaId: "album",
            seasonNumber: nil,
            episodeNumber: nil
        )

        do {
            _ = try await repositories.music.recordingDetail(album: album, recordingMbid: "recording")
            XCTFail("Expected the injected fake music repository to be called")
        } catch FakeMusicRepositoryError.called {
            // The repository bundle forwarded the call to the injected fake.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testMediaTypeThemeLookup() {
        let movie = MediaTypeTheme.theme(for: "movie")
        let boardGame = MediaTypeTheme.theme(for: "boardgame")
        let anime = MediaTypeTheme.theme(for: "anime")

        XCTAssertEqual(movie.displayName, "Movies")
        XCTAssertEqual(movie.symbolName, "film")
        XCTAssertEqual(movie.gradientColors.count, 2)
        XCTAssertEqual(boardGame.displayName, "Board Games")
        XCTAssertEqual(boardGame.symbolName, "dice.fill")
        XCTAssertEqual(anime.displayName, "Anime")
        XCTAssertEqual(movie.gradientColors, boardGame.gradientColors)
    }

    func testMediaTypeThemeSeasonAndEpisodeUseTVIcon() {
        let season = MediaTypeTheme.theme(for: "season")
        let episode = MediaTypeTheme.theme(for: "episode")

        XCTAssertEqual(season.symbolName, "tv")
        XCTAssertEqual(season.displayName, "Season")
        XCTAssertEqual(episode.symbolName, "tv")
        XCTAssertEqual(episode.displayName, "Episode")
    }

    func testMediaTypeThemeUnknownFallback() {
        let theme = MediaTypeTheme.theme(for: "podcast")

        XCTAssertEqual(theme.slug, "podcast")
        XCTAssertEqual(theme.displayName, "Podcast")
        XCTAssertEqual(theme.symbolName, "square.grid.2x2")
        XCTAssertEqual(theme.gradientColors.count, 2)
    }

    func testMediaBrowsingContextPreservesGridOrderAndRemovesDuplicates() {
        let first = mediaRef("1")
        let second = mediaRef("2")
        let third = mediaRef("3")

        let context = MediaBrowsingContext(
            refs: [first, second, first, third],
            selected: second
        )

        XCTAssertEqual(context.refs, [first, second, third])
        XCTAssertEqual(context.selectedID, second.id)
    }

    func testMediaBrowsingContextIncludesSelectedMediaMissingFromGridSnapshot() {
        let first = mediaRef("1")
        let selected = mediaRef("2")

        let context = MediaBrowsingContext(refs: [first], selected: selected)

        XCTAssertEqual(context.refs, [first, selected])
        XCTAssertEqual(context.selectedID, selected.id)
    }

    func testCustomListReorderMathClampsAndMapsDestinations() {
        XCTAssertEqual(CustomListReorderMath.destination(from: 1, translation: 10, count: 4, rowHeight: 10), 3)
        XCTAssertEqual(CustomListReorderMath.destination(from: 2, translation: -10, count: 4, rowHeight: 10), 1)
        XCTAssertEqual(CustomListReorderMath.destination(from: 0, translation: -999, count: 4, rowHeight: 10), 0)
        XCTAssertEqual(CustomListReorderMath.destination(from: 2, translation: 999, count: 4, rowHeight: 10), 4)
        XCTAssertEqual(CustomListReorderMath.clampedTranslation(999, sourceIndex: 1, count: 3, rowHeight: 10), 10)
        XCTAssertEqual(CustomListReorderMath.targetIndex(from: 1, translation: 15, count: 4, rowHeight: 10), 3)
        XCTAssertEqual(CustomListReorderMath.rowOffset(for: 2, sourceIndex: 1, targetIndex: 3, activeTranslation: 20, rowHeight: 10), -10)
        XCTAssertEqual(CustomListReorderMath.rowOffset(for: 1, sourceIndex: 2, targetIndex: 0, activeTranslation: -20, rowHeight: 10), 10)
        XCTAssertEqual(CustomListReorderMath.rowOffset(for: 2, sourceIndex: 2, targetIndex: 0, activeTranslation: -20, rowHeight: 10), -20)
    }

    func testCustomListBackdropSelectionUsesFirstItemWithABackdrop() {
        let book = mediaSummary(id: "book", mediaType: "book", backdropURL: "https://example.com/book.jpg")
        let movie = mediaSummary(id: "movie", mediaType: "movie", backdropURL: "https://example.com/movie.jpg")
        let tv = mediaSummary(id: "tv", mediaType: "tv", backdropURL: "https://example.com/tv.jpg", customBackdropURL: "https://example.com/custom-tv.jpg")

        XCTAssertEqual(CustomListBackdropSelection.artworkURL(from: [book, movie, tv]), "https://example.com/movie.jpg")
        XCTAssertNil(CustomListBackdropSelection.artworkURL(from: [book]))
        for mediaType in ["game", "anime", "manga"] {
            let item = mediaSummary(id: mediaType, mediaType: mediaType, backdropURL: "https://example.com/\(mediaType).jpg")
            XCTAssertEqual(CustomListBackdropSelection.artworkURL(from: [book, item]), "https://example.com/\(mediaType).jpg")
        }
        XCTAssertEqual(CustomListBackdropSelection.artworkURL(from: [tv]), "https://example.com/custom-tv.jpg")
        XCTAssertEqual(
            CustomListBackdropSelection.artworkURL(from: [mediaSummary(id: "movie", mediaType: "movie", backdropURL: nil)]),
            nil
        )
        XCTAssertNil(
            CustomListBackdropSelection.artworkURL(
                from: [mediaSummary(id: "blank", mediaType: "movie", backdropURL: "   ")]
            )
        )
    }

    @MainActor
    func testCustomListHeaderArtworkPrefersABackdropThenBlursTheFirstCover() {
        let movie = mediaSummary(id: "movie", mediaType: "movie", backdropURL: "https://example.com/movie.jpg")
        // Books never use a backdrop, even one the server sent.
        let book = mediaSummary(id: "book", mediaType: "book", backdropURL: "https://example.com/book.jpg")
        let album = mediaSummary(id: "album", mediaType: "music", backdropURL: nil)
        let comic = mediaSummary(id: "comic", mediaType: "comic", backdropURL: nil)

        XCTAssertEqual(CustomListBackdropSelection.artwork(from: [movie]), .backdrop("https://example.com/movie.jpg"))
        XCTAssertEqual(
            CustomListBackdropSelection.artwork(from: [book, mediaSummary(id: "book-2", mediaType: "book", backdropURL: nil)]),
            .blurredCover("https://example.com/book-poster.jpg")
        )
        XCTAssertEqual(
            CustomListBackdropSelection.artwork(from: [album, comic]),
            .blurredCover("https://example.com/album-poster.jpg")
        )
        XCTAssertEqual(
            CustomListBackdropSelection.artwork(from: [book, album, comic, movie]),
            .backdrop("https://example.com/movie.jpg")
        )
        XCTAssertEqual(
            CustomListBackdropSelection.artwork(from: [mediaSummary(id: "movie", mediaType: "movie", backdropURL: nil)]),
            .blurredCover("https://example.com/movie-poster.jpg")
        )
    }

    @MainActor
    func testCustomListHeaderArtworkIsNilWithoutABackdropOrCover() {
        let coverless = MediaSummary(
            ref: MediaRef(itemId: nil, source: "openlibrary", mediaType: "book", mediaId: "coverless", seasonNumber: nil, episodeNumber: nil),
            title: "Coverless"
        )
        let blankCover = MediaSummary(
            ref: MediaRef(itemId: nil, source: "musicbrainz", mediaType: "music", mediaId: "blank", seasonNumber: nil, episodeNumber: nil),
            title: "Blank",
            posterUrl: "   "
        )

        XCTAssertNil(CustomListBackdropSelection.artwork(from: []))
        XCTAssertNil(CustomListBackdropSelection.artwork(from: [coverless, blankCover]))
        XCTAssertEqual(
            CustomListBackdropSelection.artwork(from: [coverless, mediaSummary(id: "book", mediaType: "book", backdropURL: nil)]),
            .blurredCover("https://example.com/book-poster.jpg")
        )
    }

    func testCustomListHeaderClearsTopControlsWithoutBackdropAndPullsUpWithBackdrop() {
        XCTAssertFalse(
            CustomListHeaderLayout.ignoredSafeAreaEdges(hasBackdrop: false).contains(.top)
        )
        XCTAssertTrue(
            CustomListHeaderLayout.ignoredSafeAreaEdges(hasBackdrop: true).contains(.top)
        )
        XCTAssertEqual(
            CustomListHeaderLayout.topPadding(hasBackdrop: false, topSafeAreaInset: 59),
            103
        )
        XCTAssertEqual(
            CustomListHeaderLayout.topPadding(hasBackdrop: false, topSafeAreaInset: 0),
            44
        )
        XCTAssertEqual(
            CustomListHeaderLayout.topPadding(hasBackdrop: true, topSafeAreaInset: 59),
            -6
        )
    }

    func testBackdropLayoutKeepsSixPointTopBleedAcrossSafeAreas() {
        XCTAssertEqual(BackdropLayout.topOffset, -6)
        XCTAssertEqual(BackdropLayout.safeAreaCompensation(for: 59), 53)
        XCTAssertEqual(BackdropLayout.safeAreaCompensation(for: 0), -6)
    }

    func testPeopleListGridUsesFourColumnsAtStandardSizesAndTwoForAccessibility() {
        XCTAssertEqual(PeopleListGridLayout.columnCount(isAccessibilitySize: false), 4)
        XCTAssertEqual(PeopleListGridLayout.artworkSize(isAccessibilitySize: false), 76)
        XCTAssertEqual(PeopleListGridLayout.columnCount(isAccessibilitySize: true), 2)
        XCTAssertEqual(PeopleListGridLayout.artworkSize(isAccessibilitySize: true), 104)
    }

    func testHomeAtmosphereUsesAlbumCoverWithoutInventingBackdrop() {
        let album = MediaSummary(
            ref: MediaRef(
                itemId: 902,
                source: "musicbrainz",
                mediaType: "music",
                mediaId: "album",
                seasonNumber: nil,
                episodeNumber: nil
            ),
            title: "Year Zero",
            posterUrl: "https://example.com/year-zero-square.jpg",
            backdropUrl: nil,
            posterOrientation: .square,
            posterAspectRatio: 1
        )

        XCTAssertEqual(
            HomeArtworkAtmosphereModel.url(for: album)?.absoluteString,
            "https://example.com/year-zero-square.jpg"
        )
        XCTAssertNil(album.displayBackdropURL)
        XCTAssertEqual(album.posterOrientation, .square)
        XCTAssertEqual(album.posterAspectRatio, 1)
    }

    @MainActor
    func testListComposerRequiresNameAndItemAndSupportsUndoAndOrdering() {
        let repository = ScriptedListComposerRepository()
        let viewModel = ListComposerViewModel(mode: .create(.media), listRepository: repository, onUnauthorized: {})
        let first = composerMedia("1")
        let second = composerMedia("2")

        XCTAssertEqual(viewModel.draft.visibility, "private")
        XCTAssertFalse(viewModel.canSave)

        viewModel.draft.name = "Favorites"
        viewModel.toggleSelection(first)
        viewModel.toggleSelection(second)
        XCTAssertTrue(viewModel.canSave)
        XCTAssertEqual(viewModel.draft.items.map(\.id), [first.id, second.id])

        viewModel.moveItem(from: 0, to: 2)
        XCTAssertEqual(viewModel.draft.items.map(\.id), [second.id, first.id])

        viewModel.removeItem(id: second.id)
        XCTAssertEqual(viewModel.draft.items.map(\.id), [first.id])
        viewModel.undoRemoval()
        XCTAssertEqual(viewModel.draft.items.map(\.id), [second.id, first.id])
        XCTAssertTrue(viewModel.requiresDiscardConfirmation)
    }

    @MainActor
    func testListComposerMovesATitleToTheTopOrTheBottom() {
        let viewModel = ListComposerViewModel(
            mode: .edit(composerList(items: ["1", "2", "3", "4"].map { composerMedia($0) })),
            listRepository: ScriptedListComposerRepository(),
            onUnauthorized: {}
        )
        let ids = viewModel.draft.items.map(\.id)

        viewModel.moveItemToTop(id: ids[2])
        XCTAssertEqual(viewModel.draft.items.map(\.id), [ids[2], ids[0], ids[1], ids[3]])

        viewModel.moveItemToBottom(id: ids[2])
        XCTAssertEqual(viewModel.draft.items.map(\.id), [ids[0], ids[1], ids[3], ids[2]])

        // Already there: nothing moves.
        viewModel.moveItemToBottom(id: ids[2])
        viewModel.moveItemToTop(id: ids[0])
        XCTAssertEqual(viewModel.draft.items.map(\.id), [ids[0], ids[1], ids[3], ids[2]])
        XCTAssertTrue(viewModel.requiresDiscardConfirmation)
    }

    @MainActor
    func testListComposerMovingKeepsTheSaveErrorAndTheUndo() async {
        let viewModel = ListComposerViewModel(
            mode: .create(.media),
            listRepository: ScriptedListComposerRepository(failingMediaIDs: ["3"]),
            onUnauthorized: {}
        )
        viewModel.draft.name = "Favorites"
        for id in ["1", "2", "3"] {
            viewModel.toggleSelection(composerMedia(id))
        }
        _ = await viewModel.save()
        let ids = viewModel.draft.items.map(\.id)

        // A drag moves a row a place at a time: the failed save's message stays up...
        viewModel.moveItem(from: 0, to: 2)
        XCTAssertNotNil(viewModel.errorMessage)

        // ...and so does a removal's Undo.
        viewModel.removeItem(id: ids[2])
        viewModel.moveItem(from: 0, to: 2)
        viewModel.undoRemoval()
        XCTAssertEqual(viewModel.draft.items.map(\.id), [ids[0], ids[1], ids[2]])
    }

    @MainActor
    func testListComposerArtIsTheListsFirstPicturesInOrder() {
        let viewModel = ListComposerViewModel(mode: .create(.media), listRepository: ScriptedListComposerRepository(), onUnauthorized: {})
        XCTAssertTrue(viewModel.artURLs(limit: 4).isEmpty)

        // A title with no poster, and a poster two titles share, don't take a place.
        let posters = ["a", nil, "b", "a", "c", "d", "e"]
        for (index, poster) in posters.enumerated() {
            viewModel.toggleSelection(composerMedia("\(index)", poster: poster.map { "https://example.com/\($0).jpg" }))
        }

        XCTAssertEqual(viewModel.artURLs(limit: 4), ["a", "b", "c", "d"].map { "https://example.com/\($0).jpg" })
        XCTAssertEqual(viewModel.artURLs(limit: 3), ["a", "b", "c"].map { "https://example.com/\($0).jpg" })

        // Moving a title to the top makes it the first picture.
        viewModel.moveItemToTop(id: viewModel.draft.items[5].id)
        XCTAssertEqual(viewModel.artURLs(limit: 2), ["d", "a"].map { "https://example.com/\($0).jpg" })
    }

    @MainActor
    func testListComposerBackgroundIsTheFirstPostersColorsInOrder() {
        let viewModel = ListComposerViewModel(mode: .create(.media), listRepository: ScriptedListComposerRepository(), onUnauthorized: {})
        XCTAssertTrue(viewModel.accentColors(limit: 4).isEmpty)

        // A title with no color, and a color two titles share, don't take a place.
        let accents = ["#AA0000", nil, "#00AA00", "#aa0000", "#0000AA", "#AAAA00", "#00AAAA"]
        for (index, accent) in accents.enumerated() {
            viewModel.toggleSelection(composerMedia("\(index)", accent: accent))
        }
        XCTAssertEqual(viewModel.accentColors(limit: 4), ["#aa0000", "#00aa00", "#0000aa", "#aaaa00"])

        // The order is the list's: a title moved to the top gives the first color.
        viewModel.moveItemToTop(id: viewModel.draft.items[6].id)
        XCTAssertEqual(viewModel.accentColors(limit: 2), ["#00aaaa", "#aa0000"])
    }

    @MainActor
    func testListComposerStartsWithSelectedMediaAndSavesIt() async {
        let repository = ScriptedListComposerRepository()
        let selected = composerMedia("550")
        let viewModel = ListComposerViewModel(
            mode: .create(.media),
            initialItems: [selected],
            listRepository: repository,
            onUnauthorized: {}
        )

        XCTAssertEqual(viewModel.draft.items, [selected])
        XCTAssertFalse(viewModel.requiresDiscardConfirmation)
        viewModel.draft.name = "Favorites"
        XCTAssertTrue(viewModel.canSave)

        let savedListID = await viewModel.save()
        XCTAssertEqual(savedListID, 77)
        XCTAssertEqual(repository.addAttempts, ["550"])
    }

    @MainActor
    func testPeopleComposerIgnoresMediaSeed() {
        let viewModel = ListComposerViewModel(
            mode: .create(.people),
            initialItems: [composerMedia("550")],
            listRepository: ScriptedListComposerRepository(),
            onUnauthorized: {}
        )

        XCTAssertTrue(viewModel.draft.items.isEmpty)
    }

    @MainActor
    func testListComposerSelectsMusic() {
        let viewModel = ListComposerViewModel(
            mode: .create(.media),
            listRepository: ScriptedListComposerRepository(),
            onUnauthorized: {}
        )
        let album = MediaSummary(
            ref: MediaRef(
                itemId: nil,
                source: "musicbrainz",
                mediaType: "music",
                mediaId: "album",
                seasonNumber: nil,
                episodeNumber: nil
            ),
            title: "Year Zero",
            posterOrientation: .square
        )

        viewModel.toggleSelection(album)

        XCTAssertTrue(viewModel.contains(album))
        XCTAssertEqual(viewModel.draft.items, [album])
    }

    @MainActor
    func testListComposerCreatesAddsAndSavesCompleteOrder() async {
        let repository = ScriptedListComposerRepository()
        let viewModel = ListComposerViewModel(mode: .create(.media), listRepository: repository, onUnauthorized: {})
        viewModel.draft.name = "Favorites"
        viewModel.draft.isRanked = true
        viewModel.toggleSelection(composerMedia("1"))
        viewModel.toggleSelection(composerMedia("album", mediaType: "music"))

        let listID = await viewModel.save()

        XCTAssertEqual(listID, 77)
        XCTAssertEqual(repository.createCount, 1)
        XCTAssertEqual(repository.addAttempts, ["1", "album"])
        XCTAssertEqual(repository.reorderedItemIDs, [101, 102])
        XCTAssertEqual(repository.serverItems.map(\.ref.mediaType), ["movie", "music"])
        XCTAssertEqual(repository.serverItems.last?.posterOrientation, .square)
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testListComposerRetriesPartialCreateWithoutCreatingOrAddingTwice() async {
        let repository = ScriptedListComposerRepository(failingMediaIDs: ["album"])
        let viewModel = ListComposerViewModel(mode: .create(.media), listRepository: repository, onUnauthorized: {})
        viewModel.draft.name = "Favorites"
        viewModel.toggleSelection(composerMedia("1"))
        viewModel.toggleSelection(composerMedia("album", mediaType: "music"))

        let firstSaveResult = await viewModel.save()
        XCTAssertNil(firstSaveResult)
        XCTAssertEqual(repository.createCount, 1)
        XCTAssertEqual(repository.serverItems.map(\.ref.mediaId), ["1"])
        XCTAssertTrue(viewModel.requiresDiscardConfirmation)

        repository.failingMediaIDs = []
        let retryResult = await viewModel.save()
        XCTAssertEqual(retryResult, 77)
        XCTAssertEqual(repository.createCount, 1)
        XCTAssertEqual(repository.addAttempts, ["1", "album", "album"])
        XCTAssertEqual(repository.serverItems.map(\.ref.mediaId), ["1", "album"])
        XCTAssertEqual(repository.serverItems.last?.ref.mediaType, "music")
    }

    @MainActor
    func testListComposerStagesEditDiffBeforeRemovingAndReordering() async {
        let first = composerMedia("1", itemID: 11)
        let second = composerMedia("2", itemID: 12)
        let repository = ScriptedListComposerRepository(serverItems: [first, second])
        let viewModel = ListComposerViewModel(
            mode: .edit(composerList(items: [first, second])),
            listRepository: repository,
            onUnauthorized: {}
        )
        viewModel.removeItem(id: first.id)
        viewModel.toggleSelection(composerMedia("3"))
        viewModel.moveItem(from: 1, to: 0)

        let saveResult = await viewModel.save()
        XCTAssertEqual(saveResult, 77)
        XCTAssertEqual(repository.updateCount, 1)
        XCTAssertEqual(repository.addAttempts, ["3"])
        XCTAssertEqual(repository.removedItemIDs, [11])
        XCTAssertEqual(repository.reorderedItemIDs, [101, 12])
    }

    @MainActor
    func testListComposerRetryKeepsWhatAnotherEditorAdded() async {
        let first = composerMedia("1", itemID: 11)
        let second = composerMedia("2", itemID: 12)
        let repository = ScriptedListComposerRepository(failingMediaIDs: ["3"], serverItems: [first, second])
        let viewModel = ListComposerViewModel(
            mode: .edit(composerList(items: [first, second])),
            listRepository: repository,
            onUnauthorized: {}
        )
        viewModel.removeItem(id: first.id)
        viewModel.toggleSelection(composerMedia("3"))
        let firstSave = await viewModel.save()
        XCTAssertNil(firstSave)
        repository.failingMediaIDs = []
        repository.serverItems.append(composerMedia("4", itemID: 14))

        let retry = await viewModel.save()

        XCTAssertEqual(retry, 77)
        XCTAssertEqual(repository.removedItemIDs, [11], "Only the title removed here is removed")
        XCTAssertEqual(repository.reorderedItemIDs, [12, 101, 14])
        XCTAssertEqual(viewModel.draft.items.map(\.ref.mediaId), ["2", "3", "4"])
    }

    @MainActor
    func testListComposerUndoOrAddingBackTakesBackARemoval() async {
        let first = composerMedia("1", itemID: 11)
        let second = composerMedia("2", itemID: 12)
        let repository = ScriptedListComposerRepository(serverItems: [first, second])
        let viewModel = ListComposerViewModel(
            mode: .edit(composerList(items: [first, second])),
            listRepository: repository,
            onUnauthorized: {}
        )
        viewModel.removeItem(id: first.id)
        viewModel.undoRemoval()
        viewModel.toggleSelection(second)
        viewModel.toggleSelection(second)

        let listID = await viewModel.save()

        XCTAssertEqual(listID, 77)
        XCTAssertEqual(repository.removedItemIDs, [])
        XCTAssertEqual(repository.reorderedItemIDs, [11, 12])
    }

    @MainActor
    func testSearchLensMediaTypesExcludeEpisodesAndSeasons() {
        let types = SearchViewModel.lensMediaTypes(from: ["movie", "episode", "season", "book"])
        let fallback = SearchViewModel.lensMediaTypes(from: ["episode", "season"])

        XCTAssertEqual(types, ["movie", "book"])
        XCTAssertFalse(fallback.contains("episode"))
        XCTAssertFalse(fallback.contains("season"))
    }

    @MainActor
    func testLibraryMediaTypesExcludeEpisodesAndSeasons() {
        let types = LibraryViewModel.libraryMediaTypes(from: ["movie", "episode", "season", "book"])
        let fallback = LibraryViewModel.libraryMediaTypes(from: ["episode", "season"])

        XCTAssertEqual(types, ["movie", "book"])
        XCTAssertFalse(fallback.contains("episode"))
        XCTAssertFalse(fallback.contains("season"))
    }

    @MainActor
    func testLibraryOpensOnTheRememberedTypesOwnStatus() {
        let books = LibraryViewModel(
            mediaRepository: FakeMediaRepository(),
            trackingRepository: ScriptedLibraryTrackingRepository(responses: [:]),
            enabledMediaTypes: ["movie", "book"],
            selectedMediaType: "book",
            onUnauthorized: {}
        )
        let turnedOff = LibraryViewModel(
            mediaRepository: FakeMediaRepository(),
            trackingRepository: ScriptedLibraryTrackingRepository(responses: [:]),
            enabledMediaTypes: ["movie", "book"],
            selectedMediaType: "tv",
            onUnauthorized: {}
        )

        XCTAssertEqual(books.mediaType, "book")
        XCTAssertEqual(books.shelf, .currentlyReading, "Books open on Reading, not Movies' Completed")
        XCTAssertEqual(turnedOff.mediaType, "movie")
        XCTAssertEqual(turnedOff.shelf, .tracked)
    }

    @MainActor
    func testPersonFilterOptionsIncludeGenresAndLanguages() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(
            MediaSummary.self,
            from: Data(
                """
                {
                  "ref": {"source": "tmdb", "media_type": "movie", "media_id": "1"},
                  "title": "One",
                  "genres": ["Drama", "Thriller"],
                  "languages": ["English"]
                }
                """.utf8
            )
        )
        let options = PersonDetailViewModel.options(from: [
            decoded,
            MediaSummary(
                ref: MediaRef(itemId: nil, source: "tmdb", mediaType: "movie", mediaId: "2", seasonNumber: nil, episodeNumber: nil),
                title: "Two",
                genres: ["Drama"],
                languages: ["French"]
            ),
        ])

        XCTAssertEqual(options.genres.map(\.value), ["Drama", "Thriller"])
        XCTAssertEqual(options.languages.map(\.value), ["English", "French"])
    }

    @MainActor
    func testCompanyDetailDecodesStudioAPIContract() throws {
        let detail = try JSONDecoder.api.decode(
            CompanyDetail.self,
            from: Data(
                """
                {
                  "id": "77",
                  "source": "igdb",
                  "name": "Space Studio",
                  "description": "Makes space games.",
                  "logo_url": "https://example.com/logo.png",
                  "logo_width": 284,
                  "logo_height": 160,
                  "founded_year": 1993,
                  "country_code": 840,
                  "status": "Active",
                  "company_size": "Medium",
                  "parent": {"id": "7", "name": "Parent Co"},
                  "igdb_url": "https://www.igdb.com/companies/space-studio",
                  "websites": ["https://example.com"],
                  "catalogs": {
                    "developed": {"count": 24},
                    "published": {"count": 8}
                  }
                }
                """.utf8
            )
        )

        XCTAssertEqual(detail.ref, CompanyRef(source: "igdb", companyId: "77"))
        XCTAssertEqual(detail.catalogs.developed.count, 24)
        XCTAssertEqual(detail.catalogRoles, [.developed, .published])
        XCTAssertEqual(detail.resolvedMediaType, "game")
        XCTAssertEqual(detail.parent?.name, "Parent Co")
    }

    @MainActor
    func testCompanyDetailDecodesAnimeStudioWithUnknownCatalogCount() throws {
        let detail = try JSONDecoder.api.decode(
            CompanyDetail.self,
            from: Data(
                """
                {
                  "id": "858",
                  "source": "mal",
                  "media_type": "anime",
                  "name": "Wit Studio",
                  "description": "Japanese animation studio.",
                  "logo_url": null,
                  "logo_width": null,
                  "logo_height": null,
                  "founded_year": 2012,
                  "country_code": null,
                  "status": null,
                  "company_size": null,
                  "parent": null,
                  "igdb_url": null,
                  "provider_url": "https://myanimelist.net/anime/producer/858",
                  "websites": ["https://www.witstudio.co.jp"],
                  "catalogs": {
                    "studio": {"available": true, "count": null}
                  }
                }
                """.utf8
            )
        )

        XCTAssertEqual(detail.ref, CompanyRef(source: "mal", companyId: "858"))
        XCTAssertEqual(detail.resolvedMediaType, "anime")
        XCTAssertEqual(detail.providerUrl, "https://myanimelist.net/anime/producer/858")
        XCTAssertEqual(detail.catalogRoles, [.studio])
        XCTAssertNil(detail.catalogs.studio?.count)
        XCTAssertTrue(detail.catalogs.studio?.available == true)
    }

    @MainActor
    func testCompanyCatalogPageAllowsNullOrMissingCount() throws {
        let withNull = try JSONDecoder.api.decode(
            CompanyCatalogPage.self,
            from: Data(
                """
                {
                  "count": null,
                  "next": null,
                  "previous": null,
                  "results": [],
                  "completion": {
                    "completed_count": 3,
                    "total_count": 6
                  }
                }
                """.utf8
            )
        )
        let withoutCount = try JSONDecoder.api.decode(
            CompanyCatalogPage.self,
            from: Data(#"{"next":null,"previous":null,"results":[]}"#.utf8)
        )

        XCTAssertNil(withNull.count)
        XCTAssertNil(withoutCount.count)
        XCTAssertEqual(withNull.completion?.countText, "3 of 6")
        XCTAssertNil(withoutCount.completion)
    }

    @MainActor
    func testMediaCompanyCreditParsesStructuredDeveloperRole() {
        let credit = MediaCompanyCredit(json: .object([
            "id": .string("77"),
            "source": .string("igdb"),
            "name": .string("Space Studio"),
            "roles": .array([.string("Developer"), .string("Publisher")]),
        ]))

        XCTAssertEqual(credit?.ref, CompanyRef(source: "igdb", companyId: "77"))
        XCTAssertTrue(credit?.hasRole(.developed) == true)
        XCTAssertTrue(credit?.hasRole(.published) == true)
    }

    @MainActor
    func testMediaCompanyCreditParsesStructuredStudioRole() {
        let credit = MediaCompanyCredit(json: .object([
            "id": .string("858"),
            "source": .string("mal"),
            "name": .string("Wit Studio"),
            "roles": .array([.string("Studio")]),
        ]))

        XCTAssertEqual(credit?.ref, CompanyRef(source: "mal", companyId: "858"))
        XCTAssertTrue(credit?.hasRole(.studio) == true)
    }

    @MainActor
    func testCompanyFilterOptionsDecodePlatformsAndFallbackMissingPlatforms() throws {
        let options = try JSONDecoder.api.decode(
            MediaFilterOptionsResponse.self,
            from: Data(
                """
                {
                  "sorts": [{"value": "popularity", "label": "Popularity"}],
                  "genres": [{"value": "Action", "label": "Action"}],
                  "languages": [],
                  "platforms": [{"value": "PC", "label": "PC"}],
                  "years": [2024]
                }
                """.utf8
            )
        )
        let legacy = try JSONDecoder.api.decode(
            MediaFilterOptionsResponse.self,
            from: Data(#"{"sorts":[],"genres":[],"languages":[],"years":[]}"#.utf8)
        )

        XCTAssertEqual(options.platforms.map(\.value), ["PC"])
        XCTAssertTrue(legacy.platforms.isEmpty)
    }

    @MainActor
    func testCompanyRepositorySendsSharedFiltersForInitialAndNextPages() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: URLSession(configuration: config)
        )
        let repository = APICompanyRepository(client: client)
        var requestCount = 0
        RequestCaptureURLProtocol.handler = { request in
            requestCount += 1
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let query = components?.queryItems ?? []
            XCTAssertEqual(components?.path, "/api/v1/companies/igdb/77/games/")
            XCTAssertEqual(query.first { $0.name == "role" }?.value, "developed")
            XCTAssertEqual(query.first { $0.name == "sort" }?.value, "average_rating")
            XCTAssertEqual(query.first { $0.name == "direction" }?.value, "desc")
            XCTAssertEqual(query.first { $0.name == "year" }?.value, "2024")
            XCTAssertEqual(query.first { $0.name == "genre" }?.value, "Action")
            XCTAssertEqual(query.first { $0.name == "platform" }?.value, "PC")
            XCTAssertEqual(query.first { $0.name == "rating_min" }?.value, "70")
            XCTAssertEqual(query.first { $0.name == "page" }?.value, requestCount == 1 ? nil : "2")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"count":0,"next":null,"previous":null,"results":[]}"#.data(using: .utf8)!
            )
        }
        defer { RequestCaptureURLProtocol.handler = nil }

        var filter = MediaFilterState()
        filter.sort = .averageRating
        filter.direction = .desc
        filter.year = 2024
        filter.genres = ["Action"]
        filter.platforms = ["PC"]
        filter.ratingMin = 70
        let ref = CompanyRef(source: "igdb", companyId: "77")

        _ = try await repository.catalog(ref: ref, role: .developed, page: nil, filter: filter)
        _ = try await repository.catalog(ref: ref, role: .developed, page: "2", filter: filter)
        XCTAssertEqual(requestCount, 2)
    }

    @MainActor
    func testCompanyRepositoryLoadsPublicGameFilterOptions() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: URLSession(configuration: config)
        )
        let repository = APICompanyRepository(client: client)
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(
                request.url?.absoluteString,
                "https://example.com/api/v1/companies/igdb/77/game-options/"
            )
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "sorts": [{"value": "popularity", "label": "Popularity"}],
                  "genres": [],
                  "languages": [],
                  "platforms": [{"value": "PC", "label": "PC"}],
                  "years": [2024]
                }
                """.data(using: .utf8)!
            )
        }
        defer { RequestCaptureURLProtocol.handler = nil }

        let options = try await repository.filterOptions(ref: CompanyRef(source: "igdb", companyId: "77"))

        XCTAssertEqual(options.sorts.map(\.value), ["popularity"])
        XCTAssertEqual(options.platforms.map(\.value), ["PC"])
    }

    @MainActor
    func testCompanyRepositoryRoutesAnimeStudioCatalogAndOptions() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: URLSession(configuration: config)
        )
        let repository = APICompanyRepository(client: client)
        var paths: [String] = []
        RequestCaptureURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            paths.append(components?.path ?? "")
            if components?.path.hasSuffix("/anime/") == true {
                let query = components?.queryItems ?? []
                XCTAssertNil(query.first { $0.name == "role" })
                XCTAssertEqual(query.first { $0.name == "rating_min" }?.value, "8.5")
                XCTAssertEqual(query.first { $0.name == "page" }?.value, "3")
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    #"{"count":null,"next":null,"previous":null,"results":[]}"#.data(using: .utf8)!
                )
            }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"sorts":[],"genres":[],"languages":[],"platforms":[],"years":[]}"#.data(using: .utf8)!
            )
        }
        defer { RequestCaptureURLProtocol.handler = nil }

        let ref = CompanyRef(source: "mal", companyId: "858")
        var filter = MediaFilterState()
        filter.ratingMin = Decimal(string: "8.5")
        _ = try await repository.filterOptions(ref: ref)
        let page = try await repository.catalog(ref: ref, role: .studio, page: "3", filter: filter)

        XCTAssertEqual(paths, [
            "/api/v1/companies/mal/858/anime-options/",
            "/api/v1/companies/mal/858/anime/",
        ])
        XCTAssertNil(page.count)
    }

    @MainActor
    func testCompanyFilterPresentationUsesMALScaleAndHidesPlatforms() {
        let malScope = MediaFilterScope.company(ref: CompanyRef(source: "mal", companyId: "858"))
        let igdbScope = MediaFilterScope.company(ref: CompanyRef(source: "igdb", companyId: "77"))

        XCTAssertFalse(MediaFilterSheet.showsPlatformFilter(for: malScope))
        XCTAssertTrue(MediaFilterSheet.showsPlatformFilter(for: igdbScope))
        XCTAssertEqual(MediaFilterSheet.ratingLabels(for: malScope).minimum, "Minimum MAL rating (0–10)")
        XCTAssertEqual(MediaFilterSheet.ratingLabels(for: malScope).maximum, "Maximum MAL rating (0–10)")
        XCTAssertEqual(MediaFilterSheet.ratingLabels(for: igdbScope).minimum, "Minimum IGDB rating (0–100)")
    }

    @MainActor
    func testMovieSeriesRepositoryPathAndSelectionMediaType() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: URLSession(configuration: config)
        )
        client.tokenProvider.clear()
        let repository = APIMediaRepository(client: client)
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(
                request.url?.absoluteString,
                "https://example.com/api/v1/series/tmdb/10/"
            )
            return (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                """
                {
                  "series_id": "10",
                  "source": "tmdb",
                  "media_type": "movie",
                  "name": "The Example Collection",
                  "item_count": 1,
                  "items": [
                    {
                      "ref": {
                        "item_id": null,
                        "source": "tmdb",
                        "media_type": "movie",
                        "media_id": "11",
                        "season_number": null,
                        "episode_number": null
                      },
                      "title": "Movie One"
                    }
                  ]
                }
                """.data(using: .utf8)!
            )
        }
        defer { RequestCaptureURLProtocol.handler = nil }

        let viewModel = SeriesDetailViewModel(
            ref: SeriesRef(source: "tmdb", id: "10", mediaType: "movie"),
            mediaRepository: repository,
            onUnauthorized: {}
        )
        await viewModel.load()

        let item = try XCTUnwrap(viewModel.detail?.items.first)
        XCTAssertEqual(viewModel.selection(for: item).ref.mediaType, "movie")
    }

    @MainActor
    func testGameSeriesRepositoryPathAndSelectionMediaType() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: URLSession(configuration: config)
        )
        client.tokenProvider.clear()
        let repository = APIMediaRepository(client: client)
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(
                request.url?.absoluteString,
                "https://example.com/api/v1/series/igdb/500/"
            )
            return (
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!,
                """
                {
                  "series_id": "500",
                  "source": "igdb",
                  "media_type": "game",
                  "name": "Space Collection",
                  "item_count": 1,
                  "items": [
                    {
                      "ref": {
                        "item_id": null,
                        "source": "igdb",
                        "media_type": "game",
                        "media_id": "1020",
                        "season_number": null,
                        "episode_number": null
                      },
                      "title": "Space Game"
                    }
                  ]
                }
                """.data(using: .utf8)!
            )
        }
        defer { RequestCaptureURLProtocol.handler = nil }

        let viewModel = SeriesDetailViewModel(
            ref: SeriesRef(source: "igdb", id: "500", mediaType: "game"),
            mediaRepository: repository,
            onUnauthorized: {}
        )
        await viewModel.load()

        let item = try XCTUnwrap(viewModel.detail?.items.first)
        XCTAssertEqual(viewModel.selection(for: item).ref.mediaType, "game")
    }

    @MainActor
    func testDynamicExternalRatingSortDecodesAndKeepsBackendLabel() throws {
        let sort = try JSONDecoder.api.decode(
            MediaFilterSort.self,
            from: Data(#""rating:goodreads""#.utf8)
        )
        let options = try JSONDecoder.api.decode(
            MediaFilterOptionsResponse.self,
            from: Data(
                """
                {
                  "sorts": [{"value": "rating:goodreads", "label": "Goodreads Rating"}],
                  "genres": [],
                  "languages": [],
                  "years": []
                }
                """.utf8
            )
        )

        XCTAssertEqual(sort.rawValue, "rating:goodreads")
        XCTAssertTrue(sort.isExternalRating)
        XCTAssertEqual(
            MediaFilterSheet.availableSortChoices(options: options, scope: .tracking(mediaType: "book")),
            [FilterChoice(value: "rating:goodreads", label: "Goodreads Rating")]
        )
    }

    @MainActor
    func testDynamicExternalRatingSortDefaultsDescendingAndFallbacksStayStructural() {
        var filter = MediaFilterState()
        filter.selectSort(rawValue: "rating:goodreads")

        XCTAssertEqual(filter.sort?.rawValue, "rating:goodreads")
        XCTAssertEqual(filter.direction, .desc)
        XCTAssertEqual(filter.queryItems().first { $0.name == "direction" }?.value, "desc")

        filter.direction = .asc
        XCTAssertEqual(filter.queryItems().first { $0.name == "direction" }?.value, "asc")
        XCTAssertTrue(MediaFilterSort(rawValue: "letterboxd_rating").isExternalRating)
        XCTAssertTrue(MediaFilterSort(rawValue: "imdb_rating").isExternalRating)
        XCTAssertTrue(MediaFilterSort(rawValue: "rotten_tomatoes_rating").isExternalRating)

        let trackingFallback = MediaFilterSheet.availableSortChoices(
            options: .empty,
            scope: .tracking(mediaType: "book")
        )
        XCTAssertEqual(
            trackingFallback.map(\.value),
            ["title", "release_date", "your_rating", "average_rating"]
        )
        XCTAssertFalse(trackingFallback.contains { MediaFilterSort(rawValue: $0.value).isExternalRating })
        XCTAssertEqual(
            MediaFilterSheet.availableSortChoices(options: .empty, scope: .diary).map(\.value),
            ["title", "release_date", "your_rating", "average_rating", "consumed_at"]
        )
        XCTAssertEqual(
            MediaFilterSheet.availableSortChoices(options: .empty, scope: .list(id: 7)).map(\.value),
            ["title", "release_date", "your_rating", "average_rating", "date_added"]
        )
    }

    @MainActor
    func testMovieBookAndGameRatingTokensRemainOpaque() {
        let choices = [
            FilterChoice(value: "rating:imdb", label: "IMDb Rating"),
            FilterChoice(value: "rating:hardcover", label: "Hardcover Rating"),
            FilterChoice(value: "rating:metacritic", label: "Metacritic Rating"),
            FilterChoice(value: "rating:steam", label: "Steam Rating"),
        ]

        for choice in choices {
            var filter = MediaFilterState()
            filter.selectSort(rawValue: choice.value)
            XCTAssertEqual(filter.sort?.rawValue, choice.value)
            XCTAssertEqual(filter.direction, .desc)
            XCTAssertEqual(filter.queryItems().first { $0.name == "sort" }?.value, choice.value)
        }
        XCTAssertEqual(
            choices.map(\.label),
            ["IMDb Rating", "Hardcover Rating", "Metacritic Rating", "Steam Rating"]
        )
    }

    @MainActor
    func testExternalRatingPresentationAndAccessibility() throws {
        let rating = try JSONDecoder.api.decode(
            ExternalRating.self,
            from: Data(
                """
                {
                  "source": "Steam",
                  "value": "92%",
                  "vote_count": 123456,
                  "max_value": "100%",
                  "url": "https://store.steampowered.com/app/1245620/"
                }
                """.utf8
            )
        )
        let chip = RatingChip(
            source: rating.source.ratingAbbreviation,
            value: rating.displayValue,
            assetName: rating.ratingAssetName,
            providerName: rating.source,
            destination: rating.destinationURL,
            voteCount: rating.voteCount,
            voteCountLabel: rating.source.ratingCountLabel
        )

        XCTAssertEqual(rating.displayValue, "92%")
        XCTAssertEqual(rating.ratingAssetName, "RatingSteam")
        XCTAssertEqual(rating.source.ratingCountLabel, "reviews")
        XCTAssertEqual(
            rating.destinationURL?.absoluteString,
            "https://store.steampowered.com/app/1245620/"
        )
        XCTAssertNotNil(UIImage(named: "RatingSteam"))
        XCTAssertEqual(chip.accessibilityLabel, "Steam rating 92%, 123,456 reviews")
        XCTAssertTrue(MediaExternalRatingPresentation.includes(source: "Steam", mediaType: "game"))
        XCTAssertFalse(MediaExternalRatingPresentation.includes(source: "IGDB", mediaType: "game"))
        let pending = MediaExternalRatingsPreparation(state: .pending, retryAfterSeconds: 2)
        for mediaType in ["movie", "book", "game", "tv", "season", "episode"] {
            XCTAssertTrue(
                MediaExternalRatingPresentation.showsExternalRatingPlaceholder(
                    mediaType: mediaType,
                    ratings: [],
                    preparation: pending
                ),
                "Expected a pending placeholder for \(mediaType)"
            )
        }
        XCTAssertFalse(MediaExternalRatingPresentation.showsExternalRatingPlaceholder(
            mediaType: "music",
            ratings: [],
            preparation: pending
        ))
        XCTAssertFalse(MediaExternalRatingPresentation.showsExternalRatingPlaceholder(
            mediaType: "movie",
            ratings: [],
            preparation: .ready
        ))
        XCTAssertFalse(MediaExternalRatingPresentation.showsExternalRatingPlaceholder(
            mediaType: "movie",
            ratings: [],
            preparation: MediaExternalRatingsPreparation(state: .degraded, retryAfterSeconds: 2)
        ))
        XCTAssertFalse(MediaExternalRatingPresentation.showsExternalRatingPlaceholder(
            mediaType: "game",
            ratings: [rating],
            preparation: pending
        ))
        XCTAssertTrue(MediaExternalRatingPresentation.showsExternalRatingPlaceholder(
            mediaType: "game",
            ratings: [
                ExternalRating(
                    source: "IGDB",
                    value: "92",
                    voteCount: 1_000,
                    maxValue: "100",
                    url: nil
                ),
            ],
            preparation: pending
        ))
        let updatedChip = RatingChip(
            source: rating.source.ratingAbbreviation,
            value: "93%",
            assetName: rating.ratingAssetName,
            providerName: rating.source,
            voteCount: 130_000,
            voteCountLabel: rating.source.ratingCountLabel
        )
        let loadingChip = RatingChip(
            source: "",
            value: "",
            assetName: nil,
            providerName: "External ratings",
            isLoading: true
        )
        XCTAssertEqual(chip.id, updatedChip.id)
        XCTAssertNotEqual(chip.id, loadingChip.id)
        XCTAssertEqual(loadingChip.id, RatingChip.loadingID)
        XCTAssertLessThan(
            MediaExternalRatingPresentation.order(for: "Metacritic"),
            MediaExternalRatingPresentation.order(for: "Steam")
        )

        let aniList = ExternalRating(
            source: "AniList",
            value: "84",
            voteCount: 200,
            maxValue: "100%",
            url: "https://anilist.co/anime/16498"
        )
        XCTAssertEqual(aniList.displayValue, "84%")
        XCTAssertEqual(aniList.ratingAssetName, "RatingAniList")
        XCTAssertEqual(aniList.source.ratingAbbreviation, "AL")
        XCTAssertNotNil(UIImage(named: "RatingAniList"))
        XCTAssertTrue(MediaExternalRatingPresentation.includes(source: "AniList", mediaType: "manga"))
        XCTAssertFalse(MediaExternalRatingPresentation.includes(source: "MangaUpdates", mediaType: "manga"))
        XCTAssertLessThan(
            MediaExternalRatingPresentation.order(for: "MAL"),
            MediaExternalRatingPresentation.order(for: "AniList")
        )
    }

    @MainActor
    func testTrackingRepositoryPreservesOpaqueSortAcrossPages() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: URLSession(configuration: config)
        )
        client.tokenProvider.accessToken = "access"
        let repository = APITrackingRepository(client: client)
        var requests: [URLRequest] = []
        RequestCaptureURLProtocol.handler = { request in
            requests.append(request)
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"count":0,"next":null,"previous":null,"results":[]}"#.data(using: .utf8)!
            )
        }
        defer { RequestCaptureURLProtocol.handler = nil }

        var filter = MediaFilterState()
        filter.sort = MediaFilterSort(rawValue: "rating:goodreads")
        _ = try await repository.list(mediaType: "book", page: nil, filter: filter)
        _ = try await repository.list(mediaType: "book", page: "2", filter: filter)

        XCTAssertEqual(requests.count, 2)
        for request in requests {
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "media_type" }?.value, "book")
            XCTAssertEqual(query.first { $0.name == "sort" }?.value, "rating:goodreads")
            XCTAssertEqual(query.first { $0.name == "direction" }?.value, "desc")
        }
        let secondQuery = URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertNil(URLComponents(url: requests[0].url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "page" })
        XCTAssertEqual(secondQuery.first { $0.name == "page" }?.value, "2")
    }

    @MainActor
    func testLibraryDynamicSortKeepsServerOrderAndRejectsPreviousSortPage() async {
        let repository = DynamicSortLibraryTrackingRepository()
        let viewModel = LibraryViewModel(
            mediaRepository: FakeMediaRepository(),
            trackingRepository: repository,
            onUnauthorized: {}
        )
        viewModel.filter.sort = .title
        await viewModel.reload()

        let stalePage = Task { await viewModel.loadNextPage() }
        try? await Task.sleep(for: .milliseconds(10))
        viewModel.filter.sort = MediaFilterSort(rawValue: "rating:goodreads")
        viewModel.filter.direction = .desc
        await viewModel.reload()
        await stalePage.value

        XCTAssertEqual(viewModel.items.map(\.media.title), ["Zulu From Server", "Alpha From Server"])
        XCTAssertEqual(repository.requests.map(\.sort), ["title", "title", "rating:goodreads"])
        XCTAssertEqual(repository.requests.map(\.page), [nil, "2", nil])
        XCTAssertEqual(repository.requests.last?.direction, .desc)
    }

    @MainActor
    func testLibraryMediaTypeChangeReconcilesDynamicSortWithAdvertisedOptions() async {
        let filterOptions = ScriptedFilterOptionsRepository { scope in
            switch scope {
            case .tracking(mediaType: "book"):
                MediaFilterOptionsResponse(
                    sorts: [FilterChoice(value: "rating:goodreads", label: "Goodreads Rating")],
                    genres: [],
                    languages: [],
                    years: []
                )
            default:
                MediaFilterOptionsResponse(
                    sorts: [FilterChoice(value: "title", label: "Title")],
                    genres: [],
                    languages: [],
                    years: []
                )
            }
        }
        let viewModel = LibraryViewModel(
            mediaRepository: FakeMediaRepository(),
            trackingRepository: DynamicSortLibraryTrackingRepository(),
            filterOptionsRepository: filterOptions,
            onUnauthorized: {}
        )
        viewModel.filter.sort = MediaFilterSort(rawValue: "rating:goodreads")
        viewModel.filter.direction = .asc

        await viewModel.selectMediaType("book")
        XCTAssertEqual(viewModel.filter.sort?.rawValue, "rating:goodreads")
        XCTAssertEqual(viewModel.filter.direction, .asc)
        XCTAssertEqual(viewModel.filterOptions.sorts.first?.label, "Goodreads Rating")

        await viewModel.selectMediaType("game")
        XCTAssertNil(viewModel.filter.sort)
        XCTAssertNil(viewModel.filter.direction)
    }

    @MainActor
    func testLibraryOptionFailurePreservesSameScopeSortButClearsItAfterScopeChange() async {
        let viewModel = LibraryViewModel(
            mediaRepository: FakeMediaRepository(),
            trackingRepository: DynamicSortLibraryTrackingRepository(),
            filterOptionsRepository: ScriptedFilterOptionsRepository { _ in throw DynamicSortTestError.optionsUnavailable },
            onUnauthorized: {}
        )
        viewModel.filter.sort = MediaFilterSort(rawValue: "rating:goodreads")
        viewModel.filter.direction = .asc

        await viewModel.loadFilterOptions()
        XCTAssertEqual(viewModel.filter.sort?.rawValue, "rating:goodreads")
        XCTAssertEqual(viewModel.filter.direction, .asc)
        XCTAssertTrue(viewModel.filterOptions.sorts.isEmpty)

        await viewModel.selectMediaType("book")
        XCTAssertNil(viewModel.filter.sort)
        XCTAssertNil(viewModel.filter.direction)
    }

    @MainActor
    func testCompanyViewModelAppliesOneFilterToExpandedRolesAndRejectsStaleResponses() async throws {
        let repository = ScriptedCompanyRepository()
        let viewModel = CompanyDetailViewModel(
            ref: CompanyRef(source: "igdb", companyId: "77"),
            companyRepository: repository,
            onUnauthorized: {}
        )
        await viewModel.load()

        viewModel.filter.sort = .title
        let staleTask = Task {
            await viewModel.applyFilter(to: Set(CompanyCatalogRole.allCases))
        }
        try await Task.sleep(for: .milliseconds(10))
        viewModel.filter.sort = .releaseDate
        await viewModel.applyFilter(to: Set(CompanyCatalogRole.allCases))
        await staleTask.value

        XCTAssertEqual(viewModel.mediaByRole[.developed]?.map(\.title), ["Fresh developed"])
        XCTAssertEqual(viewModel.mediaByRole[.published]?.map(\.title), ["Fresh published"])
        let freshRequests = repository.requests.filter { $0.filter.sort == .releaseDate }
        XCTAssertEqual(Set(freshRequests.map(\.role)), Set([.developed, .published]))
    }

    @MainActor
    func testCompanyViewModelUsesCatalogCompletion() async {
        let repository = ScriptedCompanyRepository()
        repository.nextPageURL = "https://spine.test/api/v1/companies/igdb/77/games/?page=2"
        repository.catalogCompletion = CompletionProgress(
            completedCount: 3,
            totalCount: 6
        )
        let viewModel = CompanyDetailViewModel(
            ref: CompanyRef(source: "igdb", companyId: "77"),
            companyRepository: repository,
            onUnauthorized: {}
        )

        await viewModel.load()

        let detail = try? XCTUnwrap(viewModel.detail)
        XCTAssertEqual(
            detail.flatMap { viewModel.completion(for: .developed, in: $0) }?.countText,
            "3 of 6"
        )
    }

    @MainActor
    func testCompanyViewModelClearsStaleCompletionUntilPagedRefreshFinishes() async {
        let repository = ScriptedCompanyRepository()
        repository.detailCatalogCompletion = CompletionProgress(completedCount: 3, totalCount: 6)
        repository.catalogCompletion = CompletionProgress(completedCount: 3, totalCount: 6)
        let viewModel = CompanyDetailViewModel(
            ref: CompanyRef(source: "igdb", companyId: "77"),
            companyRepository: repository,
            onUnauthorized: {}
        )
        await viewModel.load()

        repository.catalogCompletion = nil
        repository.nextPageURL = "https://spine.test/api/v1/companies/igdb/77/games/?page=2"
        viewModel.filter.status = "Completed"
        await viewModel.applyFilter(to: [.developed])

        let detail = try? XCTUnwrap(viewModel.detail)
        XCTAssertNil(detail.flatMap { viewModel.completion(for: .developed, in: $0) })

        await viewModel.loadMore(for: .developed)

        XCTAssertEqual(
            detail.flatMap { viewModel.completion(for: .developed, in: $0) }?.countText,
            "0 of 1"
        )
    }

    @MainActor
    func testAnimeStudioViewModelKeepsProfileWhenCatalogFailsAndRetriesCatalog() async {
        let repository = ScriptedCompanyRepository()
        repository.catalogFailuresRemaining = 1
        let viewModel = CompanyDetailViewModel(
            ref: CompanyRef(source: "mal", companyId: "858"),
            companyRepository: repository,
            onUnauthorized: {}
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.detail?.name, "Wit Studio")
        XCTAssertNil(viewModel.profileErrorMessage)
        XCTAssertNotNil(viewModel.catalogErrorByRole[.studio])
        XCTAssertTrue(viewModel.mediaByRole[.studio]?.isEmpty != false)

        await viewModel.retryCatalog(for: .studio)

        XCTAssertNil(viewModel.catalogErrorByRole[.studio])
        XCTAssertEqual(viewModel.mediaByRole[.studio]?.map(\.title), ["Default studio"])
    }

    @MainActor
    func testAnimeStudioDuplicateRetryUsesOneInFlightCatalogRequest() async throws {
        let repository = ScriptedCompanyRepository()
        repository.catalogFailuresRemaining = 1
        let viewModel = CompanyDetailViewModel(
            ref: CompanyRef(source: "mal", companyId: "858"),
            companyRepository: repository,
            onUnauthorized: {}
        )
        await viewModel.load()
        repository.defaultCatalogDelay = .milliseconds(80)
        let requestCount = repository.requests.count

        let firstRetry = Task { await viewModel.retryCatalog(for: .studio) }
        try await Task.sleep(for: .milliseconds(10))
        let duplicateRetry = Task { await viewModel.retryCatalog(for: .studio) }
        await firstRetry.value
        await duplicateRetry.value

        XCTAssertEqual(repository.requests.count, requestCount + 1)
        XCTAssertNil(viewModel.catalogErrorByRole[.studio])
    }

    @MainActor
    func testAnimeStudioRefreshRetriesCatalogWhenProfileRefreshFails() async {
        let repository = ScriptedCompanyRepository()
        let viewModel = CompanyDetailViewModel(
            ref: CompanyRef(source: "mal", companyId: "858"),
            companyRepository: repository,
            onUnauthorized: {}
        )
        await viewModel.load()
        let requestCount = repository.requests.count
        repository.profileFailuresRemaining = 1

        await viewModel.load()

        XCTAssertEqual(repository.requests.count, requestCount + 1)
        XCTAssertNotNil(viewModel.profileErrorMessage)
        XCTAssertEqual(viewModel.mediaByRole[.studio]?.map(\.title), ["Default studio"])
    }

    @MainActor
    func testAnimeStudioRefreshPreservesRicherExistingProfile() async {
        let repository = ScriptedCompanyRepository()
        repository.profileDescription = "A complete studio profile."
        repository.profileLogoURL = "https://example.com/studio.png"
        let viewModel = CompanyDetailViewModel(
            ref: CompanyRef(source: "mal", companyId: "858"),
            companyRepository: repository,
            onUnauthorized: {}
        )
        await viewModel.load()
        repository.profileDescription = nil
        repository.profileLogoURL = nil

        await viewModel.load()

        XCTAssertEqual(viewModel.detail?.description, "A complete studio profile.")
        XCTAssertEqual(viewModel.detail?.logoUrl, "https://example.com/studio.png")
    }

    @MainActor
    func testCompanyFilterDuringInitialLoadStillLoadsPrimaryCatalog() async throws {
        let repository = ScriptedCompanyRepository()
        repository.defaultCatalogDelay = .milliseconds(80)
        let viewModel = CompanyDetailViewModel(
            ref: CompanyRef(source: "mal", companyId: "858"),
            companyRepository: repository,
            onUnauthorized: {}
        )

        let initialLoad = Task { await viewModel.load() }
        try await Task.sleep(for: .milliseconds(10))
        viewModel.filter.sort = .releaseDate
        await viewModel.applyFilter(to: [])
        await initialLoad.value

        XCTAssertEqual(viewModel.mediaByRole[.studio]?.map(\.title), ["Fresh studio"])
    }

    @MainActor
    func testCompanyRetryAfterRefreshFailureReloadsFirstPage() async {
        let repository = ScriptedCompanyRepository()
        let viewModel = CompanyDetailViewModel(
            ref: CompanyRef(source: "mal", companyId: "858"),
            companyRepository: repository,
            onUnauthorized: {}
        )
        await viewModel.load()
        repository.catalogFailuresRemaining = 1

        await viewModel.load()
        await viewModel.retryCatalog(for: .studio)

        XCTAssertNil(viewModel.catalogErrorByRole[.studio])
        XCTAssertNil(repository.requests.last?.page)
    }

    @MainActor
    func testNewFilterCanLoadMoreWhileObsoleteLoadMoreIsRunning() async throws {
        let repository = ScriptedCompanyRepository()
        repository.nextPageURL = "https://spine.test/api/v1/companies/igdb/77/games/?page=2"
        let viewModel = CompanyDetailViewModel(
            ref: CompanyRef(source: "igdb", companyId: "77"),
            companyRepository: repository,
            onUnauthorized: {}
        )
        await viewModel.load()

        viewModel.filter.sort = .title
        let obsoleteLoadMore = Task { await viewModel.loadMore(for: .developed) }
        try await Task.sleep(for: .milliseconds(10))
        viewModel.filter.sort = .releaseDate
        await viewModel.applyFilter(to: [.developed])
        await viewModel.loadMore(for: .developed)
        await obsoleteLoadMore.value

        XCTAssertTrue(repository.requests.contains {
            $0.role == .developed
                && $0.page == "2"
                && $0.filter.sort == .releaseDate
        })
    }

    @MainActor
    func testAnimeStudioViewModelUsesMALFallbackFilterLabels() {
        let viewModel = CompanyDetailViewModel(
            ref: CompanyRef(source: "mal", companyId: "858"),
            companyRepository: ScriptedCompanyRepository(),
            onUnauthorized: {}
        )

        XCTAssertEqual(
            viewModel.filterOptions.sorts.first { $0.value == MediaFilterSort.averageRating.rawValue }?.label,
            "MAL Rating"
        )
    }

    @MainActor
    func testLibraryViewModelSeparatesPlanningFromTrackedItems() async {
        let repository = ScriptedLibraryTrackingRepository(responses: [
            "movie:": PagedResponse(
                count: 2,
                next: nil,
                previous: nil,
                results: [
                    libraryItem(id: "1", title: "Watched", status: "Completed"),
                    libraryItem(id: "2", title: "Planned", status: "Planning")
                ]
            )
        ])
        let viewModel = LibraryViewModel(
            mediaRepository: FakeMediaRepository(),
            trackingRepository: repository,
            onUnauthorized: {}
        )

        await viewModel.reload()
        XCTAssertEqual(viewModel.displayedItems.map(\.media.title), ["Watched"])

        viewModel.shelf = .planning
        await viewModel.reload()
        XCTAssertEqual(viewModel.displayedItems.map(\.media.title), ["Planned"])
        XCTAssertEqual(repository.requests, [
            LibraryTrackingRequest(mediaType: "movie", page: nil, status: "tracked"),
            LibraryTrackingRequest(mediaType: "movie", page: nil, status: "Planning")
        ])
    }

    @MainActor
    func testLibraryViewModelAppendsNextPageWithoutDuplicates() async {
        let repository = ScriptedLibraryTrackingRepository(responses: [
            "movie:": PagedResponse(
                count: 3,
                next: "https://spine.test/api/v1/tracking/?media_type=movie&page=2",
                previous: nil,
                results: [
                    libraryItem(id: "1", title: "One"),
                    libraryItem(id: "2", title: "Two")
                ]
            ),
            "movie:2": PagedResponse(
                count: 3,
                next: nil,
                previous: "https://spine.test/api/v1/tracking/?media_type=movie",
                results: [
                    libraryItem(id: "2", title: "Two"),
                    libraryItem(id: "3", title: "Three")
                ]
            )
        ])
        let viewModel = LibraryViewModel(
            mediaRepository: FakeMediaRepository(),
            trackingRepository: repository,
            onUnauthorized: {}
        )

        XCTAssertEqual(viewModel.contentRevision, 0)
        await viewModel.reload()
        XCTAssertEqual(viewModel.contentRevision, 1)
        await viewModel.loadNextPage()

        XCTAssertEqual(viewModel.items.map(\.media.title), ["One", "Two", "Three"])
        XCTAssertEqual(viewModel.contentRevision, 1)
        XCTAssertEqual(viewModel.totalCount, 3)
        XCTAssertFalse(viewModel.hasMorePages)
        XCTAssertEqual(repository.requests, [
            LibraryTrackingRequest(mediaType: "movie", page: nil, status: "tracked"),
            LibraryTrackingRequest(mediaType: "movie", page: "2", status: "tracked")
        ])
    }

    @MainActor
    func testLibraryViewModelRequestsTheNextPageOnePrefetchScreenFromTheEnd() async {
        let repository = ScriptedLibraryTrackingRepository(responses: [
            "movie:": PagedResponse(
                count: 21,
                next: "https://spine.test/api/v1/tracking/?media_type=movie&page=2",
                previous: nil,
                results: (1 ... 20).map { libraryItem(id: "\($0)", title: "Movie \($0)") }
            ),
            "movie:2": PagedResponse(
                count: 21,
                next: nil,
                previous: "https://spine.test/api/v1/tracking/?media_type=movie",
                results: [libraryItem(id: "21", title: "Movie 21")]
            )
        ])
        let viewModel = LibraryViewModel(
            mediaRepository: FakeMediaRepository(),
            trackingRepository: repository,
            onUnauthorized: {}
        )
        await viewModel.reload()

        // 17 items from the end is still beyond the artwork look-ahead.
        await viewModel.loadNextPageIfNeeded(currentItem: viewModel.items[3])
        XCTAssertEqual(repository.requests.count, 1)

        await viewModel.loadNextPageIfNeeded(currentItem: viewModel.items[20 - ArtworkPrefetch.lookahead])
        XCTAssertEqual(repository.requests.map(\.page), [nil, "2"])
        XCTAssertEqual(viewModel.items.count, 21)
    }

    @MainActor
    func testLibraryViewModelIgnoresStaleMediaTypeResponses() async {
        let repository = DelayedLibraryTrackingRepository(responses: [
            "tv": (
                delay: .milliseconds(80),
                response: PagedResponse(count: 1, next: nil, previous: nil, results: [libraryItem(id: "tv", title: "Slow TV", mediaType: "tv")])
            ),
            "book": (
                delay: .milliseconds(1),
                response: PagedResponse(count: 1, next: nil, previous: nil, results: [libraryItem(id: "book", title: "Fast Book", mediaType: "book")])
            )
        ])
        let viewModel = LibraryViewModel(
            mediaRepository: FakeMediaRepository(),
            trackingRepository: repository,
            onUnauthorized: {}
        )

        viewModel.mediaType = "tv"
        let staleLoad = Task { await viewModel.reload() }
        try? await Task.sleep(for: .milliseconds(10))
        await viewModel.selectMediaType("book")
        await staleLoad.value

        XCTAssertEqual(viewModel.mediaType, "book")
        XCTAssertEqual(viewModel.items.map(\.media.title), ["Fast Book"])
        XCTAssertEqual(viewModel.totalCount, 1)
    }

    @MainActor
    func testLibraryMusicRequestsPreserveShelfAndPagination() async {
        let repository = ScriptedLibraryTrackingRepository(responses: [
            "music::": PagedResponse(
                count: 2,
                next: "https://spine.test/api/v1/tracking/?media_type=music&page=2",
                previous: nil,
                results: [libraryItem(id: "album-1", title: "Year Zero", mediaType: "music")]
            ),
            "music:2:": PagedResponse(
                count: 2,
                next: nil,
                previous: "https://spine.test/api/v1/tracking/?media_type=music",
                results: [libraryItem(id: "album-2", title: "Ghosts I–IV", mediaType: "music")]
            )
        ])
        let viewModel = LibraryViewModel(
            mediaRepository: FakeMediaRepository(),
            trackingRepository: repository,
            onUnauthorized: {}
        )
        viewModel.mediaType = "music"

        await viewModel.reload()
        await viewModel.loadNextPage()
        viewModel.shelf = .planning
        await viewModel.reload()

        XCTAssertEqual(viewModel.items.map(\.media.ref.mediaType), ["music"])
        XCTAssertEqual(repository.requests, [
            LibraryTrackingRequest(mediaType: "music", page: nil, status: "tracked"),
            LibraryTrackingRequest(mediaType: "music", page: "2", status: "tracked"),
            LibraryTrackingRequest(mediaType: "music", page: nil, status: "Planning")
        ])
    }

    /// TV-701: Continue Watching lists shows, so `tv` now maps to `tv` (loaded through Continue Watching) where it
    /// used to map to In progress seasons; seasons and episodes are never rows.
    func testInProgressLoaderMapsMediaTypesAndSortsWithLimit() {
        let profile = profileFixture(enabledMediaTypes: ["movie", "tv", "episode", "book", "music"])

        XCTAssertEqual(InProgressLibraryLoader.mediaTypes(from: profile), ["movie", "tv", "book", "music"])

        let sorted = InProgressLibraryLoader.limitedSortedItems([
            libraryItem(id: "1", title: "Older", updatedAt: "2026-06-20T10:00:00Z"),
            libraryItem(id: "2", title: "Newest", updatedAt: "2026-06-21T10:00:00.000Z"),
            libraryItem(id: "3", title: "No Date")
        ], limit: 2)

        XCTAssertEqual(sorted.map(\.media.title), ["Newest", "Older"])
    }

    @MainActor
    func testHomeViewModelLoadsProfileInProgressAndActivity() async throws {
        let profile = profileFixture(enabledMediaTypes: ["movie", "music"])
        let tracking = ScriptedLibraryTrackingRepository(responses: [
            "movie:": PagedResponse(
                count: 1,
                next: nil,
                previous: nil,
                results: [libraryItem(id: "1", title: "Watching", status: "In progress")]
            ),
            "music:": PagedResponse(
                count: 1,
                next: nil,
                previous: nil,
                results: [
                    libraryItem(
                        id: "album",
                        title: "Year Zero",
                        mediaType: "music",
                        status: "In progress",
                        updatedAt: "2026-06-22T12:00:00Z"
                    )
                ]
            ),
        ])
        let activity = ScriptedHomeActivityRepository(items: [
            activityItem(id: 1, title: "Year Zero", type: "diary_created", mediaType: "music")
        ])
        let viewModel = HomeViewModel(
            profileRepository: HallOfFameProfileRepository(profile: profile),
            trackingRepository: tracking,
            activityRepository: activity,
            onUnauthorized: {}
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.profile?.username, "mobile")
        XCTAssertEqual(viewModel.inProgressItems.map(\.media.title), ["Year Zero", "Watching"])
        XCTAssertEqual(viewModel.activityItems.compactMap(\.media?.title), ["Year Zero"])
        XCTAssertEqual(ActivityFeedPresentation.actionText(for: try XCTUnwrap(viewModel.activityItems.first)), "listened to an album")
        XCTAssertEqual(tracking.requests, [
            LibraryTrackingRequest(mediaType: "movie", page: nil, status: "In progress"),
            LibraryTrackingRequest(mediaType: "music", page: nil, status: "In progress"),
        ])
        XCTAssertEqual(activity.feedRequests, [25], "Home's activity is the people you follow, a page at a time")
        XCTAssertTrue(activity.requests.isEmpty)
        XCTAssertFalse(viewModel.isLoadingInProgress)
        XCTAssertNil(viewModel.profileErrorMessage)
        XCTAssertNil(viewModel.inProgressErrorMessage)
        XCTAssertNil(viewModel.activityErrorMessage)
    }

    @MainActor
    func testHomeViewModelExposesEmptyState() async {
        let profile = profileFixture(enabledMediaTypes: ["movie"])
        let viewModel = HomeViewModel(
            profileRepository: HallOfFameProfileRepository(profile: profile),
            trackingRepository: ScriptedLibraryTrackingRepository(responses: [:]),
            activityRepository: ScriptedHomeActivityRepository(items: []),
            onUnauthorized: {}
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.inProgressItems.count, 0)
        XCTAssertEqual(viewModel.activityItems.count, 0)
        XCTAssertNil(viewModel.profileErrorMessage)
        XCTAssertNil(viewModel.inProgressErrorMessage)
        XCTAssertNil(viewModel.activityErrorMessage)
    }

    @MainActor
    func testHomeViewModelUnauthorizedCallsHandler() async {
        let profile = profileFixture(enabledMediaTypes: ["movie"])
        var unauthorizedCount = 0
        let viewModel = HomeViewModel(
            profileRepository: HallOfFameProfileRepository(profile: profile),
            trackingRepository: ThrowingTrackingRepository(error: APIError.unauthorized),
            activityRepository: ScriptedHomeActivityRepository(items: []),
            onUnauthorized: { unauthorizedCount += 1 }
        )

        await viewModel.load()

        XCTAssertEqual(unauthorizedCount, 1)
        XCTAssertNotNil(viewModel.inProgressErrorMessage)
        XCTAssertFalse(viewModel.isLoadingInProgress)
    }

    @MainActor
    func testActivityFeedViewModelLoadsAndDeduplicatesNextPage() async {
        let nextLink = "https://example.com/api/v1/users/mobile/activity/?cursor=next-page"
        let repository = ScriptedPagedActivityRepository(results: [
            .success(ActivityCursorResponse(
                nextCursor: nextLink,
                previousCursor: nil,
                results: [
                    activityItem(id: 1, title: "First"),
                    activityItem(id: 2, title: "Second"),
                    activityItem(id: 2, title: "Second"),
                ]
            )),
            .success(ActivityCursorResponse(
                nextCursor: nil,
                previousCursor: nil,
                results: [activityItem(id: 2, title: "Second"), activityItem(id: 3, title: "Third")]
            )),
        ])
        let viewModel = ActivityFeedViewModel(
            username: "mobile",
            pageSize: 2,
            activityRepository: repository,
            onUnauthorized: {}
        )

        await viewModel.load()
        await viewModel.loadNextPageIfNeeded(currentItem: viewModel.items[0])

        XCTAssertEqual(repository.pageRequests.count, 1)
        XCTAssertEqual(viewModel.items.map(\.id), [1, 2])
        XCTAssertTrue(viewModel.hasMorePages)

        await viewModel.loadNextPageIfNeeded(currentItem: viewModel.items[1])

        XCTAssertEqual(viewModel.items.map(\.id), [1, 2, 3])
        XCTAssertFalse(viewModel.hasMorePages)
        XCTAssertEqual(repository.pageRequests, [
            ActivityPageRequest(username: "mobile", pageSize: 2, cursorLink: nil),
            ActivityPageRequest(username: "mobile", pageSize: 2, cursorLink: nextLink),
        ])
    }

    @MainActor
    func testActivityFeedViewModelRefreshReplacesItems() async {
        let repository = ScriptedPagedActivityRepository(results: [
            .success(ActivityCursorResponse(
                nextCursor: nil,
                previousCursor: nil,
                results: [activityItem(id: 1, title: "Old")]
            )),
            .success(ActivityCursorResponse(
                nextCursor: nil,
                previousCursor: nil,
                results: [activityItem(id: 4, title: "Fresh")]
            )),
        ])
        let viewModel = ActivityFeedViewModel(
            username: "mobile",
            activityRepository: repository,
            onUnauthorized: {}
        )

        await viewModel.load()
        await viewModel.refresh()

        XCTAssertEqual(viewModel.items.map(\.id), [4])
        XCTAssertEqual(repository.pageRequests.count, 2)
    }

    @MainActor
    func testActivityFeedViewModelRetriesFailedNextPage() async {
        let nextLink = "https://example.com/api/v1/users/mobile/activity/?cursor=retry-page"
        let repository = ScriptedPagedActivityRepository(results: [
            .success(ActivityCursorResponse(
                nextCursor: nextLink,
                previousCursor: nil,
                results: [activityItem(id: 1, title: "First")]
            )),
            .failure(URLError(.cannotConnectToHost)),
            .success(ActivityCursorResponse(
                nextCursor: nil,
                previousCursor: nil,
                results: [activityItem(id: 2, title: "Recovered")]
            )),
        ])
        let viewModel = ActivityFeedViewModel(
            username: "mobile",
            activityRepository: repository,
            onUnauthorized: {}
        )

        await viewModel.load()
        await viewModel.loadNextPage()

        XCTAssertNotNil(viewModel.nextPageErrorMessage)
        XCTAssertEqual(viewModel.items.map(\.id), [1])

        await viewModel.loadNextPage()

        XCTAssertNil(viewModel.nextPageErrorMessage)
        XCTAssertEqual(viewModel.items.map(\.id), [1, 2])
        XCTAssertEqual(repository.pageRequests.compactMap(\.cursorLink), [nextLink, nextLink])
    }

    @MainActor
    func testActivityFeedViewModelUnauthorizedCallsHandler() async {
        let repository = ScriptedPagedActivityRepository(results: [.failure(APIError.unauthorized)])
        var unauthorizedCount = 0
        let viewModel = ActivityFeedViewModel(
            username: "mobile",
            activityRepository: repository,
            onUnauthorized: { unauthorizedCount += 1 }
        )

        await viewModel.load()

        XCTAssertEqual(unauthorizedCount, 1)
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertTrue(viewModel.items.isEmpty)
    }

    func testActivityTimestampFormatterUsesCompactRelativeUnits() throws {
        let event = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-06-20T12:00:00Z"))

        XCTAssertEqual(ActivityTimestampFormatter.shortText(
            from: "2026-06-20T12:00:00Z",
            now: event.addingTimeInterval(30)
        ), "Now")
        XCTAssertEqual(ActivityTimestampFormatter.shortText(
            from: "2026-06-20T12:00:00Z",
            now: event.addingTimeInterval(2 * 3_600)
        ), "2h")
        XCTAssertEqual(ActivityTimestampFormatter.shortText(
            from: "2026-06-20T12:00:00Z",
            now: event.addingTimeInterval(3 * 86_400)
        ), "3d")
    }

    func testActivityShowsTheLogDateNotWhenItWasPosted() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 26, hour: 15)))

        XCTAssertEqual(ActivityTimestampFormatter.logDateText(from: "2026-10-26", now: now, calendar: calendar), "Today")
        XCTAssertEqual(ActivityTimestampFormatter.logDateText(from: "2026-10-25", now: now, calendar: calendar), "Yesterday")
        XCTAssertEqual(ActivityTimestampFormatter.logDateText(from: "2026-10-04", now: now, calendar: calendar), "Oct 4")
        XCTAssertEqual(ActivityTimestampFormatter.logDateText(from: "2019-05-04", now: now, calendar: calendar), "May 4, 2019")

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let backfilled = try decoder.decode(
            ActivityItem.self,
            from: Data(
                """
                {
                  "id": 7,
                  "type": "diary_created",
                  "created_at": "2026-10-26T14:00:00Z",
                  "consumed_at": "2019-05-04",
                  "actor": {"id": 1, "username": "mobile", "display_name": "Mobile", "avatar_url": null},
                  "media": null,
                  "person": null,
                  "object": {"type": "diary", "id": 7, "rating": "4.5", "liked": true}
                }
                """.utf8
            )
        )
        XCTAssertEqual(backfilled.consumedAt, "2019-05-04")
        XCTAssertEqual(ActivityTimestampFormatter.text(for: backfilled, now: now, calendar: calendar), "May 4, 2019")

        // An older server sends no log date: fall back to the posting time.
        let legacy = activityItem(id: 8, title: "Legacy", type: "diary_created")
        let posted = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-06-20T12:00:00Z"))
        XCTAssertEqual(ActivityTimestampFormatter.text(for: legacy, now: posted.addingTimeInterval(2 * 3_600)), "2h")
    }

    func testRecentSearchesKeepMediaTypeAndReadLegacyText() throws {
        let searches = [
            RecentSearch(text: "Halo", mediaType: "game"),
            RecentSearch(text: "Dune", mediaType: "book")
        ]
        let data = try JSONEncoder().encode(searches)
        let encoded = String(data: data, encoding: .utf8)!
        let decoded = RecentSearch.decodeList(from: encoded, fallbackMediaType: "movie")
        let legacy = RecentSearch.decodeList(from: "[\"Alien\"]", fallbackMediaType: "movie")

        XCTAssertEqual(decoded, searches)
        XCTAssertEqual(legacy, [RecentSearch(text: "Alien", mediaType: "movie")])
        XCTAssertTrue(RecentSearch(text: "HALO", mediaType: "game").matches(searches[0]))
        XCTAssertFalse(RecentSearch(text: "HALO", mediaType: "movie").matches(searches[0]))
    }

    @MainActor
    func testMediaLensStorePersistsSelectionAndIgnoresNoOp() {
        let defaults = UserDefaults(suiteName: "MediaLensStoreTests")!
        defaults.removeObject(forKey: MediaLensStore.persistenceKey)

        let store = MediaLensStore(defaults: defaults)
        XCTAssertEqual(store.selectedMediaType, "movie")

        store.setMediaType("game")
        store.setMediaType("game")

        XCTAssertEqual(store.selectedMediaType, "game")
        XCTAssertEqual(defaults.string(forKey: MediaLensStore.persistenceKey), "game")
        XCTAssertEqual(MediaLensStore(defaults: defaults).selectedMediaType, "game")

        defaults.removeObject(forKey: MediaLensStore.persistenceKey)
    }

    func testMediaDiscoverRequestBuildsQueryItems() {
        let request = MediaDiscoverRequest(
            mediaType: "game",
            source: "igdb",
            filter: .platform("PlayStation 5"),
            page: "2",
            pageSize: 24
        )
        let query = Dictionary(uniqueKeysWithValues: request.queryItems.map { ($0.name, $0.value) })

        XCTAssertEqual(query["media_type"]!, "game")
        XCTAssertEqual(query["source"]!, "igdb")
        XCTAssertEqual(query["platform"]!, "PlayStation 5")
        XCTAssertEqual(query["sort"]!, "vote_count")
        XCTAssertEqual(query["page"]!, "2")
        XCTAssertEqual(query["page_size"]!, "24")
        XCTAssertEqual(request.title, "PlayStation 5")
    }

    func testMediaFilterStateBuildsRepeatedQueryItems() {
        var filter = MediaFilterState()
        filter.sort = .releaseDate
        filter.direction = .desc
        filter.q = " dune "
        filter.year = 2024
        filter.releaseStatus = "released"
        filter.length = "feature"
        filter.genres = ["Drama", "Comedy"]
        filter.languages = ["English"]
        filter.platforms = ["PC", "PlayStation 5"]
        filter.excludedGenres = ["Horror"]
        filter.excludedLanguages = ["French"]
        filter.excludedPlatforms = ["Switch"]
        filter.hasReview = true

        let query = filter.queryItems(page: "3", mediaType: "movie")

        XCTAssertEqual(query.first { $0.name == "media_type" }?.value, "movie")
        XCTAssertEqual(query.first { $0.name == "q" }?.value, "dune")
        XCTAssertEqual(query.first { $0.name == "sort" }?.value, "release_date")
        XCTAssertEqual(query.first { $0.name == "direction" }?.value, "desc")
        XCTAssertEqual(query.first { $0.name == "release_status" }?.value, "released")
        XCTAssertEqual(query.first { $0.name == "length" }?.value, "feature")
        XCTAssertEqual(query.filter { $0.name == "genre" }.map(\.value), ["Drama", "Comedy"])
        XCTAssertEqual(query.first { $0.name == "language" }?.value, "English")
        XCTAssertEqual(query.filter { $0.name == "platform" }.map(\.value), ["PC", "PlayStation 5"])
        XCTAssertEqual(query.first { $0.name == "exclude_genre" }?.value, "Horror")
        XCTAssertEqual(query.first { $0.name == "exclude_language" }?.value, "French")
        XCTAssertEqual(query.first { $0.name == "exclude_platform" }?.value, "Switch")
        XCTAssertEqual(query.first { $0.name == "has_review" }?.value, "true")
        XCTAssertEqual(query.first { $0.name == "page" }?.value, "3")
    }

    func testMediaFilterStateCyclesFacetSelection() {
        var filter = MediaFilterState()

        filter.cycleFacet("Drama", include: \.genres, exclude: \.excludedGenres)
        XCTAssertEqual(filter.genres, ["Drama"])
        XCTAssertTrue(filter.excludedGenres.isEmpty)

        filter.cycleFacet("Drama", include: \.genres, exclude: \.excludedGenres)
        XCTAssertTrue(filter.genres.isEmpty)
        XCTAssertEqual(filter.excludedGenres, ["Drama"])

        filter.cycleFacet("Drama", include: \.genres, exclude: \.excludedGenres)
        XCTAssertTrue(filter.genres.isEmpty)
        XCTAssertTrue(filter.excludedGenres.isEmpty)
    }

    func testMediaDiscoverRequestBuildsBookDetailPillRequests() {
        let ref = MediaRef(itemId: nil, source: "openlibrary", mediaType: "book", mediaId: "OL27448M", seasonNumber: nil, episodeNumber: nil)
        let genre = MediaDiscoverRequest.detailPillRequest(ref: ref, filter: .genre("Fiction"))
        let year = MediaDiscoverRequest.detailPillRequest(ref: ref, filter: .year("1965"))
        let platform = MediaDiscoverRequest.detailPillRequest(ref: ref, filter: .platform("Kindle"))

        XCTAssertEqual(genre?.mediaType, "book")
        XCTAssertEqual(genre?.source, "openlibrary")
        XCTAssertEqual(genre?.filter, .genre("Fiction"))
        XCTAssertEqual(genre?.title, "Fiction")
        XCTAssertEqual(year?.mediaType, "book")
        XCTAssertEqual(year?.source, "openlibrary")
        XCTAssertEqual(year?.filter, .year("1965"))
        XCTAssertNil(platform)
    }

    func testMediaDiscoverRequestBuildsAnimeGenreDetailPillRequest() {
        let ref = MediaRef(
            itemId: nil,
            source: "mal",
            mediaType: "anime",
            mediaId: "5114",
            seasonNumber: nil,
            episodeNumber: nil
        )
        let genre = MediaDiscoverRequest.detailPillRequest(
            ref: ref,
            filter: .genre("Action")
        )
        let year = MediaDiscoverRequest.detailPillRequest(
            ref: ref,
            filter: .year("2009")
        )
        let platform = MediaDiscoverRequest.detailPillRequest(
            ref: ref,
            filter: .platform("TV")
        )
        let query = Dictionary(
            uniqueKeysWithValues: (genre?.queryItems ?? []).map {
                ($0.name, $0.value)
            }
        )

        XCTAssertEqual(genre?.mediaType, "anime")
        XCTAssertEqual(genre?.source, "mal")
        XCTAssertEqual(genre?.filter, .genre("Action"))
        XCTAssertEqual(genre?.title, "Action")
        XCTAssertEqual(query["media_type"]!, "anime")
        XCTAssertEqual(query["source"]!, "mal")
        XCTAssertEqual(query["genre"]!, "Action")
        XCTAssertEqual(query["sort"]!, "vote_count")
        XCTAssertNil(year)
        XCTAssertNil(platform)
    }

    func testMediaDiscoverRequestBuildsMangaGenreDetailPillRequests() {
        for source in ["mal", "mangaupdates"] {
            let ref = MediaRef(
                itemId: nil,
                source: source,
                mediaType: "manga",
                mediaId: source == "mal" ? "13" : "12345",
                seasonNumber: nil,
                episodeNumber: nil
            )
            let genre = MediaDiscoverRequest.detailPillRequest(
                ref: ref,
                filter: .genre("Drama")
            )
            let query = Dictionary(
                uniqueKeysWithValues: (genre?.queryItems ?? []).map {
                    ($0.name, $0.value)
                }
            )

            XCTAssertEqual(genre?.mediaType, "manga")
            XCTAssertEqual(genre?.source, "mal")
            XCTAssertEqual(genre?.filter, .genre("Drama"))
            XCTAssertEqual(genre?.title, "Drama")
            XCTAssertEqual(query["media_type"]!, "manga")
            XCTAssertEqual(query["source"]!, "mal")
            XCTAssertEqual(query["genre"]!, "Drama")
            XCTAssertEqual(query["sort"]!, "vote_count")
            XCTAssertNil(MediaDiscoverRequest.detailPillRequest(ref: ref, filter: .year("2001")))
            XCTAssertNil(MediaDiscoverRequest.detailPillRequest(ref: ref, filter: .platform("Print")))
        }
    }

    func testMediaDiscoverRequestBuildsMusicGenreDetailPillRequest() {
        let ref = MediaRef(
            itemId: nil,
            source: "musicbrainz",
            mediaType: "music",
            mediaId: "3bd76d40-7f0e-36b7-9348-91a33afee20e",
            seasonNumber: nil,
            episodeNumber: nil
        )
        let genre = MediaDiscoverRequest.detailPillRequest(
            ref: ref,
            filter: .genre("Industrial Rock")
        )
        let year = MediaDiscoverRequest.detailPillRequest(ref: ref, filter: .year("2007"))
        let platform = MediaDiscoverRequest.detailPillRequest(ref: ref, filter: .platform("Spotify"))
        let query = Dictionary(uniqueKeysWithValues: (genre?.queryItems ?? []).map { ($0.name, $0.value) })

        XCTAssertEqual(genre?.mediaType, "music")
        XCTAssertEqual(genre?.source, "musicbrainz")
        XCTAssertEqual(genre?.filter, .genre("Industrial Rock"))
        XCTAssertEqual(genre?.title, "Industrial Rock")
        XCTAssertEqual(query["media_type"]!, "music")
        XCTAssertEqual(query["source"]!, "musicbrainz")
        XCTAssertEqual(query["genre"]!, "Industrial Rock")
        XCTAssertEqual(query["sort"]!, "vote_count")
        XCTAssertNil(year)
        XCTAssertNil(platform)
    }

    func testMediaDiscoverRequestMapsSeasonDetailPillsToTV() {
        let ref = MediaRef(itemId: nil, source: "tmdb", mediaType: "season", mediaId: "1399", seasonNumber: 1, episodeNumber: nil)
        let genre = MediaDiscoverRequest.detailPillRequest(ref: ref, filter: .genre("Fantasy"))
        let year = MediaDiscoverRequest.detailPillRequest(ref: ref, filter: .year("2011"))
        let platform = MediaDiscoverRequest.detailPillRequest(ref: ref, filter: .platform("Netflix"))
        let query = Dictionary(uniqueKeysWithValues: (genre?.queryItems ?? []).map { ($0.name, $0.value) })

        XCTAssertEqual(genre?.mediaType, "tv")
        XCTAssertEqual(genre?.source, "tmdb")
        XCTAssertEqual(genre?.filter, .genre("Fantasy"))
        XCTAssertEqual(genre?.title, "Fantasy")
        XCTAssertEqual(year?.mediaType, "tv")
        XCTAssertEqual(year?.filter, .year("2011"))
        XCTAssertNil(platform)
        XCTAssertEqual(query["media_type"]!, "tv")
        XCTAssertNil(query["season_number"])
    }

    func testAuthTokenDecoding() throws {
        let data = """
        {
          "access": "access-token",
          "refresh": "refresh-token",
          "user": {
            "id": 1,
            "username": "mobile",
            "display_name": "Mobile User",
            "is_private": false
          }
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder.api.decode(AuthTokenResponse.self, from: data)

        XCTAssertEqual(response.access, "access-token")
        XCTAssertEqual(response.refresh, "refresh-token")
        XCTAssertEqual(response.user.displayName, "Mobile User")
    }

    func testSettingsRequestsEncodeSnakeCase() throws {
        let profile = ProfileUpdateRequest(
            username: "mika",
            displayName: "Mika",
            bio: "Bio",
            pronouns: "they/them",
            location: "Portland",
            isPrivate: true
        )
        let preferences = PreferencesUpdateRequest(
            enabledMediaTypes: ["movie", "book"],
            dateFormat: "Y-m-d",
            timeFormat: "H:i",
            weekStartDay: "monday",
            quickWatchDate: "current_date",
            releaseNotificationsEnabled: false,
            dailyDigestEnabled: true
        )

        let profileJSON = try JSONSerialization.jsonObject(with: JSONEncoder.api.encode(profile)) as! [String: Any]
        let preferencesJSON = try JSONSerialization.jsonObject(with: JSONEncoder.api.encode(preferences)) as! [String: Any]

        XCTAssertEqual(profileJSON["display_name"] as? String, "Mika")
        XCTAssertEqual(profileJSON["is_private"] as? Bool, true)
        XCTAssertEqual(preferencesJSON["enabled_media_types"] as? [String], ["movie", "book"])
        XCTAssertEqual(preferencesJSON["week_start_day"] as? String, "monday")
        XCTAssertEqual(preferencesJSON["daily_digest_enabled"] as? Bool, true)
    }

    func testMetaResponseDecodesSettingsOptions() throws {
        let data = """
        {
          "version": "v1",
          "media_types": ["movie", "book"],
          "sources": {},
          "status_choices": [],
          "source_choices": [],
          "date_formats": [{ "value": "Y-m-d", "label": "2026-01-18 (ISO)" }],
          "time_formats": [{ "value": "H:i", "label": "14:30 (24-hour)" }],
          "week_start_days": [{ "value": "monday", "label": "Monday" }],
          "quick_watch_dates": [{ "value": "current_date", "label": "Current Date" }]
        }
        """.data(using: .utf8)!

        let meta = try JSONDecoder.api.decode(MetaResponse.self, from: data)

        XCTAssertEqual(meta.settingsOptions?.dateFormats.first?.value, "Y-m-d")
        XCTAssertEqual(meta.settingsOptions?.timeFormats.first?.label, "14:30 (24-hour)")
        XCTAssertEqual(meta.settingsOptions?.weekStartDays.first?.value, "monday")
        XCTAssertEqual(meta.settingsOptions?.quickWatchDates.first?.label, "Current Date")
    }

    @MainActor
    func testProfileSettingsViewModelSavesProfilePatch() async {
        let profile = profileFixture(enabledMediaTypes: ["movie"])
        let repository = RecordingProfileRepository(profile: profile)
        let viewModel = ProfileSettingsViewModel(
            profileRepository: repository,
            mediaRepository: FakeMediaRepository(),
            onUnauthorized: {}
        )
        viewModel.load(profile: profile)
        viewModel.displayName = "Updated"
        viewModel.username = "updated"

        let updated = await viewModel.saveProfile()

        XCTAssertEqual(repository.profileRequests.first?.displayName, "Updated")
        XCTAssertEqual(repository.profileRequests.first?.username, "updated")
        XCTAssertEqual(updated?.displayName, "Updated")
        XCTAssertEqual(viewModel.profile?.username, "updated")
    }

    @MainActor
    func testProfileSettingsKeepsAndSavesWhatsTypedWhileASaveIsOnItsWay() async {
        let profile = profileFixture(enabledMediaTypes: ["movie"])
        let repository = RecordingProfileRepository(profile: profile)
        repository.holdsProfileUpdates = true
        let viewModel = ProfileSettingsViewModel(
            profileRepository: repository,
            mediaRepository: FakeMediaRepository(),
            onUnauthorized: {}
        )
        viewModel.load(profile: profile)
        viewModel.displayName = "Updated"

        // The name's field is left and saves; while that save is on its way, the location is typed and left too.
        let firstSave = Task { await viewModel.saveTypedChanges() }
        while repository.profileRequests.isEmpty { await Task.yield() }
        viewModel.location = "Lisbon"
        let askedDuringSave = await viewModel.saveTypedChanges()
        repository.releaseProfileUpdates()
        let saved = await firstSave.value

        XCTAssertNil(askedDuringSave)
        XCTAssertEqual(repository.profileRequests.map(\.location), ["", "Lisbon"])
        XCTAssertEqual(viewModel.location, "Lisbon")
        XCTAssertEqual(saved?.location, "Lisbon")
        XCTAssertFalse(viewModel.hasProfileChanges)
    }

    @MainActor
    func testProfileSettingsTypedSaveLeavesTheSwitchesToTheirOwnSaves() async {
        let profile = profileFixture(enabledMediaTypes: ["movie"])
        let repository = RecordingProfileRepository(profile: profile)
        let viewModel = ProfileSettingsViewModel(
            profileRepository: repository,
            mediaRepository: FakeMediaRepository(),
            onUnauthorized: {}
        )
        viewModel.load(profile: profile)
        viewModel.location = "Lisbon"
        // The private switch has moved and its own save is still on its way.
        viewModel.isPrivate = true

        let saved = await viewModel.saveTypedChanges()

        XCTAssertEqual(repository.profileRequests.map(\.isPrivate), [nil])
        XCTAssertEqual(saved?.location, "Lisbon")
        XCTAssertTrue(viewModel.isPrivate)
    }

    @MainActor
    func testProfileSettingsSaysWhyWhatWasTypedDidntSaveOnceThePageIsLeft() async {
        let profile = profileFixture(enabledMediaTypes: ["movie"])
        let repository = RecordingProfileRepository(profile: profile)
        repository.profileFailure = URLError(.notConnectedToInternet)
        let viewModel = ProfileSettingsViewModel(
            profileRepository: repository,
            mediaRepository: FakeMediaRepository(),
            onUnauthorized: {}
        )
        viewModel.load(profile: profile)
        viewModel.isProfilePageShown = true
        viewModel.location = "Lisbon"

        await viewModel.saveTypedChanges()
        XCTAssertNil(viewModel.unsavedProfileMessage, "On the page, its own note says why")

        viewModel.isProfilePageShown = false
        await viewModel.saveTypedChanges()
        XCTAssertNotNil(viewModel.unsavedProfileMessage)
        XCTAssertEqual(viewModel.location, "Lisbon")
    }

    @MainActor
    func testProfileSettingsTypingTheSavedUsernameBackClearsItsNote() async {
        let profile = profileFixture(enabledMediaTypes: ["movie"])
        let repository = RecordingProfileRepository(profile: profile)
        repository.profileFailure = APIError.httpStatus(400, #"{"username":["A user with that username already exists."]}"#)
        let viewModel = ProfileSettingsViewModel(
            profileRepository: repository,
            mediaRepository: FakeMediaRepository(),
            onUnauthorized: {}
        )
        viewModel.load(profile: profile)
        viewModel.isProfilePageShown = true
        viewModel.username = "taken"
        await viewModel.saveTypedChanges()
        XCTAssertNotNil(viewModel.fieldErrors["username"])

        viewModel.username = profile.username
        await viewModel.saveTypedChanges()
        XCTAssertTrue(viewModel.fieldErrors.isEmpty)
        XCTAssertNil(viewModel.errorMessage, "Nor does it move to the page's alert")
    }

    @MainActor
    func testProfileSettingsMediaSwitchesSaveOneAtATimeAndEndAsThePageShows() async {
        let profile = profileFixture(enabledMediaTypes: ["book", "movie", "tv"])
        let repository = RecordingProfileRepository(profile: profile)
        repository.holdsProfileUpdates = true
        let viewModel = ProfileSettingsViewModel(
            profileRepository: repository,
            mediaRepository: FakeMediaRepository(),
            onUnauthorized: {}
        )
        viewModel.load(profile: profile)

        // TV goes off, and while that save is on its way, Books too.
        let firstSave = Task { await viewModel.setMediaType("tv", enabled: false) }
        while repository.preferenceRequests.isEmpty { await Task.yield() }
        let movedDuringSave = await viewModel.setMediaType("book", enabled: false)
        repository.releaseProfileUpdates()
        let saved = await firstSave.value

        XCTAssertNil(movedDuringSave)
        XCTAssertEqual(repository.preferenceRequests.map(\.enabledMediaTypes), [["book", "movie"], ["movie"]])
        XCTAssertEqual(viewModel.enabledMediaTypes, ["movie"])
        XCTAssertEqual(saved?.preferences.enabledMediaTypes, ["movie"])
    }

    @MainActor
    func testProfileSettingsPrivateSwitchSavesOneAtATimeAndEndsAsThePageShows() async {
        let profile = profileFixture(enabledMediaTypes: ["movie"])
        let repository = RecordingProfileRepository(profile: profile)
        repository.holdsProfileUpdates = true
        let viewModel = ProfileSettingsViewModel(
            profileRepository: repository,
            mediaRepository: FakeMediaRepository(),
            onUnauthorized: {}
        )
        viewModel.load(profile: profile)

        let firstSave = Task { await viewModel.setPrivate(true) }
        while repository.profileRequests.isEmpty { await Task.yield() }
        let movedDuringSave = await viewModel.setPrivate(false)
        repository.releaseProfileUpdates()
        let saved = await firstSave.value

        XCTAssertNil(movedDuringSave)
        XCTAssertEqual(repository.profileRequests.map(\.isPrivate), [true, false])
        XCTAssertFalse(viewModel.isPrivate)
        XCTAssertEqual(saved?.isPrivate, false)
    }

    @MainActor
    func testProfileSettingsLoadsAndSavesMusicPreferenceFromMeta() async throws {
        let profile = profileFixture(enabledMediaTypes: ["movie"])
        let repository = RecordingProfileRepository(profile: profile)
        let meta = try JSONDecoder.api.decode(MetaResponse.self, from: Data("""
        {
          "version": "v1",
          "media_types": ["movie", "music"],
          "sources": {},
          "status_choices": [],
          "source_choices": []
        }
        """.utf8))
        let viewModel = ProfileSettingsViewModel(
            profileRepository: repository,
            mediaRepository: FakeMediaRepository(metaResponse: meta),
            onUnauthorized: {}
        )
        viewModel.load(profile: profile)

        await viewModel.loadOptions()
        let enabled = await viewModel.setMediaType("music", enabled: true)
        let disabled = await viewModel.setMediaType("music", enabled: false)

        XCTAssertEqual(viewModel.mediaTypes, ["movie", "music"])
        XCTAssertEqual(repository.preferenceRequests.map(\.enabledMediaTypes), [
            ["movie", "music"],
            ["movie"]
        ])
        XCTAssertEqual(enabled?.preferences.enabledMediaTypes, ["movie", "music"])
        XCTAssertEqual(disabled?.preferences.enabledMediaTypes, ["movie"])
    }

    @MainActor
    func testProfileSettingsKeepsSavedPreferencesWhenRootReappearsWithStaleProfile() async {
        let profile = profileFixture(enabledMediaTypes: ["movie"])
        let repository = RecordingProfileRepository(profile: profile)
        let viewModel = ProfileSettingsViewModel(
            profileRepository: repository,
            mediaRepository: FakeMediaRepository(),
            onUnauthorized: {}
        )
        viewModel.loadIfNeeded(profile: profile)
        _ = await viewModel.setMediaType("tv", enabled: true)

        // Popping back to the Settings root runs its task again with the profile Settings opened with.
        viewModel.loadIfNeeded(profile: profile)

        XCTAssertEqual(viewModel.enabledMediaTypes, ["movie", "tv"])
        XCTAssertEqual(viewModel.profile?.preferences.enabledMediaTypes, ["movie", "tv"])
    }

    @MainActor
    func testProfileSettingsFillsInWhenOpenedBeforeProfileLoaded() {
        let profile = profileFixture(enabledMediaTypes: ["movie", "tv"])
        let viewModel = ProfileSettingsViewModel(
            profileRepository: RecordingProfileRepository(profile: profile),
            mediaRepository: FakeMediaRepository(),
            onUnauthorized: {}
        )

        // Settings can open before the Profile page has loaded the profile.
        viewModel.loadIfNeeded(profile: nil)
        XCTAssertTrue(viewModel.enabledMediaTypes.isEmpty)

        viewModel.loadIfNeeded(profile: profile)

        XCTAssertEqual(viewModel.enabledMediaTypes, ["movie", "tv"])
        XCTAssertEqual(viewModel.profile?.id, profile.id)
    }

    @MainActor
    func testProfileSettingsSavesTheCroppedAvatarAndKeepsTheOldOneWhenItFails() async throws {
        let profile = profileFixture(enabledMediaTypes: ["movie"])
        let repository = RecordingProfileRepository(profile: profile)
        let viewModel = ProfileSettingsViewModel(
            profileRepository: repository,
            mediaRepository: FakeMediaRepository(),
            onUnauthorized: {}
        )
        viewModel.load(profile: profile)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        let picture = try XCTUnwrap(AvatarPicture(image: UIGraphicsImageRenderer(
            size: CGSize(width: 8, height: 8),
            format: format
        ).image { $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }))

        repository.avatarFailure = URLError(.notConnectedToInternet)
        let failed = await viewModel.saveAvatar(picture)

        XCTAssertNil(failed)
        XCTAssertNil(viewModel.pickedAvatar)
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.profile?.avatarUrl, profile.avatarUrl)

        repository.avatarFailure = nil
        let updated = await viewModel.saveAvatar(picture)

        XCTAssertEqual(repository.avatarUploads.map(\.fileName), ["avatar.jpg"])
        XCTAssertEqual(repository.avatarUploads.first?.mimeType, "image/jpeg")
        XCTAssertEqual(repository.avatarUploads.first?.data, picture.data)
        XCTAssertEqual(updated?.avatarUrl, "https://example.com/avatar.jpg")
        XCTAssertIdentical(viewModel.pickedAvatar, picture.image)
        XCTAssertNil(viewModel.errorMessage)
    }

    func testImportModeRawValuesMatchAPI() {
        XCTAssertEqual(ImportMode.new.rawValue, "new")
        XCTAssertEqual(ImportMode.overwrite.rawValue, "overwrite")
    }

    func testImportResponsesDecodeSnakeCase() throws {
        let queueData = """
        {
          "task_id": "letterboxd-task",
          "status": "queued"
        }
        """.data(using: .utf8)!
        let statusData = """
        {
          "task_id": "letterboxd-task",
          "task_name": "Import from Letterboxd",
          "status": "SUCCESS",
          "date_created": "2026-06-22T12:00:00Z",
          "date_done": "2026-06-22T12:01:00Z",
          "result": "Imported 1 Movie."
        }
        """.data(using: .utf8)!

        let queue = try JSONDecoder.api.decode(ImportQueueResponse.self, from: queueData)
        let status = try JSONDecoder.api.decode(ImportTaskStatus.self, from: statusData)

        XCTAssertEqual(queue.taskId, "letterboxd-task")
        XCTAssertEqual(queue.status, "queued")
        XCTAssertEqual(status.taskId, "letterboxd-task")
        XCTAssertEqual(status.taskName, "Import from Letterboxd")
        XCTAssertEqual(status.status, "SUCCESS")
        XCTAssertEqual(status.result, "Imported 1 Movie.")
    }

    @MainActor
    func testLetterboxdImportCoordinatorTransitionsToSuccess() async throws {
        let defaults = isolatedDefaults("LetterboxdImportCoordinatorTransitions")
        let repository = ScriptedLetterboxdImportRepository(statuses: [
            ImportTaskStatus(taskId: "task-1", taskName: nil, status: "SUCCESS", dateCreated: nil, dateDone: nil, result: "Imported 3 movies.")
        ])
        let coordinator = LetterboxdImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )
        let fileURL = try makeTemporaryZip()
        var notifiedTaskId: String?
        let observer = NotificationCenter.default.addObserver(
            forName: .letterboxdImportDidSucceed,
            object: nil,
            queue: nil,
        ) { notification in
            notifiedTaskId = notification.userInfo?["taskId"] as? String
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
        }

        XCTAssertEqual(coordinator.phase, .idle)

        coordinator.startImport(fileURL: fileURL, mode: .new)

        try await waitUntil {
            if case let .uploading(fileName, progress) = coordinator.phase {
                return fileName == fileURL.lastPathComponent && progress == 1
            }
            return false
        }

        try await waitUntil {
            if case let .processing(taskId, _, _) = coordinator.phase {
                return taskId == "task-1"
            }
            return false
        }

        try await waitUntil {
            coordinator.phase == .succeeded(message: "Imported 3 movies.")
        }

        XCTAssertEqual(repository.queuedFileName, fileURL.lastPathComponent)
        XCTAssertEqual(repository.queuedMode, .new)
        XCTAssertEqual(repository.statusRequests, ["task-1"])
        XCTAssertEqual(notifiedTaskId, "task-1")
    }

    /// The first upload may have reached the server, so its retry has to be recognizable as the same import.
    @MainActor
    func testLetterboxdImportRetriesAnUnansweredUploadUnderTheSameID() async throws {
        let defaults = isolatedDefaults("LetterboxdImportUploadID")
        let repository = ScriptedLetterboxdImportRepository(statuses: [
            ImportTaskStatus(taskId: "task-1", taskName: nil, status: "SUCCESS", dateCreated: nil, dateDone: nil, result: "Imported 1 movie.")
        ])
        repository.lostAnswers = 2
        let coordinator = LetterboxdImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )
        let fileURL = try makeTemporaryZip()
        func hasFailed(_ coordinator: LetterboxdImportCoordinator) -> Bool {
            if case .failed = coordinator.phase { return true }
            return false
        }

        coordinator.startImport(fileURL: fileURL, mode: .new)
        try await waitUntil { hasFailed(coordinator) }

        // The same file picked again after a relaunch is the same import.
        let relaunched = LetterboxdImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )
        relaunched.startImport(fileURL: fileURL, mode: .new)
        try await waitUntil { hasFailed(relaunched) }
        relaunched.retryLastImport()
        try await waitUntil { relaunched.phase == .succeeded(message: "Imported 1 movie.") }

        XCTAssertEqual(repository.uploadIds.count, 3)
        XCTAssertEqual(Set(repository.uploadIds).count, 1)

        // It's done: importing the file again is a new import, on purpose.
        relaunched.startImport(fileURL: fileURL, mode: .new)
        try await waitUntil { repository.uploadIds.count == 4 }
        XCTAssertEqual(Set(repository.uploadIds).count, 2)
    }

    @MainActor
    func testAnImportUploadKeepsItsIDOnlyWhileItIsTheSameRequest() {
        let key = ImportUploadKey(source: "goodreads", defaults: isolatedDefaults("ImportUploadKey"))
        let file = Data("books".utf8)
        let first = key.id(fileData: file, mode: .new, answers: ["owned": "Completed", "lent": "Paused"])

        XCTAssertEqual(key.id(fileData: file, mode: .new, answers: ["lent": "Paused", "owned": "Completed"]), first)
        XCTAssertNotEqual(key.id(fileData: file, mode: .new, answers: ["lent": "Paused", "owned": "Planning"]), first)

        let plain = key.id(fileData: file, mode: .new)
        XCTAssertNotEqual(key.id(fileData: file, mode: .overwrite), plain)
        XCTAssertNotEqual(key.id(fileData: Data("other books".utf8), mode: .new), plain)

        let last = key.id(fileData: file, mode: .new)
        key.forget()
        XCTAssertNotEqual(key.id(fileData: file, mode: .new), last)
    }

    @MainActor
    func testLetterboxdImportDeletesDownloadedExportOnceItSucceeds() async throws {
        let coordinator = LetterboxdImportCoordinator(
            importRepository: ScriptedLetterboxdImportRepository(statuses: [
                ImportTaskStatus(taskId: "task-1", taskName: nil, status: "SUCCESS", dateCreated: nil, dateDone: nil, result: "Imported 1 movie.")
            ]),
            defaults: isolatedDefaults("LetterboxdImportDeletesExportOnSuccess"),
            pollInterval: .milliseconds(10),
            timeout: 5
        )
        try Data("PK".utf8).write(to: LetterboxdExport.fileURL)

        coordinator.startImport(fileURL: LetterboxdExport.fileURL, mode: .new)
        try await waitUntil { coordinator.phase == .succeeded(message: "Imported 1 movie.") }

        XCTAssertFalse(FileManager.default.fileExists(atPath: LetterboxdExport.fileURL.path()))
    }

    @MainActor
    func testLetterboxdImportKeepsDownloadedExportForTryAgain() async throws {
        let coordinator = LetterboxdImportCoordinator(
            importRepository: ScriptedLetterboxdImportRepository(statuses: [
                ImportTaskStatus(taskId: "task-1", taskName: nil, status: "FAILURE", dateCreated: nil, dateDone: nil, result: "It failed.")
            ]),
            defaults: isolatedDefaults("LetterboxdImportKeepsExportOnFailure"),
            pollInterval: .milliseconds(10),
            timeout: 5
        )
        try Data("PK".utf8).write(to: LetterboxdExport.fileURL)

        coordinator.startImport(fileURL: LetterboxdExport.fileURL, mode: .new)
        try await waitUntil { coordinator.phase == .failed(message: "It failed.") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: LetterboxdExport.fileURL.path()))

        coordinator.cancelUploadFailure()
        XCTAssertFalse(FileManager.default.fileExists(atPath: LetterboxdExport.fileURL.path()))
    }

    @MainActor
    func testAnImportTheServerMarkedFailedStopsWhileItsTaskStillSaysRunning() async throws {
        // A deploy restarted the worker mid-import: the task never finishes, and the server's record says it stopped.
        let stopped = ImportRun(id: 7, source: "letterboxd", mode: "new", status: "failed", createdAt: "2026-12-12T10:00:00Z", message: "This import stopped.")
        let coordinator = LetterboxdImportCoordinator(
            importRepository: ScriptedLetterboxdImportRepository(statuses: [
                ImportTaskStatus(taskId: "task-1", taskName: nil, status: "STARTED", dateCreated: nil, dateDone: nil, result: nil, run: stopped)
            ]),
            defaults: isolatedDefaults("LetterboxdImportStopsOnFailedRun"),
            pollInterval: .milliseconds(10),
            timeout: 5
        )

        let fileURL = try makeTemporaryZip()
        coordinator.startImport(fileURL: fileURL, mode: .new)

        try await waitUntil { coordinator.phase == .failed(message: "This import stopped.") }
    }

    @MainActor
    func testClearingLetterboxdImportDeletesDownloadedExport() throws {
        let coordinator = LetterboxdImportCoordinator(
            importRepository: ScriptedLetterboxdImportRepository(statuses: []),
            defaults: isolatedDefaults("LetterboxdImportClearDeletesExport")
        )
        try Data("PK".utf8).write(to: LetterboxdExport.fileURL)

        coordinator.clearFinishedJob()

        XCTAssertFalse(FileManager.default.fileExists(atPath: LetterboxdExport.fileURL.path()))
    }

    @MainActor
    func testRelaunchingDeletesALeftoverExportUnlessAnImportIsRunning() throws {
        try Data("PK".utf8).write(to: LetterboxdExport.fileURL)
        let running = isolatedDefaults("LetterboxdImportRelaunchWithJob")
        running.set("task-1", forKey: "letterboxdImport.taskId")
        running.set(ImportMode.new.rawValue, forKey: "letterboxdImport.mode")
        running.set(Date().timeIntervalSince1970, forKey: "letterboxdImport.startedAt")

        _ = LetterboxdImportCoordinator(importRepository: ScriptedLetterboxdImportRepository(statuses: []), defaults: running)
        XCTAssertTrue(FileManager.default.fileExists(atPath: LetterboxdExport.fileURL.path()))

        _ = LetterboxdImportCoordinator(
            importRepository: ScriptedLetterboxdImportRepository(statuses: []),
            defaults: isolatedDefaults("LetterboxdImportRelaunchWithoutJob")
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: LetterboxdExport.fileURL.path()))
    }

    @MainActor
    func testLetterboxdImportCoordinatorPersistsAndResumesTask() async throws {
        let defaults = isolatedDefaults("LetterboxdImportCoordinatorPersistence")
        let repository = ScriptedLetterboxdImportRepository(statuses: [
            ImportTaskStatus(taskId: "task-2", taskName: nil, status: "PENDING", dateCreated: nil, dateDone: nil, result: nil)
        ])
        let coordinator = LetterboxdImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .seconds(60),
            timeout: 5
        )

        coordinator.startImport(fileURL: try makeTemporaryZip(), mode: .overwrite)

        try await waitUntil {
            if case let .processing(taskId, _, _) = coordinator.phase {
                return taskId == "task-2"
            }
            return false
        }

        let resumed = LetterboxdImportCoordinator(
            importRepository: ScriptedLetterboxdImportRepository(statuses: []),
            defaults: defaults,
            pollInterval: .seconds(60),
            timeout: 5
        )
        resumed.resumeIfNeeded()

        guard case let .processing(taskId, _, _) = resumed.phase else {
            XCTFail("Expected persisted task to resume.")
            return
        }
        XCTAssertEqual(taskId, "task-2")

        coordinator.clearFinishedJob()
        resumed.clearFinishedJob()
    }

    @MainActor
    func testStoryGraphImportCoordinatorTransitionsToSuccess() async throws {
        let defaults = isolatedDefaults("StoryGraphImportCoordinatorTransitions")
        let repository = ScriptedStoryGraphImportRepository(statuses: [
            ImportTaskStatus(taskId: "storygraph-task-1", taskName: nil, status: "SUCCESS", dateCreated: nil, dateDone: nil, result: "Imported 3 books.")
        ])
        let coordinator = StoryGraphImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )
        let fileURL = try makeTemporaryCSV()
        var notifiedTaskId: String?
        let observer = NotificationCenter.default.addObserver(
            forName: .storygraphImportDidSucceed,
            object: nil,
            queue: nil,
        ) { notification in
            notifiedTaskId = notification.userInfo?["taskId"] as? String
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
        }

        coordinator.startImport(fileURL: fileURL, mode: .new)

        try await waitUntil {
            if case let .uploading(fileName, progress) = coordinator.phase {
                return fileName == fileURL.lastPathComponent && progress == 1
            }
            return false
        }

        try await waitUntil {
            if case let .processing(taskId, _, _) = coordinator.phase {
                return taskId == "storygraph-task-1"
            }
            return false
        }

        try await waitUntil {
            coordinator.phase == .succeeded(message: "Imported 3 books.")
        }

        XCTAssertEqual(repository.queuedFileName, fileURL.lastPathComponent)
        XCTAssertEqual(repository.queuedMode, .new)
        XCTAssertEqual(repository.statusRequests, ["storygraph-task-1"])
        XCTAssertEqual(notifiedTaskId, "storygraph-task-1")
    }

    @MainActor
    func testStoryGraphImportCoordinatorPersistsAndResumesTask() async throws {
        let defaults = isolatedDefaults("StoryGraphImportCoordinatorPersistence")
        let repository = ScriptedStoryGraphImportRepository(statuses: [
            ImportTaskStatus(taskId: "storygraph-task-2", taskName: nil, status: "PENDING", dateCreated: nil, dateDone: nil, result: nil)
        ])
        let coordinator = StoryGraphImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .seconds(60),
            timeout: 5
        )

        coordinator.startImport(fileURL: try makeTemporaryCSV(), mode: .overwrite)

        try await waitUntil {
            if case let .processing(taskId, _, _) = coordinator.phase {
                return taskId == "storygraph-task-2"
            }
            return false
        }

        let resumed = StoryGraphImportCoordinator(
            importRepository: ScriptedStoryGraphImportRepository(statuses: []),
            defaults: defaults,
            pollInterval: .seconds(60),
            timeout: 5
        )
        resumed.resumeIfNeeded()

        guard case let .processing(taskId, _, _) = resumed.phase else {
            XCTFail("Expected persisted task to resume.")
            return
        }
        XCTAssertEqual(taskId, "storygraph-task-2")

        coordinator.clearFinishedJob()
        resumed.clearFinishedJob()
    }

    @MainActor
    func testMarginsImportCoordinatorTransitionsToSuccessWithTheWholeMessage() async throws {
        let defaults = isolatedDefaults("MarginsImportCoordinatorTransitions")
        // The finished message lists every book the import couldn't match, one per line; none of it is dropped.
        let message = "Imported 3 books.\nCouldn't match 2 books:\nThe Left Hand of Darkness\nPiranesi"
        let repository = ScriptedMarginsImportRepository(statuses: [
            ImportTaskStatus(taskId: "margins-task-1", taskName: "Import from Margins", status: "SUCCESS", dateCreated: nil, dateDone: nil, result: message)
        ])
        let coordinator = MarginsImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )
        let fileURL = try makeTemporaryMarginsCSV()
        var notifiedTaskId: String?
        let observer = NotificationCenter.default.addObserver(
            forName: .marginsImportDidSucceed,
            object: nil,
            queue: nil,
        ) { notification in
            notifiedTaskId = notification.userInfo?["taskId"] as? String
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
        }

        coordinator.startImport(fileURL: fileURL, mode: .new)

        try await waitUntil {
            if case let .uploading(fileName, progress) = coordinator.phase {
                return fileName == fileURL.lastPathComponent && progress == 1
            }
            return false
        }

        try await waitUntil {
            if case let .processing(taskId, _, _) = coordinator.phase {
                return taskId == "margins-task-1"
            }
            return false
        }

        try await waitUntil {
            coordinator.phase == .succeeded(message: message)
        }

        XCTAssertEqual(repository.queuedFileName, fileURL.lastPathComponent)
        XCTAssertEqual(repository.queuedMode, .new)
        XCTAssertEqual(repository.statusRequests, ["margins-task-1"])
        XCTAssertEqual(notifiedTaskId, "margins-task-1")
        XCTAssertFalse(coordinator.canCheckStatus, "a finished job isn't kept for resuming")
    }

    @MainActor
    func testMarginsImportCoordinatorPersistsAndResumesTask() async throws {
        let defaults = isolatedDefaults("MarginsImportCoordinatorPersistence")
        let repository = ScriptedMarginsImportRepository(statuses: [
            ImportTaskStatus(taskId: "margins-task-2", taskName: nil, status: "PENDING", dateCreated: nil, dateDone: nil, result: nil)
        ])
        let coordinator = MarginsImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .seconds(60),
            timeout: 5
        )

        coordinator.startImport(fileURL: try makeTemporaryMarginsCSV(), mode: .overwrite)

        try await waitUntil {
            if case let .processing(taskId, _, _) = coordinator.phase {
                return taskId == "margins-task-2"
            }
            return false
        }
        XCTAssertEqual(repository.queuedMode, .overwrite)

        let resumed = MarginsImportCoordinator(
            importRepository: ScriptedMarginsImportRepository(statuses: []),
            defaults: defaults,
            pollInterval: .seconds(60),
            timeout: 5
        )
        resumed.resumeIfNeeded()

        guard case let .processing(taskId, _, _) = resumed.phase else {
            XCTFail("Expected persisted task to resume.")
            return
        }
        XCTAssertEqual(taskId, "margins-task-2")

        coordinator.clearFinishedJob()
        resumed.clearFinishedJob()
    }

    @MainActor
    func testMarginsImportCoordinatorSurfacesTaskFailure() async throws {
        let defaults = isolatedDefaults("MarginsImportCoordinatorFailure")
        let repository = ScriptedMarginsImportRepository(statuses: [
            ImportTaskStatus(taskId: "margins-task-failure", taskName: nil, status: "FAILURE", dateCreated: nil, dateDone: nil, result: "Margins import could not be completed.")
        ])
        let coordinator = MarginsImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )

        coordinator.startImport(fileURL: try makeTemporaryMarginsCSV(), mode: .new)

        try await waitUntil {
            coordinator.phase == .failed(message: "Margins import could not be completed.")
        }

        XCTAssertEqual(repository.statusRequests, ["margins-task-failure"])
        XCTAssertFalse(coordinator.canCheckStatus)
    }

    @MainActor
    func testMarginsImportCoordinatorRejectsZipFile() async throws {
        let defaults = isolatedDefaults("MarginsImportCoordinatorInvalidExtension")
        let repository = ScriptedMarginsImportRepository(statuses: [])
        let coordinator = MarginsImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )

        coordinator.startImport(fileURL: try makeTemporaryZip(), mode: .new)

        try await waitUntil {
            coordinator.phase == .failed(message: "Please upload the .csv export from Margins, not a ZIP file.")
        }

        XCTAssertNil(repository.queuedFileName)
        XCTAssertTrue(repository.statusRequests.isEmpty)
    }

    @MainActor
    func testGoodreadsImportCoordinatorTransitionsToSuccess() async throws {
        let defaults = isolatedDefaults("GoodreadsImportCoordinatorTransitions")
        let repository = ScriptedGoodreadsImportRepository(statuses: [
            ImportTaskStatus(taskId: "goodreads-task-1", taskName: nil, status: "SUCCESS", dateCreated: nil, dateDone: nil, result: "Imported 3 books.")
        ])
        let coordinator = GoodreadsImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )
        let fileURL = try makeTemporaryGoodreadsCSV()
        var notifiedTaskId: String?
        let observer = NotificationCenter.default.addObserver(
            forName: .goodreadsImportDidSucceed,
            object: nil,
            queue: nil,
        ) { notification in
            notifiedTaskId = notification.userInfo?["taskId"] as? String
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
        }

        coordinator.startImport(fileURL: fileURL, mode: .new)

        try await waitUntil {
            if case let .uploading(fileName, progress) = coordinator.phase {
                return fileName == fileURL.lastPathComponent && progress == 1
            }
            return false
        }

        try await waitUntil {
            if case let .processing(taskId, _, _) = coordinator.phase {
                return taskId == "goodreads-task-1"
            }
            return false
        }

        try await waitUntil {
            coordinator.phase == .succeeded(message: "Imported 3 books.")
        }

        XCTAssertEqual(repository.queuedFileName, fileURL.lastPathComponent)
        XCTAssertEqual(repository.queuedMode, .new)
        XCTAssertEqual(repository.statusRequests, ["goodreads-task-1"])
        XCTAssertEqual(notifiedTaskId, "goodreads-task-1")
    }

    @MainActor
    func testGoodreadsImportAsksAboutCustomShelvesAndKeepsTheAnswersForARetry() async throws {
        let defaults = isolatedDefaults("GoodreadsImportShelves")
        let repository = ScriptedGoodreadsImportRepository(statuses: [
            ImportTaskStatus(
                taskId: "goodreads-task-shelves",
                taskName: nil,
                status: "SUCCESS",
                dateCreated: nil,
                dateDone: nil,
                result: "Imported 2 Books. Couldn't import the following media: One by A",
                summary: "Imported 2 Books.",
                problems: ["One by A"]
            )
        ])
        repository.shelves = [
            GoodreadsShelf(name: "romance", count: 92, status: "Completed"),
            GoodreadsShelf(name: "owned", count: 3, status: "Planning")
        ]
        repository.failingUploads = 1
        let coordinator = GoodreadsImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )

        coordinator.startImport(fileURL: try makeTemporaryGoodreadsCSV(), mode: .new)
        try await waitUntil { coordinator.phase == .sortingShelves }
        XCTAssertTrue(repository.queuedShelfStatuses.isEmpty)

        coordinator.shelves[1].status = "Paused"
        coordinator.importSortedShelves()
        try await waitUntil {
            if case .failed = coordinator.phase { return true }
            return false
        }

        coordinator.retryLastImport()
        try await waitUntil { coordinator.phase == .succeeded(message: "Imported 2 Books.") }

        let answers = ["romance": "Completed", "owned": "Paused"]
        XCTAssertEqual(repository.queuedShelfStatuses, [answers, answers])
        XCTAssertEqual(repository.shelfRequests, 1)
        XCTAssertEqual(coordinator.problems, ["One by A"])
    }

    @MainActor
    func testRetryingAGoodreadsImportThatTimedOutForgetsTheOldOne() async throws {
        let repository = ScriptedGoodreadsImportRepository(statuses: [])
        repository.shelves = [GoodreadsShelf(name: "romance", count: 92, status: "Completed")]
        let coordinator = GoodreadsImportCoordinator(
            importRepository: repository,
            defaults: isolatedDefaults("GoodreadsImportRetryAfterTimeout"),
            pollInterval: .milliseconds(10),
            timeout: 0
        )

        coordinator.startImport(fileURL: try makeTemporaryGoodreadsCSV(), mode: .new)
        try await waitUntil { coordinator.phase == .sortingShelves }
        coordinator.importSortedShelves()
        try await waitUntil {
            if case .failed = coordinator.phase { return true }
            return false
        }
        XCTAssertTrue(coordinator.canCheckStatus)

        coordinator.retryLastImport()
        coordinator.resumeIfNeeded()

        // The old import would have taken the screen back here.
        guard case .uploading = coordinator.phase else {
            return XCTFail("Expected the retry's upload, got \(coordinator.phase)")
        }
        coordinator.clearFinishedJob()
    }

    @MainActor
    func testGoodreadsImportCoordinatorPersistsAndResumesTask() async throws {
        let defaults = isolatedDefaults("GoodreadsImportCoordinatorPersistence")
        let repository = ScriptedGoodreadsImportRepository(statuses: [
            ImportTaskStatus(taskId: "goodreads-task-2", taskName: nil, status: "PENDING", dateCreated: nil, dateDone: nil, result: nil)
        ])
        let coordinator = GoodreadsImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .seconds(60),
            timeout: 5
        )

        coordinator.startImport(fileURL: try makeTemporaryGoodreadsCSV(), mode: .overwrite)

        try await waitUntil {
            if case let .processing(taskId, _, _) = coordinator.phase {
                return taskId == "goodreads-task-2"
            }
            return false
        }

        let resumed = GoodreadsImportCoordinator(
            importRepository: ScriptedGoodreadsImportRepository(statuses: []),
            defaults: defaults,
            pollInterval: .seconds(60),
            timeout: 5
        )
        resumed.resumeIfNeeded()

        guard case let .processing(taskId, _, _) = resumed.phase else {
            XCTFail("Expected persisted task to resume.")
            return
        }
        XCTAssertEqual(taskId, "goodreads-task-2")

        coordinator.clearFinishedJob()
        resumed.clearFinishedJob()
    }

    @MainActor
    func testGoodreadsImportCoordinatorSurfacesTaskFailure() async throws {
        let defaults = isolatedDefaults("GoodreadsImportCoordinatorFailure")
        let repository = ScriptedGoodreadsImportRepository(statuses: [
            ImportTaskStatus(taskId: "goodreads-task-failure", taskName: nil, status: "FAILURE", dateCreated: nil, dateDone: nil, result: "Goodreads import could not be completed.")
        ])
        let coordinator = GoodreadsImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )

        coordinator.startImport(fileURL: try makeTemporaryGoodreadsCSV(), mode: .new)

        try await waitUntil {
            coordinator.phase == .failed(message: "Goodreads import could not be completed.")
        }

        XCTAssertEqual(repository.statusRequests, ["goodreads-task-failure"])
        XCTAssertFalse(coordinator.canCheckStatus)
    }

    @MainActor
    func testGoodreadsImportCoordinatorRejectsNonCSVFile() async throws {
        let defaults = isolatedDefaults("GoodreadsImportCoordinatorInvalidExtension")
        let repository = ScriptedGoodreadsImportRepository(statuses: [])
        let coordinator = GoodreadsImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )

        coordinator.startImport(fileURL: try makeTemporaryZip(), mode: .new)

        try await waitUntil {
            coordinator.phase == .failed(message: "Please upload the .csv export from Goodreads, not a ZIP file.")
        }

        XCTAssertNil(repository.queuedFileName)
        XCTAssertTrue(repository.statusRequests.isEmpty)
    }

    @MainActor
    func testMyAnimeListImportCoordinatorUploadsGzippedExportAndTransitionsToSuccess() async throws {
        let defaults = isolatedDefaults("MyAnimeListImportCoordinatorTransitions")
        let repository = ScriptedMyAnimeListImportRepository(statuses: [
            ImportTaskStatus(taskId: "mal-task-1", taskName: nil, status: "STARTED", dateCreated: nil, dateDone: nil, result: nil),
            ImportTaskStatus(taskId: "mal-task-1", taskName: nil, status: "SUCCESS", dateCreated: nil, dateDone: nil, result: "Imported 45 anime and 15 diary entries.")
        ])
        let coordinator = MyAnimeListImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )
        let fileURL = try makeTemporaryMyAnimeListExport(named: ".xml.gz")
        var notifiedTaskId: String?
        let observer = NotificationCenter.default.addObserver(
            forName: .myAnimeListImportDidSucceed,
            object: nil,
            queue: nil,
        ) { notification in
            notifiedTaskId = notification.userInfo?["taskId"] as? String
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
        }

        coordinator.startImport(fileURL: fileURL, mode: .new)

        try await waitUntil {
            if case let .uploading(fileName, progress) = coordinator.phase {
                return fileName == fileURL.lastPathComponent && progress == 1
            }
            return false
        }

        try await waitUntil {
            if case let .processing(taskId, _, _) = coordinator.phase {
                return taskId == "mal-task-1"
            }
            return false
        }
        XCTAssertEqual(defaults.string(forKey: "myAnimeListImport.taskId"), "mal-task-1", "a running import is remembered")

        try await waitUntil {
            if case let .processing(_, statusLabel, _) = coordinator.phase {
                return statusLabel == "Importing anime and manga..."
            }
            return false
        }

        try await waitUntil {
            coordinator.phase == .succeeded(message: "Imported 45 anime and 15 diary entries.")
        }

        XCTAssertEqual(repository.queuedFileName, fileURL.lastPathComponent)
        XCTAssertEqual(repository.queuedFileData, try Data(contentsOf: fileURL), "the export is uploaded as it is, still gzipped")
        XCTAssertEqual(repository.queuedMode, .new)
        XCTAssertEqual(repository.statusRequests, ["mal-task-1", "mal-task-1"])
        XCTAssertEqual(notifiedTaskId, "mal-task-1")
        XCTAssertNil(defaults.string(forKey: "myAnimeListImport.taskId"), "a finished import is forgotten")
        XCTAssertFalse(coordinator.canCheckStatus)
    }

    @MainActor
    func testMyAnimeListImportCoordinatorAcceptsUnzippedXMLExport() async throws {
        let defaults = isolatedDefaults("MyAnimeListImportCoordinatorXML")
        let repository = ScriptedMyAnimeListImportRepository(statuses: [
            ImportTaskStatus(taskId: "mal-task-xml", taskName: nil, status: "SUCCESS", dateCreated: nil, dateDone: nil, result: nil)
        ])
        let coordinator = MyAnimeListImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )
        let fileURL = try makeTemporaryMyAnimeListExport(named: ".xml")

        coordinator.startImport(fileURL: fileURL, mode: .overwrite)

        try await waitUntil {
            coordinator.phase == .succeeded(message: "MyAnimeList import complete.")
        }

        XCTAssertEqual(repository.queuedFileName, fileURL.lastPathComponent)
        XCTAssertEqual(repository.queuedMode, .overwrite)
    }

    func testMyAnimeListImportAcceptsXMLAndGzipExportsOnly() {
        for name in [
            "animelist_1727800000_-_12345.xml.gz",
            "mangalist_1727800000_-_12345.xml.gz",
            "ANIMELIST.XML.GZ",
            "animelist.xml",
            "mangalist.XML",
            "export.gz",
        ] {
            XCTAssertTrue(MyAnimeListImportCoordinator.isAcceptedExportFileName(name), name)
        }
        for name in ["animelist.csv", "animelist.zip", "animelist.xml.zip", "animelist", "xml", ""] {
            XCTAssertFalse(MyAnimeListImportCoordinator.isAcceptedExportFileName(name), name)
        }
    }

    @MainActor
    func testMyAnimeListImportCoordinatorRejectsOtherFiles() async throws {
        let defaults = isolatedDefaults("MyAnimeListImportCoordinatorInvalidExtension")
        let repository = ScriptedMyAnimeListImportRepository(statuses: [])
        let coordinator = MyAnimeListImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )

        for fileURL in [try makeTemporaryZip(), try makeTemporaryCSV()] {
            coordinator.clearFinishedJob()
            coordinator.startImport(fileURL: fileURL, mode: .new)

            try await waitUntil {
                coordinator.phase == .failed(message: "Please upload the .xml or .xml.gz export from MyAnimeList.")
            }
        }

        XCTAssertEqual(MyAnimeListImportCoordinator.unsupportedFileMessage, "Please upload the .xml or .xml.gz export from MyAnimeList.")
        XCTAssertNil(repository.queuedFileName)
        XCTAssertTrue(repository.statusRequests.isEmpty)
        XCTAssertNil(defaults.string(forKey: "myAnimeListImport.taskId"))
    }

    @MainActor
    func testMyAnimeListImportCoordinatorSurfacesTaskFailure() async throws {
        let defaults = isolatedDefaults("MyAnimeListImportCoordinatorFailure")
        let repository = ScriptedMyAnimeListImportRepository(statuses: [
            ImportTaskStatus(taskId: "mal-task-failure", taskName: nil, status: "FAILURE", dateCreated: nil, dateDone: nil, result: "That file isn't a MyAnimeList export.")
        ])
        let coordinator = MyAnimeListImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )
        var didNotify = false
        let observer = NotificationCenter.default.addObserver(
            forName: .myAnimeListImportDidSucceed,
            object: coordinator,
            queue: nil,
        ) { _ in
            didNotify = true
        }
        defer {
            NotificationCenter.default.removeObserver(observer)
        }

        coordinator.startImport(fileURL: try makeTemporaryMyAnimeListExport(), mode: .new)

        try await waitUntil {
            coordinator.phase == .failed(message: "That file isn't a MyAnimeList export.")
        }

        XCTAssertEqual(repository.statusRequests, ["mal-task-failure"])
        XCTAssertFalse(coordinator.canCheckStatus)
        XCTAssertNil(defaults.string(forKey: "myAnimeListImport.taskId"))
        XCTAssertFalse(didNotify)
    }

    @MainActor
    func testMyAnimeListImportCoordinatorFallsBackToGenericFailureMessage() async throws {
        let defaults = isolatedDefaults("MyAnimeListImportCoordinatorFailureFallback")
        let repository = ScriptedMyAnimeListImportRepository(statuses: [
            ImportTaskStatus(taskId: "mal-task-failure-2", taskName: nil, status: "FAILURE", dateCreated: nil, dateDone: nil, result: "  ")
        ])
        let coordinator = MyAnimeListImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .milliseconds(10),
            timeout: 5
        )

        coordinator.startImport(fileURL: try makeTemporaryMyAnimeListExport(), mode: .new)

        try await waitUntil {
            coordinator.phase == .failed(message: "MyAnimeList import failed.")
        }
    }

    @MainActor
    func testMyAnimeListImportCoordinatorPersistsAndResumesTask() async throws {
        let defaults = isolatedDefaults("MyAnimeListImportCoordinatorPersistence")
        let repository = ScriptedMyAnimeListImportRepository(statuses: [
            ImportTaskStatus(taskId: "mal-task-2", taskName: nil, status: "PENDING", dateCreated: nil, dateDone: nil, result: nil)
        ])
        let coordinator = MyAnimeListImportCoordinator(
            importRepository: repository,
            defaults: defaults,
            pollInterval: .seconds(60),
            timeout: 5
        )

        coordinator.startImport(fileURL: try makeTemporaryMyAnimeListExport(), mode: .overwrite)

        try await waitUntil {
            if case let .processing(taskId, _, _) = coordinator.phase {
                return taskId == "mal-task-2"
            }
            return false
        }
        XCTAssertEqual(defaults.string(forKey: "myAnimeListImport.taskId"), "mal-task-2")
        XCTAssertEqual(defaults.string(forKey: "myAnimeListImport.mode"), ImportMode.overwrite.rawValue)

        let resumed = MyAnimeListImportCoordinator(
            importRepository: ScriptedMyAnimeListImportRepository(statuses: []),
            defaults: defaults,
            pollInterval: .seconds(60),
            timeout: 5
        )
        resumed.resumeIfNeeded()

        guard case let .processing(taskId, _, _) = resumed.phase else {
            XCTFail("Expected persisted task to resume.")
            return
        }
        XCTAssertEqual(taskId, "mal-task-2")
        XCTAssertTrue(resumed.canCheckStatus)

        coordinator.clearFinishedJob()
        resumed.clearFinishedJob()
        XCTAssertNil(defaults.string(forKey: "myAnimeListImport.taskId"))
    }

    func testMyAnimeListUploadTypeFollowsTheFileExtension() {
        XCTAssertEqual(APIImportRepository.myAnimeListMimeType(fileName: "animelist_1727800000_-_12345.xml.gz"), "application/gzip")
        XCTAssertEqual(APIImportRepository.myAnimeListMimeType(fileName: "MANGALIST.XML.GZ"), "application/gzip")
        XCTAssertEqual(APIImportRepository.myAnimeListMimeType(fileName: "animelist.xml"), "application/xml")
    }

    func testMultipartBodyIncludesFieldsAndFile() {
        let body = MultipartFormData.body(
            boundary: "TestBoundary",
            fields: ["mode": "new"],
            fileFieldName: "file",
            fileName: "letterboxd.zip",
            fileData: Data("zip-bytes".utf8),
            mimeType: "application/zip"
        )
        let text = String(data: body, encoding: .utf8)!

        XCTAssertTrue(text.contains("--TestBoundary\r\n"))
        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"mode\"\r\n\r\nnew\r\n"))
        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"file\"; filename=\"letterboxd.zip\""))
        XCTAssertTrue(text.contains("Content-Type: application/zip\r\n\r\nzip-bytes\r\n"))
        XCTAssertTrue(text.hasSuffix("--TestBoundary--\r\n"))
    }

    func testStoryGraphMultipartBodyIncludesModeAndCSVFile() {
        let body = MultipartFormData.body(
            boundary: "TestBoundary",
            fields: ["mode": "overwrite"],
            fileFieldName: "file",
            fileName: "storygraph.csv",
            fileData: Data("Title,Authors\nBook,Author\n".utf8),
            mimeType: "text/csv"
        )
        let text = String(data: body, encoding: .utf8)!

        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"mode\"\r\n\r\noverwrite\r\n"))
        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"file\"; filename=\"storygraph.csv\""))
        XCTAssertTrue(text.contains("Content-Type: text/csv\r\n\r\nTitle,Authors\nBook,Author\n\r\n"))
    }

    func testGoodreadsMultipartBodyIncludesModeAndCSVFile() {
        let body = MultipartFormData.body(
            boundary: "TestBoundary",
            fields: ["mode": "new"],
            fileFieldName: "file",
            fileName: "goodreads_library_export.csv",
            fileData: Data("Book Id,Title,Author\n123,Book,Author\n".utf8),
            mimeType: "text/csv"
        )
        let text = String(data: body, encoding: .utf8)!

        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"mode\"\r\n\r\nnew\r\n"))
        XCTAssertTrue(text.contains("Content-Disposition: form-data; name=\"file\"; filename=\"goodreads_library_export.csv\""))
        XCTAssertTrue(text.contains("Content-Type: text/csv\r\n\r\nBook Id,Title,Author\n123,Book,Author\n\r\n"))
    }


    func testMediaSearchDecoding() throws {
        let data = """
        {
          "count": 1,
          "next": null,
          "previous": null,
          "results": [
            {
              "ref": {
                "item_id": null,
                "source": "tmdb",
                "media_type": "movie",
                "media_id": "550",
                "season_number": null,
                "episode_number": null
              },
              "title": "Fight Club",
              "subtitle": "1999",
              "overview": "A detail.",
              "image_url": "https://example.com/poster.jpg",
              "poster_url": "https://example.com/poster-normalized.jpg",
              "backdrop_url": "https://example.com/backdrop.jpg",
              "poster_orientation": "portrait",
              "poster_aspect_ratio": 0.667,
              "poster_width": 500,
              "poster_height": 750,
              "poster_accent_color": null,
              "release_date": "1999-10-15",
              "default_source": "tmdb",
              "user_state": null
            }
          ]
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder.api.decode(PagedResponse<MediaSummary>.self, from: data)

        XCTAssertEqual(response.results.first?.ref.source, "tmdb")
        XCTAssertEqual(response.results.first?.title, "Fight Club")
        XCTAssertEqual(response.results.first?.imageUrl, "https://example.com/poster.jpg")
        XCTAssertEqual(response.results.first?.posterUrl, "https://example.com/poster-normalized.jpg")
        XCTAssertEqual(response.results.first?.displayPosterURL, "https://example.com/poster-normalized.jpg")
        XCTAssertEqual(response.results.first?.backdropUrl, "https://example.com/backdrop.jpg")
        XCTAssertEqual(response.results.first?.posterOrientation, .portrait)
        XCTAssertEqual(response.results.first?.posterAspectRatio, 0.667)
        XCTAssertEqual(response.results.first?.posterWidth, 500)
        XCTAssertEqual(response.results.first?.posterHeight, 750)
    }

    func testMediaSummaryLegacyImageFallback() throws {
        let data = """
        {
          "ref": {
            "item_id": null,
            "source": "openlibrary",
            "media_type": "book",
            "media_id": "OL1M",
            "season_number": null,
            "episode_number": null
          },
          "title": "A Book",
          "image_url": "https://example.com/legacy.jpg"
        }
        """.data(using: .utf8)!

        let summary = try JSONDecoder.api.decode(MediaSummary.self, from: data)

        XCTAssertEqual(summary.posterUrl, "https://example.com/legacy.jpg")
        XCTAssertEqual(summary.displayPosterURL, "https://example.com/legacy.jpg")
        XCTAssertNil(summary.backdropUrl)
    }

    func testCustomListSummaryPreviewItemsDecoding() throws {
        let data = """
        {
          "count": 1,
          "next": null,
          "previous": null,
          "results": [
            {
              "id": 7,
              "name": "Weekend Watchlist",
              "slug": "weekend-watchlist",
              "description": "",
              "visibility": "public",
              "owner": {
                "id": 1,
                "username": "mika",
                "display_name": "Mika",
                "avatar_url": null
              },
              "image_url": null,
              "preview_items": [
                {
                  "ref": {
                    "item_id": 42,
                    "source": "tmdb",
                    "media_type": "movie",
                    "media_id": "550",
                    "season_number": null,
                    "episode_number": null
                  },
                  "title": "Fight Club",
                  "subtitle": "1999",
                  "overview": null,
                  "image_url": "https://example.com/fight-club.jpg",
                  "poster_url": "https://example.com/fight-club-poster.jpg",
                  "poster_orientation": "portrait",
                  "release_date": "1999-10-15",
                  "default_source": "tmdb",
                  "user_state": null
                }
              ],
              "items_count": 3,
              "updated_at": "2026-06-24T12:00:00Z",
              "like_count": 5
            }
          ]
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder.api.decode(PagedResponse<CustomListSummary>.self, from: data)
        let list = try XCTUnwrap(response.results.first)
        let preview = try XCTUnwrap(list.previewItems?.first)

        XCTAssertEqual(list.name, "Weekend Watchlist")
        XCTAssertEqual(list.itemsCount, 3)
        XCTAssertEqual(preview.title, "Fight Club")
        XCTAssertEqual(preview.displayPosterURL, "https://example.com/fight-club-poster.jpg")
        XCTAssertEqual(preview.posterOrientation, .portrait)
    }

    func testCustomListDetailDecodesWithoutItems() throws {
        let data = """
        {
          "id": 7,
          "name": "Weekend Watchlist",
          "slug": "weekend-watchlist",
          "description": "",
          "visibility": "public",
          "owner": { "id": 1, "username": "mika", "display_name": "Mika", "avatar_url": null },
          "image_url": null,
          "items_count": 3,
          "updated_at": "2026-06-24T12:00:00Z",
          "like_count": 5
        }
        """.data(using: .utf8)!

        let list = try JSONDecoder.api.decode(CustomListDetail.self, from: data)

        XCTAssertEqual(list.name, "Weekend Watchlist")
        XCTAssertEqual(list.items, [])
    }

    func testCustomListRankedMembershipAndPositionDecoding() throws {
        let data = """
        {
          "count": 1,
          "next": null,
          "previous": null,
          "results": [
            {
              "id": 7,
              "name": "Ranked Watchlist",
              "slug": "ranked-watchlist",
              "description": "",
              "visibility": "public",
              "is_ranked": true,
              "has_item": true,
              "owner": {
                "id": 1,
                "username": "mika",
                "display_name": "Mika",
                "avatar_url": null
              },
              "image_url": null,
              "preview_items": [
                {
                  "ref": {
                    "item_id": 42,
                    "source": "tmdb",
                    "media_type": "movie",
                    "media_id": "550",
                    "season_number": null,
                    "episode_number": null
                  },
                  "title": "Fight Club",
                  "image_url": "https://example.com/fight-club.jpg",
                  "position": 2
                }
              ],
              "items_count": 3,
              "updated_at": null,
              "like_count": 0
            }
          ]
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder.api.decode(PagedResponse<CustomListSummary>.self, from: data)
        let list = try XCTUnwrap(response.results.first)
        let preview = try XCTUnwrap(list.previewItems?.first)

        XCTAssertTrue(list.isRanked)
        XCTAssertEqual(list.hasItem, true)
        XCTAssertEqual(preview.position, 2)
    }

    func testMediaDetailDisplayPosterFallbackChain() throws {
        let legacy = """
        {
          "ref": {
            "item_id": null,
            "source": "mal",
            "media_type": "anime",
            "media_id": "1",
            "season_number": null,
            "episode_number": null
          },
          "title": "Anime",
          "image_url": "https://example.com/legacy.jpg",
          "custom_poster_url": null
        }
        """.data(using: .utf8)!
        let customized = """
        {
          "ref": {
            "item_id": null,
            "source": "tmdb",
            "media_type": "movie",
            "media_id": "550",
            "season_number": null,
            "episode_number": null
          },
          "title": "Movie",
          "image_url": "https://example.com/image.jpg",
          "poster_url": "https://example.com/poster.jpg",
          "poster_orientation": "landscape",
          "logo_url": "https://image.tmdb.org/t/p/w500/logo.png",
          "logo_width": 1493,
          "logo_height": 482,
          "logo_aspect_ratio": 3.1,
          "custom_poster_url": "https://example.com/custom.jpg"
        }
        """.data(using: .utf8)!

        let legacyDetail = try JSONDecoder.api.decode(MediaDetail.self, from: legacy)
        let customDetail = try JSONDecoder.api.decode(MediaDetail.self, from: customized)

        XCTAssertEqual(legacyDetail.displayPosterURL, "https://example.com/legacy.jpg")
        XCTAssertEqual(customDetail.displayPosterURL, "https://example.com/custom.jpg")
        XCTAssertEqual(customDetail.posterOrientation, .landscape)
        XCTAssertEqual(customDetail.logoUrl, "https://image.tmdb.org/t/p/w500/logo.png")
        XCTAssertEqual(customDetail.logoWidth, 1493)
        XCTAssertEqual(customDetail.logoHeight, 482)
        XCTAssertEqual(customDetail.logoAspectRatio, 3.1)
    }

    func testMediaDetailDisplayBackdropUsesCustomThenResolvedDefault() throws {
        let resolvedDefault = """
        {
          "ref": {
            "item_id": null,
            "source": "tmdb",
            "media_type": "movie",
            "media_id": "550",
            "season_number": null,
            "episode_number": null
          },
          "title": "Movie",
          "backdrop_url": "https://example.com/resolved-default.jpg",
          "custom_backdrop_url": null
        }
        """.data(using: .utf8)!
        let custom = """
        {
          "ref": {
            "item_id": null,
            "source": "tmdb",
            "media_type": "movie",
            "media_id": "550",
            "season_number": null,
            "episode_number": null
          },
          "title": "Movie",
          "backdrop_url": "https://example.com/resolved-default.jpg",
          "custom_backdrop_url": "https://example.com/custom.jpg"
        }
        """.data(using: .utf8)!

        let defaultDetail = try JSONDecoder.api.decode(MediaDetail.self, from: resolvedDefault)
        let customDetail = try JSONDecoder.api.decode(MediaDetail.self, from: custom)

        XCTAssertEqual(defaultDetail.displayBackdropURL, "https://example.com/resolved-default.jpg")
        XCTAssertEqual(customDetail.displayBackdropURL, "https://example.com/custom.jpg")
    }

    func testMediaDetailCustomLogoDecodingAndReplacement() throws {
        let data = """
        {
          "ref": {
            "item_id": null,
            "source": "tmdb",
            "media_type": "movie",
            "media_id": "550",
            "season_number": null,
            "episode_number": null
          },
          "title": "Movie",
          "logo_url": "https://example.com/default.png",
          "custom_logo_url": "https://example.com/custom.png",
          "logo_width": 500,
          "logo_height": 200,
          "logo_aspect_ratio": 2.5,
          "custom_poster_url": "https://example.com/poster.jpg",
          "custom_backdrop_url": "https://example.com/backdrop.jpg"
        }
        """.data(using: .utf8)!

        let detail = try JSONDecoder.api.decode(MediaDetail.self, from: data)
        XCTAssertEqual(detail.displayLogoURL, "https://example.com/custom.png")

        let updated = detail.replacingLogo(with: LogoSaveResponse(
            logoUrl: "https://example.com/new.png",
            customLogoUrl: "https://example.com/new.png",
            logoWidth: nil,
            logoHeight: nil,
            logoAspectRatio: nil
        ))

        XCTAssertEqual(updated.logoUrl, "https://example.com/new.png")
        XCTAssertEqual(updated.customLogoUrl, "https://example.com/new.png")
        XCTAssertEqual(updated.displayLogoURL, "https://example.com/new.png")
        XCTAssertNil(updated.logoWidth)
        XCTAssertEqual(updated.customPosterUrl, detail.customPosterUrl)
        XCTAssertEqual(updated.customBackdropUrl, detail.customBackdropUrl)
        XCTAssertEqual(updated.replacingHasLiked(true).customLogoUrl, updated.customLogoUrl)
        XCTAssertEqual(
            updated.replacingPoster(with: PosterSaveResponse(
                posterUrl: "https://example.com/replacement.jpg",
                customPosterUrl: "https://example.com/replacement.jpg",
                posterAccentColor: nil
            )).customLogoUrl,
            updated.customLogoUrl
        )
    }

    func testMediaDetailReplacingBackdropPreservesDefaultAndSetsCustom() {
        let detail = MediaDetail(
            ref: MediaRef(itemId: nil, source: "tmdb", mediaType: "movie", mediaId: "550", seasonNumber: nil, episodeNumber: nil),
            title: "Movie",
            backdropUrl: "https://example.com/resolved-default.jpg"
        )

        let updated = detail.replacingBackdrop(
            with: BackdropSaveResponse(
                backdropUrl: "https://example.com/saved.jpg",
                customBackdropUrl: "https://example.com/saved.jpg"
            )
        )

        XCTAssertEqual(updated.backdropUrl, "https://example.com/resolved-default.jpg")
        XCTAssertEqual(updated.customBackdropUrl, "https://example.com/saved.jpg")
        XCTAssertEqual(updated.displayBackdropURL, "https://example.com/saved.jpg")
    }

    func testTitleLogoSupportUsesAnyAvailableLogo() {
        let movie = MediaDetail(
            ref: MediaRef(itemId: nil, source: "tmdb", mediaType: "movie", mediaId: "550", seasonNumber: nil, episodeNumber: nil),
            title: "Movie",
            logoUrl: "https://image.tmdb.org/t/p/w500/logo.png"
        )
        let game = MediaDetail(
            ref: MediaRef(itemId: nil, source: "igdb", mediaType: "game", mediaId: "1", seasonNumber: nil, episodeNumber: nil),
            title: "Game",
            logoUrl: "https://example.com/game-logo.png"
        )
        let season = MediaDetail(
            ref: MediaRef(itemId: nil, source: "tmdb", mediaType: "season", mediaId: "1399", seasonNumber: 1, episodeNumber: nil),
            title: "Season",
            logoUrl: "https://image.tmdb.org/t/p/w500/logo.png"
        )
        let anime = MediaDetail(
            ref: MediaRef(itemId: nil, source: "mal", mediaType: "anime", mediaId: "1", seasonNumber: nil, episodeNumber: nil),
            title: "Anime",
            logoUrl: "https://image.tmdb.org/t/p/w500/logo.png"
        )
        let missingLogo = MediaDetail(
            ref: MediaRef(itemId: nil, source: "tmdb", mediaType: "tv", mediaId: "1399", seasonNumber: nil, episodeNumber: nil),
            title: "TV"
        )

        XCTAssertTrue(supportsTitleLogo(movie))
        XCTAssertTrue(supportsTitleLogo(game))
        XCTAssertTrue(supportsTitleLogo(season))
        XCTAssertTrue(supportsTitleLogo(anime))
        XCTAssertFalse(supportsTitleLogo(missingLogo))
    }

    func testPosterOptionsAndSaveResponseDecoding() throws {
        let options = """
        {
          "posters": [
            {
              "url": "https://example.com/original.jpg",
              "thumbnail_url": "https://example.com/thumb.jpg",
              "width": 1000,
              "height": 1500,
              "aspect_ratio": 0.667,
              "vote_average": 8.1,
              "vote_count": 42,
              "language": "en",
              "is_original": true,
              "is_selected": true
            }
          ]
        }
        """.data(using: .utf8)!
        let save = """
        {
          "poster_url": "https://example.com/new.jpg",
          "custom_poster_url": "https://example.com/new.jpg",
          "poster_accent_color": "#123456"
        }
        """.data(using: .utf8)!
        let backdropOptions = """
        {
          "backdrops": [
            {
              "url": "https://example.com/backdrop.jpg",
              "thumbnail_url": "https://example.com/backdrop-thumb.jpg",
              "width": 1920,
              "height": 1080,
              "aspect_ratio": 1.778,
              "vote_average": 8.1,
              "vote_count": 42,
              "language": "en",
              "is_original": true,
              "is_selected": true
            }
          ]
        }
        """.data(using: .utf8)!
        let backdropSave = """
        {
          "backdrop_url": "https://example.com/new-backdrop.jpg",
          "custom_backdrop_url": "https://example.com/new-backdrop.jpg"
        }
        """.data(using: .utf8)!
        let bookOptions = """
        {
          "posters": [
            {
              "url": "https://example.com/book-original.jpg",
              "thumbnail_url": "https://example.com/book-original-thumb.jpg",
              "width": 0,
              "height": 0,
              "aspect_ratio": 0.667,
              "vote_average": 0,
              "vote_count": 0,
              "language": null,
              "provider_name": "Google Books",
              "provider_url": "https://books.google.com/books?id=book",
              "is_original": true,
              "is_selected": true
            }
          ]
        }
        """.data(using: .utf8)!

        let decodedOptions = try JSONDecoder.api.decode(PosterOptionsResponse.self, from: options)
        let decodedSave = try JSONDecoder.api.decode(PosterSaveResponse.self, from: save)
        let decodedBackdropOptions = try JSONDecoder.api.decode(BackdropOptionsResponse.self, from: backdropOptions)
        let decodedBackdropSave = try JSONDecoder.api.decode(BackdropSaveResponse.self, from: backdropSave)
        let decodedBookOptions = try JSONDecoder.api.decode(PosterOptionsResponse.self, from: bookOptions)

        XCTAssertEqual(decodedOptions.posters.first?.thumbnailUrl, "https://example.com/thumb.jpg")
        XCTAssertEqual(decodedOptions.posters.first?.language, "en")
        XCTAssertEqual(decodedSave.customPosterUrl, "https://example.com/new.jpg")
        XCTAssertEqual(decodedSave.posterAccentColor, "#123456")
        XCTAssertEqual(decodedBackdropOptions.backdrops.first?.thumbnailUrl, "https://example.com/backdrop-thumb.jpg")
        XCTAssertEqual(decodedBackdropSave.customBackdropUrl, "https://example.com/new-backdrop.jpg")
        XCTAssertNil(decodedBookOptions.posters.first?.language)
        XCTAssertEqual(decodedBookOptions.posters.first?.voteAverage, 0)
        XCTAssertEqual(decodedBookOptions.posters.first?.voteCount, 0)
        XCTAssertEqual(decodedBookOptions.posters.first?.thumbnailUrl, "https://example.com/book-original-thumb.jpg")
        XCTAssertEqual(decodedBookOptions.posters.first?.providerName, "Google Books")
        XCTAssertEqual(
            decodedBookOptions.posters.first?.providerUrl,
            "https://books.google.com/books?id=book"
        )
    }

    func testGoogleBooksAttributionDecodingAndRatingPollingMerge() throws {
        let payload = """
        {
          "ref": {
            "source": "hardcover",
            "media_type": "book",
            "media_id": "1"
          },
          "title": "Book",
          "external_links": {
            "google_books": "https://books.google.com/books?id=book"
          }
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder.api.decode(MediaDetail.self, from: payload)
        XCTAssertEqual(
            decoded.externalLinks["google_books"],
            "https://books.google.com/books?id=book"
        )

        let google = ExternalRating(
            source: "Google Books",
            value: "4.5",
            voteCount: 125,
            maxValue: "5",
            url: "https://books.google.com/books?id=book"
        )
        let imdb = ExternalRating(
            source: "IMDb",
            value: "8.0",
            voteCount: 100,
            maxValue: "10",
            url: "https://www.imdb.com/title/tt1/"
        )
        let detail = MediaDetail(
            ref: decoded.ref,
            title: decoded.title,
            externalLinks: decoded.externalLinks,
            externalRatings: [google],
            externalRatingsPreparation: MediaExternalRatingsPreparation(
                state: .pending,
                retryAfterSeconds: 2
            )
        )

        let updated = detail.replacingExternalRatings(with: MediaExternalRatingsResponse(
            externalRatings: [imdb],
            externalRatingsPreparation: .ready
        ))

        XCTAssertEqual(updated.externalRatings?.map(\.source), ["IMDb", "Google Books"])
        XCTAssertEqual(updated.externalLinks, decoded.externalLinks)
    }

    func testLogoOptionsAndSaveResponseDecoding() throws {
        let options = """
        {
          "logos": [
            {
              "url": "https://example.com/logo.png",
              "thumbnail_url": "https://example.com/logo-thumb.png",
              "width": 500,
              "height": 200,
              "aspect_ratio": 2.5,
              "vote_average": 8.1,
              "vote_count": 42,
              "language": "en",
              "style": "official",
              "is_original": true,
              "is_selected": true
            },
            {
              "url": "https://example.com/external.png",
              "thumbnail_url": "https://example.com/external.png",
              "width": 0,
              "height": 0,
              "aspect_ratio": null,
              "vote_average": 0,
              "vote_count": 0,
              "language": null,
              "style": null,
              "is_original": false,
              "is_selected": false
            }
          ]
        }
        """.data(using: .utf8)!
        let save = """
        {
          "logo_url": "https://example.com/external.png",
          "custom_logo_url": "https://example.com/external.png",
          "logo_width": null,
          "logo_height": null,
          "logo_aspect_ratio": null
        }
        """.data(using: .utf8)!

        let decodedOptions = try JSONDecoder.api.decode(LogoOptionsResponse.self, from: options)
        let decodedSave = try JSONDecoder.api.decode(LogoSaveResponse.self, from: save)

        XCTAssertEqual(decodedOptions.logos.first?.style, "official")
        XCTAssertEqual(decodedOptions.logos.first?.language, "en")
        XCTAssertNil(decodedOptions.logos.last?.aspectRatio)
        XCTAssertEqual(decodedOptions.logos.last?.width, 0)
        XCTAssertEqual(decodedSave.customLogoUrl, "https://example.com/external.png")
        XCTAssertNil(decodedSave.logoWidth)
    }

    func testMediaArtworkCustomizationEligibility() {
        XCTAssertTrue(MediaArtworkCustomization.supportsPoster(source: "tmdb", mediaType: "movie"))
        XCTAssertTrue(MediaArtworkCustomization.supportsPoster(source: "tmdb", mediaType: "tv"))
        XCTAssertTrue(MediaArtworkCustomization.supportsPoster(source: "openlibrary", mediaType: "book"))
        XCTAssertTrue(MediaArtworkCustomization.supportsPoster(source: "hardcover", mediaType: "book"))
        XCTAssertTrue(MediaArtworkCustomization.supportsPoster(source: "igdb", mediaType: "game"))
        XCTAssertTrue(MediaArtworkCustomization.supportsPoster(source: "musicbrainz", mediaType: "music"))
        XCTAssertTrue(MediaArtworkCustomization.supportsPoster(source: "mal", mediaType: "anime"))
        XCTAssertTrue(MediaArtworkCustomization.supportsPoster(source: "mal", mediaType: "manga"))
        XCTAssertTrue(MediaArtworkCustomization.supportsPoster(source: "mangaupdates", mediaType: "manga"))
        XCTAssertFalse(MediaArtworkCustomization.supportsBackdrop(source: "openlibrary", mediaType: "book"))
        XCTAssertTrue(MediaArtworkCustomization.supportsBackdrop(source: "tmdb", mediaType: "movie"))
        XCTAssertTrue(MediaArtworkCustomization.supportsBackdrop(source: "tmdb", mediaType: "episode"))
        XCTAssertTrue(MediaArtworkCustomization.supportsBackdrop(source: "igdb", mediaType: "game"))
        XCTAssertTrue(MediaArtworkCustomization.supportsBackdrop(source: "mal", mediaType: "anime"))
        XCTAssertTrue(MediaArtworkCustomization.supportsBackdrop(source: "mal", mediaType: "manga"))
        XCTAssertTrue(MediaArtworkCustomization.supportsBackdrop(source: "mangaupdates", mediaType: "manga"))
        XCTAssertTrue(MediaArtworkCustomization.supportsLogo(source: "tmdb", mediaType: "movie"))
        XCTAssertTrue(MediaArtworkCustomization.supportsLogo(source: "tmdb", mediaType: "tv"))
        XCTAssertTrue(MediaArtworkCustomization.supportsLogo(source: "igdb", mediaType: "game"))
        XCTAssertFalse(MediaArtworkCustomization.supportsLogo(source: "tmdb", mediaType: "season"))
        XCTAssertFalse(MediaArtworkCustomization.supportsLogo(source: "mal", mediaType: "anime"))
        XCTAssertFalse(MediaArtworkCustomization.supportsLogo(source: "mal", mediaType: "manga"))
        XCTAssertFalse(MediaArtworkCustomization.supportsLogo(source: "openlibrary", mediaType: "book"))
    }

    func testMangaYearPresentation() {
        XCTAssertEqual(
            MangaYearPresentation.value(
                startDate: "2009-09-09",
                endDate: "2021-04-09",
                status: "Finished"
            ),
            "2009–2021"
        )
        XCTAssertEqual(
            MangaYearPresentation.value(
                startDate: "2020-01-01",
                endDate: "2020-12-31",
                status: "Finished"
            ),
            "2020"
        )
        XCTAssertEqual(
            MangaYearPresentation.value(
                startDate: "1989-08-25",
                endDate: nil,
                status: "Publishing"
            ),
            "1989–"
        )
        XCTAssertEqual(
            MangaYearPresentation.value(
                startDate: "2010",
                endDate: nil,
                status: "12 Volumes (Ongoing)"
            ),
            "2010–"
        )
        XCTAssertNil(
            MangaYearPresentation.value(
                startDate: nil,
                endDate: nil,
                status: "Publishing"
            )
        )
    }

    func testTrackingDiaryAndProfileDecoding() throws {
        let tracking = """
        {
          "tracking_id": 9,
          "status": "In progress",
          "rating": "8.5",
          "progress": { "kind": "pages", "value": 42, "max": 300, "unit": "page" },
          "repeats": 1,
          "start_date": null,
          "end_date": null,
          "notes": "",
          "updated_at": "2026-06-20T12:00:00Z"
        }
        """.data(using: .utf8)!

        let diary = """
        {
          "id": 3,
          "user": { "id": 1, "username": "mobile", "display_name": "Mobile", "avatar_url": null },
          "media": {
            "ref": { "item_id": 4, "source": "tmdb", "media_type": "movie", "media_id": "550", "season_number": null, "episode_number": null },
            "title": "Fight Club",
            "image_url": null
          },
          "consumed_at": "2026-06-20T12:00:00Z",
          "rating": "9.0",
          "review_title": "Strong",
          "review": "Review",
          "contains_spoilers": false,
          "liked": true,
          "is_rewatch": false,
          "tags": ["drama"],
          "visibility": "public",
          "like_count": 0,
          "viewer_has_liked": false,
          "created_at": "2026-06-20T12:00:00Z",
          "updated_at": "2026-06-20T12:00:00Z"
        }
        """.data(using: .utf8)!

        let profile = """
        {
          "id": 1,
          "username": "mobile",
          "display_name": "Mobile",
          "email": "mobile@example.com",
          "bio": "",
          "pronouns": "",
          "location": "",
          "avatar_url": null,
          "is_private": false,
          "viewer_relationship": { "following": false, "followed_by": false, "requested": false, "blocked": false },
          "counts": { "followers": 0, "following": 0, "diary_entries": 1, "lists": 0 },
          "hof": { "movie": null },
          "preferences": {
            "enabled_media_types": ["movie"],
            "date_format": "YYYY-MM-DD",
            "time_format": "24h",
            "week_start_day": "monday",
            "quick_watch_date": "today",
            "release_notifications_enabled": false,
            "daily_digest_enabled": false
          }
        }
        """.data(using: .utf8)!

        let decodedTracking = try JSONDecoder.api.decode(TrackingState.self, from: tracking)
        XCTAssertEqual(decodedTracking.rating, "8.5")
        XCTAssertEqual(decodedTracking.progress?.compactDisplayText, "42/300 pages")
        XCTAssertEqual(decodedTracking.progress?.detailDisplayText, "42 of 300 pages")
        XCTAssertEqual(try JSONDecoder.api.decode(DiaryEntry.self, from: diary).media.title, "Fight Club")
        XCTAssertEqual(try JSONDecoder.api.decode(UserProfile.self, from: profile).counts.diaryEntries, 1)
    }

    func testTrackingStateDecodesLatestProgressChange() throws {
        let data = """
        {
          "tracking_id": 9,
          "status": "In progress",
          "rating": null,
          "progress": { "kind": "percentage", "value": 58, "max": 100, "unit": "percent" },
          "latest_progress_change": {
            "id": 77,
            "previous": { "kind": "percentage", "value": 42, "max": 100, "unit": "percent" },
            "current": { "kind": "percentage", "value": 58, "max": 100, "unit": "percent" },
            "created_at": "2026-06-20T12:00:00Z"
          },
          "repeats": null,
          "start_date": null,
          "end_date": null,
          "notes": "",
          "updated_at": "2026-06-20T12:00:00Z"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder.api.decode(TrackingState.self, from: data)

        XCTAssertEqual(decoded.latestProgressChange?.id, 77)
        XCTAssertEqual(
            decoded.latestProgressChange?.compactDisplayParts(preferredMode: nil),
            ProgressChangeDisplay(previous: "42%", current: "58%")
        )
    }

    func testPercentageProgressDisplayUsesPercentEverywhere() {
        let progress = ProgressState(kind: "percentage", value: Decimal(52), max: Decimal(100), unit: "percent")

        XCTAssertEqual(progress.compactDisplayText, "52%")
        XCTAssertEqual(progress.detailDisplayText, "52%")
    }

    func testPreferredPercentageDisplayConvertsPageProgress() {
        let progress = ProgressState(kind: "pages", value: Decimal(54), max: Decimal(777), unit: "page")

        XCTAssertEqual(progress.compactDisplayText(preferredMode: .percentage), "7%")
        XCTAssertEqual(progress.detailDisplayText(preferredMode: .percentage), "7%")
    }

    func testProgressDeltaFormattingRespectsPreferredMode() {
        let change = ProgressChangeState(
            id: 1,
            previous: ProgressState(kind: "pages", value: Decimal(120), max: Decimal(300), unit: "page"),
            current: ProgressState(kind: "pages", value: Decimal(174), max: Decimal(300), unit: "page"),
            createdAt: nil
        )

        XCTAssertEqual(
            change.compactDisplayParts(preferredMode: .pages),
            ProgressChangeDisplay(previous: "120/300 pages", current: "174/300 pages")
        )
        XCTAssertEqual(
            change.compactDisplayParts(preferredMode: .percentage),
            ProgressChangeDisplay(previous: "40%", current: "58%")
        )
        let unchanged = ProgressChangeState(
            id: 2,
            previous: ProgressState(kind: "percentage", value: Decimal(58), max: Decimal(100), unit: "percent"),
            current: ProgressState(kind: "percentage", value: Decimal(58), max: Decimal(100), unit: "percent"),
            createdAt: nil
        )
        XCTAssertNil(unchanged.compactDisplayParts(preferredMode: nil), "No change to show")
    }

    func testProfileRecentActivityRailLeavesOutActivityWithNoTitle() {
        let diary = activityItem(id: 1, title: "Log", type: "diary_created", previous: nil, current: nil)
        let progress = activityItem(id: 2, title: "Progress")
        let noMedia = activityItem(id: 3, title: "No Media", hasMedia: false)

        XCTAssertEqual(ProfileRecentActivityRailModel.items(from: [diary, progress, noMedia]).map(\.activity.id), [1, 2])
    }

    func testProfileRecentActivityRailShowsAShowOnceAcrossItsSeasonsAndEpisodes() {
        func activity(_ id: Int, _ mediaType: String, mediaId: String = "1396", season: Int? = nil, episode: Int? = nil) -> ActivityItem {
            ActivityItem(
                id: id,
                type: mediaType == "tv" ? "progress_updated" : "diary_created",
                createdAt: "2026-10-26T12:00:00Z",
                actor: UserSummary(id: 1, username: "mobile", displayName: "Mobile", avatarUrl: nil),
                media: MediaSummary(
                    ref: MediaRef(itemId: nil, source: "tmdb", mediaType: mediaType, mediaId: mediaId,
                                  seasonNumber: season, episodeNumber: episode),
                    title: "Breaking Bad",
                    posterUrl: nil,
                    posterOrientation: .portrait
                ),
                object: ActivityObject(type: "diary", id: id, previous: nil, current: nil, rating: nil, liked: nil, name: nil)
            )
        }
        let items = [
            activity(1, "episode", season: 2, episode: 5),
            activity(-2, "tv"),
            activity(3, "season", season: 2),
            activity(4, "movie", mediaId: "1396"),
            activity(5, "season", mediaId: "1399", season: 1),
        ]

        // The show's newest activity stands for it; a movie with the same id is another title.
        XCTAssertEqual(ProfileRecentActivityRailModel.items(from: items).map(\.activity.id), [1, 4, 5])
    }

    func testProfileRecentActivityRailFitsSquareAlbumArt() {
        let albums = (1...5).map { activityItem(id: $0, title: "Album \($0)", mediaType: "music") }
        let movie = activityItem(id: 6, title: "Movie")
        let albumHeight = PosterSlot.profileRail.size.width
        let posterHeight = PosterSlot.profileRail.size.height

        XCTAssertEqual(
            ProfileRecentActivityRailModel.artworkHeight(for: ProfileRecentActivityRailModel.items(from: albums)),
            albumHeight
        )
        XCTAssertEqual(
            ProfileRecentActivityRailModel.artworkHeight(for: ProfileRecentActivityRailModel.items(from: albums + [movie])),
            posterHeight
        )

        // A movie that doesn't fit the width leaves the shown albums at album height.
        let fiveItemWidth = PosterSlot.profileRail.size.width * 5 + ProfileRecentActivityRailModel.minimumSpacing * 4
        let shownCount = ProfileRecentActivityRailModel.visibleCount(width: fiveItemWidth, itemCount: 6)
        XCTAssertEqual(shownCount, 5)
        XCTAssertEqual(
            ProfileRecentActivityRailModel.artworkHeight(
                for: Array(ProfileRecentActivityRailModel.items(from: albums + [movie]).prefix(shownCount))
            ),
            albumHeight
        )
    }

    func testMinuteProgressDoesNotInventPercentage() {
        let progress = ProgressState(kind: "progress", value: Decimal(58), max: nil, unit: "minutes")

        XCTAssertNil(progress.value(in: .percentage))
        XCTAssertEqual(progress.compactDisplayText(preferredMode: .percentage), "58 minutes")
        XCTAssertEqual(progress.detailDisplayText(preferredMode: .percentage), "58 minutes")
    }

    func testZeroProgressHasNoCompactText() {
        let tracking = TrackingState(
            trackingId: 1,
            status: "In progress",
            rating: nil,
            progress: ProgressState(kind: "progress", value: Decimal(0), max: nil, unit: "minutes"),
            repeats: nil,
            startDate: nil,
            endDate: nil,
            notes: nil,
            updatedAt: nil
        )

        XCTAssertNil(tracking.progress?.compactDisplayText(preferredMode: .percentage))
        XCTAssertNil(tracking.progress?.compactDisplayText)
    }

    func testUserMediaStateDecodesProgress() throws {
        let data = """
        {
          "ref": { "item_id": 7, "source": "openlibrary", "media_type": "book", "media_id": "OL1M", "season_number": null, "episode_number": null },
          "title": "Progress Book",
          "image_url": null,
          "user_state": {
            "is_tracked": true,
            "tracking_id": 9,
            "status": "In progress",
            "rating": null,
            "progress": { "kind": "percentage", "value": 52, "max": 100, "unit": "percent" },
            "diary_entry_id": null,
            "diary_rating": null,
            "diary_consumed_at": null,
            "in_lists": []
          }
        }
        """.data(using: .utf8)!

        let media = try JSONDecoder.api.decode(MediaSummary.self, from: data)

        XCTAssertEqual(media.userState?.progress?.detailDisplayText, "52%")
    }

    func testDiaryTagSuggestionDecoding() throws {
        let data = """
        {
          "results": [
            { "name": "netflix", "usage_count": 12 }
          ]
        }
        """.data(using: .utf8)!

        let response = try JSONDecoder.api.decode(DiaryTagSuggestionsResponse.self, from: data)

        XCTAssertEqual(response.results.first?.name, "netflix")
        XCTAssertEqual(response.results.first?.usageCount, 12)
    }

    func testTrackingRepositorySendsStatusQuery() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APITrackingRepository(client: client)

        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")

            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let query = components?.queryItems ?? []
            XCTAssertEqual(components?.path, "/api/v1/tracking/")
            XCTAssertEqual(query.first { $0.name == "media_type" }?.value, "season")
            XCTAssertEqual(query.first { $0.name == "status" }?.value, "In progress")
            XCTAssertEqual(query.first { $0.name == "q" }?.value, "Dune")

            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"count":0,"next":null,"previous":null,"results":[]}"#.data(using: .utf8)!
            )
        }

        let response = try await repository.list(mediaType: "season", page: nil, status: "In progress", query: "Dune")
        XCTAssertEqual(response.count, 0)
    }

    func testTrackingRepositoryBuildsDetailRequest() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APITrackingRepository(client: client)
        let ref = MediaRef(itemId: nil, source: "openlibrary", mediaType: "book", mediaId: "OL1M", seasonNumber: nil, episodeNumber: nil)

        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/tracking/openlibrary/book/OL1M/")

            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"tracking_id":1,"status":"In progress","rating":null,"progress":{"kind":"pages","value":54,"max":777,"unit":"page"},"repeats":null,"start_date":null,"end_date":null,"notes":null,"updated_at":null}"#.data(using: .utf8)!
            )
        }

        let state = try await repository.detail(ref: ref)

        XCTAssertEqual(state.progress?.value(in: .percentage), 7)
    }

    func testTrackingRepositoryDeletesMusicTracking() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            RequestCaptureURLProtocol.handler = nil
            session.invalidateAndCancel()
        }
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APITrackingRepository(client: client)
        let ref = MediaRef(
            itemId: nil,
            source: "musicbrainz",
            mediaType: "music",
            mediaId: "album",
            seasonNumber: nil,
            episodeNumber: nil
        )

        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(
                request.url?.absoluteString,
                "https://example.com/api/v1/tracking/musicbrainz/music/album/"
            )
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!,
                Data()
            )
        }

        try await repository.delete(ref: ref)
    }

    func testActivityRepositoryLoadsUserActivity() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIActivityRepository(client: client)

        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")

            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let query = components?.queryItems ?? []
            XCTAssertEqual(components?.path, "/api/v1/users/mobile/activity/")
            XCTAssertEqual(query.first { $0.name == "page_size" }?.value, "6")

            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "next_cursor": null,
                  "previous_cursor": null,
                  "results": [
                    {
                      "id": 1,
                      "type": "progress_updated",
                      "created_at": "2026-06-20T12:00:00Z",
                      "actor": { "id": 1, "username": "mobile", "display_name": "Mobile", "avatar_url": null },
                      "media": {
                        "ref": { "item_id": 4, "source": "openlibrary", "media_type": "book", "media_id": "OL1M", "season_number": null, "episode_number": null },
                        "title": "Progress Book",
                        "image_url": null
                      },
                      "object": {
                        "type": "progress_change",
                        "id": 9,
                        "previous": { "kind": "percentage", "value": 42, "max": 100, "unit": "percent" },
                        "current": { "kind": "percentage", "value": 58, "max": 100, "unit": "percent" },
                        "liked": false
                      },
                      "viewer": { "can_view": true, "has_liked": false }
                    }
                  ]
                }
                """.data(using: .utf8)!
            )
        }

        let items = try await repository.userActivity(username: "mobile", limit: 6)

        XCTAssertEqual(items.first?.type, "progress_updated")
        XCTAssertEqual(items.first?.object.current?.compactDisplayText, "58%")
        XCTAssertEqual(items.first?.object.liked, false)
        client.tokenProvider.clear()
    }

    func testActivityRepositoryLoadsCursorPage() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIActivityRepository(client: client)
        let nextLink = "https://example.com/api/v1/users/mobile/activity/?cursor=following-page"

        RequestCaptureURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let query = components?.queryItems ?? []
            XCTAssertEqual(components?.path, "/api/v1/users/mobile/activity/")
            XCTAssertEqual(query.first { $0.name == "page_size" }?.value, "25")
            XCTAssertEqual(query.first { $0.name == "cursor" }?.value, "current-page")

            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "next_cursor": "\(nextLink)",
                  "previous_cursor": null,
                  "results": []
                }
                """.data(using: .utf8)!
            )
        }

        let response = try await repository.userActivityPage(
            username: "mobile",
            pageSize: 25,
            cursorLink: "https://example.com/api/v1/users/mobile/activity/?cursor=current-page"
        )

        XCTAssertEqual(response.nextCursor, nextLink)
        XCTAssertTrue(response.results.isEmpty)
        client.tokenProvider.clear()
    }

    func testDiaryRepositorySendsTagQueryAndLoadsPages() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIDiaryRepository(client: client)
        var requestedURLs: [String] = []

        RequestCaptureURLProtocol.handler = { request in
            requestedURLs.append(request.url?.absoluteString ?? "")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")

            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let query = components?.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "tag" }?.value, "comfort")

            if query.contains(where: { $0.name == "page" && $0.value == "2" }) {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    """
                    {
                      "count": 2,
                      "next": null,
                      "previous": "https://example.com/api/v1/diary/?tag=comfort",
                      "results": [\(TestFixtures.diaryEntryJSON(id: 2, mediaId: "551", title: "Second Tagged Log", tags: ["comfort"]))]
                    }
                    """.data(using: .utf8)!
                )
            }

            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "count": 2,
                  "next": "https://example.com/api/v1/diary/?tag=comfort&page=2",
                  "previous": null,
                  "results": [\(TestFixtures.diaryEntryJSON(id: 1, mediaId: "550", title: "First Tagged Log", tags: ["comfort"]))]
                }
                """.data(using: .utf8)!
            )
        }

        let entries = try await repository.list(tag: " comfort ")

        XCTAssertEqual(entries.map(\.id), [1, 2])
        XCTAssertEqual(requestedURLs, [
            "https://example.com/api/v1/diary/?tag=comfort&page_size=100",
            "https://example.com/api/v1/diary/?tag=comfort&page=2&page_size=100",
        ])
        client.tokenProvider.clear()
    }

    func testDiaryRepositorySendsProfileMenuFilters() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIDiaryRepository(client: client)

        RequestCaptureURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let query = components?.queryItems ?? []
            XCTAssertEqual(components?.path, "/api/v1/diary/")
            XCTAssertEqual(query.first { $0.name == "has_review" }?.value, "true")
            XCTAssertEqual(query.first { $0.name == "liked" }?.value, "true")

            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"count":0,"next":null,"previous":null,"results":[]}"#.data(using: .utf8)!
            )
        }

        let entries = try await repository.list(filter: DiaryFilter(hasReview: true, liked: true))

        XCTAssertTrue(entries.isEmpty)
        client.tokenProvider.clear()
    }

    func testDiaryRepositoryUpdatesEntry() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIDiaryRepository(client: client)

        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "PATCH")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.url?.path, "/api/v1/diary/42")

            let body = try JSONSerialization.jsonObject(with: requestBodyData(for: request)) as! [String: Any]
            XCTAssertEqual(body["review_title"] as? String, "Better")
            XCTAssertEqual(body["review"] as? String, "Updated")
            XCTAssertEqual(body["rating"] as? Int, 8)
            XCTAssertEqual(body["liked"] as? Bool, true)
            XCTAssertEqual(body["is_rewatch"] as? Bool, true)
            XCTAssertEqual(body["contains_spoilers"] as? Bool, true)
            XCTAssertEqual(body["visibility"] as? String, "private")
            XCTAssertEqual(body["tags"] as? [String], ["sharp"])

            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                TestFixtures.diaryEntryJSON(id: 42, mediaId: "550", title: "Liquid Form", tags: ["sharp"]).data(using: .utf8)!
            )
        }

        let entry = try await repository.update(
            id: 42,
            request: DiaryEntryUpdateRequest(
                consumedAt: nil,
                rating: Decimal(8),
                review: "Updated",
                reviewTitle: "Better",
                tags: ["sharp"],
                liked: true,
                isRewatch: true,
                containsSpoilers: true,
                visibility: "private"
            )
        )

        XCTAssertEqual(entry.id, 42)
        client.tokenProvider.clear()
    }

    func testDiaryRepositoryDeletesEntry() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIDiaryRepository(client: client)

        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.url?.path, "/api/v1/diary/42")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!,
                Data()
            )
        }

        try await repository.delete(id: 42)
        client.tokenProvider.clear()
    }

    func testProfileRepositoryLoadsLikedMediaPages() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIProfileRepository(client: client)
        var requestedURLs: [String] = []

        RequestCaptureURLProtocol.handler = { request in
            requestedURLs.append(request.url?.absoluteString ?? "")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")

            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let query = components?.queryItems ?? []
            XCTAssertEqual(components?.path, "/api/v1/me/liked-media/")

            if query.contains(where: { $0.name == "page" && $0.value == "2" }) {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    """
                    {
                      "count": 2,
                      "next": null,
                      "previous": "https://example.com/api/v1/me/liked-media/",
                      "results": [\(TestFixtures.mediaSummaryJSON(
                        mediaId: "album",
                        source: "musicbrainz",
                        mediaType: "music",
                        title: "Year Zero"
                      ))]
                    }
                    """.data(using: .utf8)!
                )
            }

            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "count": 2,
                  "next": "https://example.com/api/v1/me/liked-media/?page=2",
                  "previous": null,
                  "results": [\(TestFixtures.mediaSummaryJSON(mediaId: "550", title: "First Like"))]
                }
                """.data(using: .utf8)!
            )
        }

        let media = try await repository.likedMedia()

        XCTAssertEqual(media.map(\.title), ["First Like", "Year Zero"])
        XCTAssertEqual(media.map(\.ref.mediaType), ["movie", "music"])
        XCTAssertEqual(requestedURLs, [
            "https://example.com/api/v1/me/liked-media/",
            "https://example.com/api/v1/me/liked-media/?page=2",
        ])
        client.tokenProvider.clear()
    }

    func testProfileRepositoryLoadsPublicProfileByUsername() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIProfileRepository(client: client)

        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(request.url?.path, "/api/v1/users/mika")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "id": 2,
                  "username": "mika",
                  "display_name": "Mika",
                  "email": null,
                  "bio": "",
                  "pronouns": "",
                  "location": "",
                  "avatar_url": null,
                  "is_private": false,
                  "viewer_relationship": { "following": false, "followed_by": false, "requested": false, "blocked": false },
                  "counts": {
                    "followers": 0,
                    "following": 0,
                    "diary_entries": 1,
                    "lists": 1,
                    "library_items": 2,
                    "reviews": 1,
                    "planned_items": 1,
                    "liked_items": 1,
                    "tags": 1
                  },
                  "hall_of_fame": [
                    \(TestFixtures.mediaSummaryJSON(
                      mediaId: "album",
                      source: "musicbrainz",
                      mediaType: "music",
                      title: "Year Zero"
                    ))
                  ],
                  "preferences": {
                    "enabled_media_types": ["movie", "music"],
                    "date_format": "Y-m-d",
                    "time_format": "H:i",
                    "week_start_day": "monday",
                    "quick_watch_date": "current_date",
                    "release_notifications_enabled": false,
                    "daily_digest_enabled": false
                  }
                }
                """.data(using: .utf8)!
            )
        }

        let profile = try await repository.profile(username: "mika")

        XCTAssertEqual(profile.username, "mika")
        XCTAssertEqual(profile.counts.libraryItems, 2)
        XCTAssertEqual(profile.counts.likedItems, 1)
        XCTAssertEqual(profile.counts.tags, 1)
        XCTAssertEqual(profile.hallOfFamePicks.map(\.ref.mediaType), ["music"])
        XCTAssertEqual(profile.preferences.enabledMediaTypes, ["movie", "music"])
        client.tokenProvider.clear()
    }

    func testListRepositorySendsManagementRequests() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIListRepository(client: client)
        let ref = MediaRef(itemId: 42, source: "tmdb", mediaType: "movie", mediaId: "550", seasonNumber: nil, episodeNumber: nil)
        var requests: [(method: String?, url: String)] = []

        RequestCaptureURLProtocol.handler = { request in
            requests.append((request.httpMethod, request.url!.absoluteString))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")

            let method = request.httpMethod ?? ""
            let path = request.url!.path
            if method == "GET", path.hasSuffix("/lists/9/") || path.hasSuffix("/lists/9") {
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(query.first { $0.name == "include_items" }?.value, "false")
                XCTAssertNil(query.first { $0.name == "include_completion" })
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    TestFixtures.customListDetailJSON(id: 9, name: "Watch").data(using: .utf8)!
                )
            }
            if method == "GET", path.hasSuffix("/lists/featured/") || path.hasSuffix("/lists/featured") {
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertNil(query.first { $0.name == "include_completion" })
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    """
                    {"count":1,"next":null,"previous":null,"results":[\(TestFixtures.customListSummaryJSON(id: 8, name: "Featured"))]}
                    """.data(using: .utf8)!
                )
            }
            if method == "GET", path.hasSuffix("/lists/") || path.hasSuffix("/lists") {
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(query.first { $0.name == "ref[source]" }?.value, "tmdb")
                XCTAssertEqual(query.first { $0.name == "ref[media_type]" }?.value, "movie")
                XCTAssertEqual(query.first { $0.name == "ref[media_id]" }?.value, "550")
                XCTAssertNil(query.first { $0.name == "include_completion" })
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    #"{"count":0,"next":null,"previous":null,"results":[]}"#.data(using: .utf8)!
                )
            }
            if method == "POST", path.hasSuffix("/lists/") || path.hasSuffix("/lists") {
                let body = try JSONDecoder.api.decode(CustomListWriteRequestEcho.self, from: requestBodyData(for: request))
                XCTAssertEqual(body.name, "Watch")
                XCTAssertEqual(body.visibility, "private")
                XCTAssertEqual(body.isRanked, true)
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!,
                    TestFixtures.customListSummaryJSON(id: 9, name: "Watch").data(using: .utf8)!
                )
            }
            if method == "POST", path.hasSuffix("/lists/9/items/") || path.hasSuffix("/lists/9/items") {
                let body = try JSONDecoder.api.decode(ListItemWriteRequestEcho.self, from: requestBodyData(for: request))
                XCTAssertEqual(body.ref.mediaId, "550")
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!,
                    #"{"item":{"ref":{"item_id":42,"source":"tmdb","media_type":"movie","media_id":"550","season_number":null,"episode_number":null},"title":"Fight Club","image_url":null}}"#.data(using: .utf8)!
                )
            }
            if method == "PATCH", path.hasSuffix("/lists/9/items/reorder/") || path.hasSuffix("/lists/9/items/reorder") {
                let body = try JSONDecoder.api.decode(ListItemsReorderRequestEcho.self, from: requestBodyData(for: request))
                XCTAssertEqual(body.itemIds, [42, 17])
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    TestFixtures.customListDetailJSON(id: 9, name: "Watch").data(using: .utf8)!
                )
            }
            if method == "DELETE", path.hasSuffix("/lists/9/") || path.hasSuffix("/lists/9") {
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!,
                    Data()
                )
            }
            XCTFail("Unexpected request \(request.httpMethod ?? "") \(request.url!.absoluteString)")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!,
                Data()
            )
        }

        _ = try await repository.list(membershipFor: ref)
        let featured = try await repository.featured()
        _ = try await repository.detail(id: 9)
        _ = try await repository.create(CustomListWriteRequest(name: "Watch", description: "", visibility: "private", isRanked: true))
        _ = try await repository.addItem(listId: 9, ref: ref)
        _ = try await repository.reorderItems(listId: 9, itemIds: [42, 17])
        try await repository.delete(id: 9)

        XCTAssertEqual(featured.first?.name, "Featured")
        XCTAssertEqual(requests.map(\.method), ["GET", "GET", "GET", "POST", "POST", "PATCH", "DELETE"])
        client.tokenProvider.clear()
    }

    func testMediaRepositorySendsLikedMediaWriteBody() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIMediaRepository(client: client)
        let ref = MediaRef(itemId: nil, source: "tmdb", mediaType: "movie", mediaId: "550", seasonNumber: nil, episodeNumber: nil)
        var methods: [String] = []

        RequestCaptureURLProtocol.handler = { request in
            methods.append(request.httpMethod ?? "")
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/me/liked-media/")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            let body = try JSONDecoder.api.decode(HallOfFameItemWriteRequest.self, from: requestBodyData(for: request))
            XCTAssertEqual(body.ref.mediaId, "550")

            let liked = request.httpMethod == "POST"
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "liked": \(liked ? "true" : "false"),
                  "media": \(TestFixtures.mediaSummaryJSON(mediaId: "550", title: "Fight Club"))
                }
                """.data(using: .utf8)!
            )
        }

        let liked = try await repository.setLiked(ref: ref, liked: true)
        let unliked = try await repository.setLiked(ref: ref, liked: false)

        XCTAssertEqual(methods, ["POST", "DELETE"])
        XCTAssertTrue(liked.liked)
        XCTAssertFalse(unliked.liked)
        client.tokenProvider.clear()
    }

    func testDiaryRepositorySendsItemFilter() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIDiaryRepository(client: client)

        RequestCaptureURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let query = components?.queryItems ?? []
            XCTAssertEqual(components?.path, "/api/v1/diary/")
            XCTAssertEqual(query.first { $0.name == "item_id" }?.value, "42")

            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"count":0,"next":null,"previous":null,"results":[]}"#.data(using: .utf8)!
            )
        }

        let entries = try await repository.list(filter: DiaryFilter(itemId: 42))

        XCTAssertTrue(entries.isEmpty)
        client.tokenProvider.clear()
    }

    func testDiaryRepositorySendsMineTagQuery() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIDiaryRepository(client: client)

        RequestCaptureURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let query = components?.queryItems ?? []
            XCTAssertEqual(components?.path, "/api/v1/diary/tags/")
            XCTAssertEqual(query.first { $0.name == "mine" }?.value, "true")

            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"results":[{"name":"comfort","usage_count":2}]}"#.data(using: .utf8)!
            )
        }

        let tags = try await repository.tags(query: "", mine: true)

        XCTAssertEqual(tags.first?.name, "comfort")
        XCTAssertEqual(tags.first?.usageCount, 2)
        client.tokenProvider.clear()
    }

    func testDiaryRepositorySendsAllTagsQuery() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIDiaryRepository(client: client)

        RequestCaptureURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            let query = components?.queryItems ?? []
            XCTAssertEqual(components?.path, "/api/v1/diary/tags/")
            XCTAssertEqual(query.first { $0.name == "mine" }?.value, "true")
            XCTAssertEqual(query.first { $0.name == "all" }?.value, "true")

            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"results":[{"name":"comfort","usage_count":2},{"name":"rewatch","usage_count":1}]}"#.data(using: .utf8)!
            )
        }

        let tags = try await repository.allTags(mine: true)

        XCTAssertEqual(tags.map(\.name), ["comfort", "rewatch"])
        client.tokenProvider.clear()
    }

    @MainActor
    func testTaggedDiaryGridDeduplicatesMediaInOrder() throws {
        let first = try JSONDecoder.api.decode(
            DiaryEntry.self,
            from: TestFixtures.diaryEntryJSON(id: 1, mediaId: "550", title: "First Log", tags: ["comfort"]).data(using: .utf8)!
        )
        let duplicate = try JSONDecoder.api.decode(
            DiaryEntry.self,
            from: TestFixtures.diaryEntryJSON(id: 2, mediaId: "550", title: "Duplicate Log", tags: ["comfort"]).data(using: .utf8)!
        )
        let second = try JSONDecoder.api.decode(
            DiaryEntry.self,
            from: TestFixtures.diaryEntryJSON(
                id: 3,
                mediaId: "album",
                title: "Year Zero",
                tags: ["comfort"],
                source: "musicbrainz",
                mediaType: "music"
            ).data(using: .utf8)!
        )

        let media = TaggedDiaryViewModel.uniqueMedia(from: [first, duplicate, second])

        XCTAssertEqual(media.map(\.entry.id), [1, 3])
        XCTAssertEqual(media.map(\.media.ref.mediaId), ["550", "album"])
        XCTAssertEqual(media.map(\.media.ref.mediaType), ["movie", "music"])
    }

    @MainActor
    func testTaggedDiaryViewModelCallsUnauthorizedHandler() async {
        let repository = TaggedDiaryFixtureRepository(result: .failure(APIError.unauthorized))
        var didAuthorize = false
        let viewModel = TaggedDiaryViewModel(tag: "comfort", diaryRepository: repository) {
            didAuthorize = true
        }

        XCTAssertEqual(viewModel.filter.activeCount, 0)
        await viewModel.load()

        XCTAssertEqual(repository.requestedTags, ["comfort"])
        XCTAssertTrue(didAuthorize)
        XCTAssertNotNil(viewModel.errorMessage)
    }

    @MainActor
    func testTaggedDiaryViewModelLoadsEveryPage() async throws {
        let first = try JSONDecoder.api.decode(
            DiaryEntry.self,
            from: TestFixtures.diaryEntryJSON(id: 1, mediaId: "550", title: "First Log", tags: ["comfort"]).data(using: .utf8)!
        )
        let second = try JSONDecoder.api.decode(
            DiaryEntry.self,
            from: TestFixtures.diaryEntryJSON(id: 2, mediaId: "551", title: "Second Log", tags: ["comfort"]).data(using: .utf8)!
        )
        let repository = TaggedDiaryFixtureRepository(pages: [
            PagedResponse(count: 2, next: "https://example.com/api/v1/diary/?tag=comfort&page=2", previous: nil, results: [first]),
            PagedResponse(count: 2, next: nil, previous: "https://example.com/api/v1/diary/?tag=comfort", results: [second]),
        ])
        let viewModel = TaggedDiaryViewModel(tag: "comfort", diaryRepository: repository) {}

        await viewModel.load()

        XCTAssertEqual(viewModel.entries.map(\.id), [1, 2])
        XCTAssertEqual(viewModel.media.map(\.media.ref.mediaId), ["550", "551"])
        XCTAssertEqual(repository.requestedPages, [nil, "2"])
    }

    @MainActor
    func testTheLikesMediaBarShowsItsTypeAndTVTakesSeasonsAndEpisodes() {
        let likes = ["movie", "tv", "season", "episode", "book"].map { mediaSummary(id: $0, mediaType: $0, backdropURL: nil) }

        XCTAssertEqual(ProfileLikesView.liked(likes, ofType: "").map(\.title), ["movie", "tv", "season", "episode", "book"])
        XCTAssertEqual(ProfileLikesView.liked(likes, ofType: "tv").map(\.title), ["tv", "season", "episode"])
        XCTAssertEqual(ProfileLikesView.liked(likes, ofType: "book").map(\.title), ["book"])
    }

    func testDiaryLogDateLabelKeepsImportedCalendarDate() {
        XCTAssertEqual(DiaryLogFormat.dateLabel("2026-06-06T00:00:00Z"), "Jun 6, 2026")
        XCTAssertEqual(DiaryLogFormat.dateLabel("2026-06-06"), "Jun 6, 2026")
    }

    func testDiaryLogAgeLabelUsesCalendarComponents() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 5, day: 10, hour: 12)))
        let oneYearAndOneDayLater = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 6, day: 24, hour: 12)))

        XCTAssertNil(DiaryLogFormat.ageLabel("2024-05-10", now: now, calendar: calendar))
        XCTAssertNil(DiaryLogFormat.ageLabel("2024-05-11", now: now, calendar: calendar))
        XCTAssertEqual(DiaryLogFormat.ageLabel("2024-05-09", now: now, calendar: calendar), "1 day ago")
        XCTAssertEqual(DiaryLogFormat.ageLabel("2025-06-23", now: oneYearAndOneDayLater, calendar: calendar), "1 year and 1 day ago")
        XCTAssertEqual(DiaryLogFormat.ageLabel("2023-03-06", now: now, calendar: calendar), "1 year, 2 months and 4 days ago")
        XCTAssertEqual(DiaryLogFormat.ageLabel("2024-03-06", now: now, calendar: calendar), "2 months and 4 days ago")
        XCTAssertEqual(DiaryLogFormat.ageLabel("2023-03-06T00:00:00Z", now: now, calendar: calendar), "1 year, 2 months and 4 days ago")
    }

    func testMusicDetailDecodingAndReplacementPreservation() throws {
        let detail = try JSONDecoder.api.decode(
            MediaDetail.self,
            from: """
            {
              "ref": {"source": "musicbrainz", "media_type": "music", "media_id": "group-1"},
              "title": "Album",
              "music": {
                "release_group_mbid": "group-1",
                "primary_type": "Album",
                "secondary_types": [],
                "disambiguation": null,
                "annotation": null,
                "first_release_date": "2020",
                "release_count": 2,
                "artist_credit": [{"artist_mbid": "artist-1", "name": "Artist", "join_phrase": ""}],
                "cover_art": {"source": "cover_art_archive", "release_group_mbid": "group-1", "fallback_used": false},
                "representative_release": {
                  "release_mbid": "release-1",
                  "title": "Album",
                  "status": "Official",
                  "date": "2020-01",
                  "country": "US",
                  "barcode": null,
                  "selection_basis": "streaming_market_match",
                  "labels": [{"label_mbid": "label-1", "name": "Label", "catalog_number": null}],
                  "format": "Digital Media",
                  "is_deluxe_or_remastered": false,
                  "streaming_links": [{"service": "open.spotify.com", "url": "https://open.spotify.com/album/example"}],
                  "disc_count": 2,
                  "track_count": 2,
                  "media": [
                    {
                      "medium_mbid": "medium-1",
                      "position": 1,
                      "title": null,
                      "format": "Digital Media",
                      "track_count": 1,
                      "tracks": [{
                        "track_mbid": "track-1",
                        "disc_number": 1,
                        "position": 1,
                        "number": "A1",
                        "title": "First",
                        "length_ms": 1000,
                        "artist_credit": [{"artist_mbid": "artist-1", "name": "Artist", "join_phrase": ""}],
                        "recording": {"recording_mbid": "recording-1", "title": "First", "length_ms": 1001, "disambiguation": null, "first_release_date": null, "is_video": false, "isrcs": ["USAAA0000001"]}
                      }]
                    },
                    {
                      "medium_mbid": null,
                      "position": 2,
                      "title": "Bonus disc",
                      "format": "Digital Media",
                      "track_count": 1,
                      "tracks": [{
                        "track_mbid": "track-2",
                        "disc_number": 2,
                        "position": 1,
                        "number": "1",
                        "title": "Second",
                        "length_ms": null,
                        "artist_credit": [],
                        "recording": {"recording_mbid": "recording-2", "title": "Second", "length_ms": null, "disambiguation": null, "first_release_date": null, "is_video": false, "isrcs": []}
                      }]
                    }
                  ]
                }
              }
            }
            """.data(using: .utf8)!
        )

        XCTAssertEqual(detail.music?.representativeRelease?.media.count, 2)
        XCTAssertEqual(detail.music?.representativeRelease?.media[0].tracks[0].number, "A1")
        XCTAssertEqual(detail.music?.representativeRelease?.media[0].tracks[0].recording.isrcs, ["USAAA0000001"])
        XCTAssertEqual(detail.music?.representativeRelease?.streamingLinks.first?.service, "open.spotify.com")
        XCTAssertEqual(detail.replacingHasLiked(true).music?.representativeRelease?.releaseMbid, "release-1")
    }

    @MainActor
    func testRichMediaDetailAndReviewDecoding() throws {
        let detail = try JSONDecoder.api.decode(
            MediaDetail.self,
            from: TestFixtures.richMediaDetailJSON.data(using: .utf8)!
        )
        let tv = try JSONDecoder.api.decode(
            MediaDetail.self,
            from: TestFixtures.tvDetailJSON.data(using: .utf8)!
        )
        let season = try JSONDecoder.api.decode(
            MediaDetail.self,
            from: TestFixtures.seasonDetailJSON.data(using: .utf8)!
        )
        let anime = try JSONDecoder.api.decode(
            MediaDetail.self,
            from: TestFixtures.animeDetailJSON.data(using: .utf8)!
        )
        let reviews = try JSONDecoder.api.decode(
            PagedResponse<MediaReview>.self,
            from: TestFixtures.reviewsJSON.data(using: .utf8)!
        )

        XCTAssertEqual(detail.title, "Liquid Form")
        XCTAssertEqual(detail.userState?.diaryRating, "10.0")
        XCTAssertEqual(detail.userState?.diaryConsumedAt, "2026-06-20T12:00:00Z")
        XCTAssertEqual(detail.externalRatings?.count, 4)
        XCTAssertEqual(detail.externalRatings?.first { $0.source == "IMDb" }?.voteCount, 84231)
        XCTAssertNil(detail.externalRatings?.first { $0.source == "IMDb" }?.url)
        XCTAssertNil(detail.externalRatings?.first { $0.source == "IMDb" }?.destinationURL)
        XCTAssertEqual(detail.customBackdropUrl, "https://example.com/custom-backdrop.jpg")
        XCTAssertEqual(detail.cast?.first?.character, "Mika")
        XCTAssertEqual(detail.relatedSections?.first?.items.first?.title, "Pulp Fiction")
        XCTAssertEqual(tv.seasons?.first?.seasonNumber, 1)
        XCTAssertEqual(season.episodes?.first?.runtime, "49m")
        XCTAssertEqual(season.episodes?.first?.overview, "Ada finds the first card.")
        XCTAssertEqual(anime.relatedSections?.count, 2)
        XCTAssertEqual(anime.title, "Shingeki no Kyojin")
        XCTAssertEqual(anime.displayTitle, "Attack on Titan")
        XCTAssertEqual(anime.displayBackdropURL, "https://img.example/banner.jpg")
        XCTAssertEqual(anime.cast?.first?.name, "Yuki Kaji")
        XCTAssertEqual(anime.characters?.first?.role, "Main")
        let studioCredits: [MediaCompanyCredit]
        if case let .array(values)? = anime.details?["company_credits"] {
            studioCredits = values.compactMap(MediaCompanyCredit.init(json:))
        } else {
            studioCredits = []
        }
        XCTAssertEqual(studioCredits.map(\.name), ["Sunrise", "Bones"])
        XCTAssertTrue(studioCredits.allSatisfy { $0.hasRole(.studio) })
        XCTAssertEqual(anime.relatedSections?.first?.items.first?.relation, "Sequel")
        XCTAssertEqual(anime.relatedSections?.first?.items.first?.displayTitle, "Attack on Titan: The Final Season")
        XCTAssertEqual(anime.externalRatings?.first?.url, "https://myanimelist.net/anime/1")
        XCTAssertEqual(anime.externalRatings?.first?.destinationURL?.absoluteString, "https://myanimelist.net/anime/1")
        XCTAssertEqual(anime.externalRatings?.last?.source, "AniList")
        XCTAssertEqual(reviews.results.first?.reviewTitle, "A pulse under glass")
        XCTAssertEqual(reviews.results.last?.containsSpoilers, true)
    }

    func testMangaDetailEnrichmentDecoding() throws {
        let manga = try JSONDecoder.api.decode(
            MediaDetail.self,
            from: """
            {
              "ref": {"source": "mal", "media_type": "manga", "media_id": "23390"},
              "title": "Shingeki no Kyojin",
              "display_title": "Attack on Titan",
              "backdrop_url": "https://img.example/banner.jpg",
              "details": {"number_of_chapters": 141},
              "characters": [
                {"id": "character:1", "name": "Eren Yeager", "role": "Main", "image_url": "https://img.example/eren.jpg"}
              ],
              "crew": [
                {"id": "mal:11705", "name": "Hajime Isayama", "role": "Story & Art", "image_url": "https://img.example/isayama.jpg"}
              ],
              "related_sections": [
                {
                  "id": "relations",
                  "title": "Related",
                  "items": [
                    {
                      "ref": {"source": "mal", "media_type": "anime", "media_id": "16498"},
                      "title": "Shingeki no Kyojin",
                      "display_title": "Attack on Titan",
                      "relation": "Adaptation"
                    }
                  ]
                }
              ]
            }
            """.data(using: .utf8)!
        )

        XCTAssertEqual(manga.displayTitle, "Attack on Titan")
        XCTAssertEqual(manga.displayBackdropURL, "https://img.example/banner.jpg")
        XCTAssertEqual(manga.characters?.first?.role, "Main")
        XCTAssertEqual(manga.crew?.first?.role, "Story & Art")
        if case let .number(chapters)? = manga.details?["number_of_chapters"] {
            XCTAssertEqual(chapters, 141)
        } else {
            XCTFail("Expected manga chapter count")
        }
        XCTAssertEqual(MediaCreditPresentation.make(for: manga)?.people.map(\.name), ["Hajime Isayama"])
        XCTAssertEqual(manga.relatedSections?.first?.items.first?.ref.mediaType, "anime")
        XCTAssertEqual(manga.relatedSections?.first?.items.first?.relation, "Adaptation")
    }

    func testExternalRatingDestinationURLAcceptsOnlyAbsoluteHTTPURLs() throws {
        let ratings = try JSONDecoder.api.decode(
            [ExternalRating].self,
            from: """
            [
              { "source": "HTTP", "value": "8", "url": "http://example.com/media/1" },
              { "source": "JavaScript", "value": "8", "url": "javascript:alert(1)" },
              { "source": "File", "value": "8", "url": "file:///tmp/media" },
              { "source": "Relative", "value": "8", "url": "/media/1" },
              { "source": "Missing Host", "value": "8", "url": "https:///media/1" }
            ]
            """.data(using: .utf8)!
        )

        XCTAssertEqual(ratings[0].destinationURL?.absoluteString, "http://example.com/media/1")
        for rating in ratings.dropFirst() {
            XCTAssertNil(rating.destinationURL, "Expected \(rating.source) URL to be rejected")
        }
    }

    func testMediaCreditPresentationUsesPluralCreditsAndLegacyFallback() throws {
        let movie = try JSONDecoder.api.decode(MediaDetail.self, from: TestFixtures.richMediaDetailJSON.data(using: .utf8)!)
        let tv = try JSONDecoder.api.decode(MediaDetail.self, from: TestFixtures.tvDetailJSON.data(using: .utf8)!)
        let legacy = MediaDetail(
            ref: MediaRef(itemId: nil, source: "tmdb", mediaType: "movie", mediaId: "1", seasonNumber: nil, episodeNumber: nil),
            title: "Legacy",
            details: ["director": .string("Legacy Director"), "director_id": .number(7)]
        )
        let malformed = MediaDetail(
            ref: MediaRef(itemId: nil, source: "tmdb", mediaType: "tv", mediaId: "2", seasonNumber: nil, episodeNumber: nil),
            title: "Malformed",
            details: [
                "creators": .array([
                    .object(["id": .string("1"), "name": .string("Creator One")]),
                    .object(["id": .string("1"), "name": .string("Creator One")]),
                    .object(["name": .string(" ")]),
                    .string("not a person"),
                ]),
            ]
        )

        let movieCredits = try XCTUnwrap(MediaCreditPresentation.make(for: movie))
        XCTAssertEqual(movieCredits.label, "Directors")
        XCTAssertEqual(movieCredits.people.map(\.name), ["The Alchemist", "Mica Levi", "Jordan Peele"])
        XCTAssertEqual(movieCredits.heroPeople.map(\.name), ["The Alchemist", "Mica Levi"])
        XCTAssertEqual(movieCredits.heroMoreCount, 1)
        XCTAssertEqual(movieCredits.people.first?.personRef?.id, "c1")

        let tvCredits = try XCTUnwrap(MediaCreditPresentation.make(for: tv))
        XCTAssertEqual(tvCredits.label, "Creators")
        XCTAssertEqual(tvCredits.people.count, 5)
        XCTAssertEqual(tvCredits.heroPeople.count, 2)
        XCTAssertEqual(tvCredits.heroMoreCount, 3)

        let legacyCredits = try XCTUnwrap(MediaCreditPresentation.make(for: legacy))
        XCTAssertEqual(legacyCredits.label, "Director")
        XCTAssertEqual(legacyCredits.people.map(\.name), ["Legacy Director"])
        XCTAssertEqual(legacyCredits.people.first?.personRef?.id, "7")

        XCTAssertEqual(MediaCreditPresentation.make(for: malformed)?.people.map(\.name), ["Creator One"])
    }

    @MainActor
    func testProfileViewModelRemovesHallOfFamePickAndSavesTheRest() async {
        let movie = composerMedia("movie", itemID: 1, mediaType: "movie")
        let album = composerMedia("album", itemID: 2, mediaType: "music")
        let repository = HallOfFameProfileRepository(profile: profileFixture(hallOfFame: [movie, album]))
        let viewModel = ProfileViewModel(
            profileRepository: repository,
            trackingRepository: ScriptedLibraryTrackingRepository(responses: [:]),
            activityRepository: ScriptedHomeActivityRepository(items: []),
            onUnauthorized: {}
        )

        await viewModel.load()
        await viewModel.removeHallOfFamePick(movie)

        XCTAssertEqual(repository.savedRefs, [[album.ref]])
        XCTAssertEqual(viewModel.profile?.hallOfFamePicks.map(\.id), [album.id])
    }

    /// The owner's lists tagged "profile" are pinned, the last edited three.
    @MainActor
    func testProfileViewModelPinsTheLastEditedThreeListsTaggedProfile() async {
        let owner = UserSummary(id: 1, username: "mobile", displayName: "Mobile", avatarUrl: nil)
        let lists = (1...4).map { id in
            CustomListSummary(
                id: id,
                name: "List \(id)",
                slug: "list-\(id)",
                description: "",
                tags: ["Profile"],
                visibility: "public",
                owner: owner,
                itemsCount: 1,
                likeCount: 0
            )
        }
        let listRepository = PinnedListsRepository(lists: lists)
        let viewModel = ProfileViewModel(
            profileRepository: HallOfFameProfileRepository(profile: profileFixture()),
            trackingRepository: ScriptedLibraryTrackingRepository(responses: [:]),
            activityRepository: ScriptedHomeActivityRepository(items: []),
            listRepository: listRepository,
            onUnauthorized: {}
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.pinnedLists?.map(\.id), [1, 2, 3])
        XCTAssertEqual(listRepository.requests.map(\.tag), ["profile"])
        XCTAssertEqual(listRepository.requests.map(\.owner), ["mobile"])
        XCTAssertEqual(listRepository.requests.map(\.browse.sort), [.updated])
        XCTAssertEqual(listRepository.requests.map(\.browse.resolvedDirection), [.desc])
    }

    @MainActor
    func testProfileViewModelLoadsYourYearAfterTheProfile() async {
        let year = ProfileYear(
            year: 2026,
            titles: 3,
            mediaTypes: [StatsMediaTypeCount(mediaType: "movie", titles: 3, logs: 3)],
            time: StatsTime(rows: [], hoursTotal: nil),
            posters: []
        )
        let repository = HallOfFameProfileRepository(profile: profileFixture(), year: year)
        let viewModel = ProfileViewModel(
            profileRepository: repository,
            trackingRepository: ScriptedLibraryTrackingRepository(responses: [:]),
            activityRepository: ScriptedHomeActivityRepository(items: []),
            onUnauthorized: {}
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.year, year)
        // Your own profile asks for your own year.
        XCTAssertEqual(repository.yearUsernames, [nil])
    }

    @MainActor
    func testProfileViewModelPutsHallOfFamePickBackWhenRemoveFails() async {
        let movie = composerMedia("movie", itemID: 1, mediaType: "movie")
        let repository = HallOfFameProfileRepository(
            profile: profileFixture(hallOfFame: [movie]),
            saveError: URLError(.notConnectedToInternet)
        )
        let viewModel = ProfileViewModel(
            profileRepository: repository,
            trackingRepository: ScriptedLibraryTrackingRepository(responses: [:]),
            activityRepository: ScriptedHomeActivityRepository(items: []),
            onUnauthorized: {}
        )

        await viewModel.load()
        await viewModel.removeHallOfFamePick(movie)

        XCTAssertEqual(viewModel.profile?.hallOfFamePicks.map(\.id), [movie.id])
        XCTAssertNotNil(viewModel.hofErrorMessage)
    }

    /// TV-701: Continue Watching lists shows, so the TV row is a show loaded through Continue Watching; it used to
    /// be an In progress season.
    @MainActor
    func testProfileViewModelLoadsInProgressAcrossEnabledMediaTypes() async {
        let trackingRepository = ScriptedLibraryTrackingRepository(responses: [
            "movie:": PagedResponse(
                count: 1,
                next: nil,
                previous: nil,
                results: [
                    libraryItem(
                        id: "1",
                        title: "Older Movie",
                        mediaType: "movie",
                        status: "In progress",
                        updatedAt: "2026-06-20T12:00:00Z"
                    )
                ]
            ),
            "tv:": PagedResponse(
                count: 1,
                next: nil,
                previous: nil,
                results: [
                    libraryItem(
                        id: "2",
                        title: "Newest Show",
                        mediaType: "tv",
                        status: "In progress",
                        updatedAt: "2026-06-22T12:00:00Z"
                    )
                ]
            ),
            "book:": PagedResponse(
                count: 1,
                next: nil,
                previous: nil,
                results: [
                    libraryItem(
                        id: "3",
                        title: "Middle Book",
                        mediaType: "book",
                        status: "In progress",
                        updatedAt: "2026-06-21T12:00:00Z"
                    )
                ]
            ),
            "music:": PagedResponse(
                count: 1,
                next: nil,
                previous: nil,
                results: [
                    libraryItem(
                        id: "album",
                        title: "Newest Album",
                        mediaType: "music",
                        status: "In progress",
                        updatedAt: "2026-06-23T12:00:00Z"
                    )
                ]
            ),
        ])
        let viewModel = ProfileViewModel(
            profileRepository: HallOfFameProfileRepository(
                profile: profileFixture(enabledMediaTypes: ["movie", "tv", "book", "music"])
            ),
            trackingRepository: trackingRepository,
            activityRepository: ScriptedHomeActivityRepository(items: []),
            onUnauthorized: {}
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.inProgressItems.map(\.media.title), ["Newest Album", "Newest Show", "Middle Book", "Older Movie"])
        XCTAssertEqual(viewModel.inProgressItems.first?.media.ref.mediaType, "music")
        XCTAssertEqual(trackingRepository.requests, [
            LibraryTrackingRequest(mediaType: "movie", page: nil, status: "In progress"),
            // Continue Watching (here through the repository default, which lists In progress shows).
            LibraryTrackingRequest(mediaType: "tv", page: nil, status: "In progress"),
            LibraryTrackingRequest(mediaType: "book", page: nil, status: "In progress"),
            LibraryTrackingRequest(mediaType: "music", page: nil, status: "In progress")
        ])
    }

    @MainActor
    func testProfileViewModelLoadsRecentActivityFromActivityRepository() async {
        let activityRepository = ScriptedHomeActivityRepository(items: [
            activityItem(id: 1, title: "Progress"),
            activityItem(
                id: 2,
                title: "Year Zero",
                type: "diary_created",
                previous: nil,
                current: nil,
                rating: "8.0",
                liked: true,
                mediaType: "music"
            )
        ])
        let viewModel = ProfileViewModel(
            profileRepository: HallOfFameProfileRepository(
                profile: profileFixture(enabledMediaTypes: ["movie"])
            ),
            trackingRepository: ScriptedLibraryTrackingRepository(responses: [:]),
            activityRepository: activityRepository,
            onUnauthorized: {}
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.recentActivityItems.map(\.type), ["progress_updated", "diary_created"])
        guard case let .media(recentMedia)? = ProfileRecentActivityRailModel.items(from: viewModel.recentActivityItems).last?.subject else {
            return XCTFail("Expected media activity")
        }
        XCTAssertEqual(recentMedia.ref.mediaType, "music")
        XCTAssertEqual(ActivityFeedPresentation.actionText(for: viewModel.recentActivityItems[1]), "listened to an album")
        XCTAssertEqual(activityRepository.requests, [ActivityRequest(username: "mobile", limit: ProfileRecentActivityRailModel.fetchLimit)])
    }

    func testDailyProgressReadsAsItsSummaryAndTheRailShowsEachTitleOnce() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let actor = #"{"id": 1, "username": "mobile", "display_name": "Mobile", "avatar_url": null}"#
        let show = #"{"ref": {"source": "tmdb", "media_type": "tv", "media_id": "1396"}, "title": "Severance"}"#
        let album = #"{"ref": {"source": "musicbrainz", "media_type": "music", "media_id": "a"}, "title": "Year Zero"}"#
        func progressDay(_ id: Int, _ day: String, _ summary: String, _ label: String) -> String {
            """
            {"id": -\(id), "type": "progress_updated", "created_at": "\(day)T20:00:00Z", "consumed_at": "\(day)",
             "actor": \(actor), "media": \(show), "person": null,
             "object": {"type": "progress_day", "id": \(id), "summary": "\(summary)", "label": "\(label)"}}
            """
        }
        let log = """
        {"id": 9, "type": "diary_created", "created_at": "2026-10-24T20:00:00Z", "consumed_at": "2026-10-24",
         "actor": \(actor), "media": \(album), "person": null,
         "object": {"type": "diary", "id": 9, "rating": "4.5", "liked": false}}
        """
        let page = try decoder.decode(
            ActivityCursorResponse.self,
            from: Data(
                """
                {"next_cursor": null, "previous_cursor": null, "results": [
                  \(progressDay(3, "2026-10-26", "watched 4 episodes", "4 episodes")),
                  \(progressDay(2, "2026-10-25", "watched 1 episode", "1 episode")),
                  \(log)
                ]}
                """.utf8
            )
        )
        let today = page.results[0]

        XCTAssertEqual(ActivityFeedPresentation.actionText(for: today), "watched 4 episodes")
        XCTAssertNil(page.results[2].object.isRewatch)
        XCTAssertEqual(ActivityDestination.resolve(today), .progress(3))
        XCTAssertEqual(
            ActivityFeedPresentation.actionText(for: activityItem(id: 4, title: "Older server")),
            "updated progress"
        )
        XCTAssertEqual(
            ProfileRecentActivityRailModel.items(from: page.results).map(\.id),
            [-3, 9]
        )
    }

    @MainActor
    func testProfileViewModelLoadsPrivateProfileWithMusicFavorite() async {
        let album = composerMedia("album", itemID: 902, mediaType: "music")
        let viewModel = ProfileViewModel(
            profileRepository: HallOfFameProfileRepository(
                profile: profileFixture(
                    hallOfFame: [album],
                    enabledMediaTypes: ["movie", "music"],
                    isPrivate: true
                )
            ),
            trackingRepository: ScriptedLibraryTrackingRepository(responses: [:]),
            activityRepository: ScriptedHomeActivityRepository(items: []),
            onUnauthorized: {}
        )

        await viewModel.load()

        XCTAssertTrue(viewModel.profile?.isPrivate == true)
        XCTAssertEqual(
            ProfileFavorites.slots(
                from: viewModel.profile?.hallOfFamePicks ?? [],
                enabledMediaTypes: viewModel.profile?.preferences.enabledMediaTypes ?? []
            ).map(\.item?.id),
            [album.id]
        )
    }

    @MainActor
    func testProfileViewModelCancellationPreservesLoadedProfile() async {
        let profile = profileFixture(enabledMediaTypes: [])
        let repository = ScriptedProfileRepository(results: [
            .success(profile),
            .failure(CancellationError()),
        ])
        let viewModel = ProfileViewModel(
            profileRepository: repository,
            trackingRepository: ScriptedLibraryTrackingRepository(responses: [:]),
            activityRepository: ScriptedHomeActivityRepository(items: []),
            onUnauthorized: {}
        )

        await viewModel.load()
        await viewModel.reload()

        XCTAssertEqual(viewModel.profile?.id, profile.id)
        XCTAssertNil(viewModel.errorMessage)
        XCTAssertFalse(viewModel.isLoading)
    }

    @MainActor
    func testOwnProfileRefreshesInProgressEachTimeItAppears() async {
        let trackingRepository = ScriptedLibraryTrackingRepository(responses: [
            "book:": PagedResponse(
                count: 1,
                next: nil,
                previous: nil,
                results: [libraryItem(id: "7", title: "Removed Book", mediaType: "book", status: "In progress")]
            ),
        ])
        let viewModel = ProfileViewModel(
            profileRepository: HallOfFameProfileRepository(
                profile: profileFixture(enabledMediaTypes: ["book"])
            ),
            trackingRepository: trackingRepository,
            activityRepository: ScriptedHomeActivityRepository(items: []),
            onUnauthorized: {}
        )

        await viewModel.loadOnAppear()
        XCTAssertEqual(viewModel.inProgressItems.map(\.media.title), ["Removed Book"])

        // The book leaves the library somewhere else, then the profile appears again.
        trackingRepository.responses = [:]
        await viewModel.loadOnAppear()

        XCTAssertEqual(viewModel.inProgressItems.map(\.media.title), [])
    }

    @MainActor
    func testProfileRefreshKeepsShownSectionsInsteadOfLoadingPlaceholders() async {
        let trackingRepository = ScriptedLibraryTrackingRepository(responses: [:])
        let activityRepository = ScriptedHomeActivityRepository(items: [])
        let viewModel = ProfileViewModel(
            profileRepository: HallOfFameProfileRepository(
                profile: profileFixture(enabledMediaTypes: ["book"])
            ),
            trackingRepository: trackingRepository,
            activityRepository: activityRepository,
            onUnauthorized: {}
        )
        var inProgressLoadingStates: [Bool] = []
        var activityLoadingStates: [Bool] = []
        trackingRepository.onList = { inProgressLoadingStates.append(viewModel.isLoadingInProgress) }
        activityRepository.onRequest = { activityLoadingStates.append(viewModel.isLoadingActivity) }

        await viewModel.load()
        await viewModel.reload()

        // The first load shows placeholders; the refresh keeps "Nothing in progress yet" and "No activity yet" up.
        XCTAssertEqual(inProgressLoadingStates, [true, false])
        XCTAssertEqual(activityLoadingStates, [true, false])
        XCTAssertFalse(viewModel.isLoadingInProgress)
        XCTAssertFalse(viewModel.isLoadingActivity)
    }

    func testHardcoverBookSeriesRelatedSectionDecoding() throws {
        let data = """
        {
          "ref": { "item_id": null, "source": "hardcover", "media_type": "book", "media_id": "377193", "season_number": null, "episode_number": null },
          "title": "Harry Potter and the Sorcerer's Stone",
          "related_sections": [
            {
              "id": "series",
              "title": "Harry Potter",
              "items": [
                { "ref": { "item_id": null, "source": "hardcover", "media_type": "book", "media_id": "377193", "season_number": null, "episode_number": null }, "title": "Harry Potter and the Sorcerer's Stone", "image_url": "https://example.com/hp1.jpg" },
                { "ref": { "item_id": null, "source": "hardcover", "media_type": "book", "media_id": "377194", "season_number": null, "episode_number": null }, "title": "Harry Potter and the Chamber of Secrets", "image_url": "https://example.com/hp2.jpg" }
              ]
            }
          ]
        }
        """.data(using: .utf8)!

        let detail = try JSONDecoder.api.decode(MediaDetail.self, from: data)

        XCTAssertEqual(detail.relatedSections?.first?.id, "series")
        XCTAssertEqual(detail.relatedSections?.first?.title, "Harry Potter")
        XCTAssertEqual(detail.relatedSections?.first?.items.map(\.title), [
            "Harry Potter and the Sorcerer's Stone",
            "Harry Potter and the Chamber of Secrets",
        ])
    }

    func testAnimeSeriesRelatedSectionDecoding() throws {
        let data = """
        {
          "ref": { "item_id": null, "source": "mal", "media_type": "anime", "media_id": "16498", "season_number": null, "episode_number": null },
          "title": "Shingeki no Kyojin",
          "display_title": "Attack on Titan",
          "details": {
            "series_id": "16498",
            "series_source": "mal",
            "series_media_type": "anime",
            "series_name": "Attack on Titan",
            "series_position": 1
          },
          "related_sections": [
            {
              "id": "series",
              "title": "Attack on Titan",
              "items": [
                {
                  "ref": { "item_id": null, "source": "mal", "media_type": "anime", "media_id": "16498", "season_number": null, "episode_number": null },
                  "title": "Shingeki no Kyojin",
                  "display_title": "Attack on Titan",
                  "subtitle": "TV · 2013 · 25 episodes",
                  "position": 1
                }
              ]
            }
          ]
        }
        """.data(using: .utf8)!

        let detail = try JSONDecoder.api.decode(MediaDetail.self, from: data)

        XCTAssertEqual(detail.displayTitle, "Attack on Titan")
        XCTAssertEqual(detail.details?["series_id"]?.stringValue, "16498")
        XCTAssertEqual(detail.relatedSections?.first?.title, "Attack on Titan")
        XCTAssertEqual(detail.relatedSections?.first?.items.first?.subtitle, "TV · 2013 · 25 episodes")
        XCTAssertEqual(detail.relatedSections?.first?.items.first?.position, 1)
    }

    func testCommunityStatsDecodesRatingDistribution() throws {
        let data = """
        {
          "average_rating": "8.0",
          "rating_count": 2,
          "diary_count": 3,
          "review_count": 1,
          "liked_count": 0,
          "rating_distribution": [
            { "rating": "8.0", "count": 2 }
          ]
        }
        """.data(using: .utf8)!

        let stats = try JSONDecoder.api.decode(CommunityStats.self, from: data)

        XCTAssertEqual(stats.averageRating, "8.0")
        XCTAssertEqual(stats.ratingDistribution.first?.rating, "8.0")
        XCTAssertEqual(stats.ratingDistribution.first?.count, 2)
    }

    func testMediaDetailDecodesSynopsisFallback() throws {
        let data = """
        {
          "ref": { "item_id": null, "source": "tmdb", "media_type": "movie", "media_id": "24428", "season_number": null, "episode_number": null },
          "title": "The Avengers",
          "subtitle": "2012",
          "synopsis": "Earth's mightiest heroes must come together.",
          "image_url": "https://example.com/poster.jpg",
          "poster_accent_color": null,
          "release_date": "2012-05-04",
          "default_source": "tmdb",
          "user_state": null,
          "backdrop_url": null,
          "details": {},
          "related": {},
          "providers": null,
          "community": null,
          "external_ratings": null,
          "reviews": null,
          "cast": null,
          "crew": null,
          "related_sections": null,
          "episodes": null,
          "seasons": null,
          "custom_poster_url": null
        }
        """.data(using: .utf8)!

        let detail = try JSONDecoder.api.decode(MediaDetail.self, from: data)

        XCTAssertEqual(detail.synopsis, "Earth's mightiest heroes must come together.")
        XCTAssertEqual(detail.displaySynopsis, "Earth's mightiest heroes must come together.")
    }

    func testMediaDetailPrefersOverviewOverSynopsis() throws {
        let data = """
        {
          "ref": { "item_id": null, "source": "tmdb", "media_type": "movie", "media_id": "24428", "season_number": null, "episode_number": null },
          "title": "The Avengers",
          "subtitle": "2012",
          "overview": "When an unexpected enemy emerges.",
          "synopsis": "Earth's mightiest heroes must come together.",
          "image_url": null,
          "poster_accent_color": null,
          "release_date": "2012-05-04",
          "default_source": "tmdb",
          "user_state": null,
          "backdrop_url": null,
          "details": {},
          "related": {},
          "providers": null,
          "community": null,
          "external_ratings": null,
          "reviews": null,
          "cast": null,
          "crew": null,
          "related_sections": null,
          "episodes": null,
          "seasons": null,
          "custom_poster_url": null
        }
        """.data(using: .utf8)!

        let detail = try JSONDecoder.api.decode(MediaDetail.self, from: data)

        XCTAssertEqual(detail.displaySynopsis, "When an unexpected enemy emerges.")
    }

    func testCloudflareTunnelErrorMessage() {
        let error = APIError.httpStatus(
            530,
            """
            {"errors":[{"code":1033,"message":"Cloudflare Tunnel error","detail":"Cloudflare is currently unable to resolve the requested application."}]}
            """
        )

        let message = error.localizedDescription
        XCTAssertTrue(message.contains("Can't reach"))
        XCTAssertTrue(message.contains("Cloudflare tunnel"))
    }

    func testAPIErrorSurfacesFieldValidationMessage() {
        let error = APIError.httpStatus(
            400,
            #"{"username":["A user with that username already exists."]}"#
        )

        XCTAssertEqual(
            error.localizedDescription,
            "Username: A user with that username already exists."
        )
    }

    func testAPIErrorSurfacesNonFieldValidationMessageWithoutInternalKey() {
        let error = APIError.httpStatus(
            400,
            #"{"non_field_errors":["Invalid username/email or password."]}"#
        )

        XCTAssertEqual(error.localizedDescription, "Invalid username/email or password.")
    }

    func testAPIErrorDoesNotExposeUnknownServerPayload() {
        let error = APIError.httpStatus(
            500,
            #"{"debug":"internal stack detail"}"#
        )

        XCTAssertFalse(error.localizedDescription.contains("internal stack detail"))
        XCTAssertTrue(error.localizedDescription.contains("HTTP 500"))
    }

    func testAPIClientBuildsPrefixedPaths() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com/root")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )

        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/root/api/v1/health/")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"status":"ok","version":"v1","time":"now"}"#.data(using: .utf8)!
            )
        }

        let response: HealthResponse = try await client.get("/health/")
        XCTAssertEqual(response.status, "ok")
    }

    func testAPIClientPreservesCancellation() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        defer { RequestCaptureURLProtocol.handler = nil }

        RequestCaptureURLProtocol.handler = { _ in
            throw URLError(.cancelled)
        }

        do {
            let _: HealthResponse = try await client.get("/health/")
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            // Expected: cancellation is lifecycle control, not an API failure.
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    func testAPIClientPreservesTrailingSlashForDjangoEndpoints() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )

        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/auth/login/")
            XCTAssertEqual(request.httpMethod, "POST")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "access": "access",
                  "refresh": "refresh",
                  "user": {
                    "id": 1,
                    "username": "mobile",
                    "display_name": "Mobile",
                    "is_private": false
                  }
                }
                """.data(using: .utf8)!
            )
        }

        // The login stores its tokens in the real Keychain, which the host app shares: put back what was there.
        let store = KeychainTokenStore.shared
        let (savedAccess, savedRefresh) = (store.accessToken, store.refreshToken)
        defer {
            store.accessToken = savedAccess
            store.refreshToken = savedRefresh
        }

        let service = AuthService(client: client)
        let user = try await service.login(usernameOrEmail: "mobile", password: "password")
        XCTAssertEqual(user.username, "mobile")
    }

    func testAPIClientRefreshesAccessTokenAndRetriesAuthenticatedRequest() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.clear()
        client.tokenProvider.accessToken = "expired"
        client.tokenProvider.refreshToken = "refresh-token"
        defer {
            RequestCaptureURLProtocol.handler = nil
            client.tokenProvider.clear()
        }

        var paths: [String] = []
        RequestCaptureURLProtocol.handler = { request in
            paths.append(request.url?.path ?? "")
            switch paths.count {
            case 1:
                XCTAssertEqual(request.url?.path, "/api/v1/health")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer expired")
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!,
                    Data()
                )
            case 2:
                XCTAssertEqual(request.url?.path, "/api/v1/auth/refresh")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertTrue(String(data: requestBodyData(for: request), encoding: .utf8)?.contains("refresh-token") == true)
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    #"{"access":"fresh-access","refresh":"new-refresh"}"#.data(using: .utf8)!
                )
            case 3:
                XCTAssertEqual(request.url?.path, "/api/v1/health")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh-access")
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    #"{"status":"ok","version":"v1","time":"now"}"#.data(using: .utf8)!
                )
            default:
                XCTFail("Unexpected request \(request.url?.absoluteString ?? "")")
                return (
                    HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!,
                    Data()
                )
            }
        }

        let response: HealthResponse = try await client.get("/health/", authenticated: true)

        XCTAssertEqual(response.status, "ok")
        XCTAssertEqual(paths, ["/api/v1/health", "/api/v1/auth/refresh", "/api/v1/health"])
        XCTAssertEqual(client.tokenProvider.accessToken, "fresh-access")
        XCTAssertEqual(client.tokenProvider.refreshToken, "new-refresh")
    }

    func testAPIClientClearsTokensWhenRefreshFails() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.clear()
        client.tokenProvider.accessToken = "expired"
        client.tokenProvider.refreshToken = "refresh-token"
        defer {
            RequestCaptureURLProtocol.handler = nil
            client.tokenProvider.clear()
        }

        var paths: [String] = []
        RequestCaptureURLProtocol.handler = { request in
            paths.append(request.url?.path ?? "")
            // Only the API's own JSON error envelope counts as the server rejecting the refresh token.
            return (
                HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!,
                #"{"error":{"code":"token_not_valid","message":"Token is blacklisted","fields":null,"request_id":null}}"#.data(using: .utf8)!
            )
        }

        do {
            let _: HealthResponse = try await client.get("/health/", authenticated: true)
            XCTFail("Expected unauthorized after refresh failure")
        } catch APIError.unauthorized {
            XCTAssertEqual(paths, ["/api/v1/health", "/api/v1/auth/refresh"])
            XCTAssertNil(client.tokenProvider.accessToken)
            XCTAssertNil(client.tokenProvider.refreshToken)
        }
    }

    func testMediaRepositoryBuildsPosterRequests() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        let repository = APIMediaRepository(client: client)
        let ref = MediaRef(itemId: nil, source: "tmdb", mediaType: "movie", mediaId: "550", seasonNumber: nil, episodeNumber: nil)

        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/media/tmdb/movie/550/posters/")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"posters":[]}"#.data(using: .utf8)!
            )
        }
        _ = try await repository.posters(ref: ref)

        let bookRef = MediaRef(itemId: nil, source: "openlibrary", mediaType: "book", mediaId: "OL7353617M", seasonNumber: nil, episodeNumber: nil)
        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/media/openlibrary/book/OL7353617M/posters/")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"posters":[]}"#.data(using: .utf8)!
            )
        }
        _ = try await repository.posters(ref: bookRef)

        let seasonRef = MediaRef(itemId: nil, source: "tmdb", mediaType: "season", mediaId: "1399", seasonNumber: 1, episodeNumber: nil)
        let episodeRef = MediaRef(itemId: nil, source: "tmdb", mediaType: "episode", mediaId: "1399", seasonNumber: 1, episodeNumber: 2)
        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/media/tmdb/season/1399/posters")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "season_number" }?.value, "1")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"posters":[]}"#.data(using: .utf8)!
            )
        }
        _ = try await repository.posters(ref: seasonRef)

        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/media/tmdb/movie/550/poster/")
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {"poster_url":"https://example.com/new.jpg","custom_poster_url":"https://example.com/new.jpg","poster_accent_color":"#123456"}
                """.data(using: .utf8)!
            )
        }
        let response = try await repository.savePoster(ref: ref, posterURL: "https://example.com/new.jpg")

        XCTAssertEqual(response.posterUrl, "https://example.com/new.jpg")

        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/media/tmdb/season/1399/poster/")
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            let body = try JSONDecoder.api.decode(PosterSaveRequest.self, from: requestBodyData(for: request))
            XCTAssertEqual(body.posterUrl, "https://example.com/new-season.jpg")
            XCTAssertEqual(body.seasonNumber, 1)
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {"poster_url":"https://example.com/new-season.jpg","custom_poster_url":"https://example.com/new-season.jpg","poster_accent_color":"#123456"}
                """.data(using: .utf8)!
            )
        }
        let seasonResponse = try await repository.savePoster(ref: seasonRef, posterURL: "https://example.com/new-season.jpg")

        XCTAssertEqual(seasonResponse.posterUrl, "https://example.com/new-season.jpg")

        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/media/tmdb/movie/550/backdrops/")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"backdrops":[]}"#.data(using: .utf8)!
            )
        }
        _ = try await repository.backdrops(ref: ref)

        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/media/tmdb/season/1399/backdrops")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "season_number" }?.value, "1")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"backdrops":[]}"#.data(using: .utf8)!
            )
        }
        _ = try await repository.backdrops(ref: seasonRef)

        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/v1/media/tmdb/episode/1399/backdrops")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "season_number" }?.value, "1")
            XCTAssertEqual(query.first { $0.name == "episode_number" }?.value, "2")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"backdrops":[]}"#.data(using: .utf8)!
            )
        }
        _ = try await repository.backdrops(ref: episodeRef)

        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/media/tmdb/movie/550/backdrop/")
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            let body = try JSONDecoder.api.decode(BackdropSaveRequest.self, from: requestBodyData(for: request))
            XCTAssertEqual(body.backdropUrl, "https://example.com/new.jpg")
            XCTAssertNil(body.seasonNumber)
            XCTAssertNil(body.episodeNumber)
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {"backdrop_url":"https://example.com/new.jpg","custom_backdrop_url":"https://example.com/new.jpg"}
                """.data(using: .utf8)!
            )
        }
        let backdropResponse = try await repository.saveBackdrop(ref: ref, backdropURL: "https://example.com/new.jpg")

        XCTAssertEqual(backdropResponse.backdropUrl, "https://example.com/new.jpg")

        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/media/tmdb/season/1399/backdrop/")
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            let body = try JSONDecoder.api.decode(BackdropSaveRequest.self, from: requestBodyData(for: request))
            XCTAssertEqual(body.backdropUrl, "https://example.com/new-season-backdrop.jpg")
            XCTAssertEqual(body.seasonNumber, 1)
            XCTAssertNil(body.episodeNumber)
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {"backdrop_url":"https://example.com/new-season-backdrop.jpg","custom_backdrop_url":"https://example.com/new-season-backdrop.jpg"}
                """.data(using: .utf8)!
            )
        }
        let seasonBackdropResponse = try await repository.saveBackdrop(
            ref: seasonRef,
            backdropURL: "https://example.com/new-season-backdrop.jpg"
        )

        XCTAssertEqual(seasonBackdropResponse.backdropUrl, "https://example.com/new-season-backdrop.jpg")

        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/media/tmdb/episode/1399/backdrop/")
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            let body = try JSONDecoder.api.decode(BackdropSaveRequest.self, from: requestBodyData(for: request))
            XCTAssertEqual(body.backdropUrl, "https://example.com/new-episode-backdrop.jpg")
            XCTAssertEqual(body.seasonNumber, 1)
            XCTAssertEqual(body.episodeNumber, 2)
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {"backdrop_url":"https://example.com/new-episode-backdrop.jpg","custom_backdrop_url":"https://example.com/new-episode-backdrop.jpg"}
                """.data(using: .utf8)!
            )
        }
        let episodeBackdropResponse = try await repository.saveBackdrop(
            ref: episodeRef,
            backdropURL: "https://example.com/new-episode-backdrop.jpg"
        )

        XCTAssertEqual(episodeBackdropResponse.backdropUrl, "https://example.com/new-episode-backdrop.jpg")

        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/media/tmdb/movie/550/logos/")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                #"{"logos":[]}"#.data(using: .utf8)!
            )
        }
        _ = try await repository.logos(ref: ref)

        client.tokenProvider.accessToken = "access"
        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/media/tmdb/movie/550/logo/")
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            let body = try JSONDecoder.api.decode(LogoSaveRequest.self, from: requestBodyData(for: request))
            XCTAssertEqual(body.logoUrl, "https://example.com/new-logo.png")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {"logo_url":"https://example.com/new-logo.png","custom_logo_url":"https://example.com/new-logo.png","logo_width":500,"logo_height":200,"logo_aspect_ratio":2.5}
                """.data(using: .utf8)!
            )
        }
        let logoResponse = try await repository.saveLogo(ref: ref, logoURL: "https://example.com/new-logo.png")
        XCTAssertEqual(logoResponse.logoWidth, 500)
        client.tokenProvider.clear()
    }

    func testMediaRepositoryBuildsDiscoverRequest() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        defer {
            RequestCaptureURLProtocol.handler = nil
            client.tokenProvider.clear()
        }
        let repository = APIMediaRepository(client: client)
        let discoverRequest = MediaDiscoverRequest(mediaType: "movie", source: "tmdb", filter: .genre("Drama"))

        RequestCaptureURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })
            XCTAssertEqual(components.path, "/api/v1/media/discover/")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(query["media_type"]!, "movie")
            XCTAssertEqual(query["source"]!, "tmdb")
            XCTAssertEqual(query["genre"]!, "Drama")
            XCTAssertEqual(query["sort"]!, "vote_count")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "count": 1,
                  "next": null,
                  "previous": null,
                  "results": [
                    \(TestFixtures.mediaSummaryJSON(mediaId: "550", title: "Fight Club"))
                  ]
                }
                """.data(using: .utf8)!
            )
        }

        let response = try await repository.discover(discoverRequest)

        XCTAssertEqual(response.count, 1)
        XCTAssertEqual(response.results.first?.title, "Fight Club")
    }

    func testMediaRepositoryBuildsBookDiscoverRequest() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        defer {
            RequestCaptureURLProtocol.handler = nil
            client.tokenProvider.clear()
        }
        let repository = APIMediaRepository(client: client)
        let discoverRequest = MediaDiscoverRequest(mediaType: "book", source: "openlibrary", filter: .year("1965"))

        RequestCaptureURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })
            XCTAssertEqual(components.path, "/api/v1/media/discover/")
            XCTAssertEqual(query["media_type"]!, "book")
            XCTAssertEqual(query["source"]!, "openlibrary")
            XCTAssertEqual(query["year"]!, "1965")
            XCTAssertEqual(query["sort"]!, "vote_count")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "count": 1,
                  "next": null,
                  "previous": null,
                  "results": [
                    \(TestFixtures.mediaSummaryJSON(mediaId: "OL27448M", source: "openlibrary", mediaType: "book", title: "Dune"))
                  ]
                }
                """.data(using: .utf8)!
            )
        }

        let response = try await repository.discover(discoverRequest)

        XCTAssertEqual(response.count, 1)
        XCTAssertEqual(response.results.first?.ref.mediaType, "book")
    }

    func testMediaRepositoryBuildsMusicGenreDiscoverRequest() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        defer {
            RequestCaptureURLProtocol.handler = nil
            client.tokenProvider.clear()
        }
        let repository = APIMediaRepository(client: client)
        let discoverRequest = MediaDiscoverRequest(
            mediaType: "music",
            source: "musicbrainz",
            filter: .genre("Industrial Rock")
        )

        RequestCaptureURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })
            XCTAssertEqual(components.path, "/api/v1/media/discover/")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            XCTAssertEqual(query["media_type"]!, "music")
            XCTAssertEqual(query["source"]!, "musicbrainz")
            XCTAssertEqual(query["genre"]!, "Industrial Rock")
            XCTAssertEqual(query["sort"]!, "vote_count")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "count": 2,
                  "next": "https://example.com/api/v1/media/discover/?media_type=music&genre=Industrial%20Rock&page=2",
                  "previous": null,
                  "results": [
                    {
                      "ref": { "item_id": null, "source": "musicbrainz", "media_type": "music", "media_id": "3bd76d40-7f0e-36b7-9348-91a33afee20e", "season_number": null, "episode_number": null },
                      "title": "Year Zero",
                      "subtitle": "Nine Inch Nails · 2007 · Album",
                      "overview": null,
                      "image_url": "https://coverartarchive.org/release-group/3bd76d40-7f0e-36b7-9348-91a33afee20e/front-500",
                      "poster_url": "https://coverartarchive.org/release-group/3bd76d40-7f0e-36b7-9348-91a33afee20e/front-500",
                      "custom_poster_url": null,
                      "backdrop_url": null,
                      "poster_orientation": "square",
                      "poster_aspect_ratio": 1.0,
                      "poster_width": 500,
                      "poster_height": 500,
                      "poster_accent_color": null,
                      "logo_url": null,
                      "logo_width": null,
                      "logo_height": null,
                      "logo_aspect_ratio": null,
                      "release_date": "2007-04-13",
                      "default_source": "musicbrainz",
                      "user_state": null
                    }
                  ]
                }
                """.data(using: .utf8)!
            )
        }

        let response = try await repository.discover(discoverRequest)

        XCTAssertEqual(response.count, 2)
        XCTAssertNotNil(response.next)
        XCTAssertEqual(response.results.first?.ref.source, "musicbrainz")
        XCTAssertEqual(response.results.first?.ref.mediaType, "music")
        XCTAssertEqual(response.results.first?.posterOrientation, .square)
        XCTAssertEqual(response.results.first?.posterAspectRatio, 1.0)
    }

    func testMediaRepositoryBuildsTVDiscoverRequest() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        client.tokenProvider.accessToken = "access"
        defer {
            RequestCaptureURLProtocol.handler = nil
            client.tokenProvider.clear()
        }
        let repository = APIMediaRepository(client: client)
        let discoverRequest = MediaDiscoverRequest(mediaType: "tv", source: "tmdb", filter: .genre("Fantasy"))

        RequestCaptureURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })
            XCTAssertEqual(components.path, "/api/v1/media/discover/")
            XCTAssertEqual(query["media_type"]!, "tv")
            XCTAssertEqual(query["source"]!, "tmdb")
            XCTAssertEqual(query["genre"]!, "Fantasy")
            XCTAssertEqual(query["sort"]!, "vote_count")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                """
                {
                  "count": 1,
                  "next": null,
                  "previous": null,
                  "results": [
                    \(TestFixtures.mediaSummaryJSON(mediaId: "1399", source: "tmdb", mediaType: "tv", title: "Game of Thrones"))
                  ]
                }
                """.data(using: .utf8)!
            )
        }

        let response = try await repository.discover(discoverRequest)

        XCTAssertEqual(response.count, 1)
        XCTAssertEqual(response.results.first?.ref.mediaType, "tv")
    }

    func testMediaRepositoryBuildsSeasonDetailRequest() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RequestCaptureURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = APIClient(
            baseURL: URL(string: "https://example.com")!,
            tokenProvider: KeychainTokenStore.shared,
            session: session
        )
        let repository = APIMediaRepository(client: client)
        let ref = MediaRef(itemId: nil, source: "tmdb", mediaType: "season", mediaId: "1399", seasonNumber: 1, episodeNumber: nil)

        RequestCaptureURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.absoluteString, "https://example.com/api/v1/media/tmdb/tv/1399/seasons/1/")
            XCTAssertEqual(request.httpMethod, "GET")
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                TestFixtures.seasonDetailJSON.data(using: .utf8)!
            )
        }

        let detail = try await repository.detail(ref: ref)

        XCTAssertEqual(detail.ref.mediaType, "season")
        XCTAssertEqual(detail.episodes?.count, 3)
    }

    @MainActor
    func testAuthGateSignsOutWithoutTokens() async {
        let auth = FakeAuthRepository(hasStoredTokens: false)
        let session = AppSession(repositories: fakeRepositories(auth: auth), defaults: isolatedDefaults("AppSessionAuthGateSignsOutWithoutTokens"))

        await session.start()

        guard case .signedOut = session.state else {
            XCTFail("Expected signed out state.")
            return
        }
    }

    @MainActor
    func testAuthGateRefreshesStoredTokens() async {
        let auth = FakeAuthRepository(hasStoredTokens: true)
        let session = AppSession(repositories: fakeRepositories(auth: auth), defaults: isolatedDefaults("AppSessionAuthGateRefreshesStoredTokens"))

        await session.start()

        XCTAssertEqual(auth.refreshCallCount, 1)
        guard case .signedIn = session.state else {
            XCTFail("Expected signed in state.")
            return
        }
    }

    @MainActor
    func testAuthGateLogsOutAfterRefreshFailure() async {
        let auth = FakeAuthRepository(hasStoredTokens: true, refreshError: APIError.unauthorized)
        let session = AppSession(repositories: fakeRepositories(auth: auth), defaults: isolatedDefaults("AppSessionAuthGateLogsOutAfterRefreshFailure"))

        await session.start()

        XCTAssertEqual(auth.logoutCallCount, 1)
        guard case .signedOut = session.state else {
            XCTFail("Expected signed out state.")
            return
        }
    }

    @MainActor
    func testLoginEntersHome() async {
        let auth = FakeAuthRepository(hasStoredTokens: false)
        let session = AppSession(repositories: fakeRepositories(auth: auth), defaults: isolatedDefaults("AppSessionLoginEntersHome"))

        await session.login(usernameOrEmail: "reader", password: "password")

        XCTAssertEqual(session.signedInEntryPoint, .home)
        guard case .signedIn = session.state else {
            XCTFail("Expected signed in state.")
            return
        }
    }

    @MainActor
    func testRegistrationEntersSearchOnce() async {
        let auth = FakeAuthRepository(hasStoredTokens: false)
        let session = AppSession(repositories: fakeRepositories(auth: auth), defaults: isolatedDefaults("AppSessionRegistrationEntersSearchOnce"))

        await session.register(username: "reader", email: "reader@example.com", password: "long-enough")

        XCTAssertEqual(session.signedInEntryPoint, .search)
        guard case .signedIn = session.state else {
            XCTFail("Expected signed in state.")
            return
        }

        session.markSignedInEntryPointHandled()

        XCTAssertEqual(session.signedInEntryPoint, .home)
    }

    @MainActor
    func testMediaDetailViewModelLoadsReviewsAndTogglesLike() async {
        let viewModel = MediaDetailViewModel(
            ref: TestFixtures.movieDetail.ref,
            mediaRepository: MediaDetailFixtureRepository(),
            trackingRepository: FakeTrackingRepository(),
            diaryRepository: LikeFixtureDiaryRepository(),
            onUnauthorized: {}
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.detail?.title, "Liquid Form")
        XCTAssertEqual(viewModel.reviews.count, 2)
        XCTAssertEqual(viewModel.reviewCount, 2)
        XCTAssertEqual(viewModel.reviews.first?.viewerHasLiked, false)

        guard let review = viewModel.reviews.first else {
            XCTFail("Expected a review.")
            return
        }
        await viewModel.toggleLike(for: review)

        XCTAssertEqual(viewModel.reviews.first?.viewerHasLiked, true)
        XCTAssertEqual(viewModel.reviews.first?.likeCount, 99)
    }

    @MainActor
    func testMediaDetailLoadFetchesTrackingProgress() async {
        let tracking = RecordingTrackingRepository()
        tracking.detailResponse = trackingProgress(kind: "pages", value: 54, max: 777, unit: "page")
        let viewModel = MediaDetailViewModel(
            ref: TestFixtures.movieDetail.ref,
            mediaRepository: MediaDetailFixtureRepository(),
            trackingRepository: tracking,
            diaryRepository: LikeFixtureDiaryRepository(),
            onUnauthorized: {}
        )

        await viewModel.load()

        XCTAssertEqual(tracking.detailRequests, [TestFixtures.movieDetail.ref])
        XCTAssertEqual(viewModel.viewer?.progress?.value(in: .percentage), 7)
    }

    @MainActor
    func testMediaDetailBookFinishedQuickActionUsesCompleteBook() async {
        let detail = TestFixtures.logDetail(mediaType: "book")
        let tracking = RecordingTrackingRepository()
        let diary = RecordingDiaryRepository()
        let viewModel = MediaDetailViewModel(
            ref: detail.ref,
            mediaRepository: FakeMediaRepository(),
            trackingRepository: tracking,
            diaryRepository: diary,
            onUnauthorized: {}
        )
        let completedAt = Date(timeIntervalSince1970: 1_797_120_000)

        let didSave = await viewModel.performQuickAction(.finished, for: detail, completedAt: completedAt).value

        XCTAssertTrue(didSave)
        XCTAssertEqual(tracking.completedBooks.first?.source, "manual")
        XCTAssertEqual(tracking.completedBooks.first?.mediaId, "log-book")
        XCTAssertEqual(tracking.completedBooks.first?.completedAt, completedAt)
        XCTAssertEqual(tracking.consumedRefs.count, 0)
        XCTAssertEqual(diary.createdRequests.count, 0)
    }

    @MainActor
    func testMediaDetailGameFinishedQuickActionUsesUndatedCompletion() async {
        let detail = TestFixtures.logDetail(mediaType: "game")
        let tracking = RecordingTrackingRepository()
        let viewModel = MediaDetailViewModel(
            ref: detail.ref,
            mediaRepository: MediaDetailFixtureRepository(),
            trackingRepository: tracking,
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {}
        )
        let completedAt = Date(timeIntervalSince1970: 1_797_120_000)

        let didSave = await viewModel.performQuickAction(.finished, for: detail, completedAt: completedAt).value

        XCTAssertTrue(didSave)
        XCTAssertEqual(tracking.gameActions.first?.ref, detail.ref)
        XCTAssertEqual(tracking.gameActions.first?.action, "mark_completed")
        XCTAssertNil(tracking.gameActions.first?.request.startDate)
        XCTAssertNil(tracking.gameActions.first?.request.endDate)
        XCTAssertEqual(tracking.consumedRefs.count, 0)
        XCTAssertEqual(tracking.completedBooks.count, 0)
    }

    /// TV-705: the episode tick goes through the write queue and the TV actions endpoint, dated by the server
    /// (TV-100). It used to bypass the queue through the legacy watch endpoint with the phone's time. A refresh
    /// that fails afterwards keeps the confirmed tick.
    @MainActor
    func testMediaDetailEpisodeWatchKeepsMutationSuccessWhenRefreshFails() async {
        let detail = TestFixtures.episodeDetail
        let tracking = RecordingTrackingRepository()
        let viewModel = MediaDetailViewModel(
            ref: detail.ref,
            mediaRepository: MediaDetailFixtureRepository(detailError: APIError.httpStatus(503, nil)),
            trackingRepository: tracking,
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {},
            writeRefreshDelay: .zero
        )
        viewModel.detail = detail

        let didSave = await viewModel.tickTVEpisode(seasonNumber: 3, episodeNumber: 2).value
        await viewModel.refreshFinished()

        XCTAssertTrue(didSave)
        XCTAssertEqual(tracking.tvActions.first?.source, "tmdb")
        XCTAssertEqual(tracking.tvActions.first?.mediaId, "1399")
        XCTAssertEqual(tracking.tvActions.first?.action, .tick)
        XCTAssertEqual(tracking.tvActions.first?.request.seasonNumber, 3)
        XCTAssertEqual(tracking.tvActions.first?.request.episodeNumber, 2)
        XCTAssertNotNil(tracking.tvActions.first?.request.mutationId)
        XCTAssertTrue(tracking.watchedEpisodes.isEmpty, "Ticks no longer use the legacy watch endpoint.")
        XCTAssertEqual(viewModel.detail?.userState?.isTracked, true)
        XCTAssertNil(viewModel.detail?.userState?.status)
        XCTAssertNil(viewModel.quickActionErrorMessage)
        XCTAssertNil(viewModel.viewer?.status)
    }

    @MainActor
    func testMediaDetailCurrentlyQuickActionSetsInProgress() async {
        let detail = TestFixtures.logDetail(mediaType: "book")
        let tracking = RecordingTrackingRepository()
        let viewModel = MediaDetailViewModel(
            ref: detail.ref,
            mediaRepository: FakeMediaRepository(),
            trackingRepository: tracking,
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {}
        )

        let didSave = await viewModel.performQuickAction(.currently, for: detail).value

        XCTAssertTrue(didSave)
        XCTAssertEqual(tracking.updateRequests.first?.ref, detail.ref)
        XCTAssertEqual(tracking.updateRequests.first?.request.status, "In progress")
    }

    @MainActor
    func testMediaDetailStoppedQuickActionSetsDropped() async {
        let detail = TestFixtures.logDetail(mediaType: "game")
        let tracking = RecordingTrackingRepository()
        let viewModel = MediaDetailViewModel(
            ref: detail.ref,
            mediaRepository: MediaDetailFixtureRepository(),
            trackingRepository: tracking,
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {}
        )

        let didSave = await viewModel.performQuickAction(.stopped, for: detail).value

        XCTAssertTrue(didSave)
        XCTAssertEqual(tracking.gameActions.first?.ref, detail.ref)
        XCTAssertEqual(tracking.gameActions.first?.action, "drop")
        XCTAssertEqual(tracking.updateRequests.count, 0)
    }

    @MainActor
    func testProgressUpdateBookDefaultsToPagesAndConvertsInput() {
        let detail = TestFixtures.logDetail(mediaType: "book")
        ProgressDisplayPreferences.removeMode(for: detail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: detail.ref) }
        let tracking = trackingProgress(kind: "pages", value: 150, max: 300, unit: "page")
        let viewModel = ProgressUpdateViewModel(
            detail: detail,
            progress: tracking.progress
        )

        XCTAssertEqual(viewModel.mode, .pages)
        XCTAssertEqual(viewModel.totalPages, 300)
        XCTAssertEqual(viewModel.lastValue, 150)
        XCTAssertEqual(viewModel.currentValue, 150)
        XCTAssertFalse(viewModel.canSave)

        viewModel.input = "225"
        viewModel.selectMode(.percentage)

        XCTAssertEqual(viewModel.mode, .percentage)
        XCTAssertEqual(viewModel.input, "75")
        XCTAssertEqual(viewModel.lastValue, 50)
        XCTAssertEqual(viewModel.summaryText, "+25% since 50%")

        viewModel.selectMode(.pages)
        XCTAssertEqual(viewModel.summaryText, "+75 pages since page 150")
        viewModel.updateInput("149")
        XCTAssertEqual(viewModel.summaryText, "−1 page since page 150")
        viewModel.updateInput("150")
        XCTAssertEqual(viewModel.summaryText, "Last saved at page 150")
    }

    @MainActor
    func testProgressUpdateUsesSavedPercentModeForPageProgress() {
        let detail = TestFixtures.logDetail(mediaType: "book")
        ProgressDisplayPreferences.setMode(.percentage, for: detail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: detail.ref) }
        let tracking = trackingProgress(kind: "pages", value: 21, max: 300, unit: "page")

        let viewModel = ProgressUpdateViewModel(
            detail: detail,
            progress: tracking.progress
        )

        XCTAssertEqual(viewModel.mode, .percentage)
        XCTAssertEqual(viewModel.lastValue, 7)
        XCTAssertEqual(viewModel.currentValue, 7)
        XCTAssertEqual(viewModel.summaryText, "Last saved at 7%")
    }

    @MainActor
    func testLegacyGameEditorDoesNotConvertMinutesToPercentage() {
        let detail = TestFixtures.logDetail(mediaType: "game")
        ProgressDisplayPreferences.setMode(.percentage, for: detail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: detail.ref) }
        let tracking = trackingProgress(kind: "progress", value: 58, max: nil, unit: "minutes")

        let viewModel = ProgressUpdateViewModel(
            detail: detail,
            progress: tracking.progress
        )

        XCTAssertEqual(viewModel.mode, .percentage)
        XCTAssertNil(viewModel.lastValue)
        XCTAssertNil(viewModel.currentValue)
        XCTAssertNil(viewModel.summaryText)
    }

    @MainActor
    func testProgressUpdateFirstTypedDigitReplacesPrefilledValue() {
        let detail = TestFixtures.logDetail(mediaType: "book")
        ProgressDisplayPreferences.setMode(.percentage, for: detail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: detail.ref) }
        let tracking = trackingProgress(kind: "percentage", value: 25, max: 100, unit: "%")
        let viewModel = ProgressUpdateViewModel(
            detail: detail,
            progress: tracking.progress
        )

        XCTAssertEqual(viewModel.input, "25")
        XCTAssertEqual(viewModel.currentValue, 25)
        XCTAssertEqual(viewModel.keyboardInputText, "", "The field shows the last value as its placeholder")

        // The field's text after the first digit.
        viewModel.updateInput("6")
        XCTAssertEqual(viewModel.keyboardInputText, "6")
        XCTAssertEqual(viewModel.input, "6")
        XCTAssertTrue(viewModel.canSave)
    }

    @MainActor
    func testProgressUpdateFirstDigitMatchingTheLastValueStaysForTheNext() {
        let detail = TestFixtures.logDetail(mediaType: "book")
        ProgressDisplayPreferences.setMode(.percentage, for: detail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: detail.ref) }
        let viewModel = ProgressUpdateViewModel(
            detail: detail,
            progress: trackingProgress(kind: "percentage", value: 7, max: 100, unit: "%").progress
        )

        viewModel.updateInput("7")
        XCTAssertEqual(viewModel.keyboardInputText, "7", "The typed 7 shows, not the placeholder")
        viewModel.updateInput("75")
        XCTAssertEqual(viewModel.input, "75", "Not 5")
        XCTAssertTrue(viewModel.canSave)
    }

    @MainActor
    func testProgressUpdatePercentProgressInPagesCountsTheBooksPagesNotAHundred() throws {
        let detail = TestFixtures.logDetail(mediaType: "book")
        ProgressDisplayPreferences.setMode(.pages, for: detail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: detail.ref) }
        let viewModel = ProgressUpdateViewModel(
            detail: detail,
            progress: trackingProgress(kind: "percentage", value: 35, max: 100, unit: "percent").progress
        )
        let pages = try XCTUnwrap(viewModel.totalPages)

        XCTAssertEqual(viewModel.mode, .pages)
        XCTAssertEqual(viewModel.lastValue, Decimal(Int((Double(pages) * 0.35).rounded())), "35% of the book, not page 35")
        XCTAssertEqual(viewModel.currentValue, viewModel.lastValue)
        XCTAssertFalse(viewModel.canSave, "Nothing typed, nothing to save")
    }

    @MainActor
    func testProgressUpdatePercentTakesDecimalsAndStaysWholeWithoutThem() {
        let detail = TestFixtures.logDetail(mediaType: "book")
        ProgressDisplayPreferences.setMode(.percentage, for: detail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: detail.ref) }
        let viewModel = ProgressUpdateViewModel(
            detail: detail,
            progress: trackingProgress(kind: "percentage", value: 40, max: 100, unit: "percent").progress
        )

        viewModel.updateInput("42")
        XCTAssertEqual(viewModel.saveRequest?.value, 42)
        XCTAssertEqual(viewModel.summaryText, "+2% since 40%")

        viewModel.updateInput("42.")
        XCTAssertEqual(viewModel.keyboardInputText, "42.")
        XCTAssertEqual(viewModel.currentValue, 42)

        viewModel.updateInput("42,5")
        XCTAssertEqual(viewModel.keyboardInputText, "42.5", "A comma from a regional keypad is the point")
        XCTAssertEqual(viewModel.saveRequest, ProgressUpdateSaveRequest(mode: .percentage, value: Decimal(string: "42.5")!))
        XCTAssertEqual(viewModel.summaryText, "+2.5% since 40%")

        viewModel.updateInput("42.555")
        XCTAssertEqual(viewModel.keyboardInputText, "42.55", "Two decimals at most")

        viewModel.updateInput("100.5")
        XCTAssertNotNil(viewModel.validationMessage)
        XCTAssertFalse(viewModel.canSave)

        viewModel.updateInput("99.99")
        XCTAssertFalse(viewModel.isFullProgress, "Only exactly 100 offers the finish")
        viewModel.updateInput("100")
        XCTAssertTrue(viewModel.isFullProgress)
    }

    @MainActor
    func testProgressUpdatePagesTakeNoDecimalPoint() {
        let detail = TestFixtures.logDetail(mediaType: "book")
        ProgressDisplayPreferences.removeMode(for: detail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: detail.ref) }
        let viewModel = ProgressUpdateViewModel(detail: detail, progress: nil)

        XCTAssertEqual(viewModel.mode, .pages)
        viewModel.updateInput("12.5")
        XCTAssertEqual(viewModel.input, "125")
    }

    @MainActor
    func testProgressUpdateShowsTheSavedPercentOfABookWithPages() {
        let detail = TestFixtures.logDetail(mediaType: "book")
        ProgressDisplayPreferences.setMode(.percentage, for: detail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: detail.ref) }
        let progress = ProgressState(kind: "pages", value: 128, max: 300, unit: "page", percentageExact: Decimal(string: "42.5"))
        let viewModel = ProgressUpdateViewModel(detail: detail, progress: progress)

        XCTAssertEqual(viewModel.mode, .percentage)
        XCTAssertEqual(viewModel.lastValue, Decimal(string: "42.5"), "Not the 43% that page 128 rounds to")
        XCTAssertEqual(viewModel.summaryText, "Last saved at 42.5%")
        XCTAssertFalse(viewModel.canSave, "Nothing typed, nothing to save")
        XCTAssertEqual(progress.compactDisplayText(preferredMode: .percentage), "42.5%")
        XCTAssertEqual(progress.detailDisplayText(preferredMode: .percentage), "42.5%")

        viewModel.selectMode(.pages)
        XCTAssertEqual(viewModel.lastValue, 128)
        XCTAssertFalse(viewModel.canSave)
        viewModel.selectMode(.percentage)
        XCTAssertEqual(viewModel.input, "42.5", "Back to the saved percent, not a rounding of the page")
        XCTAssertFalse(viewModel.canSave)
    }

    @MainActor
    func testProgressUpdatePercentOfAPageTrackedBookStaysWhole() {
        let detail = TestFixtures.logDetail(mediaType: "book")
        ProgressDisplayPreferences.setMode(.pages, for: detail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: detail.ref) }
        let progress = ProgressState(kind: "pages", value: 128, max: 300, unit: "page", percentageExact: Decimal(string: "42.67"))
        let viewModel = ProgressUpdateViewModel(detail: detail, progress: progress)

        viewModel.selectMode(.percentage)
        XCTAssertEqual(viewModel.lastValue, 43)
        XCTAssertEqual(viewModel.input, "43")
        XCTAssertFalse(viewModel.canSave)
    }

    func testProgressPercentReadsAndWritesNumbers() {
        XCTAssertEqual(ProgressPercent.value("42."), 42)
        XCTAssertEqual(ProgressPercent.value(".5"), Decimal(string: "0.5"))
        XCTAssertEqual(ProgressPercent.value("42,5"), Decimal(string: "42.5"))
        XCTAssertEqual(ProgressPercent.value("٤٢"), 42, "Digits from a regional keypad")
        for invalid in [".", "", "1.2.3", "x", "-1", "4x"] {
            XCTAssertNil(ProgressPercent.value(invalid), invalid)
        }
        XCTAssertEqual(ProgressPercent.text(65), "65")
        XCTAssertEqual(ProgressPercent.text(Decimal(string: "65.00")!), "65")
        XCTAssertEqual(ProgressPercent.text(Decimal(string: "42.50")!), "42.5")
        XCTAssertEqual(ProgressPercent.sanitized("1234"), "123")
        XCTAssertEqual(ProgressPercent.sanitized("12.3.4"), "12.34")
        XCTAssertEqual(ProgressPercent.sanitized("abc"), "")
    }

    @MainActor
    func testProgressUpdateValidationAndFullProgress() {
        let bookDetail = TestFixtures.logDetail(mediaType: "book")
        ProgressDisplayPreferences.removeMode(for: bookDetail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: bookDetail.ref) }
        let bookViewModel = ProgressUpdateViewModel(
            detail: bookDetail,
            progress: nil
        )

        bookViewModel.input = "301"
        XCTAssertNotNil(bookViewModel.validationMessage)
        XCTAssertFalse(bookViewModel.canSave)

        bookViewModel.input = "300"
        XCTAssertNil(bookViewModel.validationMessage)
        XCTAssertTrue(bookViewModel.canSave)
        XCTAssertTrue(bookViewModel.isFullProgress)

        let gameViewModel = ProgressUpdateViewModel(
            detail: TestFixtures.logDetail(mediaType: "game"),
            progress: nil
        )

        XCTAssertEqual(gameViewModel.mode, .percentage)
        gameViewModel.input = "101"
        XCTAssertNotNil(gameViewModel.validationMessage)
        XCTAssertFalse(gameViewModel.canSave)

        gameViewModel.input = "100"
        XCTAssertNil(gameViewModel.validationMessage)
        XCTAssertTrue(gameViewModel.isFullProgress)
    }

    @MainActor
    func testMediaDetailBookProgressSaveUsesBookEndpoint() async {
        let detail = TestFixtures.logDetail(mediaType: "book")
        ProgressDisplayPreferences.removeMode(for: detail.ref)
        defer { ProgressDisplayPreferences.removeMode(for: detail.ref) }
        let tracking = RecordingTrackingRepository()
        let viewModel = MediaDetailViewModel(
            ref: detail.ref,
            mediaRepository: FakeMediaRepository(),
            trackingRepository: tracking,
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {}
        )
        viewModel.detail = detail

        let didSave = await viewModel.saveProgress(
            ProgressUpdateSaveRequest(mode: .percentage, value: 42),
            for: detail
        ).value

        XCTAssertTrue(didSave)
        XCTAssertEqual(tracking.bookProgressRequests.first?.source, "manual")
        XCTAssertEqual(tracking.bookProgressRequests.first?.mediaId, "log-book")
        XCTAssertEqual(tracking.bookProgressRequests.first?.progressType, "percentage")
        XCTAssertEqual(tracking.bookProgressRequests.first?.value, Decimal(42))
        XCTAssertEqual(tracking.bookProgressRequests.first?.notes, "")
        XCTAssertEqual(tracking.updateRequests.count, 0)
        XCTAssertEqual(viewModel.viewer?.status, "In progress")
        XCTAssertEqual(viewModel.viewer?.progress?.kind, "percentage")
        XCTAssertEqual(viewModel.viewer?.progress?.value, Decimal(42))
        XCTAssertEqual(viewModel.viewer?.progress?.compactDisplayText, "42%")
        XCTAssertEqual(ProgressDisplayPreferences.mode(for: detail.ref), .percentage)
    }

    @MainActor
    func testMediaDetailGameRejectsLegacyScalarProgressWithoutChangingState() async {
        let detail = TestFixtures.logDetail(mediaType: "game")
        let tracking = RecordingTrackingRepository()
        let viewModel = MediaDetailViewModel(
            ref: detail.ref,
            mediaRepository: FakeMediaRepository(),
            trackingRepository: tracking,
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {}
        )
        viewModel.detail = detail

        let didSave = await viewModel.saveProgress(
            ProgressUpdateSaveRequest(mode: .percentage, value: 100),
            for: detail
        ).value

        XCTAssertFalse(didSave)
        XCTAssertEqual(tracking.updateRequests.count, 0)
        XCTAssertEqual(tracking.bookProgressRequests.count, 0)
        XCTAssertEqual(tracking.consumedRefs.count, 0)
        XCTAssertEqual(tracking.completedBooks.count, 0)
        XCTAssertNotNil(viewModel.progressErrorMessage)
        XCTAssertEqual(viewModel.viewer, detail.userState ?? .untracked)
    }

    @MainActor
    func testDiaryLogDetailViewModelLoadsEntryAndKeepsFallbackOnMediaFailure() async {
        let diary = DiaryLogFixtureDiaryRepository(entry: TestFixtures.diaryEntry)
        let media = DiaryLogFixtureMediaRepository(result: .success(TestFixtures.movieDetail))
        let viewModel = DiaryLogDetailViewModel(
            entryId: 1,
            diaryRepository: diary,
            mediaRepository: media,
            onUnauthorized: {}
        )

        await viewModel.load()

        XCTAssertEqual(diary.requestedIds, [1])
        XCTAssertEqual(media.requestedRefs, [TestFixtures.diaryEntry.media.ref])
        XCTAssertEqual(viewModel.entry?.id, 1)
        XCTAssertEqual(viewModel.mediaDetail?.title, "Liquid Form")
        XCTAssertNil(viewModel.errorMessage)

        let failingMedia = DiaryLogFixtureMediaRepository(result: .failure(APIError.httpStatus(503, nil)))
        let fallbackViewModel = DiaryLogDetailViewModel(
            entryId: 1,
            diaryRepository: DiaryLogFixtureDiaryRepository(entry: TestFixtures.diaryEntry),
            mediaRepository: failingMedia,
            onUnauthorized: {}
        )

        await fallbackViewModel.load()

        XCTAssertEqual(fallbackViewModel.entry?.id, 1)
        XCTAssertNil(fallbackViewModel.mediaDetail)
        XCTAssertNil(fallbackViewModel.errorMessage)
    }

    @MainActor
    func testDiaryDeleteFailureKeepsEntryAndAllowsRetry() async {
        let diary = DiaryLogFixtureDiaryRepository(entry: TestFixtures.diaryEntry)
        diary.deleteError = APIError.httpStatus(503, nil)
        let model = DiaryLogDetailViewModel(entryId: 1, diaryRepository: diary,
            mediaRepository: DiaryLogFixtureMediaRepository(result: .success(TestFixtures.movieDetail)), onUnauthorized: {})
        await model.load()
        let failed = await model.delete()
        XCTAssertFalse(failed)
        XCTAssertEqual(model.entry?.id, 1)
        XCTAssertNotNil(model.deleteErrorMessage)
        XCTAssertFalse(model.isDeleting)
        model.isDeleting = true
        let duplicate = await model.delete()
        XCTAssertFalse(duplicate)
        XCTAssertEqual(diary.deletedIds, [1])
        model.isDeleting = false
        diary.deleteError = nil
        let retried = await model.delete()
        XCTAssertTrue(retried)
        XCTAssertNil(model.deleteErrorMessage)
        XCTAssertEqual(diary.deletedIds, [1, 1])
    }

    @MainActor
    func testPosterPickerViewModelFiltersAndSaves() async {
        var savedResponse: PosterSaveResponse?
        let viewModel = PosterPickerViewModel(
            ref: TestFixtures.movieDetail.ref,
            mediaRepository: PosterFixtureRepository(),
            onUnauthorized: {},
            onSaved: { savedResponse = $0 }
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.selectedLanguage, "en")
        XCTAssertEqual(viewModel.filteredPosters.map(\.url), ["https://example.com/en.jpg"])
        XCTAssertEqual(viewModel.selectedPosterURL, "https://example.com/en.jpg")

        viewModel.selectedLanguage = "all"
        XCTAssertEqual(
            viewModel.filteredPosters.map(\.url),
            [
                "https://example.com/en.jpg",
                "https://example.com/fr.jpg",
                "https://example.com/no-language.jpg",
            ]
        )

        viewModel.selectedLanguage = "none"
        XCTAssertEqual(
            viewModel.filteredPosters.map(\.url),
            ["https://example.com/en.jpg", "https://example.com/no-language.jpg"]
        )

        viewModel.selectedPosterURL = "https://example.com/no-language.jpg"
        XCTAssertEqual(
            viewModel.filteredPosters.map(\.url),
            ["https://example.com/en.jpg", "https://example.com/no-language.jpg"]
        )
        await viewModel.save()

        XCTAssertEqual(savedResponse?.customPosterUrl, "https://example.com/no-language.jpg")
    }

    @MainActor
    func testBackdropPickerViewModelFiltersAndSaves() async {
        var savedResponse: BackdropSaveResponse?
        let viewModel = BackdropPickerViewModel(
            ref: TestFixtures.movieDetail.ref,
            mediaRepository: PosterFixtureRepository(),
            onUnauthorized: {},
            saveAction: { _, backdropURL in
                savedResponse = BackdropSaveResponse(backdropUrl: backdropURL, customBackdropUrl: backdropURL)
            }
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.selectedLanguage, "none")
        XCTAssertEqual(viewModel.filteredBackdrops.map(\.url), ["https://example.com/backdrop-no-language.jpg"])
        XCTAssertEqual(viewModel.selectedBackdropURL, "https://example.com/backdrop-fr.jpg")

        viewModel.selectedLanguage = "none"
        XCTAssertEqual(viewModel.filteredBackdrops.map(\.url), ["https://example.com/backdrop-no-language.jpg"])

        viewModel.selectedBackdropURL = "https://example.com/backdrop-no-language.jpg"
        XCTAssertEqual(viewModel.filteredBackdrops.map(\.url), ["https://example.com/backdrop-no-language.jpg"])
        await viewModel.save()

        XCTAssertEqual(savedResponse?.customBackdropUrl, "https://example.com/backdrop-no-language.jpg")

        let mangaBackdrop = "https://example.com/manga-banner.jpg"
        let mangaViewModel = BackdropPickerViewModel(
            ref: MediaRef(
                itemId: nil,
                source: "mal",
                mediaType: "manga",
                mediaId: "1",
                seasonNumber: nil,
                episodeNumber: nil
            ),
            mediaRepository: PosterFixtureRepository(),
            initialBackdropURL: mangaBackdrop,
            onUnauthorized: {},
            saveAction: { _, _ in }
        )

        await mangaViewModel.load()

        XCTAssertEqual(mangaViewModel.backdrops.map(\.url), [mangaBackdrop])
        XCTAssertEqual(mangaViewModel.selectedBackdropURL, mangaBackdrop)
        XCTAssertTrue(mangaViewModel.backdrops[0].isSelected)
    }

    @MainActor
    func testLogoPickerViewModelFiltersPinsCurrentAndSaves() async {
        var savedResponse: LogoSaveResponse?
        let viewModel = LogoPickerViewModel(
            ref: TestFixtures.movieDetail.ref,
            mediaRepository: PosterFixtureRepository(),
            onUnauthorized: {},
            onSaved: { savedResponse = $0 }
        )

        await viewModel.load()

        XCTAssertEqual(viewModel.selectedLanguage, "en")
        XCTAssertEqual(viewModel.selectedLogoURL, "https://example.com/logo-en.png")
        XCTAssertEqual(viewModel.filteredLogos.map(\.url), ["https://example.com/logo-en.png"])

        viewModel.selectedLanguage = "none"
        XCTAssertEqual(
            viewModel.filteredLogos.map(\.url),
            ["https://example.com/logo-en.png", "https://example.com/logo-neutral.png"]
        )

        viewModel.selectedLogoURL = "https://example.com/logo-neutral.png"
        await viewModel.save()

        XCTAssertEqual(savedResponse?.customLogoUrl, "https://example.com/logo-neutral.png")
        XCTAssertFalse(viewModel.isSaving)
        XCTAssertNil(viewModel.errorMessage)
    }

    @MainActor
    func testMediaLogRatingMapping() {
        XCTAssertNil(MediaLogViewModel.ratingDecimal(for: 0))
        XCTAssertEqual(MediaLogViewModel.ratingDecimal(for: 1), Decimal(string: "0.5"))
        XCTAssertEqual(MediaLogViewModel.ratingDecimal(for: 10), Decimal(5))
        XCTAssertEqual(MediaLogViewModel.ratingDecimal(for: 9), Decimal(string: "4.5"))

        let viewModel = MediaLogViewModel(
            detail: TestFixtures.movieDetail,
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {},
            onSaved: {}
        )
        viewModel.setRating(star: 4, half: true)

        XCTAssertEqual(viewModel.ratingSteps, 7)
        XCTAssertEqual(viewModel.ratingLabel(), "3.5/5")

        viewModel.setRating(locationX: 25, width: 100)
        XCTAssertEqual(viewModel.ratingSteps, 3)

        viewModel.setRating(locationX: 0, width: 100)
        XCTAssertEqual(viewModel.ratingSteps, 0)
        XCTAssertNil(MediaLogViewModel.ratingDecimal(for: viewModel.ratingSteps))
    }

    @MainActor
    func testMediaLogUsesMediaSpecificActionTitles() {
        let movieLog = MediaLogViewModel(
            detail: TestFixtures.movieDetail,
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {},
            onSaved: {}
        )
        let bookLog = MediaLogViewModel(
            detail: TestFixtures.logDetail(mediaType: "book"),
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {},
            onSaved: {}
        )
        let episodeLog = MediaLogViewModel(
            detail: TestFixtures.episodeDetail,
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {},
            onSaved: {}
        )
        let musicLog = MediaLogViewModel(
            detail: TestFixtures.logDetail(mediaType: "music"),
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {},
            onSaved: {}
        )

        XCTAssertEqual(movieLog.primaryActionTitle, "Log Movie")
        XCTAssertEqual(bookLog.primaryActionTitle, "Log Book")
        XCTAssertEqual(episodeLog.primaryActionTitle, "Log Episode")
        XCTAssertEqual(musicLog.primaryActionTitle, "Log Album")
        XCTAssertEqual(musicLog.repeatLabel, "Relisten")
        XCTAssertFalse(musicLog.supportsProgress)
        musicLog.isRepeat = true
        XCTAssertEqual(musicLog.primaryActionTitle, "Relisten")
    }

    @MainActor
    func testSingleWeightLogPrefillsCanonicalDraftAndRepeatEvidence() async {
        let diary = RecordingDiaryRepository()
        let detail = MediaDetail(
            ref: MediaRef(
                itemId: 41,
                source: "tmdb",
                mediaType: "movie",
                mediaId: "41",
                seasonNumber: nil,
                episodeNumber: nil
            ),
            title: "Prefilled",
            userState: UserMediaState(
                isTracked: true,
                status: "Completed",
                rating: "4.0",
                diaryCount: 0,
                hasLiked: true,
                directConsumption: true
            )
        )
        let viewModel = MediaLogViewModel(
            detail: detail,
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: diary,
            onUnauthorized: {},
            onSaved: {}
        )

        XCTAssertEqual(viewModel.ratingSteps, 8)
        XCTAssertTrue(viewModel.liked)
        XCTAssertTrue(viewModel.isRepeat)

        let didSave = await viewModel.save()
        XCTAssertTrue(didSave)
        XCTAssertEqual(diary.createdRequests.first?.rating, Decimal(4))
        XCTAssertEqual(diary.createdRequests.first?.liked, true)
        XCTAssertEqual(diary.createdRequests.first?.isRewatch, true)

        let planned = MediaDetail(
            ref: detail.ref,
            title: "Planned",
            userState: UserMediaState(
                isTracked: true,
                status: "Planning",
                diaryCount: 0,
                directConsumption: false
            )
        )
        let plannedViewModel = MediaLogViewModel(
            detail: planned,
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {},
            onSaved: {}
        )
        XCTAssertFalse(plannedViewModel.isRepeat)
    }

    @MainActor
    func testMusicLogPassesFullDiaryFieldsThroughSharedRepository() async {
        let diary = RecordingDiaryRepository()
        let detail = TestFixtures.logDetail(mediaType: "music")
        let viewModel = MediaLogViewModel(
            detail: detail,
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: diary,
            onUnauthorized: {},
            onSaved: {}
        )
        viewModel.ratingSteps = 9
        viewModel.reviewTitle = "A second spin"
        viewModel.review = "New details emerged."
        viewModel.tagDraft.tags = ["relisten", "headphones"]
        viewModel.liked = true
        viewModel.isRepeat = true
        viewModel.containsSpoilers = true
        viewModel.visibility = "followers"

        let didSave = await viewModel.save()

        XCTAssertTrue(didSave)
        let request = diary.createdRequests.first
        XCTAssertEqual(request?.ref, detail.ref)
        XCTAssertEqual(request?.rating, Decimal(string: "4.5"))
        XCTAssertEqual(request?.reviewTitle, "A second spin")
        XCTAssertEqual(request?.review, "New details emerged.")
        XCTAssertEqual(request?.tags, ["relisten", "headphones"])
        XCTAssertEqual(request?.liked, true)
        XCTAssertEqual(request?.isRewatch, true)
        XCTAssertEqual(request?.containsSpoilers, true)
        XCTAssertEqual(request?.visibility, "public")
        XCTAssertEqual(request?.autoMarkConsumed, true)
    }

    @MainActor
    func testMusicQuickActionsUseGenericTrackingRepository() async {
        let detail = TestFixtures.logDetail(mediaType: "music")
        let tracking = RecordingTrackingRepository()
        let viewModel = MediaDetailViewModel(
            ref: detail.ref,
            mediaRepository: FakeMediaRepository(),
            trackingRepository: tracking,
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {}
        )
        let completedAt = Date(timeIntervalSince1970: 1_797_120_000)

        let planned = await viewModel.performQuickAction(.planning, for: detail).value
        let started = await viewModel.performQuickAction(.currently, for: detail).value
        let paused = await viewModel.performQuickAction(.paused, for: detail).value
        let dropped = await viewModel.performQuickAction(.stopped, for: detail).value
        let resumed = await viewModel.performQuickAction(.currently, for: detail).value
        let listened = await viewModel.performQuickAction(
            .finished,
            for: detail,
            completedAt: completedAt
        ).value
        let removed = await viewModel.removeTracking(for: detail).value

        XCTAssertTrue(planned)
        XCTAssertTrue(started)
        XCTAssertTrue(paused)
        XCTAssertTrue(dropped)
        XCTAssertTrue(resumed)
        XCTAssertTrue(listened)
        XCTAssertTrue(removed)
        XCTAssertEqual(tracking.updateRequests.map(\.ref), [detail.ref, detail.ref, detail.ref, detail.ref, detail.ref])
        XCTAssertEqual(
            tracking.updateRequests.map(\.request.status),
            ["Planning", "In progress", "Paused", "Dropped", "In progress"]
        )
        XCTAssertEqual(tracking.consumedRefs.first?.ref, detail.ref)
        XCTAssertNil(tracking.consumedRefs.first?.consumedAt)
        XCTAssertEqual(tracking.deletedRefs, [detail.ref])
        XCTAssertTrue(tracking.completedBooks.isEmpty)
    }

    @MainActor
    func testMusicPresentationUsesAlbumWordingWithoutChangingWireStatus() {
        let detail = TestFixtures.logDetail(mediaType: "music")
        let ref = detail.ref
        let viewModel = MediaLogViewModel(
            detail: detail,
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {},
            onSaved: {}
        )

        XCTAssertEqual(ref.repeatLabel, "Relisten")
        XCTAssertEqual(ref.consumedDateLabel, "Date listened")
        XCTAssertEqual(ref.trackingStatusLabel("In progress"), "Listening")
        XCTAssertEqual(ref.trackingStatusLabel("Completed"), "Completed")
        XCTAssertEqual(ref.trackingStatusLabel("Dropped"), "Dropped")
        XCTAssertEqual(ref.trackingStatusLabel("Planning"), "Planning")
        XCTAssertEqual(viewModel.primaryActionTitle, "Log Album")
        let copy = bookGameCopy(for: "music")
        XCTAssertEqual(copy.currently, "Start Listening")
        XCTAssertEqual(copy.finished, "Mark Listened")
        XCTAssertEqual(copy.stopped, "Stopped")
    }

    @MainActor
    func testMusicMarkOnlyCompletesWithoutCreatingDiaryEntry() async {
        let diary = RecordingDiaryRepository()
        let tracking = RecordingTrackingRepository()
        let detail = TestFixtures.logDetail(mediaType: "music")
        let listenedAt = Date(timeIntervalSince1970: 1_797_120_000)
        let viewModel = MediaLogViewModel(
            detail: detail,
            trackingRepository: tracking,
            diaryRepository: diary,
            onUnauthorized: {},
            onSaved: {}
        )
        viewModel.consumedAt = listenedAt

        let didSave = await viewModel.markOnly()

        XCTAssertTrue(didSave)
        XCTAssertTrue(diary.createdRequests.isEmpty)
        XCTAssertEqual(tracking.consumedRefs.first?.ref, detail.ref)
        XCTAssertNil(tracking.consumedRefs.first?.consumedAt)
    }

    @MainActor
    func testMediaLogLoadsTheUsersOwnTagsOnceAndMatchesThemLocally() async {
        let diary = RecordingDiaryRepository()
        let viewModel = MediaLogViewModel(
            detail: TestFixtures.movieDetail,
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: diary,
            onUnauthorized: {},
            onSaved: {}
        )

        await viewModel.loadTags()
        await viewModel.loadTags()

        XCTAssertEqual(diary.allTagRequests, [true])
        XCTAssertTrue(diary.tagQueries.isEmpty)

        viewModel.tagDraft.updateQuery("NE")

        XCTAssertEqual(viewModel.tagDraft.suggestions.map(\.name), ["netflix", "new wave"])
    }

    func testLogTagSuggestionsPutPrefixMatchesFirstAndSkipAddedTags() {
        let library = [
            DiaryTagSuggestion(name: "netflix", usageCount: 12),
            DiaryTagSuggestion(name: "Rainy day", usageCount: 6),
            DiaryTagSuggestion(name: "summer", usageCount: 5),
            DiaryTagSuggestion(name: "rain", usageCount: 3),
            DiaryTagSuggestion(name: "brain food", usageCount: 2),
            DiaryTagSuggestion(name: "café nights", usageCount: 1),
        ]

        XCTAssertEqual(
            LogTagDraft.suggestions(for: "rai", in: library, excluding: []).map(\.name),
            ["Rainy day", "rain", "brain food"]
        )
        XCTAssertEqual(
            LogTagDraft.suggestions(for: "RAI", in: library, excluding: ["Rain"]).map(\.name),
            ["Rainy day", "brain food"]
        )
        XCTAssertEqual(
            LogTagDraft.suggestions(for: "", in: library, excluding: ["netflix"], limit: 2).map(\.name),
            ["Rainy day", "summer"]
        )
        XCTAssertEqual(LogTagDraft.suggestions(for: "cafe", in: library, excluding: []).map(\.name), ["café nights"])
        XCTAssertTrue(LogTagDraft.suggestions(for: "zzz", in: library, excluding: []).isEmpty)
    }

    @MainActor
    func testLogTagDraftAddsATagOnReturnOrCommaAndKeepsTheRestTyped() {
        let draft = LogTagDraft(tags: ["summer"])

        draft.updateQuery("road trip\n")
        XCTAssertEqual(draft.tags, ["summer", "road trip"])
        XCTAssertEqual(draft.query, "")

        draft.updateQuery("cozy, Summer, rew")
        XCTAssertEqual(draft.tags, ["summer", "road trip", "cozy"])
        XCTAssertEqual(draft.query, "rew")

        draft.commitQuery()
        XCTAssertEqual(draft.tags, ["summer", "road trip", "cozy", "rew"])
        XCTAssertEqual(draft.query, "")

        draft.commitQuery()
        draft.pick("late night")
        draft.remove("cozy")
        XCTAssertEqual(draft.tags, ["summer", "road trip", "rew", "late night"])
    }

    @MainActor
    func testMediaLogSaveKeepsATagThatIsStillBeingTyped() async {
        let diary = RecordingDiaryRepository()
        let viewModel = MediaLogViewModel(
            detail: TestFixtures.movieDetail,
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: diary,
            onUnauthorized: {},
            onSaved: {}
        )
        viewModel.tagDraft.updateQuery("late night")

        let didSave = await viewModel.save()

        XCTAssertTrue(didSave)
        XCTAssertEqual(diary.createdRequests.first?.tags, ["late night"])
    }

    func testLogTagSeparatorsAreReturnAndComma() {
        XCTAssertTrue(LogTagDraft.containsSeparator("latin\n"))
        XCTAssertTrue(LogTagDraft.containsSeparator("cozy,"))
        XCTAssertFalse(LogTagDraft.containsSeparator("road trip"))
    }

    @MainActor
    func testMediaLogCreatesFinishedDiaryLog() async {
        let diary = RecordingDiaryRepository()
        let tracking = RecordingTrackingRepository()
        var savedCount = 0
        let viewModel = MediaLogViewModel(
            detail: TestFixtures.movieDetail,
            trackingRepository: tracking,
            diaryRepository: diary,
            onUnauthorized: {},
            onSaved: { savedCount += 1 }
        )
        viewModel.ratingSteps = 9
        viewModel.review = "Still cuts."
        viewModel.tagDraft.tags = ["noir"]
        viewModel.liked = true
        viewModel.isRepeat = true
        viewModel.containsSpoilers = true

        let didSave = await viewModel.save()

        XCTAssertTrue(didSave)
        XCTAssertEqual(savedCount, 1)
        XCTAssertEqual(diary.createdRequests.count, 1)
        XCTAssertEqual(diary.createdRequests.first?.ref.mediaType, "movie")
        XCTAssertEqual(diary.createdRequests.first?.rating, Decimal(string: "4.5"))
        XCTAssertEqual(diary.createdRequests.first?.autoMarkConsumed, true)
        XCTAssertEqual(diary.createdRequests.first?.reviewTitle, "")
        XCTAssertEqual(diary.createdRequests.first?.visibility, "public")
        XCTAssertEqual(tracking.updateRequests.count, 0)
    }

    @MainActor
    func testMediaLogProgressDoesNotCreateDiary() async {
        let diary = RecordingDiaryRepository()
        let tracking = RecordingTrackingRepository()
        let viewModel = MediaLogViewModel(
            detail: TestFixtures.logDetail(mediaType: "manga"),
            trackingRepository: tracking,
            diaryRepository: diary,
            onUnauthorized: {},
            onSaved: {}
        )
        viewModel.mode = .progress
        viewModel.progressText = "12"
        viewModel.review = "Chapter notes"

        let didSave = await viewModel.save()

        XCTAssertTrue(didSave)
        XCTAssertEqual(diary.createdRequests.count, 0)
        XCTAssertEqual(tracking.updateRequests.first?.request.progress, 12)
        XCTAssertEqual(tracking.updateRequests.first?.request.notes, "Chapter notes")
    }

    @MainActor
    func testMediaLogBookProgressUsesBookEndpoint() async {
        let diary = RecordingDiaryRepository()
        let tracking = RecordingTrackingRepository()
        let viewModel = MediaLogViewModel(
            detail: TestFixtures.logDetail(mediaType: "book"),
            trackingRepository: tracking,
            diaryRepository: diary,
            onUnauthorized: {},
            onSaved: {}
        )
        viewModel.mode = .progress
        viewModel.progressType = "percentage"
        viewModel.progressText = "42"
        viewModel.review = "Reading session"

        let didSave = await viewModel.save()

        XCTAssertTrue(didSave)
        XCTAssertEqual(diary.createdRequests.count, 0)
        XCTAssertEqual(tracking.bookProgressRequests.first?.progressType, "percentage")
        XCTAssertEqual(tracking.bookProgressRequests.first?.value, Decimal(42))
        XCTAssertEqual(tracking.bookProgressRequests.first?.notes, "Reading session")
    }

    @MainActor
    func testMediaLogSeasonMarkOnlyUsesSeasonWatch() async {
        let tracking = RecordingTrackingRepository()
        let viewModel = MediaLogViewModel(
            detail: TestFixtures.tvDetail,
            trackingRepository: tracking,
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {},
            onSaved: {}
        )
        viewModel.selectedSeasonNumber = 1

        let didSave = await viewModel.markOnly()

        XCTAssertTrue(didSave)
        XCTAssertEqual(tracking.watchedSeasons.first?.source, "tmdb")
        XCTAssertEqual(tracking.watchedSeasons.first?.mediaId, "1399")
        XCTAssertEqual(tracking.watchedSeasons.first?.seasonNumber, 1)
    }

    @MainActor
    func testMediaLogEpisodeMarkOnlyUsesNestedEpisodeWatch() async {
        let tracking = RecordingTrackingRepository()
        let viewModel = MediaLogViewModel(
            detail: TestFixtures.episodeDetail,
            trackingRepository: tracking,
            diaryRepository: RecordingDiaryRepository(),
            onUnauthorized: {},
            onSaved: {}
        )
        let watchedAt = Date(timeIntervalSince1970: 1_797_120_000)
        viewModel.consumedAt = watchedAt

        let didSave = await viewModel.markOnly()

        XCTAssertTrue(didSave)
        XCTAssertEqual(tracking.watchedEpisodes.first?.source, "tmdb")
        XCTAssertEqual(tracking.watchedEpisodes.first?.mediaId, "1399")
        XCTAssertEqual(tracking.watchedEpisodes.first?.seasonNumber, 3)
        XCTAssertEqual(tracking.watchedEpisodes.first?.episodeNumber, 2)
        XCTAssertEqual(tracking.watchedEpisodes.first?.watchedAt, watchedAt)
        XCTAssertTrue(tracking.consumedRefs.isEmpty)
    }

    @MainActor
    func testMediaLogUnauthorizedCallsHandler() async {
        let diary = RecordingDiaryRepository(error: APIError.unauthorized)
        var unauthorizedCount = 0
        let viewModel = MediaLogViewModel(
            detail: TestFixtures.movieDetail,
            trackingRepository: RecordingTrackingRepository(),
            diaryRepository: diary,
            onUnauthorized: { unauthorizedCount += 1 },
            onSaved: {}
        )

        let didSave = await viewModel.save()

        XCTAssertFalse(didSave)
        XCTAssertEqual(unauthorizedCount, 1)
    }

    func testProfileCountsDecodeOldAndNewPayloads() throws {
        let oldCounts = try JSONDecoder.api.decode(
            ProfileCounts.self,
            from: #"{"followers":1,"following":2,"diary_entries":3,"lists":4}"#.data(using: .utf8)!
        )
        let newCounts = try JSONDecoder.api.decode(
            ProfileCounts.self,
            from: """
            {
              "followers": 1,
              "following": 2,
              "diary_entries": 3,
              "lists": 4,
              "library_items": 5,
              "reviews": 6,
              "liked_items": 8,
              "tags": 9,
              "activity": 10
            }
            """.data(using: .utf8)!
        )

        XCTAssertEqual(oldCounts.libraryItems, 0)
        XCTAssertNil(oldCounts.activity)
        XCTAssertEqual(newCounts.activity, 10)
        XCTAssertEqual(oldCounts.reviews, 0)
        XCTAssertEqual(newCounts.libraryItems, 5)
        XCTAssertEqual(newCounts.reviews, 6)
        XCTAssertEqual(newCounts.likedItems, 8)
        XCTAssertEqual(newCounts.tags, 9)
    }

    func testProfileMenuDestinationOrderAndCounts() {
        let counts = ProfileCounts(
            followers: 0,
            following: 0,
            diaryEntries: 2,
            lists: 4,
            libraryItems: 1,
            reviews: 3,
            likedItems: 6,
            tags: 7,
            activity: 8
        )

        XCTAssertEqual(ProfileMenuDestination.allCases.map(\.title), [
            "Library",
            "Diary",
            "Activity",
            "Reviews",
            "Lists",
            "Likes",
            "Tags",
            "Notifications",
            "Stats",
        ])
        XCTAssertEqual(ProfileMenuDestination.allCases.map { $0.count(from: counts) }, [1, 2, 8, 3, 4, 6, 7, nil, nil])
    }

    private func profileFixture(
        hallOfFame: [MediaSummary] = [],
        enabledMediaTypes: [String] = ["movie"],
        isPrivate: Bool = false
    ) -> UserProfile {
        UserProfile(
            id: 1,
            username: "mobile",
            displayName: "Mobile",
            email: "mobile@example.com",
            bio: nil,
            pronouns: nil,
            location: nil,
            avatarUrl: nil,
            profileBackdropUrl: nil,
            profileBackdropItem: nil,
            isPrivate: isPrivate,
            viewerRelationship: ViewerRelationship(following: false, followedBy: false, requested: false, blocked: false),
            counts: ProfileCounts(followers: 0, following: 0, diaryEntries: 0, lists: 0),
            hallOfFame: hallOfFame,
            preferences: UserPreferences(
                enabledMediaTypes: enabledMediaTypes,
                dateFormat: nil,
                timeFormat: nil,
                weekStartDay: nil,
                quickWatchDate: nil,
                releaseNotificationsEnabled: false,
                dailyDigestEnabled: false
            )
        )
    }

    private func diaryEntry(id: Int, title: String) throws -> DiaryEntry {
        let json = """
        {
          "id": \(id),
          "user": {
            "id": 1,
            "username": "mobile",
            "display_name": "Mobile",
            "avatar_url": null
          },
          "media": {
            "ref": {
              "item_id": null,
              "source": "tmdb",
              "media_type": "movie",
              "media_id": "\(id)",
              "season_number": null,
              "episode_number": null
            },
            "title": "\(title)",
            "image_url": null,
            "poster_url": null,
            "poster_orientation": "portrait"
          },
          "consumed_at": "2026-06-21T10:00:00Z",
          "rating": "8.0",
          "review_title": null,
          "review": null,
          "contains_spoilers": false,
          "liked": false,
          "is_rewatch": false,
          "tags": [],
          "visibility": "public",
          "like_count": 0,
          "viewer_has_liked": false,
          "created_at": "2026-06-21T10:00:00Z",
          "updated_at": "2026-06-21T10:00:00Z"
        }
        """
        return try JSONDecoder.api.decode(DiaryEntry.self, from: Data(json.utf8))
    }
}

private final class RequestCaptureURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: APIError.invalidResponse)
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func requestBodyData(for request: URLRequest) -> Data {
    if let body = request.httpBody {
        return body
    }
    guard let stream = request.httpBodyStream else {
        return Data()
    }

    let bufferSize = 1024
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
    defer { buffer.deallocate() }

    var data = Data()
    stream.open()
    defer { stream.close() }
    while stream.hasBytesAvailable {
        let count = stream.read(buffer, maxLength: bufferSize)
        if count <= 0 {
            break
        }
        data.append(buffer, count: count)
    }
    return data
}

private struct CustomListWriteRequestEcho: Decodable {
    let name: String?
    let description: String?
    let visibility: String?
    let isRanked: Bool?
}

private struct ListItemWriteRequestEcho: Decodable {
    let ref: MediaRef
}

private struct ListItemsReorderRequestEcho: Decodable {
    let itemIds: [Int]
}

private final class FakeAuthRepository: AuthRepository {
    let hasStoredTokens: Bool
    let refreshError: Error?
    var refreshCallCount = 0
    var logoutCallCount = 0

    init(hasStoredTokens: Bool, refreshError: Error? = nil) {
        self.hasStoredTokens = hasStoredTokens
        self.refreshError = refreshError
    }

    func login(usernameOrEmail: String, password: String) async throws -> AuthUser {
        AuthUser(id: 1, username: usernameOrEmail, displayName: usernameOrEmail, isPrivate: false, avatarUrl: nil)
    }

    func register(username: String, email: String, password: String) async throws -> AuthUser {
        AuthUser(id: 1, username: username, displayName: username, isPrivate: false, avatarUrl: nil)
    }

    func refresh() async throws {
        refreshCallCount += 1
        if let refreshError {
            throw refreshError
        }
    }

    func logout() async {
        logoutCallCount += 1
    }
}

private func fakeRepositories(auth: AuthRepository) -> AppRepositories {
    AppRepositories(
        auth: auth,
        media: FakeMediaRepository(),
        music: FakeMusicRepository(),
        tracking: FakeTrackingRepository(),
        diary: FakeDiaryRepository(),
        activity: FakeActivityRepository(),
        profile: FakeProfileRepository(),
        lists: FakeListRepository(),
        imports: FakeImportRepository()
    )
}

private struct FakeMusicRepository: MusicRepository {
    func recordingDetail(album _: MediaRef, recordingMbid _: String) async throws -> MusicRecordingDetail {
        throw FakeMusicRepositoryError.called
    }
}

private enum FakeMusicRepositoryError: Error {
    case called
}

private struct FakeMediaRepository: MediaRepository {
    var metaResponse: MetaResponse? = nil

    func meta() async throws -> MetaResponse {
        guard let metaResponse else { fatalError("Not used") }
        return metaResponse
    }
    func search(query: String, mediaType: String) async throws -> [MediaSummary] { fatalError("Not used") }
    func detail(ref: MediaRef) async throws -> MediaDetail { fatalError("Not used") }
    func reviews(ref: MediaRef) async throws -> [MediaReview] { fatalError("Not used") }
    func posters(ref: MediaRef) async throws -> [PosterOption] { fatalError("Not used") }
    func savePoster(ref: MediaRef, posterURL: String) async throws -> PosterSaveResponse { fatalError("Not used") }
    func backdrops(ref: MediaRef) async throws -> [PosterOption] { fatalError("Not used") }
    func saveBackdrop(ref: MediaRef, backdropURL: String) async throws -> BackdropSaveResponse { fatalError("Not used") }
    func homePicture() async throws -> HomePictureResponse { HomePictureResponse(picture: nil, canChange: false) }
    func setHomePicture(ref _: MediaRef, backdropURL _: String) async throws -> HomePictureResponse { HomePictureResponse(picture: nil, canChange: false) }
    func logos(ref: MediaRef) async throws -> [LogoOption] { fatalError("Not used") }
    func saveLogo(ref: MediaRef, logoURL: String) async throws -> LogoSaveResponse { fatalError("Not used") }
}

private struct LibraryTrackingRequest: Equatable {
    let mediaType: String
    let page: String?
    let status: String?
    let query: String?

    init(mediaType: String, page: String?, status: String? = nil, query: String? = nil) {
        self.mediaType = mediaType
        self.page = page
        self.status = status
        self.query = query
    }
}

private struct DynamicSortLibraryRequest: Equatable {
    let page: String?
    let sort: String?
    let direction: MediaFilterDirection?
}

private enum DynamicSortTestError: Error {
    case optionsUnavailable
}

private struct ScriptedFilterOptionsRepository: FilterOptionsRepository {
    let response: (MediaFilterScope) throws -> MediaFilterOptionsResponse

    init(response: @escaping (MediaFilterScope) throws -> MediaFilterOptionsResponse) {
        self.response = response
    }

    func options(scope: MediaFilterScope, filter _: MediaFilterState) async throws -> MediaFilterOptionsResponse {
        try response(scope)
    }
}

@MainActor
private final class DynamicSortLibraryTrackingRepository: TrackingRepository {
    var requests: [DynamicSortLibraryRequest] = []

    func list(
        mediaType: String,
        page: String?,
        status: String?,
        query: String?
    ) async throws -> PagedResponse<Spine.LibraryItem> {
        var filter = MediaFilterState(q: query ?? "")
        filter.status = status
        return try await list(mediaType: mediaType, page: page, filter: filter)
    }

    func list(
        mediaType _: String,
        page: String?,
        filter: MediaFilterState
    ) async throws -> PagedResponse<Spine.LibraryItem> {
        requests.append(DynamicSortLibraryRequest(
            page: page,
            sort: filter.sort?.rawValue,
            direction: filter.direction
        ))
        if filter.sort == .title, page == "2" {
            try await Task.sleep(for: .milliseconds(80))
            return PagedResponse(
                count: 3,
                next: nil,
                previous: "https://spine.test/api/v1/tracking/",
                results: [libraryItem(id: "3", title: "Stale Previous Sort Page")]
            )
        }
        if filter.sort?.rawValue == "rating:goodreads" {
            try await Task.sleep(for: .milliseconds(1))
            return PagedResponse(
                count: 2,
                next: nil,
                previous: nil,
                results: [
                    libraryItem(id: "10", title: "Zulu From Server"),
                    libraryItem(id: "11", title: "Alpha From Server"),
                ]
            )
        }
        return PagedResponse(
            count: 3,
            next: "https://spine.test/api/v1/tracking/?page=2",
            previous: nil,
            results: [
                libraryItem(id: "1", title: "Old First"),
                libraryItem(id: "2", title: "Old Second"),
            ]
        )
    }

    func detail(ref: MediaRef) async throws -> TrackingState { fatalError("Not used") }
    func update(ref: MediaRef, request: TrackingWriteRequest) async throws -> TrackingState { fatalError("Not used") }
    func consume(ref: MediaRef, consumedAt: Date?) async throws -> TrackingState { fatalError("Not used") }
    func watchSeason(source: String, mediaId: String, seasonNumber: Int) async throws -> TrackingState { fatalError("Not used") }
    func updateBookProgress(source: String, mediaId: String, progressType: String, value: Decimal, notes: String) async throws -> TrackingState { fatalError("Not used") }
    func completeBook(source: String, mediaId: String, completedAt: Date?) async throws -> TrackingState { fatalError("Not used") }
}

private struct ActivityRequest: Equatable {
    let username: String
    let limit: Int
}

private struct ActivityPageRequest: Equatable {
    let username: String
    let pageSize: Int
    let cursorLink: String?
}

private struct CompanyGameRequest: Equatable {
    let role: CompanyCatalogRole
    let page: String?
    let filter: MediaFilterState
}

@MainActor
private final class ScriptedCompanyRepository: CompanyRepository {
    var requests: [CompanyGameRequest] = []
    var catalogFailuresRemaining = 0
    var profileFailuresRemaining = 0
    var defaultCatalogDelay: Duration?
    var nextPageURL: String?
    var profileDescription: String?
    var profileLogoURL: String?
    var detailCatalogCompletion: CompletionProgress?
    var catalogCompletion: CompletionProgress?

    func detail(ref: CompanyRef) async throws -> CompanyDetail {
        if profileFailuresRemaining > 0 {
            profileFailuresRemaining -= 1
            throw CompanyCatalogTestError.unavailable
        }
        let isAnime = ref.isAnimeStudio
        return CompanyDetail(
            id: ref.companyId,
            source: ref.source,
            mediaType: isAnime ? "anime" : "game",
            name: isAnime ? "Wit Studio" : "Space Studio",
            description: profileDescription,
            logoUrl: profileLogoURL,
            logoWidth: nil,
            logoHeight: nil,
            foundedYear: nil,
            countryCode: nil,
            status: nil,
            companySize: nil,
            parent: nil,
            igdbUrl: nil,
            providerUrl: nil,
            websites: [],
            catalogs: isAnime
                ? CompanyCatalogCounts(studio: CompanyCatalogCount(count: nil))
                : CompanyCatalogCounts(
                    developed: CompanyCatalogCount(
                        count: 2,
                        completion: detailCatalogCompletion
                    ),
                    published: CompanyCatalogCount(
                        count: 2,
                        completion: detailCatalogCompletion
                    )
                ),
            completion: nil
        )
    }

    func filterOptions(ref: CompanyRef) async throws -> MediaFilterOptionsResponse {
        .companyFallback(for: ref)
    }

    func catalog(
        ref: CompanyRef,
        role: CompanyCatalogRole,
        page: String?,
        filter: MediaFilterState
    ) async throws -> CompanyCatalogPage {
        requests.append(CompanyGameRequest(role: role, page: page, filter: filter))
        if catalogFailuresRemaining > 0 {
            catalogFailuresRemaining -= 1
            throw CompanyCatalogTestError.unavailable
        }
        if filter.sort == nil, let defaultCatalogDelay {
            try await Task.sleep(for: defaultCatalogDelay)
        }
        if filter.sort == .title {
            try await Task.sleep(for: .milliseconds(80))
        }
        let prefix = filter.sort == .releaseDate ? "Fresh" : filter.sort == .title ? "Stale" : "Default"
        let item = MediaSummary(
            ref: MediaRef(
                itemId: nil,
                source: ref.source,
                mediaType: role.mediaType,
                mediaId: "\(prefix)-\(role.rawValue)",
                seasonNumber: nil,
                episodeNumber: nil
            ),
            title: "\(prefix) \(role.rawValue)"
        )
        return CompanyCatalogPage(
            count: 1,
            next: page == nil ? nextPageURL : nil,
            previous: nil,
            results: [item],
            completion: catalogCompletion
        )
    }
}

private enum CompanyCatalogTestError: Error {
    case unavailable
}

private final class ScriptedLibraryTrackingRepository: TrackingRepository {
    var responses: [String: PagedResponse<Spine.LibraryItem>]
    var requests: [LibraryTrackingRequest] = []
    var onList: (@MainActor () -> Void)?

    init(responses: [String: PagedResponse<Spine.LibraryItem>]) {
        self.responses = responses
    }

    func list(mediaType: String, page: String?, status: String?, query: String?) async throws -> PagedResponse<Spine.LibraryItem> {
        requests.append(LibraryTrackingRequest(mediaType: mediaType, page: page, status: status, query: query))
        await onList?()
        guard let response = responses["\(mediaType):\(page ?? ""):\(query ?? "")"] ?? responses["\(mediaType):\(page ?? "")"] else {
            return PagedResponse(count: 0, next: nil, previous: nil, results: [])
        }
        return response
    }

    func detail(ref: MediaRef) async throws -> TrackingState { fatalError("Not used") }
    func update(ref: MediaRef, request: TrackingWriteRequest) async throws -> TrackingState { fatalError("Not used") }
    func consume(ref: MediaRef, consumedAt: Date?) async throws -> TrackingState { fatalError("Not used") }
    func watchSeason(source: String, mediaId: String, seasonNumber: Int) async throws -> TrackingState { fatalError("Not used") }
    func updateBookProgress(source: String, mediaId: String, progressType: String, value: Decimal, notes: String) async throws -> TrackingState { fatalError("Not used") }
    func completeBook(source: String, mediaId: String, completedAt: Date?) async throws -> TrackingState { fatalError("Not used") }
}

private final class DelayedLibraryTrackingRepository: TrackingRepository {
    private let responses: [String: (delay: Duration, response: PagedResponse<Spine.LibraryItem>)]

    init(responses: [String: (delay: Duration, response: PagedResponse<Spine.LibraryItem>)]) {
        self.responses = responses
    }

    func list(mediaType: String, page: String?, status: String?, query: String?) async throws -> PagedResponse<Spine.LibraryItem> {
        guard let scripted = responses["\(mediaType):\(query ?? "")"] ?? responses[mediaType] else {
            return PagedResponse(count: 0, next: nil, previous: nil, results: [])
        }
        try await Task.sleep(for: scripted.delay)
        return scripted.response
    }

    func detail(ref: MediaRef) async throws -> TrackingState { fatalError("Not used") }
    func update(ref: MediaRef, request: TrackingWriteRequest) async throws -> TrackingState { fatalError("Not used") }
    func consume(ref: MediaRef, consumedAt: Date?) async throws -> TrackingState { fatalError("Not used") }
    func watchSeason(source: String, mediaId: String, seasonNumber: Int) async throws -> TrackingState { fatalError("Not used") }
    func updateBookProgress(source: String, mediaId: String, progressType: String, value: Decimal, notes: String) async throws -> TrackingState { fatalError("Not used") }
    func completeBook(source: String, mediaId: String, completedAt: Date?) async throws -> TrackingState { fatalError("Not used") }
}

private func libraryItem(
    id: String,
    title: String,
    mediaType: String = "movie",
    status: String = "Completed",
    updatedAt: String? = nil,
    seasonNumber: Int? = nil,
    progress: ProgressState? = nil,
    latestProgressChange: ProgressChangeState? = nil
) -> Spine.LibraryItem {
    Spine.LibraryItem(
        media: MediaSummary(
            ref: MediaRef(
                itemId: nil,
                source: mediaType == "music" ? "musicbrainz" : "tmdb",
                mediaType: mediaType,
                mediaId: id,
                seasonNumber: seasonNumber,
                episodeNumber: nil
            ),
            title: title,
            posterUrl: nil,
            posterOrientation: mediaType == "music" ? .square : .portrait
        ),
        tracking: TrackingState(
            trackingId: Int(id) ?? 1,
            status: status,
            rating: "8.0",
            progress: progress,
            latestProgressChange: latestProgressChange,
            repeats: nil,
            startDate: nil,
            endDate: nil,
            notes: nil,
            updatedAt: updatedAt
        )
    )
}

private func mediaRef(_ mediaID: String) -> MediaRef {
    MediaRef(
        itemId: nil,
        source: "tmdb",
        mediaType: "movie",
        mediaId: mediaID,
        seasonNumber: nil,
        episodeNumber: nil
    )
}

private func mediaSummary(id: String, mediaType: String, backdropURL: String?, customBackdropURL: String? = nil) -> MediaSummary {
    MediaSummary(
        ref: MediaRef(itemId: nil, source: "tmdb", mediaType: mediaType, mediaId: id, seasonNumber: nil, episodeNumber: nil),
        title: id,
        posterUrl: "https://example.com/\(id)-poster.jpg",
        backdropUrl: backdropURL,
        customBackdropUrl: customBackdropURL
    )
}

private func activityItem(
    id: Int,
    title: String,
    type: String = "progress_updated",
    previous: ProgressState? = ProgressState(kind: "percentage", value: Decimal(42), max: Decimal(100), unit: "percent"),
    current: ProgressState? = ProgressState(kind: "percentage", value: Decimal(58), max: Decimal(100), unit: "percent"),
    rating: String? = nil,
    liked: Bool? = nil,
    hasMedia: Bool = true,
    mediaType: String = "movie"
) -> ActivityItem {
    ActivityItem(
        id: id,
        type: type,
        createdAt: "2026-06-20T12:00:00Z",
        actor: UserSummary(id: 1, username: "mobile", displayName: "Mobile", avatarUrl: nil),
        media: hasMedia ? MediaSummary(
            ref: MediaRef(
                itemId: nil,
                source: mediaType == "music" ? "musicbrainz" : "tmdb",
                mediaType: mediaType,
                mediaId: "\(id)",
                seasonNumber: nil,
                episodeNumber: nil
            ),
            title: title,
            posterUrl: nil,
            posterOrientation: mediaType == "music" ? .square : .portrait
        ) : nil,
        object: ActivityObject(
            type: type == "progress_updated" ? "progress_change" : "diary",
            id: id,
            previous: previous,
            current: current,
            rating: rating,
            liked: liked,
            name: nil
        )
    )
}

private struct FakeTrackingRepository: TrackingRepository {
    func list(mediaType: String, page: String?, status: String?, query: String?) async throws -> PagedResponse<Spine.LibraryItem> { fatalError("Not used") }
    func detail(ref: MediaRef) async throws -> TrackingState { TestFixtures.trackingState }
    func update(ref: MediaRef, request: TrackingWriteRequest) async throws -> TrackingState { fatalError("Not used") }
    func consume(ref: MediaRef, consumedAt: Date?) async throws -> TrackingState { fatalError("Not used") }
    func watchSeason(source: String, mediaId: String, seasonNumber: Int) async throws -> TrackingState { fatalError("Not used") }
    func updateBookProgress(source: String, mediaId: String, progressType: String, value: Decimal, notes: String) async throws -> TrackingState { fatalError("Not used") }
    func completeBook(source: String, mediaId: String, completedAt: Date?) async throws -> TrackingState { fatalError("Not used") }
}

private struct ThrowingTrackingRepository: TrackingRepository {
    let error: Error

    func list(mediaType: String, page: String?, status: String?, query: String?) async throws -> PagedResponse<Spine.LibraryItem> { throw error }
    func detail(ref: MediaRef) async throws -> TrackingState { throw error }
    func update(ref: MediaRef, request: TrackingWriteRequest) async throws -> TrackingState { throw error }
    func consume(ref: MediaRef, consumedAt: Date?) async throws -> TrackingState { throw error }
    func watchSeason(source: String, mediaId: String, seasonNumber: Int) async throws -> TrackingState { throw error }
    func updateBookProgress(source: String, mediaId: String, progressType: String, value: Decimal, notes: String) async throws -> TrackingState { throw error }
    func completeBook(source: String, mediaId: String, completedAt: Date?) async throws -> TrackingState { throw error }
}

private struct FakeDiaryRepository: DiaryRepository {
    func list(tag: String?) async throws -> [DiaryEntry] { fatalError("Not used") }
    func detail(id: Int) async throws -> DiaryEntry { fatalError("Not used") }
    func create(_ request: DiaryEntryWriteRequest) async throws -> DiaryEntry { fatalError("Not used") }
    func setLike(entryId: Int, liked: Bool) async throws -> LikeState { fatalError("Not used") }
    func tags(query: String) async throws -> [DiaryTagSuggestion] { fatalError("Not used") }
}

private struct FakeActivityRepository: ActivityRepository {
    func userActivity(username: String, limit: Int) async throws -> [ActivityItem] { fatalError("Not used") }
}

private final class ScriptedHomeDiaryRepository: DiaryRepository {
    let entries: [DiaryEntry]
    let error: Error?
    var recentLimits: [Int] = []

    init(entries: [DiaryEntry], error: Error? = nil) {
        self.entries = entries
        self.error = error
    }

    func list(tag: String?) async throws -> [DiaryEntry] {
        if let error { throw error }
        return entries
    }

    func recent(limit: Int) async throws -> [DiaryEntry] {
        recentLimits.append(limit)
        if let error { throw error }
        return Array(entries.prefix(limit))
    }

    func detail(id: Int) async throws -> DiaryEntry { fatalError("Not used") }
    func create(_ request: DiaryEntryWriteRequest) async throws -> DiaryEntry { fatalError("Not used") }
    func setLike(entryId: Int, liked: Bool) async throws -> LikeState { fatalError("Not used") }
    func tags(query: String) async throws -> [DiaryTagSuggestion] { fatalError("Not used") }
}

private final class ScriptedHomeActivityRepository: ActivityRepository {
    let items: [ActivityItem]
    let error: Error?
    var requests: [ActivityRequest] = []
    /// Page sizes of Home's requests for the people the user follows.
    var feedRequests: [Int] = []
    var onRequest: (@MainActor () -> Void)?

    init(items: [ActivityItem], error: Error? = nil) {
        self.items = items
        self.error = error
    }

    func userActivity(username: String, limit: Int) async throws -> [ActivityItem] {
        requests.append(ActivityRequest(username: username, limit: limit))
        await onRequest?()
        if let error { throw error }
        return Array(items.prefix(limit))
    }

    func feedPage(pageSize: Int, cursorLink _: String?) async throws -> ActivityCursorResponse {
        feedRequests.append(pageSize)
        await onRequest?()
        if let error { throw error }
        return ActivityCursorResponse(nextCursor: nil, previousCursor: nil, results: Array(items.prefix(pageSize)))
    }
}

private final class ScriptedPagedActivityRepository: ActivityRepository {
    private var results: [Result<ActivityCursorResponse, Error>]
    var pageRequests: [ActivityPageRequest] = []

    init(results: [Result<ActivityCursorResponse, Error>]) {
        self.results = results
    }

    func userActivity(username _: String, limit _: Int) async throws -> [ActivityItem] {
        fatalError("Use userActivityPage in paged activity tests")
    }

    func userActivityPage(username: String, pageSize: Int, cursorLink: String?) async throws -> ActivityCursorResponse {
        pageRequests.append(ActivityPageRequest(username: username, pageSize: pageSize, cursorLink: cursorLink))
        guard !results.isEmpty else {
            fatalError("No scripted activity page remains")
        }
        return try results.removeFirst().get()
    }
}

private struct FakeProfileRepository: ProfileRepository {
    func me() async throws -> UserProfile {
        UserProfile(
            id: 1,
            username: "mobile",
            displayName: "Mobile",
            email: nil,
            bio: nil,
            pronouns: nil,
            location: nil,
            avatarUrl: nil,
            profileBackdropUrl: nil,
            profileBackdropItem: nil,
            isPrivate: false,
            viewerRelationship: ViewerRelationship(following: false, followedBy: false, requested: false, blocked: false),
            counts: ProfileCounts(followers: 0, following: 0, diaryEntries: 0, lists: 0, reviews: 0, tags: 0),
            preferences: UserPreferences(
                enabledMediaTypes: ["movie"],
                dateFormat: "Y-m-d",
                timeFormat: "H:i",
                weekStartDay: "monday",
                quickWatchDate: "current_date",
                releaseNotificationsEnabled: false,
                dailyDigestEnabled: false
            )
        )
    }
    func updateProfile(_ request: ProfileUpdateRequest) async throws -> UserProfile { fatalError("Not used") }
    func uploadAvatar(imageData: Data, fileName: String, mimeType: String) async throws -> String? { fatalError("Not used") }
    func deleteAvatar() async throws -> String? { fatalError("Not used") }
    func saveProfileBackdrop(ref: MediaRef, backdropURL: String) async throws -> ProfileBackdropSaveResponse { fatalError("Not used") }
    func clearProfileBackdrop() async throws -> ProfileBackdropSaveResponse { fatalError("Not used") }
    func updatePreferences(_ request: PreferencesUpdateRequest) async throws -> UserPreferences { fatalError("Not used") }
    func changePassword(_ request: PasswordChangeRequest) async throws { fatalError("Not used") }
    func saveHallOfFame(refs: [MediaRef]) async throws -> [MediaSummary] { fatalError("Not used") }
}

private final class RecordingProfileRepository: ProfileRepository {
    var profile: UserProfile
    var profileRequests: [ProfileUpdateRequest] = []
    var preferenceRequests: [PreferencesUpdateRequest] = []
    var passwordRequests: [PasswordChangeRequest] = []
    var avatarUploads: [(data: Data, fileName: String, mimeType: String)] = []
    var didDeleteAvatar = false
    /// Holds profile and preference saves on their way until `releaseProfileUpdates()`.
    var holdsProfileUpdates = false
    /// Profile saves fail with this, once recorded.
    var profileFailure: Error?
    /// Picture saves fail with this, and aren't recorded.
    var avatarFailure: Error?
    private var heldProfileUpdates: [CheckedContinuation<Void, Never>] = []

    init(profile: UserProfile) {
        self.profile = profile
    }

    func releaseProfileUpdates() {
        holdsProfileUpdates = false
        heldProfileUpdates.forEach { $0.resume() }
        heldProfileUpdates = []
    }

    func me() async throws -> UserProfile {
        profile
    }

    func updateProfile(_ request: ProfileUpdateRequest) async throws -> UserProfile {
        profileRequests.append(request)
        if holdsProfileUpdates {
            await withCheckedContinuation { heldProfileUpdates.append($0) }
        }
        if let profileFailure { throw profileFailure }
        profile = UserProfile(
            id: profile.id,
            username: request.username ?? profile.username,
            displayName: request.displayName ?? profile.displayName,
            email: profile.email,
            bio: request.bio ?? profile.bio,
            pronouns: request.pronouns ?? profile.pronouns,
            location: request.location ?? profile.location,
            avatarUrl: profile.avatarUrl,
            profileBackdropUrl: profile.profileBackdropUrl,
            profileBackdropItem: profile.profileBackdropItem,
            isPrivate: request.isPrivate ?? profile.isPrivate,
            viewerRelationship: profile.viewerRelationship,
            counts: profile.counts,
            hallOfFame: profile.hallOfFame,
            preferences: profile.preferences
        )
        return profile
    }

    func uploadAvatar(imageData: Data, fileName: String, mimeType: String) async throws -> String? {
        if let avatarFailure { throw avatarFailure }
        avatarUploads.append((imageData, fileName, mimeType))
        return "https://example.com/\(fileName)"
    }

    func deleteAvatar() async throws -> String? {
        didDeleteAvatar = true
        return nil
    }

    func saveProfileBackdrop(ref: MediaRef, backdropURL: String) async throws -> ProfileBackdropSaveResponse {
        ProfileBackdropSaveResponse(profileBackdropUrl: backdropURL, profileBackdropItem: profile.profileBackdropItem)
    }

    func clearProfileBackdrop() async throws -> ProfileBackdropSaveResponse {
        ProfileBackdropSaveResponse(profileBackdropUrl: nil, profileBackdropItem: nil)
    }

    func updatePreferences(_ request: PreferencesUpdateRequest) async throws -> UserPreferences {
        preferenceRequests.append(request)
        if holdsProfileUpdates {
            await withCheckedContinuation { heldProfileUpdates.append($0) }
        }
        let preferences = UserPreferences(
            enabledMediaTypes: request.enabledMediaTypes ?? profile.preferences.enabledMediaTypes,
            dateFormat: request.dateFormat ?? profile.preferences.dateFormat,
            timeFormat: request.timeFormat ?? profile.preferences.timeFormat,
            weekStartDay: request.weekStartDay ?? profile.preferences.weekStartDay,
            quickWatchDate: request.quickWatchDate ?? profile.preferences.quickWatchDate,
            releaseNotificationsEnabled: request.releaseNotificationsEnabled ?? profile.preferences.releaseNotificationsEnabled,
            dailyDigestEnabled: request.dailyDigestEnabled ?? profile.preferences.dailyDigestEnabled
        )
        profile = profile.replacingPreferences(preferences)
        return preferences
    }

    func changePassword(_ request: PasswordChangeRequest) async throws {
        passwordRequests.append(request)
    }

    func saveHallOfFame(refs: [MediaRef]) async throws -> [MediaSummary] {
        profile.hallOfFamePicks
    }
}

private enum ListComposerTestError: LocalizedError {
    case addFailed

    var errorDescription: String? { "Add failed" }
}

@MainActor
private final class ScriptedListComposerRepository: ListRepository {
    var failingMediaIDs: Set<String>
    var serverItems: [MediaSummary]
    var createCount = 0
    var updateCount = 0
    var addAttempts: [String] = []
    var removedItemIDs: [Int] = []
    var reorderedItemIDs: [Int] = []
    private var nextItemID = 101

    init(failingMediaIDs: Set<String> = [], serverItems: [MediaSummary] = []) {
        self.failingMediaIDs = failingMediaIDs
        self.serverItems = serverItems
    }

    func list(membershipFor ref: MediaRef?) async throws -> [CustomListSummary] { [] }
    func peopleLists(membershipFor ref: PersonRef) async throws -> [CustomListSummary] { [] }

    func detail(id: Int) async throws -> CustomListDetail {
        composerList(items: serverItems)
    }

    func create(_ request: CustomListWriteRequest) async throws -> CustomListSummary {
        createCount += 1
        return CustomListSummary(
            id: 77,
            name: request.name ?? "",
            slug: "favorites",
            description: request.description ?? "",
            visibility: request.visibility ?? "private",
            isRanked: request.isRanked ?? false,
            owner: UserSummary(id: 1, username: "mobile", displayName: "Mobile", avatarUrl: nil),
            itemsCount: serverItems.count,
            likeCount: 0
        )
    }

    func update(id: Int, _ request: CustomListWriteRequest) async throws -> CustomListDetail {
        updateCount += 1
        return composerList(items: serverItems)
    }

    func delete(id: Int) async throws {}

    func addItem(listId: Int, ref: MediaRef) async throws -> MediaSummary {
        addAttempts.append(ref.mediaId)
        if failingMediaIDs.contains(ref.mediaId) {
            throw ListComposerTestError.addFailed
        }
        let saved = MediaSummary(
            ref: MediaRef(
                itemId: nextItemID,
                source: ref.source,
                mediaType: ref.mediaType,
                mediaId: ref.mediaId,
                seasonNumber: ref.seasonNumber,
                episodeNumber: ref.episodeNumber
            ),
            title: "Media \(ref.mediaId)",
            posterOrientation: ref.mediaType == "music" ? .square : .portrait
        )
        nextItemID += 1
        serverItems.append(saved)
        return saved
    }

    func items(listId: Int, page: String?, filter: MediaFilterState) async throws -> PagedResponse<MediaSummary> {
        PagedResponse(count: serverItems.count, next: nil, previous: nil, results: serverItems)
    }

    func removeItem(listId: Int, itemId: Int) async throws {
        removedItemIDs.append(itemId)
        serverItems.removeAll { $0.ref.itemId == itemId }
    }

    func reorderItems(listId: Int, itemIds: [Int]) async throws -> CustomListDetail {
        reorderedItemIDs = itemIds
        let byID = Dictionary(uniqueKeysWithValues: serverItems.compactMap { item in
            item.ref.itemId.map { ($0, item) }
        })
        serverItems = itemIds.compactMap { byID[$0] }
        return composerList(items: serverItems)
    }

    func people(listId: Int, page: String?) async throws -> PagedResponse<PersonListEntry> {
        PagedResponse(count: 0, next: nil, previous: nil, results: [])
    }

    func addPerson(listId: Int, ref: PersonRef) async throws -> PersonListEntry {
        fatalError("Not used")
    }

    func removePerson(listId: Int, entryId: Int) async throws {}

    func reorderPeople(listId: Int, entryIds: [Int]) async throws -> CustomListDetail {
        fatalError("Not used")
    }
}

private func composerMedia(
    _ mediaID: String,
    itemID: Int? = nil,
    mediaType: String = "movie",
    poster: String? = nil,
    accent: String? = nil
) -> MediaSummary {
    MediaSummary(
        ref: MediaRef(
            itemId: itemID,
            source: mediaType == "music" ? "musicbrainz" : "tmdb",
            mediaType: mediaType,
            mediaId: mediaID,
            seasonNumber: nil,
            episodeNumber: nil
        ),
        title: "Media \(mediaID)",
        posterUrl: poster,
        posterOrientation: mediaType == "music" ? .square : .portrait,
        posterAccentColor: accent
    )
}

private func composerList(items: [MediaSummary]) -> CustomListDetail {
    CustomListDetail(
        id: 77,
        name: "Favorites",
        slug: "favorites",
        description: "",
        visibility: "private",
        isRanked: false,
        owner: UserSummary(id: 1, username: "mobile", displayName: "Mobile", avatarUrl: nil),
        itemsCount: items.count,
        likeCount: 0,
        items: items
    )
}

private struct FakeListRepository: ListRepository {
    func list(membershipFor ref: MediaRef?) async throws -> [CustomListSummary] { fatalError("Not used") }
    func peopleLists(membershipFor ref: PersonRef) async throws -> [CustomListSummary] { fatalError("Not used") }
    func detail(id: Int) async throws -> CustomListDetail { fatalError("Not used") }
    func create(_ request: CustomListWriteRequest) async throws -> CustomListSummary { fatalError("Not used") }
    func update(id: Int, _ request: CustomListWriteRequest) async throws -> CustomListDetail { fatalError("Not used") }
    func delete(id: Int) async throws {}
    func addItem(listId: Int, ref: MediaRef) async throws -> MediaSummary { fatalError("Not used") }
    func removeItem(listId: Int, itemId: Int) async throws {}
    func reorderItems(listId: Int, itemIds: [Int]) async throws -> CustomListDetail { fatalError("Not used") }
    func people(listId: Int, page: String?) async throws -> PagedResponse<PersonListEntry> { fatalError("Not used") }
    func addPerson(listId: Int, ref: PersonRef) async throws -> PersonListEntry { fatalError("Not used") }
    func removePerson(listId: Int, entryId: Int) async throws {}
    func reorderPeople(listId: Int, entryIds: [Int]) async throws -> CustomListDetail { fatalError("Not used") }
}

/// Answers the tagged lists request, newest edit first like the server, and records what was asked.
@MainActor
private final class PinnedListsRepository: ListRepository {
    let lists: [CustomListSummary]
    private(set) var requests: [(tag: String, owner: String, browse: ListBrowseState)] = []

    init(lists: [CustomListSummary]) {
        self.lists = lists
    }

    func tagged(_ tag: String, owner: String, page: String?, browse: ListBrowseState) async throws -> PagedResponse<CustomListSummary> {
        requests.append((tag: tag, owner: owner, browse: browse))
        return PagedResponse(count: lists.count, next: nil, previous: nil, results: lists)
    }

    func list(membershipFor ref: MediaRef?) async throws -> [CustomListSummary] { fatalError("Not used") }
    func peopleLists(membershipFor ref: PersonRef) async throws -> [CustomListSummary] { fatalError("Not used") }
    func detail(id: Int) async throws -> CustomListDetail { fatalError("Not used") }
    func create(_ request: CustomListWriteRequest) async throws -> CustomListSummary { fatalError("Not used") }
    func update(id: Int, _ request: CustomListWriteRequest) async throws -> CustomListDetail { fatalError("Not used") }
    func delete(id: Int) async throws {}
    func addItem(listId: Int, ref: MediaRef) async throws -> MediaSummary { fatalError("Not used") }
    func removeItem(listId: Int, itemId: Int) async throws {}
    func reorderItems(listId: Int, itemIds: [Int]) async throws -> CustomListDetail { fatalError("Not used") }
    func people(listId: Int, page: String?) async throws -> PagedResponse<PersonListEntry> { fatalError("Not used") }
    func addPerson(listId: Int, ref: PersonRef) async throws -> PersonListEntry { fatalError("Not used") }
    func removePerson(listId: Int, entryId: Int) async throws {}
    func reorderPeople(listId: Int, entryIds: [Int]) async throws -> CustomListDetail { fatalError("Not used") }
}

private final class ScriptedProfileRepository: ProfileRepository {
    private var results: [Result<UserProfile, Error>]

    init(results: [Result<UserProfile, Error>]) {
        self.results = results
    }

    func me() async throws -> UserProfile {
        guard !results.isEmpty else { fatalError("No scripted profile result remains") }
        return try results.removeFirst().get()
    }

    func updateProfile(_ request: ProfileUpdateRequest) async throws -> UserProfile { fatalError("Not used") }
    func uploadAvatar(imageData: Data, fileName: String, mimeType: String) async throws -> String? { fatalError("Not used") }
    func deleteAvatar() async throws -> String? { fatalError("Not used") }
    func saveProfileBackdrop(ref: MediaRef, backdropURL: String) async throws -> ProfileBackdropSaveResponse { fatalError("Not used") }
    func clearProfileBackdrop() async throws -> ProfileBackdropSaveResponse { fatalError("Not used") }
    func updatePreferences(_ request: PreferencesUpdateRequest) async throws -> UserPreferences { fatalError("Not used") }
    func changePassword(_ request: PasswordChangeRequest) async throws { fatalError("Not used") }
    func saveHallOfFame(refs: [MediaRef]) async throws -> [MediaSummary] { fatalError("Not used") }
}

private final class HallOfFameProfileRepository: ProfileRepository {
    let profile: UserProfile
    var saveError: Error?
    var year: ProfileYear?
    private(set) var savedRefs: [[MediaRef]] = []
    private(set) var yearUsernames: [String?] = []

    init(profile: UserProfile, saveError: Error? = nil, year: ProfileYear? = nil) {
        self.profile = profile
        self.saveError = saveError
        self.year = year
    }

    func me() async throws -> UserProfile {
        profile
    }

    func statsYear(username: String?) async throws -> ProfileYear {
        yearUsernames.append(username)
        guard let year else { throw CancellationError() }
        return year
    }

    func updateProfile(_ request: ProfileUpdateRequest) async throws -> UserProfile {
        fatalError("Not used")
    }

    func uploadAvatar(imageData: Data, fileName: String, mimeType: String) async throws -> String? {
        fatalError("Not used")
    }

    func deleteAvatar() async throws -> String? {
        fatalError("Not used")
    }

    func saveProfileBackdrop(ref: MediaRef, backdropURL: String) async throws -> ProfileBackdropSaveResponse {
        fatalError("Not used")
    }

    func clearProfileBackdrop() async throws -> ProfileBackdropSaveResponse {
        fatalError("Not used")
    }

    func updatePreferences(_ request: PreferencesUpdateRequest) async throws -> UserPreferences {
        fatalError("Not used")
    }

    func changePassword(_ request: PasswordChangeRequest) async throws {
        fatalError("Not used")
    }

    func saveHallOfFame(refs: [MediaRef]) async throws -> [MediaSummary] {
        savedRefs.append(refs)
        if let saveError {
            throw saveError
        }
        return refs.compactMap { ref in profile.hallOfFamePicks.first { $0.ref == ref } }
    }
}

private struct EmptyDiaryRepository: DiaryRepository {
    func list(tag: String?) async throws -> [DiaryEntry] { [] }
    func detail(id: Int) async throws -> DiaryEntry { fatalError("Not used") }
    func create(_ request: DiaryEntryWriteRequest) async throws -> DiaryEntry { fatalError("Not used") }
    func setLike(entryId: Int, liked: Bool) async throws -> LikeState { fatalError("Not used") }
    func tags(query: String) async throws -> [DiaryTagSuggestion] { fatalError("Not used") }
}

private struct FakeImportRepository: ImportRepository {
    func queueLetterboxdImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse { fatalError("Not used") }

    func queueStoryGraphImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse { fatalError("Not used") }

    func goodreadsShelves(fileData _: Data, fileName _: String) async throws -> [GoodreadsShelf] {
        []
    }

    func queueGoodreadsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        shelfStatuses _: [String: String],
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse { fatalError("Not used") }

    func queueMarginsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse { fatalError("Not used") }

    func queueMyAnimeListImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse { fatalError("Not used") }

    func importTaskStatus(taskId: String) async throws -> ImportTaskStatus { fatalError("Not used") }
}

private final class ScriptedLetterboxdImportRepository: ImportRepository {
    private(set) var queuedFileName: String?
    private(set) var queuedMode: ImportMode?
    private(set) var uploadIds: [UUID] = []
    /// How many uploads reach the server without their answer reaching the app.
    var lostAnswers = 0
    private(set) var statusRequests: [String] = []
    private var statuses: [ImportTaskStatus]

    init(statuses: [ImportTaskStatus]) {
        self.statuses = statuses
    }

    func queueLetterboxdImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        queuedFileName = fileName
        queuedMode = mode
        uploadIds.append(uploadId)
        if lostAnswers > 0 {
            lostAnswers -= 1
            throw APIError.network(URLError(.networkConnectionLost))
        }
        progressHandler?(1)
        try await Task.sleep(for: .milliseconds(40))
        return ImportQueueResponse(taskId: statuses.first?.taskId ?? "task-2", status: "queued")
    }

    func queueStoryGraphImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func goodreadsShelves(fileData _: Data, fileName _: String) async throws -> [GoodreadsShelf] {
        []
    }

    func queueGoodreadsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        shelfStatuses _: [String: String],
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueMarginsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueMyAnimeListImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func importTaskStatus(taskId: String) async throws -> ImportTaskStatus {
        statusRequests.append(taskId)
        try await Task.sleep(for: .milliseconds(40))
        if statuses.count > 1 {
            return statuses.removeFirst()
        }
        return statuses.first ?? ImportTaskStatus(taskId: taskId, taskName: nil, status: "PENDING", dateCreated: nil, dateDone: nil, result: nil)
    }
}

private final class ScriptedStoryGraphImportRepository: ImportRepository {
    private(set) var queuedFileName: String?
    private(set) var queuedMode: ImportMode?
    private(set) var statusRequests: [String] = []
    private var statuses: [ImportTaskStatus]

    init(statuses: [ImportTaskStatus]) {
        self.statuses = statuses
    }

    func queueLetterboxdImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueStoryGraphImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        queuedFileName = fileName
        queuedMode = mode
        progressHandler?(1)
        try await Task.sleep(for: .milliseconds(40))
        return ImportQueueResponse(taskId: statuses.first?.taskId ?? "storygraph-task-2", status: "queued")
    }

    func goodreadsShelves(fileData _: Data, fileName _: String) async throws -> [GoodreadsShelf] {
        []
    }

    func queueGoodreadsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        shelfStatuses _: [String: String],
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueMarginsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueMyAnimeListImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func importTaskStatus(taskId: String) async throws -> ImportTaskStatus {
        statusRequests.append(taskId)
        try await Task.sleep(for: .milliseconds(40))
        if statuses.count > 1 {
            return statuses.removeFirst()
        }
        return statuses.first ?? ImportTaskStatus(taskId: taskId, taskName: nil, status: "PENDING", dateCreated: nil, dateDone: nil, result: nil)
    }
}

private final class ScriptedGoodreadsImportRepository: ImportRepository {
    private(set) var queuedFileName: String?
    private(set) var queuedMode: ImportMode?
    private(set) var statusRequests: [String] = []
    private(set) var queuedShelfStatuses: [[String: String]] = []
    private(set) var shelfRequests = 0
    var shelves: [GoodreadsShelf] = []
    var failingUploads = 0
    private var statuses: [ImportTaskStatus]

    init(statuses: [ImportTaskStatus]) {
        self.statuses = statuses
    }

    func queueLetterboxdImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueStoryGraphImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func goodreadsShelves(fileData _: Data, fileName _: String) async throws -> [GoodreadsShelf] {
        shelfRequests += 1
        return shelves
    }

    func queueGoodreadsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        shelfStatuses: [String: String],
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        queuedFileName = fileName
        queuedMode = mode
        queuedShelfStatuses.append(shelfStatuses)
        if failingUploads > 0 {
            failingUploads -= 1
            throw URLError(.notConnectedToInternet)
        }
        progressHandler?(1)
        try await Task.sleep(for: .milliseconds(40))
        return ImportQueueResponse(taskId: statuses.first?.taskId ?? "goodreads-task-2", status: "queued")
    }

    func queueMarginsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueMyAnimeListImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func importTaskStatus(taskId: String) async throws -> ImportTaskStatus {
        statusRequests.append(taskId)
        try await Task.sleep(for: .milliseconds(40))
        if statuses.count > 1 {
            return statuses.removeFirst()
        }
        return statuses.first ?? ImportTaskStatus(taskId: taskId, taskName: nil, status: "PENDING", dateCreated: nil, dateDone: nil, result: nil)
    }
}

private final class ScriptedMarginsImportRepository: ImportRepository {
    private(set) var queuedFileName: String?
    private(set) var queuedMode: ImportMode?
    private(set) var statusRequests: [String] = []
    private var statuses: [ImportTaskStatus]

    init(statuses: [ImportTaskStatus]) {
        self.statuses = statuses
    }

    func queueLetterboxdImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueStoryGraphImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func goodreadsShelves(fileData _: Data, fileName _: String) async throws -> [GoodreadsShelf] {
        []
    }

    func queueGoodreadsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        shelfStatuses _: [String: String],
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueMarginsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        queuedFileName = fileName
        queuedMode = mode
        progressHandler?(1)
        try await Task.sleep(for: .milliseconds(40))
        return ImportQueueResponse(taskId: statuses.first?.taskId ?? "margins-task-2", status: "queued")
    }

    func queueMyAnimeListImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func importTaskStatus(taskId: String) async throws -> ImportTaskStatus {
        statusRequests.append(taskId)
        try await Task.sleep(for: .milliseconds(40))
        if statuses.count > 1 {
            return statuses.removeFirst()
        }
        return statuses.first ?? ImportTaskStatus(taskId: taskId, taskName: nil, status: "PENDING", dateCreated: nil, dateDone: nil, result: nil)
    }
}

private final class ScriptedMyAnimeListImportRepository: ImportRepository {
    private(set) var queuedFileName: String?
    private(set) var queuedFileData: Data?
    private(set) var queuedMode: ImportMode?
    private(set) var statusRequests: [String] = []
    private var statuses: [ImportTaskStatus]

    init(statuses: [ImportTaskStatus]) {
        self.statuses = statuses
    }

    func queueLetterboxdImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueStoryGraphImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func goodreadsShelves(fileData _: Data, fileName _: String) async throws -> [GoodreadsShelf] {
        []
    }

    func queueGoodreadsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        shelfStatuses _: [String: String],
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueMarginsImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        fatalError("Not used")
    }

    func queueMyAnimeListImport(
        fileData: Data,
        fileName: String,
        mode: ImportMode,
        uploadId _: UUID,
        progressHandler: (@MainActor @Sendable (Double) -> Void)?
    ) async throws -> ImportQueueResponse {
        queuedFileName = fileName
        queuedFileData = fileData
        queuedMode = mode
        progressHandler?(1)
        try await Task.sleep(for: .milliseconds(40))
        return ImportQueueResponse(taskId: statuses.first?.taskId ?? "mal-task-2", status: "queued")
    }

    func importTaskStatus(taskId: String) async throws -> ImportTaskStatus {
        statusRequests.append(taskId)
        try await Task.sleep(for: .milliseconds(40))
        if statuses.count > 1 {
            return statuses.removeFirst()
        }
        return statuses.first ?? ImportTaskStatus(taskId: taskId, taskName: nil, status: "PENDING", dateCreated: nil, dateDone: nil, result: nil)
    }
}

private func isolatedDefaults(_ name: String) -> UserDefaults {
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

private func trackingProgress(kind: String, value: Int, max: Int?, unit: String) -> TrackingState {
    TrackingState(
        trackingId: 1,
        status: "In progress",
        rating: nil,
        progress: ProgressState(
            kind: kind,
            value: Decimal(value),
            max: max.map { Decimal($0) },
            unit: unit
        ),
        repeats: nil,
        startDate: nil,
        endDate: nil,
        notes: nil,
        updatedAt: nil
    )
}

private func makeTemporaryZip() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("letterboxd-\(UUID().uuidString)")
        .appendingPathExtension("zip")
    try Data("zip-bytes".utf8).write(to: url)
    return url
}

private func makeTemporaryCSV() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("storygraph-\(UUID().uuidString)")
        .appendingPathExtension("csv")
    try Data("Title,Authors\nBook,Author\n".utf8).write(to: url)
    return url
}

private func makeTemporaryGoodreadsCSV() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("goodreads-\(UUID().uuidString)")
        .appendingPathExtension("csv")
    try Data("Book Id,Title,Author\n123,Book,Author\n".utf8).write(to: url)
    return url
}

private func makeTemporaryMarginsCSV() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("margins-reading-\(UUID().uuidString)")
        .appendingPathExtension("csv")
    try Data("Title,Author\nBook,Author\n".utf8).write(to: url)
    return url
}

/// A MyAnimeList export as it downloads (`animelist_<...>.xml.gz`) or once unzipped (`.xml`). The bytes only need
/// to round-trip: the server, not the app, reads them.
private func makeTemporaryMyAnimeListExport(named suffix: String = ".xml.gz") throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("animelist_\(UUID().uuidString)\(suffix)")
    let bytes: Data = suffix.lowercased().hasSuffix(".gz")
        ? Data([0x1F, 0x8B, 0x08, 0x00]) // the gzip magic number the server sniffs
        : Data("<?xml version=\"1.0\"?><myanimelist></myanimelist>".utf8)
    try bytes.write(to: url)
    return url
}

@MainActor
private func waitUntil(timeout: TimeInterval = 1, predicate: @escaping () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !predicate() {
        if Date() >= deadline {
            XCTFail("Timed out waiting for condition.")
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

private struct MediaDetailFixtureRepository: MediaRepository {
    var detailError: Error?

    init(detailError: Error? = nil) {
        self.detailError = detailError
    }

    func meta() async throws -> MetaResponse { fatalError("Not used") }
    func search(query: String, mediaType: String) async throws -> [MediaSummary] { fatalError("Not used") }
    func detail(ref: MediaRef) async throws -> MediaDetail {
        if let detailError {
            throw detailError
        }
        return TestFixtures.movieDetail
    }

    func reviews(ref: MediaRef) async throws -> [MediaReview] {
        try JSONDecoder.api.decode(PagedResponse<MediaReview>.self, from: TestFixtures.reviewsJSON.data(using: .utf8)!).results
    }

    func posters(ref: MediaRef) async throws -> [PosterOption] { fatalError("Not used") }
    func savePoster(ref: MediaRef, posterURL: String) async throws -> PosterSaveResponse { fatalError("Not used") }
    func backdrops(ref: MediaRef) async throws -> [PosterOption] { fatalError("Not used") }
    func saveBackdrop(ref: MediaRef, backdropURL: String) async throws -> BackdropSaveResponse { fatalError("Not used") }
    func homePicture() async throws -> HomePictureResponse { HomePictureResponse(picture: nil, canChange: false) }
    func setHomePicture(ref _: MediaRef, backdropURL _: String) async throws -> HomePictureResponse { HomePictureResponse(picture: nil, canChange: false) }
    func logos(ref: MediaRef) async throws -> [LogoOption] { fatalError("Not used") }
    func saveLogo(ref: MediaRef, logoURL: String) async throws -> LogoSaveResponse { fatalError("Not used") }
}

private struct LikeFixtureDiaryRepository: DiaryRepository {
    func list(tag: String?) async throws -> [DiaryEntry] { fatalError("Not used") }
    func detail(id: Int) async throws -> DiaryEntry { fatalError("Not used") }
    func create(_ request: DiaryEntryWriteRequest) async throws -> DiaryEntry { fatalError("Not used") }
    func setLike(entryId: Int, liked: Bool) async throws -> LikeState { LikeState(liked: liked, likeCount: 99) }
    func tags(query: String) async throws -> [DiaryTagSuggestion] { fatalError("Not used") }
}

private final class DiaryLogFixtureDiaryRepository: DiaryRepository {
    let entry: DiaryEntry
    var requestedIds: [Int] = []
    var deleteError: Error?
    var deletedIds: [Int] = []
    func delete(id: Int) async throws {
        deletedIds.append(id)
        if let deleteError { throw deleteError }
    }

    init(entry: DiaryEntry) {
        self.entry = entry
    }

    func list(tag: String?) async throws -> [DiaryEntry] { fatalError("Not used") }

    func detail(id: Int) async throws -> DiaryEntry {
        requestedIds.append(id)
        return entry
    }

    func create(_ request: DiaryEntryWriteRequest) async throws -> DiaryEntry { fatalError("Not used") }
    func setLike(entryId: Int, liked: Bool) async throws -> LikeState { fatalError("Not used") }
    func tags(query: String) async throws -> [DiaryTagSuggestion] { fatalError("Not used") }
}

private final class DiaryLogFixtureMediaRepository: MediaRepository {
    let result: Result<MediaDetail, Error>
    var requestedRefs: [MediaRef] = []

    init(result: Result<MediaDetail, Error>) {
        self.result = result
    }

    func meta() async throws -> MetaResponse { fatalError("Not used") }
    func search(query: String, mediaType: String) async throws -> [MediaSummary] { fatalError("Not used") }

    func detail(ref: MediaRef) async throws -> MediaDetail {
        requestedRefs.append(ref)
        return try result.get()
    }

    func reviews(ref: MediaRef) async throws -> [MediaReview] { fatalError("Not used") }
    func posters(ref: MediaRef) async throws -> [PosterOption] { fatalError("Not used") }
    func savePoster(ref: MediaRef, posterURL: String) async throws -> PosterSaveResponse { fatalError("Not used") }
    func backdrops(ref: MediaRef) async throws -> [PosterOption] { fatalError("Not used") }
    func saveBackdrop(ref: MediaRef, backdropURL: String) async throws -> BackdropSaveResponse { fatalError("Not used") }
    func homePicture() async throws -> HomePictureResponse { HomePictureResponse(picture: nil, canChange: false) }
    func setHomePicture(ref _: MediaRef, backdropURL _: String) async throws -> HomePictureResponse { HomePictureResponse(picture: nil, canChange: false) }
    func logos(ref: MediaRef) async throws -> [LogoOption] { fatalError("Not used") }
    func saveLogo(ref: MediaRef, logoURL: String) async throws -> LogoSaveResponse { fatalError("Not used") }
}

private final class RecordingDiaryRepository: DiaryRepository {
    var createdRequests: [DiaryEntryWriteRequest] = []
    var tagQueries: [String] = []
    let error: Error?

    init(error: Error? = nil) {
        self.error = error
    }

    func list(tag: String?) async throws -> [DiaryEntry] { fatalError("Not used") }
    func detail(id: Int) async throws -> DiaryEntry { fatalError("Not used") }

    func create(_ request: DiaryEntryWriteRequest) async throws -> DiaryEntry {
        if let error {
            throw error
        }
        createdRequests.append(request)
        return TestFixtures.diaryEntry
    }

    func setLike(entryId: Int, liked: Bool) async throws -> LikeState { fatalError("Not used") }

    func tags(query: String) async throws -> [DiaryTagSuggestion] {
        tagQueries.append(query)
        return [DiaryTagSuggestion(name: "netflix", usageCount: 12)]
    }

    var allTagRequests: [Bool] = []

    func allTags(mine: Bool) async throws -> [DiaryTagSuggestion] {
        allTagRequests.append(mine)
        return [
            DiaryTagSuggestion(name: "netflix", usageCount: 12),
            DiaryTagSuggestion(name: "summer", usageCount: 5),
            DiaryTagSuggestion(name: "new wave", usageCount: 2),
            DiaryTagSuggestion(name: "comfort rewatch", usageCount: 1),
        ]
    }
}

private final class TaggedDiaryFixtureRepository: DiaryRepository {
    let result: Result<[DiaryEntry], Error>
    let pages: [PagedResponse<DiaryEntry>]
    var requestedTags: [String?] = []
    var requestedPages: [String?] = []

    init(result: Result<[DiaryEntry], Error>) {
        self.result = result
        self.pages = []
    }

    init(pages: [PagedResponse<DiaryEntry>]) {
        self.result = .success([])
        self.pages = pages
    }

    func list(tag: String?) async throws -> [DiaryEntry] {
        requestedTags.append(tag)
        return try result.get()
    }

    func list(filter: MediaFilterState) async throws -> [DiaryEntry] {
        guard !pages.isEmpty else {
            return try await list(tag: filter.tag)
        }

        var page: String?
        var entries: [DiaryEntry] = []
        repeat {
            let response = try await self.page(filter: filter, page: page)
            entries += response.results
            page = APIPageCursor.nextPage(from: response.next)
        } while page != nil
        return entries
    }

    func page(filter: MediaFilterState, page: String?) async throws -> PagedResponse<DiaryEntry> {
        requestedPages.append(page)
        return pages[requestedPages.count - 1]
    }

    func detail(id: Int) async throws -> DiaryEntry { fatalError("Not used") }
    func create(_ request: DiaryEntryWriteRequest) async throws -> DiaryEntry { fatalError("Not used") }
    func setLike(entryId: Int, liked: Bool) async throws -> LikeState { fatalError("Not used") }
    func tags(query: String) async throws -> [DiaryTagSuggestion] { fatalError("Not used") }
}

private final class RecordingTrackingRepository: TrackingRepository {
    var tvActions: [(source: String, mediaId: String, action: TVAction, request: TVActionRequest)] = []
    func performTVAction(source: String, mediaId: String, action: TVAction, request: TVActionRequest) async throws -> TVActionResponse {
        tvActions.append((source, mediaId, action, request))
        let episode = request.episodeNumber.flatMap { number in
            request.seasonNumber.map {
                TVEpisodeState(seasonNumber: $0, episodeNumber: number, watched: action == .tick,
                               viewingCount: action == .tick ? 1 : 0, untickViewingId: action == .tick ? 1 : nil)
            }
        }
        return TVActionResponse(tracking: nil, envelope: TVWriteEnvelope(episode: episode, changed: true))
    }
    var gameActions: [(ref: MediaRef, action: String, request: BookActionRequest)] = []
    func performGameAction(ref: MediaRef, action: String, request: BookActionRequest) async throws -> TrackingState? {
        gameActions.append((ref, action, request))
        return nil
    }
    var detailRequests: [MediaRef] = []
    var detailResponse = TestFixtures.trackingState
    var updateRequests: [(ref: MediaRef, request: TrackingWriteRequest)] = []
    var deletedRefs: [MediaRef] = []
    var consumedRefs: [(ref: MediaRef, consumedAt: Date?)] = []
    var watchedSeasons: [(source: String, mediaId: String, seasonNumber: Int)] = []
    var watchedEpisodes: [(source: String, mediaId: String, seasonNumber: Int, episodeNumber: Int, watchedAt: Date?)] = []
    var bookProgressRequests: [(source: String, mediaId: String, progressType: String, value: Decimal, notes: String)] = []
    var completedBooks: [(source: String, mediaId: String, completedAt: Date?)] = []

    func list(mediaType: String, page: String?, status: String?, query: String?) async throws -> PagedResponse<Spine.LibraryItem> { fatalError("Not used") }

    func detail(ref: MediaRef) async throws -> TrackingState {
        detailRequests.append(ref)
        return detailResponse
    }

    func update(ref: MediaRef, request: TrackingWriteRequest) async throws -> TrackingState {
        updateRequests.append((ref, request))
        return TestFixtures.trackingState
    }

    func delete(ref: MediaRef) async throws {
        deletedRefs.append(ref)
    }

    func consume(ref: MediaRef, consumedAt: Date?) async throws -> TrackingState {
        consumedRefs.append((ref, consumedAt))
        return TestFixtures.trackingState
    }

    func watchSeason(source: String, mediaId: String, seasonNumber: Int) async throws -> TrackingState {
        watchedSeasons.append((source, mediaId, seasonNumber))
        return TestFixtures.trackingState
    }

    func watchEpisode(
        source: String,
        mediaId: String,
        seasonNumber: Int,
        episodeNumber: Int,
        watchedAt: Date?
    ) async throws -> TrackingState {
        watchedEpisodes.append((source, mediaId, seasonNumber, episodeNumber, watchedAt))
        return TestFixtures.trackingState
    }

    func updateBookProgress(source: String, mediaId: String, progressType: String, value: Decimal, notes: String) async throws -> TrackingState {
        bookProgressRequests.append((source, mediaId, progressType, value, notes))
        return TestFixtures.trackingState
    }

    func completeBook(source: String, mediaId: String, completedAt: Date?) async throws -> TrackingState {
        completedBooks.append((source, mediaId, completedAt))
        return TestFixtures.trackingState
    }
}

private struct PosterFixtureRepository: MediaRepository {
    func meta() async throws -> MetaResponse { fatalError("Not used") }
    func search(query: String, mediaType: String) async throws -> [MediaSummary] { fatalError("Not used") }
    func detail(ref: MediaRef) async throws -> MediaDetail { fatalError("Not used") }
    func reviews(ref: MediaRef) async throws -> [MediaReview] { fatalError("Not used") }

    func posters(ref: MediaRef) async throws -> [PosterOption] {
        [
            PosterOption(
                url: "https://example.com/fr.jpg",
                thumbnailUrl: nil,
                width: 1000,
                height: 1500,
                aspectRatio: 0.667,
                voteAverage: 7,
                voteCount: 5,
                language: "fr",
                isOriginal: false,
                isSelected: false
            ),
            PosterOption(
                url: "https://example.com/en.jpg",
                thumbnailUrl: nil,
                width: 1000,
                height: 1500,
                aspectRatio: 0.667,
                voteAverage: 8,
                voteCount: 10,
                language: "en",
                isOriginal: false,
                isSelected: true
            ),
            PosterOption(
                url: "https://example.com/no-language.jpg",
                thumbnailUrl: nil,
                width: 1000,
                height: 1500,
                aspectRatio: 0.667,
                voteAverage: 6,
                voteCount: 4,
                language: nil,
                isOriginal: true,
                isSelected: false
            ),
        ]
    }

    func savePoster(ref: MediaRef, posterURL: String) async throws -> PosterSaveResponse {
        PosterSaveResponse(posterUrl: posterURL, customPosterUrl: posterURL, posterAccentColor: "#123456")
    }

    func backdrops(ref: MediaRef) async throws -> [PosterOption] {
        [
            PosterOption(
                url: "https://example.com/backdrop-en.jpg",
                thumbnailUrl: nil,
                width: 1920,
                height: 1080,
                aspectRatio: 1.778,
                voteAverage: 8,
                voteCount: 10,
                language: "en",
                isOriginal: false,
                isSelected: false
            ),
            PosterOption(
                url: "https://example.com/backdrop-fr.jpg",
                thumbnailUrl: nil,
                width: 1920,
                height: 1080,
                aspectRatio: 1.778,
                voteAverage: 7,
                voteCount: 5,
                language: "fr",
                isOriginal: false,
                isSelected: true
            ),
            PosterOption(
                url: "https://example.com/backdrop-no-language.jpg",
                thumbnailUrl: nil,
                width: 1920,
                height: 1080,
                aspectRatio: 1.778,
                voteAverage: 6,
                voteCount: 4,
                language: nil,
                isOriginal: true,
                isSelected: false
            ),
        ]
    }

    func saveBackdrop(ref: MediaRef, backdropURL: String) async throws -> BackdropSaveResponse {
        BackdropSaveResponse(backdropUrl: backdropURL, customBackdropUrl: backdropURL)
    }

    func homePicture() async throws -> HomePictureResponse { HomePictureResponse(picture: nil, canChange: false) }
    func setHomePicture(ref _: MediaRef, backdropURL _: String) async throws -> HomePictureResponse { HomePictureResponse(picture: nil, canChange: false) }

    func logos(ref: MediaRef) async throws -> [LogoOption] {
        [
            LogoOption(
                url: "https://example.com/logo-fr.png",
                thumbnailUrl: nil,
                width: 500,
                height: 180,
                aspectRatio: 2.778,
                voteAverage: 7,
                voteCount: 5,
                language: "fr",
                style: nil,
                isOriginal: false,
                isSelected: false
            ),
            LogoOption(
                url: "https://example.com/logo-en.png",
                thumbnailUrl: nil,
                width: 500,
                height: 150,
                aspectRatio: 3.333,
                voteAverage: 8,
                voteCount: 10,
                language: "en",
                style: "official",
                isOriginal: true,
                isSelected: true
            ),
            LogoOption(
                url: "https://example.com/logo-neutral.png",
                thumbnailUrl: nil,
                width: 0,
                height: 0,
                aspectRatio: nil,
                voteAverage: 0,
                voteCount: 0,
                language: nil,
                style: "white",
                isOriginal: false,
                isSelected: false
            ),
        ]
    }

    func saveLogo(ref: MediaRef, logoURL: String) async throws -> LogoSaveResponse {
        LogoSaveResponse(
            logoUrl: logoURL,
            customLogoUrl: logoURL,
            logoWidth: 500,
            logoHeight: 150,
            logoAspectRatio: 3.333
        )
    }
}

private enum TestFixtures {
    static let movieDetail: MediaDetail = try! JSONDecoder.api.decode(
        MediaDetail.self,
        from: richMediaDetailJSON.data(using: .utf8)!
    )

    static let tvDetail: MediaDetail = try! JSONDecoder.api.decode(
        MediaDetail.self,
        from: tvDetailJSON.data(using: .utf8)!
    )

    static let episodeDetail = MediaDetail(
        ref: MediaRef(
            itemId: 912,
            source: "tmdb",
            mediaType: "episode",
            mediaId: "1399",
            seasonNumber: 3,
            episodeNumber: 2
        ),
        title: "Dark Wings, Dark Words",
        subtitle: "Game of Thrones",
        releaseDate: "2013-04-07",
        userState: UserMediaState(isTracked: false),
        backdropUrl: "https://example.com/episode.jpg"
    )

    static let trackingState = TrackingState(
        trackingId: 1,
        status: "In progress",
        rating: nil,
        progress: nil,
        repeats: nil,
        startDate: nil,
        endDate: nil,
        notes: nil,
        updatedAt: nil
    )

    static func customListSummaryJSON(id: Int, name: String) -> String {
        """
        {
          "id": \(id),
          "name": "\(name)",
          "slug": "\(name.lowercased())",
          "description": "",
          "visibility": "private",
          "is_ranked": false,
          "owner": { "id": 1, "username": "mobile", "display_name": "Mobile", "avatar_url": null },
          "image_url": null,
          "preview_items": [],
          "items_count": 0,
          "updated_at": null,
          "like_count": 0
        }
        """
    }

    static func customListDetailJSON(id: Int, name: String) -> String {
        """
        {
          "id": \(id),
          "name": "\(name)",
          "slug": "\(name.lowercased())",
          "description": "",
          "visibility": "private",
          "is_ranked": true,
          "owner": { "id": 1, "username": "mobile", "display_name": "Mobile", "avatar_url": null },
          "image_url": null,
          "items_count": 0,
          "updated_at": null,
          "like_count": 0,
          "items": []
        }
        """
    }

    static let diaryEntry: DiaryEntry = try! JSONDecoder.api.decode(
        DiaryEntry.self,
        from: """
        {
          "id": 1,
          "user": { "id": 1, "username": "mobile", "display_name": "Mobile", "avatar_url": null },
          "media": {
            "ref": { "item_id": 101, "source": "tmdb", "media_type": "movie", "media_id": "550", "season_number": null, "episode_number": null },
            "title": "Liquid Form",
            "image_url": null
          },
          "consumed_at": "2026-06-20T12:00:00Z",
          "rating": "9.0",
          "review_title": "",
          "review": "",
          "contains_spoilers": false,
          "liked": false,
          "is_rewatch": false,
          "tags": [],
          "visibility": "public",
          "like_count": 0,
          "viewer_has_liked": false,
          "created_at": "2026-06-20T12:00:00Z",
          "updated_at": "2026-06-20T12:00:00Z"
        }
        """.data(using: .utf8)!
    )

    static func diaryEntryJSON(
        id: Int,
        mediaId: String,
        title: String,
        tags: [String],
        source: String = "tmdb",
        mediaType: String = "movie"
    ) -> String {
        let encodedTags = tags
            .map { #""\#($0)""# }
            .joined(separator: ",")
        return """
        {
          "id": \(id),
          "user": { "id": 1, "username": "mobile", "display_name": "Mobile", "avatar_url": null },
          "media": {
            "ref": { "item_id": \(100 + id), "source": "\(source)", "media_type": "\(mediaType)", "media_id": "\(mediaId)", "season_number": null, "episode_number": null },
            "title": "\(title)",
            "image_url": null,
            "poster_url": null,
            "poster_orientation": "\(mediaType == "music" ? "square" : "portrait")"
          },
          "consumed_at": "2026-06-20T12:00:00Z",
          "rating": "9.0",
          "review_title": "",
          "review": "",
          "contains_spoilers": false,
          "liked": false,
          "is_rewatch": false,
          "tags": [\(encodedTags)],
          "visibility": "public",
          "like_count": 0,
          "viewer_has_liked": false,
          "created_at": "2026-06-20T12:00:00Z",
          "updated_at": "2026-06-20T12:00:00Z"
        }
        """
    }

    static func mediaSummaryJSON(mediaId: String, source: String = "tmdb", mediaType: String = "movie", title: String) -> String {
        """
        {
          "ref": { "item_id": null, "source": "\(source)", "media_type": "\(mediaType)", "media_id": "\(mediaId)", "season_number": null, "episode_number": null },
          "title": "\(title)",
          "subtitle": null,
          "overview": null,
          "image_url": "https://example.com/\(mediaId).jpg",
          "poster_url": "https://example.com/\(mediaId).jpg",
          "custom_poster_url": null,
          "backdrop_url": null,
          "poster_orientation": "portrait",
          "poster_aspect_ratio": null,
          "poster_width": null,
          "poster_height": null,
          "poster_accent_color": null,
          "logo_url": null,
          "logo_width": null,
          "logo_height": null,
          "logo_aspect_ratio": null,
          "release_date": null,
          "default_source": "\(source)",
          "user_state": { "is_tracked": false, "status": null, "rating": null, "in_lists": [], "has_liked": true }
        }
        """
    }

    static func logDetail(mediaType: String) -> MediaDetail {
        try! JSONDecoder.api.decode(
            MediaDetail.self,
            from: """
            {
              "ref": { "item_id": 201, "source": "manual", "media_type": "\(mediaType)", "media_id": "log-\(mediaType)", "season_number": null, "episode_number": null },
              "title": "Log Fixture",
              "subtitle": null,
              "overview": null,
              "image_url": null,
              "poster_accent_color": null,
              "release_date": null,
              "default_source": "manual",
              "user_state": null,
              "backdrop_url": null,
              "details": {
                "number_of_pages": 300,
                "number_of_chapters": 40,
                "issues_count": 12
              },
              "related": {},
              "providers": null,
              "community": null,
              "external_ratings": null,
              "reviews": null,
              "cast": null,
              "crew": null,
              "related_sections": null,
              "episodes": null,
              "seasons": null,
              "custom_poster_url": null
            }
            """.data(using: .utf8)!
        )
    }

    static let richMediaDetailJSON = """
    {
      "ref": { "item_id": 101, "source": "tmdb", "media_type": "movie", "media_id": "550", "season_number": null, "episode_number": null },
      "title": "Liquid Form",
      "subtitle": "The Alchemist",
      "overview": "A hypnotic fever dream about identity, reinvention, and the strange rituals people build around survival.",
      "image_url": "https://image.tmdb.org/t/p/w500/pB8BM7pdSp6B6Ih7QZ4DrQ3PmJK.jpg",
      "poster_accent_color": "#19A7CE",
      "release_date": "2026-06-19",
      "default_source": "tmdb",
      "user_state": { "is_tracked": true, "tracking_id": 42, "status": "Completed", "rating": "9.2", "diary_count": 2, "diary_rating": "10.0", "diary_consumed_at": "2026-06-20T12:00:00Z", "in_lists": [1, 4] },
      "backdrop_url": "https://image.tmdb.org/t/p/original/rr7E0NoGKxvbkb89eR1GwfoYjpA.jpg",
      "details": {
        "director": "The Alchemist",
        "director_id": "c1",
        "directors": [
          { "id": "c1", "name": "The Alchemist" },
          { "id": "c2", "name": "Mica Levi" },
          { "id": "c3", "name": "Jordan Peele" }
        ],
        "runtime": "2h 7m",
        "rating": "R",
        "release_date": "2026-06-19",
        "studios": ["A24", "Spine Pictures"],
        "country": "United States",
        "languages": ["English", "Japanese"],
        "genres": ["Drama", "Science Fiction", "Thriller"]
      },
      "related": {},
      "providers": {
        "US": {
          "flatrate": [
            { "provider_name": "Max", "logo_path": "/max.png" },
            { "provider_name": "Hulu", "logo_path": "/hulu.png" }
          ]
        }
      },
      "community": { "average_rating": "8.6", "rating_count": 1234, "diary_count": 318, "review_count": 86, "liked_count": 907, "rating_distribution": [{ "rating": "10.0", "count": 1 }] },
      "external_ratings": [
        { "source": "Spine", "value": "8.6", "vote_count": 1234, "max_value": "10" },
        { "source": "IMDb", "value": "7.9", "vote_count": 84231, "max_value": "10" },
        { "source": "Letterboxd", "value": "4.1", "vote_count": 12044, "max_value": "5" },
        { "source": "Rotten Tomatoes", "value": "92%", "vote_count": 214, "max_value": "100%" }
      ],
      "reviews": null,
      "cast": [
        { "id": "p1", "name": "Rina Sawayama", "role": null, "character": "Mika", "image_url": null },
        { "id": "p2", "name": "Steven Yeun", "role": null, "character": "Elias", "image_url": null },
        { "id": "p3", "name": "Kiko Mizuhara", "role": null, "character": "Dr. Sato", "image_url": null }
      ],
      "crew": [
        { "id": "c1", "name": "The Alchemist", "role": "Director", "character": null, "image_url": null },
        { "id": "c2", "name": "Mica Levi", "role": "Composer", "character": null, "image_url": null }
      ],
      "related_sections": [
        {
          "id": "recommendations",
          "title": "You might also like",
          "items": [
            { "ref": { "item_id": null, "source": "tmdb", "media_type": "movie", "media_id": "680", "season_number": null, "episode_number": null }, "title": "Pulp Fiction", "subtitle": "1994", "overview": null, "image_url": "https://image.tmdb.org/t/p/w500/d5iIlFn5s0ImszYzBPb8JPIfbXD.jpg", "poster_accent_color": null, "release_date": "1994-10-14", "default_source": "tmdb", "user_state": null },
            { "ref": { "item_id": null, "source": "tmdb", "media_type": "movie", "media_id": "603", "season_number": null, "episode_number": null }, "title": "The Matrix", "subtitle": "1999", "overview": null, "image_url": "https://image.tmdb.org/t/p/w500/f89U3ADr1oiB1s9GkdPOEpXUk5H.jpg", "poster_accent_color": null, "release_date": "1999-03-31", "default_source": "tmdb", "user_state": null }
          ]
        }
      ],
      "episodes": null,
      "seasons": null,
      "custom_poster_url": null,
      "custom_backdrop_url": "https://example.com/custom-backdrop.jpg"
    }
    """

    static let tvDetailJSON = """
    {
      "ref": { "item_id": 303, "source": "tmdb", "media_type": "tv", "media_id": "1399", "season_number": null, "episode_number": null },
      "title": "The Archive",
      "subtitle": "2024",
      "overview": "A serialized mystery about memory, media, and the things people choose to preserve.",
      "image_url": "https://image.tmdb.org/t/p/w500/1XS1oqL89opfnbLl8WnZY1O1uJx.jpg",
      "poster_accent_color": "#487A8F",
      "release_date": "2024-01-14",
      "default_source": "tmdb",
      "user_state": null,
      "backdrop_url": "https://image.tmdb.org/t/p/original/9xxLWtnFxkpJ2h1uthpvCRK6vta.jpg",
      "details": {
        "creator": "Lena Okafor",
        "creator_id": "creator-1",
        "creators": [
          { "id": "creator-1", "name": "Lena Okafor" },
          { "id": "creator-2", "name": "Ravi Shah" },
          { "id": "creator-3", "name": "Mina Park" },
          { "id": "creator-4", "name": "Noah King" },
          { "id": "creator-5", "name": "Ana Torres" }
        ],
        "format": "TV",
        "first_air_date": "2024-01-14",
        "last_air_date": "2025-03-02",
        "status": "Ended",
        "seasons": 2,
        "episodes": 16,
        "runtime": "48m",
        "rating": "TV-MA",
        "studios": ["Spine Studios"],
        "genres": ["Mystery", "Drama", "Science Fiction"]
      },
      "related": {},
      "providers": null,
      "community": {
        "average_rating": "8.4",
        "rating_count": 812,
        "diary_count": 220,
        "review_count": 31,
        "liked_count": 405,
        "rating_distribution": [
          { "rating": "7.0", "count": 20 },
          { "rating": "8.0", "count": 90 },
          { "rating": "9.0", "count": 140 }
        ]
      },
      "external_ratings": [
        { "source": "TMDB", "value": "8.2", "vote_count": 812, "max_value": "10" },
        { "source": "IMDb", "value": "8.6", "vote_count": 43321, "max_value": "10" }
      ],
      "reviews": null,
      "cast": [
        { "id": "tv1", "name": "Michaela Coel", "role": null, "character": "Ada Vale", "image_url": null },
        { "id": "tv2", "name": "Rahul Kohli", "role": null, "character": "Jon Bell", "image_url": null }
      ],
      "crew": [
        { "id": "tv3", "name": "Lena Okafor", "role": "Creator", "character": null, "image_url": null }
      ],
      "related_sections": [],
      "episodes": [],
      "seasons": [
        { "season_number": 1, "title": "Season 1", "episode_count": 8, "image_url": "https://image.tmdb.org/t/p/w500/1XS1oqL89opfnbLl8WnZY1O1uJx.jpg", "release_date": "2024-01-14" },
        { "season_number": 2, "title": "Season 2", "episode_count": 8, "image_url": "https://image.tmdb.org/t/p/w500/1XS1oqL89opfnbLl8WnZY1O1uJx.jpg", "release_date": "2025-01-05" }
      ],
      "custom_poster_url": null
    }
    """

    static let seasonDetailJSON = """
    {
      "ref": { "item_id": 304, "source": "tmdb", "media_type": "season", "media_id": "1399", "season_number": 1, "episode_number": null },
      "title": "The Archive",
      "subtitle": "Season 1",
      "overview": "Ada follows a broken index into a city where every missing thing has been carefully catalogued.",
      "image_url": "https://image.tmdb.org/t/p/w500/1XS1oqL89opfnbLl8WnZY1O1uJx.jpg",
      "poster_accent_color": "#487A8F",
      "release_date": "2024-01-14",
      "default_source": "tmdb",
      "user_state": null,
      "backdrop_url": "https://image.tmdb.org/t/p/original/9xxLWtnFxkpJ2h1uthpvCRK6vta.jpg",
      "details": {
        "format": "Season",
        "first_air_date": "2024-01-14",
        "episodes": 8,
        "runtime": "48m",
        "genres": ["Mystery", "Drama"]
      },
      "related": {},
      "providers": null,
      "community": { "average_rating": "8.5", "rating_count": 401, "diary_count": 120, "review_count": 14, "liked_count": 155, "rating_distribution": [] },
      "external_ratings": [
        { "source": "IMDb", "value": "8.4", "vote_count": 12000, "max_value": "10" }
      ],
      "reviews": null,
      "cast": [],
      "crew": [],
      "related_sections": [],
      "episodes": [
        { "episode_number": 1, "title": "Intake", "overview": "Ada finds the first card.", "air_date": "2024-01-14", "runtime": "49m", "image_url": null, "rating": "8.2" },
        { "episode_number": 2, "title": "Cross Reference", "overview": "A second shelf opens.", "air_date": "2024-01-21", "runtime": "47m", "image_url": null, "rating": "8.5" },
        { "episode_number": 3, "title": "Missing Holdings", "overview": "Jon rewrites the map.", "air_date": "2024-01-28", "runtime": "51m", "image_url": null, "rating": "8.7" }
      ],
      "seasons": [],
      "custom_poster_url": null
    }
    """

    static let animeDetailJSON = """
    {
      "ref": { "item_id": 404, "source": "mal", "media_type": "anime", "media_id": "1", "season_number": null, "episode_number": null },
      "title": "Shingeki no Kyojin",
      "display_title": "Attack on Titan",
      "subtitle": "2013",
      "overview": "Humanity shelters behind walls while giants roam outside.",
      "image_url": "https://cdn.myanimelist.net/images/anime/4/19644.jpg",
      "poster_accent_color": "#6B5D4B",
      "release_date": "2013-04-07",
      "default_source": "mal",
      "user_state": null,
      "backdrop_url": "https://img.example/banner.jpg",
      "details": {
        "format": "TV",
        "start_date": "2013-04-07",
        "end_date": "2013-09-29",
        "status": "Finished Airing",
        "episodes": 26,
        "runtime": "24m",
        "studios": ["Sunrise", "Bones"],
        "company_credits": [
          { "id": "14", "source": "mal", "name": "Sunrise", "roles": ["Studio"] },
          { "id": "4", "source": "mal", "name": "Bones", "roles": ["Studio"] }
        ],
        "season": "Spring 2013",
        "broadcast": "Saturdays at 01:00",
        "source": "Original",
        "genres": ["Action", "Award Winning", "Sci-Fi"]
      },
      "related": {},
      "providers": null,
      "community": { "average_rating": "9.0", "rating_count": 1800, "diary_count": 721, "review_count": 84, "liked_count": 1133, "rating_distribution": [] },
      "external_ratings": [
        { "source": "MAL", "value": "8.75", "vote_count": 1000000, "max_value": "10", "url": "https://myanimelist.net/anime/1" },
        { "source": "AniList", "value": "84", "vote_count": 900000, "max_value": "100%", "url": "https://anilist.co/anime/16498" }
      ],
      "reviews": null,
      "cast": [
        { "id": "110665", "name": "Yuki Kaji", "person_source": "anilist", "role": null, "character": "Eren Yeager", "image_url": "https://img.example/kaji.jpg" }
      ],
      "characters": [
        { "id": "character:1", "name": "Eren Yeager", "role": "Main", "character": null, "image_url": "https://img.example/eren.jpg" }
      ],
      "crew": [],
      "related_sections": [
        {
          "id": "relations",
          "title": "Relations",
          "items": [
            { "ref": { "item_id": null, "source": "mal", "media_type": "anime", "media_id": "5", "season_number": null, "episode_number": null }, "title": "Shingeki no Kyojin: The Final Season", "display_title": "Attack on Titan: The Final Season", "relation": "Sequel", "subtitle": "2020", "overview": null, "image_url": "https://cdn.myanimelist.net/images/anime/1439/93480.jpg", "poster_accent_color": null, "release_date": "2020-12-07", "default_source": "mal", "user_state": null }
          ]
        },
        {
          "id": "recommendations",
          "title": "Recommendations",
          "items": [
            { "ref": { "item_id": null, "source": "mal", "media_type": "anime", "media_id": "205", "season_number": null, "episode_number": null }, "title": "Samurai Champloo", "subtitle": "2004", "overview": null, "image_url": "https://cdn.myanimelist.net/images/anime/11/29134.jpg", "poster_accent_color": null, "release_date": "2004-05-20", "default_source": "mal", "user_state": null }
          ]
        }
      ],
      "episodes": [],
      "seasons": [],
      "custom_poster_url": null
    }
    """

    static let reviewsJSON = """
    {
      "count": 2,
      "next": null,
      "previous": null,
      "results": [
        {
          "id": 701,
          "user": { "id": 7, "username": "mika", "display_name": "Mika", "avatar_url": null },
          "rating": "9.0",
          "review_title": "A pulse under glass",
          "review": "Cold surface, hot center. Every frame feels deliberate without turning into homework.",
          "contains_spoilers": false,
          "like_count": 42,
          "viewer_has_liked": false,
          "consumed_at": "2026-06-19T20:30:00Z",
          "created_at": "2026-06-20T02:11:00Z"
        },
        {
          "id": 702,
          "user": { "id": 8, "username": "noor", "display_name": "Noor", "avatar_url": null },
          "rating": "8.5",
          "review_title": "Spoiler thoughts",
          "review": "The final reversal makes the whole first act snap into focus.",
          "contains_spoilers": true,
          "like_count": 18,
          "viewer_has_liked": true,
          "consumed_at": "2026-06-18T21:00:00Z",
          "created_at": "2026-06-19T08:10:00Z"
        }
      ]
    }
    """
}

import SwiftUI
import UniformTypeIdentifiers

/// A service Spine imports from, with the words and files its page uses.
enum ImportSourceKind: String, CaseIterable, Identifiable, Hashable {
    case letterboxd
    case myAnimeList = "mal_export"
    case storygraph
    case goodreads
    case margins

    var id: String { rawValue }

    /// The key the server uses for it (`imports/<key>/`).
    var key: String { rawValue }

    var name: String {
        switch self {
        case .letterboxd: "Letterboxd"
        case .myAnimeList: "MyAnimeList"
        case .storygraph: "StoryGraph"
        case .goodreads: "Goodreads"
        case .margins: "Margins"
        }
    }

    var headline: String {
        switch self {
        case .letterboxd: "Bring your film life with you."
        case .myAnimeList: "Bring your anime and manga."
        case .storygraph: "Bring your reading story."
        case .goodreads: "Bring your bookshelf."
        case .margins: "Bring your reading life."
        }
    }

    /// What an import brings in.
    var brings: String {
        switch self {
        case .letterboxd:
            "Films, diary entries with their dates, reviews, ratings, likes, watchlist and lists (lists come in private)."
        case .myAnimeList:
            "Anime or manga with status, score, progress, rewatches, and one diary entry per finish date."
        case .storygraph:
            "Books with status, every date read as a diary entry, ratings, reviews and tags."
        case .goodreads:
            "Books with shelves, the date read as a diary entry, ratings and reviews; your own shelves become statuses you choose."
        case .margins:
            "Books, each finished read as a diary entry, ratings and reviews."
        }
    }

    /// How to get the file.
    var how: String {
        switch self {
        case .letterboxd:
            "Sign in to Letterboxd and we'll get your data for you. Or export it from Letterboxd settings and upload the ZIP file here."
        case .myAnimeList:
            "Sign in on myanimelist.net and open Export from your profile menu. Choose Anime List or Manga List, tap Export, and download the .xml.gz file, then upload it here. An unzipped .xml file works too."
        case .storygraph:
            "Export your library from StoryGraph, then upload the CSV file here."
        case .goodreads:
            "Export your library from Goodreads, then upload the CSV file here."
        case .margins:
            "Export your reading from Margins, then upload the CSV file here."
        }
    }

    var linkTitle: String {
        switch self {
        case .letterboxd: "Open Letterboxd Data Settings"
        case .myAnimeList: "Open MyAnimeList Export"
        case .storygraph: "Open StoryGraph"
        case .goodreads: "Open Goodreads Import/Export"
        case .margins: "Open Margins"
        }
    }

    var linkURL: URL {
        switch self {
        case .letterboxd: URL(string: "https://letterboxd.com/settings/data/")!
        case .myAnimeList: URL(string: "https://myanimelist.net/panel.php?go=export")!
        case .storygraph: URL(string: "https://app.thestorygraph.com/")!
        case .goodreads: URL(string: "https://www.goodreads.com/review/import")!
        case .margins: URL(string: "https://apps.apple.com/app/id6737528718")!
        }
    }

    /// Under the mode bar while "Add new only" is chosen.
    var addNewWords: String {
        switch self {
        case .letterboxd: "Import movies, diary entries, lists, and likes that aren't already in Spine."
        case .myAnimeList: "Import anime, manga, and dated diary entries that aren't already in Spine."
        case .storygraph, .goodreads: "Import books and dated diary entries that aren't already in Spine."
        case .margins:
            "Import books, reads, ratings, and reviews that aren't already in Spine. Books you already have stay as they are."
        }
    }

    /// Under the mode bar while "Replace" is chosen: what it really removes.
    var replaceWords: String {
        switch self {
        case .letterboxd:
            "Removes only what earlier Letterboxd imports brought in (their logs and their lists), then imports the file. Refuses if fewer than half the films can be found."
        case .myAnimeList:
            "Replaces only the titles in this file. One file is one list: anime and manga are two imports."
        case .storygraph, .goodreads:
            "Removes ALL your books and book diary entries, from every source and the ones you logged by hand, then imports the file."
        case .margins:
            "Replaces only the books in this file."
        }
    }

    /// The question Replace asks before anything is chosen.
    var replaceConfirmation: String {
        switch self {
        case .letterboxd:
            "This removes the logs and lists earlier Letterboxd imports brought in before importing. This can't be undone."
        case .myAnimeList:
            "This replaces your existing tracking and diary entries for the anime and manga in this file before importing. This can't be undone."
        case .storygraph, .goodreads:
            "This replaces existing book tracking and book diary entries before importing. This can't be undone."
        case .margins:
            "This replaces Spine's reads, logs, and ratings for the books in this file before importing. This can't be undone."
        }
    }

    /// The file's kind, as its upload button says it.
    var fileWord: String {
        switch self {
        case .letterboxd: "ZIP"
        case .myAnimeList: "XML"
        case .storygraph, .goodreads, .margins: "CSV"
        }
    }

    var fileTypes: [UTType] {
        switch self {
        case .letterboxd:
            return [.zip]
        case .myAnimeList:
            var types: [UTType] = [.xml, .gzip]
            for fileExtension in ["xml", "gz", "gzip"] {
                if let type = UTType(filenameExtension: fileExtension), !types.contains(type) {
                    types.append(type)
                }
            }
            return types
        case .storygraph, .goodreads, .margins:
            return [.commaSeparatedText, UTType(filenameExtension: "csv")!]
        }
    }

    /// Letterboxd can fetch the file itself once they've signed in.
    var fetchesData: Bool { self == .letterboxd }

    /// What a found title is called: "657 films", "1 book".
    func noun(_ count: Int) -> String {
        switch self {
        case .letterboxd: count == 1 ? "film" : "films"
        case .myAnimeList: count == 1 ? "title" : "titles"
        case .storygraph, .goodreads, .margins: count == 1 ? "book" : "books"
        }
    }

    /// The picker title for a title the import couldn't find.
    var chooseTitle: String {
        switch self {
        case .letterboxd: "Choose Film"
        case .myAnimeList: "Choose Title"
        case .storygraph, .goodreads, .margins: "Choose Book"
        }
    }

    /// The Done screen's numbers, in order, by what this source counts.
    var countKinds: [ImportCountKind] {
        switch self {
        case .letterboxd: [.diary, .ratings, .reviews, .likes, .watchlist, .listItems, .lists]
        case .myAnimeList: [.diary, .ratings]
        case .storygraph, .goodreads, .margins: [.diary, .ratings, .reviews]
        }
    }

    /// Under the counts when the import found every title: "Every film was found."
    var everyFoundWords: String { "Every \(noun(1)) was found." }

    /// Posted when titles come in, so Home, Library, Diary and Profile reload.
    var didImportNotification: Notification.Name {
        switch self {
        case .letterboxd: .letterboxdImportDidSucceed
        case .myAnimeList: .myAnimeListImportDidSucceed
        case .storygraph: .storygraphImportDidSucceed
        case .goodreads: .goodreadsImportDidSucceed
        case .margins: .marginsImportDidSucceed
        }
    }
}

enum ImportCountKind: CaseIterable {
    case diary, ratings, reviews, likes, watchlist, listItems, lists

    func value(in counts: ImportCounts) -> Int {
        switch self {
        case .diary: counts.diary ?? 0
        case .ratings: counts.ratings ?? 0
        case .reviews: counts.reviews ?? 0
        case .likes: counts.likes ?? 0
        case .watchlist: counts.watchlist ?? 0
        case .listItems: counts.listItems ?? 0
        case .lists: counts.lists ?? 0
        }
    }

    func label(_ count: Int) -> String {
        switch self {
        case .diary: count == 1 ? "diary entry" : "diary entries"
        case .ratings: count == 1 ? "rating" : "ratings"
        case .reviews: count == 1 ? "review" : "reviews"
        case .likes: count == 1 ? "like" : "likes"
        case .watchlist: count == 1 ? "watchlist item" : "watchlist items"
        case .listItems: count == 1 ? "list item" : "list items"
        case .lists: count == 1 ? "list" : "lists"
        }
    }

    /// "1 diary entry, 1 rating": what's waiting on a title the import couldn't find.
    static func carriedLine(_ counts: ImportCounts) -> String {
        allCases.compactMap { kind in
            let value = kind.value(in: counts)
            return value > 0 ? "\(value) \(kind.label(value))" : nil
        }
        .joined(separator: ", ")
    }
}

/// Where an import stands, the same for every source.
enum ImportJobState: Equatable {
    case idle
    case uploading(progress: Double)
    /// Goodreads only: its own shelves are waiting to be told what they are.
    case sortingShelves
    case processing(taskId: String, startedAt: Date)
    case succeeded(message: String)
    case failed(message: String)

    var isBusy: Bool {
        switch self {
        case .uploading, .sortingShelves, .processing: true
        case .idle, .succeeded, .failed: false
        }
    }
}

/// The five import coordinators, seen the same way by the import screens.
@MainActor
protocol ImportJob: AnyObject {
    var jobState: ImportJobState { get }
    var run: ImportRun? { get }
    var lastFileName: String? { get }
    func startImport(fileURL: URL, mode: ImportMode)
    func retryLastImport()
    func clearFinishedJob()
    func failBeforeUpload(message: String)
}

extension LetterboxdImportCoordinator: ImportJob {
    var jobState: ImportJobState {
        switch phase {
        case .idle: .idle
        case let .uploading(_, progress): .uploading(progress: progress)
        case let .processing(taskId, _, startedAt): .processing(taskId: taskId, startedAt: startedAt)
        case let .succeeded(message): .succeeded(message: message)
        case let .failed(message): .failed(message: message)
        }
    }

    func failBeforeUpload(message: String) { phase = .failed(message: message) }
}

extension MyAnimeListImportCoordinator: ImportJob {
    var jobState: ImportJobState {
        switch phase {
        case .idle: .idle
        case let .uploading(_, progress): .uploading(progress: progress)
        case let .processing(taskId, _, startedAt): .processing(taskId: taskId, startedAt: startedAt)
        case let .succeeded(message): .succeeded(message: message)
        case let .failed(message): .failed(message: message)
        }
    }

    func failBeforeUpload(message: String) { phase = .failed(message: message) }
}

extension StoryGraphImportCoordinator: ImportJob {
    var jobState: ImportJobState {
        switch phase {
        case .idle: .idle
        case let .uploading(_, progress): .uploading(progress: progress)
        case let .processing(taskId, _, startedAt): .processing(taskId: taskId, startedAt: startedAt)
        case let .succeeded(message): .succeeded(message: message)
        case let .failed(message): .failed(message: message)
        }
    }

    func failBeforeUpload(message: String) { phase = .failed(message: message) }
}

extension GoodreadsImportCoordinator: ImportJob {
    var jobState: ImportJobState {
        switch phase {
        case .idle: .idle
        case let .uploading(_, progress): .uploading(progress: progress)
        case .sortingShelves: .sortingShelves
        case let .processing(taskId, _, startedAt): .processing(taskId: taskId, startedAt: startedAt)
        case let .succeeded(message): .succeeded(message: message)
        case let .failed(message): .failed(message: message)
        }
    }

    func failBeforeUpload(message: String) { phase = .failed(message: message) }
}

extension MarginsImportCoordinator: ImportJob {
    var jobState: ImportJobState {
        switch phase {
        case .idle: .idle
        case let .uploading(_, progress): .uploading(progress: progress)
        case let .processing(taskId, _, startedAt): .processing(taskId: taskId, startedAt: startedAt)
        case let .succeeded(message): .succeeded(message: message)
        case let .failed(message): .failed(message: message)
        }
    }

    func failBeforeUpload(message: String) { phase = .failed(message: message) }
}

/// The five coordinators the app keeps, one per source.
struct ImportJobs {
    let letterboxd: LetterboxdImportCoordinator
    let myAnimeList: MyAnimeListImportCoordinator
    let storygraph: StoryGraphImportCoordinator
    let goodreads: GoodreadsImportCoordinator
    let margins: MarginsImportCoordinator

    func job(for source: ImportSourceKind) -> any ImportJob {
        switch source {
        case .letterboxd: letterboxd
        case .myAnimeList: myAnimeList
        case .storygraph: storygraph
        case .goodreads: goodreads
        case .margins: margins
        }
    }
}

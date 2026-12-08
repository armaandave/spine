import Foundation

/// One import of a file as the server keeps it: how far it has got while it runs, and what came in once it's done.
nonisolated struct ImportRun: Decodable, Equatable, Hashable, Identifiable {
    let id: Int
    let source: String
    let mode: String
    let status: String
    let createdAt: String
    var finishedAt: String? = nil
    /// Whole minutes it took, once it has finished.
    var minutes: Int? = nil
    /// Titles in the file, once the server has read it.
    var total: Int? = nil
    /// Titles found so far; once finished, the titles that came in (and any put on a title since).
    var matched: Int = 0
    /// Titles the import couldn't find that are still waiting for one. Always 0 while it runs.
    var toCheck: Int = 0
    var counts: ImportCounts = ImportCounts()
    /// Posters of the titles found, in the order they were found (newest last).
    var posters: [String] = []
    var message: String? = nil
    /// The Done screen's extras: only the run on its own carries them.
    var unmatched: [ImportUnmatched]? = nil
    var notes: [String]? = nil

    var isRunning: Bool { status == "queued" || status == "running" }
    var hasSucceeded: Bool { status == "succeeded" }
    var hasFailed: Bool { status == "failed" }

    var createdDate: Date? { ImportDates.date(from: createdAt) }
    var finishedDate: Date? { finishedAt.flatMap(ImportDates.date(from:)) }

    var posterURLs: [URL] { posters.compactMap(URL.init(string:)) }
}

/// What an import brought in (or what's waiting on a title it couldn't find), by kind. The server sends only the kinds
/// its importer counts, so every kind is optional.
nonisolated struct ImportCounts: Decodable, Equatable, Hashable {
    var diary: Int? = nil
    var reviews: Int? = nil
    var ratings: Int? = nil
    var likes: Int? = nil
    var watchlist: Int? = nil
    var listItems: Int? = nil
    var lists: Int? = nil
    var movie: Int? = nil
    var book: Int? = nil
    var anime: Int? = nil
    var manga: Int? = nil
}

/// A title the import couldn't find, kept with everything the file had on it until its owner picks the title.
nonisolated struct ImportUnmatched: Decodable, Equatable, Hashable, Identifiable {
    let id: Int
    let title: String
    var year: Int? = nil
    var author: String? = nil
    let mediaType: String
    var carries: ImportCounts = ImportCounts()
    var canResolve: Bool = false
    /// The title it was put on.
    var resolved: MediaSummary? = nil
}

/// A source on the Imports page: its newest import, and what imports from before runs were kept brought in.
nonisolated struct ImportSourceSummary: Decodable, Equatable {
    let source: String
    var lastRun: ImportRun? = nil
    var earlier: ImportEarlier? = nil
}

nonisolated struct ImportEarlier: Decodable, Equatable, Hashable {
    let titles: Int
    var date: String? = nil
    var posters: [String] = []

    var posterURLs: [URL] { posters.compactMap(URL.init(string:)) }
}

nonisolated struct ImportSourcesResponse: Decodable {
    let sources: [ImportSourceSummary]
}

nonisolated struct ImportRunsResponse: Decodable {
    let results: [ImportRun]
}

nonisolated struct ImportResolveRequest: Encodable {
    let mediaType: String
    let source: String
    let mediaId: String
}

nonisolated struct ImportResolveResponse: Decodable {
    let unmatched: ImportUnmatched
    let run: ImportRun
}

/// What Replace would remove, shown before a file is chosen.
nonisolated struct ImportReplacePreview: Decodable, Equatable {
    struct Poster: Decodable, Equatable, Hashable {
        let url: String
        let removed: Bool
    }

    /// "imported": only what earlier imports from this source brought in; "all": every title of its kind;
    /// "file": only the titles in the file, which isn't chosen yet.
    let scope: String
    var titles: Int? = nil
    var lists: Int = 0
    var posters: [Poster] = []
}

/// The Lock Screen's import, so the server can move it along while the app is closed.
nonisolated struct LiveActivityRegistration: Encodable {
    let token: String
    let environment: String
    let bundleId: String
}

nonisolated enum ImportDates {
    static func date(from value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    /// "Today", "Yesterday", "Nov 3", or "Dec 28, 2025" outside this year.
    static func dayLabel(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }
}

import Foundation

enum ImportMode: String, Codable, CaseIterable, Identifiable {
    case new
    case overwrite

    var id: String { rawValue }
}

struct ImportQueueResponse: Decodable, Equatable {
    let taskId: String
    let status: String
}

struct ImportTaskStatus: Decodable, Equatable {
    let taskId: String
    let taskName: String?
    let status: String
    let dateCreated: String?
    let dateDone: String?
    let result: String?
    /// The result's first sentence, and a line for each thing to check, such as a book that wasn't found.
    var summary: String? = nil
    var problems: [String]? = nil
    /// The server's record of this import: how far it has got, and what it found.
    var run: ImportRun? = nil
}

struct GoodreadsShelvesResponse: Decodable {
    let shelves: [GoodreadsShelf]
}

/// A shelf someone made that takes the place of Goodreads' own (to read, reading, read), so the file doesn't say
/// what its books are. The server guesses, and they choose.
struct GoodreadsShelf: Decodable, Equatable, Identifiable {
    static let statuses = ["Planning", "In progress", "Completed", "Paused", "Dropped"]

    let name: String
    let count: Int
    var status: String

    var id: String { name }
}

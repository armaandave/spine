import Foundation

/// One edition of a book to pick from (BE-002, docs/book-editions-contract.md).
struct BookEdition: Codable, Hashable, Identifiable {
    let source: String
    let id: String
    let title: String
    let editionFormat: String?
    let pages: Int?
    let isbn13: String?
    let isbn10: String?
    let publisher: String?
    /// As much of a date as the provider knows: "1987-06-01", "1987" or "June 1987".
    let releaseDate: String?
    let image: String?
    let language: String?
    var isSelected: Bool?

    /// "Penguin · 1969", and the language of a translation.
    var subtitle: String {
        [publisher, year, language == "English" ? nil : language].compactMap { $0 }.joined(separator: " · ")
    }

    private var year: String? {
        releaseDate?.firstMatch(of: /\b\d{4}\b/).map { String($0.output) }
    }
}

struct BookEditionList: Codable, Hashable {
    let current: BookEditionState
    let editions: [BookEdition]
}

/// The copy of a book a reader holds: an edition, a length they typed, or both (BE-001).
struct BookEditionState: Codable, Hashable {
    let isDefault: Bool
    let source: String?
    let id: String?
    let editionFormat: String?
    let publisher: String?
    let isbn13: String?
    let isbn10: String?
    let releaseDate: String?
    let image: String?
    let editionPages: Int?
    let customPages: Int?
    let totalPages: Int?
    let defaultPages: Int?

    /// "Paperback · 304p" in the book's details.
    var label: String {
        guard let editionFormat else {
            return totalPages.map { "\($0) pages" } ?? "Choose"
        }
        return [editionFormat, totalPages.map { "\($0)p" }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The whole copy: what isn't sent is gone.
struct BookEditionSaveRequest: Codable, Equatable {
    struct Edition: Codable, Equatable {
        let source: String
        let id: String
    }

    var edition: Edition?
    /// A scanned book no provider lists, kept with the length typed for it.
    var isbn: String?
    var customPages: Int?
}

/// What a scanned ISBN is (BE-005).
struct BookScanResult: Codable, Hashable {
    enum Status: String, Codable {
        /// From Search, where there's no book to match (BE-006).
        case found
        case matched
        case otherBook = "other_book"
        case notFound = "not_found"
    }

    struct Book: Codable, Hashable {
        let source: String
        let mediaId: String
        let title: String
        let author: String?
        let image: String?

        var ref: MediaRef {
            MediaRef(itemId: nil, source: source, mediaType: "book", mediaId: mediaId, seasonNumber: nil, episodeNumber: nil)
        }
    }

    let isbn13: String?
    let isbn10: String?
    let status: Status
    let edition: BookEdition?
    let book: Book?
}

/// Reads ISBNs, which carry a check digit, so a misread or another product's barcode isn't taken for one.
enum BookISBN {
    /// A typed or scanned number as a plain ISBN, or nil.
    static func normalized(_ text: String) -> String? {
        let characters = text.uppercased().filter { $0.isASCII && ($0.isNumber || $0 == "X") }
        let isbn = String(characters)
        return isValid(isbn) ? isbn : nil
    }

    /// The printed copy's ISBN on a copyright page. A page often lists the ebook's too, which no paper copy is. Ten
    /// digits count only after the word ISBN, as a phone number can pass the check.
    static func find(in text: String) -> String? {
        let thirteen = /97[89](?:[-\s\u{2010}-\u{2014}]?\d){10}(?!\d)/
        let ten = /ISBN(?:[-\s]?10)?[:\s]*((?:\d[-\s\u{2010}-\u{2014}]?){9}[\dXx])(?![\dXx])/.ignoresCase()
        let found = text.matches(of: thirteen).map { ($0.range, String($0.output)) }
            + text.matches(of: ten).map { ($0.range, String($0.output.1)) }
        for (index, (range, number)) in found.enumerated() {
            guard let isbn = normalized(number) else { continue }
            let next = index + 1 < found.count && found[index + 1].0.lowerBound > range.upperBound
                ? found[index + 1].0.lowerBound : text.endIndex
            let note = text[range.upperBound ..< next].prefix(24)
            if note.firstMatch(of: /e-?book|e-?pub|electronic|digital|audio/.ignoresCase()) == nil { return isbn }
        }
        return nil
    }

    private static func isValid(_ isbn: String) -> Bool {
        let digits = isbn.map { $0 == "X" ? 10 : $0.wholeNumberValue ?? 0 }
        switch digits.count {
        case 13 where isbn.hasPrefix("978") || isbn.hasPrefix("979"):
            return !digits.contains(10)
                && digits.enumerated().reduce(0) { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 1 : 3) }.isMultiple(of: 10)
        case 10:
            return !digits.dropLast().contains(10)
                && digits.enumerated().reduce(0) { $0 + $1.element * (10 - $1.offset) }.isMultiple(of: 11)
        default:
            return false
        }
    }
}

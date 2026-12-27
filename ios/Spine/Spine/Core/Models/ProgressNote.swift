import Foundation

/// What a person writes with a progress save, and whether it spoils (activity contract, AC-11). A save with one is a
/// card of its own.
nonisolated struct ProgressNote: Equatable, Sendable {
    /// As long as the server takes, counted as it counts.
    static let limit = 2000

    var text = ""
    var containsSpoilers = false

    /// The words with no space around them; nil when nothing is written.
    var words: String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The spoiler mark a save sends: none without words to hide.
    var spoilerMark: Bool? { words == nil ? nil : containsSpoilers }

    static func limited(_ text: String) -> String {
        text.unicodeScalars.count > limit ? String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit))) : text
    }
}

extension ActivityItem {
    /// The note on a day of progress, or nil when it has none (a silent save, a log, an older server).
    var progressNote: ProgressNote? {
        guard object.type == "progress_day" else { return nil }
        let note = ProgressNote(text: object.note ?? "", containsSpoilers: object.containsSpoilers == true)
        return note.words == nil ? nil : note
    }
}

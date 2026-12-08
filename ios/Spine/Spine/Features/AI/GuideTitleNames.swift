import Foundation

/// A title he holds, by the name his line may use for it.
struct GuideNamedTitle: Equatable {
    let name: String
    let ref: MediaRef
}

/// The words of his line that name a title he is holding: the games colour the important word. It is worked out in the
/// app from the titles on the page, so the server has nothing to say about it.
enum GuideTitleNames {
    struct Match: Equatable {
        /// Where the name is in the line, in characters.
        let range: Range<Int>
        /// Which of the titles it names.
        let title: Int
    }

    /// The names in `line`, left to right. Case and accents don't matter, nor does a leading "the"; where two names
    /// overlap the longer one is the one that was meant; and a name is never found inside a longer word.
    static func matches(in line: String, titles: [GuideNamedTitle]) -> [Match] {
        guard !line.isEmpty, !titles.isEmpty else { return [] }
        let characters = Array(line)
        var found: [Match] = []
        var searched = Set<String>()
        for (index, title) in titles.enumerated() {
            for name in names(of: title.name) {
                // Two titles with one name: the first one holds it.
                guard searched.insert(fold(name)).inserted else { continue }
                found += occurrences(of: name, in: line, characters: characters).map { Match(range: $0, title: index) }
            }
        }
        let longestFirst = found.sorted {
            $0.range.count != $1.range.count ? $0.range.count > $1.range.count : $0.range.lowerBound < $1.range.lowerBound
        }
        var taken: [Match] = []
        for match in longestFirst where !taken.contains(where: { $0.range.overlaps(match.range) }) {
            taken.append(match)
        }
        return taken.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// What a title may be called in a line: its name, and without a leading "the".
    private static func names(of title: String) -> [String] {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count >= 2 else { return [] }
        var names = [name]
        if name.lowercased().hasPrefix("the "), name.count > 5 {
            names.append(String(name.dropFirst(4)))
        }
        return names
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func occurrences(of name: String, in line: String, characters: [Character]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var from = line.startIndex
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        while from < line.endIndex, let found = line.range(of: name, options: options, range: from ..< line.endIndex) {
            let start = line.distance(from: line.startIndex, to: found.lowerBound)
            let end = line.distance(from: line.startIndex, to: found.upperBound)
            if end > start, isWhole(start ..< end, in: characters, name: name) { result.append(start ..< end) }
            from = found.upperBound
        }
        return result
    }

    /// The name stands alone: a letter or digit doesn't run on from either side of it.
    private static func isWhole(_ range: Range<Int>, in characters: [Character], name: String) -> Bool {
        if let first = name.first, isWordCharacter(first), range.lowerBound > 0,
           isWordCharacter(characters[range.lowerBound - 1]) {
            return false
        }
        if let last = name.last, isWordCharacter(last), range.upperBound < characters.count,
           isWordCharacter(characters[range.upperBound]) {
            return false
        }
        return true
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}

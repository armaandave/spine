import SwiftUI

/// A title's name under its poster, in the font of the page's headings but lighter and smaller.
struct PosterName: View {
    let name: String
    /// On a line of its own, such as a season's "7 of 10".
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name)
                .foregroundStyle(.white.opacity(0.9))
            if let note {
                Text(note)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .font(HomePlastinate.Display.font(size: 9.5, weight: 500))
        .multilineTextAlignment(.leading)
        .lineLimit(3)
        // The few names that need a fourth line get a little smaller instead.
        .minimumScaleFactor(0.78)
        .frame(width: PosterSlot.carousel.size.width, alignment: .leading)
    }
}

extension PosterName {
    /// What a page's posters are called where that isn't their whole title. When a title of a series takes more than two
    /// lines, the whole series goes by what comes after its name: "Catching Fire", not "The Hunger Games: Catching Fire".
    /// The name has to be a title or a collection here itself, so "Mission: Impossible" is never an "Impossible".
    static func shortened(_ titles: [String], on page: [String]) -> [String: String] {
        func isLong(_ title: String) -> Bool { title.count > 44 }
        let long = titles.filter(isLong)
        guard !long.isEmpty else { return [:] }

        /// As much of a title as fits, which starts with one or more of these names.
        func shorter(_ title: String, without names: Set<String>) -> (series: String, rest: String)? {
            let ways = names
                .compactMap { name in rest(of: title, after: name).map { (series: name, rest: $0) } }
                .sorted { $0.rest.count > $1.rest.count }
            return ways.first { !isLong($0.rest) } ?? ways.last
        }
        let names = Set(titles + page.map { $0.replacingOccurrences(of: " Collection", with: "") })
        let series = Set(long.compactMap { shorter($0, without: names)?.series })
        return titles.reduce(into: [:]) { $0[$1] = shorter($1, without: series)?.rest }
    }

    /// Nil for a title that isn't one of the series, and for one that can't go without its name: "Harry Potter and the
    /// Half-Blood Prince" goes on in the middle of a sentence, and "The Witcher 3: Wild Hunt" would be a "3: Wild Hunt".
    private static func rest(of title: String, after series: String) -> String? {
        guard let end = title.range(of: series, options: [.anchored, .caseInsensitive])?.upperBound,
              title[end...].first.map({ " :".contains($0) }) == true
        else { return nil }
        let rest = title[end...].drop { " :-–—".contains($0) }
        guard rest.count > 3, let first = rest.first, first.isUppercase || "'\"‘“".contains(first) else { return nil }
        return String(rest)
    }
}

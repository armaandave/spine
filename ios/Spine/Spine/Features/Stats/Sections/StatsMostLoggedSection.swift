import SwiftUI

/// Most logged (STAT-215): titles logged at least twice, as a four-column poster grid with a pill on each
/// poster counting the times, titled per type ("Most watched", "Most read").
/// Each grid row is its own item in the page's lazy stack.
struct StatsMostLoggedSection: View {
    let mostLogged: StatsMostLogged
    /// The tab, for the title when the payload has none: nil on Global.
    let mediaType: String?
    let onOpenTitle: (MediaSummary) -> Void
    var onShowAll: (() -> Void)?

    enum Row: Identifiable {
        case title
        case posters(StatsPosterGridRow<StatsMostLoggedTitle>, isLast: Bool)

        var id: String {
            switch self {
            case .title: "mostLogged.title"
            case let .posters(row, _): row.id
            }
        }
    }

    var body: some View {
        ForEach(Self.rows(for: mostLogged)) { row in
            switch row {
            case .title:
                StatsSectionTitle(Self.title(for: mostLogged, mediaType: mediaType)) {
                    if let onShowAll, mostLogged.total > mostLogged.items.count {
                        StatsShowAllButton(action: onShowAll)
                    }
                }
            case let .posters(gridRow, isLast):
                StatsPosterGridRowView(row: gridRow, alignment: .bottom) { title in
                    StatsMostLoggedPosterCell(title: title) {
                        onOpenTitle(title.media)
                    }
                }
                .padding(.bottom, isLast ? StatsSectionLayout.sectionGap : StatsPosterGridLayout.markRowSpacing)
            }
        }
    }

    // MARK: - Data shaping

    static func rows(for mostLogged: StatsMostLogged) -> [Row] {
        let gridRows = StatsPosterGridLayout.rows(mostLogged.items, idPrefix: "mostLogged")
        guard !gridRows.isEmpty else { return [] }
        return [.title] + gridRows.map { .posters($0, isLast: $0.index == gridRows.count - 1) }
    }

    /// The payload's label, or the same words worked out from the tab.
    static func title(for mostLogged: StatsMostLogged, mediaType: String?) -> String {
        let text = mostLogged.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? label(for: mediaType) : text
    }

    /// "Most watched" for movies, TV and anime, "Most read" for books, manga and comics,
    /// "Most played" for games, "Most listened" for music, "Most logged" on Global.
    static func label(for mediaType: String?) -> String {
        switch mediaType {
        case "movie", "tv", "anime": "Most watched"
        case "book", "manga", "comic": "Most read"
        case "game": "Most played"
        case "music": "Most listened"
        default: "Most logged"
        }
    }

    /// What VoiceOver says for a pill's number: "watched 5 times", "read twice".
    static func spokenTimes(_ times: Int, mediaType: String) -> String {
        let verb = switch mediaType {
        case "movie", "tv", "anime", "season": "watched"
        case "book", "manga", "comic": "read"
        case "game": "played"
        case "music": "listened to"
        default: "logged"
        }
        switch times {
        case 1: return "\(verb) once"
        case 2: return "\(verb) twice"
        default: return "\(verb) \(times.formatted()) times"
        }
    }
}

/// A most-logged poster with its times on it, in the same glass as Library's pill: a green rewatch mark and the
/// number. Shared with the show-all page.
struct StatsMostLoggedPosterCell: View {
    let title: StatsMostLoggedTitle
    let action: () -> Void

    var body: some View {
        StatsPosterMarkCell(
            media: title.media,
            accessibilityText: "\(title.media.displayTitle), \(StatsMostLoggedSection.spokenTimes(title.times, mediaType: title.media.ref.mediaType))",
            action: action
        ) {
            StatsTimesPill(times: title.times)
        }
    }
}

/// The count on a most-logged poster: the rewatch mark and the times, in the glass and height of Library's marks pill.
struct StatsTimesPill: View {
    let times: Int
    /// The pill against a Stats poster: set larger where it stands beside bigger things, in the same proportions.
    var scale: CGFloat = 1

    /// The size of the number on a Stats poster.
    static let numberSize: CGFloat = 9.5

    var body: some View {
        HStack(spacing: 2.5 * scale) {
            FeedMarkView(mark: .rewatch, ink: .dark, size: 8 * scale, glow: 0.7)
                .frame(width: 8.5 * scale, height: 8.5 * scale)
            Text(times.formatted())
                .font(.system(size: Self.numberSize * scale, weight: .heavy))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .padding(.leading, 4 * scale)
        .padding(.trailing, 5 * scale)
        .frame(height: PosterMarksPill.height * scale)
        .glassEffect(.regular.tint(.black.opacity(0.3)), in: .capsule)
    }
}

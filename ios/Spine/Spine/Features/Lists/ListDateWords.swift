import Foundation

/// When a list is from, as the last sentence of its description on its page: the week a chart covers, the years an
/// award covers, or when the list last changed. A list that never changes says nothing, and neither does a live one,
/// whose page says LIVE.
enum ListDateWords {
    /// "Weekend of Nov 27.", "1929–2026." or "Updated yesterday."
    static func text(
        for card: FeaturedListCard,
        now: Date = .now,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String? {
        guard !card.isLive(at: now) else { return nil }
        if card.kind == .award {
            // "The Booker Prize 2026" already says its year.
            guard let years = card.periodLabel, !card.name.contains(years) else { return nil }
            return "\(years)."
        }
        if card.kind == .chart, let period = card.periodLabel, !isDayOrYear(period) {
            let thisYear = ", \(calendar.component(.year, from: now))"
            return "\(period.hasSuffix(thisYear) ? String(period.dropLast(thisYear.count)) : period)."
        }
        guard card.cadence != .static, card.cadence != .yearly else { return nil }
        return updated(card.contentChangedAt, now: now, calendar: calendar)
    }

    /// "Updated today.", "Updated yesterday." or "Updated Nov 28."
    static func updated(
        _ date: Date?,
        now: Date = .now,
        calendar: Calendar = .autoupdatingCurrent
    ) -> String? {
        guard let date else { return nil }
        let day = ProgressDateWords.text(for: date, now: now, calendar: calendar)
        return "Updated \(["Today", "Yesterday"].contains(day) ? day.lowercased() : day)."
    }

    /// "Dec 2, 2026" or "2026": when a daily or yearly chart came out, not a week, month or season it covers.
    private static func isDayOrYear(_ period: String) -> Bool {
        period.wholeMatch(of: #/(?:[A-Z][a-z]{2} \d{1,2}, )?\d{4}/#) != nil
    }
}

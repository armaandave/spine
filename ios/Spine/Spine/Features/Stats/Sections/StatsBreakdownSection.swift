import SwiftUI

// Breakdown: three two-sided splits of the range in one card, each a pair of numbers with their shares and a split
// bar. Releases against older titles, first times against repeats, reviewed logs against the rest. Nothing opens. Each
// row is its own item in the page's lazy stack.

/// One split: a left side and a right side with their counts.
struct StatsBreakdownRow: Identifiable, Hashable {
    let id: String
    let leftLabel: String
    let rightLabel: String
    let left: Int
    let right: Int
    /// The left count by type bucket, to colour its bar part by part on Global; nil for one colour.
    var leftByType: [String: Int]? = nil

    var total: Int { left + right }
    /// The left share of the two, from 0 to 1.
    var leftShare: Double { total > 0 ? Double(left) / Double(total) : 0 }
    /// Whole percents that add to 100: the left share rounded, the right the rest.
    var leftPercent: Int { Int((leftShare * 100).rounded()) }
    var rightPercent: Int { 100 - leftPercent }

    /// "2026 releases, 40, 37 percent. Older, 67".
    var spokenText: String {
        "\(leftLabel), \(left.formatted()), \(leftPercent) percent. \(rightLabel), \(right.formatted())"
    }
}

enum StatsBreakdownData {
    /// The rows a page has, in order, leaving out a split whose two sides are both 0 and one whose numbers the server
    /// didn't send. Nothing is left when no row is.
    static func rows(for page: StatsPage, period: StatsPeriod) -> [StatsBreakdownRow] {
        rows(header: page.header, releaseYears: page.releaseYears, mediaType: page.mediaType, period: period)
    }

    static func rows(
        header: StatsHeader?,
        releaseYears: StatsReleaseYears?,
        mediaType: String?,
        period: StatsPeriod
    ) -> [StatsBreakdownRow] {
        var rows: [StatsBreakdownRow] = []

        if let counts = releaseYears?.newVsOlder {
            rows.append(StatsBreakdownRow(
                id: "breakdown.releases",
                leftLabel: releasesLabel(period: period),
                rightLabel: "Older",
                left: counts.new,
                right: counts.recent + counts.older,
                leftByType: mediaType == nil ? counts.newByType : nil
            ))
        }

        if let header, let repeats = header.details.first(where: { $0.key == "rewatches" }) {
            rows.append(StatsBreakdownRow(
                id: "breakdown.repeats",
                leftLabel: firstTimeLabel(for: mediaType),
                rightLabel: repeats.label,
                left: max(header.logs - repeats.value, 0),
                right: repeats.value
            ))
        }

        if let header, let reviews = header.details.first(where: { $0.key == "reviews" }) {
            rows.append(StatsBreakdownRow(
                id: "breakdown.reviews",
                leftLabel: "Reviewed",
                rightLabel: "Not reviewed",
                left: reviews.value,
                right: max(header.logs - reviews.value, 0)
            ))
        }

        return rows.filter { $0.total > 0 }
    }

    /// "2026 releases" in a year, "New releases" in All Time.
    static func releasesLabel(period: StatsPeriod) -> String {
        switch period {
        case .allTime: "New releases"
        case let .year(year): "\(year) releases"
        }
    }

    /// What a first log of a title is called on each tab.
    static func firstTimeLabel(for mediaType: String?) -> String {
        switch mediaType {
        case "movie", "tv", "anime": "First watches"
        case "book", "manga", "comic": "First reads"
        case "game": "First plays"
        case "music": "First listens"
        default: "First time"
        }
    }
}

/// The Breakdown section's rows: a title, then one card slice per split.
struct StatsBreakdownSection: View {
    let rows: [StatsBreakdownRow]
    /// The tab: nil on Global, where the numbers are white and the first bar splits by type.
    let mediaType: String?

    var body: some View {
        StatsSectionTitle("Breakdown")
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            StatsBreakdownRowView(
                row: row,
                mediaType: mediaType,
                isFirst: index == 0,
                isLast: index == rows.count - 1
            )
        }
        StatsSectionEnd()
    }
}

private struct StatsBreakdownRowView: View {
    let row: StatsBreakdownRow
    let mediaType: String?
    let isFirst: Bool
    let isLast: Bool

    private var accent: Color {
        mediaType == nil ? .white : StatsChartStyle.color(for: mediaType)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(row.leftLabel)
                    .foregroundStyle(.white.opacity(0.88))
                Spacer(minLength: 10)
                Text(row.rightLabel)
                    .foregroundStyle(.white.opacity(0.5))
            }
            .font(.system(size: 14))
            .lineLimit(1)

            HStack(alignment: .firstTextBaseline, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.left.formatted())
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(accent)
                    Text("\(row.leftPercent)%")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.5))
                }
                Spacer(minLength: 10)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(row.rightPercent)%")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.4))
                    Text(row.right.formatted())
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(.white.opacity(0.62))
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .padding(.top, 2)

            splitBar
                .padding(.top, 8)
        }
        .padding(.horizontal, 16)
        .padding(.top, isFirst ? 16 : 9)
        .padding(.bottom, isLast ? 18 : 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .diaryCard(roundsTop: isFirst, roundsBottom: isLast)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spokenText)
    }

    /// An 8 pt bar: the left capsule as wide as the left share, a 3 pt gap, the right capsule filling the rest.
    private var splitBar: some View {
        GeometryReader { proxy in
            let gap: CGFloat = 3
            let leftWidth = proxy.size.width * CGFloat(row.leftShare)
            HStack(spacing: gap) {
                if row.left > 0 {
                    leftBar
                        .frame(width: leftWidth)
                }
                if row.right > 0 {
                    Capsule()
                        .fill(.white.opacity(0.16))
                }
            }
        }
        .frame(height: 8)
    }

    /// The left capsule: the tab's colour, or on Global the new titles' types side by side, else soft white.
    @ViewBuilder
    private var leftBar: some View {
        let parts = row.leftByType.map(StatsChartStyle.orderedTypes) ?? []
        if parts.isEmpty {
            Capsule().fill(mediaType == nil ? Color.white.opacity(0.85) : StatsChartStyle.color(for: mediaType))
        } else {
            GeometryReader { proxy in
                let widths = StatsStackedBar.widths(for: parts.map(\.count), fraction: 1, totalWidth: proxy.size.width)
                HStack(spacing: 0) {
                    ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                        Rectangle()
                            .fill(StatsChartStyle.color(for: part.mediaType))
                            .frame(width: widths[index])
                    }
                }
            }
            .clipShape(Capsule())
        }
    }
}

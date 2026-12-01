import SwiftUI

// Collections (STAT-214): complete and almost complete series on the movie, game, book and
// anime tabs; in a year, the series completed or moved forward that year instead. Four tiles of
// each, a tile being three posters with "N of M" under the name, then "Show all" for a group
// with more (`StatsCollectionsListView`, the collections endpoint). A tile opens the series
// page. Each tile row is its own row of the page's lazy stack.

/// One group of the section: its count from the payload and the first rows it sent.
struct StatsCollectionsGroupRows: Identifiable, Hashable {
    let group: StatsCollectionGroup
    let count: Int
    let series: [MediaSeriesSummary]

    var id: StatsCollectionGroup { group }
}

enum StatsCollectionsData {
    /// "Complete", "Almost complete", "Completed in 2025", "Progressed in 2025".
    static func groupName(_ group: StatsCollectionGroup, period: StatsPeriod = .allTime) -> String {
        switch group {
        case .complete: "Complete"
        case .almost: "Almost complete"
        case .completedInRange: "Completed in \(period.title)"
        case .progressedInRange: "Progressed in \(period.title)"
        }
    }

    /// "Complete (33)", "Completed in 2025 (2)".
    static func groupTitle(_ group: StatsCollectionGroup, count: Int, period: StatsPeriod = .allTime) -> String {
        "\(groupName(group, period: period)) (\(count.formatted()))"
    }

    /// What a tile says under its name, by the group it sits in. A finished series needs no "3 of 3": All Time's Complete
    /// has no caption. Almost complete says "4 of 5", seen of released (STAT-214). In a year, "+2" is the members first
    /// seen that year: a year's Completed says only that, and its Progressed says only that on the page and, on its
    /// Show all page (`showsAll`), also where the series stands: "+4 · 4 of 5". Nil leaves the tile without a caption line.
    static func caption(_ series: MediaSeriesSummary, group: StatsCollectionGroup, showsAll: Bool = false) -> String? {
        let plus = series.seenInRange.flatMap { $0 > 0 ? "+\($0.formatted())" : nil }
        switch group {
        case .complete:
            return nil
        case .almost:
            return fraction(series)
        case .completedInRange:
            return plus
        case .progressedInRange:
            guard showsAll else { return plus }
            let parts = [plus, fraction(series)].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }

    /// "5 of 8": seen of released. Nil when the series has no counts.
    private static func fraction(_ series: MediaSeriesSummary) -> String? {
        guard let completion = series.completion, completion.totalCount > 0 else { return nil }
        return "\(completion.normalizedCompletedCount.formatted()) of \(completion.totalCount.formatted())"
    }

    /// The groups with something in them, with their counts and first rows: the range's own
    /// groups when the server sends them, else the lifetime ones.
    static func groups(_ collections: StatsCollections) -> [StatsCollectionsGroupRows] {
        let groups = if let inRange = collections.inRange {
            [
                StatsCollectionsGroupRows(group: .completedInRange, count: inRange.completedCount, series: inRange.completed),
                StatsCollectionsGroupRows(group: .progressedInRange, count: inRange.progressedCount, series: inRange.progressed),
            ]
        } else {
            [
                StatsCollectionsGroupRows(group: .complete, count: collections.completeCount, series: collections.complete),
                StatsCollectionsGroupRows(group: .almost, count: collections.almostCount, series: collections.almost),
            ]
        }
        return groups.filter { $0.count > 0 && !$0.series.isEmpty }
    }

    /// Whether a group has more than the section shows.
    static func hasMore(count: Int, shown: Int) -> Bool {
        count > shown
    }

    /// "The Lord of the Rings Collection, 3 of 3 seen", "…, 2 new, 5 of 8 seen".
    static func accessibilityLabel(_ series: MediaSeriesSummary) -> String {
        guard let completion = series.completion, completion.totalCount > 0 else { return series.name }
        let seen = "\(completion.normalizedCompletedCount.formatted()) of \(completion.totalCount.formatted()) seen"
        guard let seenInRange = series.seenInRange, seenInRange > 0 else { return "\(series.name), \(seen)" }
        return "\(series.name), \(seenInRange.formatted()) new, \(seen)"
    }
}

/// The Collections section's rows. `onOpen` gets `.collection(series)`; `onShowAll` opens a
/// group's full list, with its count.
struct StatsCollectionsSection: View {
    let collections: StatsCollections
    /// The range, for the year's group names.
    var period: StatsPeriod = .allTime
    let onOpen: (StatsDrillDown) -> Void
    var onShowAll: ((StatsCollectionGroup, Int) -> Void)?

    var body: some View {
        let groups = StatsCollectionsData.groups(collections)

        if !groups.isEmpty {
            StatsSectionTitle("Collections")

            // Each group is a card: its name, then its tile rows, each row its own lazy item.
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, entry in
                let gapAfter = index == groups.count - 1 ? StatsSectionLayout.sectionGap : StatsSectionLayout.cardGap
                let rows = StatsPosterGridLayout.rows(entry.series, idPrefix: "collections.\(entry.group.rawValue)")

                HStack(alignment: .center, spacing: 12) {
                    Text(StatsCollectionsData.groupTitle(entry.group, count: entry.count, period: period))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(StatsChartStyle.secondaryText)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    if let onShowAll, StatsCollectionsData.hasMore(count: entry.count, shown: entry.series.count) {
                        StatsShowAllButton {
                            onShowAll(entry.group, entry.count)
                        }
                    } else {
                        Color.clear.frame(width: 1, height: 44)
                    }
                }
                .padding(.leading, Self.cardInset)
                .padding(.trailing, 8)
                .padding(.top, 4)
                .statsCardSlice(isFirst: true, isLast: rows.isEmpty, gapAfter: gapAfter)

                ForEach(rows) { row in
                    let isLast = row.index == rows.count - 1
                    StatsPosterGridRowView(row: row) { series in
                        StatsCollectionTile(series: series, caption: StatsCollectionsData.caption(series, group: entry.group)) {
                            onOpen(.collection(series))
                        }
                    }
                    .padding(.horizontal, Self.cardInset)
                    .padding(.bottom, isLast ? Self.cardInset : StatsPosterGridLayout.rowSpacing)
                    .statsCardSlice(isFirst: false, isLast: isLast, gapAfter: gapAfter)
                }
            }
        }
    }

    /// The card's inner margin: four 80 pt cells still fit a 402 pt phone.
    static let cardInset: CGFloat = 14
}

/// A series tile: up to three posters fanned in a fixed cell, the name, then "N of M".
struct StatsCollectionTile: View {
    let series: MediaSeriesSummary
    /// "+2", "4 of 5"; nil draws no caption line.
    let caption: String?
    let action: () -> Void

    private static var cell: CGSize { StatsPosterGridLayout.cellSize }
    private static let posterSlot: PosterSlot = .hofCrown

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                // The fan is as tall as its posters, so no empty band sits above it.
                fan
                    .frame(width: Self.cell.width, height: Self.posterSlot.size.height, alignment: .bottom)

                // Two lines, always reserved, so long names read and every tile's caption lines up.
                Text(series.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: Self.cell.width, alignment: .topLeading)

                if let caption {
                    StatsPosterCaption(text: caption)
                        .frame(width: Self.cell.width, alignment: .leading)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(StatsCollectionsData.accessibilityLabel(series))
        }
        .buttonStyle(.plain)
    }

    private var fan: some View {
        let posters = Self.posters(series)
        return ZStack(alignment: .bottom) {
            ForEach(Array(posters.enumerated()), id: \.offset) { index, url in
                MediaArtwork(
                    url: url,
                    title: series.name,
                    slot: Self.posterSlot,
                    mediaType: series.mediaType
                )
                .scaleEffect(posters.count > 1 && index != 0 ? 0.88 : 1, anchor: .bottom)
                .offset(x: Self.offset(index: index, count: posters.count))
                .zIndex(Double(posters.count - index))
            }
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
    }

    /// The first three posters, or one placeholder when there are none.
    static func posters(_ series: MediaSeriesSummary) -> [String?] {
        let urls = series.posterUrls.prefix(3).map { Optional($0) }
        return urls.isEmpty ? [nil] : Array(urls)
    }

    /// The front poster in the middle, the second behind on the left, the third on the right.
    private static func offset(index: Int, count: Int) -> CGFloat {
        guard count > 1 else { return 0 }
        switch index {
        case 1: return -9
        case 2: return 9
        default: return 0
        }
    }
}

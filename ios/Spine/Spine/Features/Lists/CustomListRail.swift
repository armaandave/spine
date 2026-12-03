import SwiftUI

/// Who made a list, for a rail on a page that doesn't already say: a featured list's source, or a person.
enum ListMaker {
    case source(FeaturedSource)
    case person(UserSummary)
}

/// What a list marks on its posters when it is held out in a conversation, by item id: the ones just added or moved wear a
/// plain white ring, the ones about to leave wear it too and are dimmed, and the strip starts with one of them in view.
struct CustomListRailMarks {
    var ringed: Set<Int> = []
    var dimmed: Set<Int> = []
    /// The position of the poster the strip brings into view when it appears; nil leaves the strip at its start.
    var scrollTo: Int?
    /// The card is in a hand that swings it. Live glass is drawn over a turned card's bounding box, so it swells as the
    /// card turns: a held card's plate is drawn as flat shapes, as the feed's is.
    var isHeld = false

    static let none = CustomListRailMarks()
}

/// A list as a glass rail: its name, its type icon and count at the end of the line, and its first posters. With a
/// maker, a line over the name says who made it and takes the count. A dim blur of the list's first poster sits behind
/// the glass, so each rail takes on its list's own colors.
struct CustomListRail: View {
    static let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

    private let name: String
    private let maker: ListMaker?
    private let count: Int
    /// What the list holds, for the icon beside the count; nil shows no icon.
    private let iconTypes: [String]?
    private let isPeople: Bool
    private let live: FeaturedLiveState?
    private let items: [MediaSummary]
    private let people: [PersonListEntry]
    private let marks: CustomListRailMarks
    /// Under the posters; nil shows none.
    private let description: String?

    /// A user's list. Only a profile's pinned lists show their description.
    init(
        list: CustomListSummary,
        maker: ListMaker? = nil,
        marks: CustomListRailMarks = .none,
        showsDescription: Bool = false
    ) {
        self.marks = marks
        name = list.name
        self.maker = maker
        count = list.railCount
        iconTypes = list.mediaTypes
        isPeople = list.listType == .people
        live = nil
        items = list.previewItems ?? []
        people = list.previewPeople
        description = showsDescription ? list.railDescription : nil
    }

    /// A featured list on a media type's page, so there's no icon: the page says the type.
    init(card: FeaturedListCard) {
        marks = .none
        name = card.name
        maker = card.source.flatMap { $0.shownName.isEmpty ? nil : .source($0) }
        count = card.itemsCount
        iconTypes = nil
        isPeople = card.isPeopleList
        live = card.live
        items = card.previewItems
        people = card.previewPeople
        description = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                if let maker {
                    makerLine(maker)
                }
                nameLine
            }
            .padding(.horizontal, 18)

            CustomListRailStrip(isPeople: isPeople, items: items, people: people, marks: marks)

            if let description {
                Text(description)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineSpacing(2)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 18)
            }
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The strip scrolls under the rail's rounded ends.
        .clipShape(Self.shape)
        .glassEffect(marks.isHeld ? .identity : glass, in: Self.shape)
        .background { if marks.isHeld { GlassRailSurface() } }
        .background { art }
        .contentShape(Self.shape)
        // The page is always dark; light glass would wash out the white text.
        .environment(\.colorScheme, .dark)
    }

    /// The maker's logo or face and name, as on the list's own page, then the count.
    private func makerLine(_ maker: ListMaker) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                switch maker {
                case let .source(source):
                    FeaturedSourceIcon(name: source.shownName, iconURL: source.iconURL, side: 18, isRound: true)
                    Text(source.shownName)
                case let .person(user):
                    UserAvatar(urlString: user.avatarUrl, size: 18)
                    Text(user.username)
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white.opacity(0.66))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            countOrLive
        }
        .frame(height: 20)
    }

    /// The name; without a maker, the count ends its first line.
    private var nameLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name)
                .font(.system(size: 17, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if maker == nil {
                countOrLive
            }
        }
    }

    /// The type icon and the count, quiet; "LIVE" in their place while the list is live.
    @ViewBuilder
    private var countOrLive: some View {
        if let live {
            // A live window can start or end while the page is open.
            TimelineView(.periodic(from: .now, by: 60)) { context in
                if live.isLive(at: context.date) {
                    HStack(spacing: 6) {
                        FeaturedLiveDot()
                        Text("LIVE")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(FeaturedLiveDot.color)
                    }
                    .fixedSize()
                } else {
                    countLabel
                }
            }
        } else {
            countLabel
        }
    }

    private var countLabel: some View {
        HStack(spacing: 6) {
            if let iconTypes {
                ListMediaTypeIcons(mediaTypes: iconTypes, isPeople: isPeople, size: 13)
            }
            Text(count.formatted())
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .opacity(0.62)
        .fixedSize()
    }

    /// A hint of the first poster's color in the glass, when the server knows it.
    private var glass: Glass {
        guard let rgb = ArtHex.rgb(items.first?.posterAccentColor) else { return .regular }
        return .regular.tint(Color(red: rgb.red, green: rgb.green, blue: rgb.blue).opacity(0.08))
    }

    /// The first poster (or photo), blurred and dimmed behind the rail for the glass to bend.
    private var art: some View {
        BlurredArtBackground(
            url: artURL,
            accentHex: nil,
            style: .card,
            artOpacity: 0.55,
            baseOpacity: 0
        )
        .clipShape(RoundedRectangle(cornerRadius: marks.isHeld ? HomeFeedSpec.railRadius : 30, style: .continuous))
        // Live glass bends the art out to its edges; under a drawn plate it has to reach them itself.
        .padding(.horizontal, marks.isHeld ? 0 : 6)
        .padding(.top, marks.isHeld ? 0 : 8)
        .padding(.bottom, marks.isHeld ? 0 : -2)
    }

    private var artURL: URL? {
        (isPeople ? people.first?.profileUrl : items.first?.displayPosterURL).flatMap(URL.init(string:))
    }
}

/// The rail's strip of posters: a poster is `PosterSlot.listRail` wide, this far from the next, and the first stands this far
/// in from the card's edge.
enum CustomListRailMetrics {
    static let spacing: CGFloat = 6
    static let inset: CGFloat = 18
}

/// The rail's posters: a row that scrolls sideways (square art for albums, round photos for people).
private struct CustomListRailStrip: View {
    let isPeople: Bool
    let items: [MediaSummary]
    let people: [PersonListEntry]
    let marks: CustomListRailMarks

    var body: some View {
        if isPeople {
            peopleRow
        } else {
            mediaRow
        }
    }

    @ViewBuilder
    private var mediaRow: some View {
        if items.isEmpty {
            emptyState("No items yet")
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: CustomListRailMetrics.spacing) {
                        // By index: a featured list can hold the same title more than once.
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            MediaArtwork(
                                url: item.displayPosterURL,
                                title: item.title,
                                slot: .listRail,
                                mediaType: item.ref.mediaType,
                                orientation: item.posterOrientation
                            )
                            .modifier(CustomListRailMark(
                                isRinged: item.ref.itemId.map(marks.ringed.contains) ?? false,
                                isDimmed: item.ref.itemId.map(marks.dimmed.contains) ?? false
                            ))
                        }
                    }
                    .padding(.horizontal, CustomListRailMetrics.inset)
                }
                // A ring stands just outside its poster, so the strip lets it reach past its own edge.
                .scrollClipDisabled(!marks.ringed.isEmpty)
                .onAppear {
                    if let target = marks.scrollTo { proxy.scrollTo(target, anchor: .center) }
                }
            }
        }
    }

    @ViewBuilder
    private var peopleRow: some View {
        if people.isEmpty {
            emptyState("No people yet")
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: CustomListRailMetrics.spacing) {
                    ForEach(people, id: \.entryId) { person in
                        PersonArtwork(
                            urlString: person.profileUrl,
                            name: person.name,
                            size: PosterSlot.listRail.size.width
                        )
                        .accessibilityLabel(person.name)
                    }
                }
                .padding(.horizontal, CustomListRailMetrics.inset)
            }
        }
    }

    private func emptyState(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.58))
            .padding(.horizontal, CustomListRailMetrics.inset)
    }
}

/// A held list's mark on one poster: the plain white ring the poster picker draws around the chosen poster, standing just
/// outside the poster's edge, and the poster dimmed when it is about to leave.
private struct CustomListRailMark: ViewModifier {
    let isRinged: Bool
    let isDimmed: Bool

    private static let width: CGFloat = 2.5

    func body(content: Content) -> some View {
        content
            .opacity(isDimmed ? 0.4 : 1)
            .overlay {
                if isRinged {
                    RoundedRectangle(cornerRadius: PosterSlot.listRail.cornerRadius + Self.width, style: .continuous)
                        .strokeBorder(.white, lineWidth: Self.width)
                        .padding(-Self.width)
                }
            }
    }
}

/// A rail scales down a touch while pressed.
struct CustomListRailButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CustomListRailPress(configuration: configuration)
    }
}

private struct CustomListRailPress: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let configuration: ButtonStyleConfiguration

    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(SpineMotion.animation(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

extension CustomListSummary {
    /// What the rail counts: people on a people list, titles on a media list.
    var railCount: Int {
        listType == .people ? entriesCount : itemsCount
    }

    /// The description as one paragraph; nil when there's none. The list's own page keeps its line breaks.
    var railDescription: String? {
        let text = description.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// "Anime and manga to start with, 10 titles, Anime and Manga": the name, the count in words, and what a mixed
    /// list holds (a one-type list's count already says it), then "ranked" for a ranked list, which the rail doesn't show.
    var railAccessibilityLabel: String {
        let count = ListCountWords.text(count: railCount, mediaTypes: mediaTypes, isPeople: listType == .people)
        let holds = mediaTypes.count > 1 ? mediaTypesLabel : nil
        return [name, count, holds, isRanked ? "ranked" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

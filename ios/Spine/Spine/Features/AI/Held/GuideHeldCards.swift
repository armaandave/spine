import Foundation

/// One rail he holds: what it says, the words standing in the author line's place, and where a tap on it leads.
struct GuideRail: Identifiable {
    let card: FeedCardModel
    let header: FeedPostRail.Header
    /// Stats' rewatch pill, with this many times, in the marks line where the rewatch mark would be.
    var rewatchTimes: Int?
    /// Nil leaves the rail without a page to open.
    var destination: GuideDestination?

    var id: Int { card.id }
}

/// The cards the guide's rails draw. A post goes through the feed's own presenter and day names, so it says what Home would
/// say about it; a title is told the way a rail tells where a title stands.
enum GuideHeldCards {
    // MARK: Posts

    /// The rails for what he holds, in order: each post with the day it is on and, for a day's progress, the bar where
    /// the change takes it. A change nobody has confirmed yet draws its bar with nothing lit and no check at its end;
    /// confirming it lights the part and brings the check.
    static func rails(
        for posts: [GuidePost],
        state: GuideTurn.State,
        now: Date = Date(),
        calendar: Calendar = .autoupdatingCurrent
    ) -> [GuideRail] {
        let standings = Dictionary(
            posts.compactMap { post in post.standing?.feedStanding.map { (post.item.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let cards = FeedEntries.make(
            items: posts.map(\.item), standing: GuideStandings(byItem: standings), now: now, calendar: calendar
        )
        let isPending = state == .waiting
        return zip(cards, posts).map { card, post in
            GuideRail(
                card: spoken(isPending ? pending(card) : card, for: post, state: state),
                header: .caption(card.dayLabel ?? ""),
                destination: destination(for: card, post: post)
            )
        }
    }

    /// A change that waits for the green check: the bar says where they are and lights nothing, and no check ends the line.
    private static func pending(_ card: FeedCardModel) -> FeedCardModel {
        var card = card
        card.meter = card.meter?.unlit
        card.meterCheck = false
        if case let .marks(stars, liked, rewatch, label, amount, _)? = card.headline {
            card.headline = .marks(
                starSymbols: stars, liked: liked, rewatch: rewatch, repeatLabel: label, amount: amount, check: false
            )
        }
        return card
    }

    /// What VoiceOver says: the day and the change, not the person's own name or the likes and comments a rail without
    /// them doesn't show, and where a tap leads. A day's progress also says up to where it took them, which the card shows.
    private static func spoken(_ card: FeedCardModel, for post: GuidePost, state: GuideTurn.State) -> FeedCardModel {
        var card = card
        var headlineWords = FeedCardPresenter.headlineWords(card.headline, item: post.item, pages: card.amountPages)
        if case let .progress(_, tail?, _)? = card.headline {
            headlineWords = [headlineWords, tail].compactMap { $0 }.joined(separator: ", ")
        }
        card.accessibilityLabel = FeedCardPresenter.accessibilityLabel(
            username: "", dayLabel: card.dayLabel, title: card.title, tag: card.tag ?? card.seasonTag,
            headlineWords: headlineWords, details: card.details, engagement: nil
        )
        if post.isDraft {
            card.accessibilityHint = "Opens the title"
            if state == .waiting { card.accessibilityLabel += ", not saved yet" }
        }
        return card
    }

    /// Where a post leads: its log's or day's page, else its title. A change that isn't saved has no page of its own.
    private static func destination(for card: FeedCardModel, post: GuidePost) -> GuideDestination? {
        let title = post.item.media.map { GuideDestination.title($0.ref) }
        if post.isDraft { return title }
        switch card.destination {
        case let .diary(id): return .route(.log(entryId: id))
        case let .progress(id): return .route(.progress(id: id))
        case let .media(ref): return .title(ref)
        case .planning, .person, .none: return title
        }
    }

    // MARK: Titles

    /// The first line of a title's rail, in the place of the author's: what kind of title it is, and its year.
    static func caption(for media: MediaSummary) -> String {
        [TrendingTileModel.kind(of: media.ref.mediaType), SearchRowText.year(of: media)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// The one short line under each poster he offers to choose between: its year, and its kind only when the choices are not
    /// all of one kind (two versions of a movie need no "Movie" under each). Choices that would say the same (two comics
    /// called "Batman" from one year, or with no year) are told apart by who made each, and when even that is the same (or
    /// unknown) by what the server called them, which it makes different when anything tells them apart ("2016 · Iss. 5").
    /// A choice with nothing to say falls back to that label too.
    static func choiceLines(for choices: [GuideChoice]) -> [String] {
        let sameKind = Set(choices.map(\.media.ref.mediaType)).count <= 1
        let said = choices.map { choice -> String in
            let kind = sameKind ? nil : TrendingTileModel.kind(of: choice.media.ref.mediaType)
            return [kind, SearchRowText.year(of: choice.media)].compactMap { $0 }.joined(separator: " · ")
        }
        let told = choices.indices.map { index -> String in
            guard said.filter({ $0 == said[index] }).count > 1 else { return said[index] }
            // The shortest way a search row names who made it: the first of them.
            let maker = SearchRowText.credits(choices[index].media.madeBy).last?.name
            return [said[index], maker].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
        return choices.indices.map { index in
            let alike = told.filter { $0 == told[index] }.count > 1
            return told[index].isEmpty || alike ? choices[index].label : told[index]
        }
    }

    /// A title and where the person stands on it, as a rail says it: the stars and heart they gave it, how many times they
    /// have finished it, where they are in it, else their shelf for it.
    static func rail(for held: GuideTitle) -> GuideRail {
        GuideRail(
            card: card(for: held),
            header: .caption(caption(for: held.media)),
            rewatchTimes: held.times,
            destination: .title(held.media.ref)
        )
    }

    private static func card(for held: GuideTitle) -> FeedCardModel {
        let media = held.media
        let (title, tag) = FeedCardPresenter.titleAndTag(for: media)
        let summary = DiaryEntrySummary(stars: held.stars?.starCount, liked: held.liked, hasReview: false)
        return FeedCardModel(
            id: media.ref.itemId ?? 0,
            kind: .other,
            username: "",
            avatarURL: nil,
            dayLabel: nil,
            title: title,
            tag: tag,
            headline: headline(for: held, summary: summary),
            details: [],
            meter: meter(for: held),
            engagement: nil,
            art: FeedCardPresenter.art(for: media),
            accessibilityLabel: spokenWords(for: held),
            accessibilityHint: "Opens the title",
            destination: .media(media.ref),
            holdMedia: media
        )
    }

    private static func headline(for held: GuideTitle, summary: DiaryEntrySummary) -> FeedHeadline {
        let media = held.media
        if !summary.starSymbols.isEmpty || held.liked || held.times != nil {
            return .marks(
                starSymbols: summary.starSymbols,
                liked: held.liked,
                rewatch: held.times != nil,
                repeatLabel: media.ref.repeatLabel ?? "Rewatch",
                amount: held.badge
            )
        }
        let state = media.userState
        let shelf = SearchRowText.statusWord(
            state?.status ?? state?.tv?.status ?? state?.anime?.status, mediaType: media.ref.mediaType
        )
        if let shelf { return .status(words: shelf, tail: held.badge) }
        return .status(words: held.badge ?? "Not logged", tail: nil)
    }

    /// Where the person stands, lit nowhere: the bar says how far along they are, as a status card's does.
    static func meter(for held: GuideTitle) -> ProgressMeterModel? {
        guard let standing = held.standing?.feedStanding else { return nil }
        let place = standing.to ?? standing.from
        return ProgressMeterModel.make(unit: standing.unit, from: place, to: place, total: standing.total)
    }

    /// Where the person stands as one bar whatever the unit, for a poster too narrow for the ticks a short run has: the
    /// In progress panel's bar.
    static func bar(for held: GuideTitle) -> ProgressMeterModel? {
        guard let meter = meter(for: held) else { return nil }
        return ProgressMeterModel(kind: .bar(total: meter.total), unit: meter.unit, from: meter.to, to: meter.to)
    }

    /// What VoiceOver says for a title: its name, the stars and heart, how many times, and how far they are.
    static func spokenWords(for held: GuideTitle) -> String {
        let media = held.media
        let (title, tag) = FeedCardPresenter.titleAndTag(for: media)
        var parts = [[title, tag].compactMap { $0 }.joined(separator: " ")]
        if let times = held.times {
            parts.append(StatsMostLoggedSection.spokenTimes(times, mediaType: media.ref.mediaType))
        }
        if let marks = held.posterMarks { parts.append(marks.spokenText) }
        if let badge = held.badge { parts.append(badge) }
        return parts.joined(separator: ", ")
    }
}

extension ProgressMeterModel {
    /// The same bar with nothing lit: where they stand before the change.
    fileprivate var unlit: ProgressMeterModel { ProgressMeterModel(kind: kind, unit: unit, from: from, to: from) }
}

/// Answers the feed's standing for each post he holds from what he sent with it.
@MainActor
private struct GuideStandings: FeedStandingProviding {
    let byItem: [Int: FeedStanding]

    func standing(for item: ActivityItem, isNewestOfTitle: Bool) -> FeedStanding? { byItem[item.id] }
    func prepare(for items: [ActivityItem]) {}
}

extension GuidePost {
    /// A change that isn't saved yet has a negative id and no page of its own.
    var isDraft: Bool { item.id < 0 }
}

extension GuideTitle: StatsPosterTitle {
    /// The stars and heart Library draws on a poster, when there are any.
    var posterMarks: LibraryPosterMarks? { LibraryPosterMarks.marks(rating: stars, liked: liked) }
}

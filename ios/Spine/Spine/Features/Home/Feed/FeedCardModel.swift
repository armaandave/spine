import Foundation

/// What a feed card is about, which decides its headline and whether it can carry a meter.
nonisolated enum FeedCardKind: Equatable, Sendable {
    /// A diary log.
    case log
    /// A day's progress on a title.
    case progress
    /// A day that only moved a title's status (paused, stopped, picked back up): nothing lit.
    case status
    /// Starting a title.
    case start
    /// A day of Planning adds, shown as one card.
    case planning
    /// Anything else the feed sends.
    case other
}

/// The line under a card's title. A log shows its marks and what it added; no card says "Finished", "Watched" or
/// "Listened".
nonisolated enum FeedHeadline: Equatable, Sendable {
    /// A log's stars, heart and rewatch glyph. `repeatLabel` names the glyph for VoiceOver ("Rewatch", "Reread").
    /// `amount` is what the log added, muted after the marks as the Activity list says it ("+99 pages": the pages a
    /// finish took after the last save); nil when it added nothing, tells no amount (a film, an album) or is an
    /// episode's own log, whose tag already names it. `check` ends the line with the log's check when the log has no
    /// bar to end it on.
    case marks(
        starSymbols: [String], liked: Bool, rewatch: Bool, repeatLabel: String, amount: String? = nil, check: Bool = false
    )
    /// A day's amount ("+3 episodes") in the card accent and the status pills, with where the person stood when the
    /// friend's standing knows it. The card draws the amount and the pills (its bar shows where they are); the post
    /// page also says the where in words.
    case progress(amount: String, tail: String?, pills: [String])
    /// A day that was only a status move ("Paused", "Resumed"), nothing lit: the same pills a progress day draws,
    /// with the where for the post page.
    case moves(pills: [String], tail: String?)
    /// The old-server fallback: a day's own words, and an activity row's action.
    case status(words: String, tail: String?)
    /// "Started".
    case started
}

/// What a card's artwork needs, so the view and the prefetcher request the same URLs.
nonisolated struct FeedCardArtSpec: Equatable, Sendable {
    /// The poster in the 60 x 90 slot (the 90 x 90 slot when `isSquare`). An episode row has no poster, so this
    /// is its still, aspect-filled.
    let posterURL: String?
    /// What the card's baked blurred background is made from: the same image as the poster.
    let backgroundURL: String?
    /// The poster's accent color, the first guess for the ink.
    let accentHex: String?
    /// The ink before the baked art is measured.
    let guessInk: ArtInk
    let isSquare: Bool
    /// A Planning card's fan: up to three posters of the titles added, once they have loaded. Empty until then.
    let planningPosterURLs: [String]
    /// The server's biggest colors of the poster, when the row's media carries them; the bar takes its colors from
    /// these, else from the colors counted on the phone.
    var posterPalette: [PosterSwatch]? = nil
    /// How many posters a Planning day fans out: one per title added, two or three, known from the day's count before
    /// its posters load. Zero when the card shows one poster, as a single add does.
    var fanCount: Int = 0
}

/// Everything a feed card says, worked out once and compared by value so a row skips drawing when nothing visible
/// changed.
struct FeedCardModel: Identifiable, Equatable {
    /// The activity item's id.
    let id: Int
    let kind: FeedCardKind
    let username: String
    let avatarURL: String?
    /// The card's day, shown after the username on line one: "Today", "Yesterday", "Friday", "Oct 21" or
    /// "Oct 21, 2025". Nil when the row has no date.
    let dayLabel: String?
    let title: String
    /// "S2 E7", "E7", "Season 2", "Planning".
    let tag: String?
    var headline: FeedHeadline?
    /// Zero, one or two lines under the headline (one when a meter takes the other).
    var details: [FeedDetailRow]
    var meter: ProgressMeterModel?
    /// Likes and comments, read-only. Nil on a Planning card, which has neither.
    let engagement: PostEngagement?
    let art: FeedCardArtSpec
    var accessibilityLabel: String
    var accessibilityHint: String
    let destination: ActivityDestination
    /// The card's height: 115, or one line taller for a bar with words beside it (a log's review, a day's note).
    var height: CGFloat = HomeDesign.Metric.cardHeight
    /// Whether the meter is a log's: it ends in the log's check (the Check cap).
    var meterCheck: Bool = false
    /// The card's title, for its poster's hold menu; nil on a Planning day's fan.
    var holdMedia: MediaSummary? = nil
    /// A book update typed in percent: the pages it covered, said after the headline's amount ("+10% (37 p.)"). Nil
    /// for anything else, and when the headline has no amount.
    var amountPages: Int? = nil
    /// A show's day names the season it ended in by the title ("S2", "Specials") when the row has no tag of its own:
    /// the card leaves where they are to its bar and its post page, so this keeps which season it was.
    var seasonTag: String? = nil
    /// A progress note reads after the progress it's about, so its lines go under the bar; a log's review goes over it.
    var detailsFollowMeter: Bool = false

    /// What the card's spoilers are shown by (`SpoilerReveals`): its log, or its progress note.
    var spoilerId: Int? {
        switch destination {
        case let .diary(id): id
        case let .progress(id): SpoilerReveals.id(progress: id)
        default: nil
        }
    }
}

import Foundation

/// The title a chat is about: what its header shows, what the model is told, and what it offers to ask.
struct SpineSubject: Equatable {
    let ref: MediaRef
    let title: String
    /// An episode's show and place in it: "Breaking Bad • S1 E1".
    let showLine: String?
    let year: String?
    let posterURL: String?
    let posterOrientation: PosterOrientation?
    let accentHex: String?
    let isFinished: Bool
    let status: String?
}

/// A question ready to send: a short label to tap, and the full words it sends.
struct SpinePrompt: Identifiable, Equatable {
    let label: String
    let message: String

    var id: String { label }
}

extension SpineSubject {
    init(detail: MediaDetail, status: String?, isFinished: Bool) {
        self.init(
            ref: detail.ref,
            title: detail.displayTitle,
            showLine: detail.ref.isEpisode ? detail.subtitle : nil,
            year: TrendingTileModel.year(of: detail),
            posterURL: detail.displayPosterURL,
            posterOrientation: detail.posterOrientation,
            accentHex: detail.posterAccentColor,
            isFinished: isFinished,
            status: status
        )
    }

    /// Goes before each message, so the model knows which title "it" is. The id is the one its tools take: a season or
    /// an episode goes by its show's, with its numbers beside it. No status: that changes, and the tools read it live.
    var context: String {
        let name = [title, showLine].compactMap { $0 }.joined(separator: ", from ")
        let about = [kind, year].compactMap { $0 }.joined(separator: ", ")
        let place = [
            "id \(ref.source)/\(ref.isTVFamily ? "tv" : ref.mediaType)/\(ref.mediaId)",
            ref.seasonNumber.map { "season \($0)" },
            ref.episodeNumber.map { "episode \($0)" },
        ].compactMap { $0 }.joined(separator: ", ")
        return "[They're on the page of \(name) (\(about)), \(place). \"It\" and \"this\" mean that title.]"
    }

    /// Three things to ask that the page's own buttons can't do, for where they are with it.
    var prompts: [SpinePrompt] {
        if isFinished || status == "Completed" {
            return [whatsNext, lookBack, rank]
        }
        let isStarted = status != nil && status != "Planning"
        switch ref.mediaType {
        case "music":
            return [willILikeIt, pitch, SpinePrompt(
                label: "Where to start",
                message: "Which songs on this album should I play first, going by the music I rate highest?"
            )]
        case "episode":
            return [SpinePrompt(
                label: "Catch me up",
                message: "Remind me what I need to remember before this episode. Spoil nothing from it or after it."
            ), pitch, SpinePrompt(
                label: "Is it a big one?",
                message: "Is this one of the show's important episodes? Tell me without spoiling it."
            )]
        case _ where isStarted:
            return [SpinePrompt(
                label: "Catch me up",
                message: "Check how far I am in this \(kind) and remind me what has happened so far. Nothing past my progress."
            ), SpinePrompt(
                label: "Worth finishing?",
                message: "Is this \(kind) worth finishing for me? Go by how far I am and what I rated highest and lowest, and be honest. No spoilers."
            ), ["Paused", "Dropped"].contains(status) ? SpinePrompt(
                label: "What instead?",
                message: "What should I go to instead of this \(kind)? Pick from my Planning if something there fits."
            ) : SpinePrompt(
                label: "Done by when?",
                message: "At the pace I've been \(doing), when will I finish this \(kind)?"
            )]
        default:
            return [willILikeIt, pitch, SpinePrompt(
                label: "Before I start",
                message: "What should I know or remember before I start \(doing) this \(kind)? No spoilers."
            )]
        }
    }

    private var willILikeIt: SpinePrompt {
        SpinePrompt(
            label: "Will I like it?",
            message: "Will I like this \(kind)? Look at what I rated highest and lowest and tell me honestly. No spoilers."
        )
    }

    private var pitch: SpinePrompt {
        SpinePrompt(label: "Pitch it", message: "Pitch me this \(kind) in two sentences, with no spoilers.")
    }

    private var whatsNext: SpinePrompt {
        ref.isEpisode
            ? SpinePrompt(label: "What's next?", message: "What should I look out for in the next episode? No spoilers.")
            : SpinePrompt(
                label: "What's next?",
                message: "I finished this \(kind). What should I go to next? Pick from my Planning if something there is close to it."
            )
    }

    /// Albums have no ending, and many games don't either.
    private var lookBack: SpinePrompt {
        switch ref.mediaType {
        case "music":
            SpinePrompt(label: "The story?", message: "What's the story behind this album?")
        case "game", "boardgame":
            SpinePrompt(label: "What did I miss?", message: "What do people often miss in this game that's worth going back for?")
        default:
            SpinePrompt(label: "Explain the ending", message: "Explain the ending of this \(kind). I finished it, so spoilers for it are fine.")
        }
    }

    private var rank: SpinePrompt {
        SpinePrompt(
            label: "Rank it",
            message: ref.isEpisode
                ? "Where does this episode rank among the ones I rated from this show?"
                : "Where does this \(kind) rank among the others I rated? Show me what's just above and below it."
        )
    }

    private var kind: String {
        switch ref.mediaType {
        case "tv": "show"
        case "music": "album"
        case "boardgame": "board game"
        default: ref.mediaType
        }
    }

    private var doing: String {
        switch ref.mediaType {
        case "book", "manga", "comic": "reading"
        case "game", "boardgame": "playing"
        default: "watching"
        }
    }
}

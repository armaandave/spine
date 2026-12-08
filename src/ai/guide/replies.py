"""The ready-made replies under his line: checked in code, built from what is on screen.

A reply is what the person would tap to say next, in their own words: one to four
lowercase words about the thing in front of them ("log it again", "more like heat",
"shorter ones", "which did i love", "what about shows"), and something the app can
really do. Never a menu item ("my lists", "add to a list", "last year"). The main model
may offer some with its answer; each is checked here, and when none is fit these are
built from the view, so they name the title and fit the kind.

Three replies sit in one row on a 375 pt phone, so each is 16 characters or fewer and
the three together 34 or fewer: when they don't fit, two are sent, and a reply that
still doesn't fit is dropped, never squeezed. A long title is said the way a person
would shorten it, or left out ("more like it"). None points at nothing ("more like
this") or at a menu ("show my stats"); after an answer each leads somewhere from it.
"""

import re
from itertools import combinations

MAX_REPLIES = 3
MAX_WORDS = 4
MAX_WORD_LENGTH = 13
# What fits three in a row on a 375 pt phone: one reply, and the three together.
MAX_LENGTH = 16
MAX_TOTAL = 34
# The least a label may be cut to when the picks together are too wide for the row.
MIN_LABEL = 8

# Words that say nothing a person would tap.
FILLER = frozenset(
    {
        "thanks",
        "thank you",
        "something else",
        "tell me more",
        "ok",
        "okay",
        "yes",
        "no",
        "sure",
        "more",
        "anything",
        "cool",
        "nice",
        "lol",
        "go on",
        "continue",
        "got it",
        "other",
        "tell me",
        "yeah",
        "yep",
        # Menu items: nobody says these, they tap them.
        "my lists",
        "add to a list",
        "last year",
        "something new",
        "add titles",
        "top rated",
    },
)
# Replies that point at nothing the app can find ("more like this": like what?) and
# menu items nobody says ("show my stats").
VAGUE = re.compile(r"\blike (this|that|these|those)\b|\b(this|that) one\b|\bstats?\b|\bstatistics\b", re.IGNORECASE)
# Replies are what the person says, so a question put to them isn't one: "want to
# talk" is his to ask, "talk to me" is theirs. These start his offers and questions.
HIS_VOICE = re.compile(
    r"^(?:want|wanna|need|ready|interested|curious|feel like|do you|would you|will you|are you|have you|did you"
    r"|shall|should i|can i|could i|may i|how about|i can|i could|i'll|i will|i'd|let me know|you can|you could"
    r"|you might|you should|you'd|you'll)\b",
    re.IGNORECASE,
)
# Things the app can't do, so no reply may ask for them.
CANT_DO = re.compile(
    r"where to|stream|trailer|netflix|buy|download|share|remind|schedule|subscribe|rent|showtime"
    r"|ticket|review it|write a review|link",
    re.IGNORECASE,
)
# Words that point at another kind of title than the one chosen.
OTHER_KINDS = {
    "movies": r"\b(show|series|book|game|album|anime|episode|read|play)\b",
    "tv": r"\b(movie|film|book|game|album|read|play)\b",
    "anime": r"\b(movie|film|book|game|album|read|play)\b",
    "books": r"\b(movie|film|show|series|game|album|anime|episode|watch|play)\b",
    "games": r"\b(movie|film|show|series|book|album|anime|episode|watch|read)\b",
    "music": r"\b(movie|film|show|series|book|game|anime|episode|watch|read|play)\b",
}
PUNCTUATION = re.compile(r"[?!,;:\"]")

# Words a shortened label can't end on.
DANGLING = frozenset({"a", "an", "the", "of", "to", "and", "or", "in", "on", "at", "for", "with", "my", "me", "your"})
# Kinds watched, so "short" is a runtime and "funnier" is a genre.
WATCHED = frozenset({"movie", "tv", "anime"})
# What a person says to ask for the same count of another kind, by the kind counted.
OTHER_COUNTED = {
    "movie": "and shows?",
    "tv": "and films?",
    "anime": "and films?",
    "book": "and films?",
    "manga": "and books?",
    "comic": "and books?",
    "game": "and films?",
    "music": "and films?",
}
# What they tap under a count to be told when it was, and what each asks about.
WHICH_MONTH = "which month"
WHICH_YEAR = "which year"
WHEN = {WHICH_MONTH: "month", WHICH_YEAR: "year"}
# What they'd say after words that hold nothing (small talk, an opinion, what he can't
# do): each is a message he really does something with. Two of these, a different two
# each time, so no chat ends the same way twice running.
AFTER_WORDS = (
    "what to watch",
    "surprise me",
    "my favorites",
    "my best films",
    "something short",
    "what's new",
    "my planning",
    "scare me",
    "something funny",
    "a show",
)
# What to ask for next, by the kind of title that was put down.
WHAT_NEXT = {
    "movie": "pick for me",
    "tv": "pick for me",
    "anime": "pick for me",
    "book": "pick me a book",
    "manga": "pick me a book",
    "comic": "pick me a book",
    "game": "pick me a game",
    "music": "pick me an album",
}
ARTICLE = re.compile(r"^(the|a|an)\s+")

# What a suggestion's steering replies are, by kind of title and time of day: two chips
# for the hour, then two that always fit. The three together fit in 34 characters for
# every hour, so a person sees all of them.
CORE = {
    "movies": ["short ones", "new stuff"],
    "tv": ["short ones", "new stuff"],
    "anime": ["short anime", "airing now"],
    "books": ["quick read", "new ones"],
    "games": ["short ones", "new ones"],
    "music": ["new music", "an album"],
    "all": ["a movie", "a show"],
}
BY_HOUR = {
    "morning": {
        "movies": ["feel good", "make me laugh"],
        "tv": ["something light", "make me laugh"],
        "anime": ["feel good", "something light"],
        "books": ["something light", "page turner"],
        "games": ["something chill", "quick session"],
        "music": ["to wake up", "upbeat"],
        "all": ["something light", "feel good"],
    },
    "day": {
        "movies": ["feel good", "hidden gem"],
        "tv": ["a binge", "hidden gem"],
        "anime": ["a binge", "hidden gem"],
        "books": ["page turner", "hidden gem"],
        "games": ["a long one", "hidden gem"],
        "music": ["to focus", "hidden gem"],
        "all": ["hidden gem", "feel good"],
    },
    "evening": {
        "movies": ["make me laugh", "hidden gem"],
        "tv": ["a binge", "make me laugh"],
        "anime": ["a binge", "hidden gem"],
        "books": ["page turner", "hidden gem"],
        "games": ["a long one", "co-op"],
        "music": ["to cook to", "hidden gem"],
        "all": ["make me laugh", "hidden gem"],
    },
    "night": {
        "movies": ["scare me", "feel good"],
        "tv": ["scare me", "one episode"],
        "anime": ["scare me", "one episode"],
        "books": ["scare me", "something light"],
        "games": ["scare me", "something chill"],
        "music": ["to wind down", "something chill"],
        "all": ["scare me", "feel good"],
    },
}
MEDIA_NAMES = {
    "movie": "movies",
    "tv": "tv",
    "anime": "anime",
    "book": "books",
    "manga": "books",
    "comic": "books",
    "game": "games",
    "music": "music",
}


def part_of_day(hour):
    """Say the part of the day an hour is in: morning, day, evening or night."""
    if 5 <= hour < 11:
        return "morning"
    if 11 <= hour < 17:
        return "day"
    return "evening" if 17 <= hour < 21 else "night"


def media_name(media_type):
    """Return the name the tables use for a kind of title, or "all" for none chosen."""
    return MEDIA_NAMES.get(media_type, "all")


def bucket(media_type, hour):
    """Return the steering replies for a suggestion: by the hour, then fixed ones."""
    media = media_name(media_type)
    by_hour = BY_HOUR[part_of_day(hour)][media]
    core = CORE[media]
    return as_replies(fit_texts([by_hour[0], core[0], core[1]]))


def as_replies(texts):
    """Return plain texts as the replies the app decodes."""
    return [{"text": text} for text in texts]


def fit_texts(texts):
    """Return the texts that fit three in a row: each short enough, all three together.

    The first ones win. A text too long for the room that is left is dropped, and a
    shorter one after it may still fit.
    """
    kept, total = [], 0
    for text in texts:
        if len(text) <= MAX_LENGTH and total + len(text) <= MAX_TOTAL and len(kept) < MAX_REPLIES:
            kept.append(text)
            total += len(text)
    return kept


def fit(chips):
    """Return replies as they leave the server: the same, but fit three in a row.

    A pick (the words answering a question) and a never-mind can't be dropped, so they
    stay and the others give way; a pick's label is shortened to fit one chip, and the
    longest are shortened more while the picks together would overflow the row.
    """
    whole = [chip["text"] for chip in chips]
    texts = [tighten(text) if "pick" in chip else text for chip, text in zip(chips, whole, strict=True)]
    stays = [number for number, chip in enumerate(chips) if "pick" in chip or chip.get("drop")]
    picks = [number for number in stays if "pick" in chips[number]]
    while sum(len(texts[number]) for number in stays) > MAX_TOTAL and picks:
        longest = max(picks, key=lambda number: len(texts[number]))
        if len(texts[longest]) <= MIN_LABEL:
            break
        texts[longest] = tighten(whole[longest], len(texts[longest]) - 1)
    chips = [{**chip, "text": text} for chip, text in zip(chips, texts, strict=True)]
    fixed = [chip for chip in chips if "pick" in chip or chip.get("drop")]
    room = MAX_TOTAL - sum(len(chip["text"]) for chip in fixed)
    kept, total = [], 0
    for chip in chips:
        if chip in fixed:
            kept.append(chip)
        elif len(chip["text"]) <= MAX_LENGTH and total + len(chip["text"]) <= room and len(kept) < MAX_REPLIES:
            kept.append(chip)
            total += len(chip["text"])
    return kept


def tighten(label, limit=MAX_LENGTH):
    """Return a label cut to a chip's length at a word end, so it never overflows.

    A cut never ends on a word that needs the next: "Games of a lifetime" is "Games".
    """
    if len(label) <= limit:
        return label
    words = []
    for word in label.split():
        if len(" ".join([*words, word])) > limit:
            break
        words.append(word)
    while len(words) > 1 and words[-1].lower() in DANGLING:
        words.pop()
    return " ".join(words) or label[:limit].rstrip()


def choose(slots):
    """Pick one text from each slot (its variants, best first) so the row still fits.

    A slot's first variant is used unless it leaves too little room for the slots after
    it, each at its shortest; a slot with no variant that fits is left out.
    """
    chosen = []
    for index, variants in enumerate(slots):
        room = MAX_TOTAL - sum(len(text) for text in chosen)
        later = sum(min(map(len, rest)) for rest in slots[index + 1 :] if rest)
        text = next((text for text in variants if len(text) <= MAX_LENGTH and len(text) + later <= room), None)
        if text is not None:
            chosen.append(text)
    return fit_texts(chosen)


def clean(options, *, media_type=None, limit=MAX_REPLIES, cant=None):
    """Return the options fit to show: lowercase, short, no repeats or filler.

    ``cant`` finds what can't be done with the thing in view, beside what never can.
    """
    media = media_name(media_type)
    kept = []
    for option in options if isinstance(options, list) else []:
        if not isinstance(option, str):
            continue
        text = " ".join(option.lower().split()).rstrip(".")
        words = text.split()
        if not 1 <= len(words) <= MAX_WORDS or PUNCTUATION.search(text) or text in FILLER:
            continue
        if len(text) > MAX_LENGTH or any(len(word) > MAX_WORD_LENGTH for word in words) or CANT_DO.search(text):
            continue
        if VAGUE.search(text) or HIS_VOICE.search(text) or (cant is not None and cant.search(text)):
            continue
        if media in OTHER_KINDS and re.search(OTHER_KINDS[media], text):
            continue
        if any(text in other or other in text for other in kept):
            continue
        kept.append(text)
    return fit_texts(kept[:limit])


def names_of(title):
    """Return the ways a person would say a title, best first: no subtitle, no year.

    "The Bear: Season 2" is "the bear", or "bear". A name of more than two words, or
    with a very long one, isn't said at all.
    """
    head = re.split(r"\s+[:\u2013\u2014-]\s+|:\s*|\s+\(", (title or "").lower())[0]
    name = " ".join(PUNCTUATION.sub("", head).split())
    shortened = ARTICLE.sub("", name)
    found = [name] if name else []
    if shortened and shortened != name:
        found.append(shortened)
    return [each for each in found if len(each.split()) <= 2 and all(len(word) <= MAX_WORD_LENGTH for word in each.split())]


def short_name(media):
    """Return a title as a reply says it: up to two words before any colon, or None."""
    names = names_of(media.get("display_title") or media.get("title"))
    return names[0] if names else None


def say_with(title, *templates):
    """Fill the first template that fits one chip with a name of the title, or None.

    ``templates`` have a ``{}`` for the name, best first ("more like {}", "like {}").
    The whole name comes before a shortened one: "like the bear", not "more like bear".
    """
    for name in names_of(title):
        for template in templates:
            text = template.format(name)
            if len(text) <= MAX_LENGTH:
                return text
    return None


def more_like(media):
    """Say they want more of a title: "more like heat", or "more like it"."""
    media = media or {}
    return say_with(media.get("display_title") or media.get("title"), "more like {}", "like {}") or "more like it"


def kind_of(media):
    """Return the kind of a title's summary."""
    return (media.get("ref") or {}).get("media_type")


def title_replies(media):
    """Return what they'd say after a title's card, by where they stand on it."""
    state = media.get("user_state") or {}
    kind = kind_of(media)
    status = state.get("status")
    if status == "In progress":
        return ["watched one more" if kind in ("tv", "anime") else "finished it", "pause it"]
    if status == "Planning":
        return ["log it" if kind in ("movie", "music") else "start it", more_like(media)]
    if status in ("Paused", "Dropped"):
        return ["pick it back up", "drop it" if status == "Paused" else more_like(media)]
    if status or state.get("diary_count"):
        return ["log it again", more_like(media)]
    return ["plan it", "log it", more_like(media)]


# What they'd say next when they are low: warm, never a joke or a scare.
GENTLE = ("something warm", "just talk")
# Coprime with the number of pairs, so the pairs come round without repeating.
AFTER_STRIDE = 7


def after_words(seed):
    """Return two things to say after words that hold nothing: ways on he can really do.

    ``seed`` turns the pairs around, so two chats in a row don't end the same way.
    """
    pairs = list(combinations(AFTER_WORDS, 2))
    return as_replies(fit_texts(list(pairs[seed * AFTER_STRIDE % len(pairs)])))


def gentle():
    """Return the two things to say after words to someone who is low."""
    return as_replies(list(GENTLE))


def after_when(kind):
    """Return what they'd say after being told which month: the best, another kind."""
    return ["the best ones", OTHER_COUNTED.get(kind) or "just films"]


def after_count(kind, counted):
    """Return what they'd say after a count: the best of it, another kind, then when.

    Each is something he can do with the stretch just counted: the best of those titles,
    the same count for another kind, and the biggest month (year, for a longer one).
    ``counted`` says how long the stretch was; without it only another kind is offered.
    """
    if counted is None:
        return [OTHER_COUNTED.get(kind) or "just films"]
    when = WHICH_YEAR if counted.by_year else WHICH_MONTH if counted.months > 1 else None
    return [*after_when(kind), *([when] if when else [])]


def grid_replies(view, counted=None):
    """Return what they'd say after a grid or the wall of a count, by what it holds."""
    found = [(held.get("media") or {}) for held in view.get("titles") or []]
    kinds = {kind_of(media) for media in found} - {None}
    kind = next(iter(kinds)) if len(kinds) == 1 else None
    if view.get("dense"):
        return after_count(kind, counted)
    statuses = {(media.get("user_state") or {}).get("status") for media in found}
    status = next(iter(statuses)) if len(statuses) == 1 else None
    if status == "Planning":
        return ["pick one for me", *(["the short ones"] if kinds and kinds <= WATCHED else [])]
    if status == "In progress":
        return ["closest to done"]
    if status in ("Paused", "Dropped"):
        return ["pick one back up"]
    return ["which did i love", "my favorites"]


def suggest_replies(view):
    """Return what they'd say after suggestions: shorter, more of the first, funnier.

    "More like" the first names a title, so it leads somewhere; "funnier ones" is last
    because it is the one to go when the three are too wide for the row. Films and shows
    together are steered to one or the other, in the words shown while he was thinking:
    gone before they could be read, those were no use.
    """
    found = [(row.get("media") or {}) for row in view.get("suggestions") or []]
    kinds = {kind_of(media) for media in found} - {None}
    if len(kinds) > 1 and kinds & WATCHED:
        return ["a movie", "a show", "shorter ones"]
    top = more_like(found[0]) if found else "more like it"
    if kinds and kinds <= WATCHED:
        return ["shorter ones", top, "funnier ones"]
    return ["different ones", top]


def fallback(view, counted=None):
    """Return the replies built from what an answer shows (none when none fit)."""
    if view is None:
        return []
    kind = view["kind"]
    if kind == "title":
        texts = title_replies(view["title"]["media"])
    elif kind == "titles":
        texts = grid_replies(view, counted)
    elif kind == "suggest":
        texts = suggest_replies(view)
    elif kind == "list":
        texts = ["add something", "take one off"]
    else:
        return []
    return as_replies(fit_texts(texts))

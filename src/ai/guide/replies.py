"""The ready-made replies under his line: checked in code, built from what is on screen.

A reply is what the person would tap to say next, in their own words: one to four
lowercase words about the thing in front of them ("log it again", "more like heat",
"just the short ones", "which did i love most", "what about shows"), and something the
app can really do. Never a menu item ("my lists", "add to a list", "last year"). The
main model may offer some with its answer; each is checked here, and when none is fit
these are built from the view, so they name the title and fit the kind.
"""

import re

MAX_REPLIES = 3
MAX_WORDS = 4
MAX_WORD_LENGTH = 13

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

# Kinds watched, so "short" is a runtime and "funnier" is a genre.
WATCHED = frozenset({"movie", "tv", "anime"})
# What a person says to look at the other kind of what they watch.
OTHER_WATCHED = {"movie": "what about shows", "tv": "what about movies", "anime": "what about shows"}
# What to ask for next, by the kind of title that was put down.
WHAT_NEXT = {
    "movie": "what should i watch",
    "tv": "what should i watch",
    "anime": "what should i watch",
    "book": "what should i read",
    "manga": "what should i read",
    "comic": "what should i read",
    "game": "what should i play",
    "music": "something to listen to",
}

# What a suggestion's steering replies are, by kind of title and time of day: two chips
# for the hour, then two that always fit.
CORE = {
    "movies": ["something short", "new stuff"],
    "tv": ["something short", "new stuff"],
    "anime": ["short anime", "new this season"],
    "books": ["a quick read", "new release"],
    "games": ["something short", "new release"],
    "music": ["new music", "an album"],
    "all": ["a movie", "a show"],
}
BY_HOUR = {
    "morning": {
        "movies": ["feel good", "make me laugh"],
        "tv": ["something light", "make me laugh"],
        "anime": ["something light", "feel good"],
        "books": ["something light", "a page turner"],
        "games": ["something chill", "quick session"],
        "music": ["to wake up", "upbeat"],
        "all": ["something light", "feel good"],
    },
    "day": {
        "movies": ["feel good", "hidden gem"],
        "tv": ["a binge", "hidden gem"],
        "anime": ["a binge", "hidden gem"],
        "books": ["a page turner", "hidden gem"],
        "games": ["a long one", "hidden gem"],
        "music": ["to focus", "hidden gem"],
        "all": ["hidden gem", "feel good"],
    },
    "evening": {
        "movies": ["make me laugh", "hidden gem"],
        "tv": ["a binge", "make me laugh"],
        "anime": ["a binge", "hidden gem"],
        "books": ["a page turner", "hidden gem"],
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
    return as_replies([by_hour[0], core[0], core[1]])


def as_replies(texts):
    """Return plain texts as the replies the app decodes."""
    return [{"text": text} for text in texts]


def clean(options, *, media_type=None, limit=MAX_REPLIES):
    """Return the options fit to show: lowercase, 1 to 4 words, no repeats or filler."""
    media = media_name(media_type)
    kept = []
    for option in options if isinstance(options, list) else []:
        if not isinstance(option, str):
            continue
        text = " ".join(option.lower().split()).rstrip(".")
        words = text.split()
        if not 1 <= len(words) <= MAX_WORDS or PUNCTUATION.search(text) or text in FILLER:
            continue
        if any(len(word) > MAX_WORD_LENGTH for word in words) or CANT_DO.search(text):
            continue
        if media in OTHER_KINDS and re.search(OTHER_KINDS[media], text):
            continue
        if any(text in other or other in text for other in kept):
            continue
        kept.append(text)
    return kept[:limit]


def short_name(media):
    """Return a title as a reply says it: up to two words before any colon, or None."""
    name = (media.get("display_title") or media.get("title") or "").lower()
    name = re.split(r"\s+[:\u2013\u2014-]\s+|:\s*", name)[0]
    name = " ".join(PUNCTUATION.sub("", name).split())
    words = name.split()
    fits = 1 <= len(words) <= 2 and all(len(word) <= MAX_WORD_LENGTH for word in words)
    return name if fits else None


def more_like(media):
    """Say they want more of a title: "more like heat", or "something like it"."""
    name = short_name(media or {})
    return f"more like {name}" if name else "something like it"


def kind_of(media):
    """Return the kind of a title's summary."""
    return (media.get("ref") or {}).get("media_type")


def title_replies(media):
    """Return what they'd say after a title's card, by where they stand on it."""
    state = media.get("user_state") or {}
    kind = kind_of(media)
    status = state.get("status")
    if status == "In progress":
        return ["watched the next one" if kind in ("tv", "anime") else "finished it", "pause it"]
    if status == "Planning":
        return ["log it" if kind in ("movie", "music") else "start it", more_like(media)]
    if status in ("Paused", "Dropped"):
        return ["pick it back up", "drop it" if status == "Paused" else more_like(media)]
    if status or state.get("diary_count"):
        return ["log it again", more_like(media)]
    return ["plan it", "log it", more_like(media)]


def grid_replies(view):
    """Return what they'd say after a grid or the wall of a count, by what it holds."""
    found = [(held.get("media") or {}) for held in view.get("titles") or []]
    kinds = {kind_of(media) for media in found} - {None}
    kind = next(iter(kinds)) if len(kinds) == 1 else None
    if view.get("dense"):
        other = OTHER_WATCHED.get(kind) or (None if kind else "just the movies")
        return ["which did i love most", *([other] if other else [])]
    statuses = {(media.get("user_state") or {}).get("status") for media in found}
    status = next(iter(statuses)) if len(statuses) == 1 else None
    if status == "Planning":
        return ["what should i start", *(["just the short ones"] if kinds and kinds <= WATCHED else [])]
    if status == "In progress":
        return ["which is nearly done"]
    if status in ("Paused", "Dropped"):
        return ["pick one back up"]
    return ["which did i love most", "just my favorites"]


def suggest_replies(view):
    """Return what they'd say after suggestions: shorter, lighter, or more of one."""
    found = [(row.get("media") or {}) for row in view.get("suggestions") or []]
    kinds = {kind_of(media) for media in found} - {None}
    top = more_like(found[0]) if found else "something like it"
    if kinds and kinds <= WATCHED:
        return ["something shorter", "something funnier", top]
    return ["something different", top]


def fallback(view):
    """Return the replies built from what an answer shows (none when none fit)."""
    if view is None:
        return []
    kind = view["kind"]
    if kind == "title":
        texts = title_replies(view["title"]["media"])
    elif kind == "titles":
        texts = grid_replies(view)
    elif kind == "suggest":
        texts = suggest_replies(view)
    elif kind == "list":
        texts = ["add something", "take one off"]
    else:
        return []
    return as_replies(texts[:MAX_REPLIES])

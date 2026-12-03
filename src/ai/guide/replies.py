"""The ready-made replies under his line: checked in code, with a table as backup.

A reply is what the person would tap to say next, so it is one to four lowercase words
and something the app can really do (log it, rate it, plan it, drop it, a suggestion, a
look at their diary). The main model may offer some with its answer; each is checked
here, and when none is fit the table says what usually follows what is on screen. These
rules and tables are the ones measured in spine-notes/ai-chat/round-2/fast/RESULTS.md.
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

# What usually follows what is on screen, by the screen's kind.
AFTER = {
    "saved_log": ["something like it", "add to a list"],
    "card_unsaved": ["plan it", "log it", "something newer"],
    "card_tracked": ["log it again", "something like it"],
    "card_planned": ["log it", "something like it"],
    "card_planned_to_start": ["start it", "something like it"],
    "card_next": ["watched the next one", "pause it"],
    "card_going": ["finished it", "pause it"],
    "card_paused": ["pick it back up", "drop it"],
    "card_dropped": ["pick it back up", "something like it"],
    "progress_saved": ["whats next"],
    "stat": ["top rated", "last year"],
    "shelf_saved": ["what else is planned", "something new"],
    "list_made": ["add titles", "my lists"],
    "suggestions": ["newer", "shorter", "funnier"],
    "grid": ["my lists", "last year"],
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


def card_after(media):
    """Say which row of the table fits a title card, by where they stand on it."""
    state = media.get("user_state") or {}
    kind = (media.get("ref") or {}).get("media_type")
    status = state.get("status")
    if status == "In progress":
        return "card_next" if kind in ("tv", "anime") else "card_going"
    if status == "Planning":
        return "card_planned" if kind in ("movie", "music") else "card_planned_to_start"
    if status in ("Paused", "Dropped"):
        return f"card_{status.lower()}"
    return "card_tracked" if status or state.get("diary_count") else "card_unsaved"


def fallback(view):
    """Return the table's replies for what an answer shows (none when none fit)."""
    if view is None:
        return []
    kind = view["kind"]
    if kind == "title":
        return as_replies(AFTER[card_after(view["title"]["media"])])
    if kind == "titles":
        return as_replies(AFTER["stat" if view.get("dense") else "grid"])
    if kind == "suggest":
        return as_replies(AFTER["suggestions"])
    if kind == "list":
        return as_replies(AFTER["list_made"])
    return []

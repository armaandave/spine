"""Which title they mean when a name fits several, decided from the data.

The tool model reads a search and, by the app's rule never to guess, asks "which one?"
whenever a name fits more than one title. Most such names have a winner ("whiplash" is
the 2014 film), so the code marks it ``clear`` and the card with its green check is the
confirmation. A name with two famous owners ("dune", "little women", "the office") stays
a question, asked with the likeliest first and the ones nobody has heard of left out.
"""

import re
from dataclasses import dataclass

from ai.guide.replies import kind_of
from ai.tools import title_id
from app.providers.search_rank import normalize_search_text

# How many ratings a household-name title has, on the scale each kind's provider counts.
HOUSEHOLD = {
    "movie": 1000,
    "tv": 500,
    "anime": 5000,
    "manga": 5000,
    "game": 100,
    "book": 300,
    "comic": 300,
}
# A title with this share of a household name's ratings (or less) is one nobody has
# heard of, and one with this share or more is known.
OBSCURE = 0.05
KNOWN = 0.2
# The winner must be this many times as well known as every other title of the name.
DOMINANT = 10
# Kinds that have to have answered the search before a winner can be called.
MUST_ANSWER = ("movie", "tv", "anime", "game", "book")
# The most choices a question offers, and when it may offer more.
CHOICES = 4
MOST_CHOICES = 6
# The words people use for each kind of title ("the dune book", "the film").
KIND_WORDS = {
    "movie": ("movie", "film"),
    "tv": ("show", "series", "tv"),
    "book": ("book", "novel"),
    "game": ("game",),
    "anime": ("anime",),
    "manga": ("manga",),
    "comic": ("comic",),
    "music": ("album", "song"),
}
# Words that say they want a title other than the one he showed.
OTHER = re.compile(r"\b(different|other|another|else|wrong|not that)\b", re.IGNORECASE)
# What can stand between "all" and a name, what the titles of a name are called, and the
# words for all of them: "all three of the dune films", "both parts of dune", "the dune
# trilogy".
SMALL_WORDS = r"(?:(?:of|the|my|these|those|two|three|four|five|six|seven|eight|nine|ten|\d+)\s+)*"
ONES = rf"(?:{'|'.join(word for words in KIND_WORDS.values() for word in words)}|version|part|volume)s?"
ALL_OF_THEM = "movies|films|shows|books|novels|games|comics|albums|songs|trilogy|saga|franchise"
YEAR = re.compile(r"\b(?:19|20)\d{2}\b")


@dataclass
class Signal:
    """What a search says about one title: how well known, and whether it is the one."""

    fame: float
    # How many titles of the same name were found, this one included.
    same: int
    tracked: bool
    standing: int
    clear: bool = False
    # They named every title of the name it was searched by, so none is asked about.
    whole_set: bool = False


def name_of(row):
    """Return a title's name as searches compare them: no case, accents or marks."""
    return normalize_search_text(row.get("display_title") or row.get("title"))


def tracked(row):
    """Return whether they have this title: in their library, planning or diary."""
    state = row.get("user_state") or {}
    return bool(state.get("is_tracked") or state.get("diary_count") or state.get("status"))


def standing_of(row):
    """Rank what they did with a title: 0 in the middle of it, 1 planned, 2 logged."""
    state = row.get("user_state") or {}
    status = state.get("status")
    if status == "In progress":
        return 0
    if status == "Planning":
        return 1
    return 2 if tracked(row) else 3


def fame_of(row, votes):
    """Return how well known a title is: its ratings over a household name's, or 0."""
    household = HOUSEHOLD.get(kind_of(row))
    return (votes or 0) / household if household else 0.0


def names_them_all(name, said):
    """Return whether their words name every title of a name, and not one of them.

    "All the dune movies", "both dunes", "every version of dune" and "the dune trilogy"
    do. "Dune, both my kids loved it" names one.
    """
    name = re.escape(re.sub(r"^the\s+", "", name, flags=re.IGNORECASE))
    every = rf"\b(?:all|both|every|each)\s+{SMALL_WORDS}"
    pattern = rf"{every}(?:{name}(?:s\b|\s+{ONES})|{ONES}\s+of\s+{SMALL_WORDS}{name})|\b{name}\s+(?:{ALL_OF_THEM})\b"
    return re.search(pattern, said or "", re.IGNORECASE) is not None


def assess(query, rows, votes, *, complete, whole_set=False, originals=None):
    """Return a Signal for each search row by its id, calling the winner ``clear``.

    ``votes`` are the providers' rating counts by (source, kind, id), and ``originals``
    the original names of the titles that have another, by id. The winner is a title
    whose name is the query's exactly, and which is the only one of that name, or is ten
    times as well known as every other, while they have none of the others. ``complete``
    is whether the kinds that matter have all answered the search, and ``whole_set``
    whether they named all of them.
    """
    signals = {}
    for row in rows:
        ref = row.get("ref") or {}
        key = (ref.get("source"), ref.get("media_type"), str(ref.get("media_id")))
        signals[title_id(ref)] = Signal(
            fame=fame_of(row, votes.get(key)),
            same=1,
            tracked=tracked(row),
            standing=standing_of(row),
            whole_set=whole_set,
        )
    named = [signals[key] for key in called(normalize_search_text(query), rows, signals, originals or {})]
    for signal in named:
        signal.same = len(named)
    mark_winner(named, complete=complete)
    return signals


def called(wanted, rows, signals, originals):
    """Return the ids of the titles called this, in the app or originally.

    An original name ("Death Weekend", of The House by the Lake) counts when its title
    is at least as well known as any the app shows by that name.
    """
    shown = [title_id(row["ref"]) for row in rows if name_of(row) == wanted]
    known = max((signals[key].fame for key in shown), default=0.0)
    others = [title_id(row["ref"]) for row in rows if name_of(row) != wanted]
    return shown + [key for key in others if key in originals and normalize_search_text(originals[key]) == wanted and signals[key].fame >= known]


def mark_winner(named, *, complete):
    """Mark the one title of a name that is plainly the one, if there is one.

    A kind that hasn't answered could hold a rival nobody has seen yet, so with one
    missing only a title they have already (in their library, planning or diary) is
    the one: their own data says so, and the card is the check.
    """
    if not named:
        return
    top, *rivals = sorted(named, key=lambda signal: -signal.fame)
    if not rivals:
        top.clear = complete or top.tracked
        return
    if not (complete or top.tracked) or any(rival.tracked for rival in rivals):
        return
    if (top.fame >= KNOWN or top.tracked) and all(top.fame >= DOMINANT * rival.fame for rival in rivals):
        top.clear = True


def points_at(row, text):
    """Return whether their words point at this title: its year, kind or maker."""
    years = set(YEAR.findall(text))
    year = str(row.get("year") or str(row.get("release_date") or "")[:4])
    if year and year in years:
        return True
    lowered = text.lower()
    if set(re.findall(r"[a-z]+", lowered)) & set(KIND_WORDS.get(kind_of(row), ())):
        return True
    makers = [name if isinstance(name, str) else (name or {}).get("name") for name in row.get("made_by") or []]
    return any(maker and maker.lower() in lowered for maker in makers)


def arrange(options, rows, signals, text):
    """Order the options of a question by how likely each is, leaving out the unknown.

    In the middle of it first, then planned, then logged before, then the better known.
    A title nobody has heard of stays out unless their words point at it, or they asked
    for another one; two or more always remain, and four or so at most (six when more
    than four are known).
    """
    scored = []
    asked_other = bool(OTHER.search(text or ""))
    for index, option in enumerate(options):
        key = option.get("title") if isinstance(option, dict) else None
        signal, row = signals.get(key), rows.get(key)
        if signal is None or row is None:
            scored.append((9, 0.0, index, option, True))
            continue
        keep = signal.tracked or signal.fame >= OBSCURE or asked_other or points_at(row, text or "")
        scored.append((signal.standing, -signal.fame, index, option, keep))
    scored.sort(key=lambda entry: entry[:3])
    kept = [entry for entry in scored if entry[4]]
    if len(kept) < 2:
        kept = scored[:2]
    known = [entry for entry in kept if entry[0] < 3 or -entry[1] >= KNOWN]
    cap = MOST_CHOICES if len(known) > CHOICES else CHOICES
    return [entry[3] for entry in kept[:cap]]

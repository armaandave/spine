"""What to suggest tonight: picks that read as hand-chosen, not a shelf dump.

The first three posters differ on purpose. One is from their own planning (the shelf),
one is like something they loved lately (named, with the stars they gave it) and one is
what everyone is on this week; the rest follow the same way, and their words may ask for
just one of the three. Every title is out and can be watched, played or read now, is
recent (a title from their planning may be older, one at most and never first, unless
they ask for older things or name a period), is no sequel to something they haven't
seen (unless they put it on their planning), is well rated and has a reason of its own
that is true from their data. Everything comes from the database and
the provider pages already cached; a page not cached in time is left out, never guessed.
"""

import contextvars
import re
import threading
from collections import deque
from concurrent.futures import ThreadPoolExecutor
from concurrent.futures import wait as wait_futures
from dataclasses import dataclass, field
from datetime import date, datetime
from functools import cache
from time import monotonic
from types import SimpleNamespace

from django.apps import apps
from django.db import connection
from django.db.models import Count, Q

from ai.guide import bulk, discover, facts, named, notes
from api.serializers.common import synopsis_from_payload
from api.services.item_metadata import album_runtime_minutes
from app import user_calendar
from app.models import (
    DiaryEntry,
    Item,
    ItemCredit,
    ItemFilterFacet,
    MediaSeriesItem,
    MediaTypes,
)
from app.providers import services as provider_services
from lists import trending
from lists.featured import registry
from lists.models import CustomListItem
from streaming import services as streaming_services

SHELF, LOVED, WORLD = "shelf", "loved", "world"
SOURCES = (SHELF, LOVED, WORLD)
# The model's own names, for what they said it is for: they go ahead of every source.
NAMED = "named"
FOR_OCCASION = (NAMED, LOVED, SHELF, WORLD)
# The titles a suggestion offers: how few, and how many.
SUGGEST_MIN = 3
SUGGEST_MAX = 6
# How old a title is, for a set that was not asked for older things: the first three are
# from about the last YOUNG_YEARS years, and no more than one is older than OLD_YEARS.
YOUNG, MIDDLE, OLD = 0, 1, 2
YOUNG_YEARS = 5
OLD_YEARS = 10
# With no kind picked, a set is mixed: "watch" leads with films and shows, "read" with
# books. A kind that doesn't lead is one of the six at most, and no kind holds more than
# four (three when nothing leads), so a set is never all of one kind.
LEADING = {"watch": ("movie", "tv"), "read": ("book",)}
SIDE_MAX = 1
ONE_KIND_MAX = 4
ONE_KIND_MAX_OPEN = 3
# What counts as loved lately: this rating (stored out of ten), this many days back.
LOVED_RATING = 8
LOVED_DAYS = 120
LOVED_TITLES = 3
# The newest releases come first: nothing older than about this many years is offered
# unless they asked for older things or named a period (one title from their own
# planning may be older). What everyone is on this week is held to RECENT_YEARS.
RECENT_YEARS = 4
NEWER_YEARS = discover.NEWER_YEARS
NEWER_YEARS_DEFAULT = discover.NEWER_YEARS_DEFAULT
# How far down a planning title's score an older one goes, so it is never first.
OLDER_PENALTY = 10.0
# A film this young with nothing to stream, rent or buy yet is still in cinemas.
CINEMA_DAYS = 60
# A film this old is assumed to be watchable at home when no page says otherwise.
HOME_DAYS = 180
# How many of what everyone is on, and of one title's recommendations, are looked at.
WORLD_LOOK = 10
RECOMMENDED_LOOK = 6
# Older things they ask for come from the featured lists: a title on this many of them
# is one of the greats, this many are looked at, and they go ahead of this week's.
GREATS_LISTS = 2
GREATS_LOOK = 12
GREATS_BONUS = 2.0
# How long a pick waits for a title's provider page, in seconds, all pages together.
DETAIL_WAIT = 1.2
# How much longer the providers' own finds wait for their pages, to see what they
# follow, and how many more are read than wanted, for those that follow something.
SEQUEL_WAIT = 1.0
# How long a title with no year waits for its page to say one.
YEAR_WAIT = 1.0
SPARE_ROWS = 3
# From how long into a suggestion, in seconds, the providers' lists are looked at no
# further than the first: someone is waiting, and each look is up to ``discover.WAIT``.
LOOKS_BUDGET = 5.0
# Providers' recommendations come most relevant first: unrated ones only count this far.
UNRATED_TOP = 3
GOOD_IMDB = 6.8
GOOD_LETTERBOXD = 3.4
# The longest a film is that fits tonight: later is shorter, a weekend is longer.
LENGTH_TONIGHT = {"late": 105, "weeknight": 125, "weekend": 150}
# A length they ask for holds games, books and albums to what their providers say they
# take: a game's time to beat, a book's pages (a page takes PAGE_MINUTES to read), an
# album's tracks. One no provider gives a length for isn't offered blind: the model
# names the ones it knows are short and the provider confirms each (named.py).
LENGTHED = ("game", "book", "music")
PAGE_MINUTES = 1.5
# How long all the looking up of lengths has, from the start of a suggestion, in
# seconds: the pages of those held to a length and the model's names and their lookups.
# After it a suggestion goes on with what it knows. How many of a pool's are looked at.
LENGTH_BUDGET = 4.0
LENGTH_LOOK = 8
# How long the model's names and their lookups have, from when they are asked for: both
# take their own time at most, so names that came are never thrown away for their looks.
NAMED_WAIT = named.DEADLINE + named.LOOK_WAIT + 0.3
# The most kinds the model is asked to name titles of at once, the likeliest first.
NAMED_KINDS = 3
NAMED_ORDER = ("movie", "tv", "music", "book", "game", "anime", "manga", "comic")
# How long one provider page may take, for any kind of title, in seconds.
FETCH_PATIENCE = 4.0
# What a game, a book and an album take, said after the time: "about six hours to beat".
TAKES = {"game": "to beat", "book": "to read", "music": "long"}
# Statuses that say a title isn't news to them any more.
KNOWN_STATUSES = ("Completed", "Dropped", "In progress", "Paused")
SUGGESTED_TYPES = ("movie", "tv", "anime", "game", "book", "manga", "comic", "music")
# Roles whose other work is "like" what they loved: what the maker is called.
# The width of the line under a poster, and how long a title's name may be in it.
REASON_WIDTH = 34
# The kinds of reason a title can have: who made it, what comes next, what they gave a
# title like it, how long it has waited, who is on it, what it is like tonight. A set of
# picks says each kind once. A title with none has no reason: never its genre or year.
MAKER, NEXT, GAVE, LIKE, WAITING, EVERYONE, GREAT, MOOD = "maker", "next", "gave", "like", "waiting", "everyone", "great", "mood"
LENGTH = "length"
# A title this many days on their planning has waited long enough to say so.
LONG_WAIT = 60
# How a genre sounds as a mood. The first genre of a title in this order is what it is
# most; drama says least and comes last.
MOODS = {
    "comedy": "funny",
    "horror": "scary",
    "thriller": "tense",
    "crime": "mean",
    "mystery": "twisty",
    "romance": "tender",
    "science fiction": "strange",
    "sci-fi": "strange",
    "sci-fi & fantasy": "strange",
    "fantasy": "dreamy",
    "war": "grim",
    "war & politics": "grim",
    "western": "dusty",
    "animation": "bright",
    "family": "gentle",
    "documentary": "real",
    "music": "musical",
    "action": "loud",
    "action & adventure": "loud",
    "adventure": "big",
    "drama": "serious",
}
# How long a film that runs about a hundred minutes or more is said to run, by how
# many minutes it stays under.
A_HUNDRED = 100
LONGER = (
    (A_HUNDRED + 3, "a hundred minutes"),
    (115, "under two hours"),
    (125, "two hours"),
    (140, "over two hours"),
    (160, "two and a half hours"),
    (176, "close to three hours"),
)
SMALL_NUMBERS = (
    "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
    "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
)  # fmt: skip
TENS = ("", "", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety")
# A title that says it comes after another: "Part Two", "2", "Chapter 3", "3rd Season".
SEQUEL_WORDS = re.compile(
    r"(\b(part|chapter|vol\.?|volume|season)\s+(\d+|[ivx]+|two|three|four|five)\b"
    r"|\b(\d+(st|nd|rd|th)|second|third|final)\s+season\b|\s(\d|ii|iii|iv|v|vi)$)",
    re.IGNORECASE,
)
# What a provider's page says of a title that isn't out yet.
NOT_OUT = ("not yet aired", "not yet released", "upcoming", "announced", "planned", "in production", "post production", "rumored")
STREAMING = ("flatrate", "free", "ads")
HOME_OFFERS = (*STREAMING, "rent", "buy")
# The dates a provider's page may keep a title's first day under.
DATE_KEYS = ("release_date", "first_air_date", "start_date", "publish_date")
RUNTIME = re.compile(r"(?:(\d+)h)?\s*(?:(\d+)m)?")

_pool = ThreadPoolExecutor(max_workers=6, thread_name_prefix="guide-detail")
_named_pool = ThreadPoolExecutor(max_workers=2, thread_name_prefix="guide-named-asks")
_pending = {}
_lock = threading.Lock()


@dataclass
class Pick:
    """A title to offer, where it came from, and the true reasons it could give."""

    item: Item
    source: str
    # What could be said under its poster, best first: (kind of reason, the words).
    reasons: list = field(default_factory=list)
    score: float = 0.0
    where: str = ""
    # How well its length fits tonight, which puts the best of the first three first.
    tonight: float = 0.0
    # A title from their planning that is older than new releases are held to.
    older: bool = False
    # A title the model named for what they asked for: it fits it, not only the charts.
    named: bool = False
    # What else could be said of it once one reason is chosen: (kind, the words); and
    # the kind of the one that was.
    also: list = field(default_factory=list)
    because: str = ""


# The provider pages: cached for a day, fetched beside the turn.


def fetch(item):
    """Return a title's provider page, from cache or the provider; None if it fails."""
    try:
        # A rate limit is never waited out: nobody is waiting on this page but a turn.
        with provider_services.patience(FETCH_PATIENCE):
            return provider_services.get_media_metadata(item.media_type, item.media_id, item.source)
    except Exception:  # noqa: BLE001 - a page that can't be had is a pick left out.
        return None
    finally:
        connection.close()


def detail_later(item):
    """Start fetching a title's provider page once; return the fetch."""
    key = (item.source, item.media_type, item.media_id)
    with _lock:
        future = _pending.get(key)
        if future is None:
            future = _pool.submit(fetch, item)
            _pending[key] = future
            future.add_done_callback(lambda _done, key=key: _pending.pop(key, None))
    return future


def detail(item, wait=0.0):
    """Return a title's provider page, waiting up to ``wait`` seconds; or None.

    A book's or a game's page is only what ``bulk.prime`` read for it with the others:
    its provider is never asked for one title alone.
    """
    if bulk.covers(item):
        return bulk.page(item, wait)
    future = detail_later(item)
    try:
        return future.result(timeout=max(wait, 0.0))
    except Exception:  # noqa: BLE001 - not there yet: not known.
        return None


# The kinds whose pages the dry run of a rating or a log reads from their provider.
WARMED_KINDS = ("movie", "tv")
# A row is of the set when this many people rated it, next to the most rated row.
WARMED_SHARE = 0.1
# How long a dry run waits for pages still being fetched for it.
WARM_WAIT = 4.0


def warm_rows(rows, votes):
    """Start fetching the provider pages of the rows of a set; return the fetches.

    A set of eight films that were never opened costs eight page fetches inside the dry
    run, and the provider answers a few requests a second. The tool model takes a few
    seconds to write the eight changes: pages fetched in that time are cached when the
    dry run asks. Only the well-rated rows are fetched, since every page asked for here
    takes a turn from the ones the dry run needs.
    """
    keys = [(row.get("ref") or {}) for row in rows]
    counts = [votes.get((ref.get("source"), ref.get("media_type"), ref.get("media_id")), 0) for ref in keys]
    floor = max(counts, default=0) * WARMED_SHARE
    futures = []
    for ref, count in zip(keys, counts, strict=True):
        if ref.get("media_type") in WARMED_KINDS and ref.get("source") and ref.get("media_id") and count >= floor:
            futures.append(detail_later(SimpleNamespace(source=ref["source"], media_type=ref["media_type"], media_id=ref["media_id"])))
    return futures


def settle(futures, wait=WARM_WAIT):
    """Wait for these fetches to end, up to ``wait`` seconds, as the dry run starts."""
    wait_futures(futures, timeout=wait)


def release_of(page):
    """Return the day a provider's page says a title came out, or None."""
    page = page or {}
    details = page.get("details") or {}
    for value in (*(details.get(key) for key in DATE_KEYS), page.get("release_date")):
        day = day_of(value)
        if day is not None:
            return day
    return None


YEAR = re.compile(r"\b(1[5-9]\d\d|20\d\d)\b")


def year_of(page):
    """Return the year a provider's page says a title came out, or None."""
    day = release_of(page)
    if day is not None:
        return day.year
    details = (page or {}).get("details") or {}
    for key in (*DATE_KEYS, "original_release_date"):
        found = YEAR.search(str(details.get(key) or ""))
        if found:
            return int(found.group(1))
    return None


def not_out(page):
    """Return whether a provider's page says the title isn't out yet."""
    status = str(((page or {}).get("details") or {}).get("status") or "").lower()
    return status in NOT_OUT


@cache
def great_lists():
    """Return the keys of the featured lists that say what is great: all but charts.

    A chart says what is big this week, and a title on it is no great for that.
    """
    return frozenset(definition.key for definition in registry.all_definitions() if definition.kind != "chart")


# Their own data.


def known_keys(user):
    """Return the (source, kind, id) of every title they've logged or started."""
    keys = set()
    for source, kind, media_id in DiaryEntry.objects.filter(user=user).values_list("item__source", "item__media_type", "item__media_id"):
        keys.add((source, MediaTypes.TV.value if kind in (MediaTypes.SEASON.value, MediaTypes.EPISODE.value) else kind, media_id))
    for kind in SUGGESTED_TYPES:
        model = apps.get_model("app", kind)
        rows = model.objects.filter(user=user, status__in=KNOWN_STATUSES).values_list("item__source", "item__media_type", "item__media_id")
        keys.update(rows)
    return keys


def key_of(item):
    """Return the (source, kind, id) a title is known by."""
    return (item.source, item.media_type, item.media_id)


def record_minutes(item):
    """Return how long a title takes by its record: a film's run, a book's pages."""
    if item.runtime_minutes:
        return item.runtime_minutes
    if item.media_type == "book" and item.total_pages:
        return round(item.total_pages * PAGE_MINUTES)
    return None


def album_minutes(page):
    """Return an album's minutes from its page, or None unless every track says."""
    runtime = page.get("runtime")
    if isinstance(runtime, int) and runtime > 0:
        return runtime
    return album_runtime_minutes((page.get("music") or {}).get("representative_release"))


def minutes_of(item, page):
    """Return how long a title takes, from its record or else its provider page.

    A film runs minutes. A game takes its normal time to beat, a book its pages at
    PAGE_MINUTES each, an album its tracks: what their providers say, or None.
    """
    known = record_minutes(item)
    if known:
        return known
    page = page or {}
    details = page.get("details") or {}
    if item.media_type == "game":
        beat = page.get("time_to_beat") or details.get("time_to_beat") or {}
        seconds = next((beat[key] for key in ("normally", "hastily", "completely") if beat.get(key)), None)
        return max(round(seconds / 60), 1) if seconds else None
    if item.media_type == "book":
        pages = details.get("number_of_pages") or page.get("max_progress")
        return round(pages * PAGE_MINUTES) if isinstance(pages, int) and pages > 0 else None
    if item.media_type == "music":
        return album_minutes(page)
    text = details.get("runtime") or ""
    found = RUNTIME.fullmatch(text.strip())
    if found and (found.group(1) or found.group(2)):
        return int(found.group(1) or 0) * 60 + int(found.group(2) or 0)
    return None


def day_of(value):
    """Return a date from a stored or provider date, or None."""
    if isinstance(value, datetime):
        return value.date()
    if isinstance(value, date):
        return value
    try:
        return date.fromisoformat(str(value)[:10])
    except ValueError:
        return None


def same_work(one, other):
    """Return whether two titles are one work: a re-release, an edition, a deluxe."""
    first, second = (re.sub(r"\W+", " ", (item.title or "").lower()).strip() for item in (one, other))
    return len(first) >= 3 <= len(second) and (first.startswith(second) or second.startswith(first))


class Chooser:
    """Everything one suggestion needs about the person and tonight, read once."""

    def __init__(
        self, user, request, *, kinds, genres=None, max_minutes=None, classic=False, years=None, skip=(), offered=(), now=None, genre=None, mood=None, new=False, avoid=(), leading=(), said="", occasion="",
    ):
        """Read who they are and what they know; ``kinds`` are the kinds to offer.

        ``years`` is a period they named, (first year, last year), either may be None.
        ``genre`` is the guide's name for ``genres``, as they are stored; ``mood`` is a
        feeling they want, and ``new`` that they want what just came out. ``skip`` are
        titles they turned down, never offered; ``offered`` are the ones already shown,
        the latest first, which come back only when nothing new is left (``again``),
        the one shown longest ago first. ``leading``: the kinds a mixed set leads with.
        ``said`` is what they said, and ``occasion`` what they want it for or how it
        should feel ("cooking", "the plane", "with my mom"): the titles the model names
        for that come first (see ``for_occasion``), and a mood is one such feeling.
        """
        self.user, self.request = user, request
        self.kinds = [kind for kind in kinds if kind in user.get_enabled_media_types()]
        self.genres, self.max_minutes, self.classic, self.years = genres, max_minutes, classic, years
        self.genre, self.mood, self.new, self.avoid = genre, mood, new, tuple(avoid)
        self.said, self.occasion = said, occasion
        self.skip = set(skip)
        # How many suggestions back each title was shown: 0 is the latest.
        self.ago = {pk: place for place, pk in enumerate(dict.fromkeys(offered))}
        self.offered, self.again = set(self.ago), False
        self.leading, self.mixed = tuple(leading), True
        self.today = user_calendar.today(user)
        self.zone = user_calendar.calendar_tz(user)
        local = (now or user_calendar.now()).astimezone(self.zone)
        self.length = LENGTH_TONIGHT["late" if local.hour >= 21 else "weekend" if local.weekday() >= 5 else "weeknight"]
        self.deadline = monotonic() + DETAIL_WAIT
        self.lengths_by = monotonic() + LENGTH_BUDGET
        # Until when the providers' lists are looked at, and whether they were at all.
        self.looks_by, self.looked = monotonic() + LOOKS_BUDGET, False
        self._known = None
        self._fits = None
        # Every title the providers' discover found for this ask, as (source, kind, id).
        self.seen = set()
        # The model's names of short titles: the call, when it must be answered by, and
        # what the providers confirmed of them once it was.
        self._names, self.named_by, self._named = None, 0.0, None

    def age(self, pick):
        """Return how old a pick is: YOUNG, MIDDLE or OLD; with no year, MIDDLE."""
        item = pick.item
        year = item.release_year or (item.release_date.year if item.release_date else None)
        if year is None:
            return MIDDLE
        return YOUNG if year >= self.today.year - YOUNG_YEARS else OLD if year < self.today.year - OLD_YEARS else MIDDLE

    def tiered(self, only, like):
        """Return whether a set is held to young titles: no older ones were asked for.

        Older things asked for are classics, a period, a title to be like or only their
        own planning or the ones they loved.
        """
        return not (self.classic or self.years or like) and only in (None, WORLD)

    def enough(self, chosen, only, like):
        """Return whether a set has the titles it needs: three, no older ones counted.

        An older title is only ever the last of a set that has enough without it, unless
        the model named it for exactly what they asked.
        """
        counted = chosen if not self.tiered(only, like) else [pick for pick in chosen if pick.named or self.age(pick) != OLD]
        return len(counted) >= SUGGEST_MIN

    @property
    def blocked(self):
        """The titles not to offer: those turned down, and those shown unless spent."""
        return self.skip if self.again else self.skip | self.offered

    def rank(self, pick):
        """Order picks: those new to them first, best first; then those shown before.

        What was shown before comes back the one shown longest ago first.
        """
        place = self.ago.get(pick.item.pk)
        return (place is not None, -(place or 0), -pick.score)

    def most(self):
        """Return how many of each kind a set may hold: {kind: most}; none for one kind.

        With more than one kind asked for the set is mixed: the kinds that lead hold up
        to four of the six, any other kind one, and no kind is the whole set.
        """
        if len(self.kinds) < 2 or not self.mixed:
            return {}
        leading = [kind for kind in self.kinds if kind in self.leading]
        most = dict.fromkeys(self.kinds, ONE_KIND_MAX if leading else ONE_KIND_MAX_OPEN)
        most.update({kind: SIDE_MAX for kind in self.kinds if leading and kind not in leading})
        return most

    @property
    def known(self):
        """The titles they've logged or started, read when first needed."""
        if self._known is None:
            self._known = known_keys(self.user)
        return self._known

    def page(self, item, by=None):
        """Return a title's provider page if it comes in the time left, else None.

        ``by`` is a time of its own to wait until, in place of the usual one.
        """
        return detail(item, (by or self.deadline) - monotonic())

    def fetch_together(self, items):
        """Start all of these titles' pages at once, so their waits overlap.

        The books and the games among them are read by one request per provider, with
        the titles the model named when a length is asked for: its names are a request
        of their own, so they are waited for first (the budget for lengths bounds it).
        """
        if self.max_minutes and any(bulk.covers(item) for item in items):
            items = [*items, *(item for item, _ in self.named_titles())]
        bulk.prime(items)
        for item in items:
            detail(item)

    def allowed(self, item):
        """Return whether a title may be offered: new to them, of a kind asked for."""
        if item.pk in self.blocked or key_of(item) in self.known or item.media_type not in self.kinds:
            return False
        minutes = record_minutes(item) if self.max_minutes else None
        return not (minutes and minutes > self.max_minutes)

    def within(self, pools, extra=()):
        """Hold the games, books and albums of these pools to the length asked for.

        What a title takes is its record's, else its provider page's: the best ranked
        few of all the pools without a length on their record have their pages looked
        up together, with those of the ``extra`` titles the model named, and no later
        than the budget for lengths allows (a suggestion goes on with what it knows).
        A title not known to fit isn't offered blind; the ones the model names take
        their place (``named_picks``). Films and shows were held to the length by their
        own runtime and pass.
        """
        if not self.max_minutes:
            return pools
        held = [pick for picks in pools.values() for pick in picks if pick.item.media_type in LENGTHED]
        blank = sorted((pick for pick in held if record_minutes(pick.item) is None), key=self.rank)[:LENGTH_LOOK]
        wanted = [pick.item for pick in blank] + [item for item in extra if record_minutes(item) is None]
        if wanted:
            self.fetch_together(wanted)
        looked = {pick.item.pk for pick in blank}
        return {source: [pick for pick in picks if self.hold(pick, looked)] for source, picks in pools.items()}

    def hold(self, pick, looked):
        """Return whether a pick fits the length asked for, saying how long it takes."""
        item = pick.item
        if item.media_type not in LENGTHED:
            return True
        minutes = minutes_of(item, self.page(item, self.lengths_by) if item.pk in looked else None)
        if not minutes or minutes > self.max_minutes:
            return False
        if not any(kind == LENGTH for kind, _ in pick.reasons):
            pick.reasons = [*length_reason(item.media_type, minutes), *pick.reasons]
        return True

    @property
    def for_occasion(self):
        """Return whether they said what it is for or how it should feel, and not "new".

        "An album for cooking", "a book for the plane", "with my mom" and "something
        sad" are not in any chart: the titles the model names for exactly that come
        first, then their own, and the charts only fill what is left. What just came
        out is the charts' own, and a bare ask has no occasion.
        """
        return bool(self.occasion or self.mood) and not self.new

    def wanted(self):
        """Return what they want it for, in words, as the model is told; "" for none."""
        if not self.for_occasion:
            return ""
        return self.occasion or discover.MOODS[self.mood].wish

    def ask_names(self):
        """Start asking the model for the titles it knows by name, beside the rest.

        For what they want it for, and for a length among games, books and albums. It
        runs beside everything else a suggestion reads, so no suggestion waits on it
        past ``NAMED_WAIT``.
        """
        if not (self.max_minutes or self.for_occasion):
            return
        # Without an occasion only the kinds that a length holds are asked for.
        kinds = [kind for kind in NAMED_ORDER if kind in self.kinds and (kind in LENGTHED or self.for_occasion)][:NAMED_KINDS]
        asked = {kind: limit_words(kind, self.max_minutes) if self.max_minutes and kind in LENGTHED else "" for kind in kinds}
        if asked:
            self.named_by = monotonic() + NAMED_WAIT
            # In this suggestion's context, so its requests count with the others'.
            self._names = _named_pool.submit(contextvars.copy_context().run, named.candidates, self.user, self.request, asked, self.said, self.wanted())

    def held(self, pools, only, *, wide):
        """Hold the pools to the length asked for, and add the model's named titles."""
        found = self.named_titles() if only in (None, WORLD) else []
        pools = self.within(pools, [item for item, _ in found])
        if found:
            pools[WORLD] = [*pools[WORLD], *self.named_picks(found, wide=wide)]
        return pools

    def named_titles(self):
        """Return [(item, page)] of the titles the model named that providers have.

        A name is waited for only until ``named_by``: a model that fails or is late
        names none, and the rest of the suggestion stands as it was. They are stored,
        but their lengths are read afterwards, with the pool's, in ``within``.
        """
        if self._names is None:
            return []
        if self._named is None:
            try:
                found = self._names.result(timeout=max(self.named_by - monotonic(), 0))
            except Exception:  # noqa: BLE001 - names that fail or come late are left out.
                if self._names.done():
                    self._named = []
                return []
            items = discover.items_for([named.as_row(row) for row, _ in found])
            for item, (row, page) in zip(items, found, strict=True):
                year = year_of(page) or row.get("year")
                if year and not item.release_year:
                    item.release_year = year
                    Item.objects.filter(pk=item.pk, release_year__isnull=True).update(release_year=year)
            self._named = [(item, page) for item, (_, page) in zip(items, found, strict=True)]
        return self._named

    def named_picks(self, found, *, wide=False):
        """Return the named titles that fit what they asked, as picks.

        With a length: a title whose length its provider gives is kept when it fits.
        One it gives none for is kept too: the model named it as short and the provider
        has it. One it says is too long is out. A film or a show has to be out and to
        watch now, and no sequel to one they haven't seen. Older ones come with
        ``wide``, as the providers' do.
        """
        picks = []
        for place, (item, found_page) in enumerate(found):
            # A book's or a game's page is read with the rest, in bulk; the others came
            # with the search that found them.
            page = (self.page(item, self.lengths_by) if item.media_type in LENGTHED else None) or found_page
            minutes = minutes_of(item, page)
            fresh = self.fresh_enough(item)
            # What they want it for takes older named titles too, until enough are new.
            if (self.max_minutes and minutes and minutes > self.max_minutes) or not self.allowed(item) or not (fresh or wide or self.for_occasion):
                continue
            if item.media_type not in LENGTHED and (not self.watchable(item, page) or self.sequel_of_unseen(item, page)):
                continue
            reasons = length_reason(item.media_type, minutes) if minutes and self.max_minutes and item.media_type in LENGTHED else []
            picks.append(Pick(item, WORLD, reasons, (0.5 if fresh else -1.5) - place * 0.05, named=True))
        recent = [pick for pick in picks if self.age(pick) != OLD]
        # Enough of them are from the last ten years: the older ones are not named.
        return recent if self.for_occasion and not wide and len(recent) >= SUGGEST_MIN else picks

    def fits_genre(self, items):
        """Return the ids of these titles in the genres asked for (all if none).

        With genres to ``avoid`` (a feeling's), a title with any of them is out.
        """
        ids = [item.pk for item in items]
        if not self.genres:
            return set(ids)
        facets = ItemFilterFacet.objects.filter(item__in=ids, facet_type=ItemFilterFacet.FacetType.GENRE)
        fits = set(facets.filter(value__in=self.genres).values_list("item_id", flat=True))
        return fits - set(facets.filter(value__in=self.avoid).values_list("item_id", flat=True)) if self.avoid else fits

    # Whether a title is out, and how to watch it.

    def release(self, item, page):
        """Return when a title came out (a date), True when it is old enough, or None.

        A date wins, from the record or the provider's page; with none, a title from an
        earlier year is out and one from this year is only out when a rating says so.
        """
        day = item.release_date or release_of(page)
        if day is not None:
            return day
        if item.release_year and item.release_year < self.today.year:
            return True
        rated = item.imdb_rating is not None or item.letterboxd_rating is not None
        return True if rated and item.release_year == self.today.year else None

    def watchable(self, item, page, day=None):
        """Say how to watch a title now: "home", "cinemas", or "" when it can't yet.

        ``day`` is when it came out, when only a list of recommendations says so. A film
        needs a stream, rental or purchase in their country, or to be new enough that it
        is still in cinemas; a title no page has been read for needs to be old enough.
        """
        came = day or self.release(item, page)
        if came is None or not_out(page) or (isinstance(came, date) and came > self.today):
            return ""
        if item.media_type != "movie":
            return "home"
        age = (self.today - came).days if isinstance(came, date) else HOME_DAYS
        if page is not None:
            return "home" if self.offers(page) else "cinemas" if age <= CINEMA_DAYS else ""
        return "home" if age >= HOME_DAYS else ""

    def offers(self, page):
        """Return the ways to watch in their country: {"flatrate": [names], ...}."""
        region = streaming_services.effective_region(self.user, self.request) if self.user else None
        data = ((page or {}).get("providers") or {}).get(region) or {}
        return {kind: [row.get("provider_name") for row in data.get(kind) or [] if row.get("provider_name")] for kind in HOME_OFFERS if data.get(kind)}

    def service(self, page):
        """Name the service that streams it, theirs first, or "" when none is known."""
        region = streaming_services.effective_region(self.user, self.request)
        data = ((page or {}).get("providers") or {}).get(region) or {}
        mine = set(streaming_services.user_provider_ids(self.user))
        rows = [row for kind in STREAMING for row in data.get(kind) or []]
        rows = [row for row in rows if row.get("provider_id") in mine or row.get("provider_id") in streaming_services.MAJOR_PROVIDER_IDS]
        rows.sort(key=lambda row: (row.get("provider_id") not in mine, row.get("display_priority", 99)))
        return (rows[0].get("provider_name") or "").lower() if rows else ""

    # Sequels.

    def sequel_of_unseen(self, item, page):
        """Return whether a title follows one they haven't seen: the one just before it.

        Having seen the first of four isn't enough for the fourth: it picks up from the
        third, so the third has to be known. A title nothing is known of the series of
        counts when its own words say it is a later part ("2nd Season").
        """
        earlier = self.earlier(item, page)
        if earlier is None:
            return bool(SEQUEL_WORDS.search(item.title or ""))
        return bool(earlier) and earlier[-1] not in self.known

    def not_sequels(self, items):
        """Return these titles but the ones that follow a title they haven't seen.

        For what the providers' lists found, which nothing has read the page of: the
        pages are fetched together and given a moment, and a title whose page is not in
        time has only its own words to go by.
        """
        self.deadline = max(self.deadline, monotonic() + SEQUEL_WAIT)
        self.fetch_together(items)
        return [item for item in items if not self.sequel_of_unseen(item, self.page(item))]

    def earlier(self, item, page):
        """Return the keys of what comes before a title in its series, oldest first."""
        mine = MediaSeriesItem.objects.filter(item=item).first()
        if mine is not None:
            before = MediaSeriesItem.objects.filter(series_id=mine.series_id).exclude(item=item).select_related("item")
            ordered = sorted((row for row in before if (row.position or 0) < (mine.position or 0)), key=lambda row: row.position or 0)
            return [key_of(row.item) for row in ordered]
        details = (page or {}).get("details") or {}
        position = details.get("series_position")
        if item.media_type == "book" and isinstance(position, int | float) and position > 1:
            # A book's page says its place in its series, not the books before it: the
            # one just before it is not one they have read.
            return [(item.source, item.media_type, "before")]
        if not details.get("series_id"):
            return self.prequels(page)
        day = day_of(details.get("release_date"))
        found = []
        for name, entries in ((page or {}).get("related") or {}).items():
            if name == "recommendations":
                continue
            for entry in entries:
                came = day_of(entry.get("release_date"))
                if str(entry.get("media_id")) != str(item.media_id) and (day is None or (came and came < day)):
                    found.append((came or date.min, ("tmdb", item.media_type, str(entry.get("media_id")))))
        return [key for _, key in sorted(found)]

    @staticmethod
    def prequels(page):
        """Return the keys a provider's page names as coming before a title, or None.

        An anime's page says so ("Prequel"); with none, nothing is known of its series.
        """
        rows = ((page or {}).get("related") or {}).get("relations") or []
        found = [(row.get("source"), row.get("media_type"), str(row.get("media_id"))) for row in rows if row.get("relation") == "Prequel"]
        return found or None

    # How well a title fits tonight.

    def fit(self, item, page=None):
        """Score a title's length for tonight: nearer to the right length is higher."""
        minutes = minutes_of(item, page)
        if minutes is None or item.media_type != "movie":
            return 0.0
        return -abs(minutes - self.length) / 60

    # The three kinds of pick.

    def shelf(self):
        """Return their planning as picks: out, new to them, fitting tonight."""
        picks = []
        rows = []
        for kind in self.kinds:
            model = apps.get_model("app", kind)
            rows += [(row.item, row.created_at) for row in model.objects.filter(user=self.user, status="Planning").select_related("item")]
        fits = self.fits_genre([item for item, _ in rows])
        for item, added in rows:
            if not self.allowed(item) or item.pk not in fits:
                continue
            if not self.watchable(item, self.page(item) if self.release(item, None) is None else None):
                continue
            months = max((self.today - added.astimezone(self.zone).date()).days / 30, 0)
            tonight = self.fit(item)
            older = not self.fresh_enough(item)
            if older and (self.classic or self.years or self.new):
                # They asked for older things, a period it isn't in, or new releases.
                continue
            score = tonight + min(months, 12) * 0.05 - (OLDER_PENALTY if older else 0)
            picks.append(Pick(item, SHELF, self.shelf_reasons(item, added), score, tonight=tonight, older=older))
        return picks

    def shelf_reasons(self, item, added):
        """Return what to say of a planning title: how long it waited, if long."""
        days = (self.today - added.astimezone(self.zone).date()).days
        since = facts.month_of(added.astimezone(self.zone).date(), self.today)
        return [(WAITING, f"waiting since {since}")] if days > LONG_WAIT else []

    def world(self):
        """Return what everyone is on this week as picks, out and not a lost sequel."""
        lists, _ = trending.newest_lists()
        order = [item for kind in ["all", *self.kinds] for item in lists.get(kind, ())]
        floor = self.today.year - RECENT_YEARS
        picks, seen = [], set()
        asked_old = self.classic or self.years
        candidates = [
            item
            for item in dict.fromkeys(order)
            if self.allowed(item) and self.fresh_enough(item) and (asked_old or (item.release_year or 0) >= floor)
        ]
        fits = self.fits_genre(candidates)
        self.fetch_together(candidates[:WORLD_LOOK])
        for place, item in enumerate(candidates[:WORLD_LOOK]):
            if item.pk in seen or item.pk not in fits:
                continue
            seen.add(item.pk)
            page = self.page(item)
            how = self.watchable(item, page)
            if not how or self.sequel_of_unseen(item, page) or not self.good(item, place):
                continue
            service = self.service(page) if how == "home" else ""
            where = "in cinemas now" if how == "cinemas" else f"on {service}" if service else ""
            tonight = self.fit(item, page)
            picks.append(Pick(item, WORLD, self.world_reasons(place, where), tonight - place * 0.12 + (0.4 if where else 0), where, tonight))
        return picks

    def greats(self):
        """Return the greats of the period they asked for, or of all time, as picks.

        Only when they ask for older things. A title is one of the greats when several
        of the featured lists have it (AFI's 100, the 1001 lists, the awards); each is
        new to them, can be watched, and says which of those lists it is on.
        """
        if not (self.classic or self.years):
            return []
        first, last = self.years or (None, None)
        rows = Item.objects.filter(media_type__in=self.kinds, release_year__isnull=False)
        rows = rows.filter(**({"release_year__gte": first} if first else {}), **({"release_year__lte": last} if last else {}))
        great = Q(customlistitem__custom_list__featured_sync__key__in=great_lists())
        on_lists = Count("customlistitem__custom_list", filter=great, distinct=True)
        best = rows.annotate(lists=on_lists).filter(lists__gte=GREATS_LISTS).order_by("-lists", "-imdb_rating", "pk")
        candidates = [item for item in best[: GREATS_LOOK * 4] if self.allowed(item)]
        fits = self.fits_genre(candidates)
        candidates = [item for item in candidates if item.pk in fits][: GREATS_LOOK * 2]
        self.fetch_together(candidates)
        names = self.list_names(candidates)
        picks = []
        for item in candidates:
            page = self.page(item)
            how = self.watchable(item, page)
            if not how or self.sequel_of_unseen(item, page) or not self.good(item, 0):
                continue
            where = f"on {self.service(page)}" if how == "home" and self.service(page) else ""
            tonight = self.fit(item, page)
            lists = names[item.pk]
            reasons = [(GREAT, words) for words in (f"on {lists[0]}", f"on {len(lists)} lists of the greats", "one of the greats") if len(words) <= REASON_WIDTH]
            picks.append(Pick(item, WORLD, reasons, GREATS_BONUS + len(lists) * 0.2 + tonight + (0.4 if where else 0), where, tonight))
        return picks[:GREATS_LOOK]

    @staticmethod
    def list_names(items):
        """Return {item id: the featured lists it is on by name}, the smallest first."""
        rows = CustomListItem.objects.filter(item__in=items, custom_list__featured_sync__key__in=great_lists())
        rows = rows.annotate(size=Count("custom_list__customlistitem")).order_by("size", "custom_list__name")
        names = {item.pk: [] for item in items}
        for item_id, name in rows.values_list("item_id", "custom_list__name"):
            short = re.sub(r"\s*\([^)]*\)\s*$", "", name).strip()
            if short not in names[item_id]:
                names[item_id].append(short)
        return names

    @staticmethod
    def world_reasons(place, where):
        """Return what to say of a title big this week, best first."""
        place_words = ("the biggest one this week", "second biggest this week", "third biggest this week")
        found = [f"{where}, and big this week"] if where else []
        found.append(place_words[place] if place < len(place_words) else "everyone's on it this week")
        found += ["everyone's on it this week", "big this week"]
        return [(EVERYONE, words) for words in found if len(words) <= REASON_WIDTH]

    def loved_logs(self):
        """Return (Item, rating) of the kinds asked for that they rated high lately."""
        since = date.fromordinal(self.today.toordinal() - LOVED_DAYS)
        logs = facts.logged_since(self.user, since).filter(rating__gte=LOVED_RATING).select_related("item")
        best = {}
        for log in logs.order_by("consumed_at"):
            if log.item.media_type not in ("season", "episode"):
                best[log.item] = (log.rating, log.consumed_at)
        ranked = sorted(best.items(), key=lambda row: (-row[1][0], -row[1][1].timestamp()))
        return [(item, rating) for item, (rating, _) in ranked if item.media_type in self.kinds][:LOVED_TITLES]

    def loved(self, like=None):
        """Return picks like what they loved lately, each naming the one it is like."""
        rows = [like] if like else self.loved_logs()
        picks = []
        for rank, (item, rating) in enumerate(rows):
            picks += self.like(item, rating, rank)
        return picks

    def like(self, loved, rating, rank):
        """Return picks like one title: what comes next, its maker's work, its kind."""
        name = facts.name_of(loved)
        stars = facts.stars_of(rating) if rating is not None else None
        gave = [(GAVE, said(name, "you gave {} a " + stars))] if stars else []
        base = 1.0 - rank * 0.3
        picks = []
        for other in self.next_in_series(loved):
            then = [(NEXT, said(name, "the next one after {}", "next after {}", "after {}", fallback="the next one in the series"))]
            picks.append(Pick(other, LOVED, [*then, *gave], base + 0.3 + self.fit(other), tonight=self.fit(other)))
        for other, role in self.same_maker(loved):
            maker = [(MAKER, said(name, "{}, same " + role, "same " + role + " as {}", fallback=f"same {role} as one you loved"))]
            picks.append(Pick(other, LOVED, [*maker, *gave], base + 0.1 + self.fit(other), tonight=self.fit(other)))
        for place, other in enumerate(self.recommended(loved)):
            picks.append(Pick(other, LOVED, [*gave, (LIKE, said(name, "close to {}", "like {}", fallback="close to one you loved"))], base - place * 0.05 + self.fit(other), tonight=self.fit(other)))
        return picks

    def next_in_series(self, loved):
        """Return the title that follows one in its series, if out and new to them."""
        mine = MediaSeriesItem.objects.filter(item=loved).first()
        if mine is None:
            return []
        later = MediaSeriesItem.objects.filter(series_id=mine.series_id, position__gt=mine.position or 0).select_related("item").order_by("position")
        coming = [row.item for row in later if self.allowed(row.item) and self.fresh_enough(row.item) and self.watchable(row.item, None)]
        fits = self.fits_genre(coming)
        return [item for item in coming if item.pk in fits][:1]

    def same_maker(self, loved):
        """Return (Item, role) of others by whoever made a title, out and new."""
        credit = ItemCredit.objects.filter(item=loved, role__in=facts.MAKER_ROLES).order_by("order").first()
        if credit is None:
            return []
        same = Q(credits__person_source=credit.person_source, credits__person_id=credit.person_id, credits__role=credit.role)
        others = Item.objects.filter(same, media_type__in=self.kinds).exclude(pk=loved.pk).distinct()
        found = [
            other
            for other in others
            if self.allowed(other) and not same_work(loved, other) and self.fresh_enough(other) and self.good(other, 0) and self.watchable(other, None)
        ]
        fits = self.fits_genre(found)
        found = [other for other in found if other.pk in fits and not self.sequel_of_unseen(other, None)]
        return [(other, credit.role) for other in found][:2]

    def recommended(self, loved):
        """Return the provider's recommendations for a title that are good and new.

        Each is also read on its own page: one that follows something they haven't seen,
        or has no page in time to show it doesn't, is left out.
        """
        page = self.page(loved)
        rows = ((page or {}).get("related") or {}).get("recommendations") or []
        found = {item.media_id: item for item in Item.objects.filter(source="tmdb", media_type=loved.media_type, media_id__in=[str(row.get("media_id")) for row in rows])}
        kept = []
        for place, row in enumerate(rows):
            other = found.get(str(row.get("media_id")))
            came = day_of(row.get("release_date"))
            if other is None or not self.allowed(other) or same_work(loved, other) or not self.fresh_enough(other, day=came) or not self.good(other, place):
                continue
            if self.watchable(other, None, came):
                kept.append(other)
        fits = self.fits_genre(kept)
        kept = [other for other in kept if other.pk in fits][:RECOMMENDED_LOOK]
        self.fetch_together(kept)
        pages = {other.pk: self.page(other) for other in kept}
        return [other for other in kept if pages[other.pk] is not None and not self.sequel_of_unseen(other, pages[other.pk])]

    def discovered(self, want, *, lead=False, wide=False):
        """Return picks from the providers' own discover: well rated, recent first.

        For a feeling or what just came out, which the charts can't say, and for when
        their planning, what they loved and what everyone is on leave too few. Only the
        recent years are looked at, as deep as the list goes, until ``wide``: then the
        years widen too, so he is never empty-handed. With ``lead`` they go ahead of the
        charts' picks. Those shown before come after the rest, the longest ago first.
        """
        region = streaming_services.effective_region(self.user, self.request)
        ask = discover.Ask(
            kinds=tuple(self.kinds),
            genre=self.genre or "",
            mood=self.mood or "",
            max_minutes=self.max_minutes,
            new=self.new,
            classic=self.classic,
            years=self.years,
            region=region,
        )
        skipped = {key_of(item) for item in Item.objects.filter(pk__in=self.blocked)}
        found = {}
        stages = [stage for stage in discover.stages(ask, self.today) if wide or not stage.wider]
        late = min(monotonic() + discover.BUDGET, self.looks_by)
        # Every look, the years widening; then the widest, further down its list.
        for stage, pages in [*((stage, (1,)) for stage in stages), (stages[-1], discover.DEEP_PAGES)]:
            if self.looked and monotonic() > late:
                break
            self.looked = True
            for row in discover.rows(ask, stage, pages):
                self.seen.add(row.key)
                if row.key not in self.known and row.key not in skipped:
                    found.setdefault(row.key, row)
            if len(found) >= want:
                break
        back = self.shown_keys() if self.again else {}
        rows = sorted(found.values(), key=lambda row: (row.key in back, -back.get(row.key, 0)))
        # A few more than wanted, for any that follow something they haven't seen.
        items = self.not_sequels(discover.items_for(rows[: want + SPARE_ROWS]))[:want]
        picks = [Pick(item, WORLD, [], (1.0 if lead else -1.0) - place * 0.05) for place, item in enumerate(items)]
        if wide and len(picks) < want:
            picks += self.acclaimed(want - len(picks), exclude={pick.item.pk for pick in picks})
        return picks

    def shown_keys(self):
        """Return {(source, kind, id): how many suggestions back} for titles shown."""
        return {key_of(item): self.ago[item.pk] for item in Item.objects.filter(pk__in=self.ago)}

    def acclaimed(self, want, *, exclude=(), genres=None):
        """Return picks from the greats' featured lists, new to them, newest first.

        What the providers' own discover can't give (comics, a kind with no such genre):
        a title on any of the lists that say what is great (awards, best-of lists), new
        to them and out, never none.
        """
        great = Q(customlistitem__custom_list__featured_sync__key__in=great_lists())
        rows = Item.objects.filter(media_type__in=self.kinds, release_year__isnull=False, release_year__lte=self.today.year)
        rows = rows.annotate(lists=Count("customlistitem__custom_list", filter=great, distinct=True)).filter(lists__gte=1)
        found = [item for item in rows.order_by("-release_year", "-lists", "pk")[: want * 30] if self.allowed(item) and item.pk not in exclude]
        if genres:
            facets = ItemFilterFacet.objects.filter(item__in=found, facet_type=ItemFilterFacet.FacetType.GENRE, value__in=genres)
            fits = set(facets.values_list("item_id", flat=True))
        else:
            fits = self.fits_genre(found)
        found = [item for item in found if item.pk in fits]
        found.sort(key=lambda item: (item.pk in self.ago, -self.ago.get(item.pk, 0)))
        found = self.not_sequels(found[: want + SPARE_ROWS])[:want]
        return [Pick(item, WORLD, [], -2.0 - place * 0.05) for place, item in enumerate(found)]

    def stored(self, want):
        """Return picks from the books and albums the database holds a length of.

        For when a provider is out (Hardcover's daily cap) and too little else fits:
        the length on a title's own record, a book's pages, says it fits, with nothing
        asked of anyone. Those on the most lists first, the newest of them: a book that
        came out this week and is on none is one nobody has heard of.
        """
        kinds = [kind for kind in self.kinds if kind in LENGTHED]
        if want < 1 or not (self.max_minutes and kinds):
            return []
        fits = Q(media_type="book", total_pages__gt=0, total_pages__lte=int(self.max_minutes / PAGE_MINUTES)) | Q(runtime_minutes__gt=0, runtime_minutes__lte=self.max_minutes)
        rows = Item.objects.filter(fits, media_type__in=kinds, release_year__isnull=False, release_year__lte=self.today.year)
        rows = rows.annotate(lists=Count("customlistitem__custom_list", distinct=True)).order_by("-lists", "-release_year", "pk")
        found = [item for item in rows[: want * 30] if self.allowed(item) and self.fresh_enough(item)]
        found.sort(key=lambda item: (item.pk in self.ago, -self.ago.get(item.pk, 0)))
        found = self.not_sequels(found[: want + SPARE_ROWS])[:want]
        return [Pick(item, WORLD, [], -2.0 - place * 0.05) for place, item in enumerate(found)]

    def similar(self, like):
        """Return picks like a title from TMDB's own recommendations: well rated, out.

        For when the title's page had too few in time. Any age: the ask is for this one.
        """
        loved, rating = like
        name = facts.name_of(loved)
        gave = [(GAVE, said(name, "you gave {} a " + facts.stars_of(rating)))] if rating is not None else []
        rows = [row for row in discover.similar(loved.media_type, loved.media_id, self.today) if row.key not in self.known and row.key != key_of(loved)]
        items = [item for item in discover.items_for(rows[:SUGGEST_MAX * 2]) if self.allowed(item)]
        words = said(name, "close to {}", "like {}", fallback="close to one you loved")
        return [Pick(item, LOVED, [*gave, (LIKE, words)], 0.5 - place * 0.05) for place, item in enumerate(items)]

    def fresh_enough(self, item, *, day=None):
        """Return whether a title's age suits what they asked: new, a period, or any.

        A title whose record has no year is dated by ``day``, the provider's date for
        it; with none it isn't known to be new, so only older things asked for offer it.
        """
        found = item.release_date or day
        year = item.release_year or (found.year if found else None)
        if self.new:
            # What just came out: a date in the window, or this year when that is all.
            return (self.today - found).days <= discover.NEW_DAYS[0] if found else (year or 0) >= self.today.year
        if self.years is not None:
            first, last = self.years
            return year is not None and (first is None or year >= first) and (last is None or year <= last)
        if self.classic:
            return True
        return year is not None and year >= self.today.year - NEWER_YEARS.get(item.media_type, NEWER_YEARS_DEFAULT)

    @staticmethod
    def good(item, place):
        """Return whether a title is well rated, or unrated but near a list's top."""
        if item.imdb_rating is not None or item.letterboxd_rating is not None:
            return (item.imdb_rating or 0) >= GOOD_IMDB or (item.letterboxd_rating or 0) >= GOOD_LETTERBOXD
        return place < UNRATED_TOP


def choose(user, request, *, kinds, only=None, like=None, leading=(), **asked):
    """Return the picks to offer, the first three one of each kind: a list of Pick.

    ``only`` is one of SOURCES when their words ask for just that kind of pick, and
    ``like`` a (title, rating) when they name a title: then it is all like that title.
    Newer titles come first. What is new to them and recent is offered; once it has all
    been shown, what was shown and is recent comes back, the one shown longest ago
    first; only then is anything older looked at. It is never short while anything is
    left, and with no kind picked a set is not all of one kind unless nothing else is.
    """
    with bulk.suggestion():
        chooser = Chooser(user, request, kinds=kinds, leading=leading, **asked)
        if not like and only in (None, WORLD):
            chooser.ask_names()
        chosen = offer(chooser, only, like)
        if not chooser.enough(chosen, only, like) and chooser.offered:
            chooser.again = True
            chosen = offer(chooser, only, like)
        if not chooser.enough(chosen, only, like):
            chosen = offer(chooser, only, like, wide=True)
        if not chooser.enough(chosen, only, like) and chooser.most():
            chooser.mixed = False
            chosen = offer(chooser, only, like, wide=True)
        return chosen


def offer(chooser, only, like, *, wide=False):
    """Return one pass of picks from what the chooser may offer: see ``choose``.

    The new ones come first, the first three one of each kind; then those shown before,
    the longest ago first; then, with ``wide``, older things from the providers.
    """
    only = LOVED if like else only
    occasion = chooser.for_occasion and only in (None, WORLD) and not like
    pools = {
        SHELF: chooser.shelf() if only in (None, SHELF) else [],
        LOVED: chooser.loved(like) if only in (None, LOVED) else [],
        WORLD: chooser.greats() if only in (None, WORLD) else [],
    }
    # What everyone is on this week says nothing of what it is for: it is only for when
    # the model named nothing, and then it beats what nobody has heard of.
    if only in (None, WORLD) and not (occasion and chooser.named_titles()):
        pools[WORLD] += chooser.world()
    if like and len(pools[LOVED]) < SUGGEST_MIN:
        # Their page had too few: the provider's own recommendations fill in, any age.
        pools[LOVED] += chooser.similar(like)
    feeling = (chooser.mood or chooser.new) and not like
    if feeling and only in (None, WORLD):
        pools = felt(chooser, pools, occasion=occasion, wide=wide)
    pools = chooser.held(pools, only, wide=wide)
    most = chooser.most()
    tiered = chooser.tiered(only, like)
    if occasion:
        taken = {pick.item.pk for picks in pools.values() for pick in picks}
        chosen = for_occasion(chooser, pools, most, tiered=tiered)
    else:
        taken = set()
        ranked_by = {}
        for source in SOURCES:
            ranked = sorted((pick for pick in pools[source] if pick.item.pk not in taken), key=chooser.rank)
            ranked = [pick for pick in ranked if not (pick.item.pk in taken or taken.add(pick.item.pk))]
            ranked_by[source] = one_older(ranked) if source == SHELF else ranked
        chosen = assemble(chooser, ranked_by, most, tiered=tiered)
    if not chooser.enough(chosen, only, like) and only in (None, WORLD) and not feeling:
        # Too little fits what they asked: the providers' own good titles fill in, and
        # for "like this" the greats of what the title is.
        want = SUGGEST_MAX - len(chosen)
        if like:
            more = chooser.acclaimed(want, genres=genres_of_like(like)) if wide else []
        else:
            more = chooser.discovered(want, wide=wide)
            more += chooser.stored(want - len(more))
        more = chooser.within({WORLD: more})[WORLD]
        chosen = fill(chosen, sorted((pick for pick in more if pick.item.pk not in taken), key=chooser.rank), most)
    chosen = chosen if occasion else shaped(chooser, chosen, tiered)
    chosen = assign(describe(not_older_first(speakable_first(chooser, dated(chooser, chosen), tiered=tiered))))
    return with_a_reason(chosen) if occasion else chosen


def felt(chooser, pools, *, occasion, wide):
    """Return the pools for a feeling or for what just came out, which no chart can say.

    Three titles named for exactly that feeling are the whole set: their own rows only
    know genres, and the providers' lists would only fill the row with what he can say
    nothing of. Else it is what the providers find for it, and of their own only that.
    """
    if occasion and len(chooser.named_picks(chooser.named_titles(), wide=wide)) >= SUGGEST_MIN:
        return {SHELF: [], LOVED: [], WORLD: []}
    found = {**pools, WORLD: chooser.discovered(SUGGEST_MAX, lead=True, wide=wide)}
    if chooser.mood and chooser.seen:
        for source in (SHELF, LOVED):
            found[source] = [pick for pick in pools[source] if key_of(pick.item) in chooser.seen]
    return found


def assemble(chooser, ranked_by, most, *, tiered):
    """Return the set from each source's ranked picks: new to them before shown ones.

    Held to young titles (``tiered``) it takes those from about the last five years
    first, the unshown ones and then those shown before, the longest ago first: only
    when they run out come the middle years, and an older title is the very last. The
    first three are one of each kind, the best fit for tonight first (see ``blend``).
    """
    ages = (YOUNG, MIDDLE, OLD) if tiered else (None,)
    chosen = []
    for age in ages:
        tier = {source: [pick for pick in picks if age is None or chooser.age(pick) == age] for source, picks in ranked_by.items()}
        queues = {source: deque(pick for pick in picks if pick.item.pk not in chooser.ago) for source, picks in tier.items()}
        back = sorted((pick for picks in tier.values() for pick in picks if pick.item.pk in chooser.ago), key=chooser.rank)
        if not chosen:
            chosen = blend(queues, most)
        else:
            chosen = fill(chosen, sorted((pick for queue in queues.values() for pick in queue), key=chooser.rank), most)
        chosen = fill(chosen, back, most)
    return chosen


def for_occasion(chooser, pools, most, *, tiered):
    """Return the set for what they said it is for: their words first, the charts last.

    The titles the model named for exactly that come first, the newest first: before
    anything of their own, and before every title of the charts, which only fill what is
    left. With three or more of them new, only one older than ten years is named and it
    comes after the new; with fewer, the older ones are named too, for the new ones
    would not make a row. After the named come the titles like what they loved lately
    and their planning, then the charts' own, the recent ones first (those shown before
    after the new ones, the longest ago first); an older one only when nothing else is
    left.
    """
    by_source = {
        NAMED: [pick for pick in pools[WORLD] if pick.named],
        LOVED: pools[LOVED],
        SHELF: pools[SHELF],
        WORLD: [pick for pick in pools[WORLD] if not pick.named],
    }

    def age_of(pick):
        return chooser.age(pick) if tiered else MIDDLE

    seen, ordered = set(), {}
    for source in FOR_OCCASION:
        ranked = sorted(by_source[source], key=lambda pick: (age_of(pick), chooser.rank(pick)))
        ordered[source] = [pick for pick in ranked if not (pick.item.pk in seen or seen.add(pick.item.pk))]
    new = [pick for pick in ordered[NAMED] if age_of(pick) != OLD]
    older = [pick for pick in ordered[NAMED] if age_of(pick) == OLD]
    chosen = fill([], [*new, *(older[:1] if len(new) >= SUGGEST_MIN else older)], most)
    rest = [pick for source in (LOVED, SHELF, WORLD) for pick in ordered[source]]
    chosen = fill(chosen, [pick for pick in rest if age_of(pick) != OLD], most)
    return fill(chosen, [pick for pick in rest if age_of(pick) == OLD][: max(1, SUGGEST_MIN - len(chosen))], most)


def synopsis_of(page):
    """Return what a provider's page says a title is about, a sentence or two, or "".

    It is what the voice has to say something true of a title it doesn't know by heart.
    """
    return notes.overview_of({"overview": synopsis_from_payload(page or {}) or ""})


def speakable(chooser, pick):
    """Return whether there is something real to say of a pick: one he can talk about.

    One they named or have of their own, one with a reason of its own, or one whose page
    says what it is about. Not a title that is only big this week or only "serious" with
    nothing else known of it, which he could say nothing true of.
    """
    return pick.named or pick.source != WORLD or any(kind not in (EVERYONE, MOOD) for kind, _ in pick.reasons) or bool(synopsis_of(chooser.page(pick.item)))


def speakable_first(chooser, picks, *, tiered):
    """Put first the first title there is something real to say of: he names it.

    Never a title that is only big this week when another has more to say. The first of
    the first's own age goes first; with none of that age, the first of the other
    recent years. An older title never jumps ahead of a younger one.
    """
    if not picks:
        return picks
    first = chooser.age(picks[0]) if tiered else None
    for ages in ((first,), (YOUNG, MIDDLE)) if tiered else ((None,),):
        found = next((place for place, pick in enumerate(picks) if (not tiered or chooser.age(pick) in ages) and speakable(chooser, pick)), None)
        if found is not None:
            if found:
                picks.insert(0, picks.pop(found))
            break
    return picks


def with_a_reason(picks):
    """Return the set without a chart title that has no reason, while three remain.

    Three good ones are better than six: under the poster of a title of the charts that
    has nothing true to say stands nothing at all. Only the charts' own: a title they
    named or have of their own is there for itself.
    """
    kept = [pick for pick in picks if pick.named or pick.source != WORLD or pick.reasons[0]]
    return kept if len(kept) >= SUGGEST_MIN else picks


def shaped(chooser, chosen, tiered):
    """Order a set young first and older last, with no more than one older title.

    A set held to young titles puts those from about the last five years first, then the
    middle years, and then at most one title older than ten: more only when the set
    would not have three without them.
    """
    if not tiered:
        return chosen
    by_age = {age: [pick for pick in chosen if chooser.age(pick) == age] for age in (YOUNG, MIDDLE, OLD)}
    older = max(1, SUGGEST_MIN - len(by_age[YOUNG]) - len(by_age[MIDDLE]))
    return [*by_age[YOUNG], *by_age[MIDDLE], *by_age[OLD][:older]]


def dated(chooser, picks):
    """Give every title offered a year, from its page when its record has none.

    The year is kept on the record, so the next look needn't ask. A title no page can
    date is left out while the others are enough.
    """
    undated = [pick for pick in picks if not (pick.item.release_year or pick.item.release_date)]
    if not undated:
        return picks
    chooser.deadline = max(chooser.deadline, monotonic() + YEAR_WAIT)
    chooser.fetch_together([pick.item for pick in undated])
    unknown = []
    for pick in undated:
        year = year_of(chooser.page(pick.item))
        if year is None:
            unknown.append(pick)
            continue
        pick.item.release_year = year
        Item.objects.filter(pk=pick.item.pk, release_year__isnull=True).update(release_year=year)
    kept = [pick for pick in picks if pick not in unknown]
    return kept if len(kept) >= SUGGEST_MIN else picks


def genres_of_like(like):
    """Return the stored genres of the title they want more like, or None."""
    names = ItemFilterFacet.objects.filter(item=like[0], facet_type=ItemFilterFacet.FacetType.GENRE).values_list("value", flat=True)
    return list(names) or None


def blend(queues, most=None):
    """Order picks: the first three one of each kind, the best fit for tonight first.

    ``most`` is how many of a kind of title a set may hold: a title the set has no room
    for is passed over.
    """
    most = most or {}
    picks = []

    def take(source):
        while queues[source]:
            pick = queues[source].popleft()
            if room(picks, pick, most):
                picks.append(pick)
                return

    for lead in sorted((queue[0] for queue in queues.values() if queue), key=lambda pick: (-pick.tonight, SOURCES.index(pick.source))):
        take(lead.source)
    while len(picks) < SUGGEST_MAX and any(queues.values()):
        for source in SOURCES:
            if len(picks) < SUGGEST_MAX:
                take(source)
    return picks


def fill(picks, more, most):
    """Add these picks, in their order, to a set that has room: see ``blend``."""
    for pick in more:
        if len(picks) < SUGGEST_MAX and room(picks, pick, most):
            picks.append(pick)
    return picks


def room(picks, pick, most):
    """Return whether a set has room for one more title of this pick's kind."""
    kind = pick.item.media_type
    return sum(1 for held in picks if held.item.media_type == kind) < most.get(kind, SUGGEST_MAX)


def one_older(queue):
    """Return the queue with at most one older title, after the new ones."""
    older = [pick for pick in queue if pick.older]
    return [pick for pick in queue if not pick.older] + older[:1]


def not_older_first(picks):
    """Put an older title from their planning second, never first."""
    if len(picks) > 1 and picks[0].older:
        picks[0], picks[1] = picks[1], picks[0]
    return picks


def number_words(number):
    """Say a whole number under a hundred in words: "ninety", "eighty-five"."""
    if number < len(SMALL_NUMBERS):
        return SMALL_NUMBERS[number]
    tens, ones = divmod(number, 10)
    return TENS[tens] + (f"-{SMALL_NUMBERS[ones]}" if ones else "")


def length_words(minutes):
    """Say how long a film runs: "ninety minutes", "under two hours"."""
    if minutes < A_HUNDRED - 2:
        return f"{number_words(max(5 * round(minutes / 5), 5))} minutes"
    for limit, words in LONGER:
        if minutes < limit:
            return words
    return "three hours"


def span_words(minutes):
    """Say how long a game, book or album takes: "forty minutes", "about six hours"."""
    if minutes < A_HUNDRED - 2:
        return length_words(minutes)
    hours = round(minutes / 60)
    return f"about {number_words(hours)} hours" if hours < A_HUNDRED else "over a hundred hours"


def length_reason(kind, minutes):
    """Return what a title takes as a reason under its poster, [] when it won't fit."""
    words = f"{span_words(minutes)} {TAKES[kind]}"
    return [(LENGTH, words)] if len(words) <= REASON_WIDTH else []


def limit_words(kind, minutes):
    """Say a limit in its kind's own unit, for the model: "5 hours at most"."""
    if kind == "game":
        return f"{max(round(minutes / 60), 1)} hours at most to finish"
    if kind == "book":
        return f"{max(round(minutes / PAGE_MINUTES), 1)} pages at most"
    return f"{minutes} minutes at most"


def said(name, *templates, fallback=None):
    """Say a reason with a title's name in it: the first way that fits under a poster.

    Each template has the name where ``{}`` is. A name too long for all of them is cut
    to its first part ("dune: part two" is "dune") and tried again; with no way that
    fits there are the ``fallback`` words, or no reason of this kind (None).
    """
    for cut in (name, name.split(":")[0].strip()):
        for template in templates:
            words = template.format(cut)
            if len(words) <= REASON_WIDTH:
                return words
    return fallback


def genres_of(items):
    """Return {item id: its genres, lowercased, the ones that say most first}."""
    rows = ItemFilterFacet.objects.filter(item__in=items, facet_type=ItemFilterFacet.FacetType.GENRE)
    found = {item.pk: [] for item in items}
    for item_id, value in rows.values_list("item_id", "value"):
        found[item_id].append(value.lower())
    order = list(MOODS)
    return {pk: sorted(set(names), key=lambda name: order.index(name) if name in order else len(order)) for pk, names in found.items()}


def mood_of(item, genres):
    """Say what a title is like tonight: how long it runs and how it feels, or None."""
    adjectives = list(dict.fromkeys(MOODS[name] for name in genres if name in MOODS))
    adjectives = [word for word in adjectives if word != MOODS["drama"]] or adjectives
    if not adjectives:
        return None
    feels = [" and ".join(adjectives[:2]), adjectives[0]]
    runs = length_words(item.runtime_minutes) if item.media_type == "movie" and item.runtime_minutes else ""
    options = [f"{runs}, {feel}" for feel in feels] if runs else []
    return next((words for words in [*options, *feels] if len(words) <= REASON_WIDTH), None)


def describe(picks):
    """Add what each pick is like tonight to what could be said of it.

    It comes last: who made it, how long it has waited and who is on it say more of why
    this one for them. A title with none of those and no feel has no reason, because
    its genre and year are on its poster and say nothing of why this one.
    """
    items = [pick.item for pick in picks]
    genres = genres_of(items)
    for pick in picks:
        extra = [(MOOD, mood_of(pick.item, genres.get(pick.item.pk, [])))]
        pick.reasons = [(kind, words) for kind, words in [*pick.reasons, *extra] if words]
    return picks


def assign(picks):
    """Give each pick the first of its reasons that no other pick says the same way.

    A set says each kind of reason once (who made it, how long it waited, who is on
    it, what it is like tonight), and no two the same words: a pick whose reasons are
    all taken has none.
    """
    kinds, used = set(), set()
    for pick in picks:
        free = [(kind, words) for kind, words in pick.reasons if words.lower() not in used]
        chosen = next(((kind, words) for kind, words in free if kind not in kinds), free[0] if free else (None, ""))
        kinds.add(chosen[0])
        used.add(chosen[1].lower())
        pick.also = [(kind, words) for kind, words in pick.reasons if words and words != chosen[1]]
        pick.because = chosen[0]
        pick.reasons = [chosen[1]]
    return picks

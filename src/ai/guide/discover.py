"""The providers' own discover: good titles, recent first, for when little else fits.

What they planned, what they loved lately and what everyone is on can leave nothing for
"something scary" or "a short funny show". He is never empty-handed: the provider is
asked for well rated titles of that genre and mood, the last several years first, and
the years widen before the list does. Each ask is cached for a day, and a provider that
is slow or down is left out for this turn: the turn never waits on it for long.
"""

import hashlib
import json
import logging
from concurrent.futures import ThreadPoolExecutor, wait
from dataclasses import dataclass
from datetime import date, timedelta
from itertools import chain, zip_longest

from django.conf import settings
from django.core.cache import cache
from django.db import connection

from ai.guide import bulk
from app.mixins import collect_external_rating_item_ids
from app.models import Item, ItemFilterFacet
from app.providers import services, tmdb

logger = logging.getLogger(__name__)

CACHE_DAY = 60 * 60 * 24
CACHE_KEY = "guide:discover:v1:"
# How long a turn waits for all the providers it asked in one look, in seconds. A late
# answer is still cached for the next ask. All the looks of one suggestion together
# are held to BUDGET.
WAIT = 2.5
BUDGET = 4.0
REQUEST_TIMEOUT = 2.5
# How long a provider's list may take to come, in the background: a late answer is
# cached for the next ask. And how long one asking of a list keeps the others off it.
ASK_PATIENCE = 8.0
ASKING = 10
# How far back "just came out" goes, and then how far when that finds too little.
NEW_DAYS = (183, 548)
# How many years back the first look goes, and the second.
RECENT_YEARS = (8, 20)
# When every look found too few, the widest goes through these pages of its list too.
DEEP_PAGES = (2, 3, 4)
# How many years back a kind's titles still count as recent, and for any other kind.
NEWER_YEARS = {"book": 20, "manga": 15, "comic": 15, "music": 15, "game": 10}
NEWER_YEARS_DEFAULT = 8
# What a title needs to be offered: how many people rated it, and how well, for a film
# and for a show. Wider looks ask for more, since an old title has had time to earn it.
BARS = {
    "recent": {"movie": (400, 6.6), "tv": (150, 7.0)},
    "older": {"movie": (1000, 6.9), "tv": (300, 7.2)},
    "any": {"movie": (2500, 7.2), "tv": (800, 7.5)},
    "new": {"movie": (20, 6.0), "tv": (10, 6.5)},
}

# The guide's genres as TMDB names them for films and for shows, by its ids. A show with
# no genre of that kind is found by what it is tagged instead.
FILM_GENRES = {
    "comedy": "35",
    "horror": "27",
    "romance": "10749",
    "thriller": "53|9648|80",
    "action": "28",
    "sci-fi": "878",
    "fantasy": "14",
    "animation": "16",
    "documentary": "99",
    "drama": "18",
    "crime": "80",
    "family": "10751",
    "war": "10752",
    "western": "37",
    "history": "36",
    "music": "10402",
}
SHOW_GENRES = {
    "comedy": "35",
    "thriller": "9648|80",
    "action": "10759",
    "sci-fi": "10765",
    "fantasy": "10765",
    "animation": "16",
    "documentary": "99",
    "drama": "18",
    "crime": "80",
    "family": "10751",
    "war": "10768",
    "western": "37",
}
SHOW_KEYWORDS = {"horror": "315058", "romance": "9840", "history": "282633", "music": "283297"}


@dataclass(frozen=True)
class Mood:
    """What a feeling asks for: genres and tags for a film and a show, and a rating.

    ``names`` and ``avoid`` are the same in the names genres are stored under, to hold
    what they planned and loved lately to it: a title has one of the first and none of
    the second.
    """

    film: str
    show: str
    names: tuple
    avoid: tuple = ()
    keywords: str = ""
    rated: str = ""
    # TMDB genres that don't fit the feeling, left out.
    without: str = ""
    # What they want, as he would say it.
    wish: str = ""


# A feeling they want to have, as TMDB's genres and tags say it.
MOODS = {
    "sad": Mood(
        "18|10749",
        "18",
        ("Drama", "Romance"),
        ("Comedy", "Action", "Action & Adventure", "Adventure", "Animation", "Horror", "Fantasy", "Science Fiction", "Sci-Fi & Fantasy", "Kids", "Family"),
        keywords="156924|9872|370245",
        without="35|28|12|16|27|14|878|10751|10759|10762|10765",
        wish="a good cry",
    ),
    "feel_good": Mood(
        "35|10751|10749|10402",
        "35|10751",
        ("Comedy", "Family", "Romance", "Music"),
        ("Horror", "Thriller", "War", "Crime", "Mystery"),
        keywords="383896|275276|319357",
        without="27|53|10752|80|9648",
        wish="something that feels good",
    ),
    "family": Mood(
        "35|10751|16|10749",
        "35|10751|16",
        ("Comedy", "Family", "Animation", "Kids", "Romance"),
        ("Horror", "Thriller", "Crime", "War", "Mystery", "Action", "Action & Adventure", "Science Fiction", "Sci-Fi & Fantasy", "War & Politics"),
        rated="PG-13",
        without="27|53|80|10752|9648|28|878|10759|10765|10768",
        wish="something for the whole family",
    ),
    "mind_bending": Mood(
        "878|9648|53",
        "10765|9648",
        ("Science Fiction", "Sci-Fi & Fantasy", "Mystery", "Thriller"),
        ("Family", "Kids", "Animation"),
        keywords="362567|374835|12565|275311|373440|326438|3307|10854|243230|174089|231173",
        without="10751|10762|16",
        wish="something that bends the mind",
    ),
}

# The other providers' genres for the guide's, where they have one.
ANIME_GENRES = {
    "comedy": "Comedy",
    "horror": "Horror",
    "romance": "Romance",
    "thriller": "Suspense",
    "action": "Action",
    "sci-fi": "Sci-Fi",
    "fantasy": "Fantasy",
    "drama": "Drama",
    "history": "Historical",
    "music": "Music",
}
GAME_GENRES = {"action": "Shooter", "fantasy": "Role-playing (RPG)", "music": "Music"}
BOOK_GENRES = {
    "comedy": "Humor",
    "horror": "Horror",
    "romance": "Romance",
    "thriller": "Thriller",
    "sci-fi": "Science fiction",
    "fantasy": "Fantasy",
    "history": "History",
    "crime": "Crime",
    "war": "War",
}
TMDB_KINDS = ("movie", "tv")

_pool = ThreadPoolExecutor(max_workers=6, thread_name_prefix="guide-discover")


@dataclass(frozen=True)
class Ask:
    """What they want: kinds, a genre or mood, a length, new things, a period."""

    kinds: tuple = ()
    genre: str = ""
    mood: str = ""
    max_minutes: int | None = None
    new: bool = False
    classic: bool = False
    years: tuple | None = None
    # Their streaming country: only titles that can be watched there are asked for.
    region: str | None = None


@dataclass(frozen=True)
class Stage:
    """One look: the days a title may come from, and how well rated it has to be."""

    first: date | None
    last: date | None
    bar: str
    # Whether the mood's tags apply: the last look leaves them out, never the genre.
    mood: bool = True
    newest: bool = False
    # Whether the look goes further back than what counts as recent: older things are
    # looked at only once what is recent has been shown.
    wider: bool = False


@dataclass(frozen=True)
class Row:
    """A title a provider found, as much as is needed to offer it."""

    kind: str
    source: str
    media_id: str
    title: str
    image: str
    day: date | None
    genres: tuple
    score: float
    votes: int
    # A book's pages, when the provider's list says: its length, for no request at all.
    pages: int | None = None

    @property
    def key(self):
        """Return the (source, kind, id) a title is known by."""
        return (self.source, self.kind, self.media_id)


def stages(ask, today):
    """Yield the looks to take, in order: recent and good first, then ever wider."""
    if ask.new:
        for days in NEW_DAYS:
            yield Stage(today - timedelta(days=days), today, "new", newest=True)
        return
    if ask.years:
        first, last = ask.years
        yield Stage(date(first, 1, 1) if first else None, date(last, 12, 31) if last else today, "older")
        return
    if ask.classic:
        yield Stage(None, today, "any")
    else:
        recent, older = (today - timedelta(days=365 * years) for years in RECENT_YEARS)
        yield Stage(recent, today, "recent")
        yield Stage(older, today, "older", wider=True)
        yield Stage(None, today, "any", wider=True)
    if ask.mood:
        yield Stage(None, today, "any", mood=False, wider=not ask.classic)


def day_of(value):
    """Return a date from a provider's text, or None."""
    try:
        return date.fromisoformat(str(value)[:10])
    except ValueError:
        return None


def genre_names(kind):
    """Return {TMDB genre id: its name} for films or shows, cached for a week."""
    key = f"{CACHE_KEY}names:{kind}"
    names = cache.get(key)
    if names is None:
        body = services.api_request("tmdb", "GET", f"{tmdb.base_url}/genre/{kind}/list", params=tmdb.base_params, timeout=REQUEST_TIMEOUT)
        names = {genre["id"]: genre["name"] for genre in body.get("genres", [])}
        cache.set(key, names, CACHE_DAY * 7)
    return names


def tmdb_query(kind, ask, stage):
    """Return the TMDB discover parameters for this look, or None when it can't fit."""
    movie = kind == "movie"
    votes, score = BARS[stage.bar][kind]
    stamp = "primary_release_date" if movie else "first_air_date"
    query = {
        "include_adult": "false",
        "sort_by": f"{stamp}.desc" if stage.newest else "popularity.desc",
        "vote_count.gte": votes,
        "vote_average.gte": score,
    }
    for edge, day in (("gte", stage.first), ("lte", stage.last)):
        if day:
            query[f"{stamp}.{edge}"] = day.isoformat()
    genres, keywords = (FILM_GENRES if movie else SHOW_GENRES).get(ask.genre, ""), ""
    if ask.genre and not genres:
        # A show of this genre is found by its tag; a film has no such genre to ask for.
        keywords = "" if movie else SHOW_KEYWORDS.get(ask.genre, "")
        if not keywords:
            return None
    mood = MOODS.get(ask.mood)
    if mood:
        # Its genres when none was named; its tags only in a look that keeps them.
        genres = genres or (mood.film if movie else mood.show)
        keywords = keywords or (mood.keywords if stage.mood else "")
        if mood.without:
            query["without_genres"] = mood.without
        if movie and mood.rated:
            query.update({"certification_country": "US", "certification.lte": mood.rated})
    wanted = (("with_genres", genres), ("with_keywords", keywords), ("with_runtime.lte", ask.max_minutes))
    query.update({name: value for name, value in wanted if value})
    if ask.region and not ask.new:
        query["watch_region"] = ask.region
        query["with_watch_monetization_types"] = "flatrate|free|ads|rent|buy"
    return query


def tmdb_rows(kind, ask, stage, page=1):
    """Return TMDB's rows for films or shows in this look, cached for a day."""
    query = tmdb_query(kind, ask, stage)
    if query is None:
        return []
    if page > 1:
        query["page"] = page
    key = CACHE_KEY + hashlib.sha256(json.dumps([kind, query], sort_keys=True).encode()).hexdigest()
    found = cache.get(key)
    if found is None:
        body = services.api_request("tmdb", "GET", f"{tmdb.base_url}/discover/{kind}", params={**tmdb.base_params, **query}, timeout=REQUEST_TIMEOUT, retry_rate_limits=False)
        names = genre_names(kind)
        found = [
            {
                "id": raw["id"],
                "title": raw.get("title") or raw.get("name") or "",
                "poster": raw.get("poster_path"),
                "day": raw.get("release_date") or raw.get("first_air_date") or "",
                "genres": [names[genre] for genre in raw.get("genre_ids") or [] if genre in names],
                "score": raw.get("vote_average") or 0,
                "votes": raw.get("vote_count") or 0,
            }
            for raw in body.get("results", [])
        ]
        cache.set(key, found, CACHE_DAY)
    return [
        Row(kind, "tmdb", str(raw["id"]), raw["title"], tmdb.get_image_url(raw["poster"]), day_of(raw["day"]), tuple(raw["genres"]), raw["score"], raw["votes"])
        for raw in found
        if raw["poster"] and raw["title"]
    ]


# What anime and manga are asked for when they name no genre: a few of the biggest.
ANY_GENRES = ("Action", "Comedy", "Drama")


def other_rows(kind, ask, stage, page=1):
    """Return another provider's popular rows of a genre: anime, manga, games, books.

    They have no recent-first order, so the first look keeps what came out in the
    years that count as recent for the kind, and a wider look keeps all. A feeling is
    asked of films and shows only, and a kind with no such genre is left out.
    """
    mapped = {"anime": ANIME_GENRES, "manga": ANIME_GENRES, "game": GAME_GENRES, "book": BOOK_GENRES}.get(kind)
    source = {"anime": "mal", "manga": "mal", "game": "igdb", "book": "hardcover"}.get(kind)
    if mapped is None or ask.mood or ask.new or (ask.genre and ask.genre not in mapped):
        return []
    names = [mapped[ask.genre]] if ask.genre else list(ANY_GENRES) if kind in ("anime", "manga") else [None]
    found = [row for chunk in zip_longest(*(provider_rows(kind, source, name, page) for name in names)) for row in chunk if row]
    if stage.bar == "recent":
        floor = stage.last.year - NEWER_YEARS.get(kind, NEWER_YEARS_DEFAULT)
        found = [row for row in found if row.day is None or row.day.year >= floor]
    return found


def provider_rows(kind, source, genre, page=1):
    """Return a provider's popular rows of a kind and genre, cached for a day."""
    key = f"{CACHE_KEY}{kind}:{genre}" + (f":{page}" if page > 1 else "")
    found = cache.get(key)
    if found is None:
        # A provider that failed a moment ago is left alone, and one already being
        # asked for this list is not asked again: its answer is cached for the next ask.
        if bulk.cooling(source) or not cache.add(f"{key}:asking", 1, ASKING):
            return []
        try:
            # A rate limit is never waited out: no one is waiting on it but a turn.
            with services.patience(ASK_PATIENCE):
                body = services.discover(kind, source=source, genre=genre, page=page)
        except services.ProviderAPIError as error:
            bulk.failed(source, error)
            raise
        found = [
            {
                "id": raw.get("media_id"),
                "title": raw.get("title") or "",
                "poster": raw.get("image"),
                "day": str(raw.get("release_date") or raw.get("first_publish_year") or ""),
                "genres": [str(name) for name in raw.get("genres") or []],
                "score": rated_out_of_ten(raw),
                "votes": int(raw.get("total_rating_count") or raw.get("ratings_count") or 0),
                "pages": raw.get("pages") if kind == "book" else None,
            }
            for raw in body.get("results", [])
        ]
        cache.set(key, found, CACHE_DAY)
    return [
        Row(kind, source, str(raw["id"]), raw["title"], raw["poster"], day_of(raw["day"]) or year_of(raw["day"]), tuple(raw["genres"]), raw["score"], raw["votes"], raw.get("pages"))
        for raw in found
        if raw["id"] and raw["poster"] and raw["title"]
    ]


def rated_out_of_ten(raw):
    """Return a provider row's rating out of ten, or 0 when it has none."""
    if raw.get("total_rating") is not None:
        return float(raw["total_rating"]) / 10
    if raw.get("rating") is not None:
        return float(raw["rating"]) * 2
    return 0.0


def year_of(text):
    """Return January first of a year written alone ("1990"), or None."""
    return date(int(text), 1, 1) if len(text) == len("1990") and text.isdigit() else None


def rows_of(kind, ask, stage, page=1):
    """Return one kind's rows for a look; a provider that fails has none."""
    try:
        return tmdb_rows(kind, ask, stage, page) if kind in TMDB_KINDS else other_rows(kind, ask, stage, page)
    except Exception:  # noqa: BLE001 - a provider that fails has no rows this turn.
        logger.warning("Discover for %s failed", kind, exc_info=True)
        return []
    finally:
        connection.close()


def rows(ask, stage, pages=(1,)):
    """Return the rows of every kind asked for in this look, the kinds taking turns.

    Each kind's pages are read at once, and its rows run page after page.
    """
    futures = [[_pool.submit(rows_of, kind, ask, stage, page) for page in pages] for kind in ask.kinds]
    wait([future for group in futures for future in group], timeout=WAIT)
    # What is not in by now is left out of this turn; it is cached for the next ask.
    found = [[row for future in group if future.done() and not future.exception() for row in future.result()] for group in futures]
    return [row for row in chain.from_iterable(zip_longest(*found)) if row is not None]


def items_for(chosen):
    """Return the Items for these rows, stored if need be, with their genres.

    A title is stored so it can be remembered as shown, and nothing more: no ratings
    job is queued for what is only suggested (its page prepares them when it is
    opened), so a suggestion never starts a request of a provider per title.
    """
    items = []
    with collect_external_rating_item_ids():
        for row in chosen:
            item, _ = Item.objects.get_or_create(
                source=row.source,
                media_type=row.kind,
                media_id=row.media_id,
                season_number=None,
                episode_number=None,
                defaults={
                    "title": row.title,
                    "image": row.image or settings.IMG_NONE,
                    "release_date": row.day,
                    "release_year": row.day.year if row.day else None,
                    "total_pages": row.pages,
                },
            )
            if row.pages and not item.total_pages:
                item.total_pages = row.pages
                Item.objects.filter(pk=item.pk, total_pages__isnull=True).update(total_pages=row.pages)
            facets = [ItemFilterFacet(item=item, facet_type=ItemFilterFacet.FacetType.GENRE, value=name) for name in row.genres]
            ItemFilterFacet.objects.bulk_create(facets, ignore_conflicts=True)
            items.append(item)
    return items


def similar(kind, media_id, today):
    """Return TMDB's recommendations for a film or show: well rated and out.

    For "like arrival" when the title's own page didn't have enough in time.
    """
    if kind not in TMDB_KINDS:
        return []
    votes, score = BARS["recent"][kind]
    stamp = "release_date" if kind == "movie" else "first_air_date"
    key = f"{CACHE_KEY}similar:{kind}:{media_id}"
    found = cache.get(key)
    if found is None:
        found = []
        names = genre_names(kind)
        for path in ("recommendations", "similar"):
            body = services.api_request("tmdb", "GET", f"{tmdb.base_url}/{kind}/{media_id}/{path}", params=tmdb.base_params, timeout=REQUEST_TIMEOUT, retry_rate_limits=False)
            found += [
                {
                    "id": raw["id"],
                    "title": raw.get("title") or raw.get("name") or "",
                    "poster": raw.get("poster_path"),
                    "day": raw.get(stamp) or "",
                    "genres": [names[genre] for genre in raw.get("genre_ids") or [] if genre in names],
                    "score": raw.get("vote_average") or 0,
                    "votes": raw.get("vote_count") or 0,
                }
                for raw in body.get("results", [])
            ]
        cache.set(key, found, CACHE_DAY)
    seen = set()
    rows = []
    for raw in found:
        day = day_of(raw["day"])
        if raw["id"] in seen or not raw["poster"] or not raw["title"] or day is None or day > today or raw["votes"] < votes or raw["score"] < score:
            continue
        seen.add(raw["id"])
        rows.append(Row(kind, "tmdb", str(raw["id"]), raw["title"], tmdb.get_image_url(raw["poster"]), day, tuple(raw["genres"]), raw["score"], raw["votes"]))
    return rows

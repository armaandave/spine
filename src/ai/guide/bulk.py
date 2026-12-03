"""What a suggestion reads of Hardcover and IGDB: one request for all its titles.

Hardcover's free key is shared with production (burst 5, 60 a minute, 5,000 a day) and
IGDB answers four requests a second. A page for each title looked at cost a book three
Hardcover requests, and a rate limit waited out held a turn for twenty seconds. Here
every book asked about is read by ONE query by id (and by name, for the titles the model
names), every game by ONE query by id; each answer is kept for days; a provider that
says 429 is left alone for a minute; and nothing waits out a rate limit or makes more
than two requests of one provider in one suggestion.
"""

import logging
import re
import threading
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from contextvars import ContextVar
from datetime import UTC, datetime

from django.conf import settings
from django.core.cache import cache

from app.providers import hardcover, igdb, quota, services
from app.providers.search_rank import normalize_search_text

logger = logging.getLogger(__name__)

# How long what was read is kept: a book's pages and a game's time to beat stay put.
KEPT = 60 * 60 * 24 * 7
# What no provider page was found for is not asked again for a day.
ABSENT = 60 * 60 * 24
# The longest one request of these providers takes in a turn, and how long a provider
# that failed is left alone: a minute for a 429, a moment for anything else.
PATIENCE = 2.5
COOL_LIMITED = 60
COOL_FAILED = 20
# The most requests of one provider one suggestion makes, for pages and for names.
MOST = 2
# The kind of title each of these providers is read for.
KINDS = {"hardcover": "book", "igdb": "game"}
NAMES_AT_ONCE = 20
IDS_AT_ONCE = 60

BOOKS = """
query GuideBooks($ids: [Int!], $titles: [String!]) {
  books(
    where: {_and: [{canonical_id: {_is_null: true}}, {_or: [{id: {_in: $ids}}, {title: {_in: $titles}}]}]},
    order_by: {users_count: desc},
    limit: 60
  ) {
    id
    title
    pages
    release_year
    release_date
    users_count
    cached_image(path: "url")
    cached_featured_series
    author_name: cached_contributors(path: "[0]['author']['name']")
  }
}
"""

_pool = ThreadPoolExecutor(max_workers=4, thread_name_prefix="guide-bulk")
_reading = {}
_lock = threading.Lock()
_spent = ContextVar("guide_bulk_spent", default=None)


@contextmanager
def suggestion():
    """Count one suggestion's requests, so no provider gets more than ``MOST``."""
    token = _spent.set(Counter())
    try:
        yield
    finally:
        _spent.reset(token)


def spend(provider):
    """Return whether this suggestion may make a request of a provider, and count it."""
    spent = _spent.get()
    if spent is None:
        return True
    with _lock:
        if spent[provider] >= MOST:
            return False
        spent[provider] += 1
    return True


def configured(provider):
    """Return whether the provider has its keys here: with none, nothing is asked."""
    return bool(settings.HARDCOVER_API.strip() if provider == "hardcover" else settings.IGDB_ID and settings.IGDB_SECRET)


def available(provider):
    """Return whether a provider can be asked now: it has keys and isn't left alone."""
    return configured(provider) and not cooling(provider)


def cooling(provider):
    """Return whether a provider is left alone for now.

    It failed a moment ago, or it said when to come back ("try again in 4537 seconds":
    its daily cap) and that time has not come.
    """
    if cache.get(f"guide:cool:{provider}"):
        return True
    try:
        return quota.blocked_until(provider) is not None
    except Exception:  # noqa: BLE001 - nothing to read the block from: no block known.
        return False


def failed(provider, error):
    """Leave a provider alone for a while after a request of it failed."""
    limited = getattr(error, "status_code", None) == 429
    cache.set(f"guide:cool:{provider}", 1, COOL_LIMITED if limited else COOL_FAILED)
    logger.warning("%s left alone for a while: %s", provider, error)


def covers(item):
    """Return whether a title's page is read here, in bulk, rather than on its own."""
    return KINDS.get(item.source) == item.media_type


def key_of(provider, media_id):
    """Return the cache key of one title's page."""
    return f"guide:bulk:v1:{provider}:{media_id}"


def said_day(value):
    """Return a provider's date as an ISO day, or None."""
    if isinstance(value, int | float) and value > 0:
        return datetime.fromtimestamp(value, tz=UTC).date().isoformat()
    text = str(value or "")[:10]
    return text if re.fullmatch(r"\d{4}-\d{2}-\d{2}", text) else None


def book_page(row):
    """Return a Hardcover book as the page the guide reads: pages, day, series place."""
    pages = row.get("pages")
    pages = pages if isinstance(pages, int) and pages > 0 else None
    day = said_day(row.get("release_date")) or (f"{row['release_year']}-01-01" if row.get("release_year") else None)
    series = hardcover.get_featured_series(row.get("cached_featured_series")) or {}
    return {
        "source": "hardcover",
        "media_type": "book",
        "media_id": str(row["id"]),
        "title": row.get("title"),
        "image": row.get("cached_image"),
        "max_progress": pages,
        "details": {
            "number_of_pages": pages,
            "release_date": day,
            "series_id": series.get("id"),
            "series_position": series.get("position"),
        },
        "related": {},
    }


def game_page(game, beat):
    """Return an IGDB game and its time to beat as the page the guide reads."""
    return {
        "source": "igdb",
        "media_type": "game",
        "media_id": str(game["id"]),
        "title": game.get("name"),
        "image": igdb.get_image_url(game) if game.get("cover") else None,
        "time_to_beat": beat or None,
        "details": {"release_date": said_day(game.get("first_release_date"))},
        "related": {},
    }


def search_row(page):
    """Return a page as the row the app's search gives, which a title is stored from."""
    ref = {"source": page["source"], "media_type": page["media_type"], "media_id": page["media_id"]}
    return {"ref": ref, "display_title": page.get("title") or "", "image_url": page.get("image") or "", "pages": page.get("max_progress")}


def read_books(ids, titles=()):
    """Return ({id: page}, [pages of the titles named]) from ONE Hardcover query.

    The ids are the books a suggestion looks at, the titles those the model named; the
    book of a name is the best known of the books that carry it exactly.
    """
    ids = [int(media_id) for media_id in ids][:IDS_AT_ONCE]
    titles = list(titles)[:NAMES_AT_ONCE]
    response = hardcover.graphql_request(BOOKS, {"ids": ids, "titles": titles}, retry_rate_limits=False)
    rows = response["data"]["books"] or []
    pages = {str(row["id"]): book_page(row) for row in rows if row["id"] in ids}
    named = []
    for name in titles:
        wanted = normalize_search_text(name)
        same = [row for row in rows if normalize_search_text(row.get("title")) == wanted]
        if same:
            best = max(same, key=lambda row: row.get("users_count") or 0)
            named.append(book_page(best))
    return pages, named


def read_games(ids, names=(), *, beats=True):
    """Return ({id: page}, [pages of the names found]) from at most two IGDB requests.

    The first finds the games named, by their exact names; the second gives the time to
    beat of every game asked about, those named too: left out with ``beats`` off, for
    the caller to ask once for these and the rest.
    """
    headers = igdb._api_headers()  # the provider's own token and key.
    found = []
    if names:
        quoted = ",".join('"' + name.replace('"', "") + '"' for name in list(names)[:NAMES_AT_ONCE])
        found = igdb._post_igdb(
            f"{igdb.base_url}/games",
            "fields name,cover.image_id,first_release_date,total_rating_count,game_type;"
            f"where name = ({quoted}) & game_type = (0,8,9,10);"
            "sort total_rating_count desc; limit 50;",
            headers,
            timeout=PATIENCE,
        )
    wanted = [str(int(media_id)) for media_id in ids][:IDS_AT_ONCE]
    best = {}
    for game in found or []:
        title = normalize_search_text(game.get("name"))
        if title not in best:
            best[title] = game
    named = list(best.values())
    every = list(dict.fromkeys([*wanted, *(str(game["id"]) for game in named if beats)]))
    times = {}
    if every:
        body = igdb._post_igdb(
            f"{igdb.base_url}/game_time_to_beats",
            f"fields game_id,hastily,normally,completely; where game_id = ({','.join(every)}); limit {len(every)};",
            headers,
            timeout=PATIENCE,
        )
        times = {str(row["game_id"]): {key: row[key] for key in ("hastily", "normally", "completely") if row.get(key)} for row in body or [] if row.get("game_id")}
    pages = {media_id: game_page({"id": int(media_id)}, times.get(media_id)) for media_id in wanted}
    return pages, [game_page(game, times.get(str(game["id"]))) for game in named]


def read(provider, ids, names=(), *, beats=True):
    """Read pages for ids (and titles) of a provider, one request; keep them for days.

    Return ({id: page}, [pages of the names]). A provider that fails is left alone for a
    while and gives nothing; a 429 is never waited out, for nobody is waiting on it.
    """
    try:
        with services.patience(PATIENCE):
            pages, named = read_books(ids, names) if provider == "hardcover" else read_games(ids, names, beats=beats)
    except Exception as error:  # noqa: BLE001 - what can't be read is a length not known.
        failed(provider, error)
        return {}, []
    for media_id in ids:
        page = pages.get(str(media_id))
        cache.set(key_of(provider, media_id), page or {}, KEPT if page else ABSENT)
    for page in named if beats else ():
        cache.set(key_of(provider, page["media_id"]), page, KEPT)
    return pages, named


def prime(items):
    """Start reading these titles' pages: one request per provider for all of them.

    What is kept already, or being read, is not asked again; a provider that is cooling,
    that has no keys here or that this suggestion has asked twice is not asked at all.
    """
    wanted = {}
    for item in items:
        if covers(item):
            wanted.setdefault(item.source, []).append(str(item.media_id))
    for provider, ids in wanted.items():
        fresh = [media_id for media_id in dict.fromkeys(ids) if cache.get(key_of(provider, media_id)) is None and (provider, media_id) not in _reading]
        if not fresh or cooling(provider) or not configured(provider) or not spend(provider):
            continue
        future = _pool.submit(read, provider, fresh)
        with _lock:
            _reading.update(dict.fromkeys(((provider, media_id) for media_id in fresh), future))
        future.add_done_callback(lambda _done, provider=provider, fresh=fresh: forget(provider, fresh))


def forget(provider, ids):
    """Drop the reads that have ended from those in flight."""
    with _lock:
        for media_id in ids:
            _reading.pop((provider, media_id), None)


def page(item, wait=0.0):
    """Return a book's or a game's page, kept or being read, waiting up to ``wait``.

    It never makes a request of its own: pages are read by ``prime``, all at once.
    """
    media_id = str(item.media_id)
    found = cache.get(key_of(item.source, media_id))
    if found is None:
        future = _reading.get((item.source, media_id))
        if future is None:
            return None
        try:
            pages, _ = future.result(timeout=max(wait, 0.0))
        except Exception:  # noqa: BLE001 - not there yet: not known.
            return None
        found = pages.get(media_id)
    return found or None


def find(kind, names):
    """Return [page] of the titles of these exact names a provider has, in ONE request.

    For the titles the model names as short. A name the provider hasn't is dropped:
    it was a guess. With the provider cooling or without keys nothing is asked.
    """
    provider = {"book": "hardcover", "game": "igdb"}[kind]
    if not names or cooling(provider) or not configured(provider) or not spend(provider):
        return []
    # A game's time to beat is read later, for these and the rest together.
    _, named = read(provider, [], names, beats=False)
    return named

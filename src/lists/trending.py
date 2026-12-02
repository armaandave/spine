"""Trending: the hits of the moment, picked each morning by a web search.

``scripts/trending/run.py`` asks Claude nine questions on HomeMac each morning (every
media type ranked together, then each type on its own) and pipes the answers to
``manage.py import_trending``. This module matches each pick to a catalog Item with
the featured lists' resolver, keeps one set of rows per list per day, and builds a
viewer's Trending from the newest lists: the all-media list without the types the
viewer turned off, topped up from their types' own lists.
"""

import logging
import re
from collections import defaultdict, deque
from dataclasses import replace
from datetime import date, timedelta
from functools import partial

from django.db import transaction
from django.db.models import Max, Q

from app.mixins import collect_external_rating_item_ids
from app.models import PRIMARY_MEDIA_TYPES, MediaTypes, Sources
from app.providers import quota, services
from lists.featured import engine, ratings, writer
from lists.featured.registry import FeaturedList, Guards
from lists.featured.resolve import PROVIDER_ERRORS, Resolver, pick_title_match
from lists.featured.text import normalize_title, parse_year
from lists.featured.types import Entry
from lists.models import TrendingPick

logger = logging.getLogger(__name__)

ALL = "all"
LIST_KEYS = (ALL, *PRIMARY_MEDIA_TYPES)
SHOWN = 10
# A list that matches fewer picks than this keeps its previous day.
MIN_MATCHED = 3
KEEP_DAYS = 30

# The type the all-media list names for each pick (run.py's schema): a media type, or "album".
TYPE_NAMES = {**{media_type: media_type for media_type in PRIMARY_MEDIA_TYPES}, "album": MediaTypes.MUSIC.value}
MAL_LINK = re.compile(r"myanimelist\.net/(anime|manga)/(\d+)")
# Words that don't tell titles apart: "Season 2", "Part 1".
FILLER_WORDS = {"the", "of", "and", "season", "part", "cour", "vol", "volume", "series"}

# The resolver works from a featured-list definition; Trending holds every type.
DEFINITION = FeaturedList(
    key="spine-trending",
    name="Trending",
    media_types=PRIMARY_MEDIA_TYPES,
    kind="chart",
    position=0,
    adapter="trending",
    params={},
    cadence=None,
    featured=False,
    guards=Guards(max_title_searches=200),
)


def entry_from_pick(list_key, rank, pick):
    """Return the resolver ``Entry`` for one pick, or None when it can't be one."""
    media_type = list_key if list_key != ALL else TYPE_NAMES.get(str(pick.get("type") or "").strip().lower())
    title = str(pick.get("title") or "").strip()
    if media_type is None or not title:
        return None
    link = MAL_LINK.search(str(pick.get("link") or ""))
    year = pick.get("year")
    return Entry(
        rank=rank,
        title=title,
        year=year if isinstance(year, int) else None,
        creator=str(pick.get("creator") or ""),
        media_type=media_type,
        ids={"mal": link.group(2)} if link and link.group(1) == media_type else {},
    )


def _words(title):
    return {word for word in normalize_title(title).split() if len(word) > 1 and not word.isdigit()} - FILLER_WORDS


def titles_agree(wanted, title):
    """Return whether ``title`` names the pick ``wanted``: the same title, or more than
    half of its words ("Frieren" in "Frieren: Beyond Journey's End Season 2").
    """
    if normalize_title(wanted) == normalize_title(title):
        return True
    words = _words(wanted)
    return len(words & _words(title)) * 2 > len(words)


def _checked_link(entry):
    """Return ``entry`` keeping its MyAnimeList link only when the link names the pick.

    A wrong link would show some other title, so the linked title (its main or its
    English one) must agree with the pick's; otherwise the pick's title is searched.
    A kept link takes MyAnimeList's main title, which Spine's MyAnimeList Items carry,
    and its start year: a pick's year can be this volume's ("Kingdom Vol. 81", 2026).
    """
    media_id = entry.ids.get("mal")
    if not media_id:
        return entry
    try:
        metadata = services.get_media_metadata(entry.media_type, media_id, Sources.MAL.value)
    except (*PROVIDER_ERRORS, quota.Deferred):
        metadata = {}
    titles = [title for title in (metadata.get("title"), metadata.get("display_title")) if title]
    if any(titles_agree(entry.title, title) for title in titles):
        year = parse_year((metadata.get("details") or {}).get("start_date"))
        return replace(entry, title=titles[0], year=year or entry.year)
    return replace(entry, ids={})


def _anime_by_title(entry):
    """Return an anime pick with no link as its MyAnimeList entry, found by title.

    Picks name anime in English ("Blue Box Season 2") or by MyAnimeList's main title
    ("Ao no Hako Season 2"), and the featured title search compares only the main
    title. MyAnimeList's search results carry both: the same strict match runs on the
    English titles, then the main ones. A found entry is read like a linked one, so a
    new Item gets its English title too. With no match the entry is left as it is.
    """
    if entry.media_type != MediaTypes.ANIME.value or entry.ids:
        return entry
    try:
        response = services.search(entry.media_type, entry.title, 1, source=Sources.MAL.value, preserve_ranking_fields=True)
    except (*PROVIDER_ERRORS, quota.Deferred):
        return entry
    results = response.get("results") or []
    english = [
        {**result, "title": result["display_title"], "main_title": result["title"]}
        for result in results
        if result.get("display_title")
    ]
    found = pick_title_match(entry, english) or pick_title_match(entry, [{**r, "main_title": r["title"]} for r in results])
    if found is None:
        return entry
    year = parse_year(found.get("release_date")) or entry.year
    return replace(entry, title=found["main_title"], year=year, ids={"mal": str(found["media_id"])})


def match_entries(entries):
    """Return ``{index: Item}`` for the entries found in the catalog, creating new Items."""
    with quota.scope(engine.QUOTA_SCOPE, engine.provider_budgets()):
        entries = [_anime_by_title(_checked_link(entry)) for entry in entries]
        resolutions = writer.prepare(DEFINITION, Resolver(DEFINITION, overrides={}).resolve(entries))
    rows = []
    for index, resolution in enumerate(resolutions):
        if resolution.match is None:
            logger.info("Trending: no match for %r (%s)", resolution.entry.title, resolution.reason or resolution.how)
        else:
            rows.append((index, resolution.entry, resolution.match))
    if not rows:
        return {}
    with collect_external_rating_item_ids() as new_item_ids:
        items = writer.ensure_items(rows)
    if new_item_ids:
        transaction.on_commit(partial(ratings.add_pending, sorted(new_item_ids)), robust=True)
    return {index: items[match.ref] for index, _, match in rows if match.ref in items}


def import_day(payload):
    """Store one day's lists from ``scripts/trending/run.py``; return how each went.

    ``payload`` is ``{"day": "2026-12-02", "lists": {"all": [pick, ...], "movie": [...]}}``.
    A list that matches fewer than ``MIN_MATCHED`` picks, or wasn't sent, keeps its
    previous day. Days older than ``KEEP_DAYS`` are removed.
    """
    day = date.fromisoformat(payload["day"])
    lists = payload.get("lists") or {}
    keyed = []
    for list_key in LIST_KEYS:
        for rank, pick in enumerate(lists.get(list_key) or [], start=1):
            entry = entry_from_pick(list_key, rank, pick) if isinstance(pick, dict) else None
            if entry is not None:
                keyed.append((list_key, entry))
    items = match_entries([entry for _, entry in keyed])
    matched = defaultdict(list)
    for index, (list_key, _) in enumerate(keyed):
        item = items.get(index)
        if item is not None and item not in matched[list_key]:
            matched[list_key].append(item)
    outcome = {}
    with transaction.atomic():
        for list_key in LIST_KEYS:
            sent, found = len(lists.get(list_key) or []), matched[list_key]
            if len(found) < MIN_MATCHED:
                outcome[list_key] = f"kept the previous list ({len(found)} of {sent} found)"
                continue
            TrendingPick.objects.filter(day=day, list_key=list_key).delete()
            TrendingPick.objects.bulk_create(
                TrendingPick(day=day, list_key=list_key, rank=rank, item=item)
                for rank, item in enumerate(found, start=1)
            )
            outcome[list_key] = f"{len(found)} of {sent} found"
        TrendingPick.objects.filter(day__lt=day - timedelta(days=KEEP_DAYS)).delete()
    return outcome


def newest_lists():
    """Return ``({list_key: [Item, ...]}, newest day)`` from each list's newest day."""
    days = TrendingPick.objects.values("list_key").annotate(newest=Max("day")).values_list("list_key", "newest")
    newest = Q()
    for list_key, day in days:
        newest |= Q(list_key=list_key, day=day)
    if not newest:
        return {}, None
    lists = defaultdict(list)
    picks = TrendingPick.objects.filter(newest).select_related("item").order_by("list_key", "rank")
    for pick in picks:
        lists[pick.list_key].append(pick.item)
    return lists, max(day for _, day in days)


def items_for(user, limit=SHOWN):
    """Return ``(Items, day)``: the viewer's Trending, up to ``limit`` titles of their types.

    The all-media list comes first, without the types the viewer turned off. When that
    leaves too few, the viewer's types' own lists fill in, one title from each in turn.
    """
    enabled = set(user.get_enabled_media_types())
    lists, day = newest_lists()
    chosen = []

    def take(item):
        if item.media_type not in enabled or item in chosen:
            return False
        chosen.append(item)
        return True

    for item in lists.get(ALL, ()):
        if len(chosen) == limit:
            return chosen, day
        take(item)
    queues = [deque(lists.get(media_type, ())) for media_type in PRIMARY_MEDIA_TYPES if media_type in enabled]
    while len(chosen) < limit and any(queues):
        for queue in queues:
            while queue and not take(queue.popleft()):
                pass
            if len(chosen) == limit:
                break
    return chosen, day

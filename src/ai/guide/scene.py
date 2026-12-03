"""What the guide holds, built from the database in the shapes the app already decodes.

The model never writes a poster, a star count or a year: it names titles, and this
module reads each one the way the app's own pages do (the feed's items, the library's
rows, a list's card), so what he holds is the same JSON the rest of the app draws.
"""

import json
from functools import cached_property

from rest_framework.request import Request
from rest_framework.test import APIRequestFactory, force_authenticate
from rest_framework.utils.encoders import JSONEncoder

from ai import api_calls, tools
from api.serializers.common import (
    media_summary_from_item,
    prime_viewer_state,
    user_summary,
)
from api.services import activity, activity_rows
from api.services import media as media_service
from api.views.lists import LIST_PREVIEW_ITEM_LIMIT, list_payload
from app.models import Item

# Most titles a grid sends: the rest open behind "+N" a page at a time.
GRID_LIMIT = 24
PAGE_SIZE = 48
# What a choice's label calls each kind: "2021 · Movie".
KIND_NAMES = {
    "movie": "Movie",
    "tv": "Show",
    "anime": "Anime",
    "manga": "Manga",
    "game": "Game",
    "book": "Book",
    "comic": "Comic",
    "music": "Album",
}
# The bar's unit, from what a tracking state calls it.
METER_UNITS = {
    "episode": "episodes",
    "page": "pages",
    "percent": "percent",
    "chapter": "chapters",
    "issue": "issues",
}
# How far along reads on a poster, by the unit the bar draws.
BADGE_FORMATS = {
    "pages": "p. {}",
    "percent": "{}%",
    "chapters": "Ch. {}",
    "issues": "Iss. {}",
    "episodes": "E{}",
}


def drf_request(user, outer):
    """Return a request signed in as ``user``, with the host of the one that came in.

    The app's serializers read the viewer and build links from it, as they do for an
    API call (api_calls.call does the same for a tool).
    """
    meta = {key: outer.META[key] for key in api_calls.FORWARDED_META if key in outer.META}
    raw = APIRequestFactory().get("/api/v1/ai/guide/", **meta)
    force_authenticate(raw, user=user)
    return Request(raw)


def plain(value):
    """Return a view as the API sends it: JSON types only, as a stored view reads."""
    return json.loads(json.dumps(value, cls=JSONEncoder))


# What each view that is a row of titles keeps them in.
ROWS = {"titles": "titles", "posts": "posts", "suggest": "suggestions", "choice": "choices"}


def is_empty(view):
    """Return whether a view would draw a row of nothing: a grid of no titles."""
    key = ROWS.get((view or {}).get("kind"))
    return bool(key) and not view.get(key)


def stars_text(value):
    """Return stars as the API sends them ("4.5"), or None for none."""
    if value in (None, ""):
        return None
    stars = float(value)
    return f"{stars:.1f}" if stars else None


def number(value):
    """Return a number as a whole number when it has no fraction."""
    value = float(value)
    return int(value) if value.is_integer() else round(value, 2)


def bar_number(value):
    """Return a place on a bar, which the app counts in whole units."""
    return round(float(value))


class Scene:
    """Builds the pieces of what he holds for one person, with one request.

    Stars are 0.5 to 5 for every kind of title, as the app reads them. The scale is set
    here because an answer streams after the request that chose it has ended.
    """

    def __init__(self, user, outer_request):
        """Keep the person and a request the app's serializers can read."""
        self.user = user
        self.request = drf_request(user, outer_request)

    @cached_property
    def actor(self):
        """The person as the feed names the author of a post."""
        return user_summary(self.user, request=self.request)

    # Titles

    def summaries(self, items):
        """Return each Item's summary by id: the person's state, year and colors."""
        items = list(items)
        with tools.stars_on_the_wire():
            prime_viewer_state(items, self.user)
            summaries = {item.pk: media_summary_from_item(item, request=self.request, user=self.user) for item in items}
        for item in items:
            summary = summaries[item.pk]
            summary["release_date"] = item.release_date.isoformat() if item.release_date else None
            summary["year"] = item.release_year or (item.release_date.year if item.release_date else None)
        posters = {
            pk: summary.get("custom_poster_url") or summary.get("poster_url") or summary.get("image_url")
            for pk, summary in summaries.items()
        }
        palettes = media_service.poster_palettes(posters.values())
        for pk, summary in summaries.items():
            summary["poster_palette"] = palettes.get(posters[pk])
        return summaries

    def held(self, summary, kind, *, stars=None, standing=None, badge=None):
        """Return a title and where the person stands on it (the app's Held).

        ``kind`` is the title's media type. ``stars`` overrides the title's own, for a
        grid of logs that shows each log's. Without a standing or badge given, a title
        they're in the middle of reads its own.
        """
        state = summary.get("user_state") or {}
        if standing is None and badge is None:
            standing, badge = progress_of(kind, state)
        times = state.get("diary_count") or 0
        rating = stars if stars is not None else state.get("rating") or state.get("diary_rating")
        return {
            "media": summary,
            "stars": stars_text(rating),
            "liked": bool(state.get("has_liked")),
            "times": times if times > 1 and kind != "tv" else None,
            "badge": badge,
            "standing": standing,
        }

    def held_items(self, items, *, stars=None):
        """Return a Held for each Item, in order; ``stars`` maps ids to stars shown."""
        items = list(items)
        summaries = self.summaries(items)
        return [self.held(summaries[item.pk], item.media_type, stars=(stars or {}).get(item.pk)) for item in items]

    def items_in_order(self, ids):
        """Return the Items with these ids, in this order, leaving out any gone."""
        found = Item.objects.in_bulk(list(ids))
        return [found[pk] for pk in ids if pk in found]

    # The six things he holds

    def posts_view(self, posts):
        """Return posts: one to three logs, days of progress or moves."""
        return {"kind": "posts", "posts": posts[:3]}

    def title_view(self, item):
        """Return one title and where they stand on it."""
        return {"kind": "title", "title": self.held_items([item])[0]}

    def row_view(self, summary):
        """Return a title only found by searching, with what the search said of them."""
        return {"kind": "title", "title": self.held(summary, summary["ref"]["media_type"])}

    def titles_view(self, ids, *, total=None, heading=None, dense=False, stars=None):
        """Return a grid of the first of ``ids``; ``total`` is how many there are."""
        shown = self.items_in_order(ids[:GRID_LIMIT])
        return {
            "kind": "titles",
            "titles": self.held_items(shown, stars=stars),
            "total": len(ids) if total is None else total,
            "dense": dense,
            "heading": heading,
        }

    def titles_page(self, ids, page, *, stars=None):
        """Return one page of everything behind a grid, as the "+N" page reads it."""
        start = (page - 1) * PAGE_SIZE
        items = self.items_in_order(ids[start : start + PAGE_SIZE])
        return {
            "count": len(ids),
            "next": page + 1 if start + PAGE_SIZE < len(ids) else None,
            "results": self.held_items(items, stars=stars),
        }

    def list_view(self, custom_list, ringed=(), gone=()):
        """Return the list as the app shows it, with what the change does to it marked.

        Titles just added or moved are ``ringed``. Titles the change takes off are
        ``removed``: each is drawn where it stands now until the check, so ``gone`` is
        the item id of each and what was there before it went (was.Was).
        """
        data = list_payload(custom_list, self.request, include_preview_items=True)
        ringed = [pk for pk in ringed if pk is not None]
        shown = {row["ref"]["item_id"] for row in data["preview_items"]}
        # A title put at the end of a long list is past the preview: show it anyway.
        extra = self.listed_rows(custom_list, [pk for pk in ringed if pk not in shown])
        leaving = self.leaving_rows(custom_list, [pair for pair in gone if pair[0] not in ringed], ranked=data["is_ranked"])
        if extra or leaving:
            if data["is_ranked"]:
                # Titles below one that left moved up a place: back where they are now.
                for row in sorted((row for row in leaving if row["position"] is not None), key=lambda row: row["position"]):
                    for other in (*data["preview_items"], *extra):
                        if other["position"] is not None and other["position"] >= row["position"]:
                            other["position"] += 1
            head = data["preview_items"][: max(LIST_PREVIEW_ITEM_LIMIT - len(extra) - len(leaving), 0)]
            data["preview_items"] = sorted([*head, *extra, *leaving], key=lambda row: (row["position"] is None, row["position"] or 0))
        removed = [row["ref"]["item_id"] for row in leaving]
        return {"kind": "list", "list": data, "ringed": ringed, "removed": removed}

    def listed_rows(self, custom_list, item_ids):
        """Return the rows of titles that are on the list, as its preview rows read."""
        rows = custom_list.customlistitem_set.select_related("item").filter(item_id__in=item_ids)
        prime_viewer_state([row.item for row in rows], self.user)
        return [
            {
                **media_summary_from_item(row.item, request=self.request, user=self.user, include_user_state=False),
                "position": row.position,
            }
            for row in rows
        ]

    def leaving_rows(self, custom_list, gone, *, ranked):
        """Return the rows of the titles a change takes off the list, as they stand now.

        The list is as it is after the change by now, so a title that left has its
        place from what was read before: ``gone`` is (item id, was.Was) pairs, in the
        order the calls ran.
        """
        still_on = set(custom_list.customlistitem_set.filter(item_id__in=[pk for pk, _ in gone]).values_list("item_id", flat=True))
        leaving = {pk: found for pk, found in gone if pk not in still_on}
        items = Item.objects.in_bulk(list(leaving))
        prime_viewer_state(list(items.values()), self.user)
        positions = self.first_positions([found.position if found is not None else None for found in leaving.values()], ranked=ranked)
        return [
            {
                **media_summary_from_item(items[pk], request=self.request, user=self.user, include_user_state=False),
                "position": position,
            }
            for (pk, _), position in zip(leaving.items(), positions, strict=True)
            if pk in items
        ]

    @staticmethod
    def first_positions(positions, *, ranked):
        """Return the positions titles had before any left, in the order they left.

        Each was read just before its own removal: on a ranked list a title below one
        that left already moved up a place, so it is moved back down.
        """
        if not ranked:
            return positions
        first = []
        for position in positions:
            first.append(None if position is None else Scene.before_any_left(position, first))
        return first

    @staticmethod
    def before_any_left(position, first):
        """Return a position as it was before the titles at ``first`` left the list."""
        for earlier in sorted(found for found in first if found is not None):
            if earlier <= position:
                position += 1
        return position

    def choice_view(self, summaries):
        """Return two to six titles to pick from, each with what tells them apart."""
        return {
            "kind": "choice",
            "choices": [
                {"pick": index, "media": summary, "label": choice_label(summary)} for index, summary in enumerate(summaries)
            ],
        }

    def suggest_view(self, entries):
        """Return three to six titles with the reason for each: (summary, why) pairs."""
        return {"kind": "suggest", "suggestions": [{"media": summary, "why": why} for summary, why in entries]}

    # Posts

    def calculation_rows(self, item_ids):
        """Return the Activity calculation's rows for these titles, as the feed does."""
        calculation = activity_rows.rows_for([self.user], self.user, titles=list(item_ids), types=None, piles=False)
        return calculation.rows

    def feed_items(self, rows):
        """Return the feed's items for these rows, as GET /feed/ sends them."""
        with tools.stars_on_the_wire():
            return activity.page_response(self.request, rows).data["results"]

    def post(self, item, *, draft=None, standing=None):
        """Return a post: the feed's item and, for a progress day, where its bar goes.

        ``draft`` is the number of a change that isn't saved: the item gets a negative
        id and no moment it was made, as a day of progress does in the feed.
        """
        if draft is not None:
            item = {**item, "id": -draft, "created_at": None, "object": {**item["object"], "id": 0}}
        return {"item": item, "standing": standing}


def choice_label(summary):
    """Say what tells a title from the others with its name: "2021 · Movie"."""
    kind = KIND_NAMES.get((summary.get("ref") or {}).get("media_type"), "")
    year = summary.get("year") or str(summary.get("release_date") or "")[:4]
    return " · ".join(str(part) for part in (year, kind) if part)


def progress_of(kind, state):
    """Return a title's standing and badge from the state the person has on it.

    Only a title they're in the middle of has them: the bar's unit and numbers, and how
    far along it reads ("S2 E8", "p. 250", "38%"). A badge is only for how far they are:
    a status ("Planning" on a Planning grid) repeats the heading, so it is left out.
    """
    if state.get("status") != "In progress":
        return None, None
    standing = badge = None
    if kind in ("tv", "anime"):
        show = state.get(kind) or {}
        watched, total = show.get("watched_count"), show.get("aired_count")
        up_next = show.get("up_next") or {}
        if watched is not None and total:
            standing = {"unit": "episodes", "from": watched, "to": watched, "total": total, "where": None}
        if kind == "tv" and up_next.get("episode_number") is not None:
            badge = f"S{up_next.get('season_number')} E{up_next['episode_number']}"
        elif up_next.get("episode_number") is not None:
            badge = BADGE_FORMATS["episodes"].format(up_next["episode_number"])
    else:
        progress = reading_progress(kind, state)
        if progress is not None:
            unit = METER_UNITS.get(progress.get("unit"))
            value, total = progress.get("value"), progress.get("max")
            if unit and value is not None:
                standing = {
                    "unit": unit,
                    "from": bar_number(value),
                    "to": bar_number(value),
                    "total": bar_number(total) if total else None,
                    "where": None,
                }
                badge = BADGE_FORMATS[unit].format(number(value))
    return standing, badge


def reading_progress(kind, state):
    """Return a book's, manga's, comic's or game's progress from its state, or None."""
    if kind == "book":
        return ((state.get("book") or {}).get("current_journey") or {}).get("progress")
    if kind in ("manga", "comic"):
        return ((state.get("series") or {}).get("current_journey") or {}).get("progress")
    if kind == "game":
        percentage = ((state.get("game") or {}).get("current_playthrough") or {}).get("percentage")
        return None if percentage is None else {"unit": "percent", "value": percentage, "max": 100}
    return None

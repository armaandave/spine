"""The agent's tools: each calls Spine's own API as the person, then trims the answer.

One set of tools serves the MCP server now and the chat's agent loop later. A tool's
description is what the model reads, so it says what to pass and what comes back.
Stars are 0.5 to 5 for every type, as the app sends them, and dates are the person's
own calendar days.
"""

import logging
import uuid
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import date, datetime, time, timedelta
from decimal import Decimal, InvalidOperation
from time import monotonic

from django.db import transaction
from django.utils import timezone
from django.utils.dateparse import parse_date, parse_datetime

from ai import api_calls
from api.serializers.common import find_item
from app import single_weight, user_calendar
from app.models import MediaLike
from app.providers.services import ProviderAPIError

logger = logging.getLogger(__name__)

TYPES = ("movie", "tv", "anime", "manga", "game", "book", "comic", "music")
STATUSES = {
    "planning": "Planning",
    "in_progress": "In progress",
    "paused": "Paused",
    "dropped": "Dropped",
    "completed": "Completed",
}
LIBRARY_SORTS = {
    "release_date": "release_date",
    "title": "title",
    "rating": "score",
    "started": "start_date",
    "finished": "end_date",
}
# Types whose finished log goes through their own completion endpoint, as in the app.
COMPLETION_TYPES = {"book", "game", "manga", "comic"}
DEFAULT_LIMIT = 25
MAX_LIMIT = 100
SEARCH_LIMIT = 10
# Most rows a list tool reads, and most it shows.
LIST_READ_LIMIT = 1000
LIST_SHOW_LIMIT = 150
OVERVIEW_LIMIT = 700
REVIEW_LIMIT = 400
NESTED_LIST_LIMIT = 12
NESTED_DEPTH_LIMIT = 6
# Keys the model never needs: pictures, colors, and the app's drill-down links.
DROPPED_WORDS = ("url", "image", "poster", "backdrop", "logo", "palette", "color", "avatar", "drill")
# A title's summary keys that brief() already covers or drops.
SUMMARY_KEYS = {
    "ref",
    "title",
    "display_title",
    "subtitle",
    "overview",
    "release_date",
    "year",
    "made_by",
    "genres",
    "languages",
    "roles",
    "credit_roles",
    "default_source",
    "user_state",
}


class ToolError(Exception):
    """The tool can't do what was asked; the message goes back to the model as is."""


@dataclass
class Context:
    """Who a tool acts for, and the request that carried the call."""

    user: object
    request: object

    def get(self, path, **params):
        """GET an API path with query parameters."""
        return api_calls.call(self.request, self.user, "GET", path, params=params)

    def send(self, method, path, data=None):
        """POST, PATCH or DELETE an API path with a JSON body."""
        return api_calls.call(self.request, self.user, method, path, data={} if data is None else data)

    def today(self):
        """Return today on the person's calendar."""
        return user_calendar.today(self.user)


@dataclass(frozen=True)
class Tool:
    """One tool: what the model reads about it, and the function that runs it."""

    name: str
    title: str
    description: str
    params: dict
    required: tuple
    read_only: bool
    destructive: bool
    function: object

    def definition(self):
        """Return the tool as MCP's tools/list describes it."""
        return {
            "name": self.name,
            "title": self.title,
            "description": self.description,
            "inputSchema": {
                "type": "object",
                "properties": self.params,
                "required": list(self.required),
                "additionalProperties": False,
            },
            "annotations": {
                "title": self.title,
                "readOnlyHint": self.read_only,
                "destructiveHint": self.destructive,
                "openWorldHint": False,
            },
        }


TOOLS = {}


def tool(name, title, description, params=None, required=(), *, writes=False, destructive=False):
    """Register the decorated function as a tool."""

    def register(function):
        TOOLS[name] = Tool(
            name=name,
            title=title,
            description=description,
            params=params or {},
            required=tuple(required),
            read_only=not writes,
            destructive=destructive,
            function=function,
        )
        return function

    return register


def run(name, arguments, *, user, request):
    """Run one tool as ``user``; return its result and whether it failed.

    A failure's result is one line for the model. Writes run in one transaction, so a
    tool that fails halfway changes nothing.
    """
    selected = TOOLS[name]
    context = Context(user=user, request=request)
    args = arguments if isinstance(arguments, dict) else {}
    started = monotonic()
    ok = False
    try:
        with timezone.override(user_calendar.calendar_tz(user)), stars_on_the_wire():
            if selected.read_only:
                result = selected.function(context, args)
            else:
                with transaction.atomic():
                    result = selected.function(context, args)
        ok = True
    except ToolError as error:
        result = str(error)
    except api_calls.ApiError as error:
        result = error.message
    except ProviderAPIError as error:
        result = f"{error.provider} didn't answer. Try again in a moment."
    except Exception:  # A broken tool must not break the conversation.
        logger.exception("AI tool %s failed", name)
        result = "Something went wrong in Spine. Try again, or try another way."
    finally:
        logger.info(
            "AI tool %s user=%s ok=%s ms=%d",
            name,
            user.pk,
            ok,
            (monotonic() - started) * 1000,
        )
    return result, not ok


@contextmanager
def stars_on_the_wire():
    """Read and write 0.5-5 stars for every type, as the app's own requests do."""
    token = single_weight.REQUEST_STARS.set(True)
    try:
        yield
    finally:
        single_weight.REQUEST_STARS.reset(token)


# Parameter schemas.


def string(description, **extra):
    """Return a string parameter."""
    return {"type": "string", "description": description, **extra}


def integer(description, **extra):
    """Return a whole-number parameter."""
    return {"type": "integer", "description": description, **extra}


def number(description, **extra):
    """Return a number parameter."""
    return {"type": "number", "description": description, **extra}


def boolean(description):
    """Return a true/false parameter."""
    return {"type": "boolean", "description": description}


def choice(values, description):
    """Return a parameter that takes one of ``values``."""
    return {"type": "string", "enum": list(values), "description": description}


TITLE = string(
    'The title\'s id from search, like "tmdb/movie/603". '
    "A TV season or episode uses its show's id plus season and episode.",
)
SEASON = integer("TV only: the season number.", minimum=0)
EPISODE = integer("TV only: the episode number. Needs season too.", minimum=0)
TYPE = choice(TYPES, "Only this kind of title. Leave out for every kind.")
STARS = number("Stars from 0.5 to 5, in half steps.", minimum=0, maximum=5)
DAY = string('A day like "2026-12-01". Leave out for today.')
LIMIT = integer(f"How many to return, up to {MAX_LIMIT}. Default {DEFAULT_LIMIT}.", minimum=1, maximum=MAX_LIMIT)
LIST_ID = integer("The list's id from my_lists.", minimum=1)
TAGS = {"type": "array", "items": {"type": "string"}, "description": "Tags for the log."}


# Reading arguments. Lenient: "5" is 5 and "true" is true, so small slips still work.


def read_text(args, key, *, required=False):
    """Return a trimmed string, or None when it's left out."""
    value = args.get(key)
    if isinstance(value, str):
        value = value.strip()
    if value in (None, ""):
        if required:
            raise ToolError(f"{key} is required.")
        return None
    return str(value)


def read_number(args, key, *, required=False, low=None, high=None):
    """Return a Decimal, or None when it's left out."""
    value = args.get(key)
    if value in (None, ""):
        if required:
            raise ToolError(f"{key} is required.")
        return None
    try:
        parsed = None if isinstance(value, bool) else Decimal(str(value).strip())
    except InvalidOperation:
        parsed = None
    if parsed is None or not parsed.is_finite():
        raise ToolError(f"{key} must be a number.")
    if low is not None and parsed < low:
        raise ToolError(f"{key} must be at least {low}.")
    if high is not None and parsed > high:
        raise ToolError(f"{key} must be at most {high}.")
    return parsed


def read_whole(args, key, *, required=False, low=0):
    """Return a whole number, or None when it's left out."""
    parsed = read_number(args, key, required=required, low=low)
    if parsed is None:
        return None
    if parsed != parsed.to_integral_value():
        raise ToolError(f"{key} must be a whole number.")
    return int(parsed)


def read_flag(args, key):
    """Return True, False, or None when it's left out."""
    value = args.get(key)
    if value is None or isinstance(value, bool):
        return value
    text = str(value).strip().lower()
    if text in {"true", "yes", "1"}:
        return True
    if text in {"false", "no", "0"}:
        return False
    raise ToolError(f"{key} must be true or false.")


def read_stars(args, key="stars"):
    """Return stars as a Decimal: None when left out, 0 to clear, else 0.5 to 5."""
    stars = read_number(args, key, low=0, high=5)
    if stars is not None and stars * 2 != (stars * 2).to_integral_value():
        raise ToolError(f"{key} go in half steps, like 3.5.")
    return stars


def read_date(args, key, user):
    """Return a calendar day, or None when it's left out."""
    value = read_text(args, key)
    if value is None:
        return None
    today = user_calendar.today(user)
    if value.lower() == "today":
        return today
    if value.lower() == "yesterday":
        return today - timedelta(days=1)
    try:
        return date.fromisoformat(value[:10])
    except ValueError:
        raise ToolError(f'{key} must be a day like "{today.isoformat()}".') from None


def read_day(args, key, user):
    """Return a calendar day, today when it's left out."""
    return read_date(args, key, user) or user_calendar.today(user)


def read_choice(args, key, choices, *, required=False):
    """Return one of ``choices``; "In progress" reads as in_progress."""
    value = read_text(args, key, required=required)
    if value is None:
        return None
    value = value.lower().replace(" ", "_").replace("-", "_")
    if value not in choices:
        raise ToolError(f"{key} must be one of: {', '.join(choices)}.")
    return value


def read_tags(args, key="tags"):
    """Return a list of tags, or None when it's left out."""
    value = args.get(key)
    if value is None:
        return None
    if isinstance(value, str):
        value = value.split(",")
    if not isinstance(value, list):
        raise ToolError(f"{key} must be a list of words.")
    return [str(tag).strip() for tag in value if str(tag).strip()]


def read_limit(args):
    """Return how many rows to read."""
    return min(read_whole(args, "limit", low=1) or DEFAULT_LIMIT, MAX_LIMIT)


def parse_title(value):
    """Split a title id like "tmdb/movie/603" into its source, type and id."""
    parts = [part.strip() for part in str(value or "").strip().split("/", 2)]
    if len(parts) != 3 or not all(parts) or parts[1] not in TYPES:
        raise ToolError(f'"{value}" isn\'t a title id. Use an id from search, like "tmdb/movie/603".')
    return parts


def show_ref(args):
    """Return the API ref of the title the arguments name, never a season or episode."""
    source, media_type, media_id = parse_title(read_text(args, "title", required=True))
    return {"source": source, "media_type": media_type, "media_id": media_id}


def title_ref(args):
    """Return the API ref of the title, TV season or TV episode the arguments name."""
    ref = show_ref(args)
    season = read_whole(args, "season")
    episode = read_whole(args, "episode")
    if season is None and episode is None:
        return ref
    if ref["media_type"] != "tv":
        raise ToolError("Only TV shows take a season or episode here.")
    if season is None:
        raise ToolError("An episode needs its season too.")
    if episode is None:
        return {**ref, "media_type": "season", "season_number": season}
    return {**ref, "media_type": "episode", "season_number": season, "episode_number": episode}


def tracking_path(ref, rest=""):
    """Return the tracking API path of a ref, with ``rest`` after it."""
    return f"tracking/{ref['source']}/{ref['media_type']}/{ref['media_id']}/{rest}"


def hearted(user, ref):
    """Return whether the person has hearted the title."""
    item = find_item(ref)
    return item is not None and MediaLike.objects.filter(user=user, item=item).exists()


# Trimming answers: the app's payloads carry pictures, colors and layout the model
# never needs. These keep what a person would say about a title.


def title_id(ref):
    """Return a ref's id in the tools; seasons and episodes use their show's."""
    media_type = "tv" if ref.get("media_type") in ("season", "episode") else ref.get("media_type")
    return f"{ref.get('source')}/{media_type}/{ref.get('media_id')}"


def year_of(value):
    """Return the year a date string starts with, or None."""
    text = str(value or "")
    return int(text[:4]) if text[:4].isdigit() else None


def day_text(value):
    """Return a date or moment as the person's calendar day, like "2026-12-01".

    A UTC midnight is a stored calendar day, not a moment, as the server reads it
    (single_weight.is_calendar_datetime). A moment's day is on the current timezone,
    which run() sets to the person's calendar.
    """
    if not value:
        return None
    if isinstance(value, str):
        value = parse_datetime(value) or parse_date(value) or value
    if isinstance(value, datetime):
        if timezone.is_naive(value) or single_weight.is_calendar_datetime(value):
            return value.date().isoformat()
        return timezone.localtime(value).date().isoformat()
    if isinstance(value, date):
        return value.isoformat()
    return str(value)[:10]


def clip(text, limit):
    """Return text on one line, cut to ``limit`` characters."""
    text = " ".join(str(text or "").split())
    return text if len(text) <= limit else text[: limit - 1].rstrip() + "…"


def stars_value(value):
    """Return an API star rating as a plain number, or None."""
    if value in (None, ""):
        return None
    stars = float(value)
    return int(stars) if stars.is_integer() else stars


def brief(media):
    """Return a title in the few fields the model needs: its id, name and your state."""
    ref = media.get("ref") or {}
    row = {
        "id": title_id(ref),
        # A TV log's media is its season or episode; the diary adds the show's name.
        "title": media.get("show_title") or media.get("display_title") or media.get("title"),
        "type": ref.get("media_type"),
    }
    if ref.get("media_type") in ("season", "episode"):
        row["type"] = "tv"
        row["season"] = ref.get("season_number")
    if ref.get("media_type") == "episode":
        row["episode"] = ref.get("episode_number")
        if media.get("show_title") and media.get("episode_title"):
            row["episode_title"] = media["episode_title"]
    year = media.get("year") or year_of(media.get("release_date"))
    if year:
        row["year"] = year
    makers = [name if isinstance(name, str) else (name or {}).get("name") for name in media.get("made_by") or []]
    if makers := [name for name in makers if name]:
        row["by"] = ", ".join(makers[:3])
    row.update(your_state(media.get("user_state")))
    return row


def your_state(state):
    """Return the person's status, stars, heart and logs from a title's user_state."""
    if not isinstance(state, dict):
        return {}
    row = {}
    if state.get("status"):
        row["status"] = state["status"]
    if (stars := stars_value(state.get("rating"))) is not None:
        row["your_stars"] = stars
    if state.get("has_liked"):
        row["hearted"] = True
    if state.get("diary_count"):
        row["logs"] = state["diary_count"]
        if state.get("diary_consumed_at"):
            row["last_logged"] = day_text(state["diary_consumed_at"])
    return row


def progress_text(progress):
    """Return progress like "12/24 episodes" or "45%", or None."""
    if not isinstance(progress, dict) or progress.get("kind") == "binary":
        return None
    value, most, unit = progress.get("value"), progress.get("max"), progress.get("unit") or ""
    if value is None:
        return None
    if unit == "percent" or progress.get("kind") == "percentage":
        return f"{value}%"
    unit = unit if not unit or unit.endswith("s") else f"{unit}s"
    return (f"{value}/{most} {unit}" if most else f"{value} {unit}").strip()


def tracking_facts(state):
    """Return the parts of a tracking state worth reading."""
    if not isinstance(state, dict):
        return {}
    finished = state.get("status") == STATUSES["completed"]
    row = {
        "status": state.get("status"),
        "your_stars": stars_value(state.get("rating")),
        "progress": progress_text(state.get("progress")),
        "started": day_text(state.get("start_date")),
        # TV keeps its latest watch here while partway, which isn't a finish.
        "finished": day_text(state.get("end_date")) if finished else None,
        "hearted": state.get("liked") or None,
        "next_episode": next_episode(state),
    }
    return {key: value for key, value in row.items() if value is not None}


def next_episode(state):
    """Return the episode a show or anime is up to, like {"season": 2, "episode": 8}."""
    show = state.get("tv") or state.get("anime")
    up_next = show.get("up_next") if isinstance(show, dict) else None
    if not isinstance(up_next, dict) or up_next.get("episode_number") is None:
        return None
    row = {"season": up_next.get("season_number"), "episode": up_next["episode_number"], "title": up_next.get("title")}
    return {key: value for key, value in row.items() if value is not None}


def written(body):
    """Return the tracking state from a write's answer, which TV and anime wrap."""
    if isinstance(body, dict) and isinstance(body.get("tracking"), dict):
        return tracking_facts(body["tracking"])
    return tracking_facts(body)


def log_row(entry):
    """Return one log in a few fields."""
    title = brief(entry.get("media") or {})
    row = {
        "log_id": entry.get("id"),
        **{key: title[key] for key in ("id", "title", "type", "season", "episode", "episode_title", "year") if key in title},
        "date": day_text(entry.get("consumed_at")),
        "stars": stars_value(entry.get("rating")),
        "hearted": entry.get("liked") or None,
        "rewatch": entry.get("is_rewatch") or None,
        "review": clip(entry["review"], REVIEW_LIMIT) if entry.get("review") else None,
        "spoilers": entry.get("contains_spoilers") or None,
        "tags": entry.get("tags") or None,
    }
    return {key: value for key, value in row.items() if value is not None}


def list_row(custom_list, user):
    """Return one list in a few fields."""
    row = {
        "list_id": custom_list.get("id"),
        "name": custom_list.get("name"),
        "titles": custom_list.get("items_count"),
        "ranked": bool(custom_list.get("is_ranked")),
        "visibility": custom_list.get("visibility"),
    }
    if custom_list.get("description"):
        row["description"] = clip(custom_list["description"], 200)
    owner = (custom_list.get("owner") or {}).get("username")
    if owner and owner != user.get_username():
        row["owner"] = owner
    return row


def detail_values(details):
    """Return a title's details that read as text: runtime, genres, pages and so on."""
    values = {}
    for key, value in details.items():
        if any(word in key for word in DROPPED_WORDS) or key.endswith(("_id", "_ids")) or isinstance(value, bool):
            continue
        if isinstance(value, (int, float)) or (isinstance(value, str) and value):
            values[key] = clip(value, 200) if isinstance(value, str) else value
        elif isinstance(value, list):
            names = [item if isinstance(item, (str, int, float)) else (item or {}).get("name") for item in value]
            if names := [name for name in names if name not in (None, "")]:
                values[key] = names[:10]
    return dict(list(values.items())[:25])


def credit_names(people, limit):
    """Return names with their parts, like "Zendaya (Chani)"."""
    names = []
    for person in people or []:
        part = person.get("character") or person.get("role")
        name = f"{person.get('name')} ({part})" if part else person.get("name")
        if name not in names:
            names.append(name)
    return names[:limit]


def title_facts(detail):
    """Return what a title's page says, trimmed for the model."""
    facts = brief(detail)
    if detail.get("overview"):
        facts["overview"] = clip(detail["overview"], OVERVIEW_LIMIT)
    if details := detail_values(detail.get("details") or {}):
        facts["details"] = details
    if crew := credit_names(detail.get("crew"), 8):
        facts["crew"] = crew
    if cast := credit_names(detail.get("cast"), 10):
        facts["cast"] = cast
    if seasons := detail.get("seasons"):
        facts["seasons"] = [
            {
                "season": season.get("season_number"),
                "title": season.get("title"),
                "episodes": season.get("episode_count"),
                "year": year_of(season.get("release_date")),
            }
            for season in seasons
        ]
    if episodes := detail.get("episodes"):
        facts["episodes"] = [
            {"episode": episode.get("episode_number"), "title": episode.get("title"), "aired": episode.get("air_date")}
            for episode in episodes[:60]
        ]
    completion = detail.get("completion")
    if isinstance(completion, dict) and facts.get("type") == "tv":
        facts["episodes_watched"] = f"{completion.get('completed_count')}/{completion.get('total_count')}"
    return facts


def compact(value, depth=0):
    """Shrink a big answer: titles become briefs, lists keep a few rows, pictures go."""
    if depth > NESTED_DEPTH_LIMIT:
        return None
    if isinstance(value, list):
        return [compact(item, depth + 1) for item in value[:NESTED_LIST_LIMIT]]
    if not isinstance(value, dict):
        return value
    if isinstance(value.get("ref"), dict) and "title" in value:
        rest = {key: item for key, item in value.items() if key not in SUMMARY_KEYS}
        return {**brief(value), **compact(rest, depth + 1)}
    trimmed = {}
    for key, item in value.items():
        if any(word in key for word in DROPPED_WORDS):
            continue
        kept = compact(item, depth + 1)
        if kept not in (None, "", [], {}):
            trimmed[key] = kept
    return trimmed


def list_rows(context, list_id, *, ranked):
    """Return every row of a list in the app's order: by position when ranked."""
    rows, page = [], 1
    while len(rows) < LIST_READ_LIMIT:
        body = context.get(
            f"lists/{list_id}/items/",
            sort="position" if ranked else "date_added",
            direction="asc",
            page=page,
            page_size=MAX_LIMIT,
        )
        rows.extend(body.get("results", []))
        if not body.get("next"):
            break
        page += 1
    return rows


def move_on_list(context, list_id, ref, position):
    """Move a title on a list to ``position`` (1 is the top); return where it landed."""
    info = context.get(f"lists/{list_id}/", include_items="false")
    if not info.get("is_ranked"):
        raise ToolError("Only ranked lists keep an order. Leave position out, or rank the list in the app.")
    order = [row["ref"]["item_id"] for row in list_rows(context, list_id, ranked=True)]
    item = find_item(ref)
    if item is None or item.pk not in order:
        raise ToolError("That title isn't on this list.")
    order.remove(item.pk)
    index = min(position, len(order) + 1) - 1
    order.insert(index, item.pk)
    context.send("PATCH", f"lists/{list_id}/items/reorder/", {"item_ids": order})
    return index + 1


# Reading tools.


@tool(
    "search",
    "Search titles",
    "Find movies, shows, anime, manga, games, books, comics or albums by name. Returns up to "
    "10 matches, each with the id the other tools take, plus your status and stars when "
    "you've tracked one.",
    {
        "query": string("What to look for: a title, maybe with its year or who made it."),
        "type": choice(TYPES, "Only this kind of title. Leave out to search every kind."),
    },
    ["query"],
)
def search(context, args):
    """Search one kind of title, or every kind the person has on."""
    query = read_text(args, "query", required=True)
    media_type = read_choice(args, "type", TYPES)
    if media_type:
        body = context.get("media/search/", media_type=media_type, q=query)
    else:
        body = context.get("media/search/", scope="all", q=query)
    found = {"results": [brief(result) for result in body.get("results", [])[:SEARCH_LIMIT]]}
    if body.get("unavailable_media_types"):
        found["not_searched"] = body["unavailable_media_types"]
    return found


@tool(
    "get_title",
    "Get a title",
    "Facts about one title, TV season or episode (overview, details, people, seasons) and "
    "where you are with it: status, stars, progress and your logs of it.",
    {"title": TITLE, "season": SEASON, "episode": EPISODE},
    ["title"],
)
def get_title(context, args):
    """Read a title's page, then the person's tracking and logs of it."""
    ref = title_ref(args)
    numbers = {"season_number": ref.get("season_number"), "episode_number": ref.get("episode_number")}
    detail = context.get(f"media/{ref['source']}/{ref['media_type']}/{ref['media_id']}/", **numbers)
    facts = title_facts(detail)
    item_id = (detail.get("ref") or {}).get("item_id")
    if not item_id:
        return facts
    try:
        tracking = tracking_facts(context.get(tracking_path(ref), **numbers))
    except api_calls.ApiError as error:
        if error.status_code != 404:
            raise
        tracking = {}
    if tracking:
        facts["tracking"] = tracking
    logs = context.get(
        "diary/",
        item_id=item_id,
        tv_rollup="true" if ref["media_type"] == "tv" else None,
        page_size=10,
    )
    if logs.get("results"):
        facts["your_logs"] = [log_row(entry) for entry in logs["results"]]
    return facts


@tool(
    "my_library",
    "Your library",
    "Titles in your library with your status, stars and progress. Filter by kind and "
    "status. Leave kind out for every kind: you get each kind's count and the first rows.",
    {
        "type": TYPE,
        "status": choice(STATUSES, "Only titles with this status."),
        "sort": choice(LIBRARY_SORTS, "The order. Default: release date, newest first."),
        "limit": LIMIT,
    },
)
def my_library(context, args):
    """Read library rows, one kind at a time, as the Library page does."""
    media_type = read_choice(args, "type", TYPES)
    status = read_choice(args, "status", STATUSES)
    sort = read_choice(args, "sort", LIBRARY_SORTS)
    limit = read_limit(args)
    enabled = set(context.user.get_enabled_media_types())
    kinds = [media_type] if media_type else [kind for kind in TYPES if kind in enabled]
    counts, titles = {}, []
    for kind in kinds:
        body = context.get(
            "tracking/",
            media_type=kind,
            status=STATUSES[status] if status else None,
            ordering=LIBRARY_SORTS[sort] if sort else None,
            page_size=limit,
        )
        counts[kind] = body.get("count") or 0
        titles.extend({**brief(row["media"]), **tracking_facts(row.get("tracking"))} for row in body.get("results", []))
    return {"counts": counts, "titles": titles[:limit]}


@tool(
    "my_diary",
    "Your diary",
    "Your logs, newest first: what you finished and on which day, with stars, hearts, "
    "reviews and tags.",
    {
        "type": TYPE,
        "from": string('Only logs on or after this day, like "2026-01-01".'),
        "to": string("Only logs on or before this day."),
        "min_stars": number("Only logs with at least these stars.", minimum=0.5, maximum=5),
        "hearted": boolean("true for only logs with a heart."),
        "has_review": boolean("true for only logs with a review."),
        "tag": string("Only logs with this tag."),
        "query": string("Only titles matching these words."),
        "limit": LIMIT,
    },
)
def my_diary(context, args):
    """Read the person's logs through the diary's own filters."""
    media_type = read_choice(args, "type", TYPES)
    start = read_date(args, "from", context.user)
    end = read_date(args, "to", context.user)
    min_stars = read_stars(args, "min_stars")
    body = context.get(
        "diary/",
        # A show's logs include its seasons' and episodes'.
        media_type=["tv", "season", "episode"] if media_type == "tv" else media_type,
        watched_from=start.isoformat() if start else None,
        watched_to=end.isoformat() if end else None,
        # Stored ratings are doubled stars.
        rating_min=min_stars * 2 if min_stars else None,
        liked="true" if read_flag(args, "hearted") else None,
        has_review="true" if read_flag(args, "has_review") else None,
        tag=read_text(args, "tag"),
        q=read_text(args, "query"),
        page_size=read_limit(args),
    )
    return {"count": body.get("count"), "logs": [log_row(entry) for entry in body.get("results", [])]}


@tool(
    "my_stats",
    "Your stats",
    "Your numbers for a stretch of time: titles and logs by kind, hours, ratings, top "
    "titles, genres, people, release years and months. Leave both days out for all time.",
    {
        "from": string('First day, like "2026-01-01".'),
        "to": string("Last day. Leave out for today."),
        "type": TYPE,
    },
)
def my_stats(context, args):
    """Read the Stats page's numbers for a range, trimmed."""
    start = read_date(args, "from", context.user)
    end = read_date(args, "to", context.user)
    if start is None and end is None:
        start_text = end_text = "all"
    else:
        start_text = (start or date(1900, 1, 1)).isoformat()
        end_text = (end or context.today()).isoformat()
    body = context.get(
        "stats/me/summary/",
        schema="2",
        start_date=start_text,
        end_date=end_text,
        media_type=read_choice(args, "type", TYPES),
    )
    return compact(body)


@tool("my_lists", "Your lists", "Your lists, and lists you help edit, with their ids and sizes.")
def my_lists(context, args):
    """Read the person's media lists."""
    body = context.get("lists/")
    return {"lists": [list_row(custom_list, context.user) for custom_list in body.get("results", [])]}


@tool(
    "get_list",
    "Get a list",
    "The titles on one of your lists, in order: by position on a ranked list.",
    {"list_id": LIST_ID},
    ["list_id"],
)
def get_list(context, args):
    """Read one list and its titles in order."""
    list_id = read_whole(args, "list_id", required=True, low=1)
    info = context.get(f"lists/{list_id}/", include_items="false")
    ranked = bool(info.get("is_ranked"))
    rows = list_rows(context, list_id, ranked=ranked)
    titles = [{"position": row.get("position"), **brief(row)} if ranked else brief(row) for row in rows]
    return {**list_row(info, context.user), "items": titles[:LIST_SHOW_LIMIT]}


@tool(
    "upcoming_episodes",
    "Upcoming episodes",
    "The next episodes to air for shows and anime you watch, with their air dates.",
)
def upcoming_episodes(context, args):
    """Read Home's Up next: episodes that haven't aired yet."""
    body = context.get("tracking/up-next/")
    episodes = []
    for row in body.get("results", []):
        airing = row.get("airing") or {}
        episode = {
            **brief(row.get("media") or {}),
            "season": airing.get("season_number"),
            "episode": airing.get("episode_number"),
            "airs": day_text(airing.get("air_date")),
        }
        episodes.append({key: value for key, value in episode.items() if value is not None})
    return {"episodes": episodes}


# Writing tools. Each one changes the person's data right away, as the app would.

LOG_FIELDS = {
    "stars": STARS,
    "heart": boolean("true to heart it, false to take the heart off."),
    "review": string("A review, in the person's words."),
    "rewatch": boolean("true if they'd seen, read or played it before."),
    "spoilers": boolean("true if the review gives things away."),
    "tags": TAGS,
}


@tool(
    "log",
    "Log a title",
    "Log a title as finished on a day: it goes in the diary, counts in stats and shows "
    "in friends' feeds. Use it for a movie, album, book, game, anime, manga, comic, TV show, "
    "season or episode. A TV show or season log counts every aired episode in it watched. "
    "Stars, heart and review are optional.",
    {"title": TITLE, "season": SEASON, "episode": EPISODE, "date": DAY, **LOG_FIELDS},
    ["title"],
    writes=True,
)
def log(context, args):
    """Save a finished log the way the app's log screen does for each type."""
    ref = title_ref(args)
    finished = read_day(args, "date", context.user)
    stars = read_stars(args)
    if stars == 0:
        raise ToolError("stars go from 0.5 to 5. Leave stars out for no rating.")
    fields = {
        "rating": str(stars) if stars else None,
        "liked": read_flag(args, "heart"),
        "review": read_text(args, "review"),
        "is_rewatch": read_flag(args, "rewatch"),
        "contains_spoilers": read_flag(args, "spoilers"),
        "tags": read_tags(args),
        "mutation_id": str(uuid.uuid4()),
    }
    fields = {key: value for key, value in fields.items() if value is not None}
    if ref["media_type"] in COMPLETION_TYPES:
        # These read a missing heart as none; send the current one, as the app does.
        fields.setdefault("liked", hearted(context.user, ref))
        body = context.send("POST", tracking_path(ref, "complete/"), {**fields, "completion_date": finished.isoformat()})
        entry = body.get("diary_entry") or {}
    else:
        entry = context.send(
            "POST",
            "diary/",
            {**fields, "ref": ref, "consumed_at": finished.isoformat(), "auto_mark_consumed": True},
        )
    whole = {"tv": "the whole show", "season": f"all of season {ref.get('season_number')}"}.get(ref["media_type"])
    done = f"Logged {whole}: every aired episode in it now counts as watched." if whole else "Logged."
    return {"done": done, **log_row(entry)}


@tool(
    "edit_log",
    "Edit a log",
    "Change one of your logs. Only what you pass changes. stars 0 takes the stars off; an "
    "empty review removes it.",
    {"log_id": integer("The log's id from my_diary or get_title.", minimum=1), "date": DAY, **LOG_FIELDS},
    ["log_id"],
    writes=True,
    destructive=True,
)
def edit_log(context, args):
    """Change only the log fields passed."""
    log_id = read_whole(args, "log_id", required=True, low=1)
    changes = {}
    if read_text(args, "date") is not None:
        changes["consumed_at"] = read_day(args, "date", context.user).isoformat()
    if (stars := read_stars(args)) is not None:
        changes["rating"] = str(stars) if stars else None
    for key, field in (("heart", "liked"), ("rewatch", "is_rewatch"), ("spoilers", "contains_spoilers")):
        if (value := read_flag(args, key)) is not None:
            changes[field] = value
    if "review" in args:
        changes["review"] = read_text(args, "review") or ""
    if (tags := read_tags(args)) is not None:
        changes["tags"] = tags
    if not changes:
        raise ToolError("Pass at least one thing to change.")
    entry = context.send("PATCH", f"diary/{log_id}/", changes)
    return {"done": "Saved.", **log_row(entry)}


@tool(
    "rate",
    "Rate a title",
    "Set your stars or heart on a title without logging it. stars 0 takes your stars off. "
    "For TV, pass season to rate one season. A show, season or anime you're partway "
    "through takes stars only through log; on one you haven't started, stars also mark "
    "it watched.",
    {"title": TITLE, "season": SEASON, "stars": STARS, "heart": LOG_FIELDS["heart"]},
    ["title"],
    writes=True,
    destructive=True,
)
def rate(context, args):
    """Set stars through each type's rating route, and the heart through liked media."""
    if read_whole(args, "episode") is not None:
        raise ToolError("Episodes aren't rated on their own. Rate the season, or log the episode.")
    ref = title_ref(args)
    stars = read_stars(args)
    heart = read_flag(args, "heart")
    if stars is None and heart is None:
        raise ToolError("Pass stars, heart or both.")
    state = {}
    if stars is not None:
        rating = str(stars) if stars else None
        if ref["media_type"] in ("tv", "season", "anime"):
            show = {**ref, "media_type": "anime" if ref["media_type"] == "anime" else "tv"}
            data = {"rating": rating}
            if ref.get("season_number") is not None:
                data["season_number"] = ref["season_number"]
            body = context.send("POST", tracking_path(show, "actions/rate/"), data)
        else:
            body = context.send("PATCH", tracking_path(ref), {"rating": rating})
        state = written(body)
    if heart is not None:
        context.send("POST" if heart else "DELETE", "me/liked-media/", {"ref": ref})
        state["hearted"] = heart
    return {"done": "Saved.", **state}


@tool(
    "set_status",
    "Set a title's status",
    "Move a title in your library to planning, in_progress, paused, dropped or completed. "
    "completed marks it finished with no date and no log; to record the day, use log.",
    {"title": TITLE, "status": choice(STATUSES, "The new status.")},
    ["title", "status"],
    writes=True,
    destructive=True,
)
def set_status(context, args):
    """Change a title's status; completed is the app's undated mark."""
    ref = show_ref(args)
    status = read_choice(args, "status", STATUSES, required=True)
    if status == "completed":
        # A book's undated read is its complete endpoint with no date.
        rest = "complete/" if ref["media_type"] == "book" else "actions/consume/"
        body = context.send("POST", tracking_path(ref, rest), {})
    else:
        body = context.send("PATCH", tracking_path(ref), {"status": STATUSES[status]})
    return {"done": "Saved.", **written(body)}


@tool(
    "update_progress",
    "Update progress",
    "Save how far you are into a title you're partway through. TV: season and episode you "
    "watched. Anime: episode. Books: pages or percent. Manga: chapter. Comics: issue, as "
    "chapter. Games: percent, hours or both. Movies and albums have no progress: log them.",
    {
        "title": TITLE,
        "season": integer("TV: the season of the episode you watched.", minimum=0),
        "episode": integer("TV and anime: the episode you watched.", minimum=0),
        "catch_up": boolean("TV and anime: true also marks every earlier episode watched."),
        "pages": integer("Books: the page you're on.", minimum=0),
        "percent": number("Books and games: how far through, 0 to 100.", minimum=0, maximum=100),
        "chapter": integer("Manga: the chapter you're on. Comics: the issue.", minimum=0),
        "hours": number("Games: total hours played so far.", minimum=0),
        "date": DAY,
    },
    ["title"],
    writes=True,
    destructive=True,
)
def update_progress(context, args):
    """Save progress through the title type's own progress route."""
    ref = show_ref(args)
    progress = PROGRESS.get(ref["media_type"])
    if progress is None:
        raise ToolError("Movies and albums have no progress. Use log, or set_status.")
    body = progress(context, ref, args, read_day(args, "date", context.user))
    return {"done": "Saved.", **written(body)}


def tv_progress(context, ref, args, day):
    """Tick a TV episode: today, an earlier day, or with every episode before it."""
    numbers = {
        "season_number": read_whole(args, "season", required=True),
        "episode_number": read_whole(args, "episode", required=True),
    }
    if read_flag(args, "catch_up"):
        return context.send("POST", tracking_path(ref, "actions/mark_up_to/"), numbers)
    if day == context.today():
        return context.send("POST", tracking_path(ref, "actions/tick/"), numbers)
    # An earlier day's watch goes through the episode's watch route, at noon that day.
    watched_at = datetime.combine(day, time(12), tzinfo=user_calendar.calendar_tz(context.user))
    path = tracking_path(
        ref,
        f"seasons/{numbers['season_number']}/episodes/{numbers['episode_number']}/watch/",
    )
    context.send("POST", path, {"watched_at": watched_at.isoformat()})
    # That route answers with the season; answer with the show, as the others do.
    return context.get(tracking_path(ref))


def anime_progress(context, ref, args, day):
    """Tick an anime episode today, alone or with every episode before it."""
    episode = read_whole(args, "episode", required=True, low=1)
    if day != context.today():
        raise ToolError("Anime episodes are marked for today only. To record an earlier day, log the anime.")
    action = "mark_up_to" if read_flag(args, "catch_up") else "tick"
    return context.send("POST", tracking_path(ref, f"actions/{action}/"), {"episode_number": episode})


def book_progress(context, ref, args, day):
    """Save a book's page or percent."""
    pages = read_whole(args, "pages")
    percent = read_number(args, "percent", low=0, high=100)
    if (pages is None) == (percent is None):
        raise ToolError("Books take pages or percent: one of them.")
    if pages is not None:
        data = {"progress_type": "pages", "value": pages}
    else:
        data = {"progress_type": "percentage", "value": str(percent.quantize(Decimal("0.01")))}
    return context.send("POST", tracking_path(ref, "progress/"), {**data, "progressed_on": day.isoformat()})


def series_progress(context, ref, args, day):
    """Save a manga's chapter or a comic's issue."""
    chapter = read_whole(args, "chapter", required=True)
    data = {"value": chapter, "progressed_on": day.isoformat(), "mutation_id": str(uuid.uuid4())}
    return context.send("POST", tracking_path(ref, "progress/"), data)


def game_progress(context, ref, args, day):
    """Save a game's percent and hours played."""
    percent = read_number(args, "percent", low=0, high=100)
    hours = read_number(args, "hours", low=0)
    if percent is None and hours is None:
        raise ToolError("Games take percent, hours or both.")
    data = {"progressed_on": day.isoformat()}
    if percent is not None:
        data["percentage"] = str(percent.quantize(Decimal("0.01")))
    if hours is not None:
        data["total_minutes"] = int((hours * 60).to_integral_value())
    return context.send("POST", tracking_path(ref, "progress/"), data)


PROGRESS = {
    "tv": tv_progress,
    "anime": anime_progress,
    "book": book_progress,
    "manga": series_progress,
    "comic": series_progress,
    "game": game_progress,
}


@tool(
    "create_list",
    "Create a list",
    "Make a new list of titles. Returns its id, for add_to_list.",
    {
        "name": string("The list's name."),
        "description": string("A line about the list."),
        "ranked": boolean("true for a numbered list, where order matters."),
        "visibility": choice(("public", "unlisted", "private"), "Who can see it. Leave out for the app's default."),
    },
    ["name"],
    writes=True,
)
def create_list(context, args):
    """Make a media list."""
    data = {
        "name": read_text(args, "name", required=True),
        "description": read_text(args, "description"),
        "is_ranked": read_flag(args, "ranked"),
        "visibility": read_choice(args, "visibility", ("public", "unlisted", "private")),
    }
    body = context.send("POST", "lists/", {key: value for key, value in data.items() if value is not None})
    return {"done": "Made the list.", **list_row(body, context.user)}


@tool(
    "add_to_list",
    "Add to a list",
    "Add a title to one of your lists: at the end, or at a position (1 is the top).",
    {
        "list_id": LIST_ID,
        "title": TITLE,
        "season": SEASON,
        "episode": EPISODE,
        "position": integer("Where to put it, 1 being the top. Leave out for the end.", minimum=1),
    },
    ["list_id", "title"],
    writes=True,
)
def add_to_list(context, args):
    """Add a title to a list, then move it when a position is asked for."""
    list_id = read_whole(args, "list_id", required=True, low=1)
    ref = title_ref(args)
    position = read_whole(args, "position", low=1)
    body = context.send("POST", f"lists/{list_id}/items/", {"ref": ref})
    added = {"done": "Added.", **brief(body.get("item") or {})}
    if position is not None:
        added["position"] = move_on_list(context, list_id, ref, position)
    return added


@tool(
    "remove_from_list",
    "Remove from a list",
    "Take a title off one of your lists.",
    {"list_id": LIST_ID, "title": TITLE, "season": SEASON, "episode": EPISODE},
    ["list_id", "title"],
    writes=True,
    destructive=True,
)
def remove_from_list(context, args):
    """Take a title off a list."""
    list_id = read_whole(args, "list_id", required=True, low=1)
    item = find_item(title_ref(args))
    if item is None:
        raise ToolError("That title isn't on this list.")
    try:
        context.send("DELETE", f"lists/{list_id}/items/{item.pk}/")
    except api_calls.ApiError as error:
        if error.status_code == 404:
            raise ToolError("That list doesn't have this title. Check both with my_lists and get_list.") from error
        raise
    return {"done": f"Removed {item.shown_title}."}


@tool(
    "move_in_list",
    "Move in a list",
    "Move a title to a new position on one of your lists, 1 being the top.",
    {
        "list_id": LIST_ID,
        "title": TITLE,
        "season": SEASON,
        "episode": EPISODE,
        "position": integer("The new position, 1 being the top.", minimum=1),
    },
    ["list_id", "title", "position"],
    writes=True,
    destructive=True,
)
def move_in_list(context, args):
    """Move a title on a ranked list."""
    list_id = read_whole(args, "list_id", required=True, low=1)
    position = read_whole(args, "position", required=True, low=1)
    landed = move_on_list(context, list_id, title_ref(args), position)
    return {"done": "Moved.", "position": landed}

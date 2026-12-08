"""The agent's tools: each calls Spine's own API as the person, then trims the answer.

One set of tools serves the MCP server now and the chat's agent loop later. A tool's
description is what the model reads, so it says what to pass and what comes back.
Stars are 0.5 to 5 for every type, as the app sends them, and dates are the person's
own calendar days.
"""

import logging
import uuid
from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass, field
from datetime import date, datetime, timedelta
from decimal import Decimal, InvalidOperation
from itertools import zip_longest
from time import monotonic

from django.db import OperationalError, transaction
from django.utils import timezone
from django.utils.dateparse import parse_date, parse_datetime
from requests import RequestException

from ai import api_calls, saves
from ai.models import Change
from api.exceptions import ProgressRowConflict
from api.serializers.common import find_item
from api.services import activity_rows, progress_rows
from app import single_weight, user_calendar
from app.mixins import in_dry_run
from app.models import DiaryEntry, MediaLike
from app.providers.services import ProviderAPIError
from lists.models import CustomList, CustomListItem
from social.models import ProgressChange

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
# Types watched or heard in one sitting: no progress, and a log is their whole state.
SINGLE_TYPES = {"movie", "music"}
OPEN_STATUSES = {STATUSES[key] for key in ("planning", "in_progress", "paused", "dropped")}
DEFAULT_LIMIT = 25
MAX_LIMIT = 100
# The most titles a read ranked by stars (best, worst, favorites) is held as.
MOST_RANKED = 40
SEARCH_LIMIT = 10
# Most options a question shows: enough for every list most people have.
ASK_LIMIT = 10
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


# The one kind of title the person chose for this turn, or None for every kind. A title
# id of another kind is refused and every search and query is held to this one.
_type_lock = ContextVar("type_lock", default=None)


@contextmanager
def type_locked(media_type):
    """Hold every tool to one kind of title while the code inside runs."""
    token = _type_lock.set(media_type or None)
    try:
        yield
    finally:
        _type_lock.reset(token)


def locked_type():
    """Return the kind of title the tools are held to, or None for every kind."""
    return _type_lock.get()


@dataclass
class Context:
    """Who a tool acts for, the request that carried the call, and its chat if any.

    A write keeps how to put itself back with undo_with, or why it can't with no_undo;
    run saves that as a Change.
    """

    user: object
    request: object
    chat: object = None
    # The guide's exchange a change belongs to, when the green check is saving it.
    turn: object = None
    # What the guide's turn remembers from its reads: the titles they found, to hold.
    memory: object = None
    summary: str = ""
    undo: list = field(default_factory=list)
    cant_undo: str = ""
    # A failure that was a provider's or the network's: the same call may work soon.
    may_pass: bool = False

    def undo_with(self, summary, *calls):
        """Keep what this write did, and the API calls that put it back, in order."""
        self.summary = summary
        self.undo.extend(calls)

    def no_undo(self, summary, why):
        """Keep what this write did, and why there's no exact way to put it back."""
        self.summary = summary
        self.cant_undo = why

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
    # Only the app's chat has it: an MCP client asks in its own words.
    chat_only: bool = False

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


def tool(name, title, description, params=None, required=(), *, writes=False, destructive=False, chat_only=False):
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
            chat_only=chat_only,
        )
        return function

    return register


def mcp_tools():
    """Return the tools an MCP client gets: all but the chat's own."""
    return {name: selected for name, selected in TOOLS.items() if not selected.chat_only}


def run(name, arguments, *, user, request, chat=None, turn=None, context=None, registry=None):
    """Run one tool as ``user``; return its result and whether it failed.

    A failure's result is one line for the model. Writes run in one transaction, so a
    tool that fails halfway changes nothing. A write that can be put back saves its
    undo as a Change, and its result gives the change's id. A dry run saves no Change:
    its writes are rolled back, and so would be the Change.

    ``context`` lets the caller read what the write kept (its summary and undo) after,
    and ``registry`` runs a set of tools other than TOOLS (the guide's).
    """
    selected = (registry or TOOLS)[name]
    context = context or Context(user=user, request=request, chat=chat, turn=turn)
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
                    if context.summary and not in_dry_run():
                        change = Change.objects.create(
                            user=user,
                            chat=chat,
                            turn=turn,
                            tool=name,
                            summary=context.summary[:200],
                            undo=context.undo,
                            cant_undo=context.cant_undo[:200],
                        )
                        result = {**result, "change_id": change.pk}
        ok = True
    except ToolError as error:
        result = str(error)
    except api_calls.ApiError as error:
        result = error.message
        context.may_pass = error.may_pass
    except ProviderAPIError as error:
        result = f"{error.provider} didn't answer. Try again in a moment."
        context.may_pass = True
    except Exception as error:  # A broken tool must not break the conversation.
        logger.exception("AI tool %s failed", name)
        result = "Something went wrong in Spine. Try again, or try another way."
        context.may_pass = isinstance(error, (RequestException, OperationalError))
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


def read_type(args):
    """Return the kind of title asked for: the one they chose for this turn wins."""
    return locked_type() or read_choice(args, "type", TYPES)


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
    if "/" in parts[2]:
        raise ToolError(f'"{value}" has more after the id. Give the id alone, like "tmdb/tv/1396": a season or episode goes in season and episode.')
    if locked_type() and parts[1] != locked_type():
        raise ToolError(f"They chose {locked_type()}, so only {locked_type()} titles work here. Search again within {locked_type()}.")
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
    """Return the tracking facts from a write's answer, which TV and anime wrap."""
    return tracking_facts(state_of(body))


def state_of(body):
    """Return the tracking state in an answer that may wrap it."""
    if isinstance(body, dict) and isinstance(body.get("tracking"), dict):
        return body["tracking"]
    return body


def tracking_state(context, ref):
    """Return a title's tracking state, or None when it isn't in the library."""
    try:
        return state_of(context.get(tracking_path(ref)))
    except api_calls.ApiError as error:
        if error.status_code != 404:
            raise
        return None


def title_name(ref):
    """Return a title's name for a change's summary."""
    item = find_item(ref)
    return item.shown_title if item is not None else "a title"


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
    """Move a title on a list to ``position``, 1 being the top.

    Returns where it landed and the list's order before.
    """
    before = list_order(context, list_id)
    if before is None:
        raise ToolError("Only ranked lists keep an order. Leave position out, or rank the list in the app.")
    item = find_item(ref)
    if item is None or item.pk not in before:
        raise ToolError("That title isn't on this list.")
    order = [item_id for item_id in before if item_id != item.pk]
    index = min(position, len(order) + 1) - 1
    order.insert(index, item.pk)
    context.send("PATCH", f"lists/{list_id}/items/reorder/", {"item_ids": order})
    return index + 1, before


def list_order(context, list_id):
    """Return a ranked list's item ids from the top, or None when it isn't ranked."""
    info = context.get(f"lists/{list_id}/", include_items="false")
    if not info.get("is_ranked"):
        return None
    return [row["ref"]["item_id"] for row in list_rows(context, list_id, ranked=True)]


def reorder(list_id, order):
    """Return the API call that puts a ranked list back in this order."""
    return {"method": "PATCH", "path": f"lists/{list_id}/items/reorder/", "data": {"item_ids": order}}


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
    media_type = read_type(args)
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
    if context.memory:
        context.memory.found = {"hold": "title", "title": args["title"]}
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
    media_type = read_type(args)
    status = read_choice(args, "status", STATUSES)
    sort = read_choice(args, "sort", LIBRARY_SORTS)
    limit = read_limit(args)
    enabled = set(context.user.get_enabled_media_types())
    kinds = [media_type] if media_type else [kind for kind in TYPES if kind in enabled]
    counts, rows, found = {}, [], []
    for kind in kinds:
        body = context.get(
            "tracking/",
            media_type=kind,
            status=STATUSES[status] if status else None,
            ordering=LIBRARY_SORTS[sort] if sort else None,
            page_size=limit,
            every=every_title(context),
        )
        counts[kind] = body.get("count") or 0
        results = body.get("results", [])
        rows.append([{**brief(row["media"]), **tracking_facts(row.get("tracking"))} for row in results])
        found.append(body.get("every", []))
    # A row of each kind in turn, so one big kind doesn't crowd out the rest.
    titles = [title for turn in zip_longest(*rows) for title in turn if title is not None]
    answer = {"counts": counts, "titles": titles[:limit]}
    if context.memory:
        ids = [item_id for turn in zip_longest(*found) for item_id in turn if item_id is not None]
        answer["result"] = context.memory.remember(ids)
        # The kinds added up, which the model gets wrong.
        answer["how_many"] = context.memory.sources[answer["result"]].total
    return answer


def every_title(context):
    """Ask a read for every title behind its page, when the guide may hold them."""
    return "true" if context.memory else None


# The days the guide falls back on when this week or the last has nothing in it.
LAST_DAYS = 7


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
        "max_stars": number("Only logs with at most these stars.", minimum=0.5, maximum=5),
        "hearted": boolean("true for only logs with a heart."),
        "has_review": boolean("true for only logs with a review."),
        "tag": string("Only logs with this tag."),
        "query": string("Only titles matching these words."),
        "sort": choice(
            ("newest", "stars", "lowest"),
            "The order: newest first (default), most stars first, or fewest stars first.",
        ),
        "limit": LIMIT,
    },
)
def my_diary(context, args):
    """Read the person's logs through the diary's own filters."""
    start, end = read_date(args, "from", context.user), read_date(args, "to", context.user)
    asked = read_whole(args, "limit", low=1)
    filters, ranked = diary_filters(context, args, asked)
    body = context.get("diary/", watched_from=start.isoformat() if start else None, watched_to=end.isoformat() if end else None, **filters)
    # People say "last week" loosely: one with nothing in it gives the last seven days.
    loose = (start, end or context.today()) in getattr(context.memory, "weeks", ())
    fallback = last_days(context, filters) if loose and not body.get("results") else None
    body = fallback.body if fallback else body
    results = body.get("results", [])
    answer = {"count": body.get("count"), "logs": [log_row(entry) for entry in results[: read_limit(args)]]}
    if fallback:
        answer["note"] = (
            f"nothing from {start} to {end}, so these are the last {LAST_DAYS} days instead, {fallback.first} to "
            f"{fallback.last}. Head them 'Last {LAST_DAYS} days' and say in your facts that the week was empty."
        )
    if context.memory:
        hold_diary(context, answer, body["every"], asked, ranked, fallback)
    return answer


def diary_filters(context, args, asked):
    """Return the diary's filters for a read, and how it is ranked ("" for none)."""
    min_stars, max_stars = read_stars(args, "min_stars"), read_stars(args, "max_stars")
    hearted = read_flag(args, "hearted")
    sort = read_choice(args, "sort", ("newest", "stars", "lowest"))
    # Unless they asked for a few ("top 10"), the guide holds a read ranked by stars as
    # best, worst or favorites: it reads them all and keeps what that means.
    ranked = ""
    if context.memory and (not asked or asked >= MOST_RANKED):
        ranked = "worst" if sort == "lowest" else "favorites" if hearted else "best" if sort == "stars" else ""
    by_stars = sort in ("stars", "lowest") or bool(ranked)
    media_type = read_type(args)
    filters = {
        # A show's logs include its seasons' and episodes'.
        "media_type": ["tv", "season", "episode"] if media_type == "tv" else media_type,
        # Stored ratings are doubled stars.
        "rating_min": min_stars * 2 if min_stars else None,
        "rating_max": max_stars * 2 if max_stars else None,
        "liked": "true" if hearted else None,
        "has_review": "true" if read_flag(args, "has_review") else None,
        "tag": read_text(args, "tag"),
        "q": read_text(args, "query"),
        "sort": "your_rating" if by_stars else None,
        "direction": ("asc" if sort == "lowest" else "desc") if by_stars else None,
        "page_size": read_limit(args),
        "every": every_title(context),
    }
    return filters, ranked


@dataclass
class LastDays:
    """The last seven days, read when the week they said had nothing in it."""

    body: dict
    first: date
    last: date
    # The newest title of them and its weekday, for his line: "Past Lives, on Tuesday".
    newest: str


def last_days(context, filters):
    """Return the LastDays with the same filters, or None when they hold nothing too."""
    today = context.today()
    first = today - timedelta(days=LAST_DAYS - 1)
    body = context.get("diary/", watched_from=first.isoformat(), watched_to=today.isoformat(), **filters)
    if not body.get("results"):
        return None
    newest = log_row(body["results"][0])
    when = f", on {date.fromisoformat(newest['date']):%A}" if newest.get("date") else ""
    return LastDays(body, first, today, f"{newest.get('title', 'one title')}{when}")


def hold_diary(context, answer, every, asked, ranked, fallback):
    """Keep a diary read's titles for the guide to hold, and say what was kept.

    ``every`` is each log's title and rating. A few they asked for ("top 10") are all
    there are to hold; a higher limit only says how many the model reads.
    """
    # A title logged twice is held once, with the stars of the log that came first.
    stars = {}
    for item_id, rating in every[:asked] if asked and asked < MOST_RANKED else every:
        stars.setdefault(item_id, rating / 2 if rating else None)
    answer["result"] = context.memory.remember(list(stars), stars=stars, ranked=ranked)
    source = context.memory.sources[answer["result"]]
    answer["titles"] = source.total
    if fallback:
        source.newest = fallback.newest
    if not source.cut:
        context.memory.how_many["log"].add(answer["count"])
    else:
        # Say what was kept, so the line doesn't count the whole diary.
        answer["count"] = source.total
        answer["kept"] = f"held {source.total} {'title' if source.total == 1 else 'titles'}: {source.cut}"
        answer["logs"] = answer["logs"][: source.total]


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
        media_type=read_type(args),
    )
    return compact(body)


@tool("my_lists", "Your lists", "Your lists, and lists you help edit, with their ids and sizes.")
def my_lists(context, args):
    """Read the person's media lists, and for the guide how many lists they have."""
    body = context.get("lists/")
    answer = {"lists": [list_row(custom_list, context.user) for custom_list in body.get("results", [])]}
    if context.memory:
        people = context.get("lists/", list_type="people")["results"]
        answer["how_many"] = CustomList.objects.filter(owner=context.user).count()
        answer["people_lists"] = [{"name": custom_list["name"], "people": custom_list["people_count"]} for custom_list in people]
        answer["note"] = "how_many is every list they made, as their profile counts them. A list of people can't be shown or changed here."
        context.memory.how_many["part"].update(row["titles"] for row in answer["lists"])
    return answer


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
    if locked_type():
        titles = [title for title in titles if title.get("type") == locked_type()]
    if context.memory:
        context.memory.tally([title.get("type") for title in titles])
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
    if locked_type():
        episodes = [episode for episode in episodes if episode.get("type") == locked_type()]
    return {"episodes": episodes}


@tool(
    "ask",
    "Ask which one",
    "Ask the person to pick when more than one title, episode or list could be what they mean. "
    "The app shows each option with its poster, and the one they tap comes back as this tool's "
    "result. Put your best guess first, and call it on its own.",
    {
        "question": string('A short question, like "Which Dune?"'),
        "options": {
            "type": "array",
            "minItems": 1,
            "maxItems": ASK_LIMIT,
            "description": "The ones that could fit, best guess first: a title, an episode as its "
            "show's or anime's id with its episode (and season, for TV), or a list by list_id.",
            "items": {
                "type": "object",
                "properties": {
                    "title": TITLE,
                    "season": SEASON,
                    "episode": integer("TV and anime: the episode number. TV needs season too.", minimum=0),
                    "list_id": LIST_ID,
                },
                "additionalProperties": False,
            },
        },
    },
    ["question", "options"],
    chat_only=True,
)
def ask(context, args):
    """Return the question and each option as the phone shows it, poster included."""
    question = read_text(args, "question", required=True)
    options = args.get("options")
    if not isinstance(options, list) or not options:
        raise ToolError("Give at least one option.")
    if len(options) > ASK_LIMIT:
        raise ToolError(f"Give at most {ASK_LIMIT} options.")
    return {"question": question, "options": [option_row(context, option) for option in options]}


def option_row(context, option):
    """Return one option with its name, year and picture."""
    if not isinstance(option, dict):
        raise ToolError("Each option is a title or a list_id.")
    if option.get("list_id") is not None:
        list_id = read_whole(option, "list_id", required=True, low=1)
        found = context.get(f"lists/{list_id}/")
        first = next(iter(found.get("items") or []), {})
        image = found.get("image_url") or (first.get("media") or {}).get("poster_url")
        return {"list_id": list_id, "title": found.get("name"), "titles": found.get("items_count"), "image": image}
    ref = show_ref(option)
    episode = read_whole(option, "episode")
    if ref["media_type"] == "anime" and episode is not None:
        # An anime's episodes are numbers on the anime, with no page of their own.
        detail = context.get(f"media/{ref['source']}/anime/{ref['media_id']}/")
        return {**brief(detail), "episode": episode, "image": detail.get("poster_url") or detail.get("image_url")}
    ref = title_ref(option)
    numbers = {"season_number": ref.get("season_number"), "episode_number": ref.get("episode_number")}
    detail = context.get(f"media/{ref['source']}/{ref['media_type']}/{ref['media_id']}/", **numbers)
    return {**brief(detail), "image": detail.get("poster_url") or detail.get("image_url")}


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
    single = ref["media_type"] in SINGLE_TYPES
    before = tracking_state(context, ref) if single else None
    was_hearted = hearted(context.user, ref)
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
        fields.setdefault("liked", was_hearted)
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
    row = log_row(entry)
    if row.get("log_id"):
        # As deleting the log in the app does.
        calls = [{"method": "DELETE", "path": f"diary/{row['log_id']}/"}]
        if before is not None:
            calls += put_back(context, ref, before, was_hearted)
        context.undo_with(f"Logged {logged_name(row)}", *calls)
    return {"done": done, **row}


def put_back(context, ref, before, was_hearted):
    """Return the calls that give a movie or album its state back once its log is gone.

    Deleting the log takes a title that was only planned out of the library, and leaves
    a watched one with the log's stars and heart.
    """
    if before.get("status") != STATUSES["completed"]:
        return [{"method": "PATCH", "path": tracking_path(ref), "data": {"status": before.get("status")}}]
    calls = []
    old = stars_value(before.get("rating"))
    if stars_value((tracking_state(context, ref) or {}).get("rating")) != old:
        calls.append({"method": "PATCH", "path": tracking_path(ref), "data": {"rating": None if old is None else str(old)}})
    if hearted(context.user, ref) != was_hearted:
        calls.append({"method": "POST" if was_hearted else "DELETE", "path": "me/liked-media/", "data": {"ref": ref}})
    return calls


def logged_name(row):
    """Return a log's title for a change's summary, with its season and episode."""
    name = row.get("title") or "a title"
    if row.get("episode") is not None:
        return f"{name} S{row.get('season')}E{row['episode']}"
    if row.get("season") is not None:
        return f"{name} season {row['season']}"
    return f"{name} ({row['year']})" if row.get("year") else name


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
    if locked_type():
        kind = DiaryEntry.objects.filter(pk=log_id, user=context.user).values_list("item__media_type", flat=True).first()
        if ("tv" if kind in ("season", "episode") else kind) != locked_type():
            raise ToolError(f"That isn't one of their {locked_type()} logs.")
    changes = {}
    if read_text(args, "date") is not None:
        changes["consumed_at"] = read_day(args, "date", context.user).isoformat()
    if (stars := read_stars(args)) is not None:
        changes["rating"] = str(stars) if stars else None
    for key, name in (("heart", "liked"), ("rewatch", "is_rewatch"), ("spoilers", "contains_spoilers")):
        if (value := read_flag(args, key)) is not None:
            changes[name] = value
    if "review" in args:
        changes["review"] = read_text(args, "review") or ""
    if (tags := read_tags(args)) is not None:
        changes["tags"] = tags
    if not changes:
        raise ToolError("Pass at least one thing to change.")
    before = context.get(f"diary/{log_id}/")
    entry = context.send("PATCH", f"diary/{log_id}/", changes)
    old = {
        "consumed_at": day_text(before.get("consumed_at")),
        "rating": None if (stars := stars_value(before.get("rating"))) is None else str(stars),
        "liked": bool(before.get("liked")),
        "is_rewatch": bool(before.get("is_rewatch")),
        "contains_spoilers": bool(before.get("contains_spoilers")),
        "review": before.get("review") or "",
        "tags": before.get("tags") or [],
    }
    title = log_row(entry).get("title") or "a log"
    context.undo_with(
        f"Edited the log of {title}",
        {"method": "PATCH", "path": f"diary/{log_id}/", "data": {key: old[key] for key in changes}},
    )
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
    show = {**ref, "media_type": "anime" if ref["media_type"] == "anime" else "tv"}
    before = tracking_state(context, show if ref["media_type"] == "season" else ref)
    was_hearted = hearted(context.user, ref)
    undo_calls = []
    state = {}
    if stars is not None:
        rating = str(stars) if stars else None
        old = stars_value((before or {}).get("rating"))
        old_rating = None if old is None else str(old)
        if ref["media_type"] in ("tv", "season", "anime"):
            data = {"rating": rating}
            if ref.get("season_number") is not None:
                data["season_number"] = ref["season_number"]
            body = context.send("POST", tracking_path(show, "actions/rate/"), data)
            undo_calls.append({"method": "POST", "path": tracking_path(show, "actions/rate/"), "data": {**data, "rating": old_rating}})
        else:
            body = context.send("PATCH", tracking_path(ref), {"rating": rating})
            undo_calls.append({"method": "PATCH", "path": tracking_path(ref), "data": {"rating": old_rating}})
        state = written(body)
    if heart is not None:
        context.send("POST" if heart else "DELETE", "me/liked-media/", {"ref": ref})
        undo_calls.append({"method": "POST" if was_hearted else "DELETE", "path": "me/liked-media/", "data": {"ref": ref}})
        state["hearted"] = heart
    summary = f"Rated {title_name(ref)}"
    if ref.get("season_number") is not None:
        context.no_undo(summary, "Stars on a season can also mark its episodes watched.")
    elif (before or {}).get("status") != STATUSES["completed"]:
        context.no_undo(summary, "Stars or a heart on a title you hadn't finished also mark it finished.")
    else:
        context.undo_with(summary, *undo_calls)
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
    before = tracking_state(context, ref)
    marked = own_saves_from(context, ref)
    if status == "completed":
        # A book's undated read is its complete endpoint with no date.
        rest = "complete/" if ref["media_type"] == "book" else "actions/consume/"
        body = context.send("POST", tracking_path(ref, rest), {})
    else:
        body = context.send("PATCH", tracking_path(ref), {"status": STATUSES[status]})
    state = written(body)
    now = state.get("status") or STATUSES[status]
    begun = saves.begun(context.user, find_item(ref), marked) if marked else None
    if begun:
        context.undo_with(f"Moved {title_name(ref)} to {now}", begun)
    else:
        status_undo(context, ref, before, now)
        if marked:
            context.undo.append(saves.moves(context.user, find_item(ref), marked))
    return {"done": "Saved.", **state}


def status_undo(context, ref, before, now):
    """Keep how to put a status move back, as the app's own controls would."""
    summary = f"Moved {title_name(ref)} to {now}"
    kind = ref["media_type"]
    old = (before or {}).get("status")
    back = {"method": "PATCH", "path": tracking_path(ref), "data": {"status": old}}
    if before is None and kind in ("tv", "anime"):
        remove = {"method": "POST", "path": tracking_path(ref, "actions/remove/"), "data": {"mutation_id": str(uuid.uuid4())}}
        context.undo_with(summary, remove)
    elif before is None and not (kind in COMPLETION_TYPES and now == STATUSES["completed"]):
        context.undo_with(summary, {"method": "DELETE", "path": tracking_path(ref)})
    elif old == now:
        context.undo_with(summary)
    elif kind not in COMPLETION_TYPES and old in OPEN_STATUSES and now in OPEN_STATUSES:
        context.undo_with(summary, back)
    elif kind in SINGLE_TYPES and old in OPEN_STATUSES:
        # Unmark it, as the app's eye does, then put it back where it was.
        context.undo_with(summary, {"method": "DELETE", "path": tracking_path(ref)}, back)
    elif {old, now} == {STATUSES["in_progress"], STATUSES["paused"]}:
        context.undo_with(summary, back)
    else:
        context.no_undo(summary, "Spine has no exact way back from this move.")


@tool(
    "update_progress",
    "Update progress",
    "Save how far you are into a title you're partway through. TV: season and episode you "
    "watched. Anime: episode. Books: pages or percent. Manga: chapter. Comics: issue, as "
    "chapter. Games: percent, hours or both. Movies and albums have no progress: log them. "
    "TV and anime episodes are ticked for today; for an earlier day, log it with the date.",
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
    day = read_day(args, "date", context.user)
    if marked := own_saves_from(context, ref):
        body = progress(context, ref, args, day)
        keep_own_saves(context, ref, marked)
        return {"done": "Saved.", **written(body)}
    before = tracking_state(context, ref)
    item = find_item(ref)
    rows = item is not None and progress_rows.supports(item)
    # A day's progress is taken back whole, so only its first save goes back alone.
    first_save = day == context.today() and not (rows and progress_rows.inspect(context.user, item, day))
    known = saves_of(context.user, item) if rows else set()
    body = progress(context, ref, args, day)
    saved = sorted(saves_of(context.user, item) - known) if rows else []
    ticked = bool(body.get("changed"))
    progress_undo(context, ref, args, (before, state_of(body)), saved, first_save=first_save, ticked=ticked)
    return {"done": "Saved.", **written(body)}


def own_saves_from(context, ref):
    """Return where a title's saves stand, when the green check is to add its own."""
    return saves.mark(context.user, find_item(ref)) if context.turn is not None else None


def keep_own_saves(context, ref, marked):
    """Keep how to take back just what the green check saved on a title."""
    summary = f"Saved progress on {title_name(ref)}"
    try:
        context.undo_with(summary, *saves.made(context.user, find_item(ref), marked))
    except saves.NoWayBackError as why:
        context.no_undo(summary, str(why))


def saves_of(user, item):
    """Return the ids of the person's progress saves on a title."""
    return set(ProgressChange.objects.filter(actor=user, item=item).values_list("pk", flat=True))


def progress_undo(context, ref, args, states, saved, *, first_save, ticked):
    """Keep how to take progress back: untick the episode, or take back the saves.

    states is the title's tracking before and after; saved, the save rows it made;
    ticked, whether a TV or anime tick recorded a viewing.
    """
    before, after = (state or {} for state in states)
    summary = f"Saved progress on {title_name(ref)}"
    newest = (after.get("latest_progress_change") or {}).get("id")
    if before.get("status") != STATUSES["in_progress"]:
        context.no_undo(summary, "Its progress also moved it to in progress.")
    elif ref["media_type"] in ("tv", "anime"):
        if read_flag(args, "catch_up"):
            context.no_undo(summary, "Catching up marked many episodes at once.")
        elif not ticked:
            # Watched already, the tick recorded nothing: an untick would take
            # their own viewing.
            context.undo_with(summary)
        else:
            numbers = {"episode_number": read_whole(args, "episode")}
            if ref["media_type"] == "tv":
                numbers["season_number"] = read_whole(args, "season")
            context.undo_with(summary, {"method": "POST", "path": tracking_path(ref, "actions/untick/"), "data": numbers})
    elif not saved:
        context.undo_with(summary)
    elif after.get("status") != STATUSES["in_progress"]:
        context.no_undo(summary, "That save also finished it.")
    elif first_save and newest in saved:
        # As deleting the day's progress in the app does, while these are all of it.
        context.undo_with(summary, {"method": "DELETE", "path": f"progress/{newest}/", "lone_save": saved})
    else:
        context.no_undo(summary, "Only today's first save on a title can be taken back on its own.")


def tv_progress(context, ref, args, day):
    """Tick a TV episode today, alone or with every episode before it."""
    numbers = {
        "season_number": read_whole(args, "season", required=True),
        "episode_number": read_whole(args, "episode", required=True),
    }
    if day != context.today():
        # A tick is always today's: Spine dates it, whatever day is sent.
        raise ToolError("TV episodes are ticked for today only. To record an earlier day, log the episode with its date.")
    action = "mark_up_to" if read_flag(args, "catch_up") else "tick"
    return context.send("POST", tracking_path(ref, f"actions/{action}/"), numbers)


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
    made = list_row(body, context.user)
    context.undo_with(f"Made the list {made['name']}", {"method": "DELETE", "path": f"lists/{made['list_id']}/"})
    return {"done": "Made the list.", **made}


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
    known = find_item(ref)
    already = known is not None and CustomListItem.objects.filter(custom_list_id=list_id, item=known).exists()
    body = context.send("POST", f"lists/{list_id}/items/", {"ref": ref})
    added = {"done": "It was already on the list." if already else "Added.", **brief(body.get("item") or {})}
    item = find_item(ref)
    if position is not None:
        added["position"], before = move_on_list(context, list_id, ref, position)
        if already:
            context.undo_with(f"Moved {item.shown_title} on a list", reorder(list_id, before))
    if not already:
        context.undo_with(
            f"Added {item.shown_title} to a list",
            {"method": "DELETE", "path": f"lists/{list_id}/items/{item.pk}/"},
        )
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
    ref = title_ref(args)
    item = find_item(ref)
    if item is None:
        raise ToolError("That title isn't on this list.")
    try:
        before = list_order(context, list_id)
        context.send("DELETE", f"lists/{list_id}/items/{item.pk}/")
    except api_calls.ApiError as error:
        if error.status_code == 404:
            raise ToolError("That list doesn't have this title. Check both with my_lists and get_list.") from error
        raise
    # Back on the list, then back in its place on a ranked one.
    calls = [{"method": "POST", "path": f"lists/{list_id}/items/", "data": {"ref": ref}}]
    context.undo_with(f"Took {item.shown_title} off a list", *calls, *([reorder(list_id, before)] if before else []))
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
    ref = title_ref(args)
    landed, before = move_on_list(context, list_id, ref, position)
    context.undo_with(f"Moved {find_item(ref).shown_title} on a list", reorder(list_id, before))
    return {"done": "Moved.", "position": landed}


@tool(
    "undo",
    "Undo a change",
    "Put back a change made with these tools, as if it hadn't happened: undoing a log deletes "
    "it. Pass the change_id from the change's result; leave it out to undo the latest one.",
    {"change_id": integer("The change_id a change's result gave.", minimum=1)},
    writes=True,
    destructive=True,
)
def undo(context, args):
    """Run a change's undo calls as the person, and mark it undone."""
    change_id = read_whole(args, "change_id", low=1)
    changes = Change.objects.select_for_update().filter(user=context.user, chat=context.chat, undone_at__isnull=True)
    change = changes.filter(pk=change_id).first() if change_id else changes.order_by("-pk").first()
    if change is None:
        raise ToolError("That change isn't one I can undo: it's undone already, or not from here." if change_id else "There's nothing to undo.")
    why = change.cant_undo
    if not why and any(call.get("lone_save") and not stands_alone(context.user, call["lone_save"]) for call in change.undo):
        why = "There's a newer save that day."
    step = saves.newest_step()
    try:
        for call in () if why else change.undo:
            if "path" in call:
                context.send(call["method"], call["path"], call.get("data"))
            else:
                saves.take_back(context, call, step)
    except ProgressRowConflict:
        why = "There's something newer on it."
    if why:
        raise ToolError(f"{change.summary} can't be undone here: {why} It can be changed in the app.")
    change.undone_at = timezone.now()
    change.save(update_fields=["undone_at"])
    return {"done": f"Undone: {change.summary}."}


def stands_alone(user, ids):
    """Return whether a day's progress still holds only these saves.

    Taking back a day's progress takes back every save that day, not just these.
    """
    changes = list(ProgressChange.objects.filter(pk__in=ids, actor=user).select_related("item"))
    if not changes or len(changes) != len(ids):
        return False
    day = activity_rows.saved_day(changes[0], user_calendar.calendar_tz(user))
    plan = progress_rows.inspect(user, changes[0].item, day)
    return plan is not None and sorted(save.pk for save in plan.on_day) == sorted(ids)

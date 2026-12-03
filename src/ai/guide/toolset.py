"""The tools the guide's model sees: the app's own, a faster search, the endings.

Reads keep what they found (a Memory), so the model says which result to hold instead of
retyping ids, and the server fills the view from the database. Three tools end a turn:
``answer`` (what he should hold, and the facts for his line), ``suggest`` (what to
watch) and ``ask`` (which one did they mean). A change ends it too, but it's the engine
that sees to that: it runs the writes as a dry run and waits for the green check.
"""

from dataclasses import dataclass, field

from django.apps import apps

from ai import tools
from ai.guide import fame, replies
from ai.tools import (
    TITLE,
    TYPES,
    ToolError,
    brief,
    choice,
    integer,
    string,
    title_id,
)
from api.serializers.common import find_item
from api.services import media as media_service
from api.services import stats_scope, stats_v2
from app import exposure, user_calendar
from app.models import DiaryEntry, Item, ItemFilterFacet, MediaTypes
from app.providers import services as provider_services
from lists import trending
from lists.models import CustomList

# How long an all-kinds search waits for the first answers before showing what it has.
SEARCH_FIRST_WAIT = 0.9
# The titles a suggestion offers, and how many candidates it weighs.
SUGGEST_MIN = 3
SUGGEST_MAX = 6
# The newest releases come first: older ones only when they ask for classics.
RECENT_YEARS = 4
# Statuses that say a title isn't news to them any more.
KNOWN_STATUSES = ("Completed", "Dropped", "In progress", "Paused")
HOLDS = ("nothing", "title", "titles", "wall", "list")


@dataclass
class Source:
    """Titles a read found, in order, which `answer` can hold as a grid."""

    ids: list
    total: int
    stars: dict = field(default_factory=dict)


@dataclass
class Finish:
    """How a turn ends: what he holds, the facts for his line, and his replies."""

    kind: str
    view: dict | None = None
    held_ids: list = field(default_factory=list)
    facts: str = ""
    replies: list = field(default_factory=list)
    # A question waits for their pick: the options as the model asked them.
    options: list = field(default_factory=list)
    stars: dict = field(default_factory=dict)


class Memory:
    """What one turn's reads found, so views come from the database, not retyping."""

    def __init__(self, scene, *, offered=(), said=""):
        """Start empty for one turn; ``offered`` are the titles already suggested."""
        self.scene = scene
        self.sources = {}
        # Search results as the app's search sends them, by the id the tools use.
        self.rows = {}
        # How well known each found title is, and which is plainly the one (fame.py).
        self.signals = {}
        self.said = said
        self.offered = set(offered)
        self.finish = None

    def alternatives(self, calls):
        """Return how many titles share the name of the one a change picks for them.

        Only a title called ``clear`` counts: it was chosen for them, so the card offers
        "a different one". A title they named by year or maker, or the only one of its
        name, has none.
        """
        for call in calls:
            signal = self.signals.get(call["args"].get("title"))
            if signal is not None and signal.clear and signal.same > 1:
                return signal.same - 1
        return 0

    def remember(self, ids, total, *, stars=None):
        """Keep the titles a read found; return the handle ``answer`` names them by."""
        shows = {}
        for item in self.scene.items_in_order(ids):
            show = whole(item)
            shows.setdefault(item.pk, show.pk)
        ordered = list(dict.fromkeys(shows[pk] for pk in ids if pk in shows))
        own = {}
        for pk, rating in (stars or {}).items():
            own.setdefault(shows.get(pk, pk), rating)
        handle = f"r{len(self.sources) + 1}"
        self.sources[handle] = Source(ordered, total if total is not None else len(ordered), own)
        return handle

    def source(self, handle):
        """Return the list a handle names, or the newest one when none is named."""
        if not self.sources:
            raise ToolError("Read their library, diary or counts first: there's nothing to hold yet.")
        if not handle:
            return list(self.sources.values())[-1]
        if handle not in self.sources:
            raise ToolError(f"There's no result {handle}. Use one of: {', '.join(self.sources)}.")
        return self.sources[handle]


def whole(item):
    """Return the title a season or an episode belongs to; any other title as it is."""
    if item.media_type not in (MediaTypes.SEASON.value, MediaTypes.EPISODE.value):
        return item
    show = Item.objects.filter(source=item.source, media_id=item.media_id, media_type=MediaTypes.TV.value).first()
    return show or item


# Reading.


def search(context, args):
    """Search one kind of title, or every kind, and keep each row for the views.

    The title that is plainly the one they named is marked ``clear``: the code decides
    it from how well known each title of that name is (fame.py), not the model.
    """
    query = tools.read_text(args, "query", required=True)
    media_type = tools.read_type(args)
    results, not_searched, votes = search_titles(context, query, media_type)
    results = results[: tools.SEARCH_LIMIT]
    memory = context.memory
    for row in results:
        memory.rows[title_id(row.get("ref") or {})] = row
    complete = not [kind for kind in not_searched or () if kind in fame.MUST_ANSWER]
    memory.signals.update(fame.assess(query, results, votes, complete=complete))
    rows = []
    for row in results:
        found = brief(row)
        if memory.signals[found["id"]].clear:
            found["clear"] = True
        rows.append(found)
    found = {"results": rows}
    if not_searched:
        found["not_searched"] = not_searched
    return found


def search_titles(context, query, media_type):
    """Search one kind, or every kind they have on, answering with what is in by then.

    A slow provider doesn't hold the answer: a kind that hasn't answered in time is left
    out, and says so. Returns the rows, the kinds not searched, and the providers'
    rating counts for what was found.
    """
    enabled = set(context.user.get_enabled_media_types())
    if media_type and media_type not in enabled:
        raise ToolError(f"{media_type} is turned off in their settings.")
    media_types = [media_type] if media_type else [kind for kind in exposure.primary_media_types() if kind in enabled]
    steps = media_service.search_all_media_steps(
        media_types=media_types,
        query=query,
        first_wait=SEARCH_FIRST_WAIT,
        request=context.request,
        user=context.user,
    )
    try:
        first = next(steps)
    except provider_services.SearchSuperseded:
        return [], None, {}
    finally:
        steps.close()
    results = media_service.with_made_by(first["results"], wait_for_names=False)
    votes = media_service.candidate_votes(media_types=first["completed_media_types"], query=query)
    return results, first["pending_media_types"] + first["unavailable_media_types"], votes


def count(context, args):
    """Count the titles they finished in a stretch, as Stats does, to hold them."""
    media_type = tools.read_type(args)
    start = tools.read_date(args, "from", context.user)
    end = tools.read_date(args, "to", context.user)
    params = {"media_type": media_type}
    if start is None and end is None:
        params.update(start_date="all", end_date="all")
    else:
        params.update(
            start_date=(start or user_calendar.today(context.user).replace(month=1, day=1)).isoformat(),
            end_date=(end or user_calendar.today(context.user)).isoformat(),
        )
    scope = stats_scope.build_scope(context.user, context.user, params, request=context.request)
    rows = {row["media_type"]: row for row in stats_v2.media_type_rows(scope)}
    ids = wall_ids(scope)
    handle = context.memory.remember(ids, total=len(ids))
    shown = {media_type: rows.get(media_type, {"titles": 0, "logs": 0})} if media_type else rows
    return {
        "result": handle,
        "titles": sum(row["titles"] for row in shown.values()),
        "logs": sum(row["logs"] for row in shown.values()),
        "by_kind": {kind: row["titles"] for kind, row in shown.items() if row["titles"]},
        "from": start.isoformat() if start else None,
        "to": end.isoformat() if end else None,
    }


def wall_ids(scope):
    """Return the ids of a scope's titles, the ones logged most recently first."""
    ids = list(scope.titles.values_list("id", flat=True))
    latest = {}
    for item_id, day in scope.entries.annotate(day=scope.log_day()).values_list("item_id", "day"):
        latest[item_id] = max(day, latest.get(item_id, day))
    return sorted(ids, key=lambda pk: (latest.get(pk) is None, -(latest[pk].toordinal() if pk in latest else 0), pk))


# Ending a turn.


def answer(context, args):
    """Say what he holds: a title, a grid from a read, the wall, a list, or nothing."""
    memory = context.memory
    scene = memory.scene
    hold = tools.read_choice(args, "hold", HOLDS, required=True)
    facts = tools.read_text(args, "facts") or ""
    heading = tools.read_text(args, "heading")
    finish = Finish(kind=hold, facts=facts, replies=read_replies(args))
    if hold == "title":
        item = held_item(context, tools.read_text(args, "title", required=True))
        finish.view = scene.title_view(item) if item is not None else scene.row_view(memory.rows[title_id_of(args)])
    elif hold in ("titles", "wall"):
        source = memory.source(tools.read_text(args, "result"))
        finish.view = scene.titles_view(source.ids, total=source.total, heading=heading, dense=hold == "wall", stars=source.stars)
        finish.held_ids = source.ids
        finish.stars = source.stars
    elif hold == "list":
        list_id = tools.read_whole(args, "list_id", required=True, low=1)
        custom_list = CustomList.objects.filter(pk=list_id, owner=context.user).first()
        if custom_list is None:
            raise ToolError("That isn't one of their lists. Use my_lists.")
        finish.view = scene.list_view(custom_list)
    memory.finish = finish
    return {"done": "Shown. Your turn is over: write nothing more."}


def title_id_of(args):
    """Return the id of the title `answer` names, in the form the tools use."""
    return "/".join(tools.parse_title(tools.read_text(args, "title", required=True)))


def held_item(context, title):
    """Return the stored Item for a title id, or None when only this search has it."""
    source, media_type, media_id = tools.parse_title(title)
    item = find_item({"source": source, "media_type": media_type, "media_id": media_id, "season_number": None, "episode_number": None})
    if item is None and f"{source}/{media_type}/{media_id}" not in context.memory.rows:
        raise ToolError("Search for that title first.")
    return item


def read_replies(args):
    """Return the replies he offers with an answer: up to three, each one checked."""
    texts = replies.clean(args.get("replies"), media_type=tools.locked_type())
    return replies.as_replies(texts)


def ask(context, args):
    """Ask which one they meant: posters for titles, words for episodes and lists.

    Words keep the title's card in view when every option is about the same title.
    """
    question = tools.read_text(args, "question", required=True)
    options = args.get("options")
    if not isinstance(options, list) or not 2 <= len(options) <= tools.ASK_LIMIT:
        raise ToolError(f"Give between 2 and {tools.ASK_LIMIT} options.")
    memory = context.memory
    scene = memory.scene
    if any(not isinstance(option, dict) for option in options):
        raise ToolError("Each option is a title or a list_id.")
    if all(option.get("title") and not {"list_id", "season", "episode"} & option.keys() for option in options):
        options = fame.arrange(options, memory.rows, memory.signals, memory.said)
    rows = [option_summary(context, option) for option in options]
    finish = Finish(kind="ask", facts=question, options=options)
    if all(row["kind"] == "title" for row in rows):
        finish.view = scene.choice_view([row["media"] for row in rows])
    else:
        finish.replies = [{"text": row["label"], "pick": index} for index, row in enumerate(rows)]
        finish.view = shared_card(context, options)
    memory.finish = finish
    return {"done": "Shown. Your turn is over: wait for their pick."}


def shared_card(context, options):
    """Return the card of the one title every option is about, or None."""
    if any(option.get("list_id") is not None or option.get("title") is None for option in options):
        return None
    refs = {tuple(tools.show_ref(option).values()) for option in options}
    if len(refs) != 1:
        return None
    ref = tools.show_ref(options[0])
    item = find_item({**ref, "season_number": None, "episode_number": None})
    if item is not None:
        return context.memory.scene.title_view(item)
    row = context.memory.rows.get(f"{ref['source']}/{ref['media_type']}/{ref['media_id']}")
    return context.memory.scene.row_view(row) if row is not None else None


def option_summary(context, option):
    """Return what an option of a question looks like: a title's summary, or words."""
    if option.get("list_id") is not None:
        list_id = tools.read_whole(option, "list_id", required=True, low=1)
        custom_list = CustomList.objects.filter(pk=list_id, owner=context.user).first()
        if custom_list is None:
            raise ToolError("That isn't one of their lists. Use my_lists.")
        return {"kind": "list", "label": custom_list.name}
    ref = tools.show_ref(option)
    episode = tools.read_whole(option, "episode")
    season = tools.read_whole(option, "season")
    if episode is not None:
        code = f"S{season} E{episode}" if season is not None else f"episode {episode}"
        return {"kind": "episode", "label": code}
    key = f"{ref['source']}/{ref['media_type']}/{ref['media_id']}"
    summary = context.memory.rows.get(key)
    if summary is None:
        item = find_item({**ref, "season_number": None, "episode_number": None})
        if item is not None:
            summary = context.memory.scene.summaries([item])[item.pk]
        else:
            summary = context.get(f"media/{ref['source']}/{ref['media_type']}/{ref['media_id']}/")
    return {"kind": "title", "media": summary, "label": summary.get("title") or ""}


# Suggesting.

GENRES = {
    "comedy": ("Comedy",),
    "horror": ("Horror",),
    "romance": ("Romance",),
    "thriller": ("Thriller", "Mystery", "Crime"),
    "action": ("Action", "Action & Adventure"),
    "sci-fi": ("Science Fiction", "Sci-Fi & Fantasy"),
    "fantasy": ("Fantasy", "Sci-Fi & Fantasy"),
    "animation": ("Animation",),
    "documentary": ("Documentary",),
    "drama": ("Drama",),
    "crime": ("Crime",),
    "family": ("Family",),
    "war": ("War", "War & Politics"),
    "western": ("Western",),
    "history": ("History",),
    "music": ("Music",),
}


def suggest(context, args):
    """Offer three to six titles to start: their planning first, then what's big."""
    memory = context.memory
    scene = memory.scene
    media_type = tools.read_type(args)
    to = tools.read_choice(args, "to", TO_KINDS)
    genre = (tools.read_text(args, "genre") or "").lower()
    max_minutes = tools.read_whole(args, "max_minutes", low=1)
    classic = bool(tools.read_flag(args, "classic"))
    if genre and genre not in GENRES:
        raise ToolError(f"genre must be one of: {', '.join(GENRES)}.")
    exclude = {pk for pk in args.get("exclude") or [] if isinstance(pk, int)}
    picks = candidates(
        context.user,
        media_type=media_type,
        kinds=TO_KINDS.get(to),
        genres=GENRES.get(genre),
        max_minutes=max_minutes,
        classic=classic,
        skip=memory.offered | exclude,
    )
    if len(picks) < SUGGEST_MIN:
        raise ToolError("Nothing new fits that. Tell them so in a few words, and offer to loosen it.")
    items = [item for item, _ in picks]
    summaries = scene.summaries(items)
    memory.finish = Finish(
        kind="suggest",
        view=scene.suggest_view([(summaries[item.pk], why) for item, why in picks]),
        held_ids=[item.pk for item in items],
        facts=args.get("facts") or "",
        replies=read_replies(args),
    )
    return {"done": "Shown. Your turn is over."}


def candidates(user, *, media_type, kinds, genres, max_minutes, classic, skip):
    """Return up to SUGGEST_MAX (Item, why): new to them, newest first, theirs first.

    ``media_type`` is the one kind asked for, ``kinds`` the kinds a verb stands for
    ("watch"); with neither, every kind they have on.
    """
    today = user_calendar.today(user)
    zone = user_calendar.calendar_tz(user)
    floor = today.year - RECENT_YEARS
    enabled = user.get_enabled_media_types()
    kinds = [media_type] if media_type else [kind for kind in kinds or SUGGESTED_TYPES if kind in enabled]
    known = known_keys(user)
    own = planned(user, kinds)
    lists, _ = trending.newest_lists()
    world = [item for kind in (["all"] if not media_type else []) + kinds for item in lists.get(kind, ()) if item.media_type in kinds]
    fits = in_genres([item for item, _ in own] + world, genres) if genres else None
    picks, taken = [], set(skip)

    def consider(item, why):
        key = (item.source, item.media_type, item.media_id)
        if item.pk in taken or key in known or (fits is not None and item.pk not in fits):
            return
        if not classic and (item.release_year or 0) < floor:
            return
        if max_minutes and item.runtime_minutes and item.runtime_minutes > max_minutes:
            return
        picks.append((item, why))
        taken.add(item.pk)

    for item, added in own:
        consider(item, planning_why(added, today, zone))
    for item in world:
        consider(item, "big this week")
    return picks[:SUGGEST_MAX]


SUGGESTED_TYPES = ("movie", "tv", "anime", "game", "book", "manga", "comic", "music")
# The kinds each thing a person does with a title stands for.
TO_KINDS = {
    "watch": ("movie", "tv", "anime"),
    "read": ("book", "manga", "comic"),
    "play": ("game",),
    "listen": ("music",),
}


def planned(user, kinds):
    """Return (Item, when added) for what's on their planning, newest release first."""
    rows = []
    for kind in kinds:
        model = apps.get_model("app", kind)
        rows += [(media.item, media.created_at) for media in model.objects.filter(user=user, status="Planning").select_related("item")]
    return sorted(rows, key=lambda row: (-(row[0].release_year or 0), row[1]))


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


def in_genres(items, genres):
    """Return the ids of these titles that are filed under one of the genres."""
    return set(
        ItemFilterFacet.objects.filter(
            item__in=items,
            facet_type=ItemFilterFacet.FacetType.GENRE,
            value__in=genres,
        ).values_list("item_id", flat=True),
    )


def planning_why(added, today, zone):
    """Say how long a title has waited on their planning, in a few lowercase words."""
    days = (today - added.astimezone(zone).date()).days
    if days <= 3:
        return "you just added this one"
    if days <= 10:
        return "on your planning since last week"
    if days <= 60:
        return "on your planning for a while"
    return f"on your planning since {added.astimezone(zone):%B}".lower()


# The registry: the app's tools the guide keeps, with its own for the rest.

KEPT = (
    "get_title",
    "my_library",
    "my_diary",
    "my_stats",
    "my_lists",
    "get_list",
    "upcoming_episodes",
    "log",
    "edit_log",
    "rate",
    "set_status",
    "update_progress",
    "create_list",
    "add_to_list",
    "remove_from_list",
    "move_in_list",
    "undo",
)


def make(name, title, description, params, required, function, **kwargs):
    """Return a guide-only tool."""
    return tools.Tool(
        name=name,
        title=title,
        description=description,
        params=params,
        required=tuple(required),
        read_only=True,
        destructive=False,
        function=function,
        chat_only=True,
        **kwargs,
    )


REPLIES = {
    "type": "array",
    "maxItems": replies.MAX_REPLIES,
    "items": {"type": "string"},
    "description": "Up to three short things they would really say next, in their own words and about what "
    'is on screen: "log it again", "more like heat", "just the short ones", "which did i love most", '
    '"what about shows". One to four lowercase words, each something you can do. Never a menu item '
    '("my lists", "add to a list", "last year", "newer") and never filler like thanks. '
    "Leave out when none fit.",
}

GUIDE_ONLY = [
    make(
        "search",
        "Search titles",
        "Find movies, shows, anime, manga, games, books, comics or albums by name. Returns up to 10 matches, "
        "each with the id the other tools take, plus your status and stars when you've tracked one. A match "
        "marked clear is plainly the title they named: use it without asking.",
        {
            "query": string("What to look for: a title, maybe with its year or who made it."),
            "type": choice(TYPES, "Only this kind of title. Leave out to search every kind."),
        },
        ["query"],
        search,
    ),
    make(
        "count",
        "Count titles",
        "How many titles they finished in a stretch of time, as Stats counts them, with the titles kept to hold as "
        "the wall. Leave both days out for all time; leave only `to` out for through today.",
        {
            "type": choice(TYPES, "Only this kind. Leave out for every kind."),
            "from": string('First day, like "2026-01-01".'),
            "to": string("Last day. Leave out for today."),
        },
        [],
        count,
    ),
    make(
        "answer",
        "Answer",
        "End the turn by saying what he holds in his hands, and the plain facts for his line. hold: title (one title, "
        "from search or get_title: pass title), titles (a grid of what an earlier read found: pass result, its "
        "handle, and a heading that names it), wall (the same, for a how-many answer), list (one of their lists: "
        "pass list_id), nothing (words only). Never type posters, stars or numbers: he fills them in.",
        {
            "hold": choice(HOLDS, "What he holds."),
            "title": TITLE,
            "result": string('A read\'s "result" handle, like "r1". Leave out for the latest.'),
            "list_id": integer("The list's id from my_lists.", minimum=1),
            "heading": string('What the full page is called, like "Planning" or "Films in 2026".'),
            "facts": string("The plain facts his line is made from: what they asked and what the data says, in your words."),
            "replies": REPLIES,
        },
        ["hold", "facts"],
        answer,
    ),
    make(
        "suggest",
        "Suggest",
        "End the turn with three to six titles worth starting, each with why, made from their planning and what's big "
        "now: never anything they've seen, dropped or started, nothing already offered, newest first. Use it for "
        "any what should I watch, read, play or listen to.",
        {
            "type": choice(TYPES, "Only this kind. Leave out for every kind."),
            "to": choice(tuple(TO_KINDS), "What they want to do: watch, read, play or listen. Leave out if they don't say."),
            "genre": choice(tuple(GENRES), "Only this genre, when they ask for a mood that is one."),
            "max_minutes": integer("Only titles at most this long, when they say short.", minimum=1),
            "classic": {"type": "boolean", "description": "true only when they ask for classics or older things."},
            "exclude": {"type": "array", "items": {"type": "integer"}, "description": "Skip these."},
            "facts": string("What they asked for, in your words, for his line."),
            "replies": REPLIES,
        },
        [],
        suggest,
    ),
    make(
        "ask",
        "Ask which one",
        "End the turn by asking which one they meant when more than one title, episode or list could be it. Titles "
        "show as posters to tap; episodes and lists as words they tap. Two to six options, and call it on its "
        "own. The app orders titles by how likely each is and leaves out ones nobody has heard of.",
        {
            "question": string('A short question, like "Which Dune?"'),
            "options": {
                "type": "array",
                "minItems": 2,
                "maxItems": tools.ASK_LIMIT,
                "description": "The ones that could fit, best guess first: a title, an episode as its show's or anime's "
                "id with its episode (and season, for TV), or a list by list_id.",
                "items": {
                    "type": "object",
                    "properties": {
                        "title": TITLE,
                        "season": tools.SEASON,
                        "episode": integer("TV and anime: the episode number. TV needs season too.", minimum=0),
                        "list_id": tools.LIST_ID,
                    },
                    "additionalProperties": False,
                },
            },
        },
        ["question", "options"],
        ask,
    ),
]

# The tools that end a turn by themselves.
ASK = "ask"
ENDING = ("answer", "suggest", ASK)
REGISTRY = {name: tools.TOOLS[name] for name in KEPT} | {tool.name: tool for tool in GUIDE_ONLY}
# Tools that save nothing before the green check: the changes.
CHANGES = frozenset(name for name in KEPT if not tools.TOOLS[name].read_only)


def definitions():
    """Return the tools as the chat API describes them, the same each time to cache."""
    return [
        {
            "type": "function",
            "function": {
                "name": tool.name,
                "description": tool.description,
                "parameters": tool.definition()["inputSchema"],
            },
        }
        for tool in REGISTRY.values()
    ]


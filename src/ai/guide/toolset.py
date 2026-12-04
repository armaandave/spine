"""The tools the guide's model sees: the app's own, a faster search, the endings.

Reads keep what they found (a Memory), so the model says which result to hold instead of
retyping ids, and the server fills the view from the database. Three tools end a turn:
``answer`` (what he should hold, and the facts for his line), ``suggest`` (what to
watch) and ``ask`` (which one did they mean). A change ends it too, but it's the engine
that sees to that: it runs the writes as a dry run and waits for the green check.
"""

import re
from collections import defaultdict
from dataclasses import dataclass, field, replace
from datetime import date
from time import monotonic, sleep

from ai import tools
from ai.guide import (
    counts,
    discover,
    fame,
    notes,
    picks,
    proposals,
    replies,
    their_lists,
    typed,
    verbs,
    voice,
    why,
)
from ai.guide.scene import shows_of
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
from app.models import DiaryEntry, Item
from app.providers import services as provider_services

# The longest an all-kinds search waits for the kinds that decide which title is meant
# (fame.MUST_ANSWER), then shows what it has. Most answer within a second and a half.
SEARCH_FIRST_WAIT = 1.7
# Films and shows get this much longer when they are the ones still out: a list without
# them is wrong for most titles, where another kind being late is not.
SEARCH_THEN_WAIT = 1.5
SEARCH_THEN_WAIT_FOR = ("movie", "tv")
# A kind that failed outright is asked once more after this long, when it was the one
# searched: nothing else is waiting on it. A failure that took longer than SEARCH_RETRY_
# WITHIN seconds was a timeout, and asking again would only wait again.
SEARCH_RETRY_AFTER = 0.4
SEARCH_RETRY_WITHIN = 3.0
HOLDS = ("nothing", "title", "titles", "wall", "list")
# The kinds whose providers say what a title is called where it was made.
WITH_ORIGINALS = ("movie", "tv")


@dataclass
class Source:
    """Titles a read found, in order, which `answer` can hold as a grid."""

    ids: list
    total: int
    stars: dict = field(default_factory=dict)
    # What a count knows about its stretch (counts.Counted), or None for any other read.
    counted: object = None
    # What keeping the best (or worst) of a ranked read left out, for the heading.
    cut: str = ""
    # Set when the days asked about were empty and these are the last seven: the newest.
    newest: str = ""


@dataclass
class Finish:
    """How a turn ends: what he holds, the facts for his line, and his replies."""

    kind: str
    view: dict | None = None
    held_ids: list = field(default_factory=list)
    facts: str = ""
    replies: list = field(default_factory=list)
    # A question waits for their pick: the options as they were shown.
    options: list = field(default_factory=list)
    stars: dict = field(default_factory=dict)
    counted: object = None
    # They're just talking to him: no read answers it, and his voice does.
    talk: bool = False
    # What they say is sad, low or grieving: the replies under his words are gentle.
    gentle: bool = False
    # What they say may mean they think of dying or of hurting themselves.
    trouble: bool = False
    # What he says when his own words can't be written, instead of the kind's.
    stand_in: str = ""
    # A suggestion for a feeling: what they want, as he would say it ("a good cry").
    feeling: str = ""
    # They asked what he thinks of the title he holds: his take is the answer.
    opinion: bool = False
    # The name they typed, when no title he offers for it is called that.
    unfound: str = ""
    # How many titles of a suggestion were shown before, when all that is new was shown.
    repeats: int = 0
    # What is true of each title of a suggestion, in plain words, for its lines.
    title_facts: list | None = None
    # The number his line has to say, and of what: (9, "lists"). A wall has its own.
    count: tuple = (None, "")


class Memory:
    """What one turn's reads found, so views come from the database, not retyping."""

    def __init__(self, scene, *, offered=(), said="", weeks=(), picked=None):
        """Start empty for one turn; ``offered`` are the titles already suggested.

        ``weeks`` are the days of this week and the last: a read of exactly one of them
        that finds nothing gives the last seven days instead. ``picked`` is the kind
        they chose for this message, which says more than its verb.
        """
        self.scene = scene
        self.weeks = weeks
        self.sources = {}
        # Search results as the app's search sends them, by the id the tools use.
        self.rows = {}
        # What was searched for, and the names that found titles have where they were
        # made, when the app shows them by another.
        self.queries = []
        self.originals = {}
        # How well known each found title is, and which is plainly the one (fame.py).
        self.signals = {}
        self.said = said
        self.picked = picked
        # The name in a message that is one plain title and nothing more.
        self.plain = ""
        # What `answer` takes to hold what the last read found, or None for nothing.
        self.found = None
        # The titles suggested, the latest first, and the same as a set.
        self.shown = list(dict.fromkeys(offered))
        self.offered = set(self.shown)
        self.finish = None
        # The provider pages being fetched for a set, which a dry run waits for.
        self.pages = []
        # The numbers the reads counted: of every title ("title"), each kind and logs
        # ("log"), and those of a month, a year or a list ("part").
        self.how_many = defaultdict(set)

    def tally(self, kinds):
        """Keep how many titles a read found, in all and of each kind."""
        self.how_many["title"].add(len(kinds))
        for kind in TYPES:
            self.how_many[kind].add(kinds.count(kind))

    def settle_pages(self):
        """Wait for the pages fetched for a set, so the dry run reads them cached."""
        picks.settle(self.pages)
        self.pages = []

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

    def remember(self, ids, *, stars=None, counted=None, ranked=""):
        """Keep the titles a read found; return the handle ``answer`` names them by.

        Seasons and episodes are their show, held once. A read ranked by stars
        (``ranked``: best, worst or favorites) keeps only what that means, at most
        MOST_RANKED titles, and remembers what it left out.
        """
        shows = shows_of(ids)
        ordered = list(dict.fromkeys(shows[pk] for pk in ids if pk in shows))
        own = {}
        for pk, rating in (stars or {}).items():
            own.setdefault(shows.get(pk, pk), rating)
        cut = ""
        if ranked:
            ordered, cut = ranked_cut(ordered, own, ranked)
        handle = f"r{len(self.sources) + 1}"
        self.sources[handle] = Source(ordered, len(ordered), own, counted, cut)
        self.tally(list(Item.objects.filter(pk__in=ordered).values_list("media_type", flat=True)))
        self.found = {"hold": "wall" if counted else "titles", "result": handle} if ordered else None
        return handle

    def name_of(self, key):
        """Return a searched or stored title's name, as the app writes it."""
        row = self.rows.get(key)
        if row is not None:
            return notes.title_of(row)
        source, kind, media_id = tools.parse_title(key)
        item = find_item({"source": source, "media_type": kind, "media_id": media_id, "season_number": None, "episode_number": None})
        return item.shown_title if item is not None else "it"

    def names_of(self, key):
        """Return what a title is called: in the app, and where it was made."""
        return [self.name_of(key), *filter(None, [self.originals.get(key)])]

    def typed_for(self, key):
        """Return the Name they typed for this title (typed.py), or None."""
        makers = tools.brief(self.rows[key]).get("by", "") if key in self.rows else ""
        return typed.name_of(self.said, self.names_of(key), makers)

    def not_theirs(self, key):
        """Return the name they typed that this title isn't, and the ones that are it.

        "Death weekend" isn't Death Becomes Her: the film called that is, when a search
        found one. None for a title that is theirs, under its name, a part of it or a
        nickname, and for one of a set or a series, whose titles can be called anything.
        """
        name, signal = self.typed_for(key), self.signals.get(key)
        if name is None or not name.lacking or name.is_entry or (signal is not None and signal.whole_set):
            return None
        called = [other for other in self.rows if typed.is_called(name.words, self.names_of(other)) and not self.refuse_kind(other)]
        if called or (name.is_another and not typed.is_whole(self.said, self.names_of(key))):
            return name.words, called
        return None

    def told_as(self, key):
        """Return a title's name for his voice, and the other name they called it by."""
        original = self.originals.get(key)
        return f'{self.name_of(key)} (they call it "{original}")' if original and typed.is_whole(self.said, [original]) else self.name_of(key)

    def limit(self, name):
        """Return the kinds their verb leaves for a title by this name, None for any.

        In a message that is one plain title the verb is about it, whatever they call it
        ("watched lotr").
        """
        if self.picked:
            return None
        return verbs.limit(self.said, name) or verbs.limit(self.said, self.plain)

    def refuse_kind(self, key):
        """Return why a title can't be the one their verb is about, or None."""
        name, kind = self.name_of(key), tools.parse_title(key)[1]
        limit = self.limit(name)
        return limit.refuses(name, kind) if limit is not None and kind not in limit.kinds else None

    def id_named(self, name):
        """Return the id of the one title a search found by this name, or None."""
        wanted = fame.name_of({"title": name})
        found = [key for key, row in self.rows.items() if fame.name_of(row) == wanted]
        found = [key for key in found if self.signals[key].clear] or found
        return found[0] if len(found) == 1 else None

    def title_named(self):
        """Return the id of the one searched title their words name, or None.

        A word of the name they typed is no title of its own: "death weekend" isn't
        Weekend.
        """
        said = f" {typed.plain(self.said)} "
        named = {}
        for key in self.rows:
            names = [name for name in map(typed.plain, self.names_of(key)) if name and f" {name} " in said]
            if names and not ((name := self.typed_for(key)) and name.is_another):
                named[key] = max(map(len, names))
        longest = [key for key, size in named.items() if size == max(named.values(), default=0)]
        if len(longest) > 1:
            longest = [key for key in longest if (signal := self.signals.get(key)) is not None and signal.clear]
        return longest[0] if len(longest) == 1 else None

    def source(self, handle):
        """Return the list a handle names, or the newest one when none is named."""
        if not self.sources:
            raise ToolError("Read their library, diary or counts first: there's nothing to hold yet.")
        if not handle:
            return list(self.sources.values())[-1]
        if handle not in self.sources:
            raise ToolError(f"There's no result {handle}. Use one of: {', '.join(self.sources)}.")
        return self.sources[handle]


# Best means 4 stars and up and worst 2 and under; neither shows more than the most, and
# a person who never rated that high (or low) gets their highest (lowest) few.
BEST_STARS = 4
WORST_STARS = 2
MOST_RANKED = tools.MOST_RANKED
FEW_RANKED = 10


def ranked_cut(ids, stars, ranked):
    """Return the titles a ranked read keeps, and the words that say what they are.

    ``ids`` come in order: most stars first for best and favorites, fewest first for
    worst. "Best" is four stars and up, "worst" two and under, "favorites" all they
    hearted; more than MOST_RANKED of them are cut to the top (bottom) ones.
    """
    rated = [pk for pk in ids if stars.get(pk) not in (None, "")]
    if ranked == "favorites":
        kept, words = ids, ""
    elif ranked == "worst":
        kept, words = [pk for pk in rated if float(stars[pk]) <= WORST_STARS], f"{WORST_STARS} stars and under"
    else:
        kept, words = [pk for pk in rated if float(stars[pk]) >= BEST_STARS], f"{BEST_STARS} stars and up"
    if len(kept) > MOST_RANKED:
        return kept[:MOST_RANKED], f"{'bottom' if ranked == 'worst' else 'top'} {MOST_RANKED}"
    if not kept and ranked in ("best", "worst"):
        return rated[:FEW_RANKED], f"your {'lowest' if ranked == 'worst' else 'highest'} rated"
    return kept, words


# The words of a cut that add nothing to its number, or to its "highest".
SMALL_IN_CUT = frozenset(("and", "up", "under", "your", "rated"))


def with_cut(heading, cut):
    """Return a heading with what a ranked read kept, unless it says that itself.

    The model is told the cut and often writes it too, in its own words: "Best films, 4
    stars and up", "Your 4 star and up films this year".
    """
    if not heading:
        return cut.capitalize()
    said, kept = (set(re.findall(r"\d+|[a-z]+", text.lower().replace("stars", "star"))) for text in (heading, cut))
    return heading if kept - SMALL_IN_CUT <= said else f"{heading}, {cut}"


# Reading.


def search(context, args):
    """Search one kind of title, or every kind, and keep each row for the views.

    The title that is plainly the one they named is marked ``clear``: the code decides
    it from how well known each title of that name is (fame.py), not the model.
    """
    query = tools.read_text(args, "query", required=True)
    media_type = tools.read_type(args)
    whole_set = args.get("whole_set") is True
    memory = context.memory
    memory.queries.append(query)
    limit = memory.limit(query)
    if limit is not None and media_type not in limit.kinds:
        media_type = limit.kinds[0] if len(limit.kinds) == 1 else None
    # A set's makers are not looked up: the lookups would queue ahead of its pages.
    results, not_searched, votes = search_titles(context, query, media_type, kinds=limit and limit.kinds, names=not whole_set)
    results = results[: tools.SEARCH_LIMIT]
    if whole_set:
        # The model is about to write a change for each: their pages come in meanwhile.
        memory.pages += picks.warm_rows(results, votes)
    for row in results:
        memory.rows[title_id(row.get("ref") or {})] = row
    originals = media_service.candidate_originals(media_types=WITH_ORIGINALS, query=query)
    memory.originals |= {"/".join(key): name for key, name in originals.items()}
    complete = not [kind for kind in not_searched or () if kind in fame.MUST_ANSWER]
    all_of_them = whole_set or fame.names_them_all(query, memory.said)
    memory.signals.update(fame.assess(query, results, votes, complete=complete, whole_set=all_of_them, originals=memory.originals))
    rows = []
    today = user_calendar.today(context.user)
    # A set is what is out; one title of its own can be logged a little early.
    out_by = today if all_of_them else today + proposals.EARLY
    for row in results:
        found = brief(row)
        if memory.signals[found["id"]].clear:
            found["clear"] = True
        original = memory.originals.get(found["id"])
        if original and typed.is_called(typed.plain(query), [original]):
            found["also_called"] = original
        if not_out_yet(row, out_by):
            found["unreleased"] = True
        rows.append(found)
    found = {"results": rows}
    if not_searched:
        found["not_searched"] = not_searched
    if limit is not None:
        found["only"] = limit.searched()
    return found


def not_out_yet(row, by):
    """Return the day a title comes out when that is after the day ``by``, else None."""
    try:
        day = date.fromisoformat(str(row.get("release_date") or "")[:10])
    except ValueError:
        return None
    return day if day > by else None


def search_titles(context, query, media_type, *, kinds=None, names=True):
    """Search one kind, or every kind they have on, answering with what is in by then.

    A slow provider doesn't hold the answer: a kind that hasn't answered in time is left
    out, and says so. ``kinds`` are the ones to search when not every kind will do.
    Returns the rows, the kinds not searched, and the providers' rating counts for what
    was found. With ``names`` each row also gets who made it, when that is known or can
    be looked up.
    """
    enabled = set(context.user.get_enabled_media_types())
    if media_type and media_type not in enabled:
        raise ToolError(f"{media_type} is turned off in their settings.")
    media_types = [media_type] if media_type else [kind for kind in exposure.primary_media_types() if kind in enabled and kind in (kinds or enabled)]
    if not media_types:
        raise ToolError(f"{', '.join(kinds)}: all of them are turned off in their settings.")
    started = monotonic()
    first = first_list(context, query, media_types)
    failed = first is not None and media_type in first["unavailable_media_types"]
    if failed and monotonic() - started < SEARCH_RETRY_WITHIN:
        sleep(SEARCH_RETRY_AFTER)
        first = first_list(context, query, media_types)
    if first is None:
        return [], None, {}
    results = media_service.with_made_by(first["results"], wait_for_names=False) if names else first["results"]
    votes = media_service.candidate_votes(media_types=first["completed_media_types"], query=query)
    return results, first["pending_media_types"] + first["unavailable_media_types"], votes


def first_list(context, query, media_types):
    """Return the first ranked list a search of these kinds gives, None if replaced."""
    steps = media_service.search_all_media_steps(
        media_types=media_types,
        query=query,
        first_wait=SEARCH_FIRST_WAIT,
        first_wait_for=fame.MUST_ANSWER,
        then_wait_for=SEARCH_THEN_WAIT_FOR,
        then_wait=SEARCH_THEN_WAIT,
        request=context.request,
        user=context.user,
    )
    try:
        return next(steps)
    except provider_services.SearchSuperseded:
        return None
    finally:
        steps.close()


# Where a count with only a last day begins: before anything anybody logged.
EARLIEST = date(1900, 1, 1)


def count(context, args):
    """Count the titles they finished in a stretch, as Stats does, to hold them."""
    media_type = tools.read_type(args)
    start = tools.read_date(args, "from", context.user)
    end = tools.read_date(args, "to", context.user)
    today = user_calendar.today(context.user)
    first, last = (None, None) if start is None and end is None else sorted((start or EARLIEST, end or today))
    params = {
        "media_type": media_type,
        "start_date": first.isoformat() if first else "all",
        "end_date": last.isoformat() if last else "all",
    }
    scope = stats_scope.build_scope(context.user, context.user, params, request=context.request)
    rows = {row["media_type"]: row for row in stats_v2.media_type_rows(scope)}
    ids = wall_ids(scope)
    counted = counts.read(scope, len(ids), first, last, today)
    handle = context.memory.remember(ids, counted=counted)
    shown = {media_type: rows.get(media_type, {"titles": 0, "logs": 0})} if media_type else rows
    found = {
        "result": handle,
        "titles": sum(row["titles"] for row in shown.values()),
        "logs": sum(row["logs"] for row in shown.values()),
        "by_kind": {kind: row["titles"] for kind, row in shown.items() if row["titles"]},
        "from": start.isoformat() if start else None,
        "to": end.isoformat() if end else None,
    }
    if counted.by_month:
        found["by_month"] = counted.by_month
    if counted.by_year:
        found["by_year"] = counted.by_year
    context.memory.how_many["log"].add(found["logs"])
    context.memory.how_many["part"].update(counted.by_month.values(), counted.by_year.values())
    return found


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
    talk = args.get("talk") is True and hold == "nothing"
    opinion = args.get("opinion") is True and hold == "title"
    facts = tools.read_text(args, "facts", required=not (talk or opinion)) or ""
    heading = tools.read_text(args, "heading")
    # Under small talk the replies are the app's, never the model's.
    finish = Finish(kind=hold, facts=facts, replies=[] if talk else read_replies(args), talk=talk, opinion=opinion)
    finish.gentle = talk and args.get("gentle") is True
    finish.trouble = talk and args.get("trouble") is True
    if hold == "title":
        item = held_item(context, tools.read_text(args, "title", required=True))
        if why := memory.refuse_kind(title_id_of(args)):
            raise ToolError(why)
        finish.view = scene.title_view(item) if item is not None else scene.row_view(memory.rows[title_id_of(args)])
    elif hold in ("titles", "wall"):
        source = memory.source(tools.read_text(args, "result"))
        if source.cut:
            heading = with_cut(heading, source.cut)
        if source.newest:
            finish.facts = f"{finish.facts} the days they asked about were empty: say so, then name the newest here, {source.newest}.".strip()
        finish.view = scene.titles_view(source.ids, total=source.total, heading=heading, dense=hold == "wall", stars=source.stars)
        finish.stand_in = voice.grid_stand_in(finish.view)
        finish.held_ids = source.ids
        finish.stars = source.stars
        finish.counted = source.counted
    elif hold == "list":
        list_id = tools.read_whole(args, "list_id", required=True, low=1)
        custom_list = their_lists.changeable(context.user).filter(pk=list_id).first()
        if custom_list is None:
            raise ToolError("That isn't one of their lists. Use my_lists.")
        finish.view = scene.list_view(custom_list)
        finish.replies = read_replies(args, cant=their_lists.cant_do(custom_list))
    memory.finish = finish
    return {"done": "Shown. Your turn is over: write nothing more."}


def all_lists(scene, found):
    """Return the Finish that says how many lists they have, with the biggest held.

    ``found`` is what my_lists read. The others are replies, named as they named them.
    """
    rows, number = sorted(found["lists"], key=lambda row: -row["titles"]), found["how_many"]
    biggest = their_lists.changeable(scene.user).filter(pk=rows[0]["list_id"]).first() if rows and rows[0]["titles"] else None
    return Finish(
        kind="list" if biggest else "nothing",
        view=scene.list_view(biggest) if biggest else None,
        facts=their_lists.told_of_all(rows, found["people_lists"], number),
        replies=replies.as_replies(replies.clean([row["name"] for row in rows[1:]])),
        count=(number, "list" if number == 1 else "lists") if number else (None, ""),
    )


def title_card(scene, memory, key):
    """Return the card of a title: its stored page, or the search's own row, or None."""
    source, media_type, media_id = tools.parse_title(key)
    item = find_item({"source": source, "media_type": media_type, "media_id": media_id, "season_number": None, "episode_number": None})
    if item is not None:
        return scene.title_view(item)
    return scene.row_view(memory.rows[key]) if key in memory.rows else None


def titles_card(scene, memory, keys):
    """Return the card of one title, or a grid of several, stored or only searched."""
    cards = [card for key in keys if (card := title_card(scene, memory, key)) is not None]
    if len(cards) < 2:
        return next(iter(cards), None)
    return {"kind": "titles", "titles": [card["title"] for card in cards], "total": len(cards), "dense": False, "heading": None}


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


def read_replies(args, *, cant=None):
    """Return the replies he offers with an answer: up to three, each one checked."""
    texts = replies.clean(args.get("replies"), media_type=tools.locked_type(), cant=cant)
    return replies.as_replies(texts)


def ask(context, args):
    """Ask which one they meant: posters for titles, words for episodes and lists.

    Words keep the title's card in view when every option is about the same title.
    """
    question = tools.read_text(args, "question", required=True)
    options = args.get("options")
    if isinstance(options, list) and len(options) == 1:
        options = [*options, *nearest(context.memory, options[0])]
    if not isinstance(options, list) or not 2 <= len(options) <= tools.ASK_LIMIT:
        raise ToolError(
            f"Give between 2 and {tools.ASK_LIMIT} options. To ask which episode of a show, "
            "make each option the show's title with a season and an episode, the next one first.",
        )
    memory = context.memory
    scene = memory.scene
    if any(not isinstance(option, dict) for option in options):
        raise ToolError("Each option is a title or a list_id.")
    if any("list_id" in option for option in options) and not all("list_id" in option for option in options):
        raise ToolError("To ask which list, every option is a list_id: the title goes in the change, not here.")
    options, unfound = that_fit(memory, options), ""
    if all(option.get("title") and not {"list_id", "season", "episode"} & option.keys() for option in options):
        refuse_needless(memory, options)
        refuse_a_set(memory, options)
        unfound = none_called_that(memory, options)
        options = fame.arrange(options, memory.rows, memory.signals, memory.said)
        rows = [option_summary(context, option) for option in options]
    elif "list_id" in options[0]:
        options, rows = list_options(context, options)
    else:
        # Words to tap sit three in a row: the likeliest ones; they can say any other.
        options = options[: replies.MAX_REPLIES]
        rows = [option_summary(context, option) for option in options]
    finish = Finish(kind="ask", facts=question, options=options, unfound=unfound)
    if rows and all(row["kind"] == "title" for row in rows):
        finish.view = scene.choice_view([row["media"] for row in rows])
    else:
        finish.replies = [{"text": row["label"], "pick": index} for index, row in enumerate(rows)]
        # The title the question is about stays in his hands: an episode's show, or the
        # title they are adding when the question is which list.
        finish.view = shared_card(context, options) or held_title(memory)
    memory.finish = finish
    return {"done": "Shown. Your turn is over: wait for their pick."}


def nearest(memory, option):
    """Return the titles to ask about beside this one: the found ones nearest its name.

    Nothing is called what they typed, so it is a choice, and never of one thing.
    """
    title = option.get("title") if isinstance(option, dict) and not {"season", "episode"} & option.keys() else None
    name = memory.typed_for(title) if title else None
    if name is None:
        return []
    lacking = {key: len(typed.missing(name.words, memory.names_of(key))) for key in memory.rows if key != title and not memory.refuse_kind(key)}
    return [{"title": key} for key in sorted(lacking, key=lacking.get) if lacking[key] < len(name.words.split())][: fame.CHOICES - 1]


def none_called_that(memory, options):
    """Return the name they typed if it is none of these titles', or "" if it is one's.

    A question that leaves out the title called that is refused: it is the one.
    """
    wrong = [memory.not_theirs(option["title"]) for option in options]
    if not all(wrong):
        return ""
    name, called = wrong[0]
    if called:
        raise ToolError(CALLED_THAT.format(called=" or ".join(called), typed=name))
    return name


def that_fit(memory, options):
    """Return the options of a kind their verb can be about: a game is never watched."""
    refused = {number: why for number, option in enumerate(options) if option.get("title") and (why := memory.refuse_kind(option["title"]))}
    if refused and len(options) - len(refused) < 2:
        raise ToolError(next(iter(refused.values())))
    return [option for number, option in enumerate(options) if number not in refused]


CALLED_THAT = '{called} is called exactly "{typed}", as they typed it, and is the one they mean, however little known: use it.'
# Words that name a list: "to my comfort movies list", "on the horror list".
LIST_NAMED = re.compile(r"\b(?:to|on|in|into|onto)\s+(?:my|the|a)\s+(?P<name>[\w'\u2019&-]+(?:\s+[\w'\u2019&-]+){0,4}?)\s+list\b", re.IGNORECASE)
NEW_LIST = "new list"
A_SET_ASKED = (
    "They named a whole set: a question takes one pick, so never ask them to tap several. Call the change "
    "once for every title that is plainly in the set, all in one round, each with what they said (the "
    "stars, the day). Leave out any that isn't out yet."
)


def refuse_a_set(memory, options):
    """Refuse a question about which of several titles when they named all of them."""
    signals = [memory.signals.get(option["title"]) for option in options]
    if all(signal is not None and signal.whole_set for signal in signals):
        raise ToolError(A_SET_ASKED)


def named_list(said):
    """Return the list their words put a title on ("comfort movies"), or "" for none."""
    found = LIST_NAMED.search(said or "")
    return " ".join(found.group("name").split()) if found else ""


def list_options(context, options):
    """Return the lists to tap, each name whole, and a new one if theirs isn't there.

    Each name is a chip, and a name too long for one is left out: a cut name reads as
    another list, and they can say it. When their words name a list they don't have
    ("my comfort movies list") the last chip makes it: the pick is that name.
    """
    rows = [option_summary(context, option) for option in options]
    named = named_list(context.memory.said)
    owned = {fame.normalize_search_text(name) for name in their_lists.changeable(context.user).values_list("name", flat=True)}
    new = [{"new_list": named.title()}] if named and fame.normalize_search_text(named) not in owned else []
    room = replies.MAX_TOTAL - (len(NEW_LIST) if new else 0)
    kept, used = [], 0
    for option, row in zip(options, rows, strict=True):
        fits = len(row["label"]) <= replies.MAX_LENGTH and used + len(row["label"]) <= room
        if fits and len(kept) < replies.MAX_REPLIES - len(new):
            kept.append((option, row))
            used += len(row["label"])
    kept += [(option, {"kind": "new_list", "label": NEW_LIST}) for option in new]
    return [option for option, _ in kept], [row for _, row in kept]


def held_title(memory):
    """Return the card of the title their words name when a search found it, or None."""
    key = memory.title_named()
    return title_card(memory.scene, memory, key) if key else None


def refuse_needless(memory, options):
    """Refuse a question about one name whose search already marked the winner clear.

    The code decided who the winner is, so the model may not ask as though it hadn't.
    Their own words still win: "the other one", or a year or maker pointing elsewhere.
    """
    keys = [option.get("title") for option in options]
    rows = [memory.rows.get(key) for key in keys]
    clear = [key for key in keys if key in memory.signals and memory.signals[key].clear]
    if not clear or None in rows or fame.OTHER.search(memory.said or ""):
        return
    if len({fame.name_of(row) for row in rows}) != 1:
        return
    if any(fame.points_at(row, memory.said or "") for key, row in zip(keys, rows, strict=True) if key not in clear):
        return
    message = f"{clear[0]} is marked clear: it's the one they named. Use it, don't ask."
    raise ToolError(message)


def refuse_guess(memory, title):
    """Return why a change to this title is a guess, or None when it isn't one.

    A title that shares its exact name with another well known or tracked one, and
    that the search didn't mark clear, is chosen by them: with a question. Their own
    words still win: all of them, a year, a kind or a maker pointing at it, or "the
    other one".
    """
    signal, row = memory.signals.get(title), memory.rows.get(title)
    if signal is None or row is None or signal.clear or signal.whole_set or signal.same < 2:
        return None
    said = memory.said or ""
    if fame.OTHER.search(said) or fame.points_at(row, said):
        return None
    name = fame.name_of(row)
    for key, other in memory.rows.items():
        rival = memory.signals[key]
        if key != title and fame.name_of(other) == name and (rival.fame >= fame.KNOWN or rival.tracked):
            return GUESSED.format(title=title)
    return None


def refuse_episode_guess(said, call_args):
    """Return why an episode they didn't name is a guess, or None when it isn't one.

    An episode is clear when their words give its number, or say it is the next one.
    """
    if call_args.get("episode") in (None, "") or NAMES_AN_EPISODE.search(said or ""):
        return None
    return NO_EPISODE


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
        custom_list = their_lists.changeable(context.user).filter(pk=list_id).first()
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
    """Offer three to six titles worth starting, picked as a friend would tonight."""
    memory = context.memory
    scene = memory.scene
    media_type = tools.read_type(args)
    to = tools.read_choice(args, "to", verbs.TO_KINDS)
    genre = (tools.read_text(args, "genre") or "").lower()
    if genre and genre not in GENRES:
        raise ToolError(f"genre must be one of: {', '.join(GENRES)}.")
    only = tools.read_choice(args, "only", picks.SOURCES)
    mood = tools.read_choice(args, "mood", tuple(discover.MOODS))
    occasion = tools.read_text(args, "occasion") or ""
    first_year, last_year = (tools.read_whole(args, key, low=1800) for key in ("from_year", "to_year"))
    like = liked_title(context, args)
    # A genre, a feeling or what just came out is to watch, unless they say otherwise.
    wanting = to or ("watch" if genre or mood or args.get("new") else None)
    kinds = [media_type] if media_type else list(picks.SUGGESTED_TYPES)
    if wanting and not media_type:
        kinds = verbs.kinds_said(memory.said, verbs.TO_KINDS[wanting])
    chosen = picks.choose(
        context.user,
        context.request,
        kinds=kinds,
        genres=GENRES.get(genre) or (discover.MOODS[mood].names if mood else None),
        avoid=discover.MOODS[mood].avoid if mood and not genre else (),
        genre=genre or None,
        mood=mood,
        new=bool(tools.read_flag(args, "new")),
        max_minutes=tools.read_whole(args, "max_minutes", low=1),
        classic=bool(tools.read_flag(args, "classic")),
        years=(first_year, last_year) if first_year is not None or last_year is not None else None,
        skip={pk for pk in args.get("exclude") or [] if isinstance(pk, int)},
        offered=memory.shown,
        only=only,
        like=like,
        leading=picks.LEADING.get(wanting, ()),
        said=memory.said,
        occasion=occasion,
    )
    if len(chosen) < picks.SUGGEST_MIN:
        if only:
            raise ToolError("There is none of that to offer. Tell them so in a few words.")
        raise ToolError("The providers gave nothing back just now. Tell them so in a few words, and offer to try again.")
    items = [pick.item for pick in chosen]
    summaries = scene.summaries(items)
    for pick in chosen:
        # What each title is about, where its page is at hand: his words can lean on it.
        if overview := picks.synopsis_of(picks.detail(pick.item)):
            summaries[pick.item.pk]["overview"] = overview
    memory.finish = Finish(
        kind="suggest",
        view=scene.suggest_view([(summaries[pick.item.pk], pick.reasons[0]) for pick in chosen]),
        held_ids=[item.pk for item in items],
        facts=args.get("facts") or "",
        replies=read_replies(args),
        feeling=discover.MOODS[mood].wish if mood else "",
        repeats=len([item for item in items if item.pk in memory.offered]),
        title_facts=why.facts_of(context.user, chosen),
    )
    return {"done": "Shown. Your turn is over."}


def liked_title(context, args):
    """Return (Item, their stars) for the title they want more like, or None."""
    title = tools.read_text(args, "like")
    if not title:
        return None
    item = held_item(context, title)
    if item is None:
        raise ToolError("Search for that title first, then use its id.")
    log = DiaryEntry.objects.filter(user=context.user, item=item, rating__isnull=False).order_by("-consumed_at").first()
    return item, log.rating if log else None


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
    'is on screen: "log it again", "more like heat", "shorter ones", "what about shows". One to four '
    "lowercase words, each something you can do, each 16 characters or fewer and all three together 34 or "
    'fewer: they sit in one row on a phone, so send two when three are too wide. Name a long title as a '
    'person would ("like it") or leave it out. Their voice, to you, never yours to them: "talk to me", '
    'never "want to talk" or "want me to pick". Never a menu item ("my lists", "add to a list", "last year", '
    '"newer", "show my stats"), never a pointer to nothing ("more like this") and never filler like thanks. '
    "Each leads somewhere from your answer. Leave out when none fit.",
}

GUIDE_ONLY = [
    make(
        "search",
        "Search titles",
        "Find movies, shows, anime, manga, games, books, comics or albums by name. Returns up to 10 matches, "
        "each with the id the other tools take, plus your status and stars when you've tracked one. A match "
        "marked clear is plainly the title they named: use it without asking. A kind listed in not_searched "
        "didn't answer in time: when the title could be of it, search again with that type.",
        {
            "query": string(
                "The title's name as they said it, and nothing else: a year or a maker in it finds nothing. "
                'For "the new avatar" or "the latest dune", the name alone: avatar, dune.',
            ),
            "type": choice(TYPES, "Only this kind of title. Leave out to search every kind."),
            "whole_set": {
                "type": "boolean",
                "description": 'true when they named a whole set ("all the dune movies", "both", "the trilogy"): the '
                "titles are made ready while you write the changes, so they come quicker.",
            },
        },
        ["query"],
        search,
    ),
    make(
        "count",
        "Count titles",
        "How many titles they finished in a stretch of time, as Stats counts them, with the titles kept to hold as "
        "the wall, and how many titles each month (by_month) or, for a longer stretch, each year (by_year) had. "
        "Leave both days out for all time; leave only `to` out for through today.",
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
        "handle, and a heading that names it: their library, planning or diary is always titles), wall (the same, for a "
        "how-many answer), list (only a list they made: pass its list_id from my_lists), nothing (words only: small talk "
        "or what can't be done here). "
        "Never type posters, stars or numbers: he fills them in.",
        {
            "hold": choice(HOLDS, "What he holds."),
            "title": TITLE,
            "result": string('A read\'s "result" handle, like "r1". Leave out for the latest.'),
            "list_id": integer("The list's id from my_lists.", minimum=1),
            "heading": string('What the full page is called, like "Planning" or "Films in 2026".'),
            "facts": string(
                "The plain facts his line is made from: what they asked and what the data says, in your words. "
                "Leave out only when talk or opinion is true.",
            ),
            "talk": {
                "type": "boolean",
                "description": "true when they're just talking to him: hi, thanks, goodnight, a joke, an insult, a question "
                "about him, a feeling. Hold nothing and leave facts and replies out: his voice answers, as him, and "
                "the app shows its own replies.",
            },
            "gentle": {
                "type": "boolean",
                "description": "true with talk when they are sad, low, lonely or grieving: the app then shows gentle replies.",
            },
            "trouble": {
                "type": "boolean",
                "description": "true with talk when they may be thinking of dying, of not being here, or of hurting themselves.",
            },
            "opinion": {
                "type": "boolean",
                "description": "true only when they ask what HE thinks of the title he holds, or whether it's good or worth "
                "it (what did you think, do you like it, is it worth it): his own take is the answer, from him and not "
                "from their data. Never for what they gave it or whether they liked it (did I like it, what did I "
                "give it): that is about them. Hold the title, leave facts out, and read nothing but the search.",
            },
            "replies": REPLIES,
        },
        ["hold"],
        answer,
    ),
    make(
        "suggest",
        "Suggest",
        "End the turn with three to six titles worth starting, each with a reason of its own, picked for tonight: "
        "one from their planning, one like something they loved lately, one everyone is on, only what is out and "
        "can be watched now, never anything they've seen, dropped or started, nothing already offered. Newer "
        "titles come first, and the years widen by themselves before it comes back short: it is never empty, so "
        "never tell them nothing fits or ask whether to look wider. Use it for any what should I watch, read, play "
        "or listen to, whatever they add to it: a genre or a feeling, a length, a kind, company, what just came out. "
        'For "like heat" pass like with its id from search.',
        {
            "type": choice(TYPES, "Only this kind. Leave out for every kind."),
            "to": choice(tuple(verbs.TO_KINDS), "What they want to do: watch, read, play or listen. Leave out if they don't say."),
            "genre": choice(tuple(GENRES), "Only this genre, when they ask for one: scary is horror, funny is comedy."),
            "mood": choice(
                tuple(discover.MOODS),
                "A feeling they want to have: sad for a good cry or something heartbreaking, feel_good, family for "
                "with their mom, kids or the family, mind_bending.",
            ),
            "occasion": string(
                "What they want it for, or how it should feel, in their words, when they say: cooking, the plane, a "
                "road trip, a rainy day, with my mom, a weekend. The titles that suit exactly that are found for it "
                "and come before anything big this week. Leave out for a bare ask and for what just came out.",
            ),
            "new": {"type": "boolean", "description": "true when they ask for what just came out, new releases or the latest."},
            "max_minutes": integer(
                "Only titles taking at most this many minutes, when they say short or give a length: a film's run (short is about 100), a game's time to beat (a weekend is about 960, an evening about 240), a book's reading time at 1.5 minutes a page (a short book is about 300), an album's length (a quick one is about 40).",
                minimum=1,
            ),
            "classic": {"type": "boolean", "description": "true only when they ask for classics or older things."},
            "from_year": integer("Only titles from this year on, when they name a period: the 90s is 1990 to 1999.", minimum=1800),
            "to_year": integer("Only titles up to this year, when they name a period.", minimum=1800),
            "only": choice(
                picks.SOURCES,
                "Leave out for the usual mix: one from their planning (shelf), one like something they loved lately "
                "(loved), one everyone is on (world). Name one only when they ask for just that: world is also the "
                "answer to what everyone is watching, reading or playing worldwide this week, or what is trending.",
            ),
            "like": TITLE,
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
        "show as posters to tap; episodes and lists as words they tap, three at the most (the likeliest, "
        "best first). Call it on its own. The app orders titles by how likely each is and leaves out ones "
        "nobody has heard of. Never ask about a title the search marked clear.",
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
NAMES_AN_EPISODE = re.compile(
    r"\d|\b(?:next|previous|finale|premiere|pilot|first|second|third|fourth|fifth|another|again|more|rest"
    r"|season|finished|finish|caught up|catch up|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b"
    r"|\blast (?:episode|one)\b",
    re.IGNORECASE,
)
NO_EPISODE = (
    "Not run: they didn't say which episode. Call ask with that show's episodes, the next "
    "one first: each option is the show's title with a season and an episode."
)
GUESSED = (
    "Not run: {title} shares its name with another title they might mean, and none "
    "is marked clear. Call ask with the ones that fit, the one they're in the middle "
    "of first."
)
# A title can be added to the list a create_list of the same round makes, as "new".
ADD_TO_LIST = replace(
    tools.TOOLS["add_to_list"],
    params={
        **tools.TOOLS["add_to_list"].params,
        "list_id": {
            "description": "The list's id from my_lists, or \"new\" for the list a create_list in this same round makes.",
            "anyOf": [{"type": "integer", "minimum": 1}, {"type": "string", "enum": [proposals.NEW_LIST]}],
        },
    },
)
REGISTRY = {name: tools.TOOLS[name] for name in KEPT} | {tool.name: tool for tool in GUIDE_ONLY} | {"add_to_list": ADD_TO_LIST}


# What the guide's model is told beyond a shared tool's own description.
ALSO_TOLD = {"rate": " To change the stars or heart of a log they made, use edit_log instead."}


def definitions():
    """Return the tools as the chat API describes them, the same each time to cache."""
    return [
        {
            "type": "function",
            "function": {
                "name": tool.name,
                "description": tool.description + ALSO_TOLD.get(tool.name, ""),
                "parameters": tool.definition()["inputSchema"],
            },
        }
        for tool in REGISTRY.values()
    ]


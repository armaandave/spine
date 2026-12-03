"""A change he proposes: run in a transaction that is rolled back, saved by the check.

The dry run is the real tool running as the person, so what the card shows is what the
write will do: the TV cascades, stars that also finish a title, the Activity
calculation's words. The calls are kept on the turn; the green check runs them again,
all in one transaction, so a change either saves whole or not at all.
"""

import logging
from dataclasses import dataclass, field
from time import sleep, time

from django.db import transaction
from django.utils import timezone

from ai import tools
from ai.guide import days, failures, presets, was
from ai.guide.scene import bar_number, plain
from ai.models import Change, Turn
from api.serializers.common import find_item
from app import mixins, user_calendar
from app.models import DiaryEntry, Item, MediaTypes
from lists.models import CustomList, CustomListItem

logger = logging.getLogger(__name__)

# The tools that change something; the rest only read.
WRITES = frozenset(name for name, tool in tools.TOOLS.items() if not tool.read_only)
LIST_TOOLS = ("create_list", "add_to_list", "remove_from_list", "move_in_list")
# What a call says for the list a create_list in the same run makes: it has no id yet.
NEW_LIST = "new"
MAX_POSTS = 3
NOTHING_WAITING = failures.SETTLED


class NothingWaitingError(Exception):
    """The green check came for a turn with no change waiting; ``turn`` stands as is."""

    def __init__(self, turn):
        """Keep the turn the check came for."""
        self.turn = turn
        super().__init__(NOTHING_WAITING)


@dataclass
class Outcome:
    """What one call did: its result, why it failed if it did, and what it kept."""

    call: dict
    result: object
    failed: bool
    summary: str = ""
    states: tuple = ()
    undoable: bool = True
    # What the call found there before it ran (was.Was), for his line while it waits.
    was: object = None

    @property
    def tool(self):
        """The tool that ran."""
        return self.call["tool"]

    @property
    def args(self):
        """The arguments it ran with."""
        return self.call["args"]


@dataclass
class Dry:
    """A dry run's answer: each call's outcome, and the view if none failed."""

    outcomes: list = field(default_factory=list)
    view: dict | None = None
    held_ids: list = field(default_factory=list)

    @property
    def failed(self):
        """The outcome that failed, or None when every call worked."""
        return next((outcome for outcome in self.outcomes if outcome.failed), None)


def read_args(tool, args, user, named):
    """Return a change's arguments as the tools write them, or raise ToolError.

    A day is a date, a list its number, and a title its id: one given by its name
    ("heat") is the one ``named`` finds. What the model left empty is left out.
    """
    if args is None:
        raise tools.ToolError(NOT_AN_OBJECT)
    about = tools.TOOLS[tool]
    read = {key: value for key, value in args.items() if key in about.params and value is not None}
    if tools.read_text(read, "date"):
        read["date"] = tools.read_date(read, "date", user).isoformat()
    if isinstance(read.get("list_id"), str):
        # A model sometimes types "new", or a number, in quotes of its own.
        list_id = read["list_id"].strip(" \"'")
        read["list_id"] = int(list_id) if list_id.isdecimal() else list_id
    if "title" in about.required:
        title = tools.read_text(read, "title", required=True)
        read["title"] = named(title) or "/".join(tools.parse_title(title))
    for key in ("season", "episode", "log_id", "change_id"):
        if key in read:
            read[key] = tools.read_whole(read, key)
    return {key: value for key, value in read.items() if value is not None}


NOT_AN_OBJECT = "The arguments weren't a valid JSON object."
# What a log changes, and so what an edit of one needs at least one of.
LOG_FIELDS = ("stars", "heart", "review", "tags", "spoilers")
# The kinds a log can be a second time on another day.
RELOGGED = tools.SINGLE_TYPES | tools.COMPLETION_TYPES


def settle_day(tool, args, said, user, today):
    """Return the change their words support best: an edit of a day's log, or a new one.

    A day in their words decides it. A log of that title on that day is the one to
    change; with none on it, they most likely watched it that day, and it is a new log.
    The model may guess either way, and the other reading is offered as a reply.
    """
    day = days.pointed(said, today)
    if day is None or tool not in ("log", "edit_log"):
        return tool, args
    try:
        if tool == "edit_log":
            entry = DiaryEntry.objects.filter(pk=tools.read_whole(args, "log_id", low=1), user=user).select_related("item").first()
            item = entry.item if entry is not None else None
        else:
            item = find_item(tools.title_ref(args))
    except tools.ToolError:
        return tool, args
    if item is None or item.media_type not in RELOGGED:
        return tool, args
    # The days they logged it, as the person's own calendar days.
    with timezone.override(user_calendar.calendar_tz(user)):
        logged = {tools.day_text(moment): pk for pk, moment in DiaryEntry.objects.filter(user=user, item=item).values_list("pk", "consumed_at")}
    changes = {key: args[key] for key in LOG_FIELDS if key in args}
    if tool == "edit_log" and not tools.read_text(args, "date") and day.isoformat() not in logged and not days.NAMES_A_LOG.search(said):
        title = tools.title_id({"source": item.source, "media_type": item.media_type, "media_id": item.media_id})
        return "log", {"title": title, "date": day.isoformat(), "rewatch": True, **changes}
    if tool == "log" and day.isoformat() in logged and changes and not days.ANOTHER_TIME.search(said):
        return "edit_log", {"log_id": logged[day.isoformat()], **changes}
    return tool, args


def normalize(calls, user, said=""):
    """Return the calls as the check will run them, with nothing left to read later.

    A log with no day is today's, whatever day the check comes on, and says so in
    ``assumed``; an undo with no change names the latest one it would undo. A day in
    what they said (``said``) settles an edit of a log against a new one (settle_day).
    """
    normal = []
    today = user_calendar.today(user)
    for call in calls:
        tool, args = settle_day(call["tool"], dict(call.get("args") or {}), said, user, today)
        assumed = []
        if tool == "log" and not tools.read_text(args, "date"):
            args["date"] = today.isoformat()
            assumed.append("date")
        if tool == "undo" and not args.get("change_id"):
            latest = Change.objects.filter(user=user, undone_at__isnull=True).order_by("-pk").first()
            if latest is not None:
                args["change_id"] = latest.pk
        normal.append({**call, "tool": tool, "args": args, **({"assumed": assumed} if assumed else {})})
    return normal


def made_list(call, made):
    """Return the call with the id of the list made earlier in the run for "new"."""
    if made is not None and call["args"].get("list_id") == NEW_LIST:
        return {**call, "args": {**call["args"], "list_id": made}}
    return call


ALREADY_LISTED = "It's already on that list. To take it off, call remove_from_list."


def already_listed(call):
    """Return whether this call adds a title to a list it is already on."""
    args = call["args"]
    if call["tool"] != "add_to_list" or args.get("position") is not None or not isinstance(args.get("list_id"), int):
        return False
    try:
        item = find_item(tools.title_ref(args))
    except tools.ToolError:
        # The call itself will fail the same way, and say why.
        return False
    return item is not None and CustomListItem.objects.filter(custom_list_id=args["list_id"], item=item).exists()


def run_calls(calls, *, scene, chat, turn=None, note_was=False):
    """Run the calls in order as the person and stop at the first that fails.

    A title added to "new" goes on the list a create_list before it made, which is how
    "make a list with heat and zodiac" is one proposal and one tap. With ``note_was``
    each outcome keeps what its call found there before it ran.
    """
    outcomes, made = [], None
    for planned in calls:
        call = made_list(planned, made)
        if already_listed(call):
            outcomes.append(Outcome(call, ALREADY_LISTED, failed=True))
            break
        found = was.read(call, scene.user, scene.request, chat) if note_was else None
        context = tools.Context(user=scene.user, request=scene.request, chat=chat, turn=turn)
        result, failed = tools.run(
            call["tool"],
            call["args"],
            user=scene.user,
            request=scene.request,
            chat=chat,
            turn=turn,
            context=context,
        )
        outcome = Outcome(call, result, failed, context.summary, context.states, not context.cant_undo, found)
        outcomes.append(outcome)
        if not failed and (message := not_out_yet(outcome, user_calendar.today(scene.user))):
            outcome.result, outcome.failed = message, True
        if outcome.failed:
            break
        if call["tool"] == "create_list" and isinstance(result, dict):
            made = result.get("list_id")
    return outcomes


# A title that isn't out yet can't have been watched or rated: the model leaves it out.
NOT_OUT = (
    "{title} isn't out until {day}, so it can't be {done}. Leave it out of the change, "
    "and say in your facts that it isn't out yet."
)
NOT_OUT_TOOLS = {"log": "logged", "rate": "rated"}


def not_out_yet(outcome, today):
    """Return why a title still to come can't be logged or rated, or "" when it can."""
    if outcome.tool not in NOT_OUT_TOOLS:
        return ""
    item = item_of(outcome)
    if item is None or item.release_date is None or item.release_date <= today:
        return ""
    day = item.release_date
    return NOT_OUT.format(title=item.title, day=f"{day:%B} {day.day}", done=NOT_OUT_TOOLS[outcome.tool])


def dry_run(calls, *, scene, chat):
    """Run the calls for real, build what they would look like, then roll back.

    Nothing leaves the transaction: the flag stops calendar reloads and pushes, which
    would otherwise fire for a change that never happens.
    """
    dry = Dry()
    with timezone.override(user_calendar.calendar_tz(scene.user)), transaction.atomic(), mixins.dry_run():
        dry.outcomes = run_calls(calls, scene=scene, chat=chat, note_was=True)
        if dry.failed is None:
            dry.view, dry.held_ids = build_view(dry.outcomes, scene, draft=True)
        transaction.set_rollback(True)
    return dry


# How long a tap on the check waits for his reaction, still being written, and how
# long after it started a reaction is still worth waiting for.
REACTION_WAIT = 1.5
REACTION_BUDGET = 4.0


def await_reaction(turn):
    """Give his reaction a moment to land when the check is tapped before it has.

    It is written beside the card, so by a normal tap it is on the turn. The wait is
    bounded: a reaction that isn't there by then leaves the short stand-in.
    """
    started = (turn.trace or {}).get("reaction_at")
    if turn.after or not started or not REACTION_WAIT:
        return
    deadline = min(time() + REACTION_WAIT, started + REACTION_BUDGET)
    while time() < deadline:
        sleep(0.05)
        if Turn.objects.filter(pk=turn.pk).exclude(after="").exists():
            return


def confirm(turn, *, scene):
    """Run the turn's waiting calls for real in one transaction; return it as saved.

    The turn is locked, so a double tap or a second phone can't save twice: the second
    finds nothing waiting. A call that now fails (the world changed since it was shown)
    saves nothing, and the turn is dropped: his line says so plainly, and the reason is
    kept on the turn for the model to read. His line is his reaction when it was ready
    by now, and a short one when it wasn't. Each call is kept as it ran, with the change
    it made, so an undo finds it.
    """
    await_reaction(turn)
    with timezone.override(user_calendar.calendar_tz(scene.user)), transaction.atomic():
        locked = Turn.objects.select_for_update().select_related("chat").get(pk=turn.pk)
        if locked.state != Turn.WAITING:
            raise NothingWaitingError(locked)
        outcomes = run_calls(locked.calls, scene=scene, chat=locked.chat, turn=locked)
        failed = next((outcome for outcome in outcomes if outcome.failed), None)
        if failed is not None:
            transaction.set_rollback(True)
            reason = failed.result if isinstance(failed.result, str) else "something changed in between."
        else:
            view, locked.held_ids = build_view(outcomes, scene, draft=False)
            locked.view = plain(view)
            locked.calls = [saved_call(outcome) for outcome in outcomes]
            locked.state = Turn.SAVED
            locked.line = locked.after or presets.pick(presets.SAVED, locked.pk)
            locked.replies = presets.saved_replies(outcomes, saved_media(view))
            locked.save(update_fields=["calls", "view", "held_ids", "state", "line", "replies"])
    if failed is not None:
        locked.state, locked.replies, locked.line = Turn.DROPPED, [], presets.CANT_SAVE
        locked.trace = {**locked.trace, "failed": reason}
        locked.save(update_fields=["state", "replies", "line", "trace"])
    return locked


def saved_call(outcome):
    """Return a call as it is kept once saved: with its change and any list it made."""
    made = {"list_id": outcome.result["list_id"]} if outcome.tool == "create_list" else {}
    return {**outcome.call, "args": {**outcome.args, **made}, "change_id": outcome.result.get("change_id")}


def saved_media(view):
    """Return the summary of the title a saved view is about, or None."""
    if view is None:
        return None
    if view["kind"] == "title":
        return view["title"]["media"]
    if view["kind"] == "posts" and view["posts"]:
        return view["posts"][0]["item"]["media"]
    return None


def drop(turn):
    """Drop the turn's waiting change, saving nothing; raise if none waits."""
    with transaction.atomic():
        locked = Turn.objects.select_for_update().get(pk=turn.pk)
        if locked.state != Turn.WAITING:
            raise NothingWaitingError(locked)
        locked.state, locked.replies = Turn.DROPPED, []
        locked.line = presets.pick(presets.DROPPED, locked.pk)
        locked.save(update_fields=["state", "replies", "line"])
    return locked


def drop_waiting(chat):
    """Drop every change of the chat that still waits, as a new message does."""
    Turn.objects.filter(chat=chat, state=Turn.WAITING).update(state=Turn.DROPPED, replies=[])


# What the calls look like.


def build_view(outcomes, scene, *, draft):
    """Return the view the calls make, and the ids behind it, as the database is now.

    The first call decides what he holds: posts for logs and progress, a title for stars
    and statuses, a list for list changes. Others of the same kind join it.
    """
    subjects = [subject_of(outcome, scene) for outcome in outcomes]
    kind = subjects[0][0]
    same = [(outcome, subject) for outcome, (name, subject) in zip(outcomes, subjects, strict=True) if name == kind]
    if kind == "posts":
        posts = [
            post_of(outcome, subject, scene, number, draft=draft)
            for number, (outcome, subject) in enumerate(same[:MAX_POSTS], 1)
        ]
        return scene.posts_view(posts), []
    if kind == "list":
        return list_card([pair for pair in same if pair[1][0] == same[0][1][0]], scene, draft=draft), []
    if kind == "title":
        return scene.title_view(same[0][1]), []
    return None, []


def list_card(changes, scene, *, draft):
    """Return a list with what these changes do to it marked, or None once it is gone.

    What a change takes off is drawn where it stands until the check, never after. So
    is a whole list that an undo takes away again.
    """
    list_id = changes[0][1][0]
    before = changes[0][0].was if draft else None
    custom_list = CustomList.objects.filter(pk=list_id).first()
    if custom_list is not None:
        changed = [item_id for _, (_, item_id) in changes if item_id is not None]
        return scene.list_view(custom_list, changed, before.titles if before is not None else ())
    if before is None:
        return None
    return {"kind": "list", "list": before.card, "ringed": [], "removed": [row["ref"]["item_id"] for row in before.card["preview_items"]]}


def subject_of(outcome, scene):
    """Return what a call is about, as (kind, subject): posts, a list or a title."""
    tool, args = outcome.tool, outcome.args
    if tool == "undo":
        return undone_subject(outcome, scene.user)
    if tool == "create_list":
        return "list", (outcome.result["list_id"], None)
    if tool in LIST_TOOLS:
        return "list", (args["list_id"], item_of(outcome).pk)
    item = whole_title(item_of(outcome))
    if tool in ("log", "edit_log"):
        return "posts", ("log", item, outcome.result["log_id"])
    if tool in ("update_progress", "set_status"):
        row = day_row(scene, item, user_calendar.today(scene.user), moved=tool == "set_status")
        if row is not None:
            return "posts", ("day", item, row)
    return "title", item


def undone_subject(outcome, user):
    """Return what an undo is about, as it stands once it's undone."""
    call = was.undone_call(outcome.args["change_id"], user)
    original = Outcome(call, None, failed=False)
    if original.tool == "create_list":
        return "list", (call["args"]["list_id"], None)
    if original.tool in LIST_TOOLS:
        return "list", (call["args"]["list_id"], item_of(original).pk)
    return "title", whole_title(item_of(original))


def item_of(outcome):
    """Return the title a call is about, as it is stored now."""
    if outcome.tool == "edit_log":
        return DiaryEntry.objects.select_related("item").get(pk=outcome.args["log_id"]).item
    # Progress and status take a show whole: an anime's episode isn't a TV episode.
    ref = tools.show_ref(outcome.args) if outcome.tool in ("update_progress", "set_status") else tools.title_ref(outcome.args)
    return find_item(ref)


def whole_title(item):
    """Return the show a season or episode belongs to; any other title as it is."""
    if item.media_type not in (MediaTypes.SEASON.value, MediaTypes.EPISODE.value):
        return item
    show = Item.objects.filter(source=item.source, media_id=item.media_id, media_type=MediaTypes.TV.value).first()
    return show or item


def day_row(scene, item, day, *, moved):
    """Return the Activity row of the person's day on a title, or None when it has none.

    A status move only has one when it's a move the feed shows (paused, dropped, picked
    back up) or a start.
    """
    rows = [
        row
        for row in scene.calculation_rows([item.pk])
        if row.log_id is None and row.day == day and (row.moves or row.started or not moved)
    ]
    return max(rows, key=lambda row: row.sort_key, default=None)


def post_of(outcome, subject, scene, number, *, draft):
    """Return one post: the feed's item for the log or day, and where its bar goes."""
    kind, item, target = subject
    if kind == "log":
        row = next(row for row in scene.calculation_rows([item.pk]) if row.log_id == target)
    else:
        row = target
    standing = standing_of(outcome) if kind == "day" else None
    return scene.post(scene.feed_items([row])[0], draft=number if draft else None, standing=standing)


def standing_of(outcome):
    """Return where a progress save moved the bar: unit, before, after and length."""
    if len(outcome.states) != 2 or outcome.tool != "update_progress":
        return None
    before, after = (state or {} for state in outcome.states)
    now, was = after.get("progress") or {}, before.get("progress") or {}
    unit = {"episode": "episodes", "page": "pages", "percent": "percent", "chapter": "chapters", "issue": "issues"}.get(
        now.get("unit"),
    )
    if unit is None or now.get("value") is None:
        return None
    total = now.get("max")
    # A game first saved in percent had hours before: there's no earlier place on that
    # bar.
    start = was.get("value") or 0 if was.get("unit") == now.get("unit") else 0
    return {
        "unit": unit,
        "from": bar_number(start),
        "to": bar_number(now["value"]),
        "total": bar_number(total) if total else None,
        "where": None,
    }


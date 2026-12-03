"""A change he proposes: run in a transaction that is rolled back, saved by the check.

The dry run is the real tool running as the person, so what the card shows is what the
write will do: the TV cascades, stars that also finish a title, the Activity
calculation's words. The calls are kept on the turn; the green check runs them again,
all in one transaction, so a change either saves whole or not at all.
"""

import logging
from contextlib import contextmanager
from dataclasses import dataclass, field
from time import sleep, time

from django.db import transaction
from django.utils import timezone

from ai import tools
from ai.guide import cards, days, failures, pages, presets, was
from ai.guide.scene import plain
from ai.models import Change, Turn
from api.serializers.common import find_item
from app import mixins, user_calendar
from app.models import DiaryEntry
from app.providers import services as provider_services
from lists.models import CustomListItem

logger = logging.getLogger(__name__)

# The tools that change something; the rest only read.
WRITES = frozenset(name for name, tool in tools.TOOLS.items() if not tool.read_only)
# What a call says for the list a create_list in the same run makes: it has no id yet.
NEW_LIST = "new"
NOTHING_WAITING = failures.SETTLED


class NothingWaitingError(Exception):
    """The green check came for a turn with no change waiting; ``turn`` stands as is."""

    def __init__(self, turn):
        """Keep the turn the check came for."""
        self.turn = turn
        super().__init__(NOTHING_WAITING)


@dataclass(eq=False)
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
    """A dry run's answer: the calls on the card, what each did, and the card.

    ``later`` are the calls that the card can't show with them, and ``instead_of`` names
    what is taken back for what is on it.
    """

    calls: list
    outcomes: list
    view: dict | None = None
    later: list = field(default_factory=list)
    instead_of: str = ""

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


def normalize(calls, user, said="", chat=None):
    """Return the calls as the check will run them, with nothing left to read later.

    A log with no day is today's, whatever day the check comes on, and says so in
    ``assumed``; an undo with no change is one of each change the chat's last check
    saved, the newest first. A day in what they said (``said``) settles an edit of a log
    against a new one (settle_day). Stars or a heart beside a log of the same title are
    that log's.
    """
    normal = []
    today = user_calendar.today(user)
    for call in calls:
        tool, args = settle_day(call["tool"], dict(call.get("args") or {}), said, user, today)
        assumed = []
        if tool == "log" and not tools.read_text(args, "date"):
            args["date"] = today.isoformat()
            assumed.append("date")
        if tool == "undo" and not args.get("change_id") and (saved := last_saved(user, chat)):
            normal += [{**call, "args": {"change_id": change_id}} for change_id in saved]
            continue
        log = log_of(args, normal) if tool == "rate" else None
        if log is not None:
            log["args"] |= args
            log["also"] = [*log.get("also", ()), call.get("id")]
            continue
        normal.append({**call, "tool": tool, "args": args, **({"assumed": assumed} if assumed else {})})
    return normal


def last_saved(user, chat):
    """Return the ids of the changes the chat's last check saved, the newest first."""
    changes = Change.objects.filter(user=user, chat=chat, undone_at__isnull=True).order_by("-pk")
    latest = changes.first()
    return [] if latest is None else list(changes.filter(turn=latest.turn_id).values_list("pk", flat=True))


def log_of(rating, calls):
    """Return the log among these calls that the stars or heart can be part of."""
    for call in calls:
        args = call["args"]
        same = call["tool"] == "log" and args.get("episode") is None and args.get("season") == rating.get("season")
        if same and rating.get("stars") != 0 and all(args.get(key, value) == value for key, value in rating.items()):
            return call
    return None


def ids_of(call):
    """Return the ids of the model's calls that this call is."""
    return {call.get("id"), *call.get("also", ())}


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
    item = was.title_of(outcome.call)
    if item is None or item.release_date is None or item.release_date <= today:
        return ""
    day = item.release_date
    return NOT_OUT.format(title=item.title, day=f"{day:%B} {day.day}", done=NOT_OUT_TOOLS[outcome.tool])


# Seconds that anything still asked of a provider has once a transaction is open.
OPEN_PATIENCE = 5.0


@contextmanager
def one_transaction(user):
    """Run what is inside whole or not at all, on the person's own calendar."""
    with timezone.override(user_calendar.calendar_tz(user)), provider_services.patience(OPEN_PATIENCE), transaction.atomic():
        yield


# A title's page that its provider didn't send in time.
NO_PAGE = "That title's page didn't load. Try again in a moment."


def dry_run(calls, *, scene, chat):
    """Return what the calls would do, and the card that shows all of it.

    The check saves what is on the card and nothing else. When one card can't show
    every call, the ones it leaves out wait for their next word (Dry.later), and the
    card is drawn again as if they had never been asked for.
    """
    late = pages.read_ahead(calls)
    if late is not None:
        return Dry(calls, [Outcome(late, NO_PAGE, failed=True)])
    kept = calls
    while len((dry := rehearse(kept, scene=scene, chat=chat)).calls) < len(kept):
        kept = dry.calls
    dry.later = [call for call in calls if not any(call is one for one in kept)]
    return dry


def rehearse(calls, *, scene, chat):
    """Run the calls for real, draw them if one card shows them all, then roll back.

    Nothing leaves the transaction: the flag stops calendar reloads and pushes, which
    would otherwise fire for a change that never happens.
    """
    with one_transaction(scene.user), mixins.dry_run():
        dry = Dry(calls, run_calls(calls, scene=scene, chat=chat, note_was=True))
        if dry.failed is None:
            card = cards.fit(dry.outcomes, scene)
            dry.calls = [call for call, outcome in zip(calls, dry.outcomes, strict=True) if outcome in card.shown]
            if len(dry.calls) == len(calls):
                dry.view, dry.instead_of = card.draw(scene, draft=True), card.instead_of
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
    pages.read_ahead(turn.calls)
    with one_transaction(scene.user):
        locked = Turn.objects.select_for_update().select_related("chat").get(pk=turn.pk)
        if locked.state != Turn.WAITING:
            raise NothingWaitingError(locked)
        outcomes = run_calls(locked.calls, scene=scene, chat=locked.chat, turn=locked)
        failed = next((outcome for outcome in outcomes if outcome.failed), None)
        if failed is not None:
            transaction.set_rollback(True)
            reason = failed.result if isinstance(failed.result, str) else "something changed in between."
        else:
            view = cards.fit(outcomes, scene).draw(scene, draft=False)
            locked.view = plain(view)
            locked.calls = [saved_call(outcome) for outcome in outcomes]
            locked.state = Turn.SAVED
            locked.line = locked.after or presets.pick(presets.SAVED, locked.pk)
            locked.replies = presets.saved_replies(outcomes, saved_media(view), later=bool(locked.trace.get("later")))
            locked.save(update_fields=["calls", "view", "state", "line", "replies"])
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

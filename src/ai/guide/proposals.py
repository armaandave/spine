"""A change he proposes: run in a transaction that is rolled back, saved by the check.

The dry run is the real tool running as the person, so what the card shows is what the
write will do: the TV cascades, stars that also finish a title, the Activity
calculation's words. The calls are kept on the turn; the green check runs them again,
all in one transaction, so a change either saves whole or not at all.
"""

from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import timedelta
from time import sleep, time

from django.db import transaction
from django.utils import timezone

from ai import saves, tools
from ai.guide import cards, days, failures, pages, presets, steps, their_lists, was
from ai.guide.scene import plain
from ai.models import Change, Turn
from api.serializers.common import find_item
from app import mixins, user_calendar
from app.models import DiaryEntry
from app.providers import services as provider_services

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
    # The steps of progress or status it left (steps.py), which its card tells.
    steps: tuple = ()
    undoable: bool = True
    # What the call found there before it ran (was.Was), for his line while it waits.
    was: object = None
    # It failed because a provider or the network did: it may work in a moment.
    may_pass: bool = False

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
    what is taken back for what is on it. ``about`` says which titles it is about.
    """

    calls: list
    outcomes: list
    view: dict | None = None
    about: list = field(default_factory=list)
    later: list = field(default_factory=list)
    instead_of: str = ""

    @property
    def failed(self):
        """The outcome that failed, or None when every call worked."""
        return first_failed(self.outcomes)

    @property
    def for_later(self):
        """The calls left for later, as a turn keeps them until they ask."""
        return [{"tool": call["tool"], "args": call["args"]} for call in self.later]


def first_failed(outcomes):
    """Return the outcome that failed, or None when every call worked."""
    return next((outcome for outcome in outcomes if outcome.failed), None)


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


def relogged(tool, args, user):
    """Return the title a log, or an edit of one, is of, if it can be logged again."""
    try:
        if tool == "edit_log":
            entry = DiaryEntry.objects.filter(pk=tools.read_whole(args, "log_id", low=1), user=user).select_related("item").first()
            item = entry.item if entry is not None else None
        else:
            item = find_item(tools.title_ref(args)) if tool == "log" else None
    except tools.ToolError:
        # The call itself will fail the same way, and say why.
        return None
    return item if item is not None and item.media_type in RELOGGED else None


def settle_day(tool, args, said, user, today):
    """Return the change their words support best: an edit of a day's log, or a new one.

    A day they said of the title decides it, unless the model read another. A log of it
    on that day is the one to change; with none on it, they most likely watched it that
    day, and it is a new log. The model may guess either way, and the other reading is
    offered as a reply.
    """
    item = relogged(tool, args, user) if days.pointed(said, today) is not None else None
    day = days.pointed(days.about(said, [item.shown_title]), today) if item is not None else None
    given = tools.read_text(args, "date")
    if day is None or given not in (None, day.isoformat()):
        return tool, args
    # The days they logged it, as the person's own calendar days.
    with timezone.override(user_calendar.calendar_tz(user)):
        logged = {tools.day_text(moment): pk for pk, moment in DiaryEntry.objects.filter(user=user, item=item).values_list("pk", "consumed_at")}
    changes = {key: args[key] for key in LOG_FIELDS if key in args}
    if tool == "edit_log" and not given and day.isoformat() not in logged and not days.NAMES_A_LOG.search(said):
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


def already_listed(call, user):
    """Return whether this call adds a title to a list of theirs it is already on."""
    args = call["args"]
    if call["tool"] != "add_to_list" or args.get("position") is not None or not isinstance(args.get("list_id"), int):
        return False
    try:
        item = find_item(tools.title_ref(args))
    except tools.ToolError:
        # The call itself will fail the same way, and say why.
        return False
    return item is not None and their_lists.changeable(user).filter(pk=args["list_id"], customlistitem__item=item).exists()


def run_calls(calls, *, scene, chat, turn=None, note_was=False):
    """Run the calls in order as the person and stop at the first that fails.

    A title added to "new" goes on the list a create_list before it made, which is how
    "make a list with heat and zodiac" is one proposal and one tap. With ``note_was``
    each outcome keeps what its call found there before it ran.
    """
    outcomes, made = [], None
    for planned in calls:
        call = made_list(planned, made)
        if already_listed(call, scene.user):
            outcomes.append(Outcome(call, ALREADY_LISTED, failed=True))
            break
        found = was.read(call, scene.user, scene.request, chat) if note_was else None
        newest = saves.newest_step()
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
        left = steps.left_by(call, scene.user, newest) if call["tool"] in steps.TOOLS and not failed else ()
        outcome = Outcome(call, result, failed, context.summary, left, not context.cant_undo, found, context.may_pass)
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
# How long before its day a title can be, as after an early showing.
EARLY = timedelta(days=2)


def not_out_yet(outcome, today):
    """Return why a title still to come can't be logged or rated, or "" when it can."""
    if outcome.tool not in NOT_OUT_TOOLS:
        return ""
    item = was.title_of(outcome.call)
    if item is None or item.release_date is None or item.release_date <= today + EARLY:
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


def late_page(calls):
    """Read the pages these calls need; return a failed Outcome if one is late."""
    call = pages.read_ahead(calls)
    return None if call is None else Outcome(call, NO_PAGE, failed=True, may_pass=True)


def dry_run(calls, *, scene, chat):
    """Return what the calls would do, and the card that shows all of it.

    The check saves what is on the card and nothing else. When one card can't show
    every call, the ones it leaves out wait for their next word (Dry.later), and the
    card is drawn again as if they had never been asked for.
    """
    late = late_page(calls)
    if late is not None:
        return Dry(calls, [late])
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
                dry.view, dry.about, dry.instead_of = card.draw(scene, draft=True), card.about(), card.instead_of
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


def put_up(turn, dry, said, today, *, later, others=0):
    """Put a card up on the turn: what it shows, what its check saves, and his line.

    ``later`` is whether more comes after it, and ``others`` how many more titles have
    the name they gave. Each call keeps what it found there, so the check can tell
    whether that still stands.
    """
    turn.state, turn.view = Turn.WAITING, plain(dry.view)
    turn.calls = [{**call, "was": was.kept(outcome.was)} for call, outcome in zip(dry.calls, dry.outcomes, strict=True)]
    turn.line = presets.waiting_line(
        dry.outcomes, today, seed=turn.pk, said=said, later=later, instead_of=dry.instead_of, before=presets.card_before(turn)
    )
    turn.replies = presets.waiting_replies(dry.outcomes, said, today, others=others)


# What the check may change on a turn.
CHECK_FIELDS = ("calls", "view", "state", "line", "after", "replies", "trace")


def confirm(turn, *, scene):
    """Run the turn's waiting calls for real in one transaction; return it as it stands.

    The turn is locked, so a double tap or a second phone can't save twice: the second
    finds nothing waiting. The calls save all together or not at all, and when nothing
    is saved, the turn says why (not_saved).
    """
    await_reaction(turn)
    late = late_page(turn.calls)
    with one_transaction(scene.user):
        locked = Turn.objects.select_for_update().select_related("chat").get(pk=turn.pk)
        if locked.state != Turn.WAITING:
            raise NothingWaitingError(locked)
        failed = late or save_calls(locked, scene)
        if locked.state == Turn.WAITING:
            not_saved(locked, failed, scene)
        locked.save(update_fields=CHECK_FIELDS)
    return locked


def save_calls(turn, scene):
    """Run the turn's calls for real and make it saved; return what failed, if any.

    Nothing is kept when a call fails, or when one finds something else there than its
    card was made from: the turn is then still waiting. Once saved, his line is his
    reaction when it was ready by now, and a short one when it wasn't. Each call is kept
    as it ran, with the change it made, so an undo finds it.
    """
    with transaction.atomic():
        outcomes = run_calls(turn.calls, scene=scene, chat=turn.chat, turn=turn, note_was=True)
        failed = first_failed(outcomes)
        if failed is not None or any(moved_on(outcome) for outcome in outcomes):
            transaction.set_rollback(True)
            return failed
        view = cards.fit(outcomes, scene).draw(scene, draft=False)
    turn.state, turn.view = Turn.SAVED, plain(view)
    turn.calls = [saved_call(outcome) for outcome in outcomes]
    turn.line = turn.after or presets.saved_line(outcomes, turn.pk)
    turn.replies = presets.saved_replies(outcomes, saved_media(view), later=bool(turn.trace.get("later")))
    return None


def moved_on(outcome):
    """Return whether a call found something else there than its card was made from."""
    return "was" in outcome.call and outcome.call["was"] != was.kept(outcome.was)


def not_saved(turn, failed, scene):
    """Say what came of a check that saved nothing, with what ``failed`` if a call did.

    A provider or the network that failed leaves the same card up, to tap again. With
    nothing failed, they have logged or moved a title since the card was made: it is
    shown as it is now, for another tap. Anything else can't be saved any more: the
    change is dropped, and the reason is kept for the model to read.
    """
    if failed is None:
        dry = dry_run(turn.calls, scene=scene, chat=turn.chat)
        failed = dry.failed
    if failed is None:
        show_again(turn, dry, scene)
    elif failed.may_pass:
        turn.line = failures.TAP_AGAIN
    else:
        turn.state, turn.replies, turn.line = Turn.DROPPED, [], failures.CANT_SAVE
        turn.trace = {**turn.trace, "failed": failed.result if isinstance(failed.result, str) else "something changed in between."}


def show_again(turn, dry, scene):
    """Put the card up as it is now, and say that something changed."""
    if dry.later:
        turn.trace = {**turn.trace, "later": [*turn.trace.get("later", []), *dry.for_later]}
    put_up(
        turn,
        dry,
        turn.said,
        user_calendar.today(scene.user),
        later=bool(turn.trace.get("later")),
        others=presets.DIFFERENT_ONE in turn.replies,
    )
    # His reaction was to how it was before.
    turn.line, turn.after = presets.changed_line(turn.line), ""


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

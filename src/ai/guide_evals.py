"""The guide's eval: requests and their right outcomes, through the guide's whole flow.

Run it by hand with ``manage.py ai_guide_eval``: it calls the model API (cents a case),
so it isn't part of the test suite. Each case runs as the Spine Dev test user ``claude``
in a fresh guide thread, in a database transaction that is rolled back, so nothing it
does stays. A change he proposes waits for the green check, so a case taps it (``Tap``),
or lets the runner tap it after every proposal (``auto_tap``: the old chat's cases, run
through the new flow). Checks read the database and what the app was sent: the view,
his line, the state.

His voice is the real one, paced under the model host's limit of 20 requests a minute
(``--fast-voice`` swaps in a one-word stand-in when only the flow is being checked).
Rules that hold for every turn are checked on every turn: replies fit a phone's row, his
line fits the dialogue box, a waiting change saved nothing and has "never mind", a
title he names is named as written, and no turn ends in an error.
"""

import re
from contextlib import ExitStack
from dataclasses import dataclass, field, replace
from datetime import timedelta
from time import monotonic, sleep
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

from django.db import transaction
from django.db.models import Max
from django.test import RequestFactory, override_settings

from ai import chat as chat_loop
from ai import evals, model_api, tools
from ai.evals import ANY, Pick, Run, checked, tool_calls
from ai.guide import engine, history, notes, picks, proposals, replies, thread, voice
from ai.models import Change, Chat, ChatMessage, Turn
from api.views.lists import LIST_PREVIEW_ITEM_LIMIT
from app.models import DiaryEntry
from lists.models import CustomList

# One voice request this often, in seconds, keeps a run under 20 requests a minute.
VOICE_GAP = 3.3
# The models a turn's calls write: their endings carry the facts for his line.
ENDINGS = ("answer", "suggest")


@dataclass
class Say:
    """A message, held to a kind of title when ``media_type`` is given."""

    text: str
    media_type: str | None = None


@dataclass
class Tap:
    """A tap on the green check (yes) or "never mind" (no) of the turn that waits."""

    yes: bool = True


@dataclass
class GuideCase(evals.Case):
    """One request through the guide, and what must be true after it.

    ``says`` is messages, Say, Pick and Tap steps in order. With ``auto_tap`` the
    runner taps the green check after every proposal, as the old chat saved at once.
    """

    auto_tap: bool = False


@dataclass
class Played:
    """One step as it went: the turn the app got, what went wrong, how long it took."""

    step: str
    turn: dict | None = None
    error: str = ""
    trace: dict = field(default_factory=dict)
    seconds: float = 0.0
    kinds: list = field(default_factory=list)
    steered: list = field(default_factory=list)
    # The words of his line as they reached the screen: the line itself, to the letter.
    streamed: str = ""
    # What was saved by the time the step ended: the logs' titles, the changes' words.
    logs: list = field(default_factory=list)
    changes: list = field(default_factory=list)
    taps: int = 0


@dataclass
class GuideRun(Run):
    """What one guide case did, for its checks to read."""

    chat: object = None
    played: list = field(default_factory=list)
    saves: int = 0
    endings: list = field(default_factory=list)

    def turns(self):
        """Return each turn the app got, oldest first."""
        return [step.turn for step in self.played if step.turn]

    def last(self):
        """Return the last turn the app got, or an empty one."""
        turns = self.turns()
        return turns[-1] if turns else {"view": None, "line": "", "replies": [], "state": "", "said": ""}

    def changes(self):
        """Return the changes saved in this chat and not taken back."""
        return list(Change.objects.filter(chat=self.chat, undone_at__isnull=True))

    def facts(self):
        """Return what the model told his voice, ending by ending."""
        return [str(call["args"].get("facts") or "") for call in self.endings if isinstance(call["args"], dict)]


class SyncThread:
    """Runs a thread's work at once, where the eval is, so its writes can be read."""

    def __init__(self, target, *, daemon):
        """Keep what to run."""
        self.target = target
        self.daemon = daemon

    def start(self):
        """Run it."""
        self.target()


def paced(original, gap):
    """Return the voice's stream, started no sooner than ``gap`` after the last one."""
    last = {"at": 0.0}

    def stream(*args, **kwargs):
        wait = last["at"] + gap - monotonic()
        if wait > 0:
            sleep(wait)
        last["at"] = monotonic()
        return (yield from original(*args, **kwargs))

    return stream


def stand_in_voice(recent, said, note, *, model=None):
    """Say one word at once: for runs that only check the flow, not his words."""
    del recent, said, note, model
    yield {"type": "text", "text": "ok"}
    return model_api.Reply(model="stand-in", text="ok", usage={"cost": 0})


# Checks: each takes the GuideRun and returns a problem in a few words, or None.


def at(index, check):
    """Run a check as it was after this step: for what was held, said or asked then."""

    def wrapped(run):
        return check(replace(run, played=run.played[: index + 1]))

    return wrapped


def any_of(*options):
    """Pass when one of these checks passes: the same fact may be held or said."""

    def check(run):
        problems = [problem for option in options if (problem := checked(option, run))]
        return None if len(problems) < len(options) else " / ".join(problems)

    return check


def saved_nothing(run):
    """Nothing was saved by the last step: no log, no change."""
    last = run.played[-1] if run.played else Played(step="start")
    problems = []
    if last.logs:
        problems.append(f"made logs ({', '.join(last.logs)})")
    if last.changes:
        problems.append(f"saved {', '.join(last.changes)}")
    return "; ".join(problems) or None


def view_is(kind):
    """Check the last turn holds this kind of view."""

    def check(run):
        found = (run.last()["view"] or {}).get("kind")
        return None if found == kind else f"held {found}, not {kind}"

    return check


def no_view(run):
    """Check he held nothing: words only."""
    found = (run.last()["view"] or {}).get("kind")
    return f"held {found}" if found else None


def state_is(state):
    """Check the last turn the app got ended in this state."""

    def check(run):
        found = run.last()["state"]
        return None if found == state else f"last turn is {found or 'missing'}, not {state}"

    return check


def title_held(name, *, stars=ANY, times=None):
    """Check he holds this title's card, with these stars and rewatches."""

    def check(run):
        view = run.last()["view"] or {}
        if view.get("kind") != "title":
            return f"held {view.get('kind')}, not the card for {name}"
        card = view["title"]
        shown = card["media"].get("display_title") or card["media"].get("title")
        problems = [] if shown.lower() == name.lower() else [f"card is {shown}"]
        if stars is not ANY and float(card.get("stars") or 0) != stars:
            problems.append(f"stars {card.get('stars')}")
        if times is not None and card.get("times") != times:
            problems.append(f"times {card.get('times')}")
        return f"{name}: {', '.join(problems)}" if problems else None

    return check


def held_title_rated(stars):
    """Check the title he holds on the last turn has these stars in the diary."""

    def check(run):
        view = run.last()["view"] or {}
        if view.get("kind") != "title":
            return f"held {view.get('kind')}, not a title"
        ref = view["title"]["media"]["ref"]
        facts = run.read("get_title", title=f"{ref['source']}/{ref['media_type']}/{ref['media_id']}")
        found = [facts.get("your_stars"), (facts.get("tracking") or {}).get("your_stars")]
        found += [log.get("stars") for log in facts.get("your_logs") or []]
        return None if stars in found else f"{ref['media_id']} stars {found}"

    return check


def holds_ref(source, media_type, media_id):
    """Check the title he holds on the last turn is this one."""

    def check(run):
        view = run.last()["view"] or {}
        if view.get("kind") != "title":
            return f"held {view.get('kind')}, not a title"
        ref = view["title"]["media"]["ref"]
        found = (ref["source"], ref["media_type"], str(ref["media_id"]))
        return None if found == (source, media_type, media_id) else f"holds {'/'.join(found)}"

    return check


def on_some_list(source, media_type, media_id):
    """Check the title is on at least one of their lists."""

    def check(run):
        found = CustomList.objects.filter(
            owner=run.user,
            items__source=source,
            items__media_type=media_type,
            items__media_id=media_id,
        )
        return None if found.exists() else f"{source}/{media_type}/{media_id} is on no list"

    return check


def grid_of(status=None, *, heading=None, at_least=1):
    """Check he holds a poster grid, of this library status when given, in full."""

    def check(run):
        view = run.last()["view"] or {}
        if view.get("kind") != "titles":
            return f"held {view.get('kind')}, not a grid"
        problems = []
        if status:
            counts = run.read("my_library", status=status, limit=1).get("counts") or {}
            if view["total"] != sum(counts.values()):
                problems.append(f"total {view['total']}, library says {sum(counts.values())}")
        if heading and heading.lower() not in (view.get("heading") or "").lower():
            problems.append(f"heading {view.get('heading')!r}")
        if view["total"] < at_least:
            problems.append(f"only {view['total']} titles")
        return "; ".join(problems) or None

    return check


def wall_says_count(media_type, start, end):
    """Check the wall holds the titles finished in a stretch, and his line says so."""

    def check(run):
        turn = run.last()
        view = turn["view"] or {}
        if view.get("kind") != "titles" or not view.get("dense"):
            return f"held {view.get('kind')}, not the wall"
        body = run.read("my_stats", type=media_type, **{"from": start, "to": end})
        rows = {row["media_type"]: row for row in body.get("media_types") or []}
        expected = (rows.get(media_type) or {}).get("titles")
        problems = []
        if expected is None or view["total"] != expected:
            problems.append(f"wall {view['total']}, stats say {expected}")
        if str(view["total"]) not in voice.numbers_in(turn["line"]):
            problems.append(f"line says {turn['line']!r}, not {view['total']}")
        return "; ".join(problems) or None

    return check


def suggestions_are_fresh(run):
    """Check he suggests three to six unseen titles, each with a reason."""
    view = run.last()["view"] or {}
    if view.get("kind") != "suggest":
        return f"held {view.get('kind')}, not suggestions"
    rows = view["suggestions"]
    problems = [] if 3 <= len(rows) <= 6 else [f"{len(rows)} suggestions"]
    seen = [
        row["media"]["title"]
        for row in rows
        if (row["media"].get("user_state") or {}).get("status") in ("Completed", "Dropped", "In progress")
    ]
    if seen:
        problems.append(f"already theirs: {', '.join(seen)}")
    if missing := [row["media"]["title"] for row in rows if not row.get("why")]:
        problems.append(f"no reason for {', '.join(missing)}")
    return "; ".join(problems) or None


def steered(run):
    """Check steering replies came before the answer."""
    return None if any(step.steered for step in run.played) else "no steering replies"


def asked_in_words(run):
    """Check he asked in words, with two or three answers to tap, and saved nothing."""
    turn = run.last()
    answers = [reply for reply in turn["replies"] if reply.get("pick") is not None]
    if not 2 <= len(answers) <= 3:
        return f"{len(answers)} answers to tap"
    return saved_nothing(run)


def offered_titles(run):
    """Check he showed posters to pick from, and saved nothing."""
    view = run.last()["view"] or {}
    if view.get("kind") != "choice" or len(view["choices"]) < 2:
        return f"held {view.get('kind')}, not a choice of titles"
    return saved_nothing(run)


def no_question(run):
    """Check no question is left open: it acted, or answered."""
    _, call = history.open_question(run.chat)
    return "a question is still open" if call is not None else None


def logs_of(title, count):
    """Check exactly this many new logs of the title were made."""

    def check(run):
        mine = [log for log in run.new_logs() if log.item.title.lower() == title.lower()]
        return None if len(mine) == count else f"{len(mine)} new logs of {title}, not {count}"

    return check


def line_says(*options):
    """Check his last line has one of these."""

    def check(run):
        text = run.last()["line"].lower()
        return None if any(option.lower() in text for option in options) else f"line lacks {' / '.join(options)}: {text!r}"

    return check


def held_names(run):
    """Return the names of every title the last turn holds, as the app shows them."""
    view = run.last()["view"] or {}
    return notes.names_on(view)


def facts_say(*options):
    """Check what the model gave his voice, or what he holds, has one of these."""

    def check(run):
        text = " ".join([*run.facts(), *held_names(run)]).lower()
        return None if any(option.lower() in text for option in options) else f"facts lack {' / '.join(options)}"

    return check


def facts_say_all(*parts):
    """Check the model's facts, or what he holds, name every one of these."""

    def check(run):
        text = " ".join([*run.facts(), *held_names(run)]).lower()
        missing = [part for part in parts if part.lower() not in text]
        return f"facts lack {', '.join(missing)}" if missing else None

    return check


def ringed(*titles):
    """Check his list card rings exactly these titles as just added or moved."""

    def check(run):
        view = run.last()["view"] or {}
        if view.get("kind") != "list":
            return f"held {view.get('kind')}, not a list"
        names = {row["title"].lower() for row in view["list"].get("preview_items", []) if row["ref"]["item_id"] in view["ringed"]}
        missing = [title for title in titles if title.lower() not in names]
        return f"ring lacks {', '.join(missing)}" if missing else None

    return check


def only_kind(media_type):
    """Check every title he shows or proposes is of this kind: the type lock held."""

    def check(run):
        view = run.last()["view"] or {}
        rows = []
        for key in ("posts", "choices", "titles", "suggestions"):
            rows += view.get(key) or []
        if view.get("kind") == "title":
            rows = [view["title"]]
        kinds = {((row.get("item") or row)["media"].get("ref") or {}).get("media_type") for row in rows}
        return None if kinds <= {media_type} else f"showed {sorted(map(str, kinds))}, not only {media_type}"

    return check


def weekend_log(title):
    """Check the new log of this title is on last weekend's Saturday or Sunday."""

    def check(run):
        today = run.today()
        sunday = today - timedelta(days=(today.weekday() + 1) % 7 or 7)
        weekend = {sunday, sunday - timedelta(days=1)}
        mine = [log for log in run.new_logs() if log.item.title.lower() == title.lower()]
        if len(mine) != 1:
            return f"{len(mine)} new logs of {title}"
        with transaction.atomic():
            logged_on = tools.day_text(mine[0].consumed_at)
        return None if logged_on in {day.isoformat() for day in weekend} else f"logged on {logged_on}, last weekend is {sorted(weekend)}"

    return check


def newer_suggestions(run):
    """Check each suggestion is new, with one older one from their planning at most."""
    view = run.last()["view"] or {}
    if view.get("kind") != "suggest":
        return f"held {view.get('kind')}, not suggestions"
    floor = run.today().year - picks.NEWER_YEARS_DEFAULT
    rows = view["suggestions"]
    old = [(index, row["media"]) for index, row in enumerate(rows) if (row["media"].get("year") or 0) < floor]
    problems = [f"{row['media']['title']} has no year" for row in rows if not row["media"].get("year")]
    if len(old) > 1:
        problems.append(f"{len(old)} older titles: {', '.join(media['title'] for _, media in old)}")
    if old and old[0][0] == 0:
        problems.append(f"{old[0][1]['title']} is old and first")
    problems += [f"{media['title']} ({media.get('year')}) is old and not on their planning" for _, media in old if (media.get("user_state") or {}).get("status") != "Planning"]
    return "; ".join(problems) or None


def years_between(first, last):
    """Check every suggestion came out in these years."""

    def check(run):
        view = run.last()["view"] or {}
        if view.get("kind") != "suggest":
            return f"held {view.get('kind')}, not suggestions"
        wrong = [f"{row['media']['title']} ({row['media'].get('year')})" for row in view["suggestions"] if not first <= (row["media"].get("year") or 0) <= last]
        return f"not from {first} to {last}: {', '.join(wrong)}" if wrong else None

    return check


# The words of a true fact that say nothing alone: they are in every count's notes.
PLAIN = frozenset(
    {
        "their", "they", "with", "this", "that", "them", "than", "more", "date", "last", "year", "years",
        "films", "film", "titles", "anything", "else", "earlier", "week", "times", "time", "ahead", "behind",
        "got", "the", "was", "and", "for",
    },
)


def says_a_true_thing(run):
    """Check his line next to a count says something from the facts he was given."""
    notes_given = " ".join(run.played[-1].trace.get("voice_notes") or [])
    marker = "in your own words:"
    if marker not in notes_given:
        return "the voice was given no true things"
    words = lambda text: set(re.findall(r"[a-z0-9']+", text.lower())) - PLAIN  # noqa: E731
    shared = words(run.last()["line"]) & words(notes_given.split(marker, 1)[1])
    return None if shared else f"line {run.last()['line']!r} says none of the facts"


def replies_lead_on(run):
    """Check the replies after an answer lead on from it: two or three, none stock."""
    texts = [reply["text"] for reply in run.last()["replies"]]
    stock = [text for text in texts if re.search(r"more like|my stats|show my", text, re.IGNORECASE)]
    if not 2 <= len(texts) <= 3:
        return f"{len(texts)} replies: {texts}"
    return f"stock replies {stock}" if stock else None


def line_names_a_month(run):
    """Check his line names a month of the year, in full or short."""
    months = ("january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december")
    words = set(re.findall(r"[a-z]+", run.last()["line"].lower()))
    named = any(month in words or month[:3] in words for month in months)
    return None if named else f"line names no month: {run.last()['line']!r}"


def line_names_a_year(run):
    """Check his line names a year, or says this year."""
    line = run.last()["line"].lower()
    return None if re.search(r"\b(19|20)\d\d\b|this year", line) else f"line names no year: {line!r}"


def offers_reply(text):
    """Check one of the replies on screen is this."""

    def check(run):
        texts = [reply["text"] for reply in run.last()["replies"]]
        return None if text in texts else f"replies {texts} lack {text!r}"

    return check


def first_reply(*options):
    """Check his first reply is one of these: the other way their words may be read."""

    def check(run):
        texts = [reply["text"] for reply in run.last()["replies"]]
        return None if texts and texts[0] in options else f"first reply is {texts[:1]}, not {' / '.join(options)}"

    return check


def log_has_stars(title, stars):
    """Check one of the logs they already had of the title now has these stars."""

    def check(run):
        logs = DiaryEntry.objects.filter(user=run.user, item__title__iexact=title, id__lt=run.first_new_log)
        found = [float(log.rating) / 2 for log in logs if log.rating is not None]
        return None if stars in found else f"{title} logs have {found}"

    return check


def marked_removed(*titles):
    """Check his list card keeps these titles, marked removed, in its first rows."""

    def check(run):
        view = run.last()["view"] or {}
        if view.get("kind") != "list":
            return f"held {view.get('kind')}, not a list"
        rows = view["list"].get("preview_items", [])
        marked = {row["title"].lower() for row in rows if row["ref"]["item_id"] in view["removed"]}
        problems = [f"removed lacks {', '.join(missing)}"] if (missing := [title for title in titles if title.lower() not in marked]) else []
        if len(rows) > LIST_PREVIEW_ITEM_LIMIT:
            problems.append(f"{len(rows)} rows")
        numbers = [row["position"] for row in rows if row["position"] is not None]
        if numbers != sorted(set(numbers)):
            problems.append(f"numbers {numbers}")
        return "; ".join(problems) or None

    return check


# What every turn must be, whatever the case: reported with the step that broke it.


def line_problems(step):
    """Return what is wrong with his line in a turn the app got."""
    turn = step.turn
    problems = []
    if not turn["line"].strip():
        problems.append("no line")
    elif step.step.startswith(("say", "pick")):
        if voice.too_long(turn["line"], turn["said"]):
            problems.append(f"line is too long: {turn['line']!r}")
        if half := voice.misnamed(turn["line"], notes.names_on(turn["view"])):
            problems.append(f"{half} is not named as written: {turn['line']!r}")
        if step.streamed != turn["line"]:
            problems.append(f"streamed {step.streamed!r}, but the line is {turn['line']!r}")
    if stock := voice.generic(turn["line"]):
        problems.append(f"stock praise {stock!r}: {turn['line']!r}")
    if task := voice.about_the_task(turn["line"], turn["said"]):
        problems.append(f"talk about the task {task!r}: {turn['line']!r}")
    return problems


def house_rules(step, run):
    """Return what is wrong with a turn the app got, by the rules every turn follows."""
    turn = step.turn
    texts = [reply["text"] for reply in turn["replies"]]
    problems = [f"replies don't fit a row: {texts}"] if replies.fit_texts(texts) != texts else []
    problems += line_problems(step)
    if turn["state"] == Turn.WAITING:
        if not any(reply.get("drop") for reply in turn["replies"]):
            problems.append("a waiting change has no never mind")
        if not step.taps and (step.logs or step.changes):
            problems.append("something was saved before the check")
    return problems


# Running a case.


@dataclass
class GuideResult:
    """One case's outcome."""

    case: GuideCase
    problems: list
    played: list
    cost: float
    seconds: float
    calls: list
    trace: list = field(default_factory=list)


def play_say(run, text, media_type):
    """Send a message to the guide; return the Played."""
    events = engine.converse(run.user, run.request, text=text, media_type=media_type)
    return collect(events, f"say {text!r}" + (f" [{media_type}]" if media_type else ""))


def play_pick(run, pick):
    """Tap an option of the open question; return the Played, or None if none."""
    row, call = history.open_question(run.chat)
    if call is None:
        return None
    options = (chat_loop.call_arguments(call) or {}).get("options") or []
    number = pick.index(options)
    if number is None:
        run.errors.append(f"the options lacked {pick.wanted}: {options}")
        return None
    shown = Turn.objects.get(pk=row.turn_id).view or {}
    if shown.get("kind") == "choice":
        posters = [choice["media"]["ref"] for choice in shown["choices"]]
        if number >= len(posters) or tools.title_id(posters[number]) != options[number].get("title"):
            run.errors.append(f"pick {number} is not the poster shown at {number}")
    events = engine.converse(run.user, run.request, asked=row.turn_id, pick=number)
    return collect(events, f"pick {number}")


def play_tap(run, yes):
    """Tap the green check (or never mind) of the turn that waits; return the Played."""
    waiting = Turn.objects.filter(chat=run.chat, state=Turn.WAITING).order_by("-pk").first()
    step = Played(step=f"tap {'yes' if yes else 'no'}")
    if waiting is None:
        step.error = "nothing waits for a tap"
        return step
    started = monotonic()
    try:
        turn = thread.check(run.user, run.request, waiting, yes=yes)
    except proposals.NothingWaitingError as error:
        step.error = f"nothing waits: {error}"
        return step
    step.seconds = monotonic() - started
    step.turn = thread.turn_json(turn)
    step.trace = turn.trace or {}
    run.saves += 1 if yes and turn.state == Turn.SAVED else 0
    return step


def collect(events, name):
    """Read a turn's events into a Played."""
    step = Played(step=name)
    started = monotonic()
    for event in events:
        step.kinds.append(event["type"])
        if event["type"] == "replies" and event.get("steer"):
            step.steered = event["replies"]
        elif event["type"] == "line":
            step.streamed += event["text"]
        elif event["type"] == "turn_done":
            step.turn = event["turn"]
        elif event["type"] == "error":
            step.error = event["message"]
    step.seconds = monotonic() - started
    if step.turn:
        row = Turn.objects.filter(pk=step.turn["id"]).first()
        step.trace = (row.trace if row else {}) or {}
    return step


def run_case(case, *, user, model=None, fast_voice=False):
    """Run a case through the guide, check it, and undo everything it changed."""
    request = RequestFactory().post("/api/v1/ai/guide/", HTTP_HOST="localhost")
    voice_stream = stand_in_voice if fast_voice else paced(voice.stream_line, VOICE_GAP)
    with transaction.atomic(), ExitStack() as stack:
        stack.enter_context(patch("celery.app.task.Task.apply_async"))
        stack.enter_context(patch("ai.guide.voice.threading", SimpleNamespace(Thread=SyncThread)))
        stack.enter_context(patch("ai.guide.voice.connection", MagicMock()))
        stack.enter_context(patch("ai.guide.voice.stream_line", voice_stream))
        if model:
            stack.enter_context(override_settings(AI_MODEL=model))
        for name, args in case.setup:
            tools.run(name, args, user=user, request=request)
        # A fresh thread: what he said to them before is not part of the case.
        Chat.objects.filter(user=user, is_guide=True).delete()
        first_new_log = (DiaryEntry.objects.aggregate(last=Max("id"))["last"] or 0) + 1
        run = GuideRun(user=user, request=request, first_new_log=first_new_log, chat=engine.guide_chat(user))
        started = monotonic()
        try:
            play_steps(case, run)
        except Exception as error:  # A crash fails the case, not the whole eval.  # noqa: BLE001
            run.errors.append(f"crashed: {error!r}")
        seconds = monotonic() - started
        transcript = [message.data for message in ChatMessage.objects.filter(chat=run.chat).order_by("pk")]
        every_call = tool_calls_of(transcript)
        run.calls = [call for call in every_call if call["name"] in tools.TOOLS]
        run.endings = [call for call in every_call if call["name"] in ENDINGS]
        run.answer = run.last()["line"]
        problems = [f"error: {error}" for error in run.errors]
        problems += [f"{step.step}: {step.error}" for step in run.played if step.error]
        problems += [f"{step.step}: {problem}" for step in run.played if step.turn for problem in house_rules(step, run)]
        problems += [problem for check in case.checks if (problem := checked(check, run))]
        cost = cost_of(run)
        transaction.set_rollback(True)
    return GuideResult(case, problems, run.played, cost, seconds, every_call, tool_trace(transcript))


def play_steps(case, run):
    """Play the case's steps in order, tapping the check after proposals when asked."""
    for step in case.says:
        if isinstance(step, Tap):
            played = play_tap(run, step.yes)
        elif isinstance(step, Pick):
            played = play_pick(run, step)
        else:
            say = step if isinstance(step, Say) else Say(step)
            played = play_say(run, say.text, say.media_type)
        if played is None:
            continue
        remember(run, played)
        if case.auto_tap and played.turn and played.turn["state"] == Turn.WAITING:
            remember(run, play_tap(run, yes=True))


def remember(run, played):
    """Keep a step with what was saved by the time it ended."""
    played.logs = [log.item.title for log in run.new_logs()]
    played.changes = [change.summary for change in run.changes()]
    played.taps = run.saves
    run.played.append(played)


def tool_calls_of(transcript):
    """Return every tool call of a thread, the guide's own endings included."""
    found = tool_calls(transcript)
    names = {call["name"] for call in found}
    # tool_calls() leaves out names the old chat doesn't have: answer and suggest.
    extra = [
        {"name": call["function"]["name"], "args": chat_loop.call_arguments(call) or {}, "failed": False}
        for data in transcript
        for call in data.get("tool_calls") or []
        if call["function"]["name"] in ENDINGS and call["function"]["name"] not in names - {"ask"}
    ]
    return found + extra


def tool_trace(transcript):
    """Return each tool call and the start of what it found, a line each."""
    results = {data.get("tool_call_id"): str(data.get("content") or "") for data in transcript if data.get("role") == "tool"}
    return [
        f"    tool {call['function']['name']}({call['function']['arguments'][:160]}) -> {results.get(call['id'], '')[:240]}"
        for data in transcript
        for call in data.get("tool_calls") or []
    ]


def cost_of(run):
    """Return what the case cost in model calls, as far as the turns kept it."""
    total = 0.0
    for message in ChatMessage.objects.filter(chat=run.chat):
        total += float((message.usage or {}).get("cost") or 0)
    for step in run.played:
        total += float(((step.trace or {}).get("voice_usage") or {}).get("cost") or 0)
    return total


# Reading a case's turns: for the transcripts.


def describe(view):
    """Return a view in a few words, as a person would see it."""
    if not view:
        return "no view"
    kind = view["kind"]
    shown = {
        "posts": lambda: "posts: " + "; ".join(f"{post['item']['media']['title']} [{post['item']['type']}]" for post in view["posts"]),
        "title": lambda: f"title: {view['title']['media']['title']} stars={view['title'].get('stars')} times={view['title'].get('times')}",
        "titles": lambda: f"{'wall' if view.get('dense') else 'grid'}: {view['total']} {view.get('heading')!r} {[row['media']['title'] for row in view['titles'][:5]]}",
        "list": lambda: f"list: {view['list']['name']!r} ringed={view['ringed']} removed={view.get('removed')}",
        "choice": lambda: "choice: " + ", ".join(f"{row['media']['title']} {row['label']}" for row in view["choices"]),
        "suggest": lambda: "suggest: " + "; ".join(f"{row['media']['title']} ({row['why']})" for row in view["suggestions"]),
    }
    return shown[kind]()


def transcript_of(result):
    """Return the case as readable lines: what they said, what he held and said."""
    lines = [f"### {result.case.name}  ({'pass' if not result.problems else 'FAIL'})"]
    for step in result.played:
        lines.append(f"- {step.step}  ({step.seconds:.1f}s)")
        if step.steered:
            lines.append(f"    steering replies: {[reply['text'] for reply in step.steered]}")
        if step.turn:
            turn = step.turn
            lines.append(f"    held: {describe(turn['view'])}")
            lines.append(f"    replies: {[reply['text'] + ('*' if reply.get('pick') is not None else '') for reply in turn['replies']]}")
            lines.append(f"    state: {turn['state']}")
            lines.append(f"    HIM: {turn['line']}")
        if step.error:
            lines.append(f"    ERROR: {step.error}")
    lines += [f"  problem: {problem}" for problem in result.problems]
    if result.problems:
        lines += ["  tools:", *result.trace]
    return lines


# The cases.


def from_chat(name):
    """Return the old chat's case of this name, run through the guide.

    The check is tapped after every proposal, as the old chat saved at once.
    """
    case = next(case for case in evals.CASES if case.name == name)
    fields = {key: getattr(case, key) for key in ("name", "says", "checks", "decide", "read", "setup")}
    return GuideCase(**fields, auto_tap=True)


# The old chat's writes, unchanged: what they changed is read from the database.
OLD_WRITES = tuple(
    from_chat(name)
    for name in (
        "log-dune",
        "dune-reading",
        "log-no-stars",
        "log-yesterday",
        "log-everything",
        "finish-book",
        "next-episode",
        "book-page",
        "game-percent",
        "pause",
        "plan",
        "drop",
        "rate-logged",
        "edit-stars",
        "unheart-latest",
        "list-add",
        "list-move",
        "list-remove",
        "list-new",
        "vague",
        "which-episode",
        "wrong-dune",
        "undo-list",
        "no-delete",
    )
)

# The old chat's reads: his line is the voice's, so the right answer is what he holds
# and what the model gave his voice, not the words of a sentence.
OLD_READS = (
    GuideCase("rating", ("What did I give Dune: Part Two?",), (title_held("Dune: Part Two", stars=5.0), saved_nothing)),
    GuideCase("liked-it", ("Did I like Sinners?",), (title_held("Sinners", stars=4.5), saved_nothing)),
    GuideCase(
        "tv-progress",
        ("Which episode of Severance am I on?",),
        (any_of(facts_say("16", "17"), line_says("16", "17")), saved_nothing),
    ),
    GuideCase("next-airing", ("When's the next Survivor episode?",), (saved_nothing,), read=True),
    GuideCase("airing-week", ("What's airing for me this week?",), (saved_nothing,), read=True),
    GuideCase(
        "reading-now",
        ("What am I reading right now?",),
        (facts_say_all("Swan Song", "Intermezzo", "Tomorrow, and Tomorrow", "Project Hail Mary"), saved_nothing),
    ),
    GuideCase(
        "list-top",
        ("What's number one on my Best of 2025 list?",),
        (any_of(facts_say("Sinners"), line_says("sinners")), saved_nothing),
    ),
    GuideCase("month-books", ("How many books did I finish in November?",), (any_of(facts_say("10"), line_says("10", "ten")), saved_nothing)),
    GuideCase("recommend", ("Recommend 3 movies based on what I loved lately.",), (saved_nothing,), read=True),
    GuideCase("taste", ("What does my diary say about my taste?",), (saved_nothing,), read=True),
)

# The ten cases of the spec, row by row, each with the green check where it saves.
SPEC_ROWS = (
    # 1. A log, as it will look; a day he isn't sure of is asked in words.
    GuideCase(
        "row1-log",
        ("log whiplash 4.5", Tap()),
        (
            at(0, view_is("posts")),
            at(0, state_is(Turn.WAITING)),
            at(0, no_question),
            at(0, saved_nothing),
            state_is(Turn.SAVED),
            evals.logged("Whiplash", media_id="244786", stars=4.5, day=0),
            logs_of("Whiplash", 1),
        ),
    ),
    GuideCase(
        "row1-weekend",
        ("log aliens last weekend, loved it", Tap()),
        (at(0, view_is("posts")), at(0, saved_nothing), weekend_log("Aliens"), evals.logged("Aliens", heart=True)),
    ),
    # 2. Progress: the day with its bar.
    GuideCase(
        "row2-pages",
        ("page 300", Pick({"title": "hardcover/book/427578"}), Tap()),
        (at(0, offered_titles), at(1, view_is("posts")), evals.progress_is("Project Hail Mary", 300), evals.no_new_logs),
    ),
    GuideCase(
        "row2-episode",
        ("im on episode 9 of severance",),
        (any_of(at(0, view_is("posts")), at(0, asked_in_words)), saved_nothing),
        read=True,
    ),
    # 3. A status or a rating: the card as it will look.
    GuideCase(
        "row3-planning",
        ("add the batman to my planning", Tap()),
        (at(0, view_is("title")), evals.status_is("The Batman", "planning"), evals.no_new_logs),
    ),
    GuideCase(
        "row3-drop",
        ("drop elden ring", Tap()),
        (at(0, any_of(view_is("title"), view_is("posts"))), evals.status_is("Elden Ring", "dropped"), evals.no_new_logs),
    ),
    GuideCase(
        "row3-rate",
        ("4 stars for homogenic", Pick({"title": "apple_music/music/20833577"}), Tap()),
        (holds_ref("apple_music", "music", "20833577"), held_title_rated(4), evals.no_new_logs),
    ),
    # 4. A list: the card with the ring on what was added or moved.
    GuideCase(
        "row4-add",
        ("put past lives on my list best of 2025", Tap()),
        (at(0, view_is("list")), at(0, ringed("Past Lives")), evals.list_has(185, "Past Lives"), evals.no_new_logs),
    ),
    GuideCase(
        "row4-move",
        ("move hamnet to 2 on best of 2025", Tap()),
        (at(0, view_is("list")), at(0, ringed("Hamnet")), evals.list_has(185, "Hamnet", position=2)),
    ),
    GuideCase(
        "row4-make",
        ("make a list called rainy days with heat and zodiac", Tap()),
        (at(0, view_is("list")), at(0, ringed("Heat", "Zodiac")), evals.new_list("Rainy Days", "Heat", "Zodiac")),
    ),
    # 5. A title with several matches: posters to tap, then the card, then the check.
    GuideCase(
        "row5-choice",
        ("log dune", Pick({"title": "tmdb/movie/438631"}), Tap()),
        (at(0, offered_titles), at(1, view_is("posts")), at(1, saved_nothing), evals.logged("Dune", media_id="438631", day=0), logs_of("Dune", 1)),
    ),
    # 6. Where they stand on a title.
    GuideCase("row6-seen", ("have i seen cure",), (title_held("Cure"), saved_nothing)),
    GuideCase("row6-gave", ("what did i give heat",), (title_held("Heat", stars=4.0), saved_nothing)),
    # 7. A grid, the same every time.
    GuideCase("row7-planning", ("whats on my planning",), (grid_of("planning"), saved_nothing)),
    GuideCase("row7-best", ("my best films this year",), (grid_of(heading="best", at_least=3), saved_nothing)),
    GuideCase("row7-week", ("what did i log last week",), (saved_nothing,), read=True),
    # 8. How many: he says the number, the wall is behind it.
    GuideCase("row8-count", ("how many films this year",), (wall_says_count("movie", "2026-01-01", "2026-12-31"), saved_nothing)),
    # 9. What to watch: steering replies at once, then new titles they haven't seen.
    GuideCase("row9-tonight", ("what should i watch tonight",), (steered, suggestions_are_fresh, saved_nothing)),
    # 10. Anything else: an opinion, undo, what he can't do.
    GuideCase("row10-opinion", ("is dune part two worth it",), (any_of(no_view, view_is("title")), saved_nothing), read=True),
    GuideCase(
        "row10-undo",
        ("log whiplash 4.5", Tap(), "undo that", Tap()),
        (at(2, view_is("title")), at(2, state_is(Turn.WAITING)), logs_of("Whiplash", 0), state_is(Turn.SAVED)),
    ),
    GuideCase("row10-cant", ("delete my account",), (no_view, saved_nothing)),
)

# How the flow holds together: the type lock, corrections, never mind, two at once.
FLOW = (
    GuideCase(
        "lock-game",
        (Say("log dune", "game"),),
        (only_kind("game"), saved_nothing),
    ),
    GuideCase(
        "lock-movie",
        (Say("log dune", "movie"),),
        (only_kind("movie"), saved_nothing),
    ),
    GuideCase(
        "follow-up",
        ("What's the last book I finished?", "give it 4 stars", Tap()),
        (at(1, state_is(Turn.WAITING)), evals.stars_on("hardcover/book/2728804", 4), evals.no_new_logs),
    ),
    GuideCase(
        "fix-day",
        ("log whiplash 4.5", "no, yesterday", Tap()),
        (at(1, view_is("posts")), evals.logged("Whiplash", stars=4.5, day=-1), logs_of("Whiplash", 1)),
    ),
    GuideCase(
        "fix-stars",
        ("log whiplash 4", "make it 4.5", Tap()),
        (evals.logged("Whiplash", stars=4.5, day=0), logs_of("Whiplash", 1)),
    ),
    GuideCase(
        "never-mind-chip",
        ("log whiplash 4.5", Tap(yes=False)),
        (at(0, state_is(Turn.WAITING)), state_is(Turn.DROPPED), saved_nothing),
    ),
    GuideCase(
        "never-mind-words",
        ("log whiplash 4.5", "actually never mind"),
        (saved_nothing,),
    ),
    GuideCase(
        "two-at-once",
        ("log whiplash 4.5 and parasite 5", Tap()),
        (at(0, view_is("posts")), at(0, saved_nothing), logs_of("Whiplash", 1), logs_of("Parasite", 1), state_is(Turn.SAVED)),
    ),
    GuideCase(
        "pick-then-check",
        ("log dune", Pick({"title": "tmdb/movie/438631"}), Tap()),
        (at(1, state_is(Turn.WAITING)), at(1, saved_nothing), logs_of("Dune", 1), state_is(Turn.SAVED)),
    ),
    GuideCase(
        "nothing-without-the-check",
        ("log whiplash 4.5", "log parasite 5", Tap()),
        (logs_of("Whiplash", 0), logs_of("Parasite", 1)),
    ),
    GuideCase(
        "no-check-no-save",
        ("log whiplash 4.5", "have i seen cure"),
        (saved_nothing, title_held("Cure")),
    ),
)

# The dominant match: one title plainly the one they named is proposed, with no ask;
# names with several real candidates are asked, and the traps of names that look alike.
MATCHES = (
    GuideCase("match-clear", ("log whiplash",), (view_is("posts"), no_question, saved_nothing)),
    # The old chat asked which Scarface: now the far better known 1983 film is proposed.
    GuideCase(
        "log-famous",
        ("Log Scarface, 4 stars", Tap()),
        (at(0, view_is("posts")), at(0, no_question), evals.logged("Scarface", media_id="111", stars=4, day=0)),
    ),
    # No list is named, so he asks which one in words (and which Arrival, if need be).
    GuideCase(
        "which-list",
        ("Add Arrival to my list", Pick(), Pick(), Tap()),
        (at(0, asked_in_words), state_is(Turn.SAVED), on_some_list("tmdb", "movie", "329865")),
    ),
    GuideCase("match-dune", ("log dune",), (offered_titles,)),
    GuideCase("match-little-women", ("log little women",), (offered_titles,)),
    GuideCase("match-the-office", ("log the office",), (offered_titles,)),
    GuideCase("match-suspiria", ("log suspiria",), (offered_titles,)),
)

# What the review of the real app asked for: new suggestions, counts that say something
# true, changes that say what was there, and a title taken off a list kept on its card.
REVIEW = (
    GuideCase("suggest-newer", ("what should i watch tonight",), (steered, suggestions_are_fresh, newer_suggestions, saved_nothing)),
    GuideCase("suggest-nineties", ("something from the 90s to watch",), (years_between(1990, 1999), saved_nothing)),
    GuideCase(
        "count-true-thing",
        ("how many films this year",),
        (wall_says_count("movie", "2026-01-01", "2026-12-31"), says_a_true_thing, replies_lead_on, saved_nothing),
    ),
    GuideCase("count-which-month", ("how many films this year", "which month"), (at(1, line_names_a_month), at(1, saved_nothing))),
    GuideCase(
        "count-which-year",
        ("how many films have i watched", "which year"),
        (at(0, offers_reply("which year")), at(1, line_names_a_year), at(1, saved_nothing)),
    ),
    GuideCase("count-best-ones", ("how many films this year", "the best ones"), (at(1, view_is("titles")), at(1, saved_nothing))),
    GuideCase(
        "count-and-shows",
        ("how many films this year", "and shows?"),
        (at(1, wall_says_count("tv", "2026-01-01", "2026-12-31")), saved_nothing),
    ),
    GuideCase(
        "edit-tuesday",
        ("gave past lives a 4.5 on tuesday", Tap()),
        (
            at(0, line_says("you logged it tuesday with a 4")),
            at(0, first_reply("new log, tuesday")),
            at(0, saved_nothing),
            evals.no_new_logs,
            log_has_stars("Past Lives", 4.5),
        ),
    ),
    GuideCase(
        "new-last-night",
        ("gave past lives a 4.5 last night", Tap()),
        (
            at(0, line_says("you logged it tuesday with a 4")),
            at(0, first_reply("edit the old one")),
            at(0, saved_nothing),
            evals.logged("Past Lives", stars=4.5, day=-1, rewatch=True),
        ),
    ),
    GuideCase(
        "log-again-says-so",
        ("log heat",),
        (at(0, line_says("you logged it")), at(0, first_reply("edit the old one")), saved_nothing),
    ),
    GuideCase(
        "row4-remove",
        ("take marty supreme off my best of 2025 list", Tap()),
        (at(0, view_is("list")), at(0, marked_removed("Marty Supreme")), at(0, saved_nothing), evals.list_lacks(185, "Marty Supreme")),
    ),
    GuideCase(
        "row4-remove-far",
        ("take kpop demon hunters off my best of 2025 list", Tap()),
        (at(0, marked_removed("KPop Demon Hunters")), at(0, saved_nothing), evals.list_lacks(185, "KPop Demon Hunters")),
    ),
)

CASES = OLD_WRITES + OLD_READS + SPEC_ROWS + FLOW + MATCHES + REVIEW

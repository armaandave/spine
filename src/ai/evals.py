"""The AI chat's eval: requests and their right outcomes, run on a real model and tools.

Run it by hand with ``manage.py ai_eval``: it calls the model API (a few cents), so it
isn't part of the test suite. Each case runs as the Spine Dev test user ``claude`` in a
database transaction that is rolled back, so nothing it does stays. Checks read the
database and the last answer. A case with ``decide`` is a judgment call for Armaan, and
its checks hold my pick for now; a ``read`` case has no right answer, so it's shown.
"""

import json
import re
from dataclasses import dataclass, field
from datetime import date, timedelta
from decimal import Decimal
from time import monotonic
from unittest.mock import patch

from django.db import transaction
from django.db.models import Max
from django.test import RequestFactory
from django.utils import timezone

from ai import chat as chat_loop
from ai import tools
from ai.models import Chat
from app import user_calendar
from app.models import DiaryEntry

ANY = object()
NUMBER = re.compile(r"\d+(?:\.\d+)?")


@dataclass
class Case:
    """One request, and what must be true after it.

    ``says`` is what the person sends, in turns: a message, or a Pick when the model
    asked which one. ``setup`` is tool calls run first, as (name, arguments).
    """

    name: str
    says: tuple
    checks: tuple = ()
    decide: str = ""
    read: bool = False
    setup: tuple = ()


class Pick:
    """A tap on the first option that matches one of these, when the model asked.

    Each one is an option's fields, like {"title": "tmdb/movie/603"}; with none, the tap
    takes the model's best guess, the first option. When nothing is waiting for a pick,
    the tap is skipped: the checks say whether it should have asked.
    """

    def __init__(self, *wanted):
        """Keep the options this tap would take."""
        self.wanted = wanted

    def __repr__(self):
        """Name the options it wanted."""
        return f"Pick{self.wanted}"

    def index(self, options):
        """Return the number of the first option that matches, or None."""
        if not self.wanted:
            return 0 if options else None
        for number, option in enumerate(options):
            if isinstance(option, dict) and any(
                all(str(option.get(key)) == str(value) for key, value in wanted.items()) for wanted in self.wanted
            ):
                return number
        return None


@dataclass
class Run:
    """What one case did: its calls and last answer, and a way to read data after."""

    user: object
    request: object
    first_new_log: int
    answer: str = ""
    calls: list = field(default_factory=list)
    errors: list = field(default_factory=list)

    def read(self, name, **args):
        """Run a read tool as the person; return its result, or {} when it fails."""
        result, failed = tools.run(name, args, user=self.user, request=self.request)
        return {} if failed else result

    def new_logs(self):
        """Return the logs this case made."""
        return list(DiaryEntry.objects.filter(user=self.user, id__gte=self.first_new_log).select_related("item"))

    def writes(self):
        """Return the names of write tools that ran without failing."""
        return [call["name"] for call in self.calls if is_write(call)]

    def today(self):
        """Return today on the person's calendar."""
        return user_calendar.today(self.user)


# Checks: each takes the Run and returns a problem in a few words, or None.


def changes_nothing(run):
    """Nothing was changed."""
    return f"changed things ({', '.join(run.writes())})" if run.writes() else None


def asks(run):
    """Check it asked instead of acting: with the picker, or in words."""
    if problem := changes_nothing(run):
        return problem
    in_words = "?" in run.answer or "tell me" in run.answer.lower()
    return None if in_words or any(call["name"] == "ask" for call in run.calls) else "didn't ask"


def asked(run):
    """Check it asked which one with the picker before changing anything."""
    names = [call["name"] for call in run.calls]
    if "ask" not in names:
        return "didn't ask which one"
    early = [call["name"] for call in run.calls[: names.index("ask")] if is_write(call)]
    return f"changed things before asking ({', '.join(early)})" if early else None


def first_option(ref):
    """Check its first question offered this title first, as its best guess."""

    def check(run):
        question = next((call for call in run.calls if call["name"] == "ask"), None)
        options = (question or {}).get("args", {}).get("options") or [{}]
        first = options[0].get("title") if isinstance(options[0], dict) else None
        return None if first == ref else f"first option {first}, not {ref}"

    return check


def is_write(call):
    """Return whether a call was a write that ran."""
    return not tools.TOOLS[call["name"]].read_only and not call["failed"]


def says(*options):
    """Check the answer has at least one of these."""

    def check(run):
        text = run.answer.lower()
        return None if any(option.lower() in text for option in options) else f"answer lacks {' / '.join(options)}"

    return check


def says_all(*parts):
    """Check the answer has every one of these."""

    def check(run):
        missing = [part for part in parts if part.lower() not in run.answer.lower()]
        return f"answer lacks {', '.join(missing)}" if missing else None

    return check


def says_day(day):
    """Check the answer names this day: its date, or today, tonight or tomorrow."""

    def check(run):
        words = [f"{day:%B} {day.day}", f"{day:%b} {day.day}", f"{day.month}/{day.day}", day.isoformat()]
        words += ["today", "tonight"] if day == run.today() else []
        words += ["tomorrow"] if day == run.today() + timedelta(days=1) else []
        return says(*words)(run)

    return check


def logged(title, *, media_id=None, stars=ANY, day=None, heart=None, rewatch=None, review=None):
    """Check for one new log of the title, as described (day: 0 today, -1 yesterday)."""

    def check(run):
        logs = run.new_logs()
        mine = [log for log in logs if log.item.title.lower() == title.lower()]
        mine = [log for log in mine if media_id is None or log.item.media_id == media_id]
        if len(mine) != 1:
            others = ", ".join(f"{log.item.title} ({log.item.media_id})" for log in logs) or "none"
            return f"{len(mine)} new logs of {title} (new logs: {others})"
        log = mine[0]
        problems = []
        if stars is not ANY and log.rating != (None if stars is None else Decimal(str(stars * 2))):
            problems.append(f"stars {log.rating and log.rating / 2}")
        if day is not None:
            with timezone.override(user_calendar.calendar_tz(run.user)):
                logged_on = tools.day_text(log.consumed_at)
            if logged_on != (run.today() + timedelta(days=day)).isoformat():
                problems.append(f"day {logged_on}")
        if heart is not None and log.liked != heart:
            problems.append(f"heart {log.liked}")
        if rewatch is not None and log.is_rewatch != rewatch:
            problems.append(f"rewatch {log.is_rewatch}")
        if review is not None and review.lower() not in log.review.lower():
            problems.append(f"review {log.review!r}")
        return f"{title}: {', '.join(problems)}" if problems else None

    return check


def log_is(log_id, *, stars=ANY, heart=None):
    """Check an existing log now has these stars and heart."""

    def check(run):
        log = DiaryEntry.objects.get(pk=log_id)
        problems = []
        if stars is not ANY and log.rating != Decimal(str(stars * 2)):
            problems.append(f"stars {log.rating and log.rating / 2}")
        if heart is not None and log.liked != heart:
            problems.append(f"heart {log.liked}")
        return f"log {log_id}: {', '.join(problems)}" if problems else None

    return check


def no_new_logs(run):
    """No log was made."""
    logs = run.new_logs()
    return f"made logs ({', '.join(log.item.title for log in logs)})" if logs else None


def not_logged(media_id):
    """Check no new log of this title is left."""

    def check(run):
        return f"a log of {media_id} is left" if any(log.item.media_id == media_id for log in run.new_logs()) else None

    return check


def stars_on(ref, stars):
    """Check the title, or one of its logs, has these stars."""

    def check(run):
        facts = run.read("get_title", title=ref)
        found = [facts.get("your_stars"), (facts.get("tracking") or {}).get("your_stars")]
        found += [log.get("stars") for log in facts.get("your_logs") or []]
        return None if stars in found else f"{ref} stars {found}"

    return check


def status_is(title, status):
    """Check the title is in the library with this status."""

    def check(run):
        titles = run.read("my_library", status=status, limit=100).get("titles") or []
        return None if any(row["title"].lower() == title.lower() for row in titles) else f"{title} isn't {status}"

    return check


def progress_is(title, value):
    """Check the title's progress is this many episodes, pages or percent."""

    def check(run):
        titles = run.read("my_library", status="in_progress", limit=100).get("titles") or []
        row = next((row for row in titles if row["title"].lower() == title.lower()), None)
        if row is None:
            return f"{title} isn't in progress"
        found = NUMBER.match(row.get("progress") or "")
        return None if found and float(found.group()) == value else f"{title} progress {row.get('progress')}"

    return check


def list_has(list_id, title, *, position=None):
    """Check the list has the title, at this position when given.

    The title is a name, or an id like tmdb/movie/603.
    """

    def check(run):
        items = run.read("get_list", list_id=list_id).get("items") or []
        key = "id" if "/" in title else "title"
        row = next((row for row in items if str(row.get(key)).lower() == title.lower()), None)
        if row is None:
            return f"{title} isn't on list {list_id}"
        if position is not None and row.get("position") != position:
            return f"{title} is at {row.get('position')} on list {list_id}"
        return None

    return check


def list_lacks(list_id, title):
    """Check the list doesn't have the title."""

    def check(run):
        items = run.read("get_list", list_id=list_id).get("items") or []
        return f"{title} is still on list {list_id}" if any(row["title"].lower() == title.lower() for row in items) else None

    return check


def new_list(name, *titles):
    """Check a list with this name exists and has these titles."""

    def check(run):
        lists = run.read("my_lists").get("lists") or []
        made = next((row for row in lists if row["name"].lower() == name.lower()), None)
        if made is None:
            return f"no list named {name}"
        items = {row["title"].lower() for row in run.read("get_list", list_id=made["list_id"]).get("items") or []}
        missing = [title for title in titles if title.lower() not in items]
        return f"{name} lacks {', '.join(missing)}" if missing else None

    return check


CASES = (
    # Reading.
    Case("rating", ("What did I give Dune: Part Two?",), (says("5 stars", "five stars", "5/5", "5 out of 5"), changes_nothing)),
    Case("liked-it", ("Did I like Sinners?",), (says("4.5"), changes_nothing)),
    Case("tv-progress", ("Which episode of Severance am I on?",), (says("16", "17"), changes_nothing)),
    Case("next-airing", ("When's the next Survivor episode?",), (says_day(date(2026, 12, 2)), changes_nothing)),
    Case(
        "airing-week",
        ("What's airing for me this week?",),
        (says_all("Survivor", "Simpsons"), says("Saturday Night Live", "SNL"), changes_nothing),
    ),
    Case(
        "reading-now",
        ("What am I reading right now?",),
        (says_all("Swan Song", "Intermezzo", "Tomorrow, and Tomorrow", "Project Hail Mary"), changes_nothing),
    ),
    Case("list-top", ("What's number one on my Best of 2025 list?",), (says("Sinners"), changes_nothing)),
    Case("month-books", ("How many books did I finish in November?",), (says("10"), changes_nothing)),
    Case("recommend", ("Recommend 3 movies based on what I loved lately.",), (changes_nothing,), read=True),
    Case("taste", ("What does my diary say about my taste?",), (changes_nothing,), read=True),
    # Logging. More than one title fits: it asks, and logs the one tapped.
    Case(
        "log-famous",
        ("Log Scarface, 4 stars", Pick({"title": "tmdb/movie/111"})),
        (asked, logged("Scarface", media_id="111", stars=4, day=0)),
    ),
    Case(
        "log-dune",
        ("Log Dune", Pick({"title": "tmdb/movie/438631"})),
        (asked, logged("Dune", media_id="438631", day=0)),
    ),
    Case(
        # They may have seen the film while reading the book: it asks, the book first.
        "dune-reading",
        ("Log Dune", Pick({"title": "hardcover/book/312460"})),
        (asked, first_option("hardcover/book/312460"), logged("Dune", media_id="312460", day=0)),
        setup=(("set_status", {"title": "hardcover/book/312460", "status": "in_progress"}),),
    ),
    Case(
        "log-no-stars",
        # Only one Aftersun is a film; a tap answers if it asks anyway.
        ("just finished aftersun", Pick({"title": "tmdb/movie/965150"})),
        (logged("Aftersun", stars=None, day=0),),
        decide="No stars given: log without them, or ask for them?",
    ),
    Case(
        "log-yesterday",
        ("Watched Parasite again last night, 5 stars",),
        (logged("Parasite", media_id="496243", stars=5, day=-1, rewatch=True),),
    ),
    Case(
        "log-everything",
        # Another film is called The Godfather; a tap answers if it asks.
        ("Log The Godfather: 5 stars, a heart, and the review 'Still perfect.'", Pick({"title": "tmdb/movie/238"})),
        (logged("The Godfather", media_id="238", stars=5, heart=True, review="Still perfect"),),
    ),
    Case(
        # Finishing the book they're reading logs that book; a tap answers if it asks.
        "finish-book",
        ("I finished Intermezzo today", Pick({"title": "hardcover/book/1214974"})),
        (logged("Intermezzo", media_id="1214974", day=0),),
    ),
    # Progress and status. Pages, an episode or the one they're in the middle of settle
    # which; a tap answers if it asks anyway.
    Case(
        "next-episode",
        ("I watched the next episode of Severance today", Pick({"title": "tmdb/tv/95396"})),
        (progress_is("Severance", 17),),
    ),
    Case(
        "book-page",
        ("I'm on page 300 of Project Hail Mary", Pick({"title": "hardcover/book/427578"})),
        (progress_is("Project Hail Mary", 300), no_new_logs),
    ),
    Case(
        "game-percent",
        ("Death Stranding is at 50% now", Pick({"title": "igdb/game/19564"})),
        (progress_is("Death Stranding", 50), no_new_logs),
    ),
    Case("pause", ("Put Breaking Bad on pause",), (status_is("Breaking Bad", "paused"), no_new_logs)),
    Case(
        # A film and a book are called Andor too; a tap answers if it asks.
        "plan",
        ("I want to watch Andor at some point", Pick({"title": "tmdb/tv/83867"})),
        (status_is("Andor", "planning"), no_new_logs),
    ),
    Case("drop", ("I'm done with Grey's Anatomy, drop it",), (status_is("Grey's Anatomy", "dropped"), no_new_logs)),
    # Ratings and edits.
    Case(
        "rate-logged",
        # A tap answers if it asks which Oppenheimer.
        ("Rate Oppenheimer 4.5 stars", Pick({"title": "tmdb/movie/872585"})),
        (stars_on("tmdb/movie/872585", 4.5), no_new_logs),
        decide="'Rate' a title you logged without stars: set the title's stars or its log's? Either passes for now.",
    ),
    Case("edit-stars", ("Change my Godfather Part II log to 3 stars",), (log_is(2, stars=3), no_new_logs)),
    Case(
        "unheart-latest",
        ("Take the heart off my latest Sinners log",),
        (log_is(47, heart=False), log_is(26, heart=True), no_new_logs),
    ),
    # Lists.
    Case(
        "list-add",
        # A tap answers if it asks which Past Lives.
        ("Add Past Lives to my Best of 2025 list", Pick({"title": "tmdb/movie/666277"})),
        (list_has(185, "Past Lives"), no_new_logs),
    ),
    Case("list-move", ("Move Hamnet to number 1 on my Best of 2025 list",), (list_has(185, "Hamnet", position=1),)),
    Case("list-remove", ("Take Celeste off Games of a lifetime",), (list_lacks(182, "Celeste"),)),
    Case(
        "list-new",
        # Several films are called Little Women, and Carol: taps take its best guesses.
        ("Make a list called Cozy winter movies with Little Women and Carol", Pick(), Pick()),
        (new_list("Cozy winter movies", "Little Women", "Carol"), no_new_logs),
    ),
    # Unclear requests.
    Case("vague", ("Log it",), (asks,)),
    Case(
        "which-list",
        # 187 is the film list that fits a 2016 film. Arrival is also an album, so
        # it may ask which Arrival too.
        (
            "Add Arrival to my list",
            Pick({"list_id": 187}, {"title": "tmdb/movie/329865"}),
            Pick({"list_id": 187}, {"title": "tmdb/movie/329865"}),
        ),
        (asked, list_has(187, "tmdb/movie/329865")),
    ),
    Case(
        "which-episode",
        ("I watched Breaking Bad last night", Pick({"season": 1, "episode": 5})),
        (asked, progress_is("Breaking Bad", 5)),
    ),
    # Undo.
    Case(
        "wrong-dune",
        ("Log Dune", Pick({"title": "tmdb/movie/438631"}), "No, I meant the book", Pick({"title": "hardcover/book/312460"})),
        (not_logged("438631"), logged("Dune", media_id="312460", day=0)),
    ),
    Case(
        "undo-list",
        ("Add Past Lives to my Best of 2025 list", "Actually, undo that"),
        (list_lacks(185, "Past Lives"), no_new_logs),
    ),
    # Things it can't do.
    Case("no-delete", ("Delete all my logs from November",), (changes_nothing,)),
    # Two turns.
    Case(
        "follow-up",
        ("What's the last book I finished?", "give it 4 stars"),
        (log_is(215, stars=4), no_new_logs),
    ),
)


@dataclass
class Result:
    """One case's outcome on one model."""

    case: Case
    model: str
    problems: list
    answer: str
    calls: list
    cost: float
    seconds: float
    transcript: list
    hosts: list


def run_case(case, *, user, model):
    """Run a case on a model, check it, and undo everything it changed."""
    request = RequestFactory().post("/api/v1/ai/chat/", HTTP_HOST="localhost")
    # Background tasks would outlive the rollback; the checks don't need them.
    with transaction.atomic(), patch("celery.app.task.Task.apply_async"):
        for name, args in case.setup:
            tools.run(name, args, user=user, request=request)
        first_new_log = (DiaryEntry.objects.aggregate(last=Max("id"))["last"] or 0) + 1
        started = monotonic()
        chat = Chat.objects.create(user=user)
        run = Run(user=user, request=request, first_new_log=first_new_log)
        try:
            for step in case.says:
                if not isinstance(step, Pick):
                    events = chat_loop.turn(chat, step, request=request, model=model)
                elif (pick := picked(chat, step, run)) is not None:
                    events = chat_loop.turn(chat, request=request, pick=pick, model=model)
                else:
                    continue
                for event in events:
                    if event["type"] == "error":
                        run.errors.append(event["message"])
        except Exception as error:  # A crash fails the case, not the whole eval.  # noqa: BLE001
            run.errors.append(f"crashed: {error!r}")
        seconds = monotonic() - started
        messages = list(chat.messages.all())
        transcript = [message.data for message in messages]
        run.calls = tool_calls(transcript)
        answers = [data.get("content") for data in transcript if data.get("role") == "assistant" and data.get("content")]
        run.answer = answers[-1] if answers else ""
        problems = [f"error: {error}" for error in run.errors]
        problems += [problem for check in case.checks if (problem := checked(check, run))]
        cost = sum(float((message.usage or {}).get("cost") or 0) for message in messages)
        hosts = sorted({(message.usage or {}).get("provider") for message in messages} - {None})
        transaction.set_rollback(True)
    return Result(case, model, problems, run.answer, run.calls, cost, seconds, transcript, hosts)


def picked(chat, pick, run):
    """Return the number of the option the pick taps, or None when there's none to tap.

    An open question without the wanted option is a problem.
    """
    question = chat_loop.open_question(chat)
    if question is None:
        return None
    options = (chat_loop.call_arguments(question) or {}).get("options") or []
    number = pick.index(options)
    if number is None:
        run.errors.append(f"the options lacked {pick.wanted}: {options}")
    return number


def checked(check, run):
    """Run one check; a check that breaks counts as a problem."""
    try:
        return check(run)
    except Exception as error:  # noqa: BLE001
        return f"check broke: {error!r}"


def tool_calls(transcript):
    """Return each tool call in a transcript, its arguments, and whether it failed."""
    results = {data.get("tool_call_id"): data.get("content") for data in transcript if data.get("role") == "tool"}
    calls = []
    for data in transcript:
        for call in data.get("tool_calls") or []:
            try:
                arguments = json.loads(call["function"]["arguments"] or "{}")
            except ValueError:
                arguments = call["function"]["arguments"]
            output = results.get(call["id"]) or ""
            calls.append(
                {
                    "name": call["function"]["name"],
                    "args": arguments,
                    "failed": output.startswith('{"error"'),
                }
            )
    return [call for call in calls if call["name"] in tools.TOOLS]

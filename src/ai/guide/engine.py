"""One exchange with the guide, from what they said to the end of his answer, as events.

The tool model reads and changes the diary round by round. A turn ends in one of three
ways: a change he proposes (dry-run, shown as a card, saved only by the green check), an
answer or suggestions (what he holds is filled in from the database), or a question. His
line is written by the voice model from the facts, or picked from presets when a change
waits, so the card and the check arrive right after the dry run. While the tool model
works, replies that steer a suggestion are shown at once (steer.py).
"""

import json
import logging
import re
from concurrent.futures import FIRST_COMPLETED, wait
from datetime import date
from time import monotonic, sleep, time

from django.conf import settings
from django.db import IntegrityError, transaction
from django.utils import timezone

from ai import chat as chat_loop
from ai import model_api, tools
from ai.guide import (
    counts,
    days,
    facts,
    failures,
    history,
    notes,
    opening,
    prefetch,
    prompt,
    proposals,
    replies,
    steer,
    their_lists,
    thread,
    toolset,
    typed,
    voice,
    why,
)
from ai.guide.scene import Scene, is_empty, plain
from ai.models import Chat, ChatMessage, Turn
from ai.tools import title_id
from api.serializers.common import find_item
from app import user_calendar
from app.db_threads import give_back_connections
from app.models import Item
from app.providers import services as provider_services

logger = logging.getLogger(__name__)

# Seconds a turn has for the tool model and what it runs; then he has lost his thought.
TURN_LIMIT = 25.0
# The fewest seconds his line gets when the rest of the turn took that long.
LINE_LEAST = 3.0
# Most characters of his first try that the second try is shown.
SECOND_TRY_SHOWS = 200
# Most rounds of tool calls in one turn; a model stuck in a loop stops here.
MAX_ROUNDS = 6
# Most reads one round runs, and most changes it proposes together.
MOST_READS = 10
MOST_CHANGES = 40
# Seconds before the tool model is asked again after it turned an ask down.
RETRY_AFTER = 0.3
TOO_MANY_STEPS = failures.TANGLED
# What the tool model is told, once, when it ends in words a turn that has something to
# show: titles it read, what it showed the first time they asked this, or a number.
CALL_AGAIN = (
    "They see only what a tool shows them, never your words. End this turn with a tool: answer, holding what you read; "
    "ask, with the titles they can tap; or first the read this needs, then answer. What they asked before is shown again "
    "every time, even when the answer is the same, and a number comes from a read of this turn. If there really is "
    "nothing to show, say the same again."
)
# How many of their latest turns are looked through for the same ask.
ASKED_BACK = 60
# Words that ask which one they mean, which posters to tap do better.
WHICH_ONE = re.compile(r"\b(?:which|you mean)\b[^.!?]*\?", re.IGNORECASE)
CHANGE_ENDS = "Not run: a change you proposed ends the turn by itself."
READ_FIRST = (
    "Not run: you read in this same round, so you hadn't seen what it found. "
    "Now call every change their message needs, all together, with these: {again}."
)
TOO_MANY_READS = f"Not run: {MOST_READS} reads are the most in one round. Ask again for what you still need."
TOO_MANY_CHANGES = f"Not run: {MOST_CHANGES} changes are the most in one round. Propose that many, and say the rest comes after."
GUESS_FIRST = "Not run: another change in this round has to be asked about first."
ONE_ENDING = "Not run: a turn ends with one tool."
WHICH_DAY = "Not run: they only pointed toward a day, so he asks which one first. Nothing more to do this turn."
# What the tool model is told when it takes a title for a name that isn't its own.
ANOTHER_TITLE = "Not run: {title} isn't the title they typed. "
TAKE_THAT = toolset.CALLED_THAT + " Call every change again with it."
LOOKED_FOR = 'They typed "{typed}", which is searched for you below: take the title called that, and call every change again with it.'
CANT_TELL = 'Nothing found is called "{typed}", so he asks them. Nothing more to do this turn.'
NOT_FOUND = 'they typed "{typed}", and you can\'t find anything called that. say so plainly, and ask for one more thing about it, like the year or who is in it.'
NOT_PROPOSED = "Nothing was proposed, because {tool} failed. Fix that and call every change again."
PROPOSED = '{"proposed": true, "note": "Shown. It waits for their green check: your turn is over."}'
LATER = '{"later": true, "note": "Not on this card, so not saved by its check. He says the rest comes after: call it again when they ask for it."}'
# What a turn's trace is kept for, with settings.AI_GUIDE_TRACE off: the turns after it.
KEPT_TRACE = ("day", "later", "reaction_at")
# The fields of a turn the engine fills in, saved together when the turn ends.
TURN_FIELDS = ("said", "line", "after", "view", "held_ids", "held_stars", "replies", "state", "media_type", "calls", "done", "trace")
# The tool model doesn't think first: its moves are plain, and a round is faster.
TOOL_REASONING = {"enabled": False}
# What the voice is told they asked, when a plain ask for a suggestion runs in code.
ASKED_TO = {
    "watch": "they asked what to watch.",
    "read": "they asked what to read.",
    "play": "they asked what to play.",
    "listen": "they asked what to listen to.",
}
# What he says when his own words can't be written.
STAND_INS = {"answer": "here", "suggest": "try these", "ask": "which one?", "nothing": "i'm here."}
# What he says when he asks which day and his own words can't be written.
WHICH_DAY_STAND_IN = "which day?"


def alike(text):
    """Return a message as its words alone, so one asked twice reads the same."""
    return re.sub(r"\W+", " ", (text or "").lower()).strip()


def guide_chat(user):
    """Return the person's guide chat, making it the first time.

    Two first calls at once make one chat, not two.
    """
    chat = Chat.objects.filter(user=user, is_guide=True).first()
    if chat is not None:
        return chat
    try:
        with transaction.atomic():
            return Chat.objects.create(user=user, is_guide=True)
    except IntegrityError:
        return Chat.objects.get(user=user, is_guide=True)


def converse(user, request, *, text=None, asked=None, pick=None, media_type=None, greeting=None):
    """Answer a message, or a pick from the last question; yield events for the app.

    ``asked`` is the turn whose question ``pick`` answers. A turn that doesn't reach its
    end is deleted, so the thread never shows half of one.
    """
    chat = guide_chat(user)
    original = None
    if pick is not None:
        refused, said, answer = history.take_pick(chat, asked, pick)
        original = history.said_in(asked)
    else:
        refused, said, answer = None, text, history.close_question(chat)
    if refused:
        yield {"type": "error", "message": refused}
        return
    proposals.drop_waiting(chat)
    turn = Turn.objects.create(chat=chat, said=said, media_type=media_type or "")
    try:
        # Their pick belongs to this turn: if it fails, the question is still open.
        if answer is not None:
            ChatMessage.objects.create(chat=chat, turn=turn, data=answer)
        yield {"type": "turn", "id": turn.pk}
        exchange = Exchange(user, request, chat, turn, text=text, answer=answer, greeting=greeting, original=original)
        yield from exchange.run()
    except Exception:
        # Whatever broke, the app gets a line in his words and the turn goes.
        logger.exception("The guide's turn failed")
        Turn.objects.filter(pk=turn.pk).delete()
        yield {"type": "error", "message": failures.LOST}
    finally:
        if not Turn.objects.filter(pk=turn.pk, done=True).exists():
            Turn.objects.filter(pk=turn.pk).delete()


class Exchange:
    """The work of one turn: the model's rounds, what they run, how it ends."""

    def __init__(self, user, request, chat, turn, *, text, answer, greeting, original=None):
        """Get ready to answer ``turn``, made for ``text`` (or for a pick).

        ``answer`` is the result that closes the question this turn takes up, if any,
        and ``original`` what they said that the question was about.
        """
        self.user = user
        self.chat = chat
        self.turn = turn
        self.text = text
        self.answer = answer
        self.greeting = greeting
        # The words that tell a change's day: a pick goes on with what they first said.
        self.pointing = text or original or ""
        self.media_type = turn.media_type or None
        self.scene = Scene(user, request)
        self.memory = toolset.Memory(
            self.scene,
            offered=history.offered(chat),
            said=text or "",
            weeks=days.weeks(user_calendar.today(user)),
            picked=self.media_type,
        )
        self.recent = history.recent_lines(chat, exclude=turn)
        self.started = monotonic()
        self.deadline = self.started + TURN_LIMIT
        self.calls = []
        # The lists the model's calls named, for a turn that ends in words about one.
        self.lists_named = []
        # The lists their own words name.
        self.lists_said = their_lists.named(user, text)
        # The replies that steered a suggestion while he thought, if any were shown.
        self.steered = []
        # The names they typed that the model was told it had another title for.
        self.corrected = set()
        # What the model answered in words, when it was told to call a tool instead.
        self.told = None
        self.trace = {"rounds": [], "tools": [], "usage": []}

    def run(self):
        """Yield the turn's events: the tool model's rounds, then how the turn ended."""
        messages = self.start_messages()
        quick = self.steering()
        if (yield from self.moves_in_code(messages, quick)):
            return
        # A change the code tried for them, and couldn't make, counts as a call.
        ran = "at_once" in self.trace
        for _ in range(MAX_ROUNDS):
            if self.superseded():
                yield {"type": "error", "message": failures.LOST}
                return
            future = steer.POOL.submit(self.model_round, messages)
            try:
                reply = yield from self.wait_for(future, quick)
            except model_api.ModelError as error:
                yield from self.end_without_reply(failures.for_model(error), messages)
                return
            quick = None
            if not reply.text and not reply.tool_calls:
                yield from self.end_without_reply(failures.LOST, messages)
                return
            message = reply.message()
            ChatMessage.objects.create(chat=self.chat, turn=self.turn, data=message, model=reply.model, usage=reply.usage)
            messages.append(message)
            if reply.tool_calls:
                ran = True
                ended = yield from self.run_round(reply.tool_calls, messages)
            else:
                ended = yield from self.take_words(reply.text, messages, ran=ran)
            if ended:
                return
        yield from self.end_without_reply(TOO_MANY_STEPS, messages)

    def take_words(self, text, messages, *, ran):
        """Take an answer in words, which show nothing; return if the turn ended.

        A question about titles becomes the posters to tap. With something to show, the
        model is told once to call the tool, and words again end the turn.
        """
        question = self.question_in(text)
        if question is not None and (yield from self.call_in_code(question, messages)):
            return True
        if self.told is None and self.left_unshown(ran=ran):
            self.told = text
            messages.append({"role": "user", "content": CALL_AGAIN})
            return False
        yield from self.end_with_words(text, messages)
        return True

    def end_without_reply(self, message, messages):
        """End the turn when the model gave no more: with the words it had, if any."""
        if self.told is None:
            yield {"type": "error", "message": message}
        else:
            yield from self.end_with_words(self.told, messages)

    def left_unshown(self, *, ran):
        """Return whether a turn that ends in words has something it should show.

        That is the titles its last read found, unless the card of one their words name
        shows anyway, and with nothing read: what was shown when they asked the same
        before, and a number, which he never says from memory.
        """
        if self.memory.found is not None:
            return self.held_for_words() is None
        return not ran and (self.asked_before() or "how many" in alike(self.text))

    def question_in(self, words):
        """Return the `ask` for words that ask which title they mean, or None.

        The titles are the ones he knows of by name: what they're in the middle of, and
        what was found this turn. Told to call `ask`, the model asked in words again.
        """
        if not WHICH_ONE.search(words):
            return None
        middle = opening.recent_in_progress(self.user, prompt.IN_PROGRESS_LIMIT, media_type=self.media_type)
        names = {f"{item.source}/{item.media_type}/{item.media_id}": item.shown_title for item in middle}
        names |= {key: notes.title_of(row) for key, row in self.memory.rows.items()}
        options = [{"title": key} for key, name in names.items() if re.search(rf"(?<!\w){re.escape(name)}(?!\w)", words)]
        if len(options) < 2:
            return None
        return prefetch.call_for(toolset.ASK, {"question": words, "options": options[: tools.ASK_LIMIT]}, self.turn.pk, "which")

    def asked_before(self):
        """Return whether they said these same words before and were shown something.

        One word alone ("yes", "saturday") answers him: it is no ask of its own.
        """
        said = alike(self.text)
        shown = Turn.objects.filter(chat=self.chat, view__isnull=False).exclude(pk=self.turn.pk)
        return " " in said and any(alike(text) == said for text in shown.order_by("-pk").values_list("said", flat=True)[:ASKED_BACK])

    def moves_in_code(self, messages, quick):
        """Make in code the moves a plain message settles; return if the turn ended."""
        if self.answer is not None:
            return False
        if (yield from self.day_at_once(messages)) or (yield from self.reply_at_once(messages)):
            return True
        if (yield from self.when_at_once(messages)) or (yield from self.lists_at_once(messages)):
            return True
        first = prefetch.plan(self.text, user_calendar.today(self.user))
        if first is None:
            return False
        if first.tool == "suggest":
            return (yield from self.suggest_at_once(first, messages, quick))
        self.memory.plain = first.args["query"]
        self.search_at_once(first, messages)
        return (yield from self.call_at_once(first, messages))

    def day_at_once(self, messages):
        """Make the changes a "which day?" waited on once they say it; return if done.

        What they tap or type is the day of the logs he held back, which are proposed
        as they were, with that day. Anything that isn't a day goes to the model.
        """
        pending = history.pending_day(self.chat, exclude=self.turn)
        if pending is None or not self.text:
            return False
        today = user_calendar.today(self.user)
        asked = date.fromisoformat(pending.get("asked", today.isoformat()))
        day = days.answered(self.text, [date.fromisoformat(day) for day in pending["days"]], today, asked)
        if day is None:
            return False
        held = [{**call, "args": {**({"date": day.isoformat()} if call["tool"] == "log" else {}), **call["args"]}} for call in pending["calls"]]
        return (yield from self.propose_held(held, "day", messages))

    def reply_at_once(self, messages):
        """Propose what a reply under the last save asks for; return if the turn ended.

        "and the rest" and "undo that" are his own words, and what they mean is known.
        """
        held = history.asked_after_save(self.chat, (self.text or "").strip().lower(), exclude=self.turn)
        return bool(held) and (yield from self.propose_held(held, "reply", messages))

    def propose_held(self, held, why, messages):
        """Propose the changes an earlier turn held back; return if the turn ended.

        They were read and checked against what they said then, so they run as they are.
        """
        calls = [prefetch.call_for(one["tool"], one["args"], self.turn.pk, str(number)) for number, one in enumerate(held)]
        asked = {"role": "assistant", "content": None, "tool_calls": calls}
        ChatMessage.objects.create(chat=self.chat, turn=self.turn, data=asked, model="code")
        messages.append(asked)
        self.trace["at_once"] = why
        results = {}
        proposed = self.propose([{**one, "id": call["id"]} for one, call in zip(held, calls, strict=True)], results)
        self.save_results(calls, results, messages)
        return (yield from self.end_round(proposed))

    def when_at_once(self, messages):
        """Answer "which month" or "which year" under a count in code; return if done.

        The count is read again, as the model would, and the months (or years) it had
        are the facts, with nothing held: the wall is already above. The model is left
        out: it showed the wall again, and the line then had to say the count, not the
        month. Typed in other words than the reply's, it goes to the model as usual.
        """
        text = (self.text or "").strip().lower().rstrip("?. ")
        args = history.last_count(self.chat, exclude=self.turn, offered=text) if text in replies.WHEN else None
        if args is None:
            return False
        call = prefetch.call_for("count", args, self.turn.pk)
        output, failed = self.run_tool(call)
        said = None if failed else counts.when_facts(output, user_calendar.today(self.user), args.get("type"))
        if said is None:
            return False
        self.save_first(call, output, messages, failed=False)
        chips = replies.as_replies(replies.after_when(args.get("type")))
        yield from self.end_with_finish(toolset.Finish(kind="nothing", facts=said, replies=chips))
        return True

    def lists_at_once(self, messages):
        """Answer "how many lists do i have" or "my lists" in code; return if done.

        The model counts the rows for itself ("seven lists" of nine), and asked again
        it answers from the thread. The number is the one their profile has.
        """
        if not their_lists.asks_for_all(self.text):
            return False
        call = prefetch.call_for("my_lists", {}, self.turn.pk)
        output, failed = self.run_tool(call)
        if failed:
            return False
        self.save_first(call, output, messages, failed=False)
        yield from self.end_with_finish(toolset.all_lists(self.scene, output))
        return True

    def suggest_at_once(self, first, messages, quick):
        """Answer a plain ask for a suggestion in code; return whether the turn ended.

        The steering replies show first, as they do while the model thinks. When
        nothing fits, the model takes over, and says so in words.
        """
        due = quick.due() if quick is not None else None
        if due is not None:
            self.steered = due
            yield {"type": "replies", "replies": due, "steer": True}
        args = {**first.args, "facts": ASKED_TO.get(first.args.get("to"), "")}
        call = prefetch.call_for("suggest", args, self.turn.pk)
        output, failed = self.run_tool(call)
        if failed:
            return False
        self.save_first(call, output, messages, failed=False)
        yield from self.end_with_finish(self.memory.finish)
        return True

    def search_at_once(self, first, messages):
        """Run the search the model would ask for first, and hand it the result."""
        call = prefetch.call_for(first.tool, first.args, self.turn.pk)
        output, failed = self.run_tool(call)
        self.save_first(call, output, messages, failed=failed)

    def call_at_once(self, first, messages):
        """Make in code the call a plain message's search settles; return if it ended.

        A log of the film it names is proposed, and a "have i seen" of the title it
        names is answered. When the search didn't settle which title it is, or the
        call fails, the model takes over from what was done, as it would have.
        """
        today = user_calendar.today(self.user)
        call = prefetch.settled_call(first, self.memory, today, self.turn.pk)
        return call is not None and (yield from self.call_in_code(call, messages))

    def call_in_code(self, call, messages):
        """Make a call the model would have, as a round; return if the turn ended."""
        asked = {"role": "assistant", "content": None, "tool_calls": [call]}
        ChatMessage.objects.create(chat=self.chat, turn=self.turn, data=asked, model="code")
        messages.append(asked)
        self.trace["at_once"] = call["function"]["name"]
        return (yield from self.run_round([call], messages))

    def save_first(self, call, output, messages, *, failed):
        """Keep a call made in code, and its result, as if the model had made it."""
        asked = {"role": "assistant", "content": None, "tool_calls": [call]}
        answered = {"role": "tool", "tool_call_id": call["id"], "content": chat_loop.result_text(output, failed)}
        ChatMessage.objects.create(chat=self.chat, turn=self.turn, data=asked, model="code")
        ChatMessage.objects.create(chat=self.chat, turn=self.turn, data=answered)
        messages.extend([asked, answered])
        self.trace["first"] = call["function"]["name"]

    def steering(self):
        """Return the replies that steer a suggestion while he thinks, if it is one."""
        if not self.text:
            return None
        zone = user_calendar.calendar_tz(self.user)
        last = f"{self.recent[-1][0]} / {self.recent[-1][1]}" if self.recent else None
        return steer.start(self.text, self.media_type, timezone.now().astimezone(zone).hour, last)

    def start_messages(self):
        """Return what the tool model reads: the rules, the thread, and their words."""
        lines = prompt.in_progress_lines(self.scene, media_type=self.media_type)
        holding = history.holding(self.chat, exclude=self.turn)
        system = prompt.system_blocks(
            self.user,
            in_progress=lines,
            media_type=self.media_type,
            greeting=self.greeting,
            holding=holding,
            lists=their_lists.told(self.lists_said),
        )
        messages = [*system, *history.history(self.chat, exclude=self.turn)]
        if self.answer is not None:
            messages.append(self.answer)
        if self.text is not None:
            said = {"role": "user", "content": self.text}
            ChatMessage.objects.create(chat=self.chat, turn=self.turn, data=said)
            messages.append(said)
        return messages

    def model_round(self, messages):
        """Ask the tool model for its next move, beside the turn; return its Reply.

        A model that turns the ask down (a limit upstream, a dropped connection) is
        asked once more: one hiccup shouldn't lose a whole message. With no key, or no
        credit left on it, nothing would change.
        """
        started = monotonic()
        try:
            reply = self.ask_tool_model(messages)
        except model_api.ModelError as error:
            if isinstance(error, model_api.NoModelError) or self.time_left() <= RETRY_AFTER:
                raise
            sleep(RETRY_AFTER)
            reply = self.ask_tool_model(messages)
        self.trace["rounds"].append(round((monotonic() - started) * 1000))
        self.trace["usage"].append(reply.usage)
        return reply

    def ask_tool_model(self, messages):
        """Make one ask of the tool model, and return its whole Reply."""
        stream = model_api.stream(
            messages,
            toolset.definitions(),
            client=model_api.warm_client(),
            deadline=self.deadline,
            usage={"include": True},
            reasoning=TOOL_REASONING,
        )
        return model_api.collect(stream)

    def time_left(self):
        """Return the seconds this turn still has for the model and what it runs."""
        return self.deadline - monotonic()

    def wait_for(self, future, quick):
        """Wait for the model's reply, showing the steering replies when due.

        The wait is most of a turn, so no database connection is held for it, and it
        ends with the turn's time even when the model's host never lets go.
        """
        give_back_connections()
        while True:
            due = quick.due() if quick is not None else None
            if due is not None:
                self.steered = due
                yield {"type": "replies", "replies": due, "steer": True}
            if future.done():
                break
            left = self.time_left()
            if left <= 0:
                future.cancel()
                raise model_api.ModelError(model_api.NO_ANSWER)
            waiting = quick is not None and quick.waiting
            timeout = min(left, quick.time_left()) if waiting else left
            wait([future, *(quick.futures if waiting else [])], timeout=timeout, return_when=FIRST_COMPLETED)
        if quick is not None:
            quick.cancel()
        return future.result()

    # Running what the model asked for.

    def run_round(self, calls, messages):
        """Run one round's tool calls, saving their results; return if the turn ends."""
        self.lists_named += [number for call in calls if (number := self.list_of(call)) is not None]
        results = {}
        reads, writes, endings = self.sort_calls(calls, results)
        question = next((call for call in endings if call["function"]["name"] == toolset.ASK), None)
        if question is not None:
            return (yield from self.run_question(question, calls, results, messages))
        for number, call in enumerate(reads):
            results[call["id"]] = self.run_tool(call) if number < MOST_READS and self.time_left() > 0 else (TOO_MANY_READS, True)
        if reads and (writes or endings):
            # What a change needs is what the reads found, which the model hasn't seen.
            again = ", ".join(f"{call['function']['name']}({call['function']['arguments']})" for call in writes)
            for call in (*writes, *endings):
                results[call["id"]] = (READ_FIRST.format(again=again or "your answer"), True)
            self.save_results(calls, results, messages)
            return False
        changes = self.read_changes(writes, results)
        if changes is None:
            self.run_endings(endings, results, blocked=True)
            self.save_results(calls, results, messages)
            return False
        another = self.another_title(changes)
        if another is not None:
            return (yield from self.go_by_their_words(*another, calls, results, messages))
        left_open = self.days_left_open(changes)
        if left_open:
            return (yield from self.ask_which_day(left_open, changes, calls, results, messages))
        proposed = self.propose(changes, results) if changes else None
        self.run_endings(endings, results, blocked=bool(writes))
        self.save_results(calls, results, messages)
        return (yield from self.end_round(proposed))

    def end_round(self, proposed):
        """End the turn with the change a round proposed or what he holds, if it did."""
        if proposed is not None and proposed.failed is None:
            yield from self.end_with_proposal(proposed)
            return True
        if self.memory.finish is not None:
            yield from self.end_with_finish(self.memory.finish)
            return True
        return False

    @staticmethod
    def list_of(call):
        """Return the id of the list a tool call names, or None."""
        number = (history.arguments_of(call) or {}).get("list_id")
        return int(number) if str(number).isdecimal() else None

    def read_changes(self, writes, results):
        """Return the changes these calls ask for, or None when one can't go on.

        One that can't be read, or that guesses between titles, goes back to the model
        with the reason, as any call that fails does, and the others wait for it. What
        they picked is never a guess.
        """
        if len(writes) > MOST_CHANGES:
            results.update({call["id"]: (TOO_MANY_CHANGES, True) for call in writes})
            return None
        changes, why = [], ""
        for call in writes:
            name = call["function"]["name"]
            try:
                with tools.type_locked(self.media_type):
                    args = proposals.read_args(name, history.arguments_of(call), self.user, self.memory.id_named)
                changes.append({"tool": name, "args": args, "id": call["id"]})
            except tools.ToolError as error:
                results[call["id"]], why = (str(error), True), NOT_PROPOSED.format(tool=name)
        if not why and self.text is not None and self.guessing(changes, results):
            why = GUESS_FIRST
        if not why:
            return changes
        for call in writes:
            results.setdefault(call["id"], (why, True))
        return None

    def held_for_words(self):
        """Return what a turn that ended in words holds: the list or title it was about.

        Words alone are for small talk, an opinion and what can't be done here. A
        question about a list holds the list, and one about a title its poster: the one
        title the search found that their words name (the clear one, among namesakes).
        """
        for list_id in self.lists_named:
            custom_list = their_lists.changeable(self.user).filter(pk=list_id).first()
            if custom_list is not None:
                return self.scene.list_view(custom_list)
        key = self.title_named()
        return toolset.title_card(self.scene, self.memory, key) if key else None

    def title_named(self):
        """Return the id of the one searched title their words name, or None."""
        return self.memory.title_named()

    def another_title(self, changes):
        """Return (its id, the name they typed, the ones called that) of a wrong title.

        That is the first title here that isn't the one their own words name, or None.
        """
        for change in changes if self.text is not None else ():
            item = proposals.relogged(change["tool"], change["args"], self.user) if change["tool"] == "edit_log" else None
            key = title_id({"source": item.source, "media_type": item.media_type, "media_id": item.media_id}) if item else change["args"].get("title")
            wrong = self.memory.not_theirs(key) if key else None
            if wrong is not None:
                return key, *wrong
        return None

    def go_by_their_words(self, key, typed_name, called, calls, results, messages):
        """Keep the model to the title they named; return if the turn ended.

        It is told which one that is, or has their own words searched for it, once.
        After that it is theirs to pick, from the nearest there are. With nothing near
        he says he can't find it, and never takes another title for it.
        """
        looked_for = any(typed.is_called(typed_name, [query]) for query in self.memory.queries)
        again = typed_name not in self.corrected and (called or not looked_for)
        self.corrected.add(typed_name)
        why = ANOTHER_TITLE + (CANT_TELL if not again else TAKE_THAT if called else LOOKED_FOR)
        why = why.format(title=self.memory.name_of(key), typed=typed_name, called=" or ".join(called))
        results.update({call["id"]: (why, True) for call in calls})
        self.save_results(calls, results, messages)
        if again and not called:
            search = prefetch.call_for("search", {"query": typed_name}, self.turn.pk, "words")
            output, failed = self.run_tool(search)
            self.save_first(search, output, messages, failed=failed)
        if again:
            return False
        question = prefetch.call_for(toolset.ASK, {"question": f'Which one is "{typed_name}"?', "options": [{"title": key}]}, self.turn.pk, "which")
        if not (yield from self.call_in_code(question, messages)):
            yield from self.end_with_finish(toolset.Finish(kind="nothing", facts=NOT_FOUND.format(typed=typed_name)))
        return True

    def days_left_open(self, changes):
        """Return the Vague their words leave each log's day at, by its call's id.

        A log has only the words about its own title: "lotr last weekend, heat
        yesterday" leaves one day open. With no day in this message, the one they gave
        the title just before counts, if nothing came of that. Asked already and not
        said ("idk, last weekend"), it is the last it could be, to see on the card:
        never today.
        """
        logs = {change["id"]: change["args"] for change in changes if change["tool"] == "log"}
        called = {args["title"]: self.memory.names_of(args["title"]) for args in logs.values()}
        today, said = user_calendar.today(self.user), self.pointing
        for review in filter(None, (args.get("review") for args in logs.values())):
            # Words they want kept don't say when they watched it.
            said = re.sub(re.escape(str(review)), " ", said, flags=re.IGNORECASE)
        before, has_day = history.unsettled(self.chat, exclude=self.turn) if logs else [], days.day_in(said)
        asked = {call["args"].get("title") for turn in before for call in (turn.trace.get("day") or {}).get("calls", ())}
        found = {}
        for number, args in logs.items():
            title, day = args["title"], date.fromisoformat(args["date"]) if args.get("date") else None
            earlier = (turn.said for turn in before if days.day_in(turn.said) and typed.name_of(turn.said, called[title]))
            words = said if has_day else next(earlier, said)
            names = {other: typed.with_typed(words, each) for other, each in called.items()}
            others = [name for other, each in names.items() if other != title for name in each]
            vague = days.left_open(words, names[title], others, day, today)
            if vague is not None and title in asked and not (has_day and typed.name_of(said, called[title])):
                self.date_within(args, vague, today)
            elif vague is not None:
                found[number] = vague
        return found

    @staticmethod
    def date_within(args, vague, today):
        """Give a log with no day of its own the last that their words could mean."""
        if args.get("date") in (None, today.isoformat()):
            args["date"] = vague.days[-1].isoformat()

    def ask_which_day(self, left_open, changes, calls, results, messages):
        """Ask which day instead of guessing one; return if the turn ended.

        They said "last weekend" or "the other night": the titles they named stay in
        view, the likeliest days are replies, and the logs wait in the turn
        (day_at_once) for the day they pick. The check comes after, on the card. One day
        is asked at a time: a log they pointed at another for has the last it could be,
        to see on the card.
        """
        today = user_calendar.today(self.user)
        vague = next(iter(left_open.values()))
        asked, held = [], []
        for change in changes:
            args, own = dict(change["args"]), left_open.get(change["id"])
            if own is not None and own.phrase == vague.phrase:
                args.pop("date", None)
                asked.append(change)
            elif own is not None:
                self.date_within(args, own, today)
            held.append({"tool": change["tool"], "args": args})
        for call in calls:
            results[call["id"]] = (WHICH_DAY, True)
        self.save_results(calls, results, messages)
        self.trace["day"] = {"asked": today.isoformat(), "days": [day.isoformat() for day in vague.days], "calls": held}
        keys = list(dict.fromkeys(change["args"]["title"] for change in asked))
        names = [self.memory.told_as(key) for key in keys]
        options = " or ".join(f"{label} ({day:%B} {day.day})" for label, day in zip(vague.labels, vague.days, strict=True))
        facts_ = (
            f"they said they watched {' and '.join(names)} {vague.phrase}, without saying which day. "
            f"you need the day: {options}. ask which, in a few words, and nothing else."
        )
        finish = toolset.Finish(
            kind="ask",
            view=toolset.titles_card(self.scene, self.memory, keys),
            facts=facts_,
            replies=replies.as_replies(vague.labels),
            stand_in=WHICH_DAY_STAND_IN,
        )
        yield from self.end_with_finish(finish)
        return True

    def guessing(self, changes, results):
        """Refuse the changes of a round that guess; return whether any did.

        A change to a title of a name more than one well known title shares, which the
        search didn't mark clear and their words don't point at, is a question first.
        One of a kind their verb can't be about is never the one they mean, and a place
        on a list they named is never taken for stars.
        """
        refused = False
        for change in changes:
            title, message = change["args"].get("title"), None
            if title:
                message = toolset.refuse_guess(self.memory, title) or toolset.refuse_episode_guess(self.memory.said, change["args"])
            if message and self.just_shown(title):
                message = None
            message = message or (self.memory.refuse_kind(title) if title else None)
            message = message or their_lists.refuse_place_as_stars(self.lists_said, self.text, change["args"])
            if message:
                results[change["id"]] = (message, True)
                refused = True
        return refused

    def just_shown(self, title):
        """Return whether his last turn showed this title: choosing it is no guess."""
        return "/".join(tools.parse_title(title)) in history.shown_ids(self.chat, exclude=self.turn)

    def sort_calls(self, calls, results):
        """Split a round's calls into reads, changes and endings; unknown ones fail."""
        reads, writes, endings = [], [], []
        for call in calls:
            name = call["function"]["name"]
            if name not in toolset.REGISTRY:
                results[call["id"]] = (f"There's no tool named {name}.", True)
            elif name in proposals.WRITES:
                writes.append(call)
            elif name in toolset.ENDING:
                endings.append(call)
            else:
                reads.append(call)
        return reads, writes, endings

    def run_endings(self, endings, results, *, blocked):
        """Run the round's first ending; the rest, or all after a change, don't run."""
        for index, call in enumerate(endings):
            if blocked:
                results[call["id"]] = (CHANGE_ENDS, True)
            elif index:
                results[call["id"]] = (ONE_ENDING, True)
            else:
                results[call["id"]] = self.run_tool(call)

    def run_question(self, question, calls, results, messages):
        """Run a question: it goes alone and ends the turn."""
        output, failed = self.run_tool(question)
        for call in calls:
            if call is question:
                continue
            if call["function"]["name"] == toolset.ASK:
                results[call["id"]] = (chat_loop.ONE_QUESTION, True)
            else:
                results[call["id"]] = (chat_loop.QUESTION_FAILED if failed else chat_loop.ASK_ALONE, True)
        if failed:
            results[question["id"]] = (output, True)
        else:
            self.keep_asked_order(question)
        self.save_results(calls, results, messages, deferred=None if failed else question["id"])
        if failed:
            return False
        yield from self.end_with_finish(self.memory.finish)
        return True

    def keep_asked_order(self, question):
        """Save the question with the options as they were shown, so a pick lands.

        The code orders them by how likely each is and leaves some out; a pick is a
        place in what they saw, not in what the model wrote.
        """
        shown = self.memory.finish.options
        for row in ChatMessage.objects.filter(chat=self.chat, turn=self.turn, data__role="assistant"):
            for call in row.data.get("tool_calls") or []:
                if call["id"] == question["id"]:
                    arguments = chat_loop.call_arguments(call)
                    call["function"]["arguments"] = json.dumps({**arguments, "options": shown}, ensure_ascii=False)
                    row.save(update_fields=["data"])
                    return

    def run_tool(self, call):
        """Run one tool call as the person, held to the kind they chose."""
        name = call["function"]["name"]
        arguments = chat_loop.call_arguments(call)
        if arguments is None:
            return "The arguments weren't valid JSON.", True
        context = tools.Context(user=self.user, request=self.scene.request, chat=self.chat, memory=self.memory)
        started = monotonic()
        with tools.type_locked(self.media_type), provider_services.patience(max(self.time_left(), proposals.OPEN_PATIENCE)):
            output, failed = tools.run(
                name,
                arguments,
                user=self.user,
                request=self.scene.request,
                chat=self.chat,
                context=context,
                registry=toolset.REGISTRY,
            )
        self.trace["tools"].append(
            {"tool": name, "ms": round((monotonic() - started) * 1000), "failed": failed, **({"args": arguments} if name == "search" else {})}
        )
        return output, failed

    def propose(self, changes, results):
        """Dry-run the round's changes together; return the Dry, filling in results."""
        started = monotonic()
        if self.memory.pages:
            give_back_connections()
            self.memory.settle_pages()
        calls = proposals.normalize(changes, self.user, self.text or "", self.chat)
        with tools.type_locked(self.media_type):
            dry = proposals.dry_run(calls, scene=self.scene, chat=self.chat)
        self.calls, failed = dry.calls, dry.failed
        self.trace["tools"].append({"tool": "dry_run", "ms": round((monotonic() - started) * 1000), "failed": failed is not None})
        shown = {number for call in dry.calls for number in proposals.ids_of(call)}
        for change in changes:
            number = change["id"]
            if failed is None:
                results[number] = (PROPOSED if number in shown else LATER, False)
            elif number in proposals.ids_of(failed.call):
                results[number] = (failed.result, True)
            else:
                results[number] = (NOT_PROPOSED.format(tool=failed.tool), True)
        if failed is None and dry.later:
            self.trace["later"] = dry.for_later
        return dry

    def save_results(self, calls, results, messages, *, deferred=None):
        """Save each call's result as a message, so the thread reads back whole.

        A question's result is their pick, saved when it comes.
        """
        for call in calls:
            if call["id"] == deferred:
                continue
            output, failed = results[call["id"]]
            row = {"role": "tool", "tool_call_id": call["id"], "content": chat_loop.result_text(output, failed)}
            ChatMessage.objects.create(chat=self.chat, turn=self.turn, data=row)
            messages.append(row)

    # How a turn ends.

    def end_with_proposal(self, dry):
        """End the turn with a change that waits: its card, a line, the green check.

        It is saved before it is shown, so a phone that drops now still finds it. His
        real reaction is written beside this, while the card waits for their tap.
        """
        if self.superseded():
            yield {"type": "error", "message": failures.LOST}
            return
        turn = self.turn
        proposals.put_up(
            turn,
            dry,
            self.text or "",
            user_calendar.today(self.user),
            later=bool(dry.later),
            others=self.memory.alternatives(self.calls),
        )
        self.trace["reaction_at"] = time()
        self.finish_turn()
        note = notes.saved_note(dry.outcomes, self.log_facts(), dry.about)
        voice.after_in_background(turn.pk, self.recent, turn.said, note, notes.names_on(turn.view))
        yield {"type": "view", "view": turn.view}
        yield {"type": "replies", "replies": turn.replies, "steer": False}
        yield {"type": "line", "text": turn.line}
        yield {"type": "turn_done", "turn": thread.turn_json(turn)}

    def log_facts(self):
        """Return what the person's own diary says about the logs this turn proposes."""
        today, zone = user_calendar.today(self.user), user_calendar.calendar_tz(self.user)
        found = []
        for call in self.calls:
            title = call["args"].get("title")
            if call["tool"] not in ("log", "rate") or not isinstance(title, str):
                continue
            source, kind, media_id = tools.parse_title(title)
            item = find_item({"source": source, "media_type": kind, "media_id": media_id, "season_number": None, "episode_number": None})
            found += facts.for_log(self.user, item, call["args"].get("stars"), today, zone)
        return found[: facts.MOST]

    def finish_facts(self, finish):
        """Return what the person's own data says about the thing he holds."""
        view = finish.view
        today, zone = user_calendar.today(self.user), user_calendar.calendar_tz(self.user)
        if view is None:
            return facts.glance(self.user, today, zone, timezone.now(), seed=self.turn.pk) if finish.talk else []
        if view["kind"] == "title":
            # A title only found by searching has no stored item, and no history here.
            item_id = view["title"]["media"]["ref"].get("item_id")
            item = Item.objects.filter(pk=item_id).first() if item_id else None
            return facts.for_title(self.user, item, today, zone)
        if view["kind"] == "titles" and finish.counted is not None:
            # A count says more than its number: its biggest month, its pace, and so on.
            return finish.counted.notes
        if view["kind"] == "titles":
            return facts.for_titles(self.user, finish.held_ids, view["total"], today, zone)
        return []

    def chips_for(self, finish, view, trouble):
        """Return the replies under his words: his own, or the app's when none came."""
        if finish.talk and view is None:
            # Small talk's replies are the app's: two, a different two each time, gentle
            # ones when they are low, and none for someone in real trouble.
            if trouble:
                return []
            return replies.gentle() if finish.gentle else replies.after_words(self.turn.pk)
        if finish.counted is not None and view is not None and view.get("dense"):
            # What follows a count is known: the best of it, another kind, when.
            return replies.fallback(view, finish.counted)
        if finish.kind == "suggest" and self.steered:
            # What was shown while he thought stays, so nothing changes under a thumb.
            return self.steered
        chips = replies.fit(finish.replies)
        if not chips and finish.kind != "ask":
            chips = replies.fallback(view)
        if not chips and finish.kind == "nothing" and view is None:
            # Words alone are an opinion or what can't be done: two ways on.
            chips = replies.after_words(self.turn.pk)
        return chips

    @staticmethod
    def note_for(finish, about, trouble):
        """Return the notes his voice is given for this ending."""
        if finish.kind == "suggest":
            return notes.suggest_note(finish, about)
        if finish.kind == "ask":
            return notes.choice_note(finish)
        return notes.answer_note(finish, about, trouble=trouble)

    def end_with_finish(self, finish):
        """End the turn with an answer, suggestions or a question: show it, say it.

        It is saved before it is shown, with a short line, and again with his own words:
        a phone that drops in between still finds what he was holding.
        """
        if is_empty(finish.view):
            # Nothing to show is no view: never a grid of no titles, only his words.
            finish.view, finish.held_ids, finish.counted = None, [], None
            finish.kind = "nothing" if finish.kind in ("titles", "wall") else finish.kind
        if finish.kind == "nothing" and finish.view is None:
            finish.view = self.held_for_words()
        if finish.kind not in ("suggest", "ask"):
            finish.facts = counts.right(finish.facts, self.memory.how_many)
        view = finish.view = plain(finish.view)
        trouble = finish.talk and view is None and (finish.trouble or bool(voice.in_trouble(self.text)))
        chips = self.chips_for(finish, view, trouble)
        note = self.note_for(finish, self.finish_facts(finish), trouble)
        wall = view is not None and view["kind"] == "titles" and view.get("dense")
        count, heading = (view["total"], view["heading"]) if wall else finish.count
        turn = self.turn
        turn.view, turn.held_ids, turn.replies = view, finish.held_ids, chips
        turn.held_stars = {str(pk): str(rating) for pk, rating in finish.stars.items() if rating is not None}
        # A suggestion's posters go out with a true line each; his own come after.
        later = why.begin(view, turn.said, finish.title_facts) if finish.kind == "suggest" and view is not None else None
        if later is not None:
            turn.view = why.first_lines(view, finish.title_facts)
        turn.line = finish.stand_in or (voice.TROUBLE_STAND_IN if trouble else STAND_INS.get(finish.kind, STAND_INS["answer"]))
        if self.superseded():
            yield {"type": "error", "message": failures.LOST}
            return
        self.finish_turn()
        if view is not None:
            yield {"type": "view", "view": turn.view}
        if chips:
            yield {"type": "replies", "replies": chips, "steer": False}
        turn.line = yield from self.say(
            note,
            count=count,
            heading=heading,
            names=notes.names_on(view),
            stand_in=turn.line,
            trouble=trouble,
        )
        if later is not None:
            sent, turn.view = turn.view, why.end(later, turn.view)
            if turn.view != sent:
                yield {"type": "view", "view": turn.view}
        self.finish_turn()
        yield {"type": "turn_done", "turn": thread.turn_json(turn)}

    def end_with_words(self, text, messages):
        """End the turn when the model answered in words: rough notes for his line.

        Titles its last read found are held all the same, when nothing their words name
        is. With nothing read this turn it was small talk, which his voice answers
        himself.
        """
        if self.memory.found is not None and self.held_for_words() is None:
            held = prefetch.call_for("answer", {**self.memory.found, "facts": f"{notes.ROUGH} {text.strip()}"}, self.turn.pk, "held")
            if (yield from self.call_in_code(held, messages)):
                return
        talk = not self.trace["tools"]
        yield from self.end_with_finish(toolset.Finish(kind="nothing", facts=text.strip(), talk=talk))

    def say(self, note, *, count=None, heading="", names=(), stand_in="", trouble=False):
        """Write his line with the voice model, yielding it as it comes.

        A sentence reaches the screen only once it is whole and the line so far is
        right: not empty, no number the notes didn't give him, no stock praise, no
        talk about the task, inside its box, and no half-named title on screen. So the
        words shown are the line, always. A first try with nothing right in it is
        written once more with a reminder; with nothing right again, the first try is
        cut back to what is, or the stand-in is the line.

        ``count`` is a number the line has to say (the wall of a "how many"): such a
        line isn't shown piece by piece, and when the second try is wrong too, the line
        comes from the data. Both tries together have a line's time, and the stand-in is
        there for a voice that doesn't answer in it.

        To someone in ``trouble`` a kind word alone is not enough: a line that points
        to no one who can help is the stand-in, which does.
        """
        now = monotonic()
        by = max(min(now + voice.LINE_TIME, self.deadline), now + LINE_LEAST)
        give_back_connections()
        required = None if count is None else {str(count)}
        said = self.turn.said
        given = (note, said, *(text for pair in self.recent for text in pair))
        note = f"{note} {voice.budget_note(said)}"

        def vet(line):
            return self.problem_with(line, None, given, said, names)

        stream = required is None and not trouble
        line, problem, written = yield from self.speak(note, by=by, stream=stream, vet=vet, required=required, given=given)
        shown = bool(line) and stream
        if not line:
            self.trace["voice_retry"] = problem or "no words"
            line, again, rewritten = yield from self.speak(
                self.second_try(note, problem, written), by=by, stream=False, vet=vet, required=required, given=given
            )
            if not line:
                self.trace["voice_problem"] = again or problem
                counted = (count, heading)
                line = self.settled(rewritten, required, given, said, counted, names) or self.settled(written, required, given, said, counted, names)
        if trouble and not voice.REACHES.search(line or ""):
            line = ""
        if not line:
            self.trace["stand_in"] = True
        line = line or stand_in
        if not shown:
            yield {"type": "line", "text": line}
        return line

    @staticmethod
    def second_try(note, problem, written):
        """Return the note for his second try: what was wrong, and what he wrote.

        Told only that a line is too long, a writer cuts it by a word or two and is
        still over; shown its own words beside the limit, it writes a shorter line.
        """
        wrong = (problem or "write a line").rstrip(". ")
        seen = " ".join((written or "").split())[:SECOND_TRY_SHOWS]
        return f'{note} ({wrong}. you wrote: "{seen}")' if seen else f"{note} ({wrong})"

    @staticmethod
    def settled(line, required, given, said, counted, names=()):
        """Return the line once he has been asked twice: the data's, or what's right.

        A sentence that says a number nobody gave him, praise for anybody, or something
        about the task or his own slip is dropped, and so is what runs past the box: a
        short true line made of whole sentences, never a wrong one and never a cut one.
        """
        if required:
            return notes.count_line(*counted)
        return voice.settle(line, said, given, names)

    def speak(self, note, *, by, stream, vet, required=None, given=()):
        """Run the voice once; show its sentences if ``stream``, each once it is right.

        Returns (line, problem, written): the words that were right, and when the line
        stopped short or never began, what was wrong; ``written`` is all it wrote, for
        a last cut. What goes to the screen is the line, word for word. With a number
        the line must say (``required``), a line without it is no line.
        """
        pieces = voice.stream_line(self.recent, self.turn.said, note, deadline=by)
        started = monotonic()
        self.trace.setdefault("voice_notes", []).append(note[:700])
        marks = voice.marks_in(note, self.turn.said, *(text for pair in self.recent for text in pair))
        gate = voice.Gate(vet, marks)
        reply = None
        try:
            while not gate.done:
                words = gate.feed(next(pieces)["text"])
                if words and stream:
                    yield {"type": "line", "text": words}
        except StopIteration as done:
            reply = done.value
        else:
            # A line that went wrong ends here: no reason to wait for the rest of it.
            pieces.close()
        # A voice cut off (connection dropped, no room left) left its last sentence.
        cut = reply is None or reply.finish == "length"
        words = gate.finish(cut=cut)
        if words and stream:
            yield {"type": "line", "text": words}
        self.trace["voice_ms"] = round((monotonic() - started) * 1000) + self.trace.get("voice_ms", 0)
        self.trace["voice_usage"] = reply.usage if reply else None
        self.trace.setdefault("voice_models", []).append(reply.model if reply else None)
        self.trace.setdefault("voice_raw", []).append(gate.raw[:300])
        line, problem = gate.line, gate.problem
        if required and line:
            problem = self.problem_with(line, required, given, self.turn.said)
            line = "" if problem else line
        return line, problem, gate.written()

    @staticmethod
    def number_problem(line, required, given):
        """Say what is wrong with the numbers in a line, or "" when nothing is."""
        invented = voice.invented_numbers(line, *given)
        if invented:
            written = ", ".join(voice.written_as(line, invented))
            return f"leave out {written}, which you don't know: say it without a number"
        missing = sorted(required - voice.numbers_in(line)) if required else []
        return f"say the number {', '.join(missing)} in the line" if missing else ""

    @staticmethod
    def problem_with(line, required, given, said="", names=()):
        """Say what is wrong with a line in a few words, or "" when nothing is."""
        if not line:
            return "write a line"
        numbers = Exchange.number_problem(line, required, given)
        if numbers:
            return numbers
        wrong = voice.not_a_line(line, said, names, given)
        if wrong:
            return wrong
        stock = voice.generic(line)
        if stock:
            return f'"{stock}" would be true of anybody: say one specific thing from the notes instead, or just react'
        long = voice.too_long(line, said)
        if long:
            return long
        half = voice.misnamed(line, names)
        return f"name {half} as written, not a short form" if half else ""

    def finish_turn(self):
        """Save the turn as it ended: from here on it is part of the thread."""
        self.trace["total_ms"] = round((monotonic() - self.started) * 1000)
        turn = self.turn
        turn.trace = self.trace if settings.AI_GUIDE_TRACE else {key: self.trace[key] for key in KEPT_TRACE if key in self.trace}
        turn.done = True
        # Not "after": his reaction is written beside the turn, kept by its own update.
        turn.save(update_fields=[field for field in TURN_FIELDS if field != "after"])

    def superseded(self):
        """Return whether a newer turn has begun, which ends this one unseen."""
        return Turn.objects.filter(chat=self.chat, pk__gt=self.turn.pk).exists()

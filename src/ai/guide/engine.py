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
from concurrent.futures import FIRST_COMPLETED, wait
from time import monotonic, sleep, time

from django.db import IntegrityError, transaction
from django.utils import timezone

from ai import chat as chat_loop
from ai import model_api, tools
from ai.guide import (
    counts,
    facts,
    failures,
    history,
    notes,
    prefetch,
    presets,
    prompt,
    proposals,
    replies,
    steer,
    thread,
    toolset,
    voice,
)
from ai.guide.scene import Scene, plain
from ai.models import Chat, ChatMessage, Turn
from api.serializers.common import find_item
from app import user_calendar
from app.models import Item

logger = logging.getLogger(__name__)

# Most rounds of tool calls in one turn; a model stuck in a loop stops here.
MAX_ROUNDS = 6
# Seconds before the tool model is asked again after it turned an ask down.
RETRY_AFTER = 0.3
TOO_MANY_STEPS = failures.TANGLED
ONE_QUESTION = "Ask one thing at a time."
ASK_ALONE = "Not run: ask goes on its own. Wait for their pick, then do this."
QUESTION_FAILED = "Not run: the question with it failed. Ask again on its own, then do this."
CHANGE_ENDS = "Not run: a change you proposed ends the turn by itself."
READ_FIRST = (
    "Not run: you read in this same round, so you hadn't seen what it found. "
    "Now call every change their message needs, all together, with these: {again}."
)
GUESS_FIRST = "Not run: another change in this round has to be asked about first."
ONE_ENDING = "Not run: a turn ends with one tool."
NOT_PROPOSED = "Nothing was proposed, because {tool} failed. Fix that and call every change again."
PROPOSED = '{"proposed": true, "note": "Shown. It waits for their green check: your turn is over."}'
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
STAND_INS = {"answer": "here", "suggest": "try these", "ask": "which one?", "nothing": "say that again?"}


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
    if pick is not None:
        refused, said, answer = history.take_pick(chat, asked, pick)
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
        exchange = Exchange(user, request, chat, turn, text=text, answer=answer, greeting=greeting)
        yield from exchange.run()
    except Exception:
        # Whatever broke, the app gets a line in his words and the half turn goes.
        logger.exception("The guide's turn failed")
        yield {"type": "error", "message": failures.LOST}
    finally:
        if not Turn.objects.filter(pk=turn.pk, done=True).exists():
            Turn.objects.filter(pk=turn.pk).delete()


class Exchange:
    """The work of one turn: the model's rounds, what they run, how it ends."""

    def __init__(self, user, request, chat, turn, *, text, answer, greeting):
        """Get ready to answer ``turn``, made for ``text`` (or for a pick).

        ``answer`` is the result that closes the question this turn takes up, if any.
        """
        self.user = user
        self.chat = chat
        self.turn = turn
        self.text = text
        self.answer = answer
        self.greeting = greeting
        self.media_type = turn.media_type or None
        self.scene = Scene(user, request)
        self.memory = toolset.Memory(self.scene, offered=history.offered(chat), said=text or "")
        self.recent = history.recent_lines(chat, exclude=turn)
        self.started = monotonic()
        self.calls = []
        self.trace = {"rounds": [], "tools": [], "usage": []}

    def run(self):
        """Yield the turn's events: the tool model's rounds, then how the turn ended."""
        messages = self.start_messages()
        quick = self.steering()
        if (yield from self.moves_in_code(messages, quick)):
            return
        for _ in range(MAX_ROUNDS):
            future = steer.POOL.submit(self.model_round, messages)
            try:
                reply = yield from self.wait_for(future, quick)
            except model_api.ModelError as error:
                yield {"type": "error", "message": failures.for_model(error)}
                return
            quick = None
            if not reply.text and not reply.tool_calls:
                yield {"type": "error", "message": failures.LOST}
                return
            message = reply.message()
            ChatMessage.objects.create(chat=self.chat, turn=self.turn, data=message, model=reply.model, usage=reply.usage)
            messages.append(message)
            if not reply.tool_calls:
                yield from self.end_with_words(reply.text)
                return
            ended = yield from self.run_round(reply.tool_calls, messages)
            if ended:
                return
        yield {"type": "error", "message": TOO_MANY_STEPS}

    def moves_in_code(self, messages, quick):
        """Make in code the moves a plain message settles; return if the turn ended."""
        if self.answer is not None:
            return False
        if (yield from self.when_at_once(messages)):
            return True
        first = prefetch.plan(self.text)
        if first is None:
            return False
        if first.tool == "suggest":
            return (yield from self.suggest_at_once(first, messages, quick))
        self.search_at_once(first, messages)
        return (yield from self.call_at_once(first, messages))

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

    def suggest_at_once(self, first, messages, quick):
        """Answer a plain ask for a suggestion in code; return whether the turn ended.

        The steering replies show first, as they do while the model thinks. When
        nothing fits, the model takes over, and says so in words.
        """
        due = quick.due() if quick is not None else None
        if due is not None:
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
        if call is None:
            return False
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
        asked once more: one hiccup shouldn't lose a whole message.
        """
        started = monotonic()
        try:
            reply = self.ask_tool_model(messages)
        except model_api.ModelError as error:
            if str(error) == model_api.NOT_SET_UP:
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
            usage={"include": True},
            reasoning=TOOL_REASONING,
        )
        return model_api.collect(stream)

    def wait_for(self, future, quick):
        """Wait for the model's reply, showing the steering replies when due."""
        while True:
            due = quick.due() if quick is not None else None
            if due is not None:
                yield {"type": "replies", "replies": due, "steer": True}
            if future.done():
                break
            waiting = quick is not None and quick.waiting
            timeout = quick.time_left() if waiting else None
            wait([future, *(quick.futures if waiting else [])], timeout=timeout, return_when=FIRST_COMPLETED)
        if quick is not None:
            quick.cancel()
        return future.result()

    # Running what the model asked for.

    def run_round(self, calls, messages):
        """Run one round's tool calls, saving their results; return if the turn ends."""
        results = {}
        reads, writes, endings = self.sort_calls(calls, results)
        question = next((call for call in endings if call["function"]["name"] == toolset.ASK), None)
        if question is not None:
            return (yield from self.run_question(question, calls, results, messages))
        for call in reads:
            results[call["id"]] = self.run_tool(call)
        if reads and (writes or endings):
            # What a change needs is what the reads found, which the model hasn't seen.
            again = ", ".join(f"{call['function']['name']}({call['function']['arguments']})" for call in writes)
            for call in (*writes, *endings):
                results[call["id"]] = (READ_FIRST.format(again=again or "your answer"), True)
            self.save_results(calls, results, messages)
            return False
        if writes and self.answer is None and self.guessing(writes, endings, results):
            self.save_results(calls, results, messages)
            return False
        proposed = self.propose(writes, results) if writes else None
        self.run_endings(endings, results, blocked=bool(writes))
        self.save_results(calls, results, messages)
        if proposed is not None and proposed.failed is None:
            yield from self.end_with_proposal(proposed)
            return True
        if self.memory.finish is not None:
            yield from self.end_with_finish(self.memory.finish)
            return True
        return False

    def guessing(self, writes, endings, results):
        """Refuse the changes of a round that guess between titles; return if any did.

        A change to a title of a name more than one well known title shares, which the
        search didn't mark clear and their words don't point at, is a question first.
        """
        refused = False
        for call in writes:
            arguments = chat_loop.call_arguments(call) or {}
            title = arguments.get("title")
            message = None
            if isinstance(title, str):
                message = toolset.refuse_guess(self.memory, title) or toolset.refuse_episode_guess(self.memory.said, arguments)
            if message and not self.just_shown(title):
                results[call["id"]] = (message, True)
                refused = True
        if refused:
            for call in (*writes, *endings):
                results.setdefault(call["id"], (CHANGE_ENDS if call in endings else GUESS_FIRST, True))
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
                results[call["id"]] = (ONE_QUESTION, True)
            else:
                results[call["id"]] = (QUESTION_FAILED if failed else ASK_ALONE, True)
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
        with tools.type_locked(self.media_type):
            output, failed = tools.run(
                name,
                arguments,
                user=self.user,
                request=self.scene.request,
                chat=self.chat,
                context=context,
                registry=toolset.REGISTRY,
            )
        self.trace["tools"].append({"tool": name, "ms": round((monotonic() - started) * 1000), "failed": failed})
        return output, failed

    def propose(self, writes, results):
        """Dry-run the round's changes together; return the Dry, filling in results.

        Returns None when a call's arguments can't be read: nothing runs, and the model
        is told.
        """
        calls = []
        for call in writes:
            arguments = chat_loop.call_arguments(call)
            if arguments is None:
                results[call["id"]] = ("The arguments weren't valid JSON.", True)
                return None
            calls.append({"tool": call["function"]["name"], "args": arguments, "id": call["id"]})
        started = monotonic()
        self.calls = proposals.normalize(calls, self.user, self.text or "")
        with tools.type_locked(self.media_type):
            dry = proposals.dry_run(self.calls, scene=self.scene, chat=self.chat)
        failed = dry.failed
        self.trace["tools"].append({"tool": "dry_run", "ms": round((monotonic() - started) * 1000), "failed": failed is not None})
        for index, call in enumerate(writes):
            if failed is None:
                results[call["id"]] = (PROPOSED, False)
            elif index < len(dry.outcomes) and dry.outcomes[index] is failed:
                results[call["id"]] = (failed.result, True)
            else:
                results[call["id"]] = (NOT_PROPOSED.format(tool=failed.tool), True)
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

        His real reaction is written beside this, while the card waits for their tap.
        """
        if self.superseded():
            return
        today = user_calendar.today(self.user)
        turn = self.turn
        dry.view = plain(dry.view)
        turn.calls, turn.view, turn.held_ids = self.calls, dry.view, dry.held_ids
        turn.state, turn.line = Turn.WAITING, presets.waiting_line(dry.outcomes, today, seed=turn.pk, said=self.text or "")
        turn.replies = presets.waiting_replies(dry.outcomes, self.text or "", today, others=self.memory.alternatives(self.calls))
        self.trace["reaction_at"] = time()
        voice.after_in_background(turn.pk, self.recent, turn.said, notes.saved_note(dry.outcomes, self.log_facts()))
        yield {"type": "view", "view": dry.view}
        yield {"type": "replies", "replies": turn.replies, "steer": False}
        yield {"type": "line", "text": turn.line}
        self.finish_turn()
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
        if view is None:
            return []
        today, zone = user_calendar.today(self.user), user_calendar.calendar_tz(self.user)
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

    def end_with_finish(self, finish):
        """End the turn with an answer, suggestions or a question: show it, say it."""
        view = finish.view = plain(finish.view)
        chips = replies.fit(finish.replies)
        if finish.counted is not None and view is not None and view.get("dense"):
            # What follows a count is known: the best of it, another kind, when.
            chips = replies.fallback(view, finish.counted)
        elif not chips and finish.kind != "ask":
            chips = replies.fallback(view)
        about = self.finish_facts(finish)
        if finish.kind == "suggest":
            note = notes.suggest_note(finish, about)
        elif finish.kind == "ask":
            note = notes.choice_note(finish)
        else:
            note = notes.answer_note(finish, about)
        wall = view is not None and view["kind"] == "titles" and view.get("dense")
        turn = self.turn
        turn.view, turn.held_ids, turn.replies = view, finish.held_ids, chips
        turn.held_stars = {str(pk): str(rating) for pk, rating in finish.stars.items()}
        if view is not None:
            yield {"type": "view", "view": view}
        if chips:
            yield {"type": "replies", "replies": chips, "steer": False}
        turn.line = yield from self.say(
            note,
            finish.kind,
            count=view["total"] if wall else None,
            heading=view["heading"] if wall else "",
            names=notes.names_on(view),
        )
        self.finish_turn()
        yield {"type": "turn_done", "turn": thread.turn_json(turn)}

    def end_with_words(self, text):
        """End the turn when the model answered in words: they are his line's facts."""
        yield from self.end_with_finish(toolset.Finish(kind="nothing", facts=text.strip()))

    def say(self, note, kind, *, count=None, heading="", names=()):
        """Write his line with the voice model, yielding it as it comes.

        A line that is empty, says a number the notes didn't give him, runs past its
        box, or half-names a title on screen is written once more with a reminder.
        ``count`` is a number the line has to say (the wall of a "how many"): such a
        line isn't shown piece by piece, so a wrong one never reaches the screen, and
        when the second try is wrong too, the line comes from the data. A line that was
        shown and then rewritten is only right in the turn that ends: the app trusts
        that over the pieces.
        """
        required = None if count is None else {str(count)}
        said = self.turn.said
        given = (note, said, *(text for pair in self.recent for text in pair))
        note = f"{note} {voice.budget_note(said)}"
        line, shown = yield from self.speak(note, stream=required is None)
        problem = self.problem_with(line, required, given, said, names)
        if problem:
            line, more = yield from self.speak(f"{note} ({problem})", stream=False)
            shown = shown or more
            problem = self.problem_with(line, required, given, said, names)
            if problem:
                self.trace["voice_problem"] = problem
                line = self.settled(line, required, given, said, (count, heading))
        line = line or STAND_INS.get(kind, STAND_INS["answer"])
        if not shown:
            yield {"type": "line", "text": line}
        return line

    @staticmethod
    def settled(line, required, given, said, counted):
        """Return the line once he has been asked twice: the data's, or what stands."""
        if required:
            return notes.count_line(*counted)
        if not line or voice.invented_numbers(line, *given):
            return ""
        return voice.trim_to_fit(voice.without_generic(line), said)

    def speak(self, note, *, stream):
        """Run the voice once; show its pieces if ``stream``. Returns (line, shown)."""
        pieces = voice.stream_line(self.recent, self.turn.said, note)
        started = monotonic()
        self.trace.setdefault("voice_notes", []).append(note[:700])
        lead = voice.Lead()
        showing, shown = stream, False

        def visible(text):
            """Return the part of a piece to show: nothing once a tag has begun."""
            nonlocal showing
            if "<" in text:
                text, showing = text.split("<")[0], False
            return text if showing else ""

        try:
            while True:
                text = visible(lead.feed(voice.clean_piece(next(pieces)["text"])))
                if text:
                    shown = True
                    yield {"type": "line", "text": text}
        except StopIteration as done:
            reply = done.value
        text = visible(lead.release()) if lead.holding else ""
        if text:
            shown = True
            yield {"type": "line", "text": text}
        self.trace["voice_ms"] = round((monotonic() - started) * 1000) + self.trace.get("voice_ms", 0)
        self.trace["voice_usage"] = reply.usage if reply else None
        self.trace.setdefault("voice_raw", []).append(reply.text[:300] if reply else None)
        return (voice.clean(reply.text) if reply else ""), shown

    @staticmethod
    def problem_with(line, required, given, said="", names=()):
        """Say what is wrong with a line in a few words, or "" when nothing is."""
        if not line:
            return "write a line"
        invented = voice.invented_numbers(line, *given)
        if invented:
            written = ", ".join(voice.written_as(line, invented))
            return f"leave out these numbers, they are not in the notes: {written}. say it without a number"
        missing = sorted(required - voice.numbers_in(line)) if required else []
        if missing:
            return f"say the number {', '.join(missing)} in the line"
        stock = voice.generic(line)
        if stock:
            return f'"{stock}" would be true of anybody: say one specific thing from the notes instead, or just react'
        long = voice.too_long(line, said)
        if long:
            return long
        half = voice.misnamed(line, names)
        return f"name {half} as written, not a short form" if half else ""

    def finish_turn(self):
        """Save the turn as it ended."""
        self.trace["total_ms"] = round((monotonic() - self.started) * 1000)
        turn = self.turn
        turn.trace = self.trace
        turn.done = True
        # Not "after": his reaction is written beside the turn, kept by its own update.
        turn.save(update_fields=[field for field in TURN_FIELDS if field != "after"])

    def superseded(self):
        """Return whether a newer turn has begun, which ends this one unseen."""
        return Turn.objects.filter(chat=self.chat, pk__gt=self.turn.pk).exists()

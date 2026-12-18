"""The AI chat's agent loop: one turn, from the person's message to the model's answer.

The model reads the chat so far and the tools. When it asks for tools, they run as the
person and their results go back to it, round after round, until it answers in words.
Each message is saved as it happens, and the turn yields events for the phone: words as
they're written, and a step for each tool.

When the model isn't sure which title, episode or list they mean, it calls ask: the turn
ends with the options for the phone to show, and the one they tap answers it next turn.
"""

import json

from ai import model_api, tools
from ai.models import ChatMessage
from app import user_calendar

# Most rounds of tool calls in one turn; a model stuck in a loop stops here.
MAX_ROUNDS = 8
# Their latest messages the model reads back, with what came after each; a long chat
# drops its oldest turns, so each turn costs about the same.
HISTORY_TURNS = 10
IN_PROGRESS_LIMIT = 30
NOT_RUN = json.dumps({"error": "Not run: the chat was closed first."})
TOO_MANY_STEPS = "That took too many steps. Try asking in a simpler way."
ASK = "ask"
NO_PICK = json.dumps({"no_pick": "They answered in words instead: read their next message."})
ONE_QUESTION = "Ask one thing at a time."
ASK_ALONE = "Not run: ask goes on its own. Wait for their pick, then do this."
QUESTION_FAILED = "Not run: the question with it failed. Ask again on its own, then do this."
NOTHING_TO_PICK = "There's no question waiting for a pick."
NOT_AN_OPTION = "That isn't one of the options."

RULES = """You are the assistant in Spine, this person's diary of movies, TV, anime, manga, games, books, \
comics and albums. You can read and change their Spine with the tools.

- Find a title with search first: each one has an id like tmdb/movie/603 that the other tools take.
- Stars go from 0.5 to 5. Days are the person's own calendar days, and a day left out means today.
- Changes save right away and can show in friends' feeds, so change only what they asked for, then say \
what you changed in a few words.
- Say something is done only after a tool's result shows it, and say what that result shows, not what \
you meant to do.
- When they say a change was wrong or ask to take it back, put it back with undo first, then do what \
they meant.
- Never guess which title, episode or list they mean. Change something only when exactly one fits \
their words: the only match for the name, or the only one their year, maker or kind points to (pages \
mean a book, an episode a show). When more than one could fit, call ask with the ones that fit, best \
guess first, and wait for their pick. When unsure, ask: one tap costs less than a wrong change.
- Being in the middle of a title settles how far they got in it, not a log or a finish. To log a title \
or mark it finished, search its name with no type first, even one they're in the middle of: when a \
title of another kind has the same name, ask, the one they're in the middle of first. They may have \
watched the film while reading the book.
- An episode is clear only when they give its number or say it's the next one. When they say they \
watched a show without that, ask which episode, the next one first: they may have watched another, or \
more than one.
- Don't ask for stars, a review or a day they didn't give: log without them.
- Answer in a few short sentences of plain text: no markdown, tables or headings."""


def turn(chat, text=None, *, request, pick=None, model=None):
    """Answer a message, or a pick from the last question; yield events for the phone.

    pick is the number of the option they tapped, from 0. A message sent instead of a
    pick answers the question in words.
    """
    user = chat.user
    refused = save_answer(chat, text, pick)
    if refused:
        yield {"type": "error", "message": refused}
        return
    chat.save(update_fields=["updated_at"])
    messages = [{"role": "system", "content": system_prompt(user, request)}, *history(chat)]
    definitions = tool_definitions()
    for _ in range(MAX_ROUNDS):
        try:
            reply = yield from model_api.stream(messages, definitions, feature="chat", model=model)
        except model_api.ModelError as error:
            yield {"type": "error", "message": str(error)}
            return
        if not reply.text and not reply.tool_calls:
            # Saved, an empty reply would break the chat: the API refuses it read back.
            yield {"type": "error", "message": model_api.NO_ANSWER}
            return
        message = reply.message()
        ChatMessage.objects.create(chat=chat, data=message, model=reply.model, usage=reply.usage)
        messages.append(message)
        if not reply.tool_calls:
            yield {"type": "done"}
            return
        if (yield from run_calls(reply.tool_calls, chat=chat, request=request, messages=messages)):
            yield {"type": "done"}
            return
    yield {"type": "error", "message": TOO_MANY_STEPS}


def run_calls(calls, *, chat, request, messages):
    """Run one round's tool calls and save their results; return whether one asked.

    A question goes alone: its result is their pick, saved when it comes, and nothing
    else in its round runs, so nothing changes before they pick. A question that fails
    runs nothing beside it either: the model asks again first.
    """
    question = next((call for call in calls if call["function"]["name"] == ASK), None)
    asked = False
    if question is not None:
        shown, failed = run_call(question, chat=chat, request=request)
        asked = not failed
        if asked:
            yield {"type": "ask", **shown}
    for call in calls:
        name = call["function"]["name"]
        if call is question:
            if asked:
                continue
            output, failed = shown, True
        elif name == ASK:
            output, failed = ONE_QUESTION, True
        elif question is not None:
            output, failed = (ASK_ALONE if asked else QUESTION_FAILED), True
        else:
            known = tools.TOOLS.get(name)
            yield {"type": "step", "tool": name, "title": known.title if known else name}
            output, failed = run_call(call, chat=chat, request=request)
        result = {"role": "tool", "tool_call_id": call["id"], "content": result_text(output, failed)}
        ChatMessage.objects.create(chat=chat, data=result)
        messages.append(result)
    return asked


def save_answer(chat, text, pick):
    """Save their message, or their pick as the open question's result.

    Returns why a pick can't be taken, or None. Words sent while a question waits
    answer it: its result says to read their message.
    """
    question = open_question(chat)
    if pick is not None:
        if question is None:
            return NOTHING_TO_PICK
        options = call_arguments(question).get("options") or []
        if isinstance(pick, bool) or not isinstance(pick, int) or not 0 <= pick < len(options):
            return NOT_AN_OPTION
        answer = json.dumps({"picked": options[pick]}, ensure_ascii=False)
        ChatMessage.objects.create(chat=chat, data={"role": "tool", "tool_call_id": question["id"], "content": answer})
        return None
    if question is not None:
        ChatMessage.objects.create(chat=chat, data={"role": "tool", "tool_call_id": question["id"], "content": NO_PICK})
    ChatMessage.objects.create(chat=chat, data={"role": "user", "content": text})
    return None


def run_call(call, *, chat, request):
    """Run one tool call as the chat's person; return its output and if it failed."""
    name = call["function"]["name"]
    if name not in tools.TOOLS:
        return f"There's no tool named {name}.", True
    arguments = call_arguments(call)
    if arguments is None:
        return "The arguments weren't valid JSON.", True
    return tools.run(name, arguments, user=chat.user, request=request, chat=chat)


def call_arguments(call):
    """Return a tool call's arguments, or None when they aren't valid JSON."""
    try:
        return json.loads(call["function"]["arguments"] or "{}")
    except ValueError:
        return None


def result_text(output, failed):
    """Return a tool's output as the text the model reads back, an error included."""
    if failed:
        return json.dumps({"error": output}, ensure_ascii=False)
    return output if isinstance(output, str) else json.dumps(output, ensure_ascii=False, default=str)


def open_question(chat):
    """Return the ask call that's still waiting for their pick, or None."""
    last = chat.messages.filter(data__role="assistant").last()
    if last is None:
        return None
    answered = {row.data.get("tool_call_id") for row in chat.messages.filter(pk__gt=last.pk)}
    calls = last.data.get("tool_calls") or []
    return next((call for call in calls if call["function"]["name"] == ASK and call["id"] not in answered), None)


def history(chat):
    """Return the chat's latest HISTORY_TURNS turns for the model.

    Each turn starts at a message of theirs, which keeps each tool call with its result.
    A tool call whose result was never saved (the chat closed mid-turn) gets a stand-in
    result, since the API refuses a tool call left without one.
    """
    rows = chat.messages.all()
    starts = list(rows.filter(data__role="user").order_by("-pk").values_list("pk", flat=True)[:HISTORY_TURNS])
    if len(starts) == HISTORY_TURNS:
        rows = rows.filter(pk__gte=starts[-1])
    messages, waiting = [], []
    for row in rows:
        role = row.data.get("role")
        if waiting and role != "tool":
            messages += [{"role": "tool", "tool_call_id": call_id, "content": NOT_RUN} for call_id in waiting]
            waiting = []
        messages.append(row.data)
        if role == "assistant":
            waiting = [call["id"] for call in row.data.get("tool_calls") or []]
        elif role == "tool":
            waiting = [call_id for call_id in waiting if call_id != row.data.get("tool_call_id")]
    return messages + [{"role": "tool", "tool_call_id": call_id, "content": NOT_RUN} for call_id in waiting]


def tool_definitions():
    """Return the tools as the chat API describes them."""
    return [
        {
            "type": "function",
            "function": {
                "name": tool.name,
                "description": tool.description,
                "parameters": tool.definition()["inputSchema"],
            },
        }
        for tool in tools.TOOLS.values()
    ]


def system_prompt(user, request):
    """Return the rules, today's date, and what the person is in the middle of."""
    today = user_calendar.today(user)
    lines = [RULES, "", f"Today is {today:%A, %B} {today.day}, {today.year}."]
    library, failed = tools.run("my_library", {"status": "in_progress", "limit": IN_PROGRESS_LIMIT}, user=user, request=request)
    if not failed and library.get("titles"):
        lines += ["", "What they're in the middle of:"]
        lines += [json.dumps(title, ensure_ascii=False, default=str) for title in library["titles"]]
    return "\n".join(lines)

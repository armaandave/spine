"""What the guide's models read back of the thread: the latest exchanges.

A change he proposed is read back by what became of it (saved, with its change_id so it
can be undone, or dropped because they never tapped the check), not by what the model
was told then. A read is read back as a note that it happened, and the facts of an
earlier answer are left out, his line stays: what they found may have changed, and only
a read made this turn can be held, so the model reads again instead of answering from
what it said before. A turn that never finished is never read back.
"""

import json
import re
from datetime import timedelta
from itertools import takewhile

from django.utils import timezone

from ai import chat as chat_loop
from ai.guide import failures, presets, proposals
from ai.models import Turn
from ai.tools import title_id

# Their latest exchanges the tool model reads back, with what came after each.
HISTORY_TURNS = 8
# How many of his last lines the voice reads, to pick up from the one before.
RECENT_TURNS = 3
# How many of the latest suggestions are remembered, so none is offered twice.
OFFERED_TURNS = 60
ASK = "ask"
DROPPED_NOTE = "They didn't tap the check, so nothing was saved. Their next message may correct it."
READ_EARLIER = json.dumps(
    {
        "note": "Read in an earlier message, so it isn't kept. The titles he held are the ids in his "
        "answers above: use those, or read again. Never say you can't."
    },
)
# Where each view that shows several titles keeps its rows.
VIEW_ROWS = {"choice": "choices", "titles": "titles", "suggest": "suggestions"}
# The endings that carry facts for his line, which are not read back.
WITH_FACTS = ("answer", "suggest")
NO_QUESTION = failures.NO_QUESTION
NOT_AN_OPTION = failures.NOT_AN_OPTION


def arguments_of(call):
    """Return a tool call's arguments, or None when they aren't a JSON object."""
    arguments = chat_loop.call_arguments(call)
    return arguments if isinstance(arguments, dict) else None


def open_question(chat):
    """Return the assistant message and ask call waiting for a pick, or (None, None).

    A pick still being answered leaves it open: a newer message ends that turn.
    """
    messages = chat.messages.filter(turn__done=True)
    last = messages.filter(data__role="assistant").last()
    if last is None:
        return None, None
    answered = {row.data.get("tool_call_id") for row in messages.filter(pk__gt=last.pk)}
    calls = last.data.get("tool_calls") or []
    call = next((call for call in calls if call["function"]["name"] == ASK and call["id"] not in answered), None)
    return (last, call) if call is not None else (None, None)


def take_pick(chat, asked, pick):
    """Check a pick against the open question: (why not, what they said, the answer).

    The answer is the question's result as a message for the turn that takes the pick.
    """
    row, call = open_question(chat)
    if call is None or row.turn_id != asked:
        return NO_QUESTION, None, None
    options = chat_loop.call_arguments(call).get("options") or []
    if isinstance(pick, bool) or not isinstance(pick, int) or not 0 <= pick < len(options):
        return NOT_AN_OPTION, None, None
    answer = json.dumps({"picked": options[pick]}, ensure_ascii=False)
    result = {"role": "tool", "tool_call_id": call["id"], "content": answer}
    return None, pick_label(row.turn, pick), result


def said_in(turn_id):
    """Return what they said in a turn, for a pick that answers its question."""
    return Turn.objects.filter(pk=turn_id).values_list("said", flat=True).first() if turn_id else None


# How a message that only asks something begins or ends.
ASKS = re.compile(r"^(?:did|do|does|have|has|what|which|when|where|who|how|is|was|are|were|can|could|should)\b|\?\s*$", re.IGNORECASE)


# How far back a message goes on from the ones before it, and how long after.
GOES_ON_FROM = 3
SAME_SITTING = timedelta(hours=1)


def unsettled(chat, *, exclude):
    """Return the turns just before this one that nothing came of, the latest first.

    "Death weekend last weekend" goes on in "the 1976 one" when he couldn't find it. A
    turn that only asked something is none of them.
    """
    since = timezone.now() - SAME_SITTING
    turns = chat.turns.filter(done=True, created_at__gte=since).exclude(pk=exclude.pk).order_by("-pk")[:GOES_ON_FROM]
    open_ones = takewhile(lambda turn: turn.state != Turn.SAVED, turns)
    return [turn for turn in open_ones if not ASKS.search(turn.said)]


def last_turn(chat, exclude):
    """Return the chat's last finished turn before this one, or None."""
    return chat.turns.filter(done=True).exclude(pk=exclude.pk).order_by("-pk").first()


def pending_day(chat, *, exclude):
    """Return the "which day?" the chat's last turn asked, as it saved it, or None.

    Only the very last turn counts: anything they said since has gone on from it.
    """
    last = last_turn(chat, exclude)
    return (last.trace or {}).get("day") or None if last is not None else None


def asked_after_save(chat, text, *, exclude):
    """Return the changes a reply under the chat's last save asks for, or none.

    They are what its card had no room for, or all that its check saved taken back.
    """
    last = last_turn(chat, exclude)
    if last is None or last.state != Turn.SAVED or {"text": text} not in last.replies:
        return []
    return {presets.REST["text"]: last.trace.get("later", []), presets.UNDO["text"]: [{"tool": "undo", "args": {}}]}.get(text, [])


def close_question(chat):
    """Return the result that closes the open question when words answer it, or None."""
    _, call = open_question(chat)
    if call is None:
        return None
    return {"role": "tool", "tool_call_id": call["id"], "content": chat_loop.NO_PICK}


def pick_label(turn, pick):
    """Return what a pick says for them: the title or the words they tapped."""
    view = turn.view or {}
    for choice in view.get("choices") or []:
        if choice.get("pick") == pick:
            media = choice["media"]
            year = str(media.get("year") or media.get("release_date") or "")[:4]
            name = media.get("display_title") or media.get("title") or ""
            return f"{name} ({year})" if year else name
    reply = next((reply for reply in turn.replies if reply.get("pick") == pick), None)
    return reply["text"] if reply else ""


def history(chat, *, exclude):
    """Return the chat's latest finished turns as messages for the tool model.

    The model API refuses a result whose call isn't there, and a turn that answered a
    question begins with one. When the question is too far back to be read, or had an
    answer already (two sent at once), what they picked is read as said.
    """
    turns = list(chat.turns.filter(done=True).exclude(pk=exclude.pk).order_by("-pk")[:HISTORY_TURNS])
    turns.reverse()
    if not turns:
        return []
    rows = {}
    for row in chat.messages.filter(turn__in=turns).order_by("pk"):
        rows.setdefault(row.turn_id, []).append(row.data)
    messages = []
    for turn in turns:
        read = read_back(turn, rows.get(turn.pk, []), latest=turn is turns[-1])
        asked = {call["id"] for message in messages[-1:] for call in message.get("tool_calls") or []}
        if read and read[0]["role"] == "tool" and read[0]["tool_call_id"] not in asked:
            typed = len(read) > 1 and read[1]["role"] == "user"
            read[:1] = [] if typed else [{"role": "user", "content": turn.said}]
        messages += read
    return messages


def read_back(turn, rows, *, latest=False):
    """Return one turn's messages: its proposal as it ended up, and his line after.

    The latest turn, when it ended in a question, keeps what it read: the pick that
    answers it goes on with the rest of what they asked, and needs those ids.
    """
    proposed = {number: call for call in turn.calls for number in proposals.ids_of(call)}
    changes = {change.pk: change for change in turn.changes.all()} if turn.state == Turn.SAVED else {}
    questioned = any(call["function"]["name"] == ASK for data in rows for call in data.get("tool_calls") or [])
    reads = {} if latest and questioned else read_calls(rows)
    messages, waiting, asked = [], [], False
    for data in rows:
        role = data.get("role")
        if waiting and role != "tool":
            messages += [stand_in(call_id) for call_id in waiting]
            waiting = []
        message = data
        if role == "tool" and data.get("tool_call_id") in proposed:
            change = changes.get(proposed[data["tool_call_id"]].get("change_id"))
            message = {**data, "content": proposal_result(turn, change)}
        elif role == "tool" and data.get("tool_call_id") in reads:
            message = {**data, "content": READ_EARLIER}
        elif role == "assistant" and data.get("tool_calls"):
            message = {**data, "tool_calls": [without_facts(call) for call in data["tool_calls"]]}
        messages.append(message)
        if role == "assistant":
            calls = data.get("tool_calls") or []
            waiting = [call["id"] for call in calls]
            asked = asked or any(call["function"]["name"] == ASK for call in calls)
        elif role == "tool":
            waiting = [call_id for call_id in waiting if call_id != data.get("tool_call_id")]
    messages += [stand_in(call_id) for call_id in waiting if not asked]
    if turn.line and not asked and not waiting:
        messages.append({"role": "assistant", "content": turn.line})
    return messages


def without_facts(call):
    """Return a tool call as it is read back: an answer's facts are left out."""
    arguments = arguments_of(call)
    if call["function"]["name"] not in WITH_FACTS or arguments is None:
        return call
    arguments.pop("facts", None)
    return {**call, "function": {**call["function"], "arguments": json.dumps(arguments, ensure_ascii=False)}}


def read_calls(rows):
    """Return the ids of the reads a turn's rows asked for, by their tool calls."""
    from ai.guide import toolset  # noqa: PLC0415

    found = set()
    for data in rows:
        for call in data.get("tool_calls") or []:
            name = call["function"]["name"]
            if name in toolset.REGISTRY and name not in toolset.ENDING and name not in proposals.WRITES:
                found.add(call["id"])
    return found


def stand_in(call_id):
    """Return the result of a tool call never answered, since the API needs one."""
    return {"role": "tool", "tool_call_id": call_id, "content": chat_loop.NOT_RUN}


def proposal_result(turn, change):
    """Return what became of one proposed change, in the words the model reads.

    ``change`` is what it saved, if it did: an undo saves none of its own.
    """
    if turn.state == Turn.SAVED:
        saved = {"saved": True, **({"change_id": change.pk, "summary": change.summary} if change else {})}
        if change is not None and change.undone_at is not None:
            saved["undone"] = True
        return json.dumps(saved, ensure_ascii=False)
    if turn.state == Turn.DROPPED:
        failed = turn.trace.get("failed")
        note = f"The check failed and nothing was saved: {failed}" if failed else DROPPED_NOTE
        return json.dumps({"dropped": True, "note": note}, ensure_ascii=False)
    return json.dumps({"waiting": True})


def last_view(chat, *, exclude):
    """Return the view his last finished turn put on screen, or None."""
    last = last_turn(chat, exclude)
    view = last.view if last is not None else None
    return view if isinstance(view, dict) else None


def last_count(chat, *, exclude, offered):
    """Return the arguments of the count his last turn made, if it offered ``offered``.

    A reply under a count ("which month") is about that count: its days and kind.
    """
    last = last_turn(chat, exclude)
    if last is None or offered not in [reply.get("text") for reply in last.replies or []]:
        return None
    for row in chat.messages.filter(turn=last, data__role="assistant").order_by("-pk"):
        for call in row.data.get("tool_calls") or []:
            if call["function"]["name"] == "count":
                return arguments_of(call)
    return None


def medias_of(view):
    """Return the titles a view shows, as the app's summaries with their refs."""
    kind = (view or {}).get("kind")
    if kind == "title":
        return [view["title"]["media"]]
    if kind == "posts":
        found = [post["item"]["media"] for post in view["posts"]]
    elif kind in VIEW_ROWS:
        found = [row["media"] for row in view[VIEW_ROWS[kind]]]
    else:
        return []
    return [media for media in found if media.get("ref")]


def holding(chat, *, exclude):
    """Return a line saying what his last answer showed, so "it" is never lost.

    That is the title of a card, or the titles of a change, with the ids the tools use.
    None when it showed anything else: a grid, a question, a list.
    """
    view = last_view(chat, exclude=exclude)
    if view is None or view.get("kind") not in ("title", "posts"):
        return None
    names = [f"{media['title']} ({title_id(media['ref'])})" for media in medias_of(view)[:3]]
    if not names:
        return None
    return f'His last answer showed {", ".join(names)}: "it", "that" and "the one" mean that.'


def shown_ids(chat, *, exclude):
    """Return the ids of the titles his last turn put on screen, in the tools' form."""
    return {title_id(media["ref"]) for media in medias_of(last_view(chat, exclude=exclude))}


def recent_lines(chat, *, exclude):
    """Return the last few exchanges as (what they said, what he said), oldest first."""
    turns = chat.turns.filter(done=True).exclude(pk=exclude.pk).exclude(line="").order_by("-pk")[:RECENT_TURNS]
    return [(turn.said or "(picked)", turn.line) for turn in reversed(list(turns))]


def offered(chat):
    """Return the ids of the titles he has suggested in this thread, latest first."""
    ids = []
    for held in chat.turns.filter(done=True, view__kind="suggest").order_by("-pk").values_list("held_ids", flat=True)[:OFFERED_TURNS]:
        ids.extend(held)
    return list(dict.fromkeys(ids))


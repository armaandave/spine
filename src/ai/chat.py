"""The AI chat's agent loop: one turn, from the person's message to the model's answer.

The model reads the chat so far and the tools. When it asks for tools, they run as the
person and their results go back to it, round after round, until it answers in words.
Each message is saved as it happens, and the turn yields events for the phone: words as
they're written, and a step for each tool.
"""

import json

from ai import model_api, tools
from ai.models import ChatMessage
from app import user_calendar

# Most rounds of tool calls in one turn; a model stuck in a loop stops here.
MAX_ROUNDS = 8
IN_PROGRESS_LIMIT = 30
NOT_RUN = json.dumps({"error": "Not run: the chat was closed first."})
TOO_MANY_STEPS = "That took too many steps. Try asking in a simpler way."

RULES = """You are the assistant in Spine, this person's diary of movies, TV, anime, manga, games, books, \
comics and albums. You can read and change their Spine with the tools.

- Find a title with search first: each one has an id like tmdb/movie/603 that the other tools take.
- Stars go from 0.5 to 5. Days are the person's own calendar days, and a day left out means today.
- Changes save right away and can show in friends' feeds, so change only what they asked for, then say \
what you changed in a few words.
- Say something is done only after a tool's result shows it, and say what that result shows, not what \
you meant to do.
- When a name could be more than one title, pick the best-known match and say which one, with its year. \
Ask only when no match clearly stands out.
- Don't ask for stars, a review or a day they didn't give: log without them.
- Answer in a few short sentences of plain text: no markdown, tables or headings."""


def turn(chat, text, *, request, model=None):
    """Answer one message in a chat; yield events for the phone as they happen."""
    user = chat.user
    ChatMessage.objects.create(chat=chat, data={"role": "user", "content": text})
    chat.save(update_fields=["updated_at"])
    messages = [{"role": "system", "content": system_prompt(user, request)}, *history(chat)]
    definitions = tool_definitions()
    for _ in range(MAX_ROUNDS):
        try:
            reply = yield from model_api.stream(messages, definitions, model=model)
        except model_api.ModelError as error:
            yield {"type": "error", "message": str(error)}
            return
        message = reply.message()
        ChatMessage.objects.create(chat=chat, data=message, model=reply.model, usage=reply.usage)
        messages.append(message)
        if not reply.tool_calls:
            yield {"type": "done"}
            return
        for call in reply.tool_calls:
            name = call["function"]["name"]
            known = tools.TOOLS.get(name)
            yield {"type": "step", "tool": name, "title": known.title if known else name}
            result = {"role": "tool", "tool_call_id": call["id"], "content": run_call(call, user=user, request=request)}
            ChatMessage.objects.create(chat=chat, data=result)
            messages.append(result)
    yield {"type": "error", "message": TOO_MANY_STEPS}


def run_call(call, *, user, request):
    """Run one tool call; return the text the model reads back, an error included."""
    name = call["function"]["name"]
    if name not in tools.TOOLS:
        return json.dumps({"error": f"There's no tool named {name}."})
    try:
        arguments = json.loads(call["function"]["arguments"] or "{}")
    except ValueError:
        return json.dumps({"error": "The arguments weren't valid JSON."})
    output, failed = tools.run(name, arguments, user=user, request=request)
    if failed:
        return json.dumps({"error": output}, ensure_ascii=False)
    return output if isinstance(output, str) else json.dumps(output, ensure_ascii=False, default=str)


def history(chat):
    """Return the chat's messages for the model.

    A tool call whose result was never saved (the chat closed mid-turn) gets a stand-in
    result, since the API refuses a tool call left without one.
    """
    messages, waiting = [], []
    for row in chat.messages.all():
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

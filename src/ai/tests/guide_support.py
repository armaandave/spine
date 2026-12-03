"""A stand-in for the model API and a reader of the guide's events, for its tests."""

import itertools
import json

from django.conf import settings

from ai.guide import why
from ai.model_api import ModelError, Reply

_call_ids = itertools.count(1)


def tool_call(tool_name, /, **arguments):
    """Return a tool call as the model API sends it, with an id of its own."""
    call = {"name": tool_name, "arguments": json.dumps(arguments)}
    return {"id": f"call_{next(_call_ids)}", "type": "function", "function": call}


def calls(*tool_calls):
    """Return a model step that asks for these tool calls."""
    return lambda _messages: Reply(model="fake", tool_calls=list(tool_calls))


def words(text):
    """Return a model step that answers in words."""
    return lambda _messages: Reply(model="fake", text=text)


def fails(message="The AI didn't answer."):
    """Return a model step that fails the way the model API does."""
    return lambda _messages: ModelError(message)


def last_result(messages):
    """Return the newest tool result in the messages, parsed when it is JSON."""
    for message in reversed(messages):
        if message.get("role") == "tool":
            try:
                return json.loads(message["content"])
            except ValueError:
                return message["content"]
    return None


class Cut(str):  # noqa: SLOT000 - a marker on a line, nothing more.
    """A line the voice is cut off in: it ran out of room and never finishes."""


class Scripted:
    """Stands in for ``model_api.stream``: the tool model plays its steps in order.

    A call with no tools is the voice or the fast model, and says the next of the
    ``lines``. What the tool model was sent each round is kept in ``rounds``, and what
    the voice was told in ``notes``. A script that runs out fails loudly, so a test
    can't pass by a model call it didn't plan. The tool model writing a line the voice
    couldn't (``model`` is the tool model's) says ``fallback`` when a test gives one,
    and is down otherwise; what it was told is kept in ``fallen_back``. The voice asked
    for the lines under a set of suggestions answers from ``whys`` (a list of the lines
    for each title, a step that makes the text, or an error) and is down when it has
    none; what it was asked is kept in ``asked``.
    """

    def __init__(self, *steps, lines=(), whys=(), fallback=None):
        """Keep the steps to play and the lines to say, each used once."""
        self.steps = list(steps)
        self.lines = list(lines)
        self.whys = list(whys)
        self.fallback = fallback
        self.rounds = []
        self.notes = []
        self.asked = []
        self.asked_of = []
        self.fallen_back = []

    def __call__(self, messages, tools, *, model=None, **extra):
        """Stream one model call, as ``model_api.stream`` does."""
        if tools is None and why.ASK in messages[-1]["content"]:
            return (yield from self.write_whys(messages, model))
        if tools is None and model == settings.AI_MODEL:
            return (yield from self.fall_back(messages))
        if tools is None:
            return (yield from self.speak(messages))
        self.rounds.append(list(messages))
        reply = self.steps.pop(0)(messages)
        if isinstance(reply, Exception):
            raise reply
        return reply
        # Never reached: it makes this a generator, as the real stream is.
        yield

    def fall_back(self, messages):
        """Write the line in the voice's place, or be down as the voice was."""
        self.fallen_back.append(messages[-1]["content"])
        if self.fallback is None:
            raise ModelError("down")
        for piece in self.fallback.split(" "):
            yield {"type": "text", "text": f"{piece} "}
        return Reply(model="fake-fallback", text=self.fallback, usage={"cost": 0}, finish="stop")

    def write_whys(self, messages, model=None):
        """Answer for the lines under suggestions: the next of ``whys``, or be down.

        The voice is asked first and, when it can't answer, the tool model: each takes
        the next of ``whys``, and ``asked_of`` keeps which model was asked.
        """
        self.asked.append(messages[-1]["content"])
        self.asked_of.append(model)
        step = self.whys.pop(0) if self.whys else ModelError("down")
        step = step(messages) if callable(step) else step
        if isinstance(step, Exception):
            raise step
        text = step if isinstance(step, str) else json.dumps({"lines": step})
        yield {"type": "text", "text": text}
        return Reply(model="fake-voice", text=text, usage={"cost": 0}, finish="length" if isinstance(step, Cut) else "stop")

    def speak(self, messages):
        """Say the next line piece by piece, and keep what the voice was told."""
        self.notes.append(messages[-1]["content"])
        line = self.lines.pop(0) if self.lines else "ok"
        if isinstance(line, Exception):
            raise line
        for piece in line.split(" "):
            yield {"type": "text", "text": f"{piece} "}
        return Reply(model="fake-voice", text=line, usage={"cost": 0}, finish="length" if isinstance(line, Cut) else "stop")


def events_of(response):
    """Read a streamed response to its end and return its events."""
    body = b"".join(response.streaming_content).decode()
    return [json.loads(part.removeprefix("data: ")) for part in body.split("\n\n") if part]


def kinds_of(events):
    """Return the types of the events, in order."""
    return [event["type"] for event in events]


def turn_of(events):
    """Return the whole turn the stream ended with."""
    return next(event["turn"] for event in events if event["type"] == "turn_done")

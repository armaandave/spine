"""The chat's model, reached through an OpenAI-style chat API (OpenRouter by default).

Nearly every provider speaks this API, so the model is just a setting. The reply streams
as server-sent events: its words and tool calls arrive in pieces, and the last event has
the usage.
"""

import json
import logging
from dataclasses import dataclass, field
from threading import Lock
from time import monotonic

import httpx
from django.conf import settings

logger = logging.getLogger(__name__)

# Seconds to connect, and most to wait for the next piece of a reply.
TIMEOUT = httpx.Timeout(90, connect=10)
# Seconds an idle connection is kept for the next message: httpx alone keeps it for 5.
KEPT_OPEN = 60
MAX_TOKENS = 2000
# Only hosts that keep nothing of what they are sent. A model that has none is refused.
KEEPS_NOTHING = {"zdr": True}
NO_ANSWER = "The AI didn't answer. Try again in a moment."
NOT_SET_UP = "AI isn't set up on this server."
# Seconds nothing is asked once the key has no credit left: a message is then one failed
# request and one line in the log, not one for every try and every line he writes.
OUT_FOR = 30


class ModelError(Exception):
    """The model API failed; the message is plain enough to show the person."""


class NoModelError(ModelError):
    """There is no model to ask: the server has no key, or the key no credit left."""


@dataclass
class Reply:
    """One finished reply: its words, the tools it asks for, and what it cost."""

    model: str
    text: str = ""
    tool_calls: list = field(default_factory=list)
    reasoning_details: list = field(default_factory=list)
    usage: dict | None = None
    # Why it stopped, as the provider says: "stop", or "length" when it ran out of room.
    finish: str = ""

    def message(self):
        """Return the reply as the assistant message the API takes back."""
        message = {"role": "assistant", "content": self.text or None}
        if self.tool_calls:
            message["tool_calls"] = self.tool_calls
        if self.reasoning_details:
            # A reasoning model reads its own reasoning back to carry on after a tool.
            message["reasoning_details"] = self.reasoning_details
        return message


_client = None


def warm_client():
    """Return the one client the guide's calls share, so none opens a new connection."""
    global _client  # noqa: PLW0603
    if _client is None:
        _client = httpx.Client(timeout=TIMEOUT, limits=httpx.Limits(keepalive_expiry=KEPT_OPEN))
    return _client


# Until when (on the monotonic clock) the key is taken to have no credit left.
_out_until = 0.0
_out_lock = Lock()


def failure(model, code, why, what):
    """Return the error for a host that failed (``code``), with its reason in the log.

    With no credit left the host answers 402, or 403 once the key's own limit is used
    up. That is one line in the log, easy to find: someone has to add credit.
    """
    global _out_until  # noqa: PLW0603
    if code != 402 and not (code == 403 and "limit exceeded" in str(why).lower()):
        logger.warning("AI model %s %s: %s", model, what, why)
        return ModelError(NO_ANSWER)
    with _out_lock:
        if monotonic() >= _out_until:
            logger.error("The AI key has no credit left: %s", why)
        _out_until = monotonic() + OUT_FOR
    return NoModelError(NO_ANSWER)


def stream(messages, tools, *, model=None, client=None, deadline=None, **extra):
    """Ask the model; yield its words as text events, and return the whole Reply.

    ``client`` reuses a connection; ``extra`` adds to the request, such as the reasoning
    effort or a smaller token limit. The reply has until ``deadline`` (on the monotonic
    clock), however much the host sends to keep the connection open.
    """
    model = model or settings.AI_MODEL
    if not settings.AI_API_KEY:
        raise NoModelError(NOT_SET_UP)
    if monotonic() < _out_until:
        raise NoModelError(NO_ANSWER)
    body = {
        "model": model,
        "messages": messages,
        "stream": True,
        "stream_options": {"include_usage": True},
        "max_tokens": MAX_TOKENS,
        "provider": KEEPS_NOTHING,
        **({"tools": tools} if tools else {}),
        **extra,
    }
    try:
        with (client or httpx).stream(
            "POST",
            f"{settings.AI_BASE_URL.rstrip('/')}/chat/completions",
            headers={"Authorization": f"Bearer {settings.AI_API_KEY}"},
            json=body,
            timeout=TIMEOUT if deadline is None else until(deadline),
        ) as response:
            if response.status_code >= 400:
                raise failure(model, response.status_code, reason(response.read()), f"answered {response.status_code}")
            return (yield from read_stream(in_time(response.iter_lines(), model, deadline), model))
    except httpx.HTTPError as error:
        logger.warning("AI model %s failed: %s", model, error)
        raise ModelError(NO_ANSWER) from error


def reason(body):
    """Return why a host says it failed, for the log, and nothing else it sends back.

    What comes beside the message can quote what people wrote: the words it flagged, or
    the answer of the host behind it.
    """
    try:
        error = json.loads(body)["error"]
        return error["message"] if isinstance(error, dict) else error
    except (ValueError, LookupError, TypeError):
        return "no reason"


def until(deadline):
    """Return the timeouts that leave no wait longer than what is left until then."""
    left = max(deadline - monotonic(), 0.001)
    return httpx.Timeout(min(left, TIMEOUT.read), connect=min(left, TIMEOUT.connect))


def in_time(lines, model, deadline):
    """Yield the lines of a reply until the deadline, if there is one."""
    for line in lines:
        if deadline is not None and monotonic() > deadline:
            logger.warning("AI model %s ran out of time", model)
            raise ModelError(NO_ANSWER)
        yield line


def collect(stream):
    """Read a stream to its end, with no one to show the words to; return the Reply."""
    try:
        while True:
            next(stream)
    except StopIteration as done:
        return done.value


def read_stream(lines, model):
    """Read the reply's events; yield its words as they come, and return the Reply."""
    reply = Reply(model=model)
    calls = {}
    provider = None
    for chunk in chunks(lines, model):
        # OpenRouter names the host that served it: one model's hosts differ in quality.
        provider = chunk.get("provider") or provider
        if chunk.get("usage"):
            reply.usage = chunk["usage"]
        for choice in chunk.get("choices") or []:
            reply.finish = choice.get("finish_reason") or reply.finish
            delta = choice.get("delta") or {}
            if delta.get("content"):
                reply.text += delta["content"]
                yield {"type": "text", "text": delta["content"]}
            for piece in delta.get("tool_calls") or []:
                add_tool_call_piece(calls, piece)
            for piece in delta.get("reasoning_details") or []:
                add_reasoning_piece(reply.reasoning_details, piece)
    reply.tool_calls = [calls[index] for index in sorted(calls)]
    if provider:
        reply.usage = {**(reply.usage or {}), "provider": provider}
    return reply


def chunks(lines, model):
    """Yield each event's JSON until [DONE]; an error event raises ModelError."""
    for line in lines:
        # Blank lines end events, and lines starting ":" only keep the connection open.
        if not line.startswith("data:"):
            continue
        data = line.removeprefix("data:").strip()
        if data == "[DONE]":
            return
        try:
            chunk = json.loads(data)
        except ValueError as error:
            raise ModelError(NO_ANSWER) from error
        if chunk.get("error"):
            code = chunk["error"].get("code") if isinstance(chunk["error"], dict) else None
            raise failure(model, code, reason(data), "stopped")
        yield chunk


def add_tool_call_piece(calls, piece):
    """Add a streamed piece of a tool call: the id comes once, the rest in parts."""
    call = calls.setdefault(
        piece.get("index", 0),
        {"id": "", "type": "function", "function": {"name": "", "arguments": ""}},
    )
    call["id"] = piece.get("id") or call["id"]
    function = piece.get("function") or {}
    call["function"]["name"] += function.get("name") or ""
    call["function"]["arguments"] += function.get("arguments") or ""


def add_reasoning_piece(details, piece):
    """Add a streamed piece of reasoning, joining text of pieces with the same index."""
    for detail in details:
        if detail.get("index", 0) == piece.get("index", 0) and detail.get("type") == piece.get("type"):
            for key, value in piece.items():
                if key in {"text", "summary", "data"} and isinstance(value, str):
                    detail[key] = detail.get(key, "") + value
                elif value is not None:
                    detail[key] = value
            return
    details.append(dict(piece))

"""The chat's models, all reached through Spine's own Cloudflare AI Gateway.

One gateway puts every model's spend on one Cloudflare bill, split by what each call
is for. Claude goes through it to Anthropic's own Messages API, which keeps the prompt
cache and the thinking settings; any other model goes through the gateway's
OpenAI-style API. Either way the reply streams as server-sent events: its words and
tool calls arrive in pieces, and are read into the same Reply.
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
# What people write is kept by nobody: the gateway keeps no log of it (what each call
# cost, and its label, are counted all the same), and Cloudflare sends it only to hosts
# that keep nothing, where the model has one (Claude does).
KEEPS_NOTHING = {"cf-aig-collect-log": "false", "cf-aig-zdr": "true"}
# Added to every call's label beside its feature: the eval commands add {"run": "eval"}.
LABEL = {}
# A model id starting with this is Claude, asked through Anthropic's own API.
CLAUDE = "anthropic/"
ANTHROPIC_VERSION = "2023-06-01"
# Claude's reasons for stopping, in the words the OpenAI-style API uses.
FINISH = {"max_tokens": "length", "tool_use": "tool_calls"}
THINKING = {"thinking", "redacted_thinking"}
NO_ANSWER = "The AI didn't answer. Try again in a moment."
NOT_SET_UP = "AI isn't set up on this server."
# Seconds nothing is asked once the credit has run out: a message is then one failed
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


# Until when (on the monotonic clock) the credit is taken to have run out.
_out_until = 0.0
_out_lock = Lock()


def failure(model, code, why, what):
    """Return the error for a host that failed (``code``), with its reason in the log.

    With no credit left the gateway answers 402. That is one line in the log, easy to
    find: someone has to add credit.
    """
    global _out_until  # noqa: PLW0603
    if code != 402:
        logger.warning("AI model %s %s: %s", model, what, why)
        return ModelError(NO_ANSWER)
    with _out_lock:
        if monotonic() >= _out_until:
            logger.error("The AI Gateway has no credit left: %s", why)
        _out_until = monotonic() + OUT_FOR
    return NoModelError(NO_ANSWER)


def stream(messages, tools, *, feature, model=None, client=None, deadline=None, **extra):
    """Ask the model; yield its words as text events, and return the whole Reply.

    ``messages`` and ``tools`` are OpenAI-style, whichever API the model is asked
    through. ``feature`` names what the call is for, so its spend can be told apart.
    ``client`` reuses a connection; ``extra`` adds to the request, such as the reasoning
    effort or a smaller token limit. The reply has until ``deadline`` (on the monotonic
    clock), however much the host sends to keep the connection open.
    """
    model = model or settings.AI_MODEL
    if not (settings.AI_GATEWAY_URL and settings.AI_GATEWAY_TOKEN):
        raise NoModelError(NOT_SET_UP)
    if monotonic() < _out_until:
        raise NoModelError(NO_ANSWER)
    headers = {
        "cf-aig-authorization": f"Bearer {settings.AI_GATEWAY_TOKEN}",
        "cf-aig-metadata": json.dumps({"feature": feature, **LABEL}),
        **KEEPS_NOTHING,
    }
    if model.startswith(CLAUDE):
        path, body, read = "anthropic/v1/messages", claude_body(messages, tools, model.removeprefix(CLAUDE), extra), read_claude
        headers["anthropic-version"] = ANTHROPIC_VERSION
    else:
        path, body, read = "compat/chat/completions", openai_body(messages, tools, model, extra), read_stream
    try:
        with (client or httpx).stream(
            "POST",
            f"{settings.AI_GATEWAY_URL.rstrip('/')}/{path}",
            headers=headers,
            json=body,
            timeout=TIMEOUT if deadline is None else until(deadline),
        ) as response:
            if response.status_code >= 400:
                raise failure(model, response.status_code, reason(response.read()), f"answered {response.status_code}")
            return (yield from read(in_time(response.iter_lines(), model, deadline), model))
    except httpx.HTTPError as error:
        logger.warning("AI model %s failed: %s", model, error)
        raise ModelError(NO_ANSWER) from error


def openai_body(messages, tools, model, extra):
    """Return the OpenAI-style request; ``reasoning`` {"effort": ...} is its effort."""
    effort = (extra.pop("reasoning", None) or {}).get("effort")
    return {
        "model": model,
        "messages": messages,
        "stream": True,
        "stream_options": {"include_usage": True},
        "max_tokens": MAX_TOKENS,
        **({"tools": tools} if tools else {}),
        **({"reasoning_effort": effort} if effort else {}),
        **extra,
    }


def claude_body(messages, tools, model, extra):
    """Return the same ask as Claude's Messages API takes it.

    ``reasoning`` {"effort": ...} sets how hard Claude thinks, and {"enabled": False}
    turns its thinking off. Claude writes JSON from the prompt alone, so
    ``response_format`` is left out.
    """
    system, turns = claude_turns(messages)
    body = {"model": model, "max_tokens": extra.get("max_tokens", MAX_TOKENS), "stream": True, "messages": turns}
    if system:
        body["system"] = system
    if tools:
        functions = (tool["function"] for tool in tools)
        body["tools"] = [{"name": f["name"], "description": f.get("description", ""), "input_schema": f["parameters"]} for f in functions]
    reasoning = extra.get("reasoning") or {}
    if reasoning.get("enabled") is False:
        body["thinking"] = {"type": "disabled"}
    elif reasoning.get("effort"):
        body["output_config"] = {"effort": reasoning["effort"]}
    return body


def claude_turns(messages):
    """Return OpenAI-style messages as Claude takes them: system blocks, then turns.

    A reply's tool calls become tool_use blocks after its words, behind the thinking it
    did first; the tools' answers become tool_result blocks in one turn of theirs.
    Reasoning kept from another host is left out: Claude reads back only its own.
    """
    system, turns = [], []
    for message in messages:
        role, content = message["role"], message.get("content")
        if role == "system" and not turns:
            system += text_blocks(content)
        elif role == "tool":
            result = {"type": "tool_result", "tool_use_id": message["tool_call_id"], "content": content or ""}
            if turns and turns[-1]["role"] == "user" and turns[-1]["content"][-1].get("type") == "tool_result":
                turns[-1]["content"].append(result)
            else:
                turns.append({"role": "user", "content": [result]})
        elif role == "assistant":
            thinking = [detail for detail in message.get("reasoning_details") or [] if detail.get("type") in THINKING]
            uses = [tool_use(call) for call in message.get("tool_calls") or []]
            turns.append({"role": "assistant", "content": thinking + text_blocks(content) + uses})
        else:
            turns.append({"role": role, "content": text_blocks(content)})
    return system, turns


def text_blocks(content):
    """Return a message's content as blocks: a string is one text block, blocks stay."""
    if isinstance(content, list):
        return [dict(block) for block in content]
    return [{"type": "text", "text": content}] if content else []


def tool_use(call):
    """Return an OpenAI-style tool call as Claude's tool_use block."""
    try:
        arguments = json.loads(call["function"]["arguments"] or "{}")
    except ValueError:
        arguments = {}
    return {"type": "tool_use", "id": call["id"], "name": call["function"]["name"], "input": arguments}


def reason(body):
    """Return why a host says it failed, for the log, and nothing else it sends back.

    What comes beside the message can quote what people wrote: the words it flagged, or
    the answer of the host behind it.
    """
    try:
        error = json.loads(body)["error"]
        # The gateway's own errors come as a list.
        error = error[0] if isinstance(error, list) else error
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


def read_claude(lines, model):
    """Read Claude's events; yield its words as they come, and return the Reply.

    Its tool calls come back OpenAI-style, and its thinking blocks as they are, to be
    sent back unchanged.
    """
    reply = Reply(model=model)
    blocks, usage = {}, {}
    for event in chunks(lines, model):
        kind, delta = event.get("type"), event.get("delta") or {}
        if kind == "message_start":
            usage = event["message"].get("usage") or {}
        elif kind == "content_block_start":
            blocks[event["index"]] = dict(event["content_block"])
        elif delta.get("type") == "text_delta":
            reply.text += delta["text"]
            yield {"type": "text", "text": delta["text"]}
        elif kind == "content_block_delta":
            add_claude_piece(blocks[event["index"]], delta)
        elif kind == "message_delta":
            reply.finish = FINISH.get(delta.get("stop_reason"), "stop")
            usage = {**usage, **(event.get("usage") or {})}
    for block in (blocks[index] for index in sorted(blocks)):
        if block["type"] == "tool_use":
            function = {"name": block["name"], "arguments": block.get("arguments") or "{}"}
            reply.tool_calls.append({"id": block["id"], "type": "function", "function": function})
        elif block["type"] in THINKING:
            reply.reasoning_details.append(block)
    reply.usage = usage_of(usage)
    return reply


def add_claude_piece(block, delta):
    """Add a streamed piece of a tool call's input, or of thinking, to its block."""
    if delta["type"] == "input_json_delta":
        block["arguments"] = block.get("arguments", "") + delta["partial_json"]
    elif delta["type"] == "thinking_delta":
        block["thinking"] += delta["thinking"]
    elif delta["type"] == "signature_delta":
        block["signature"] = delta["signature"]


def usage_of(usage):
    """Return Claude's usage in the OpenAI-style words the evals read."""
    cached, written = usage.get("cache_read_input_tokens") or 0, usage.get("cache_creation_input_tokens") or 0
    return {
        "prompt_tokens": (usage.get("input_tokens") or 0) + cached + written,
        "completion_tokens": usage.get("output_tokens") or 0,
        "prompt_tokens_details": {"cached_tokens": cached, "cache_write_tokens": written},
    }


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

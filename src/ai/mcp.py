"""Spine's MCP server: JSON-RPC on one POST endpoint (MCP's Streamable HTTP, stateless).

Each POST carries a JSON-RPC message and gets one JSON answer. There are no sessions
and no server-sent events, which MCP allows for a server that only answers. The tools
are ai.tools.
"""

import json

from ai import tools

# Newest first; a client asking for another gets the newest, as MCP says.
PROTOCOL_VERSIONS = ("2025-11-25", "2025-06-18", "2025-03-26")
SERVER_INFO = {"name": "spine", "title": "Spine", "version": "1.0.0"}
INSTRUCTIONS = (
    "Spine is this person's media diary: movies, TV, anime, manga, games, books, comics and "
    "albums. Find a title with search first: each one has an id like tmdb/movie/603 that the "
    "other tools take. Stars go from 0.5 to 5. Days are the person's own calendar days, and a "
    "day left out means today. Changes save right away and can show on their profile and in "
    "friends' feeds, so change only what they asked for."
)

PARSE_ERROR = -32700
INVALID_REQUEST = -32600
METHOD_NOT_FOUND = -32601
INVALID_PARAMS = -32602


def handle_body(body, *, user, request):
    """Answer a POST body: one message, or a batch from an older client.

    Returns the answer to send, or None when there's nothing to answer: notifications
    and responses only.
    """
    if isinstance(body, list):
        if not body:
            return error(None, INVALID_REQUEST, "Empty batch.")
        answers = [answer for message in body if (answer := handle(message, user=user, request=request))]
        return answers or None
    return handle(body, user=user, request=request)


def handle(message, *, user, request):
    """Answer one JSON-RPC message, or return None for a notification or a response."""
    if not isinstance(message, dict) or message.get("jsonrpc") != "2.0":
        return error(None, INVALID_REQUEST, "Not a JSON-RPC 2.0 message.")
    method, request_id, params = message.get("method"), message.get("id"), message.get("params") or {}
    # Notifications (notifications/initialized) and responses get no answer; this
    # server never asks the client anything, so a response needs nothing either.
    if "id" not in message or (method is None and ("result" in message or "error" in message)):
        return None
    if not isinstance(method, str):
        return error(request_id, INVALID_REQUEST, "The message has no method.")
    if not isinstance(params, dict):
        return error(request_id, INVALID_PARAMS, "params must be an object.")
    answer = METHODS.get(method)
    if answer is None:
        return error(request_id, METHOD_NOT_FOUND, f"Unknown method: {method}")
    return answer(request_id, params, user=user, request=request)


def initialize(request_id, params, **_):
    """Return the server's half of MCP's handshake."""
    asked = params.get("protocolVersion")
    return result(
        request_id,
        {
            "protocolVersion": asked if asked in PROTOCOL_VERSIONS else PROTOCOL_VERSIONS[0],
            "capabilities": {"tools": {"listChanged": False}},
            "serverInfo": SERVER_INFO,
            "instructions": INSTRUCTIONS,
        },
    )


def ping(request_id, params, **_):
    """Answer a ping."""
    return result(request_id, {})


def list_tools(request_id, params, **_):
    """Return every tool's name, description and parameters."""
    return result(request_id, {"tools": [tool.definition() for tool in tools.mcp_tools().values()]})


def call_tool(request_id, params, *, user, request):
    """Run a tool; its failures go back as a result the model reads, not an error."""
    name = params.get("name")
    if not isinstance(name, str) or name not in tools.mcp_tools():
        return error(request_id, INVALID_PARAMS, f"Unknown tool: {name}")
    arguments = params.get("arguments")
    if arguments is not None and not isinstance(arguments, dict):
        return error(request_id, INVALID_PARAMS, "arguments must be an object.")
    output, failed = tools.run(name, arguments or {}, user=user, request=request)
    text = output if isinstance(output, str) else json.dumps(output, ensure_ascii=False, default=str)
    return result(request_id, {"content": [{"type": "text", "text": text}], "isError": failed})


def result(request_id, value):
    """Return a JSON-RPC success."""
    return {"jsonrpc": "2.0", "id": request_id, "result": value}


def error(request_id, code, message):
    """Return a JSON-RPC error."""
    return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}}


METHODS = {
    "initialize": initialize,
    "ping": ping,
    "tools/list": list_tools,
    "tools/call": call_tool,
}

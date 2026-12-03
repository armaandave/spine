import json

from django.http import StreamingHttpResponse
from django.shortcuts import get_object_or_404
from rest_framework import status
from rest_framework.authentication import BaseAuthentication, get_authorization_header
from rest_framework.exceptions import AuthenticationFailed
from rest_framework.permissions import IsAuthenticated
from rest_framework.renderers import JSONRenderer
from rest_framework.response import Response
from rest_framework.views import APIView

from ai import chat as chat_loop
from ai import mcp
from ai.models import Chat, McpToken

MAX_MESSAGE = 4000


class McpTokenAuthentication(BaseAuthentication):
    """Sign a request in by the MCP key in its ``Authorization: Bearer`` header.

    Only these keys: no cookies or app sign-ins, so a browser page can't borrow a
    signed-in session to call the tools.
    """

    def authenticate(self, request):
        scheme, _, key = get_authorization_header(request).decode(errors="replace").partition(" ")
        if scheme.lower() != "bearer" or not key.strip():
            return None
        token = McpToken.find(key.strip())
        if token is None:
            raise AuthenticationFailed("Unknown or revoked MCP key.")
        token.touch()
        return token.user, token

    def authenticate_header(self, request):
        return 'Bearer realm="spine-mcp"'


class McpView(APIView):
    """The MCP endpoint: POST one JSON-RPC message, get one JSON answer.

    GET and DELETE answer 405: this server opens no event streams and keeps no sessions,
    which MCP's Streamable HTTP allows.
    """

    authentication_classes = [McpTokenAuthentication]
    permission_classes = [IsAuthenticated]
    renderer_classes = [JSONRenderer]
    # The body is read here, so a bad one gets JSON-RPC's parse error, not a 400.
    parser_classes = []

    def post(self, request):
        try:
            body = json.loads(request.body)
        except (UnicodeDecodeError, ValueError):
            return Response(mcp.error(None, mcp.PARSE_ERROR, "Parse error."))
        answer = mcp.handle_body(body, user=request.user, request=request)
        if answer is None:
            return Response(status=status.HTTP_202_ACCEPTED)
        return Response(answer)


class ChatView(APIView):
    """POST {"message", "chat"}: chat is an earlier chat's id, or left out to start one.

    To answer a question, send {"chat", "pick"} instead: pick is the tapped option's
    number, from 0. The answer streams back as server-sent events, each one JSON object:
    chat (its id, first), text (words as they're written), step (a tool it runs), ask (a
    question with options to show, each with its poster), then done or error.
    """

    permission_classes = [IsAuthenticated]

    def post(self, request):
        if not request.user.ai_enabled:
            return Response({"detail": "Turn on AI in Settings first."}, status=status.HTTP_403_FORBIDDEN)
        data = request.data if isinstance(request.data, dict) else {}
        chat_id = data.get("chat")
        if chat_id is not None and (isinstance(chat_id, bool) or not isinstance(chat_id, int)):
            return Response({"chat": ["A chat's id is a number."]}, status=status.HTTP_400_BAD_REQUEST)
        pick = data.get("pick")
        text = None
        if pick is not None:
            if chat_id is None or isinstance(pick, bool) or not isinstance(pick, int):
                return Response({"pick": ["A pick is an option's number, with its chat."]}, status=status.HTTP_400_BAD_REQUEST)
        else:
            text = str(data.get("message") or "").strip()
            if not text or len(text) > MAX_MESSAGE:
                return Response(
                    {"message": [f"Send a message of 1 to {MAX_MESSAGE} characters."]},
                    status=status.HTTP_400_BAD_REQUEST,
                )
        if chat_id is None:
            chat = Chat.objects.create(user=request.user)
        else:
            chat = get_object_or_404(Chat, pk=chat_id, user=request.user)
        response = StreamingHttpResponse(chat_events(chat, text, pick, request), content_type="text/event-stream")
        response["Cache-Control"] = "no-cache"
        # Production's nginx holds a response back until it ends, unless told not to.
        response["X-Accel-Buffering"] = "no"
        return response


def chat_events(chat, text, pick, request):
    """Yield one turn's events as server-sent events, the chat's id first."""
    yield server_sent({"type": "chat", "id": chat.pk})
    for event in chat_loop.turn(chat, text, request=request, pick=pick):
        yield server_sent(event)


def server_sent(event):
    """Return one event in the server-sent events format."""
    return f"data: {json.dumps(event, ensure_ascii=False)}\n\n"

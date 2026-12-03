import json
import logging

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
from ai import mcp, tools
from ai.guide import engine, failures, proposals, thread
from ai.models import Chat, McpToken

logger = logging.getLogger(__name__)

MAX_MESSAGE = 4000
MAX_GREETING = 200
TURNED_OFF = {"detail": failures.SWITCHED_OFF}
NO_SUCH_KIND = {"media_type": [failures.BAD_KIND]}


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
            chat = get_object_or_404(Chat, pk=chat_id, user=request.user, is_guide=False)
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


def typed(value):
    """Return what they typed, without what no database or model can take.

    That is the NUL character, and half an emoji, which a keyboard can send.
    """
    return str(value or "").replace("\0", "").encode(errors="ignore").decode().strip()


def chosen_kind(data):
    """Return the kind of title a request holds him to, or None for every kind."""
    kind = data.get("media_type") or None
    return None if kind == "all" else kind


class GuideView(APIView):
    """The guide: his thread (GET) and one more exchange with him (POST).

    GET sends the newest turns, oldest first, with the opening page he starts a visit
    on, or with ``?media_type=<kind>`` the one for that kind; ``?before=<turn id>``
    pages back, with no opening. POST {"message",
    "media_type"}, or {"turn", "pick", "media_type"} to answer his question, streams the
    exchange as server-sent events: turn (its id, first), replies, view, line, then
    turn_done with the whole turn, or error.
    """

    permission_classes = [IsAuthenticated]

    def get(self, request):
        if not request.user.ai_enabled:
            return Response(TURNED_OFF, status=status.HTTP_403_FORBIDDEN)
        before = request.query_params.get("before")
        if before is not None and not before.isdecimal():
            return Response({"before": [failures.BAD_PAGE]}, status=status.HTTP_400_BAD_REQUEST)
        media_type = chosen_kind(request.query_params)
        if media_type is not None and media_type not in tools.TYPES:
            return Response(NO_SUCH_KIND, status=status.HTTP_400_BAD_REQUEST)
        before = int(before) if before else None
        return Response(thread.thread_page(request.user, request, before=before, media_type=media_type))

    def post(self, request):
        if not request.user.ai_enabled:
            return Response(TURNED_OFF, status=status.HTTP_403_FORBIDDEN)
        data = request.data if isinstance(request.data, dict) else {}
        media_type = chosen_kind(data)
        if media_type is not None and media_type not in tools.TYPES:
            return Response(NO_SUCH_KIND, status=status.HTTP_400_BAD_REQUEST)
        pick, asked, text = data.get("pick"), data.get("turn"), None
        if pick is not None:
            if any(isinstance(value, bool) or not isinstance(value, int) for value in (pick, asked)):
                return Response({"pick": [failures.BAD_PICK]}, status=status.HTTP_400_BAD_REQUEST)
        else:
            text = typed(data.get("message"))
            if not text or len(text) > MAX_MESSAGE:
                return Response({"message": [failures.BAD_MESSAGE]}, status=status.HTTP_400_BAD_REQUEST)
        events = engine.converse(
            request.user,
            request,
            text=text,
            asked=asked,
            pick=pick,
            media_type=media_type,
            greeting=typed(data.get("greeting"))[:MAX_GREETING] or None,
        )
        response = StreamingHttpResponse((server_sent(event) for event in events), content_type="text/event-stream")
        response["Cache-Control"] = "no-cache"
        # Production's nginx holds a response back until it ends, unless told not to.
        response["X-Accel-Buffering"] = "no"
        return response


class GuideCheckView(APIView):
    """POST {"yes": true | false}: the green check saves his waiting change or drops it.

    Answers {"turn"} as it stands. One still waiting wasn't saved: a provider was down,
    or the title changed since and its card is fresh, and another tap saves it. When
    nothing waits (a second tap, or another phone got there first) it answers 409 with
    the turn, and saves nothing again.
    """

    permission_classes = [IsAuthenticated]

    def post(self, request, turn_id):
        if not request.user.ai_enabled:
            return Response(TURNED_OFF, status=status.HTTP_403_FORBIDDEN)
        data = request.data if isinstance(request.data, dict) else {}
        if not isinstance(data.get("yes"), bool):
            return Response({"yes": [failures.BAD_CHECK]}, status=status.HTTP_400_BAD_REQUEST)
        turn = thread.turn_of(request.user, turn_id)
        if turn is None:
            return Response({"detail": failures.NOT_FOUND}, status=status.HTTP_404_NOT_FOUND)
        try:
            turn = thread.check(request.user, request, turn, yes=data["yes"])
        except proposals.NothingWaitingError as error:
            return Response({"detail": proposals.NOTHING_WAITING, "turn": thread.turn_json(error.turn)}, status=status.HTTP_409_CONFLICT)
        except Exception:
            # The change saves whole or not at all, so nothing was saved: say so.
            logger.exception("The guide's green check failed")
            return Response({"detail": failures.CANT_SAVE}, status=status.HTTP_500_INTERNAL_SERVER_ERROR)
        return Response({"turn": thread.turn_json(turn)})


class GuideTitlesView(APIView):
    """GET ?page=n: everything behind a grid he held, a page at a time, for its "+N"."""

    permission_classes = [IsAuthenticated]

    def get(self, request, turn_id):
        if not request.user.ai_enabled:
            return Response(TURNED_OFF, status=status.HTTP_403_FORBIDDEN)
        page = request.query_params.get("page", "1")
        if not page.isdecimal() or int(page) < 1:
            return Response({"page": [failures.BAD_PAGE]}, status=status.HTTP_400_BAD_REQUEST)
        turn = thread.turn_of(request.user, turn_id)
        if turn is None:
            return Response({"detail": failures.NOT_FOUND}, status=status.HTTP_404_NOT_FOUND)
        return Response(thread.titles_page(request.user, request, turn, int(page)))

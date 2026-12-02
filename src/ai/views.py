import json

from rest_framework import status
from rest_framework.authentication import BaseAuthentication, get_authorization_header
from rest_framework.exceptions import AuthenticationFailed
from rest_framework.permissions import IsAuthenticated
from rest_framework.renderers import JSONRenderer
from rest_framework.response import Response
from rest_framework.views import APIView

from ai import mcp
from ai.models import McpToken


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

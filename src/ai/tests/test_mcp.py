import json

from django.contrib.auth import get_user_model
from django.test import TestCase
from rest_framework import status
from rest_framework.test import APIClient

from ai import mcp, tools
from ai.models import McpToken

URL = "/api/v1/mcp/"


def message(method, params=None, request_id=1):
    """Return a JSON-RPC request."""
    body = {"jsonrpc": "2.0", "id": request_id, "method": method}
    if params is not None:
        body["params"] = params
    return body


class McpEndpointTests(TestCase):
    """The endpoint speaks MCP's JSON-RPC and lets in only live MCP keys."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="mcp-user", password="strong-password-123")
        self.token, self.key = McpToken.issue(self.user, "Claude")
        self.client = APIClient()

    def post(self, body, *, key=None):
        return self.client.post(
            URL,
            json.dumps(body) if not isinstance(body, str) else body,
            content_type="application/json",
            HTTP_AUTHORIZATION=f"Bearer {key or self.key}",
        )

    def test_only_a_live_mcp_key_signs_in(self):
        missing = self.client.post(URL, message("ping"), format="json")
        self.assertEqual(missing.status_code, status.HTTP_401_UNAUTHORIZED)
        self.assertIn("Bearer", missing["WWW-Authenticate"])
        self.assertEqual(self.post(message("ping"), key="spine_mcp_wrong").status_code, status.HTTP_401_UNAUTHORIZED)
        # A signed-in session is not a key.
        self.client.force_login(self.user)
        self.assertEqual(self.client.post(URL, message("ping"), format="json").status_code, status.HTTP_401_UNAUTHORIZED)
        self.client.logout()

        self.assertEqual(self.post(message("ping")).json(), {"jsonrpc": "2.0", "id": 1, "result": {}})
        self.token.refresh_from_db()
        self.assertIsNotNone(self.token.last_used_at)
        self.token.revoke()
        self.assertEqual(self.post(message("ping")).status_code, status.HTTP_401_UNAUTHORIZED)

    def test_initialize_agrees_a_protocol_version(self):
        asked = self.post(message("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}})).json()["result"]
        self.assertEqual(asked["protocolVersion"], "2025-06-18")
        self.assertEqual(asked["capabilities"], {"tools": {"listChanged": False}})
        self.assertTrue(asked["instructions"])
        unknown = self.post(message("initialize", {"protocolVersion": "1999-01-01"})).json()["result"]
        self.assertEqual(unknown["protocolVersion"], mcp.PROTOCOL_VERSIONS[0])

    def test_notifications_and_responses_get_no_answer(self):
        notification = self.post({"jsonrpc": "2.0", "method": "notifications/initialized"})
        self.assertEqual(notification.status_code, status.HTTP_202_ACCEPTED)
        self.assertEqual(notification.content, b"")
        response = self.post({"jsonrpc": "2.0", "id": 7, "result": {}})
        self.assertEqual(response.status_code, status.HTTP_202_ACCEPTED)

    def test_bad_messages_get_json_rpc_errors(self):
        def code(body):
            return self.post(body).json()["error"]["code"]

        self.assertEqual(code("{not json"), mcp.PARSE_ERROR)
        self.assertEqual(code({"id": 1, "method": "ping"}), mcp.INVALID_REQUEST)
        self.assertEqual(code(message("resources/list")), mcp.METHOD_NOT_FOUND)
        self.assertEqual(code(message("tools/call", {"name": "delete_everything"})), mcp.INVALID_PARAMS)
        self.assertEqual(code(message("tools/call", {"name": ["search"]})), mcp.INVALID_PARAMS)
        get = self.client.get(URL, HTTP_AUTHORIZATION=f"Bearer {self.key}")
        self.assertEqual(get.status_code, status.HTTP_405_METHOD_NOT_ALLOWED)

    def test_a_batch_answers_each_request(self):
        answers = self.post([message("ping", request_id=1), {"jsonrpc": "2.0", "method": "notifications/initialized"}, message("ping", request_id=2)]).json()
        self.assertEqual([answer["id"] for answer in answers], [1, 2])

    def test_tools_list_describes_every_tool(self):
        listed = self.post(message("tools/list")).json()["result"]["tools"]
        # The chat's own question tool isn't one: an MCP client asks in its own words.
        self.assertEqual({tool["name"] for tool in listed}, set(tools.TOOLS) - {"ask"})
        self.assertEqual(len(listed), 18)
        for tool in listed:
            schema = tool["inputSchema"]
            self.assertEqual(schema["type"], "object")
            self.assertLessEqual(set(schema["required"]), set(schema["properties"]), tool["name"])
            self.assertTrue(tool["description"], tool["name"])
        read_only = {tool["name"] for tool in listed if tool["annotations"]["readOnlyHint"]}
        self.assertEqual(
            read_only,
            {"search", "get_title", "my_library", "my_diary", "my_stats", "my_lists", "get_list", "upcoming_episodes"},
        )

    def test_a_failed_tool_is_a_result_the_model_reads(self):
        answer = self.post(message("tools/call", {"name": "get_title", "arguments": {"title": "Dune"}})).json()
        self.assertTrue(answer["result"]["isError"])
        self.assertTrue(answer["result"]["content"][0]["text"])

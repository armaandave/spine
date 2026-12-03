from io import StringIO

from django.contrib.auth import get_user_model
from django.core.management import call_command
from django.test import TestCase

from ai.models import KEY_PREFIX, McpToken


class McpTokenCommandTests(TestCase):
    """mcp_token makes a key that works, shows it once, and revokes it."""

    def test_create_list_and_revoke(self):
        user = get_user_model().objects.create_user(username="key-owner", password="strong-password-123")
        out = StringIO()
        call_command("mcp_token", "create", "key-owner", "--name", "Claude", stdout=out)
        key = next(line for line in out.getvalue().splitlines() if line.startswith(KEY_PREFIX))
        token = McpToken.find(key)
        self.assertEqual((token.user, token.name), (user, "Claude"))
        self.assertNotIn(key, token.key_hash)

        listing = StringIO()
        call_command("mcp_token", "list", stdout=listing)
        self.assertIn("key-owner", listing.getvalue())

        call_command("mcp_token", "revoke", str(token.pk), stdout=StringIO())
        self.assertIsNone(McpToken.find(key))

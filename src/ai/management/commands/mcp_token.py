"""Make, list or revoke the keys an agent uses to reach Spine's MCP server."""

from django.contrib.auth import get_user_model
from django.core.management.base import BaseCommand, CommandError

from ai.models import McpToken

MCP_PATH = "/api/v1/mcp/"


class Command(BaseCommand):
    """Manage MCP keys. A new key prints once; only its hash is stored."""

    help = (
        "MCP keys. create <username> [--name NAME]: make one and print it once. "
        "list [<username>]: show keys. revoke <id>: stop one working."
    )

    def add_arguments(self, parser):
        parser.add_argument("action", choices=["create", "list", "revoke"])
        parser.add_argument("target", nargs="?", help="create, list: a username. revoke: a key's id.")
        parser.add_argument("--name", default="MCP", help="create: what the key is for, like Claude.")

    def handle(self, *args, **options):
        action, target = options["action"], options["target"]
        if action == "create":
            self.create_key(target, options["name"])
        elif action == "list":
            self.list_keys(target)
        else:
            self.revoke_key(target)

    def create_key(self, username, name):
        """Make a key for a user and print it with how to connect."""
        user = self.user(username)
        token, key = McpToken.issue(user, name)
        self.stdout.write(f"Made key {token.pk} ({token.name}) for {user.get_username()}. It shows only now:")
        self.stdout.write(key)
        self.stdout.write(f"Connect to <server>{MCP_PATH} with the header Authorization: Bearer <key>")

    def list_keys(self, username):
        """Print keys, a user's or everyone's, newest first."""
        tokens = McpToken.objects.select_related("user")
        if username:
            tokens = tokens.filter(user=self.user(username))
        for token in tokens:
            state = f"revoked {token.revoked_at:%Y-%m-%d}" if token.revoked_at else "live"
            used = f"{token.last_used_at:%Y-%m-%d %H:%M}" if token.last_used_at else "never"
            self.stdout.write(
                f"{token.pk}  {token.user.get_username()}  {token.name}  "
                f"made {token.created_at:%Y-%m-%d}  used {used}  {state}",
            )
        if not tokens:
            self.stdout.write("No keys.")

    def revoke_key(self, token_id):
        """Stop a key working; its row stays."""
        if not str(token_id or "").isdigit():
            raise CommandError("revoke needs a key's id: see mcp_token list.")
        token = McpToken.objects.filter(pk=int(token_id)).first()
        if token is None:
            raise CommandError(f"No key {token_id}.")
        token.revoke()
        self.stdout.write(f"Revoked key {token.pk} ({token.name}).")

    @staticmethod
    def user(username):
        """Return the user with this username, or stop with an error."""
        if not username:
            raise CommandError("Name the user: mcp_token create <username>.")
        user = get_user_model().objects.filter(username=username).first()
        if user is None:
            raise CommandError(f"No user {username}.")
        return user

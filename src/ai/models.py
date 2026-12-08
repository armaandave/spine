import hashlib
import secrets
from datetime import timedelta

from django.conf import settings
from django.db import models
from django.utils import timezone

# Keys start with this, so a leaked one is easy to recognize.
KEY_PREFIX = "spine_mcp_"
# How stale last_used_at may get before a request writes it again.
LAST_USED_STEP = timedelta(minutes=1)


def hash_key(key):
    """Return the stored form of a key: its SHA-256, in hex."""
    return hashlib.sha256(key.encode()).hexdigest()


class McpToken(models.Model):
    """A long-lived key that lets an agent use Spine's tools as one person, over MCP.

    Only the key's hash is stored. The key itself is shown once, when it's made.
    The app's own sign-in tokens last 15 minutes, too short for an agent's config.
    """

    user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="mcp_tokens",
    )
    name = models.CharField(max_length=100)
    key_hash = models.CharField(max_length=64, unique=True)
    created_at = models.DateTimeField(auto_now_add=True)
    last_used_at = models.DateTimeField(null=True, blank=True)
    revoked_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ["-created_at"]

    def __str__(self):
        """Name the key and whose it is."""
        return f"{self.name} ({self.user})"

    @classmethod
    def issue(cls, user, name):
        """Make a token for the user; return it and its key, which nothing stores."""
        key = KEY_PREFIX + secrets.token_urlsafe(32)
        token = cls.objects.create(user=user, name=name, key_hash=hash_key(key))
        return token, key

    @classmethod
    def find(cls, key):
        """Return the live token for a key, or None when it's unknown or revoked."""
        return (
            cls.objects.select_related("user")
            .filter(key_hash=hash_key(key), revoked_at__isnull=True, user__is_active=True)
            .first()
        )

    def touch(self):
        """Record a use, at most once a minute so busy agents don't write every call."""
        now = timezone.now()
        if self.last_used_at is None or now - self.last_used_at >= LAST_USED_STEP:
            McpToken.objects.filter(pk=self.pk).update(last_used_at=now)
            self.last_used_at = now

    def revoke(self):
        """Stop the key working; the row stays so its uses can still be traced."""
        if self.revoked_at is None:
            self.revoked_at = timezone.now()
            self.save(update_fields=["revoked_at"])


class Chat(models.Model):
    """One conversation with the AI."""

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="ai_chats")
    # The guide's chat: one a person keeps for good, where the app's chats each start
    # new. The database fills it in too: the version before the guide doesn't know it,
    # and still starts chats while a deploy replaces it.
    is_guide = models.BooleanField(default=False, db_default=False)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        ordering = ["-updated_at"]
        constraints = [
            models.UniqueConstraint(
                fields=["user"],
                condition=models.Q(is_guide=True),
                name="one_guide_chat_per_user",
            ),
        ]

    def __str__(self):
        """Name the chat by whose it is and when it started."""
        return f"{self.user} {self.created_at:%Y-%m-%d %H:%M}"


class ChatMessage(models.Model):
    """One message of a chat, kept exactly as the model API sends and reads it.

    ``data`` is the message: {"role": "user" | "assistant" | "tool", "content", ...},
    with an assistant's tool calls and a tool's call id, so the chat goes back to the
    model unchanged.
    """

    chat = models.ForeignKey(Chat, on_delete=models.CASCADE, related_name="messages")
    # The guide's exchange this message belongs to; the app's chats have none.
    turn = models.ForeignKey("Turn", null=True, blank=True, on_delete=models.CASCADE, related_name="messages")
    data = models.JSONField()
    # Which model wrote an assistant message, and what it cost: tokens, and dollars
    # when the API says.
    model = models.CharField(max_length=100, blank=True, default="")
    usage = models.JSONField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["id"]

    def __str__(self):
        """Name the message by its role."""
        return f"{self.data.get('role')} in chat {self.chat_id}"


class Change(models.Model):
    """One change an AI made with the tools, and the API calls that put it back.

    ``undo`` is a list of {"method", "path", "data"} calls to Spine's own API, run in
    order as the person, or of the saves to take back (saves.py). A change with no exact
    way back says why in ``cant_undo``.
    A change from the app's chat keeps its chat, and goes with it; one from an MCP
    client has none. A chat can undo only its own changes. MCP clients share theirs:
    any of the person's keys can undo a change made with another.
    """

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="ai_changes")
    chat = models.ForeignKey(Chat, null=True, blank=True, on_delete=models.CASCADE, related_name="changes")
    # The guide's exchange whose green check saved it; the app's chats and MCP have
    # none.
    turn = models.ForeignKey("Turn", null=True, blank=True, on_delete=models.SET_NULL, related_name="changes")
    tool = models.CharField(max_length=50)
    summary = models.CharField(max_length=200)
    undo = models.JSONField(default=list)
    cant_undo = models.CharField(max_length=200, blank=True, default="")
    undone_at = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-id"]

    def __str__(self):
        """Name the change by what it did."""
        return self.summary


class Turn(models.Model):
    """One exchange with the guide: what they said, his line, and what he holds.

    ``view`` is what the app draws, saved as it was sent, so the thread reads back the
    same. A change he proposes isn't made: ``calls`` keep it as [{"tool", "args"}] while
    ``state`` is "waiting", and the green check runs them. ``after`` is his reaction,
    said once it's saved.
    """

    ANSWERED = "answered"
    WAITING = "waiting"
    SAVED = "saved"
    DROPPED = "dropped"
    STATES = [(ANSWERED, "Answered"), (WAITING, "Waiting"), (SAVED, "Saved"), (DROPPED, "Dropped")]

    chat = models.ForeignKey(Chat, on_delete=models.CASCADE, related_name="turns")
    said = models.TextField()
    line = models.TextField(blank=True, default="")
    after = models.TextField(blank=True, default="")
    view = models.JSONField(null=True, blank=True)
    # The titles behind a grid, in order: the "+N" page reads them again, up to date.
    held_ids = models.JSONField(default=list, blank=True)
    # The stars a grid of logs showed each title with, by the title's id as text.
    held_stars = models.JSONField(default=dict, blank=True)
    replies = models.JSONField(default=list, blank=True)
    state = models.CharField(max_length=10, choices=STATES, default=ANSWERED)
    # The kind of title this turn was held to ("" for every kind).
    media_type = models.CharField(max_length=20, blank=True, default="")
    calls = models.JSONField(default=list, blank=True)
    # Whether the turn reached its end; one cut short is never shown or read back.
    done = models.BooleanField(default=False)
    # What the turns after this one go on with: the day he asked for, the changes left
    # for later. With AI_GUIDE_TRACE, where the time and the money went too.
    trace = models.JSONField(default=dict, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["id"]

    def __str__(self):
        """Name the turn by what they said."""
        return f"{self.said[:40]} ({self.state})"

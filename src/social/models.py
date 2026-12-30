from django.apps import apps
from django.conf import settings
from django.db import models
from django.db.models import Exists, OuterRef, Q
from django.utils import timezone

from app import user_calendar


class FollowStatus(models.TextChoices):
    """Status values for one-way follow relationships."""

    PENDING = "pending", "Pending"
    ACCEPTED = "accepted", "Accepted"


class Visibility(models.TextChoices):
    """Visibility values shared by social surfaces."""

    PUBLIC = "public", "Public"
    FOLLOWERS = "followers", "Followers"
    PRIVATE = "private", "Private"
    UNLISTED = "unlisted", "Unlisted"


class Follow(models.Model):
    """One-way follow relationship between users."""

    from_user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="following_edges",
    )
    to_user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="follower_edges",
    )
    status = models.CharField(
        max_length=20,
        choices=FollowStatus.choices,
        default=FollowStatus.ACCEPTED,
    )
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["from_user", "to_user"],
                name="social_follow_unique_from_to",
            ),
            models.CheckConstraint(
                condition=~Q(from_user=models.F("to_user")),
                name="social_follow_no_self_follow",
            ),
        ]
        indexes = [
            models.Index(fields=["from_user", "status", "-created_at"]),
            models.Index(fields=["to_user", "status", "-created_at"]),
        ]


class Block(models.Model):
    """A user block relationship."""

    blocker = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="blocks_sent",
    )
    blocked = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="blocks_received",
    )
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["blocker", "blocked"],
                name="social_block_unique_blocker_blocked",
            ),
            models.CheckConstraint(
                condition=~Q(blocker=models.F("blocked")),
                name="social_block_no_self_block",
            ),
        ]
        indexes = [
            models.Index(fields=["blocker", "-created_at"]),
            models.Index(fields=["blocked", "-created_at"]),
        ]


class ContentLike(models.Model):
    """Like for a supported social target."""

    DIARY_ENTRY = "diary"
    CUSTOM_LIST = "list"
    PROGRESS_POST = "progress"

    TARGET_CHOICES = [
        (DIARY_ENTRY, "Diary entry"),
        (CUSTOM_LIST, "Custom list"),
        (PROGRESS_POST, "Progress post"),
    ]

    user = models.ForeignKey(settings.AUTH_USER_MODEL, on_delete=models.CASCADE)
    target_type = models.CharField(max_length=20, choices=TARGET_CHOICES)
    target_id = models.PositiveBigIntegerField()
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["user", "target_type", "target_id"],
                name="social_contentlike_unique_user_target",
            ),
        ]
        indexes = [
            models.Index(fields=["target_type", "target_id", "-created_at"]),
            models.Index(fields=["user", "-created_at"]),
        ]


class Activity(models.Model):
    """Materialized activity item for reverse-chronological feeds."""

    actor = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="activities",
    )
    verb = models.CharField(max_length=50)
    target_type = models.CharField(max_length=50)
    target_id = models.PositiveBigIntegerField()
    item = models.ForeignKey(
        "app.Item",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="activities",
    )
    visibility = models.CharField(
        max_length=20,
        choices=Visibility.choices,
        default=Visibility.PUBLIC,
    )
    snapshot = models.JSONField(default=dict, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at", "-id"]
        indexes = [
            models.Index(fields=["-created_at", "-id"]),
            models.Index(fields=["actor", "-created_at", "-id"]),
            models.Index(fields=["item", "-created_at", "-id"]),
        ]


class ProgressChange(models.Model):
    """Durable progress delta for tracked media."""

    # Starting a title is recorded as a step from 0 to 1 of this kind, so activity can
    # show "started reading" before any progress. It isn't progress itself.
    START = "start"
    # Rows that say what happened, not how far: a status move (paused, stopped, picked
    # back up), a retype of the same number, a title added to Planning. They hold value
    # 0 in previous and current, so they add nothing to any number.
    STATUS = "status"
    TOUCH = "touch"
    PLANNING = "planning"
    # What installed builds must never get as their latest progress change.
    NOT_PROGRESS = (START, STATUS, TOUCH, PLANNING)
    # What a status row says (AC-1).
    PAUSED = "paused"
    STOPPED = "stopped"
    PICKED_BACK_UP = "picked back up"
    # The snapshot key a game's second change of one save names its first one in, so
    # both show with the note the save came with.
    NOTED_WITH = "noted_with"
    # As long as a comment can be.
    NOTE_LENGTH = 2000

    actor = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="progress_changes",
    )
    item = models.ForeignKey(
        "app.Item",
        on_delete=models.CASCADE,
        related_name="progress_changes",
    )
    previous_progress = models.JSONField()
    current_progress = models.JSONField()
    created_at = models.DateTimeField(auto_now_add=True)
    # The phone's date when this was saved (docs/activity-contract.md, AC-2). Set by
    # each writer, never in save(): fixtures create a row and then move its created_at.
    # Empty only on rows written by code from before this column.
    saved_on = models.DateField(null=True, blank=True)
    # What the person wrote with this save. One with words is a row of its own in
    # Activity (AC-11). Both have a db_default, so code from before them still writes.
    note = models.TextField(blank=True, default="", db_default="")
    contains_spoilers = models.BooleanField(default=False, db_default=False)

    class Meta:
        ordering = ["-created_at", "-id"]
        indexes = [
            models.Index(fields=["actor", "item", "-created_at"]),
            models.Index(fields=["-created_at", "id"]),
        ]

    @classmethod
    def record_start(cls, actor, item, **context):
        """Record starting a title; context such as a journey id rides along."""

        def snapshot(value):
            return {
                "kind": cls.START,
                "value": value,
                "max": 1,
                "unit": cls.START,
                **context,
            }

        return cls.objects.create(
            actor=actor,
            item=item,
            previous_progress=snapshot(0),
            current_progress=snapshot(1),
            saved_on=user_calendar.today(actor),
        )

    @classmethod
    def record_status(cls, actor, item, move, **context):
        """Record a status move the person chose; a journey id or such rides along.

        It holds value 0 in previous and current and adds nothing to any number.
        """
        snapshot = {
            "kind": cls.STATUS,
            "value": 0,
            "max": None,
            "unit": cls.STATUS,
            "move": move,
            **context,
        }
        return cls.objects.create(
            actor=actor,
            item=item,
            previous_progress=snapshot,
            current_progress=snapshot,
            saved_on=user_calendar.today(actor),
        )

    @classmethod
    def record_note(
        cls,
        actor,
        item,
        saved_on,
        *,
        note,
        contains_spoilers=False,
        **context,
    ):
        """Record words written with a number that didn't move (AC-11).

        It holds value 0 in previous and current, as a retype does. The same words sent
        again with nothing saved in between are a retry after a lost answer, and add
        nothing but a spoiler mark the first one lacked.
        """
        read = {f"current_progress__{key}": value for key, value in context.items()}
        saves = cls.objects.filter(actor=actor, item=item, **read).order_by("-id")
        last = saves.exclude(note="").first()
        if (
            last
            and (last.note, last.saved_on) == (note, saved_on)
            # A game's second number names the note it was saved with.
            and all(
                save.current_progress.get(cls.NOTED_WITH) == last.pk
                for save in saves.filter(pk__gt=last.pk)
            )
        ):
            if contains_spoilers and not last.contains_spoilers:
                last.contains_spoilers = True
                last.save(update_fields=["contains_spoilers"])
            return None
        snapshot = {
            "kind": cls.TOUCH,
            "value": 0,
            "max": None,
            "unit": cls.TOUCH,
            **context,
        }
        return cls.objects.create(
            actor=actor,
            item=item,
            previous_progress=snapshot,
            current_progress=snapshot,
            saved_on=saved_on,
            note=note,
            contains_spoilers=contains_spoilers,
        )

    @classmethod
    def record_planning(cls, actor, item):
        """Record the person asking for Planning on a title they weren't planning.

        It says "on this day this person added this title to Planning" and nothing
        else: whether the title is in Planning now is the tracking row's status. It
        holds value 0 in previous and current and adds nothing to any number.
        """
        snapshot = {"kind": cls.PLANNING, "value": 0, "max": None, "unit": cls.PLANNING}
        return cls.objects.create(
            actor=actor,
            item=item,
            previous_progress=snapshot,
            current_progress=snapshot,
            saved_on=user_calendar.today(actor),
        )


class ProgressPost(models.Model):
    """What likes and comments on a day's progress attach to.

    A day's progress is computed from ``ProgressChange`` (docs/activity-contract.md),
    so it has no row of its own until someone first likes or comments on it. A save with
    a note has its own (`change`), apart from the rest of its day's (AC-11).
    """

    actor = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="progress_posts",
    )
    # "tv:<source>:<media_id>" for a show, "item:<id>" for anything else.
    title_key = models.CharField(max_length=120)
    day = models.DateField()
    # The save with a note this is on, which has its own row (AC-11); empty for a day's.
    change = models.ForeignKey(
        ProgressChange,
        null=True,
        blank=True,
        on_delete=models.CASCADE,
        related_name="posts",
    )
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["actor", "title_key", "day"],
                condition=Q(change__isnull=True),
                name="social_progresspost_unique_actor_title_day",
            ),
            models.UniqueConstraint(
                fields=["change"],
                condition=Q(change__isnull=False),
                name="social_progresspost_unique_change",
            ),
        ]


class CommentQuerySet(models.QuerySet):
    """Comments as a given person sees them."""

    def visible_to(self, viewer):
        """Leave out comments, and replies under them, from anyone across a block."""
        if not viewer or not viewer.is_authenticated:
            return self
        return (
            self.exclude(user__blocks_sent__blocked=viewer)
            .exclude(user__blocks_received__blocker=viewer)
            .exclude(parent__user__blocks_sent__blocked=viewer)
            .exclude(parent__user__blocks_received__blocker=viewer)
        )

    def counted(self):
        """Leave out deleted comments that stay only to hold their replies."""
        return self.filter(is_deleted=False)


class Comment(models.Model):
    """A comment on a log, a day's progress or a list, or a reply to one.

    Replies go one level deep: a reply's parent is always a top-level comment.
    """

    user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="comments",
    )
    diary_entry = models.ForeignKey(
        "app.DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.CASCADE,
        related_name="comments",
    )
    progress_post = models.ForeignKey(
        ProgressPost,
        null=True,
        blank=True,
        on_delete=models.CASCADE,
        related_name="comments",
    )
    custom_list = models.ForeignKey(
        "lists.CustomList",
        null=True,
        blank=True,
        on_delete=models.CASCADE,
        related_name="comments",
    )
    parent = models.ForeignKey(
        "self",
        null=True,
        blank=True,
        on_delete=models.CASCADE,
        related_name="replies",
    )
    body = models.TextField()
    # A deleted comment with replies stays, emptied, as "Comment deleted" above them.
    is_deleted = models.BooleanField(default=False)
    # The app's own ID for the send, so a retry after a lost answer posts nothing new.
    mutation_id = models.UUIDField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    objects = CommentQuerySet.as_manager()

    class Meta:
        ordering = ["created_at", "id"]
        constraints = [
            models.CheckConstraint(
                condition=(
                    Q(
                        diary_entry__isnull=False,
                        progress_post__isnull=True,
                        custom_list__isnull=True,
                    )
                    | Q(
                        diary_entry__isnull=True,
                        progress_post__isnull=False,
                        custom_list__isnull=True,
                    )
                    | Q(
                        diary_entry__isnull=True,
                        progress_post__isnull=True,
                        custom_list__isnull=False,
                    )
                ),
                name="social_comment_on_one_post",
            ),
            models.UniqueConstraint(
                fields=["user", "mutation_id"],
                name="social_comment_unique_user_mutation",
            ),
        ]

    @property
    def target(self):
        """Return what it's on, as likes and notifications name it: a type and an id."""
        if self.diary_entry_id:
            return ContentLike.DIARY_ENTRY, self.diary_entry_id
        if self.progress_post_id:
            return ContentLike.PROGRESS_POST, self.progress_post_id
        return ContentLike.CUSTOM_LIST, self.custom_list_id

    @property
    def target_owner_id(self):
        """Return whose log, day or list it's on."""
        if self.diary_entry_id:
            return self.diary_entry.user_id
        if self.progress_post_id:
            return self.progress_post.actor_id
        return self.custom_list.owner_id


class PushDevice(models.Model):
    """A phone's Apple push token, for the app it was issued to."""

    class Environment(models.TextChoices):
        SANDBOX = "sandbox", "Sandbox"
        PRODUCTION = "production", "Production"

    user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="push_devices",
    )
    # A token belongs to one install, so signing in as someone else moves it.
    token = models.CharField(max_length=200, unique=True)
    bundle_id = models.CharField(max_length=200)
    environment = models.CharField(max_length=20, choices=Environment.choices)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)


class NotificationQuerySet(models.QuerySet):
    """Notifications as their recipient sees them."""

    def visible_to(self, user):
        """Return a person's lines, leaving out anyone across a block.

        A line whose log, day's progress or list is gone goes too: its likes stay
        stored after it. So does one on a list that went private without them: only
        its owner and collaborators can open it.
        """
        diary_entry = apps.get_model("app", "DiaryEntry")
        custom_list = apps.get_model("lists", "CustomList")
        gone = (
            Q(target_type=ContentLike.DIARY_ENTRY)
            & ~Exists(diary_entry.objects.filter(id=OuterRef("target_id")))
        ) | (
            Q(target_type=ContentLike.CUSTOM_LIST)
            & ~Exists(
                custom_list.objects.filter(
                    ~Q(visibility=custom_list.Visibility.PRIVATE)
                    | custom_list.edited_by(user),
                    id=OuterRef("target_id"),
                )
            )
        ) | (
            Q(target_type=ContentLike.PROGRESS_POST)
            & ~Exists(ProgressPost.objects.filter(id=OuterRef("target_id")))
        )
        return (
            self.filter(recipient=user)
            .exclude(actor__blocks_sent__blocked=user)
            .exclude(actor__blocks_received__blocker=user)
            .exclude(gone)
        )


class Notification(models.Model):
    """One line on a person's notifications page.

    Likes on one thing share a line: its ``actor`` is the latest liker, and the page
    reads the rest from the likes. A comment's line goes when the comment does.
    """

    FOLLOW = "follow"
    FOLLOW_REQUEST = "follow_request"
    FOLLOW_ACCEPTED = "follow_accepted"
    LIKE = "like"
    COMMENT = "comment"
    REPLY = "reply"

    KIND_CHOICES = [
        (FOLLOW, "Started following you"),
        (FOLLOW_REQUEST, "Wants to follow you"),
        (FOLLOW_ACCEPTED, "Accepted your follow request"),
        (LIKE, "Liked your post"),
        (COMMENT, "Commented on your post"),
        (REPLY, "Replied to your comment"),
    ]

    recipient = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="notifications",
    )
    actor = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="notifications_sent",
    )
    kind = models.CharField(max_length=20, choices=KIND_CHOICES)
    # What a like, comment or reply is on: a ContentLike target type and id.
    target_type = models.CharField(max_length=20, blank=True, default="")
    target_id = models.PositiveBigIntegerField(null=True, blank=True)
    comment = models.ForeignKey(
        Comment,
        null=True,
        blank=True,
        on_delete=models.CASCADE,
        related_name="notifications",
    )
    # Moves to the top when another like joins the line.
    created_at = models.DateTimeField(default=timezone.now)
    seen = models.BooleanField(default=False)
    # A like line's newest like already pushed: the next push counts the ones after it.
    pushed_like_id = models.PositiveBigIntegerField(default=0)

    objects = NotificationQuerySet.as_manager()

    class Meta:
        ordering = ["-created_at", "-id"]
        indexes = [
            models.Index(fields=["recipient", "-created_at", "-id"]),
            models.Index(fields=["recipient", "kind", "target_type", "target_id"]),
        ]


class UserReport(models.Model):
    """A user reporting another user to the project owner."""

    reporter = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        on_delete=models.SET_NULL,
        related_name="reports_sent",
    )
    reported = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="reports_received",
    )
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at", "-id"]


class SocialAuditLog(models.Model):
    """Audit log for important social actions."""

    actor = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="social_audit_actions",
    )
    action = models.CharField(max_length=80)
    target_user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="social_audit_targets",
    )
    target_type = models.CharField(max_length=50, blank=True, default="")
    target_id = models.PositiveBigIntegerField(null=True, blank=True)
    metadata = models.JSONField(default=dict, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["-created_at", "-id"]
        indexes = [
            models.Index(fields=["actor", "-created_at"]),
            models.Index(fields=["target_user", "-created_at"]),
            models.Index(fields=["action", "-created_at"]),
        ]


class ShareLink(models.Model):
    """A log's or list's address for sharing, /@<user>/<kind>/<slug>, and its link card.

    A log has `entry` (kind: the title's type word); a list has `custom_list` and kind
    "list". A deleted one keeps its link, so the page can say so.

    The app draws the card and sends it with every share and after every edit; a
    card drawn before its last change isn't shown. `key` is the code a link to
    something only some people can see carries.
    """

    entry = models.OneToOneField(
        "app.DiaryEntry",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="share_link",
    )
    custom_list = models.OneToOneField(
        "lists.CustomList",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="share_link",
    )
    user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="share_links",
    )
    kind = models.CharField(max_length=20)
    slug = models.SlugField(max_length=120)
    key = models.CharField(max_length=32)
    title = models.CharField(max_length=255, blank=True, default="")
    picture = models.ImageField(upload_to="share-cards/", blank=True, default="")
    picture_drawn_for = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["user", "kind", "slug"],
                name="share_link_unique_address",
            ),
        ]


class TitleShare(models.Model):
    """A title's share link, /<kind>/<slug> ("/film/dune-part-two"), and its link card.

    Titles aren't personal: anyone may share one and the link is always public. Each
    share's app draws a card; the latest one kept is shown, and `picture_by` says whose.
    """

    item = models.OneToOneField(
        "app.Item",
        on_delete=models.CASCADE,
        related_name="title_share",
    )
    kind = models.CharField(max_length=20)
    slug = models.SlugField(max_length=120)
    picture = models.ImageField(upload_to="share-cards/", blank=True, default="")
    picture_by = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="+",
    )
    picture_at = models.DateTimeField(null=True, blank=True)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["kind", "slug"],
                name="title_share_unique_address",
            ),
        ]


class ProfileShare(models.Model):
    """A profile's share link, /@<user>, and the card its owner's app drew.

    A private account's link carries `key` (?s=...), so only the people it was sent
    to see the card. `picture_fingerprint` is what the profile showed when the card
    was drawn; a profile that has changed since shows no card until a new one comes.
    """

    user = models.OneToOneField(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="profile_share",
    )
    key = models.CharField(max_length=32)
    picture = models.ImageField(upload_to="share-cards/", blank=True, default="")
    picture_fingerprint = models.CharField(max_length=64, blank=True, default="")
    created_at = models.DateTimeField(auto_now_add=True)

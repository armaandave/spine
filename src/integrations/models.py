from django.conf import settings
from django.db import models
from django.utils import timezone

from app.models import Item, MediaTypes


class LetterboxdUriCache(models.Model):
    """Resolved Letterboxd URI to TMDB movie ID."""

    class Confidence(models.TextChoices):
        """Resolution method."""

        SCRAPE = "scrape", "Scrape"
        IMDB = "imdb", "IMDb"
        SEARCH = "search", "Search"
        # Someone put a film the import couldn't find on the title they chose.
        USER = "user", "User"

    uri = models.URLField(unique=True)
    tmdb_id = models.CharField(max_length=36)
    media_type = models.CharField(
        max_length=10,
        choices=MediaTypes,
        default=MediaTypes.MOVIE.value,
    )
    imdb_id = models.CharField(max_length=20, blank=True, null=True)
    resolved_at = models.DateTimeField(default=timezone.now)
    confidence = models.CharField(
        max_length=10,
        choices=Confidence.choices,
        blank=True,
        default="",
    )

    class Meta:
        """Meta options."""

        ordering = ["uri"]

    def __str__(self):
        """Return the cached URI."""
        return self.uri


class ImportRun(models.Model):
    """One import of a file queued from the app: its progress while it runs, and what came in."""

    class Status(models.TextChoices):
        """Where the import is."""

        QUEUED = "queued", "Queued"
        RUNNING = "running", "Running"
        SUCCEEDED = "succeeded", "Succeeded"
        FAILED = "failed", "Failed"

    user = models.ForeignKey(
        settings.AUTH_USER_MODEL,
        on_delete=models.CASCADE,
        related_name="import_runs",
    )
    source = models.CharField(max_length=20)
    mode = models.CharField(max_length=10)
    task_id = models.CharField(max_length=255, blank=True, default="", db_index=True)
    # The app's own ID for the upload, so a retry after a lost answer finds this run, and
    # a hash of what it asked for. Code from before these columns still saves runs.
    upload_id = models.UUIDField(null=True, blank=True)
    request_hash = models.CharField(max_length=64, blank=True, default="", db_default="")
    # The uploaded file the task reads, and when the task was handed to the queue: a run
    # with no such time may never have reached it, so a retry hands it over again.
    file_path = models.CharField(max_length=1024, blank=True, default="", db_default="")
    dispatched_at = models.DateTimeField(null=True, blank=True)
    status = models.CharField(max_length=10, choices=Status.choices, default=Status.QUEUED)
    created_at = models.DateTimeField(auto_now_add=True)
    updated_at = models.DateTimeField(auto_now=True)
    started_at = models.DateTimeField(null=True, blank=True)
    finished_at = models.DateTimeField(null=True, blank=True)
    # Titles in the file once it has been read, and titles found so far (then, once
    # finished, those found and those put on a title since).
    total = models.PositiveIntegerField(null=True, blank=True)
    matched = models.PositiveIntegerField(default=0)
    # The importer's own counts once finished, plus what titles put on later brought in.
    counts = models.JSONField(default=dict, blank=True)
    # The newest found titles as [source, media_type, media_id, image], newest last.
    posters = models.JSONField(default=list, blank=True)
    # Failed: the error to show. Succeeded: the import's summary text.
    message = models.TextField(blank=True, default="")
    # Warnings that aren't titles the import couldn't find.
    notes = models.JSONField(default=list, blank=True)
    # The app's Live Activity for this import, which the running task moves along.
    live_activity_token = models.CharField(max_length=200, blank=True, default="")
    live_activity_environment = models.CharField(max_length=20, blank=True, default="")
    live_activity_bundle_id = models.CharField(max_length=200, blank=True, default="")

    class Meta:
        """Meta options."""

        ordering = ["-created_at", "-id"]
        indexes = [models.Index(fields=["user", "source", "-created_at"])]
        constraints = [
            models.UniqueConstraint(
                fields=["user", "upload_id"],
                name="integrations_importrun_unique_user_upload",
            ),
        ]

    def __str__(self):
        """Return the source and status."""
        return f"{self.source} import {self.id} ({self.status})"


class ImportUnmatched(models.Model):
    """A title an import couldn't find, kept with everything the file had on it."""

    run = models.ForeignKey(ImportRun, on_delete=models.CASCADE, related_name="unmatched")
    # File order.
    position = models.PositiveIntegerField()
    title = models.TextField()
    year = models.PositiveIntegerField(null=True, blank=True)
    author = models.TextField(blank=True, default="")
    # The kind of title it goes on: movie or book.
    media_type = models.CharField(max_length=10)
    # What is waiting on it, by the importer's count keys.
    carries = models.JSONField(default=dict, blank=True)
    # The file's rows for it, JSON-safe, for the importer to replay onto a chosen title.
    file_data = models.JSONField(default=dict, blank=True)
    can_resolve = models.BooleanField(default=True)
    # The title its owner put it on, as a search row showed it.
    resolved_item = models.ForeignKey(
        Item,
        on_delete=models.SET_NULL,
        null=True,
        blank=True,
        related_name="+",
    )
    resolved_payload = models.JSONField(default=dict, blank=True)
    resolved_at = models.DateTimeField(null=True, blank=True)
    # What putting it on that title brought in, and what to take away to undo it.
    resolved_counts = models.JSONField(default=dict, blank=True)
    resolved_undo = models.JSONField(default=dict, blank=True)

    class Meta:
        """Meta options."""

        ordering = ["position", "id"]

    def __str__(self):
        """Return the file's title."""
        return self.title

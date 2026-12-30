"""Import runs: what a file import queued from the app is doing while it runs, and what came in.

Each file import task wraps its work in ``track(run_id, user_id)``. The importers report
through ``progress()``, which does nothing outside a tracked run: the titles in the file once
it's read, each title found, and each title the import couldn't find, with everything the
file had on it. Progress is written outside the importer's own transaction, at most every
couple of seconds, so the app's polls see it while the import runs, and the run's Live
Activity is moved along from here. When the run ends, its owner gets a push.
"""

import contextvars
import logging
import math
import time
from contextlib import contextmanager, suppress
from datetime import timedelta
from pathlib import Path
from types import SimpleNamespace

from celery import states
from django.conf import settings
from django.db import connection, transaction
from django.utils import timezone
from django_celery_results.models import TaskResult

from app.models import MediaTypes, Sources
from integrations.imports.helpers import MediaImportError
from integrations.models import ImportRun, ImportUnmatched
from social import push

logger = logging.getLogger(__name__)

# The sources an import run is kept for, in the order the app lists them.
SOURCES = ("letterboxd", "mal_export", "storygraph", "goodreads", "margins")
SOURCE_NAMES = {
    "letterboxd": "Letterboxd",
    "mal_export": "MyAnimeList",
    "storygraph": "StoryGraph",
    "goodreads": "Goodreads",
    "margins": "Margins",
}
NOUNS = {
    "letterboxd": ("film", "films"),
    "mal_export": ("title", "titles"),
    "storygraph": ("book", "books"),
    "goodreads": ("book", "books"),
    "margins": ("book", "books"),
}
UNEXPECTED_FAILURE_MESSAGE = "Import failed due to an unexpected error. Please try again later."
# The newest found titles a run keeps for its posters.
POSTERS_KEPT = 120
# Seconds between progress writes, and between Live Activity updates.
PROGRESS_EVERY = 2
LIVE_ACTIVITY_EVERY = 20
# How long the finished Live Activity stays on the Lock Screen.
LIVE_ACTIVITY_DISMISSAL = 60 * 60
# Before this much has been done, how long is left can't be told yet.
ESTIMATE_AFTER_TITLES = 5
ESTIMATE_AFTER_SECONDS = 10
# A run no task can still be working on: the task time limit has passed, with room to spare.
STALE_MARGIN = timedelta(hours=1)
OPEN = (ImportRun.Status.QUEUED, ImportRun.Status.RUNNING)
ENDED = (ImportRun.Status.SUCCEEDED, ImportRun.Status.FAILED)

_current = contextvars.ContextVar("import_run_progress", default=None)


def _now():
    """Monotonic seconds, for the write and push intervals."""
    return time.monotonic()


class NoProgress:
    """Progress outside a tracked run: nothing is kept."""

    finished = False

    def start(self, total):
        """Ignore the file's size."""

    def found(self, source, media_type, media_id, image=""):
        """Ignore a found title."""

    def found_item(self, item):
        """Ignore a found title."""

    def unmatched(self, **kwargs):
        """Ignore a title the import couldn't find."""

    def flush(self):
        """Nothing to write."""

    def finish(self, counts, warnings, message):
        """Nothing to record."""


NO_PROGRESS = NoProgress()


def progress():
    """Return the running import's progress, or one that keeps nothing outside a tracked run."""
    return _current.get() or NO_PROGRESS


def found_book(result):
    """Count a book search result the import found, under the source its Item takes."""
    progress().found(
        result.get("source") or Sources.HARDCOVER.value,
        MediaTypes.BOOK.value,
        result["media_id"],
        result.get("image") or "",
    )


# Putting a title the import couldn't find on a chosen one: nothing to look up.
NO_LOOKUPS = SimpleNamespace(resolve_rows=lambda rows: {})


def chosen_book(item):
    """Return a chosen book's Item as the search result an import of it would have found."""
    return {"media_id": item.media_id, "source": item.source, "title": item.title, "image": item.image}


def claim(run_id, user_id):
    """Take a queued run for this worker; False once it's been taken, ended or called off."""
    now = timezone.now()
    queued = ImportRun.objects.filter(pk=run_id, user_id=user_id, status=ImportRun.Status.QUEUED)
    return bool(queued.update(status=ImportRun.Status.RUNNING, started_at=now, updated_at=now))


@contextmanager
def track(run_id, user_id):
    """Report the wrapped import on its run, and record how it ended.

    Anything raised fails the run, with an import error's message or the generic one, and
    is raised again for the task to fail as before.
    """
    run = ImportRun.objects.filter(pk=run_id, user_id=user_id).first() if run_id else None
    if run is None:
        yield NO_PROGRESS
        return
    now = timezone.now()
    ImportRun.objects.filter(pk=run.pk).update(status=ImportRun.Status.RUNNING, started_at=now, updated_at=now)
    run.status, run.started_at = ImportRun.Status.RUNNING, now
    reporter = RunProgress(run)
    token = _current.set(reporter)
    try:
        yield reporter
    except BaseException as error:
        if not reporter.finished:
            reporter.fail(error)
        raise
    else:
        if not reporter.finished:
            reporter.finish({}, None, "")
    finally:
        _current.reset(token)


class RunProgress:
    """One tracked import's progress, written onto its run."""

    def __init__(self, run):
        """Start reporting on ``run``."""
        self.run = run
        self.total = None
        self.matched = 0
        # [source, media_type, media_id, image] for each found title, newest last.
        self.posters = []
        self.unmatched_rows = []
        # The warning lines that name a title the import couldn't find: not notes.
        self.unmatched_lines = set()
        self.finished = False
        self._found = set()
        # The importer's own transaction makes the depth deeper: nothing written inside it
        # would show before it commits, and the row would stay locked until then.
        self._depth = len(connection.atomic_blocks)
        self._started = _now()
        self._written = None
        self._pushed = None
        self._dirty = False
        self._dead_token = ""

    def start(self, total):
        """Record how many titles the file holds, once it's been read."""
        self.total = max(int(total or 0), 0)
        self._dirty = True
        self.flush()

    def found(self, source, media_type, media_id, image=""):
        """Count a title the import found; each title counts once."""
        key = (str(source), str(media_type), str(media_id))
        if not key[2] or key in self._found:
            return
        self._found.add(key)
        self.matched += 1
        self.posters.append([*key, "" if not image or image == settings.IMG_NONE else str(image)])
        del self.posters[:-POSTERS_KEPT]
        self._dirty = True
        self._save()
        self._live_activity()

    def found_item(self, item):
        """Count a found title by its Item."""
        self.found(item.source, item.media_type, item.media_id, item.image)

    def unmatched(  # noqa: PLR0913
        self,
        *,
        title,
        media_type,
        year=None,
        author="",
        carries=None,
        file_data=None,
        can_resolve=True,
        warnings=(),
    ):
        """Keep a title the import couldn't find, with what the file had on it.

        ``warnings`` are the importer's warning lines about it, which the run's notes leave out.
        """
        self.unmatched_rows.append(
            {
                "position": len(self.unmatched_rows),
                "title": str(title or ""),
                "year": year if isinstance(year, int) and year > 0 else None,
                "author": str(author or ""),
                "media_type": media_type,
                "carries": {key: int(value) for key, value in (carries or {}).items() if value},
                "file_data": file_data or {},
                "can_resolve": can_resolve,
            },
        )
        self.unmatched_lines.update(warnings)

    def flush(self):
        """Write what's been found now, as the import moves on to its writes."""
        self._save(force=True)

    def finish(self, counts, warnings, message):
        """Record a finished import: its counts, the titles to check, and its notes.

        The import's writes have committed by now, so it's done even when the titles to
        check or the notes can't be kept: then the run keeps what came in without them.
        """
        lines = [line for line in (warnings or "").splitlines() if line.strip()]
        notes = [line for line in dict.fromkeys(lines) if line not in self.unmatched_lines]
        self.total = self.matched + len(self.unmatched_rows)
        now = timezone.now()
        done = {
            "status": ImportRun.Status.SUCCEEDED,
            "finished_at": now,
            "total": self.total,
            "matched": self.matched,
            "counts": {key: int(value) for key, value in (counts or {}).items()},
            "posters": self.posters,
            "updated_at": now,
        }
        self.finished = True
        try:
            with transaction.atomic():
                ImportUnmatched.objects.bulk_create(
                    ImportUnmatched(run_id=self.run.pk, **row) for row in self.unmatched_rows
                )
                ImportRun.objects.filter(pk=self.run.pk).update(**done, message=message or "", notes=notes)
        except Exception:
            logger.exception("Couldn't keep all of import run %s; recording it done without it", self.run.pk)
            try:
                ImportRun.objects.filter(pk=self.run.pk).update(**done)
            except Exception:
                logger.exception("Couldn't record import run %s as done", self.run.pk)
                return
        self._send_live_activity(ended=True, phase="done")
        push_finished(self.run.pk)

    def fail(self, error):
        """Record an import that didn't finish, with the message its owner should see."""
        message = str(error).strip() if isinstance(error, MediaImportError) else ""
        now = timezone.now()
        self.finished = True
        try:
            ImportRun.objects.filter(pk=self.run.pk).update(
                status=ImportRun.Status.FAILED,
                finished_at=now,
                total=self.total,
                matched=self.matched,
                posters=self.posters,
                message=message or UNEXPECTED_FAILURE_MESSAGE,
                updated_at=now,
            )
        except Exception:
            logger.exception("Couldn't record import run %s as failed", self.run.pk)
            return
        self._send_live_activity(ended=True, phase="failed")
        push_finished(self.run.pk)

    def _inside_import_transaction(self):
        return len(connection.atomic_blocks) > self._depth

    def _save(self, *, force=False):
        if self._inside_import_transaction():
            return
        now = _now()
        if not force and self._written is not None and now - self._written < PROGRESS_EVERY:
            return
        if self._dirty:
            ImportRun.objects.filter(pk=self.run.pk).update(
                total=self.total,
                matched=self.matched,
                posters=self.posters,
                updated_at=timezone.now(),
            )
            self._written = now
            self._dirty = False
        if self._dead_token:
            self._clear_token()

    def _live_activity(self):
        now = _now()
        if self._pushed is not None and now - self._pushed < LIVE_ACTIVITY_EVERY:
            return
        self._pushed = now
        self._send_live_activity(ended=False, phase="running")

    def _minutes_left(self):
        if not self.total or self.matched < ESTIMATE_AFTER_TITLES:
            return None
        elapsed = _now() - self._started
        if elapsed < ESTIMATE_AFTER_SECONDS:
            return None
        remaining = elapsed * max(self.total - self.matched, 0) / self.matched
        return max(1, math.ceil(remaining / 60))

    def _send_live_activity(self, *, ended, phase):
        """Move the run's Live Activity along, or end it. Apple failing never fails the import."""
        try:
            registered = (
                ImportRun.objects.filter(pk=self.run.pk)
                .values("live_activity_token", "live_activity_environment", "live_activity_bundle_id")
                .first()
            )
            token = (registered or {}).get("live_activity_token")
            if not token:
                return
            stamp = int(time.time())
            aps = {
                "timestamp": stamp,
                "event": "end" if ended else "update",
                "content-state": {
                    "matched": self.matched,
                    "total": self.total or 0,
                    "minutesLeft": None if ended else self._minutes_left(),
                    "phase": phase,
                },
            }
            if ended:
                aps["dismissal-date"] = stamp + LIVE_ACTIVITY_DISMISSAL
            alive = push.send_live_activity(
                token,
                registered["live_activity_environment"],
                registered["live_activity_bundle_id"],
                {"aps": aps},
                priority=10 if ended else 5,
            )
            if not alive:
                self._dead_token = token
                if not self._inside_import_transaction():
                    self._clear_token()
        except Exception:
            logger.exception("Couldn't update the Live Activity of import run %s", self.run.pk)

    def _clear_token(self):
        ImportRun.objects.filter(pk=self.run.pk, live_activity_token=self._dead_token).update(
            live_activity_token="",
        )
        self._dead_token = ""


def finished_text(run, to_check=0):
    """Return the push that says a run has ended."""
    name = SOURCE_NAMES.get(run.source, run.source)
    if run.status != ImportRun.Status.SUCCEEDED:
        return f"Your {name} import didn't finish. Open Spine to see why."
    singular, plural = NOUNS.get(run.source, ("title", "titles"))
    noun = singular if run.matched == 1 else plural
    ending = f", {to_check} to check." if to_check else "."
    return f"Your {name} import is done: {run.matched} {noun} came in{ending}"


def push_finished(run_id):
    """Push to the run's owner that it has ended, whatever their other push switches say."""
    try:
        run = ImportRun.objects.select_related("user").get(pk=run_id)
        to_check = run.unmatched.filter(resolved_at__isnull=True).count()
        push.notify(run.user, finished_text(run, to_check), {"kind": "import", "id": run.pk})
    except Exception:
        logger.exception("Couldn't push the end of import run %s", run_id)


def settle(runs):
    """Fail the open runs no task is working on any more; return the runs as they stand now.

    A task that ended without ending its run, or a run older than the task time limit
    allows (a deploy stops the worker mid-import), didn't finish.
    """
    runs = list(runs)
    open_runs = [run for run in runs if run.status in OPEN]
    if not open_runs:
        return runs
    cutoff = timezone.now() - timedelta(seconds=settings.CELERY_TASK_TIME_LIMIT) - STALE_MARGIN
    ended = set(
        TaskResult.objects.filter(
            task_id__in=[run.task_id for run in open_runs if run.task_id],
            status__in=states.READY_STATES,
        ).values_list("task_id", flat=True),
    )
    for run in open_runs:
        if run.updated_at >= cutoff and run.task_id not in ended:
            continue
        now = timezone.now()
        changed = ImportRun.objects.filter(pk=run.pk, status=run.status).update(
            status=ImportRun.Status.FAILED,
            finished_at=now,
            message=UNEXPECTED_FAILURE_MESSAGE,
            updated_at=now,
        )
        if changed:
            run.status, run.finished_at, run.message, run.updated_at = (
                ImportRun.Status.FAILED,
                now,
                UNEXPECTED_FAILURE_MESSAGE,
                now,
            )
            if run.file_path:
                # No task will read it now.
                with suppress(OSError):
                    Path(run.file_path).unlink()
            _end_live_activity(run)
        else:
            run.refresh_from_db()
    return runs


def _end_live_activity(run):
    """End a settled run's Live Activity as failed. A push going wrong never fails the read."""
    try:
        reporter = RunProgress(run)
        reporter.total, reporter.matched = run.total, run.matched
        reporter._send_live_activity(ended=True, phase="failed")
    except Exception:
        logger.exception("Couldn't end the Live Activity of import run %s", run.pk)

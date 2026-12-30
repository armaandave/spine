import hashlib
import json
import os
import re
import tempfile
from contextlib import suppress
from pathlib import Path
from uuid import uuid4

from celery import states
from django.utils import timezone
from django_celery_results.models import TaskResult

from api.exceptions import MutationReused
from api.services import import_runs as run_service
from api.services.log_once import fingerprint
from integrations import import_runs, tasks
from integrations.imports import goodreads
from integrations.models import ImportRun

TASKS_BY_SOURCE = {
    "trakt": tasks.import_trakt,
    "mal": tasks.import_mal,
    "anilist": tasks.import_anilist,
    "kitsu": tasks.import_kitsu,
    "steam": tasks.import_steam,
    "yamtrack": tasks.import_yamtrack,
    "hltb": tasks.import_hltb,
    "imdb": tasks.import_imdb,
    "goodreads": tasks.import_goodreads,
    "letterboxd": tasks.import_letterboxd,
    "storygraph": tasks.import_storygraph,
    "margins": tasks.import_margins,
    "mal_export": tasks.import_mal_export,
}
# Uploads for these sources are spooled to a temp file the task deletes.
FILE_SUFFIXES = {
    "letterboxd": ".zip",
    "storygraph": ".csv",
    "margins": ".csv",
    "goodreads": ".csv",
    "mal_export": ".xml",
}
# A task's owner, in the kwargs Celery stores for it:
# "'user_id': 12" or '"user_id": 12'.
USER_ID = re.compile(r"""["']user_id["']\s*:\s*(\d+)""")


def goodreads_shelves(file):
    """Return a Goodreads export's custom shelves, for their owner to sort."""
    return goodreads.custom_shelves(goodreads.parse_export(file))


def queue_import(source, user, data, files=None):
    """Queue a supported once-only import."""
    task = TASKS_BY_SOURCE[source]
    mode = data["mode"]
    username = data.get("username")
    if source in FILE_SUFFIXES:
        uploaded_file = data.get("file") or (files.get("file") if files else None)
        run = _queue_file_import(task, source, user, data, uploaded_file)
        return {"task_id": run.task_id, "status": "queued"}
    if source in {"yamtrack", "hltb", "imdb"}:
        uploaded_file = data.get("file") or (files.get("file") if files else None)
        result = task.delay(file=uploaded_file, user_id=user.id, mode=mode)
    elif source == "trakt" or source == "anilist":
        result = task.delay(user_id=user.id, mode=mode, username=username)
    else:
        result = task.delay(username=username, user_id=user.id, mode=mode)
    return {"task_id": result.id, "status": "queued"}


def _queue_file_import(task, source, user, data, uploaded_file):
    """Keep a run for an uploaded file and hand it to the queue, once per upload ID.

    The run holds its task ID and file before the queue has it, so an answer lost at
    any point leaves a run the retry finds. A run whose hand-over may have failed is
    handed over again, under the same task ID, and the worker takes a run only once.
    """
    answers = {}
    if source == "goodreads" and "shelf_statuses" in data:
        answers["shelf_statuses"] = data["shelf_statuses"]
    mode = data["mode"]
    upload_id = data.get("upload_id")
    path, file_hash = _keep_file(uploaded_file, FILE_SUFFIXES[source])
    try:
        request_hash = fingerprint({"source": source, "mode": mode, "file": file_hash, **answers})
        # The run the app follows while the import runs, and finds it by afterwards.
        new_run = {
            "source": source,
            "mode": mode,
            "task_id": str(uuid4()),
            "request_hash": request_hash,
            "file_path": path,
        }
        if upload_id is None:
            run, created = ImportRun.objects.create(user=user, **new_run), True
        else:
            run, created = ImportRun.objects.get_or_create(user=user, upload_id=upload_id, defaults=new_run)
    except Exception:
        _remove_file(path)
        raise
    if not created:
        if run.request_hash != request_hash:
            _remove_file(path)
            raise MutationReused(detail="This import was already sent before you changed it. Start it again.")
        waiting = run.status == ImportRun.Status.QUEUED and run.dispatched_at is None
        if waiting and not Path(run.file_path).exists():
            run.file_path = path
            run.save(update_fields=["file_path"])
        else:
            _remove_file(path)
        if not waiting:
            return run
    kwargs = {"file_path": run.file_path, "user_id": user.id, "mode": mode, **answers, "run_id": run.pk}
    try:
        task.apply_async(kwargs=kwargs, task_id=run.task_id)
    except Exception:
        # The queue may have it all the same. A keyed upload's retry finds its run and
        # file; nothing finds an unkeyed one again, so it's called off.
        if upload_id is None:
            run.delete()
            _remove_file(path)
        raise
    ImportRun.objects.filter(pk=run.pk).update(dispatched_at=timezone.now())
    return run


def _keep_file(uploaded_file, suffix):
    """Write an upload to a temporary file; return its path and a hash of it."""
    digest = hashlib.sha256()
    fd, path = tempfile.mkstemp(suffix=suffix)
    try:
        with os.fdopen(fd, "wb") as tmp:
            chunks = uploaded_file.chunks() if hasattr(uploaded_file, "chunks") else [uploaded_file.read()]
            for chunk in chunks:
                digest.update(chunk)
                tmp.write(chunk)
    except Exception:
        _remove_file(path)
        raise
    return path, digest.hexdigest()


def _remove_file(path):
    with suppress(OSError):
        Path(path).unlink()


def task_status(task_id, user, request=None):
    """Return task status if it belongs to the current user.

    A task with a run is its run's owner's; any other is the user_id its kwargs name.
    """
    task = TaskResult.objects.filter(task_id=task_id).first()
    run = run_service.runs_of(user).filter(task_id=task_id).first()
    if run is None and (
        task is None
        or ImportRun.objects.filter(task_id=task_id).exists()
        or task_owner(task.task_kwargs) != user.id
    ):
        return None

    # The import run the app shows, for a file import queued from it.
    summary = run_service.run_summary(run, user, request) if run is not None else None
    state = task.status if task is not None else states.PENDING
    message = _result_message(task) if task is not None else None
    ended = _run_state(run)
    if ended is not None and state != ended and (ended == states.SUCCESS or state not in states.READY_STATES):
        # The run knows better: its titles are in, whatever went wrong after, or it
        # ended without its task saying so.
        state, message = ended, run.message or None
    text, _, problems = (message or "").partition(tasks.ERROR_TITLE.strip())
    return {
        "task_id": task_id,
        "task_name": task.task_name if task is not None else TASKS_BY_SOURCE[run.source].name,
        "status": state,
        "date_created": task.date_created if task is not None else run.created_at,
        "date_done": task.date_done if task is not None else run.finished_at,
        "result": message,
        # The same message in two parts: its first sentence, and a line for each
        # thing to check, such as a book that wasn't found.
        "summary": text.strip() or None,
        "problems": [line.strip() for line in problems.splitlines() if line.strip()],
        "run": summary,
    }


def _run_state(run):
    """Return the task state an ended run stands for, or None."""
    if run is None:
        return None
    return {
        ImportRun.Status.SUCCEEDED: states.SUCCESS,
        ImportRun.Status.FAILED: states.FAILURE,
    }.get(run.status)


def task_owner(kwargs_text):
    """Return the user id a task's stored kwargs name, or None."""
    match = USER_ID.search(kwargs_text or "")
    return int(match.group(1)) if match else None


def schedule_owner(schedule):
    """Return the user id a periodic import's kwargs name, or None."""
    try:
        user_id = json.loads(schedule.kwargs or "{}").get("user_id")
    except (TypeError, ValueError, AttributeError):
        return None
    return user_id if isinstance(user_id, int) else None


UNEXPECTED_FAILURE_MESSAGE = import_runs.UNEXPECTED_FAILURE_MESSAGE


def _result_message(task):
    """Return the stored task result as a message clients can show as-is.

    Celery stores results JSON-encoded: a success summary arrives quoted and a
    failure arrives as an exception payload. Import errors carry a user-facing
    message; anything else is reported generically so internals never leak.
    """
    if task.result is None:
        return None
    try:
        decoded = json.loads(task.result)
    except (TypeError, ValueError):
        return task.result

    if task.status == "FAILURE":
        if isinstance(decoded, dict) and decoded.get("exc_type") == "MediaImportError":
            message = decoded.get("exc_message")
            if isinstance(message, list):
                message = message[0] if message else None
            if isinstance(message, str) and message.strip():
                return message
        return UNEXPECTED_FAILURE_MESSAGE
    if isinstance(decoded, str):
        return decoded
    return task.result

import json
import os
import re
import tempfile
from contextlib import suppress
from pathlib import Path

from django_celery_results.models import TaskResult

from api.services import import_runs as run_service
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
        run = None
        fd, path = tempfile.mkstemp(suffix=FILE_SUFFIXES[source])
        try:
            with os.fdopen(fd, "wb") as tmp:
                if hasattr(uploaded_file, "chunks"):
                    for chunk in uploaded_file.chunks():
                        tmp.write(chunk)
                else:
                    tmp.write(uploaded_file.read())
            answers = {}
            if source == "goodreads" and "shelf_statuses" in data:
                answers["shelf_statuses"] = data["shelf_statuses"]
            # The run the app follows while the import runs, and finds it by afterwards.
            run = ImportRun.objects.create(user=user, source=source, mode=mode)
            result = task.delay(file_path=path, user_id=user.id, mode=mode, **answers, run_id=run.pk)
        except Exception:
            with suppress(OSError):
                Path(path).unlink()
            if run is not None:
                run.delete()
            raise
        ImportRun.objects.filter(pk=run.pk).update(task_id=result.id)
    elif source in {"yamtrack", "hltb", "imdb"}:
        uploaded_file = data.get("file") or (files.get("file") if files else None)
        result = task.delay(file=uploaded_file, user_id=user.id, mode=mode)
    elif source == "trakt" or source == "anilist":
        result = task.delay(user_id=user.id, mode=mode, username=username)
    else:
        result = task.delay(username=username, user_id=user.id, mode=mode)
    return {"task_id": result.id, "status": "queued"}


def task_status(task_id, user, request=None):
    """Return task status if it belongs to the current user.

    A task with a run is its run's owner's; any other is the user_id its kwargs name.
    """
    task = TaskResult.objects.filter(task_id=task_id).first()
    if task is None:
        return None

    run = run_service.runs_of(user).filter(task_id=task_id).first()
    if run is None and (
        ImportRun.objects.filter(task_id=task_id).exists() or task_owner(task.task_kwargs) != user.id
    ):
        return None

    message = _result_message(task)
    summary, _, problems = (message or "").partition(tasks.ERROR_TITLE.strip())
    return {
        "task_id": task.task_id,
        "task_name": task.task_name,
        "status": task.status,
        "date_created": task.date_created,
        "date_done": task.date_done,
        "result": message,
        # The same message in two parts: its first sentence, and a line for each
        # thing to check, such as a book that wasn't found.
        "summary": summary.strip() or None,
        "problems": [line.strip() for line in problems.splitlines() if line.strip()],
        # The import run the app shows, for a file import queued from it.
        "run": run_service.run_summary(run, user, request) if run is not None else None,
    }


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

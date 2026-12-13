import logging
import os
from functools import partial

from celery import shared_task
from django.contrib.auth import get_user_model
from django.db import transaction

import events
from api.services import stats_cache
from app.mixins import collect_external_rating_item_ids, disable_fetch_releases
from app.models import MediaTypes
from app.tasks import enqueue_external_rating_batches, sweep_item_metadata
from app.templatetags import app_tags
from integrations import import_runs
from integrations.imports import (
    anilist,
    goodreads,
    helpers,
    hltb,
    imdb,
    kitsu,
    letterboxd,
    mal,
    margins,
    mal_export,
    simkl,
    steam,
    storygraph,
    trakt,
    yamtrack,
)

logger = logging.getLogger(__name__)
ERROR_TITLE = "\n\n\n Couldn't import the following media: \n\n"
IMPORT_FILL_DELAY_SECONDS = 60
IMPORT_COUNT_LABELS = {
    "diary": ("diary entry", "diary entries"),
    "reviews": ("review", "reviews"),
    "ratings": ("rating", "ratings"),
    "watchlist": ("watchlist item", "watchlist items"),
    "lists": ("list", "lists"),
    "list_items": ("list item", "list items"),
    "likes": ("like", "likes"),
}


def format_media_type_display(count, media_type):
    """Format media type display with proper pluralization."""
    if count == 0:
        return None
    if media_type in IMPORT_COUNT_LABELS:
        singular, plural = IMPORT_COUNT_LABELS[media_type]
        return f"{count} {singular if count == 1 else plural}"
    if count == 1:
        return f"{count} {dict(MediaTypes.choices).get(media_type, media_type)}"
    return f"{count} {app_tags.media_type_readable_plural(media_type)}"


def format_import_message(imported_counts, warning_messages=None):
    """Format the import result message based on counts and warnings."""
    parts = [
        format_media_type_display(count, media_type)
        for media_type, count in imported_counts.items()
    ]
    parts = [p for p in parts if p is not None]

    if not parts:
        info_message = "No media was imported."
    else:
        info_message = f"Imported {helpers.join_with_commas_and(parts)}."

    if warning_messages:
        return f"{info_message} {ERROR_TITLE} {warning_messages}"
    return info_message


def import_media(
    importer_func,
    identifier,
    user_id,
    mode,
    oauth_username=None,
    **kwargs,
):
    """Handle the import process for different media services."""
    user = get_user_model().objects.get(id=user_id)

    try:
        with disable_fetch_releases(), collect_external_rating_item_ids() as item_ids:
            if oauth_username is None:
                imported_counts, warnings = importer_func(
                    identifier,
                    user,
                    mode,
                    **kwargs,
                )
            else:
                imported_counts, warnings = importer_func(
                    identifier,
                    user,
                    mode,
                    username=oauth_username,
                    **kwargs,
                )
    finally:
        # Importers write with bulk calls that send no signals; even a failed import
        # may have saved some rows (STAT-006).
        stats_cache.bump_user(user)

    transaction.on_commit(
        partial(enqueue_external_rating_batches, sorted(item_ids)),
        robust=True,
    )
    events.tasks.reload_calendar.delay()
    # Fill the imported titles' details (page counts, runtimes, genres: what stats read)
    # now rather than at the next hourly sweep. The minute lets the provider rate limits
    # the import just used reset first.
    sweep_item_metadata.apply_async(countdown=IMPORT_FILL_DELAY_SECONDS)

    message = format_import_message(imported_counts, warnings)
    # A file import queued from the app keeps a run: this ends it with what came in.
    import_runs.progress().finish(imported_counts, warnings, message)
    return message


@shared_task(name="Import from Trakt")
def import_trakt(user_id, mode, token=None, username=None, redirect_uri=None):
    """Celery task for importing media data from Trakt.

    Can import using either OAuth (token provided) or public username.
    """
    return import_media(
        trakt.importer,
        token,
        user_id,
        mode,
        username,
        redirect_uri=redirect_uri,
    )


@shared_task(name="Import from SIMKL")
def import_simkl(token, user_id, mode, username=None):  # noqa: ARG001
    """Celery task for importing media data from SIMKL."""
    return import_media(simkl.importer, token, user_id, mode)


@shared_task(name="Import from MyAnimeList")
def import_mal(username, user_id, mode):
    """Celery task for importing anime and manga data from MyAnimeList."""
    return import_media(mal.importer, username, user_id, mode)


@shared_task(name="Import from AniList")
def import_anilist(user_id, mode, token=None, username=None):
    """Celery task for importing media data from AniList."""
    return import_media(anilist.importer, token, user_id, mode, username)


@shared_task(name="Import from Kitsu")
def import_kitsu(username, user_id, mode):
    """Celery task for importing anime and manga data from Kitsu."""
    return import_media(kitsu.importer, username, user_id, mode)


@shared_task(name="Import from Yamtrack")
def import_yamtrack(file, user_id, mode):
    """Celery task for importing media data from Yamtrack."""
    return import_media(yamtrack.importer, file, user_id, mode)


@shared_task(name="Import from HowLongToBeat")
def import_hltb(file, user_id, mode):
    """Celery task for importing media data from HowLongToBeat."""
    return import_media(hltb.importer, file, user_id, mode)


@shared_task(name="Import from Steam")
def import_steam(username, user_id, mode):
    """Celery task for importing game data from Steam."""
    return import_media(steam.importer, username, user_id, mode)


@shared_task(name="Import from IMDB")
def import_imdb(file, user_id, mode):
    """Celery task for importing media data from IMDB."""
    return import_media(imdb.importer, file, user_id, mode)


@shared_task(name="Import from GoodReads")
def import_goodreads(file_path, user_id, mode, shelf_statuses=None, run_id=None):
    """Celery task for importing media data from GoodReads."""
    try:
        with import_runs.track(run_id, user_id), open(file_path, "rb") as export_file:
            return import_media(
                goodreads.importer,
                export_file,
                user_id,
                mode,
                shelf_statuses=shelf_statuses,
            )
    finally:
        try:
            os.unlink(file_path)
        except OSError:
            logger.warning("Could not delete temporary Goodreads import file: %s", file_path)


@shared_task(name="Import from Letterboxd")
def import_letterboxd(file_path, user_id, mode, run_id=None):
    """Celery task for importing media data from Letterboxd."""
    try:
        with import_runs.track(run_id, user_id), open(file_path, "rb") as export_file:
            return import_media(letterboxd.importer, export_file, user_id, mode)
    finally:
        try:
            os.unlink(file_path)
        except OSError:
            logger.warning("Could not delete temporary Letterboxd import file: %s", file_path)


@shared_task(name="Import from StoryGraph")
def import_storygraph(file_path, user_id, mode, run_id=None):
    """Celery task for importing book data from a StoryGraph CSV export."""
    try:
        with import_runs.track(run_id, user_id), open(file_path, "rb") as export_file:
            return import_media(storygraph.importer, export_file, user_id, mode)
    finally:
        try:
            os.unlink(file_path)
        except OSError:
            logger.warning("Could not delete temporary StoryGraph import file: %s", file_path)


@shared_task(name="Import from Margins")
def import_margins(file_path, user_id, mode, run_id=None):
    """Celery task for importing book data from a Margins CSV export."""
    try:
        with import_runs.track(run_id, user_id), open(file_path, "rb") as export_file:
            return import_media(margins.importer, export_file, user_id, mode)
    finally:
        try:
            os.unlink(file_path)
        except OSError:
            logger.warning("Could not delete temporary Margins import file: %s", file_path)


@shared_task(name="Import from MyAnimeList export")
def import_mal_export(file_path, user_id, mode, run_id=None):
    """Celery task for importing anime and manga from a MyAnimeList XML export."""
    try:
        with import_runs.track(run_id, user_id), open(file_path, "rb") as export_file:
            return import_media(mal_export.importer, export_file, user_id, mode)
    finally:
        try:
            os.unlink(file_path)
        except OSError:
            logger.warning("Could not delete temporary MyAnimeList import file: %s", file_path)


MAL_BACKFILL_CHUNK_SIZE = 20
MAL_BACKFILL_MAX_ATTEMPTS = 3


@shared_task(name="Backfill MyAnimeList metadata", ignore_result=True)
def backfill_mal_metadata(item_ids, attempt=1):
    """Fill in posters for imported MAL titles at MAL's paced API rate.

    Works through a small chunk per run and re-queues the rest, so a large
    import never holds the single import worker for long; failed lookups get
    a couple of delayed retries before the placeholder is kept.
    """
    chunk = item_ids[:MAL_BACKFILL_CHUNK_SIZE]
    remaining = item_ids[MAL_BACKFILL_CHUNK_SIZE:]
    failed = mal_export.backfill_metadata(chunk)
    if remaining:
        backfill_mal_metadata.apply_async(args=[remaining, attempt], countdown=1)
    if failed and attempt < MAL_BACKFILL_MAX_ATTEMPTS:
        backfill_mal_metadata.apply_async(args=[failed, attempt + 1], countdown=120)

"""Put a title an import couldn't find on the title its owner chose.

Everything the file had on it goes onto the chosen title as an Add new only import of
just that title would have put it. What that added is remembered, so choosing another
title takes it back off first: the logs and list items it made, and the title's tracking
row, like and rating only where it made them.
"""

from django.apps import apps
from django.core.exceptions import ValidationError
from django.db import transaction
from django.db.models import Exists, OuterRef
from django.utils import timezone

from api.services import progress_posts, stats_cache
from app import book_tracking, single_weight
from app.models import DiaryEntry, MediaLike, MediaTypes, Sources
from app.services import delete_diary_entry
# Each package's __init__ exports its importer function under the module's name.
from integrations.imports.goodreads import replay as goodreads_replay
from integrations.imports.letterboxd.importer import film_links
from integrations.imports.letterboxd.importer import replay as letterboxd_replay
from integrations.imports.margins.importer import replay as margins_replay
from integrations.imports.storygraph.importer import replay as storygraph_replay
from integrations.models import ImportRun, ImportUnmatched, LetterboxdUriCache
from lists.models import CustomList, CustomListItem

REPLAYS = {
    "letterboxd": letterboxd_replay,
    "storygraph": storygraph_replay,
    "goodreads": goodreads_replay,
    "margins": margins_replay,
}


class ResolveError(Exception):
    """The chosen title can't take what the file had on the one the import couldn't find."""


def resolve(entry, item, payload, user):
    """Put what the file had on ``entry`` onto ``item``, taking an earlier choice back first.

    ``payload`` is the chosen title as a search row shows it. Choosing the title it's on
    already changes nothing. Returns the entry and its run as they stand after.
    """
    replay = REPLAYS.get(entry.run.source)
    if replay is None or not entry.can_resolve:
        msg = "This title can't be put on another one."
        raise ResolveError(msg)
    if item.media_type != entry.media_type:
        msg = "Choose a title of the same kind."
        raise ResolveError(msg)
    try:
        with transaction.atomic():
            run = ImportRun.objects.select_for_update().get(pk=entry.run_id)
            entry = ImportUnmatched.objects.select_for_update().get(pk=entry.pk)
            if entry.resolved_item_id == item.pk:
                return entry, run
            counts = dict(run.counts)
            matched = run.matched
            if entry.resolved_at is not None:
                if entry.resolved_item is not None:
                    _undo(user, entry.resolved_item, entry.resolved_undo)
                counts = _added(counts, entry.resolved_counts, sign=-1)
                matched -= 1
            before = _snapshot(user, item)
            brought = replay(user, entry.file_data, item)
            entry.resolved_item = item
            entry.resolved_payload = payload
            entry.resolved_at = timezone.now()
            entry.resolved_counts = {key: int(value) for key, value in brought.items() if value}
            entry.resolved_undo = _made_since(user, item, before)
            entry.save(
                update_fields=[
                    "resolved_item",
                    "resolved_payload",
                    "resolved_at",
                    "resolved_counts",
                    "resolved_undo",
                ],
            )
            run.counts = _added(counts, entry.resolved_counts)
            run.matched = max(matched, 0) + 1
            run.save(update_fields=["counts", "matched", "updated_at"])
            if run.source == "letterboxd" and item.source == Sources.TMDB.value:
                _remember(entry.file_data, item)
    except (ValidationError, book_tracking.BookTrackingConflict, single_weight.DiaryHistoryExists) as error:
        raise ResolveError(_message(error)) from error
    # The importers' bulk writes send no signals (STAT-006).
    stats_cache.bump_user(user)
    return entry, run


def _remember(stored, item):
    """Make the next import find this film by its Letterboxd links."""
    now = timezone.now()
    for uri in film_links(stored):
        LetterboxdUriCache.objects.update_or_create(
            uri=uri,
            defaults={
                "tmdb_id": str(item.media_id),
                "media_type": MediaTypes.MOVIE.value,
                "imdb_id": None,
                "resolved_at": now,
                "confidence": LetterboxdUriCache.Confidence.USER,
            },
        )


def _tracking(user, item):
    return apps.get_model("app", item.media_type).objects.filter(user=user, item=item).first()


def _snapshot(user, item):
    tracking = _tracking(user, item)
    return {
        "tracking": tracking is not None,
        "rating": tracking is not None and tracking.score is not None,
        "like": MediaLike.objects.filter(user=user, item=item).exists(),
        "logs": set(DiaryEntry.objects.filter(user=user, item=item).values_list("id", flat=True)),
        "list_items": set(
            CustomListItem.objects.filter(custom_list__owner=user, item=item).values_list("id", flat=True),
        ),
        "lists": set(CustomList.objects.filter(owner=user).values_list("id", flat=True)),
    }


def _made_since(user, item, before):
    """Return what was made on ``item`` since ``before``, as _undo takes it back."""
    after = _snapshot(user, item)
    return {
        "logs": sorted(after["logs"] - before["logs"]),
        "list_items": sorted(after["list_items"] - before["list_items"]),
        "lists": sorted(after["lists"] - before["lists"]),
        "tracking": after["tracking"] and not before["tracking"],
        "like": after["like"] and not before["like"],
        "rating": after["rating"] and before["tracking"] and not before["rating"],
    }


def _undo(user, item, made):
    """Take back what an earlier choice made on ``item``, and nothing it found there."""
    for log in DiaryEntry.objects.filter(user=user, item=item, id__in=made.get("logs") or []).order_by(
        "-consumed_at",
        "-id",
    ):
        delete_diary_entry(user, log)
    CustomListItem.objects.filter(
        id__in=made.get("list_items") or [],
        custom_list__owner=user,
        item=item,
    ).delete()
    CustomList.objects.filter(id__in=made.get("lists") or [], owner=user).exclude(
        Exists(CustomListItem.objects.filter(custom_list=OuterRef("pk"))),
    ).delete()
    if made.get("tracking"):
        _remove_tracking(user, item)
        return
    if made.get("like"):
        if item.media_type == MediaTypes.MOVIE.value:
            single_weight.set_like(user, item, False, direct=False, audit=False)
        else:
            MediaLike.objects.filter(user=user, item=item).delete()
    if made.get("rating"):
        if item.media_type == MediaTypes.BOOK.value:
            book_tracking.set_rating(user, item, None)
        else:
            single_weight.set_rating(user, item, None, direct=False, emit_activity=False)


def _remove_tracking(user, item):
    """Remove a tracking row the earlier choice made, unless its owner has logged it since."""
    if DiaryEntry.objects.filter(user=user, item=item).exists():
        return
    if item.media_type == MediaTypes.MOVIE.value:
        single_weight.unwatch(user, item)
        return
    MediaLike.objects.filter(user=user, item=item).delete()
    apps.get_model("app", item.media_type).objects.filter(user=user, item=item).delete()
    progress_posts.forget_titles(user.pk, [item])


def _added(counts, more, *, sign=1):
    """Return ``counts`` with ``more`` added (or taken away), never below nothing."""
    total = {key: int(value) for key, value in counts.items()}
    for key, value in more.items():
        total[key] = max(total.get(key, 0) + sign * int(value), 0)
    return total


def _message(error):
    if isinstance(error, ValidationError):
        return "; ".join(error.messages)
    return getattr(error, "message", None) or str(error) or "This title can't take it."

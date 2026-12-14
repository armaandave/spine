"""Put a title an import couldn't find on the title its owner chose.

Everything the file had on it goes onto the chosen title as an Add new only import of
just that title would have put it. What that changed is remembered, so choosing another
title takes it back off first: the logs and list items it made, what it changed on a
film's row that was there already, and a row it made. Each goes only while it's still as
the choice left it: nothing its owner, or anyone, has done since is taken back.
"""

from decimal import Decimal

from django.apps import apps
from django.core.exceptions import ValidationError
from django.db import transaction
from django.db.models import Exists, OuterRef
from django.utils import timezone

from api.services import progress_posts, stats_cache
from app import book_tracking, single_weight
from app.models import Book, DiaryEntry, MediaLike, MediaTypes
from app.services import delete_diary_entry
# Each package's __init__ exports its importer function under the module's name.
from integrations.imports.goodreads import replay as goodreads_replay
from integrations.imports.letterboxd.importer import replay as letterboxd_replay
from integrations.imports.margins.importer import replay as margins_replay
from integrations.imports.storygraph.importer import replay as storygraph_replay
from integrations.models import ImportRun, ImportUnmatched
from lists.models import CustomList, CustomListItem
from social.models import Comment, ContentLike, ProgressChange

REPLAYS = {
    "letterboxd": letterboxd_replay,
    "storygraph": storygraph_replay,
    "goodreads": goodreads_replay,
    "margins": margins_replay,
}
# What a choice can change on a film's row that was there, which taking it back puts back.
FILM_FIELDS = (
    "status",
    "progress",
    "direct_consumption",
    "score",
    "rating_source_id",
    "like_source_id",
    "like_is_independent",
)
# What tells whether a book's row a choice made is still as it left it. A book that was
# there only ever gets logs, which deleting them takes back.
BOOK_FIELDS = (
    "status",
    "progress",
    "score",
    "rating_source_id",
    "like_source_id",
    "like_is_independent",
    "current_session_id",
    "completion_diary_entry_id",
    "completed_manually",
    "read_override_active",
)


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
                    _undo(user, entry.resolved_item, entry.resolved_undo, entry.resolved_at)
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
    except (ValidationError, book_tracking.BookTrackingConflict, single_weight.DiaryHistoryExists) as error:
        raise ResolveError(_message(error)) from error
    # The importers' bulk writes send no signals (STAT-006).
    stats_cache.bump_user(user)
    return entry, run


def _tracking(user, item):
    return apps.get_model("app", item.media_type).objects.filter(user=user, item=item).first()


def _fields(item):
    return BOOK_FIELDS if item.media_type == MediaTypes.BOOK.value else FILM_FIELDS


def _plain(value):
    """Return a field's value as JSON keeps it."""
    return format(value.normalize(), "f") if isinstance(value, Decimal) else value


def _state(user, item):
    """Return the owner's row, heart and progress on ``item``, JSON-safe, to tell what changes."""
    tracking = _tracking(user, item)
    return {
        "row": None if tracking is None else {name: _plain(getattr(tracking, name)) for name in _fields(item)},
        "sessions": sorted(tracking.reading_sessions.values_list("id", flat=True)) if isinstance(tracking, Book) else [],
        "like": MediaLike.objects.filter(user=user, item=item).exists(),
        "progress": ProgressChange.objects.filter(actor=user, item=item).count(),
    }


def _snapshot(user, item):
    return {
        "state": _state(user, item),
        "logs": set(DiaryEntry.objects.filter(user=user, item=item).values_list("id", flat=True)),
        "list_items": set(
            CustomListItem.objects.filter(custom_list__owner=user, item=item).values_list("id", flat=True),
        ),
        "lists": set(CustomList.objects.filter(owner=user).values_list("id", flat=True)),
    }


def _made_since(user, item, before):
    """Return what was made on ``item`` since ``before``, as _undo takes it back."""
    after = _snapshot(user, item)
    was, now = before["state"], after["state"]
    made = {
        "logs": sorted(after["logs"] - before["logs"]),
        "list_items": sorted(after["list_items"] - before["list_items"]),
        "lists": sorted(after["lists"] - before["lists"]),
        "tracking": was["row"] is None and now["row"] is not None,
        # The row as the choice left it: anything different later is someone's doing.
        "after": now,
    }
    if was["row"] is not None and now["row"] is not None and single_weight.supports(item):
        # What the choice changed on a film's row that was there, each as [before, after].
        made["changed"] = {name: [was["row"][name], value] for name, value in now["row"].items() if value != was["row"][name]}
        if was["like"] != now["like"]:
            made["heart"] = [was["like"], now["like"]]
    return made


def _undo(user, item, made, since):
    """Take back what an earlier choice made on ``item`` at ``since``, where it's still as it left it.

    A log it made goes unless it has been changed, liked or commented on since. What it
    changed on a film's row that was there goes back, field by field, unless changed
    again since. A row it made goes only while it's exactly as the choice left it.
    """
    logs = [
        log
        for log in DiaryEntry.objects.filter(user=user, item=item, id__in=made.get("logs") or [])
        if _untouched(log, since)
    ]
    remove = bool(made.get("tracking")) and _as_left(user, item, made, logs)
    tracking = None
    if not remove and single_weight.supports(item):
        tracking = apps.get_model("app", item.media_type).objects.select_for_update().filter(user=user, item=item).first()
    direct = None
    if tracking is not None:
        _put_back(user, item, tracking, made)
        direct = tracking.direct_consumption
        if not direct:
            # A film's row that stays doesn't go with its last log.
            type(tracking).objects.filter(pk=tracking.pk).update(direct_consumption=True)
    for log in sorted(logs, key=lambda log: (log.consumed_at, log.id), reverse=True):
        delete_diary_entry(user, log)
    if direct is False:
        type(tracking).objects.filter(pk=tracking.pk).update(direct_consumption=False)
    CustomListItem.objects.filter(
        id__in=made.get("list_items") or [],
        custom_list__owner=user,
        item=item,
    ).delete()
    CustomList.objects.filter(id__in=made.get("lists") or [], owner=user).exclude(
        Exists(CustomListItem.objects.filter(custom_list=OuterRef("pk"))),
    ).delete()
    if remove:
        _remove_tracking(user, item)


def _untouched(log, since):
    """Whether a log a choice made is as the choice made it, with no likes or comments on it."""
    return (
        log.updated_at <= since
        and not Comment.objects.filter(diary_entry=log).exists()
        and not ContentLike.objects.filter(target_type=ContentLike.DIARY_ENTRY, target_id=log.pk).exists()
    )


def _as_left(user, item, made, untouched_logs):
    """Whether the row a choice made is exactly as it left it, with no one's logs on it since."""
    if made.get("after") is None:
        # A choice kept before rows were kept as it left them: its row stays.
        return False
    logs = set(DiaryEntry.objects.filter(user=user, item=item).values_list("id", flat=True))
    return logs == {log.id for log in untouched_logs} and _state(user, item) == made["after"]


def _put_back(user, item, tracking, made):
    """Put back what a choice changed on a film's row, where it's still as the choice set it."""
    fields = []
    for name, (before, after) in (made.get("changed") or {}).items():
        if _plain(getattr(tracking, name)) == after:
            field = tracking._meta.get_field(name)
            value = field.to_python(before)
            if field.is_relation and value is not None and not field.related_model.objects.filter(pk=value).exists():
                # The log it named has been deleted since, which would have unset it.
                value = None
            setattr(tracking, field.attname, value)
            fields.append(field.name)
    if fields:
        tracking.save(update_fields=fields)
    heart = made.get("heart")
    if heart and MediaLike.objects.filter(user=user, item=item).exists() == heart[1]:
        single_weight._set_like_row(user, item, heart[0])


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

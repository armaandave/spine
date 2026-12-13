"""Import runs for the app.

Progress, history, the titles to check, and what Replace would remove.
"""

from collections import defaultdict
from datetime import UTC

import requests
from django.db.models import Count, Max, Q
from rest_framework import serializers

from api.serializers.common import (
    find_item,
    get_or_create_item_from_metadata,
    image_url,
    media_summary_from_item,
    media_summary_from_provider,
    prime_collection_items,
)
from api.services import media as media_service
from api.services.activity import friends_on_results
from app.models import Book, DiaryEntry, Item, MediaTypes, Sources
from app.providers import services as provider_services
from integrations import import_resolve, import_runs
from integrations.models import ImportRun, ImportUnmatched
from lists.models import CustomList

# Posters: the newest in a run's summary, in a run on its own, in what earlier imports
# brought in, and in what Replace would remove.
SUMMARY_POSTERS = 30
DETAIL_POSTERS = 120
EARLIER_POSTERS = 12
PREVIEW_POSTERS = 30
# Found titles read for a summary's posters: some may have no picture.
SUMMARY_READ = 60
RUNS_LISTED = 50
# The import_source each source's imported logs carry.
# StoryGraph and Goodreads leave none.
EARLIER_MARKERS = {"letterboxd": "letterboxd", "mal_export": "myanimelist", "margins": "margins"}
LETTERBOXD = "letterboxd"
# Where the app's title picker searches, for each kind of title to check.
PICKER_SOURCES = {
    MediaTypes.MOVIE.value: {Sources.TMDB.value},
    MediaTypes.BOOK.value: {Sources.HARDCOVER.value, Sources.OPENLIBRARY.value},
}


def runs_of(user):
    """Return the user's runs, newest first, each with its titles left to check."""
    # An aggregate drops the model's own ordering, so it's said again.
    return (
        ImportRun.objects.filter(user=user)
        .annotate(to_check=Count("unmatched", filter=Q(unmatched__resolved_at__isnull=True)))
        .order_by("-created_at", "-id")
    )


def run_summary(run, user, request):
    """Return one run as the app's RunSummary."""
    run = import_runs.settle([run])[0]
    [posters] = _poster_urls([run.posters[-SUMMARY_READ:]], user, request)
    return _summary(run, posters)


def run_list(user, request, source=None):
    """Return the user's newest runs, of one source or all of them."""
    runs = runs_of(user)
    if source:
        runs = runs.filter(source=source)
    runs = import_runs.settle(runs[:RUNS_LISTED])
    posters = _poster_urls([run.posters[-SUMMARY_READ:] for run in runs], user, request)
    return [_summary(run, shown) for run, shown in zip(runs, posters, strict=True)]


def run_detail(run_id, user, request):
    """Return one of the user's runs with its titles to check and its notes, or None."""
    run = runs_of(user).filter(pk=run_id).first()
    if run is None:
        return None
    run = import_runs.settle([run])[0]
    [posters] = _poster_urls([run.posters], user, request)
    detail = _summary(run, posters, kept=DETAIL_POSTERS)
    entries = []
    if run.status == ImportRun.Status.SUCCEEDED:
        entries = list(run.unmatched.select_related("resolved_item"))
    detail["unmatched"] = _unmatched_list(entries, user, request)
    detail["notes"] = list(run.notes) if run.status in import_runs.ENDED else []
    return detail


def sources(user, request):
    """Return each source's newest run and what imports before runs brought in."""
    newest = {}
    for source in import_runs.SOURCES:
        run = runs_of(user).filter(source=source).first()
        if run is not None:
            newest[source] = run
    runs = import_runs.settle(newest.values())
    run_posters = dict(
        zip(
            [run.source for run in runs],
            _poster_urls([run.posters[-SUMMARY_READ:] for run in runs], user, request),
            strict=True,
        ),
    )
    earlier = {source: _earlier(user, marker) for source, marker in EARLIER_MARKERS.items()}
    earlier_items = Item.objects.in_bulk(
        {item_id for found in earlier.values() if found for item_id in found["item_ids"]},
    )
    earlier_urls = _item_poster_urls(earlier_items, user, request)
    results = []
    for source in import_runs.SOURCES:
        run = next((run for run in runs if run.source == source), None)
        found = earlier.get(source)
        results.append(
            {
                "source": source,
                "last_run": _summary(run, run_posters[source]) if run is not None else None,
                "earlier": {
                    "titles": found["titles"],
                    "date": _iso(found["date"]),
                    "posters": [earlier_urls[item_id] for item_id in found["item_ids"] if item_id in earlier_urls],
                }
                if found
                else None,
            },
        )
    return {"sources": results}


def replace_preview(source, user, request):
    """Return what replacing with a file from ``source`` would remove."""
    if source == LETTERBOXD:
        logs = DiaryEntry.objects.filter(user=user, item__media_type=MediaTypes.MOVIE.value)
        rows = list(
            logs.values("item_id")
            .annotate(
                latest=Max("consumed_at"),
                logged=Count("id"),
                imported=Count("id", filter=Q(import_source=LETTERBOXD)),
            )
            .order_by("-latest", "-item_id")[:PREVIEW_POSTERS],
        )
        urls = _item_poster_urls(Item.objects.in_bulk([row["item_id"] for row in rows]), user, request)
        return {
            "scope": "imported",
            "titles": logs.filter(import_source=LETTERBOXD).values("item_id").distinct().count(),
            "lists": CustomList.objects.filter(owner=user, import_source=LETTERBOXD).count(),
            "posters": [
                # Only what came from Letterboxd goes: a title logged in Spine stays.
                {"url": urls[row["item_id"]], "removed": row["imported"] == row["logged"]}
                for row in rows
                if row["item_id"] in urls
            ],
        }
    if source in {"storygraph", "goodreads"}:
        books = Book.objects.filter(user=user)
        shown = list(books.select_related("item").order_by("-id")[:PREVIEW_POSTERS])
        urls = _item_poster_urls({book.item_id: book.item for book in shown}, user, request)
        return {
            "scope": "all",
            "titles": books.count(),
            "lists": 0,
            "posters": [{"url": urls[book.item_id], "removed": True} for book in shown if book.item_id in urls],
        }
    # Margins and MyAnimeList replace only the titles in the file, not chosen yet.
    return {"scope": "file", "titles": None, "lists": 0, "posters": []}


def resolve(unmatched_id, user, data, request):
    """Put an unmatched title on the chosen one; None when it isn't the user's."""
    entry = (
        ImportUnmatched.objects.select_related("run", "resolved_item")
        .filter(pk=unmatched_id, run__user=user)
        .first()
    )
    if entry is None:
        return None
    if data["media_type"] != entry.media_type:
        raise serializers.ValidationError({"media_type": ["Choose a title of the same kind."]})
    if not entry.can_resolve or entry.run.source not in import_resolve.REPLAYS:
        raise serializers.ValidationError(["This title can't be put on another one."])
    if data["source"] not in PICKER_SOURCES.get(entry.media_type, ()):
        raise serializers.ValidationError({"source": ["Choose a title from search."]})
    ref = {
        "source": data["source"],
        "media_type": data["media_type"],
        "media_id": str(data["media_id"]),
        "season_number": None,
        "episode_number": None,
    }
    current = entry.resolved_item
    if current is None or (current.source, current.media_id) != (ref["source"], ref["media_id"]):
        item, row = _chosen_title(ref)
        try:
            import_resolve.resolve(entry, item, row, user)
        except import_resolve.ResolveError as error:
            raise serializers.ValidationError({"media_id": [str(error)]}) from error
    entry = ImportUnmatched.objects.select_related("resolved_item").get(pk=entry.pk)
    run = runs_of(user).get(pk=entry.run_id)
    return {
        "unmatched": _unmatched_list([entry], user, request)[0],
        "run": run_summary(run, user, request),
    }


def has_unmatched(unmatched_id, user):
    """Return whether this title to check is on one of the user's runs."""
    return ImportUnmatched.objects.filter(pk=unmatched_id, run__user=user).exists()


def has_task(task_id, user):
    """Return whether one of the user's runs is for this task."""
    return ImportRun.objects.filter(task_id=task_id, user=user).exists()


def register_live_activity(task_id, user, data):
    """Keep the app's Live Activity token on the task's run."""
    ImportRun.objects.filter(task_id=task_id, user=user).update(
        live_activity_token=data["token"],
        live_activity_environment=data["environment"],
        live_activity_bundle_id=data["bundle_id"],
    )


def _summary(run, posters, *, kept=SUMMARY_POSTERS):
    ended = run.status in import_runs.ENDED
    return {
        "id": run.pk,
        "source": run.source,
        "mode": run.mode,
        "status": run.status,
        "created_at": _iso(run.created_at),
        "finished_at": _iso(run.finished_at) if ended else None,
        "minutes": _minutes(run) if ended else None,
        "total": run.total,
        "matched": run.matched,
        "to_check": getattr(run, "to_check", 0) if run.status == ImportRun.Status.SUCCEEDED else 0,
        "counts": {key: int(value) for key, value in run.counts.items()} if ended else {},
        "posters": posters[-kept:],
        "message": (run.message or None) if ended else None,
    }


def _minutes(run):
    """Whole minutes from start to finish, at least one."""
    start = run.started_at or run.created_at
    seconds = ((run.finished_at or start) - start).total_seconds()
    return max(1, int((seconds + 30) // 60))


def _iso(value):
    if value is None:
        return None
    return value.astimezone(UTC).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def _unmatched_list(entries, user, request):
    """Return unmatched titles, each chosen one as a search row shows it."""
    chosen = [entry for entry in entries if entry.resolved_at is not None and entry.resolved_payload]
    # Who made each chosen film, as its search row said it (Search just looked it up).
    rows = friends_on_results(
        user,
        media_service.with_made_by([
            media_summary_from_provider(
                entry.resolved_payload,
                entry.media_type,
                entry.resolved_payload.get("source") or getattr(entry.resolved_item, "source", ""),
                request=request,
                user=user,
                item=entry.resolved_item,
            )
            for entry in chosen
        ]),
        request=request,
    )
    resolved = {entry.pk: row for entry, row in zip(chosen, rows, strict=True)}
    return [
        {
            "id": entry.pk,
            "title": entry.title,
            "year": entry.year,
            "author": entry.author,
            "media_type": entry.media_type,
            "carries": {key: int(value) for key, value in entry.carries.items() if value},
            "can_resolve": entry.can_resolve,
            "resolved": resolved.get(entry.pk),
        }
        for entry in entries
    ]


def _chosen_title(ref):
    """Return the chosen title's Item, made if need be, and its search row."""
    item = find_item(ref)
    try:
        metadata = provider_services.get_media_metadata(ref["media_type"], ref["media_id"], ref["source"])
    except (provider_services.ProviderAPIError, requests.RequestException):
        metadata = {}
    if item is None:
        if not (metadata or {}).get("title"):
            raise serializers.ValidationError({"media_id": ["Couldn't find that title."]})
        item = get_or_create_item_from_metadata(ref, metadata)
    return item, _search_row(item, metadata or {})


def _search_row(item, metadata):
    """Return a chosen title as a search result row has it."""
    details = metadata.get("details") or {}
    row = {
        "source": item.source,
        "media_id": item.media_id,
        "title": metadata.get("title") or item.title,
        "image": metadata.get("image") or item.image,
    }
    released = (
        details.get("release_date")
        or details.get("publish_date")
        or metadata.get("release_date")
        or (item.release_date.isoformat() if item.release_date else None)
    )
    if released:
        row["release_date"] = str(released)
    elif item.release_year:
        # The app reads a row's year as its subtitle, which is text.
        row["year"] = str(item.release_year)
    if item.media_type == MediaTypes.BOOK.value:
        authors = _names(metadata.get("author_name") or details.get("authors") or details.get("author"))
        if authors:
            row["author_name"] = authors
    return row


def _names(value):
    names = []
    for entry in value if isinstance(value, list) else [value]:
        name = entry
        if isinstance(entry, dict):
            name = entry.get("name") or (entry.get("author") or {}).get("name")
        if isinstance(name, str) and name.strip():
            names.append(name.strip())
    return names


def _earlier(user, marker):
    """Return what imports carrying this marker brought in, or None."""
    logs = DiaryEntry.objects.filter(user=user, import_source=marker)
    newest = list(
        logs.values("item_id").annotate(newest=Max("created_at")).order_by("-newest", "-item_id")[:EARLIER_POSTERS],
    )
    if not newest:
        return None
    return {
        "titles": logs.values("item_id").distinct().count(),
        "date": newest[0]["newest"],
        "item_ids": [row["item_id"] for row in newest],
    }


def _poster_urls(groups, user, request):
    """Return each group of found titles as the posters the app shows for them.

    A found title is [source, media_type, media_id, image]. One Spine has an Item
    for gets the picture every list shows it with (the viewer's own pick, else the
    curated or saved poster); one it hasn't yet gets the image its lookup found.
    Titles with no picture are left out.
    """
    wanted = defaultdict(set)
    for refs in groups:
        for source, media_type, media_id, _ in refs:
            wanted[(source, media_type)].add(str(media_id))
    items = {}
    for (source, media_type), media_ids in wanted.items():
        for item in Item.objects.filter(
            source=source,
            media_type=media_type,
            media_id__in=media_ids,
            season_number__isnull=True,
            episode_number__isnull=True,
        ):
            items[(source, media_type, item.media_id)] = item
    urls = _item_poster_urls(items, user, request)
    placeholder = image_url(request, None)
    shown = []
    for refs in groups:
        posters = []
        for source, media_type, media_id, image in refs:
            key = (source, media_type, str(media_id))
            url = urls.get(key) if key in items else (image_url(request, image) if image else None)
            if url and url != placeholder:
                posters.append(url)
        shown.append(posters)
    return shown


def _item_poster_urls(items, user, request):
    """Return {key: poster URL} for {key: Item}, leaving out titles with no picture."""
    prime_collection_items(items.values(), user)
    placeholder = image_url(request, None)
    urls = {}
    for key, item in items.items():
        summary = media_summary_from_item(item, request=request, user=user, include_user_state=False)
        url = summary.get("custom_poster_url") or summary.get("poster_url")
        if url and url != placeholder:
            urls[key] = url
    return urls

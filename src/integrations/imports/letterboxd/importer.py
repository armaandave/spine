import logging
from collections import defaultdict

from django.conf import settings
from django.db import transaction
from django.utils.text import slugify

from api.services.item_metadata import store_item_metadata
from app import single_weight
from app.models import DiaryEntry, Item, MediaLike, MediaTypes, Movie, Sources, Status
from app.providers import tmdb
from integrations import import_runs
from integrations.imports.helpers import MediaImportError
from integrations.imports.letterboxd.parser import (
    SECTIONS,
    parse_export,
    restored_export,
    stored_row,
)
from integrations.imports.letterboxd.resolver import LetterboxdResolver, film_key
from integrations.models import ImportUnmatched, LetterboxdUriCache
from lists.models import CustomList, CustomListItem

logger = logging.getLogger(__name__)


def importer(file, user, mode):
    """Import media from a Letterboxd ZIP export."""
    return LetterboxdImporter(file, user, mode).import_data()


def replay(user, stored, item):
    """Import what the file had on a film the import couldn't find onto ``item``.

    It goes in as an Add new only import of just that film would have put it, and the
    counts it brought in are returned.
    """
    export = restored_export(stored)
    letterboxd = LetterboxdImporter(None, user, "new", resolver=import_runs.NO_LOOKUPS)
    result = {"tmdb_id": str(item.media_id)}
    rows = list(export.rows_with_uris())
    resolved = {row["uri"]: result for row in rows if row.get("uri")}
    letterboxd.resolved_by_film = {key: result for row in rows if (key := film_key(row))}
    letterboxd.items_by_tmdb_id[str(item.media_id)] = item
    letterboxd._write(export, resolved)
    return dict(letterboxd.counts)


def film_links(stored):
    """Return the Letterboxd links of a film the import couldn't find."""
    export = restored_export(stored)
    return sorted({row["uri"] for row in export.rows_with_uris() if row.get("uri")})


def chosen_films(user):
    """Return {link: result} for the films this user chose where their imports found none.

    Their next import finds those films by these links. Only theirs: one person's
    choice never decides what anyone else's import finds.
    """
    chosen = {}
    picks = (
        ImportUnmatched.objects.filter(
            run__user=user,
            run__source="letterboxd",
            resolved_item__source=Sources.TMDB.value,
            resolved_item__media_type=MediaTypes.MOVIE.value,
        )
        .order_by("resolved_at", "id")
        .values_list("file_data", "resolved_item__media_id")
    )
    for stored, tmdb_id in picks:
        for uri in film_links(stored):
            chosen[uri] = {"tmdb_id": str(tmdb_id), "confidence": LetterboxdUriCache.Confidence.USER.value}
    return chosen


class LetterboxdImporter:
    """Import Letterboxd export data into Spine movies."""

    def __init__(self, file, user, mode, resolver=None):
        self.file = file
        self.user = user
        self.mode = mode
        self.resolver = resolver or LetterboxdResolver(known=chosen_films(user))
        self.warnings = []
        self.counts = defaultdict(int)
        self.items_by_tmdb_id = {}
        self.resolved_by_film = {}
        self.rows_by_uri = {}

    def import_data(self):
        """Import the export."""
        export = parse_export(self.file)
        rows = list(export.rows_with_uris())
        import_runs.progress().start(len({_film_identity(row) for row in rows} - {None}))
        for row in rows:
            if row.get("uri"):
                self.rows_by_uri.setdefault(row["uri"], row)
        if hasattr(self.resolver, "on_resolved"):
            # Each film shows as it's found, with its poster.
            self.resolver.on_resolved = self._resolved_one
        resolved = self.resolver.resolve_rows(rows)
        self.resolved_by_film = self._film_key_index(rows, resolved)
        self._check_safe_to_replace(rows, resolved)
        self._report(export, rows, resolved)
        self._write(export, resolved)

        warnings = "\n".join(dict.fromkeys(self.warnings))
        return dict(self.counts), warnings if warnings else None

    def _write(self, export, resolved):
        with transaction.atomic():
            # "Add new only" never replaces a rating that was in Spine before it.
            self.rated_before = set()
            if self.mode == "overwrite":
                self._cleanup()
            else:
                self.rated_before = set(
                    Movie.objects.filter(user=self.user, score__isnull=False).values_list("item_id", flat=True),
                )
            liked_ids = self._liked_item_ids(export.likes, resolved)
            already_liked = set(
                MediaLike.objects.filter(user=self.user, item_id__in=liked_ids).values_list("item_id", flat=True),
            )
            self._import_history(export.diary, export.reviews, liked_ids, resolved)
            self._import_watched(export.watched, resolved)
            self._import_ratings(export.ratings, resolved)
            self._import_watchlist(export.watchlist, resolved)
            self._import_lists(export.lists, resolved)
            self._import_likes(export.likes, resolved, already_liked)

    def _resolved_one(self, uri, result):
        self._found(self.rows_by_uri.get(uri, {}), result)

    def _found(self, row, result):
        import_runs.progress().found_item(self._item(str(result["tmdb_id"]), row))

    def _report(self, export, rows, resolved):
        """Count every film found, then keep each one that wasn't with all the file has on it.

        The films found get their Items here, before the writes, so a run's posters show
        while it looks the rest up and the writes need no lookups of their own.
        """
        progress = import_runs.progress()
        for row in rows:
            result = self._result_for(row, resolved)
            if result:
                self._found(row, result)
        for film in self._unmatched_films(export, resolved):
            progress.unmatched(**film)
        progress.flush()

    def _unmatched_films(self, export, resolved):
        """Return the films no lookup found, each with its rows from every part of the file."""
        films = {}

        def film_for(row):
            identity = None if self._result_for(row, resolved) else _film_identity(row)
            if identity is None:
                return None
            film = films.setdefault(
                identity,
                {
                    "name": row.get("name") or row.get("uri"),
                    "year": row.get("year"),
                    "rows": defaultdict(list),
                    "lists": {},
                    "warnings": set(),
                },
            )
            film["warnings"].add(_unresolved_warning(row))
            return film

        for section in SECTIONS:
            for row in getattr(export, section):
                film = film_for(row)
                if film is not None:
                    film["rows"][section].append(stored_row(row))
        for index, letterboxd_list in enumerate(export.lists):
            for row in letterboxd_list.rows:
                film = film_for(row)
                if film is not None:
                    film["lists"].setdefault(
                        index,
                        {
                            "name": letterboxd_list.name,
                            "description": letterboxd_list.description,
                            "tags": letterboxd_list.tags,
                            "rows": [],
                        },
                    )["rows"].append(stored_row(row))
        return [_unmatched(film) for film in films.values()]

    def _check_safe_to_replace(self, rows, resolved):
        """Replacing deletes what's there first, so most of the export has to have matched."""
        if self.mode != "overwrite":
            return
        matched = [row.get("uri") in resolved or film_key(row) in self.resolved_by_film for row in rows]
        if sum(matched) < len(matched) / 2:
            msg = "Couldn't look up enough of your films right now, so nothing was replaced. Please try again later."
            raise MediaImportError(msg)

    def _cleanup(self):
        imported_entries = list(DiaryEntry.objects.filter(
            user=self.user,
            item__media_type=MediaTypes.MOVIE.value,
            import_source="letterboxd",
        ))
        for entry in imported_entries:
            single_weight.delete_log(self.user, entry)
        CustomList.objects.filter(
            owner=self.user,
            import_source="letterboxd",
        ).delete()

    def _liked_item_ids(self, rows, resolved):
        liked_ids = set()
        for row in rows:
            item = self._item_for(row, resolved)
            if item:
                liked_ids.add(item.id)
        return liked_ids

    def _import_history(self, diary_rows, review_rows, liked_ids, resolved):
        rows_by_id = {}
        for row in diary_rows:
            rows_by_id[row["source_id"]] = {**row, "from_diary": True, "from_review": False}
        for row in review_rows:
            combined = rows_by_id.setdefault(
                row["source_id"],
                {**row, "from_diary": False, "from_review": True},
            )
            combined["from_review"] = True
            for field in ("rating", "review", "rewatch", "tags"):
                if row.get(field) not in (None, "", []):
                    combined[field] = row[field]

        rows_by_item = defaultdict(list)
        item_by_id = {}
        for row in rows_by_id.values():
            item = self._item_for(row, resolved)
            if not item or row.get("date") is None:
                continue
            item_by_id[item.id] = item
            rows_by_item[item.id].append(
                {
                    "source_id": row["source_id"],
                    "source_order": row["source_order"],
                    "consumed_at": row["date"],
                    "rating": row.get("rating"),
                    "review": row.get("review", ""),
                    # The export says which films are liked, not which viewings.
                    "liked": item.id in liked_ids,
                    # A blank Rewatch is a No (decision 57): only a real Yes adds a watch.
                    # The parser keeps it blank, so a review row's blank never overwrites
                    # the diary row's Yes.
                    "is_rewatch": bool(row.get("rewatch")),
                    "tags": row.get("tags", []),
                    "from_diary": row["from_diary"],
                    "from_review": row["from_review"],
                },
            )

        for item_id, rows in rows_by_item.items():
            created = single_weight.import_logs(
                self.user,
                item_by_id[item_id],
                rows,
                source="letterboxd",
            )
            created_ids = {entry.import_source_id for entry in created}
            for row in rows:
                if row["source_id"] not in created_ids:
                    continue
                self.counts["diary"] += int(row["from_diary"])
                self.counts["reviews"] += int(row["from_review"])

    def _import_watched(self, rows, resolved):
        for row in rows:
            item = self._item_for(row, resolved)
            if not item:
                continue
            existed = Movie.objects.filter(user=self.user, item=item, direct_consumption=True).exists()
            single_weight.import_title_state(self.user, item)
            if not existed:
                self.counts[MediaTypes.MOVIE.value] += 1

    def _import_ratings(self, rows, resolved):
        for row in rows:
            if row.get("rating") is None:
                continue
            item = self._item_for(row, resolved)
            if not item:
                continue
            movie = Movie.objects.filter(user=self.user, item=item).first()
            # A rating the title already has is left as it is, so it stays linked to its
            # log and editing that log still moves it.
            matches = movie is not None and movie.score == row["rating"]
            if matches or item.id in self.rated_before:
                single_weight.import_title_state(self.user, item)
            else:
                single_weight.import_title_state(self.user, item, rating=row["rating"])
            self.counts["ratings"] += int(matches or item.id not in self.rated_before)

    def _import_watchlist(self, rows, resolved):
        for row in rows:
            item = self._item_for(row, resolved)
            if not item:
                continue
            movie = Movie.objects.filter(user=self.user, item=item).first()
            if movie and movie.status == Status.COMPLETED.value:
                continue
            _, changed = self._ensure_movie(item, Status.PLANNING.value, row.get("date"))
            if changed:
                self.counts["watchlist"] += 1

    def _import_lists(self, lists, resolved):
        for letterboxd_list in lists:
            custom_list, created = self._list_for(letterboxd_list)
            fields = []
            if not created and letterboxd_list.description:
                custom_list.description = letterboxd_list.description
                fields.append("description")
            if not created and letterboxd_list.tags:
                custom_list.tags = letterboxd_list.tags
                fields.append("tags")
            if fields:
                custom_list.save(update_fields=fields)
            for row in letterboxd_list.rows:
                item = self._item_for(row, resolved)
                if not item:
                    continue
                _, item_created = CustomListItem.objects.get_or_create(
                    custom_list=custom_list,
                    item=item,
                    defaults={"position": row.get("position")},
                )
                if item_created:
                    self.counts["list_items"] += 1
            self.counts["lists"] += int(created)

    def _list_for(self, letterboxd_list):
        """Return the user's list a Letterboxd list goes in, and whether it was just made.

        It's the one with the list's name, else the one made with its address: renaming a
        list in Spine keeps the address. A new list never takes an address already in use.
        """
        imported = CustomList.objects.filter(owner=self.user, import_source="letterboxd")
        slug = _list_slug(letterboxd_list.name)
        custom_list = imported.filter(name=letterboxd_list.name).order_by("id").first()
        if custom_list:
            return custom_list, False
        renamed = imported.filter(slug=slug).first()
        # One still named for that address is another Letterboxd list with a like name.
        if renamed and _list_slug(renamed.name) != slug:
            return renamed, False
        custom_list = CustomList.objects.create(
            owner=self.user,
            name=letterboxd_list.name,
            import_source="letterboxd",
            slug=_free_slug(self.user, slug),
            description=letterboxd_list.description,
            tags=letterboxd_list.tags,
            visibility=CustomList.Visibility.PRIVATE,
        )
        return custom_list, True

    def _import_likes(self, rows, resolved, already_liked):
        for row in rows:
            item = self._item_for(row, resolved)
            if not item:
                continue
            single_weight.import_title_state(self.user, item, liked=True)
            if item.id not in already_liked:
                already_liked.add(item.id)
                self.counts["likes"] += 1

    def _film_key_index(self, rows, resolved):
        index = {}
        for row in rows:
            result = resolved.get(row.get("uri"))
            if not result:
                continue
            key = film_key(row)
            if key:
                index[key] = result
        return index

    def _result_for(self, row, resolved):
        return resolved.get(row.get("uri")) or self.resolved_by_film.get(film_key(row))

    def _item_for(self, row, resolved):
        result = self._result_for(row, resolved)
        if not result:
            self._warn_unresolved(row)
            return None
        return self._item(str(result["tmdb_id"]), row)

    def _item(self, tmdb_id, row):
        if tmdb_id not in self.items_by_tmdb_id:
            self.items_by_tmdb_id[tmdb_id] = self._get_or_create_item(tmdb_id, row)
        return self.items_by_tmdb_id[tmdb_id]

    def _get_or_create_item(self, tmdb_id, row):
        try:
            metadata = tmdb.movie(tmdb_id)
        except Exception as error:
            logger.warning("Could not fetch TMDB movie %s: %s", tmdb_id, error)
            metadata = {}
        item = Item.objects.update_or_create(
            media_id=tmdb_id,
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            defaults={
                "title": metadata.get("title") or row.get("name") or tmdb_id,
                "image": metadata.get("image") or settings.IMG_NONE,
            },
        )[0]
        # A failed fetch leaves metadata empty, so nothing is stored or stamped and
        # the metadata fill picks the Item up later.
        store_item_metadata(item, metadata)
        return item

    def _ensure_movie(self, item, status, when=None, rating=None):
        movie, created = Movie.objects.get_or_create(
            user=self.user,
            item=item,
            defaults={
                "status": status,
                "progress": 1 if status == Status.COMPLETED.value else 0,
                "end_date": when if status == Status.COMPLETED.value else None,
                "score": rating,
            },
        )
        if created:
            return movie, True
        fields = []
        if status == Status.COMPLETED.value and movie.status != Status.COMPLETED.value:
            movie.status = status
            movie.progress = 1
            fields.extend(["status", "progress"])
        if status == Status.COMPLETED.value and when and not movie.end_date:
            movie.end_date = when
            fields.append("end_date")
        if rating is not None and movie.score is None:
            movie.score = rating
            fields.append("score")
        if fields:
            movie.save(update_fields=fields)
        return movie, bool(fields)

    def _warn_unresolved(self, row):
        self.warnings.append(_unresolved_warning(row))


def _unresolved_warning(row):
    label = row.get("name") or row.get("uri") or "Unknown film"
    return f"{label}: Couldn't resolve Letterboxd film to TMDB"


def _list_slug(name):
    """Return the address an imported list named ``name`` is made with."""
    return f"letterboxd-{slugify(name)}"[:255]


def _free_slug(user, slug):
    """Return ``slug``, or it ending -2, -3… if the user's lists already use it."""
    candidate, number = slug, 1
    while CustomList.objects.filter(owner=user, slug=candidate).exists():
        number += 1
        suffix = f"-{number}"
        candidate = f"{slug[: 255 - len(suffix)]}{suffix}"
    return candidate


def _film_identity(row):
    """Identify a row's film: by its name and year, else by its link; None with neither."""
    return film_key(row) or row.get("uri") or None


def _unmatched(film):
    """Describe a film no lookup found, with what an import of it alone would count."""
    rows = film["rows"]

    def dated(section):
        return sum(1 for row in rows[section] if row.get("date"))

    rated = sum(1 for row in rows["ratings"] if row.get("rating") is not None)
    watched = bool(dated("diary") or dated("reviews") or rows["watched"] or rated)
    stored = {section: rows[section] for section in SECTIONS if rows[section]}
    if film["lists"]:
        stored["lists"] = list(film["lists"].values())
    return {
        "title": film["name"],
        "media_type": MediaTypes.MOVIE.value,
        "year": film["year"],
        "carries": {
            "diary": dated("diary"),
            "reviews": dated("reviews"),
            "ratings": rated,
            "movie": int(bool(rows["watched"])),
            # Watched films never go on the watchlist.
            "watchlist": int(bool(rows["watchlist"]) and not watched),
            "likes": int(bool(rows["likes"])),
            "list_items": len(film["lists"]),
        },
        "file_data": stored,
        "warnings": film["warnings"],
    }

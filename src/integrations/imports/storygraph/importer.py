import logging
from collections import defaultdict

from django.conf import settings
from django.db import transaction

from api.services import progress_posts
from api.services.item_metadata import fill_book_pages
from app.models import Book, DiaryEntry, Item, MediaTypes, Sources, Status
from app.services import create_diary_entry
from integrations import import_runs
from integrations.imports import helpers
from integrations.imports.storygraph.parser import normalize_row, parse_export
from integrations.imports.storygraph.resolver import StoryGraphResolver

logger = logging.getLogger(__name__)


def importer(file, user, mode):
    """Import books from a StoryGraph CSV export."""
    return StoryGraphImporter(file, user, mode).import_data()


def replay(user, stored, item):
    """Import a row whose book the import couldn't find onto ``item``, as Add new only would.

    Returns the counts it brought in.
    """
    row = normalize_row(stored["index"], stored["raw"])
    storygraph = StoryGraphImporter(None, user, "new", resolver=import_runs.NO_LOOKUPS)
    with transaction.atomic():
        storygraph._import_row(row, import_runs.chosen_book(item))
    return dict(storygraph.counts)


class StoryGraphImporter:
    """Import StoryGraph library rows into Spine books and diary entries."""

    def __init__(self, file, user, mode, resolver=None):
        self.file = file
        self.user = user
        self.mode = mode
        self.resolver = resolver or StoryGraphResolver()
        self.warnings = []
        self.counts = defaultdict(int)

    def import_data(self):
        rows = parse_export(self.file)
        import_runs.progress().start(sum(row.status is not None for row in rows))
        if hasattr(self.resolver, "on_resolved"):
            # Each book shows as it's found, with its cover.
            self.resolver.on_resolved = self._resolved_one
        resolved = self.resolver.resolve_rows(rows)
        if self.mode == "overwrite":
            # A row with a status StoryGraph doesn't have is never imported.
            usable = [row for row in rows if row.status is not None]
            helpers.check_safe_to_replace(sum(row.index in resolved for row in usable), len(usable), noun="books")
        self._report(rows, resolved)

        with transaction.atomic():
            if self.mode == "overwrite":
                self._cleanup()
            for row in rows:
                self._import_row(row, resolved.get(row.index))

        warnings = "\n".join(dict.fromkeys(self.warnings))
        return dict(self.counts), warnings or None

    def _resolved_one(self, row, result):
        if row.status is not None:
            import_runs.found_book(result)

    def _report(self, rows, resolved):
        """Count every book found, then keep each one that wasn't with its row from the file."""
        progress = import_runs.progress()
        for row in rows:
            if row.status is None:
                continue
            result = resolved.get(row.index)
            if result:
                import_runs.found_book(result)
            elif row.title:
                progress.unmatched(
                    title=row.title,
                    media_type=MediaTypes.BOOK.value,
                    author=row.authors,
                    carries={
                        MediaTypes.BOOK.value: 1,
                        "diary": len(row.read_dates) if row.can_create_diary else 0,
                        "ratings": int(row.rating is not None),
                        "reviews": int(bool(row.review)),
                    },
                    file_data={"index": row.index, "raw": row.raw},
                    warnings=(_not_found(row),),
                )
        progress.flush()

    def _cleanup(self):
        books = Book.objects.filter(user=self.user)
        items = list(Item.objects.filter(pk__in=books.values("item_id")))
        books.delete()
        DiaryEntry.objects.filter(user=self.user, item__media_type=MediaTypes.BOOK.value).delete()
        # The file replaces these books, so their saves and likes don't come back.
        progress_posts.forget_titles(self.user.pk, items)

    def _import_row(self, row, result):
        if row.status is None:
            self.warnings.append(f"{row.title or 'StoryGraph row'}: Unknown StoryGraph status {row.read_status!r}")
            return
        if not result:
            self.warnings.append(_not_found(row))
            return

        item = self._get_or_create_item(row, result)
        book = Book.objects.filter(user=self.user, item=item).first()
        created = False
        if book is None:
            book = self._create_book(item, row)
            created = True
            self.counts[MediaTypes.BOOK.value] += 1

        latest_entry = self._import_diary_entries(
            item,
            row,
            update_current=created,
        )
        if row.rating is not None and (created or latest_entry):
            self.counts["ratings"] += 1
        if row.review and (created or latest_entry):
            self.counts["reviews"] += 1
        book.refresh_from_db()
        if (
            created
            and latest_entry
            and book.completion_diary_entry_id != latest_entry.id
        ):
            book.completion_diary_entry = latest_entry
            book.save(update_fields=["completion_diary_entry"])

    def _get_or_create_item(self, row, result):
        source = result.get("source") or Sources.HARDCOVER.value
        total_pages = result.get("max_progress") or result.get("total_pages")
        defaults = {
            "title": result.get("title") or row.title or str(result["media_id"]),
            "image": result.get("image") or settings.IMG_NONE,
        }
        item = Item.objects.update_or_create(
            media_id=str(result["media_id"]),
            source=source,
            media_type=MediaTypes.BOOK.value,
            defaults=defaults,
        )[0]
        fill_book_pages(item, total_pages)
        # Only the search result's first publication year; the metadata fill
        # completes the Item later.
        helpers.store_free_metadata(item, {"first_publish_year": result.get("first_publish_year")})
        return item

    def _create_book(self, item, row):
        read_dates = [read_date.end for read_date in row.read_dates]
        end_date = max(read_dates) if row.status == Status.COMPLETED.value and read_dates else None
        # A Read with no date is the undated mark, with the same pile as the eye's.
        undated_read = row.status == Status.COMPLETED.value and not read_dates
        return Book.objects.create(
            user=self.user,
            item=item,
            status=row.status,
            progress=0,
            end_date=end_date,
            score=row.rating,
            notes=self._notes(row),
            completed_manually=undated_read,
            undated_read_previous_tracked=undated_read,
        )

    def _import_diary_entries(self, item, row, *, update_current):
        if not row.can_create_diary:
            return None

        latest_date = max(read_date.end for read_date in row.read_dates)
        latest_entry = None
        for index, read_date in enumerate(sorted(row.read_dates, key=lambda date: date.end)):
            if helpers.book_log_on(self.user, item, read_date.end.date()):
                continue
            is_latest = read_date.end == latest_date
            entry = create_diary_entry(
                self.user,
                item,
                consumed_at=read_date.end,
                rating=row.rating if is_latest else None,
                review=row.review if is_latest else "",
                is_rewatch=index > 0,
                tags=row.tags if is_latest else [],
                update_current=update_current and is_latest,
                force_direct=True,
            )
            self.counts["diary"] += 1
            if is_latest:
                latest_entry = entry
        return latest_entry

    def _notes(self, row):
        lines = ["Imported from StoryGraph"]
        mapping = [
            ("Authors", row.authors),
            ("Contributors", row.contributors),
            ("ISBN/UID", row.isbn_uid),
            ("Format", row.format),
            ("Read status", row.read_status),
            ("Date added", _date_text(row.date_added)),
            ("Last date read", _date_text(row.last_date_read)),
            ("Dates read", row.dates_read_raw),
            ("Read count", str(row.read_count) if row.read_count else ""),
            ("Owned", row.raw.get("Owned?")),
            ("Moods", row.raw.get("Moods")),
            ("Pace", row.raw.get("Pace")),
            ("Character- or Plot-Driven", row.raw.get("Character- or Plot-Driven?")),
            ("Strong Character Development", row.raw.get("Strong Character Development?")),
            ("Loveable Characters", row.raw.get("Loveable Characters?")),
            ("Diverse Characters", row.raw.get("Diverse Characters?")),
            ("Flawed Characters", row.raw.get("Flawed Characters?")),
            ("Content Warnings", row.raw.get("Content Warnings")),
            ("Content Warning Description", row.raw.get("Content Warning Description")),
        ]
        for label, value in mapping:
            if value:
                lines.append(f"{label}: {value}")

        extra_reads = row.read_count - len(row.read_dates)
        if extra_reads > 0:
            lines.append(f"Undated reads: {extra_reads}")
        if row.review and not row.can_create_diary:
            lines.append(f"Review: {row.review}")
        if row.tags and not row.can_create_diary:
            lines.append(f"Tags: {', '.join(row.tags)}")
        return "\n".join(lines)


def _date_text(value):
    return value.strftime("%Y/%m/%d") if value else ""


def _not_found(row):
    return f"{row.title or 'StoryGraph row'}: Couldn't resolve StoryGraph book"

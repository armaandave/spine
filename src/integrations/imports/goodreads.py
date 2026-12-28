import csv
import io
import logging
import re
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from datetime import datetime
from decimal import Decimal, InvalidOperation

from django.conf import settings
from django.db import transaction
from django.utils import timezone

from api.services import progress_posts
from api.services.item_metadata import fill_book_pages
from app.models import Book, DiaryEntry, Item, MediaTypes, Sources, Status
from app.providers import hardcover, openlibrary, services
from app.providers.search_rank import normalize_search_text
from app.services import create_diary_entry
from integrations import import_runs
from integrations.imports import helpers
from integrations.imports.helpers import MediaImportError

logger = logging.getLogger(__name__)

REQUIRED_COLUMNS = {"Title", "Exclusive Shelf"}
STATUS_MAP = {
    "read": Status.COMPLETED.value,
    "currently-reading": Status.IN_PROGRESS.value,
    "to-read": Status.PLANNING.value,
    "paused": Status.PAUSED.value,
    "on-hold": Status.PAUSED.value,
    "dnf": Status.DROPPED.value,
    "did-not-finish": Status.DROPPED.value,
    "unfinished": Status.DROPPED.value,
    "abandoned": Status.DROPPED.value,
    "dropped": Status.DROPPED.value,
}
# A shelf someone made can take the place of Goodreads' own three, and then the file doesn't
# say whether its books were finished. These words in its name say they weren't; any other
# name, such as a genre, is guessed as read.
SHELF_GUESSES = (
    (Status.DROPPED.value, re.compile(r"\b(dnf|did ?n[o ]?t finish|not finished|unfinished|abandoned|dropped|gave up|quit)\b")),
    (Status.PAUSED.value, re.compile(r"\b(paused?|on hold|hiatus)\b")),
    (
        Status.PLANNING.value,
        re.compile(
            r"^to\b|\b(to (read|buy|get)|tbr|want|wish|wishlist|maybe|someday|later|next|unread|not read|not started|owned|buy|backlog)\b",
        ),
    ),
    (Status.IN_PROGRESS.value, re.compile(r"^reading$|\b(currently|(now|still) reading|reading now|in progress|started)\b")),
)
ISBN_RE = re.compile(r"[\s=\"'-]+")


@dataclass
class GoodreadsRow:
    index: int
    raw: dict
    book_id: str
    title: str
    author: str
    additional_authors: str
    isbn10_raw: str
    isbn13_raw: str
    isbn10: str
    isbn13: str
    exclusive_shelf: str
    status: str
    status_was_fallback: bool
    rating: Decimal | None
    publisher: str
    binding: str
    number_of_pages: int | None
    year_published: int | None
    original_publication_year: int | None
    date_read: datetime | None
    date_added: datetime | None
    bookshelves: list[str] = field(default_factory=list)
    review: str = ""
    contains_spoilers: bool = False
    private_notes: str = ""
    read_count: int = 0
    owned_copies: int = 0

    @property
    def isbn(self):
        """Return the preferred normalized ISBN for compatibility."""
        return self.isbn13 or self.isbn10

    @property
    def identifiers(self):
        """Return ISBN-13 then ISBN-10, deriving an equivalent form when possible."""
        isbn13 = self.isbn13 or _isbn10_to_isbn13(self.isbn10)
        isbn10 = self.isbn10 or _isbn13_to_isbn10(self.isbn13)
        return list(dict.fromkeys(value for value in (isbn13, isbn10) if value))

    @property
    def can_create_diary(self):
        return self.status == Status.COMPLETED.value and self.date_read is not None


def importer(file, user, mode, shelf_statuses=None):
    """Import books from a Goodreads library CSV export."""
    return GoodReadsImporter(file, user, mode, shelf_statuses=shelf_statuses).import_data()


def replay(user, stored, item):
    """Import a row whose book the import couldn't find onto ``item``, as Add new only would.

    The row keeps the status its shelf had in the import. Returns the counts it brought in.
    """
    row = _normalize_row(stored["index"], stored["raw"], stored.get("answers") or {})
    goodreads = GoodReadsImporter(None, user, "new", resolver=import_runs.NO_LOOKUPS)
    with transaction.atomic():
        goodreads._import_row(row, import_runs.chosen_book(item))
    return dict(goodreads.counts)


def guess_status(shelf):
    """Guess the status of the books on a shelf Goodreads doesn't define."""
    if not shelf:
        return Status.PLANNING.value
    name = " ".join(re.findall(r"[a-z0-9]+", shelf.casefold()))
    for status, words in SHELF_GUESSES:
        if words.search(name):
            return status
    return Status.COMPLETED.value


def custom_shelves(rows):
    """Return the shelves whose status only their owner knows, biggest first, with our guess."""
    counts = Counter(row.exclusive_shelf for row in rows if row.exclusive_shelf not in STATUS_MAP)
    return [
        {"name": shelf, "count": count, "status": guess_status(shelf)}
        for shelf, count in counts.most_common()
        if shelf
    ]


def parse_export(file_or_bytes, shelf_statuses=None):
    """Parse current and legacy Goodreads library CSV exports by header name.

    shelf_statuses holds the owner's answers about their custom shelves, by shelf name.
    """
    payload = file_or_bytes.read() if hasattr(file_or_bytes, "read") else file_or_bytes
    if isinstance(payload, str):
        text = payload
    else:
        try:
            text = payload.decode("utf-8-sig")
        except (AttributeError, UnicodeDecodeError) as error:
            msg = "Invalid file format. Please upload a Goodreads CSV export."
            raise MediaImportError(msg) from error

    reader = csv.DictReader(io.StringIO(text, newline=""))
    fieldnames = {str(name).strip() for name in (reader.fieldnames or []) if name}
    missing = REQUIRED_COLUMNS - fieldnames
    if missing:
        msg = f"Unsupported Goodreads CSV format. Missing columns: {', '.join(sorted(missing))}."
        raise MediaImportError(msg)

    answers = {shelf.casefold(): status for shelf, status in (shelf_statuses or {}).items()}
    try:
        return [_normalize_row(index, row, answers) for index, row in enumerate(reader, start=1)]
    except csv.Error as error:
        msg = "Invalid file format. Please upload a Goodreads CSV export."
        raise MediaImportError(msg) from error


def _normalize_row(index, row, answers):
    cleaned = {str(key).strip(): str(value or "").strip() for key, value in row.items() if key}
    exclusive_shelf = cleaned.get("Exclusive Shelf", "").casefold()
    rating = _rating(cleaned.get("My Rating"))
    date_read = _date(cleaned.get("Date Read"))
    status = STATUS_MAP.get(exclusive_shelf)
    if status is None:
        status = answers.get(exclusive_shelf) or guess_status(exclusive_shelf)
        # A date read or a rating says this one was finished, whatever its shelf is for.
        if status == Status.PLANNING.value and (date_read or rating):
            status = Status.COMPLETED.value
    return GoodreadsRow(
        index=index,
        raw=cleaned,
        book_id=cleaned.get("Book Id", ""),
        title=cleaned.get("Title", ""),
        author=cleaned.get("Author", ""),
        additional_authors=cleaned.get("Additional Authors", ""),
        isbn10_raw=cleaned.get("ISBN", ""),
        isbn13_raw=cleaned.get("ISBN13", ""),
        isbn10=_isbn(cleaned.get("ISBN", ""), length=10),
        isbn13=_isbn(cleaned.get("ISBN13", ""), length=13),
        exclusive_shelf=exclusive_shelf,
        status=status,
        status_was_fallback=exclusive_shelf not in STATUS_MAP and exclusive_shelf not in answers,
        rating=rating,
        publisher=cleaned.get("Publisher", ""),
        binding=cleaned.get("Binding", ""),
        number_of_pages=_positive_int(cleaned.get("Number of Pages")),
        year_published=_positive_int(cleaned.get("Year Published")),
        original_publication_year=_positive_int(cleaned.get("Original Publication Year")),
        date_read=date_read,
        date_added=_date(cleaned.get("Date Added")),
        bookshelves=_bookshelves(cleaned.get("Bookshelves", ""), exclusive_shelf),
        review=cleaned.get("My Review", ""),
        contains_spoilers=_bool(cleaned.get("Spoiler")),
        private_notes=cleaned.get("Private Notes", ""),
        read_count=_positive_int(cleaned.get("Read Count")) or 0,
        owned_copies=_positive_int(cleaned.get("Owned Copies")) or 0,
    )


class GoodreadsResolver:
    """Resolve Goodreads rows to exact or high-confidence Spine book results."""

    SOURCES = (Sources.HARDCOVER.value, Sources.OPENLIBRARY.value)
    # Called with (row, result) as each book is found, so an import can show its progress.
    on_resolved = None

    def __init__(self):
        self._exact_cache = {}
        self._metadata_cache = {}

    def resolve_rows(self, rows):
        resolved = {}
        for row in rows:
            result = self.resolve_one(row)
            if result:
                resolved[row.index] = result
                if self.on_resolved is not None:
                    self.on_resolved(row, result)
        return resolved

    def resolve_one(self, row):
        for source in self.SOURCES:
            for identifier in row.identifiers:
                result = self._exact_lookup(identifier, source)
                if result:
                    result.setdefault("source", source)
                    return result

        return self._metadata_lookup(row)

    def _exact_lookup(self, identifier, source):
        key = (source, identifier)
        if key in self._exact_cache:
            return self._exact_cache[key]

        lookup = (
            hardcover.lookup_book_by_isbn
            if source == Sources.HARDCOVER.value
            else openlibrary.lookup_book_by_isbn
        )
        try:
            result = lookup(identifier)
        except services.ProviderAPIError as error:
            logger.warning("Goodreads %s ISBN lookup failed for %s: %s", source, identifier, error)
            result = None
        self._exact_cache[key] = result
        return result

    def _metadata_lookup(self, row):
        query = " ".join(part for part in (row.title, row.author) if part).strip()
        if not query:
            return None

        key = (
            normalize_search_text(row.title),
            normalize_search_text(row.author),
            row.original_publication_year or row.year_published,
        )
        if key in self._metadata_cache:
            return self._metadata_cache[key]

        for source in self.SOURCES:
            try:
                results = services.search(
                    MediaTypes.BOOK.value,
                    query,
                    1,
                    source,
                    preserve_ranking_fields=True,
                ).get("results", [])
            except services.ProviderAPIError as error:
                logger.warning("Goodreads %s metadata lookup failed for %s: %s", source, query, error)
                continue

            result = _best_metadata_match(row, results)
            if result:
                result.setdefault("source", source)
                self._metadata_cache[key] = result
                return result

        self._metadata_cache[key] = None
        return None


class GoodReadsImporter:
    """Import Goodreads library rows into Spine books and diary entries."""

    def __init__(self, file, user, mode, resolver=None, shelf_statuses=None):
        self.file = file
        self.user = user
        self.mode = mode
        self.shelf_statuses = shelf_statuses
        self.resolver = resolver or GoodreadsResolver()
        self.warnings = []
        self.counts = defaultdict(int)

    def import_data(self):
        rows = parse_export(self.file, self.shelf_statuses)
        self.warnings.extend(
            f"{f'Goodreads shelf {row.exclusive_shelf!r}' if row.exclusive_shelf else row.title}: imported as {row.status}"
            for row in rows
            if row.status_was_fallback
        )
        import_runs.progress().start(len(rows))
        if hasattr(self.resolver, "on_resolved"):
            # Each book shows as it's found, with its cover.
            self.resolver.on_resolved = lambda row, result: import_runs.found_book(result)
        resolved = self.resolver.resolve_rows(rows)
        if self.mode == "overwrite":
            helpers.check_safe_to_replace(sum(row.index in resolved for row in rows), len(rows), noun="books")
        self._report(rows, resolved)

        with transaction.atomic():
            if self.mode == "overwrite":
                self._cleanup()
            for row in rows:
                self._import_row(row, resolved.get(row.index))

        warnings = "\n".join(dict.fromkeys(self.warnings))
        return dict(self.counts), warnings or None

    def _report(self, rows, resolved):
        """Count every book found, then keep each one that wasn't with its row from the file."""
        progress = import_runs.progress()
        for row in rows:
            result = resolved.get(row.index)
            if result:
                import_runs.found_book(result)
            elif row.title:
                progress.unmatched(
                    title=row.title,
                    media_type=MediaTypes.BOOK.value,
                    year=row.original_publication_year or row.year_published,
                    author=", ".join(name for name in (row.author, row.additional_authors) if name),
                    carries={
                        MediaTypes.BOOK.value: 1,
                        "diary": int(row.can_create_diary),
                        "ratings": int(row.rating is not None),
                        "reviews": int(bool(row.review)),
                    },
                    file_data={
                        "index": row.index,
                        "raw": row.raw,
                        # The status the owner gave the row's shelf, or the one it was guessed.
                        "answers": {row.exclusive_shelf: row.status} if row.exclusive_shelf else {},
                    },
                    warnings=(_not_found(row),),
                )
        progress.flush()

    def _cleanup(self):
        books = Book.objects.filter(user=self.user)
        items = list(Item.objects.filter(pk__in=books.values("item_id")))
        DiaryEntry.objects.filter(
            user=self.user,
            item__media_type=MediaTypes.BOOK.value,
        ).delete()
        books.delete()
        # The file replaces these books, so their saves and likes don't come back.
        progress_posts.forget_titles(self.user.pk, items)

    def _import_row(self, row, result):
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

        latest_entry, diary_created = self._import_diary_entry(
            item,
            row,
            update_current=created,
        )
        if row.rating is not None and (created or diary_created):
            self.counts["ratings"] += 1
        if row.review and (created or diary_created):
            self.counts["reviews"] += 1
        book.refresh_from_db()
        if (
            latest_entry
            and (created or book.completion_diary_entry_id is None)
            and book.completion_diary_entry_id != latest_entry.id
        ):
            book.completion_diary_entry = latest_entry
            book.save(update_fields=["completion_diary_entry"])

    def _get_or_create_item(self, row, result):
        source = result.get("source") or Sources.HARDCOVER.value
        title = result.get("title") or row.title or str(result["media_id"])
        image = result.get("image") or settings.IMG_NONE
        total_pages = result.get("max_progress") or result.get("total_pages") or row.number_of_pages
        item, _ = Item.objects.get_or_create(
            media_id=str(result["media_id"]),
            source=source,
            media_type=MediaTypes.BOOK.value,
            defaults={
                "title": title,
                "image": image,
                "total_pages": total_pages,
            },
        )

        update_fields = []
        if title and item.title != title:
            item.title = title
            update_fields.append("title")
        if image and item.image != image:
            item.image = image
            update_fields.append("image")
        if update_fields:
            item.save(update_fields=update_fields)
        fill_book_pages(item, total_pages)
        # Only the first publication year, which the export or search result carries;
        # the metadata fill completes the Item later.
        helpers.store_free_metadata(
            item,
            {"first_publish_year": row.original_publication_year or result.get("first_publish_year")},
        )
        return item

    def _create_book(self, item, row):
        history_date = row.date_read or row.date_added
        undated_read = row.status == Status.COMPLETED.value and row.date_read is None
        book = Book(
            user=self.user,
            item=item,
            status=row.status,
            progress=0,
            end_date=row.date_read if row.status == Status.COMPLETED.value else None,
            score=row.rating,
            notes=self._notes(row),
            # A Read with no date is the undated mark, with the same pile as the eye's.
            completed_manually=undated_read,
            undated_read_previous_tracked=undated_read,
        )
        if history_date:
            book._history_date = history_date
        book.save()

        # Completing a Book creates a BookSession whose default end date is now.
        # Preserve the export's completion date in both records after that hook runs.
        if row.status == Status.COMPLETED.value and row.date_read:
            book.reading_sessions.filter(status=Status.COMPLETED.value).update(
                end_date=row.date_read,
            )
            book.end_date = row.date_read
            book._history_date = row.date_read
            book.save(update_fields=["end_date"])
        return book

    def _import_diary_entry(self, item, row, *, update_current):
        if not row.can_create_diary:
            if row.review:
                self.warnings.append(
                    f"{row.title or 'Goodreads row'}: Review was not imported because Date Read is missing",
                )
            return None, False

        existing = helpers.book_log_on(self.user, item, row.date_read.date())
        if existing:
            return existing, False

        entry = create_diary_entry(
            self.user,
            item,
            consumed_at=row.date_read,
            rating=row.rating,
            review=row.review,
            is_rewatch=row.read_count > 1,
            tags=row.bookshelves,
            update_current=update_current,
            force_direct=True,
        )
        if row.contains_spoilers:
            entry.contains_spoilers = True
            entry.save(update_fields=["contains_spoilers", "updated_at"])
        self.counts["diary"] += 1
        return entry, True

    def _notes(self, row):
        lines = ["Imported from Goodreads"]
        mapping = [
            ("Goodreads ID", row.book_id),
            ("Author", row.author),
            ("Additional authors", row.additional_authors),
            ("ISBN", row.isbn10_raw),
            ("ISBN13", row.isbn13_raw),
            ("Binding", row.binding),
            ("Publisher", row.publisher),
            ("Number of pages", str(row.number_of_pages) if row.number_of_pages else ""),
            ("Year published", str(row.year_published) if row.year_published else ""),
            (
                "Original publication year",
                str(row.original_publication_year) if row.original_publication_year else "",
            ),
            ("Date added", _date_text(row.date_added)),
            ("Date read", _date_text(row.date_read)),
            ("Exclusive shelf", row.exclusive_shelf),
            ("Bookshelves", ", ".join(row.bookshelves)),
            ("Read count", str(row.read_count) if row.read_count else ""),
            ("Owned copies", str(row.owned_copies) if row.owned_copies else ""),
            ("Private notes", row.private_notes),
            ("Review", row.review if not row.can_create_diary else ""),
        ]
        for label, value in mapping:
            if value:
                lines.append(f"{label}: {value}")

        dated_reads = 1 if row.date_read else 0
        undated_reads = max(0, row.read_count - dated_reads)
        if undated_reads:
            lines.append(f"Undated reads: {undated_reads}")
        return "\n".join(lines)


def _not_found(row):
    label = row.title or f"Goodreads row {row.index}"
    author = f" by {row.author}" if row.author else ""
    return f"{label}{author}: Couldn't find this book"


def _best_metadata_match(row, results):
    matches = []
    seen = set()
    expected_titles = set(_title_variants(row.title))
    expected_authors = _author_variants(row.author)
    expected_years = {
        year
        for year in (row.original_publication_year, row.year_published)
        if year
    }
    for result in results:
        media_id = str(result.get("media_id") or "")
        if not media_id or media_id in seen:
            continue
        seen.add(media_id)

        if not expected_titles.intersection(_title_variants(result.get("title"))):
            continue

        candidate_authors = result.get("author_name")
        if expected_authors and not _candidate_author_variants(candidate_authors).intersection(
            expected_authors,
        ):
            continue

        candidate_year = _candidate_year(result)
        if expected_years and candidate_year not in expected_years:
            continue

        matches.append(result)

    return matches[0] if len(matches) == 1 else None


def _title_variants(value):
    raw = str(value or "")
    candidates = [raw, re.sub(r"\([^)]*\)", " ", raw), raw.split(":", 1)[0]]
    return list(dict.fromkeys(normalized for part in candidates if (normalized := normalize_search_text(part))))


def _author_variants(value):
    raw = str(value or "").strip()
    if not raw:
        return set()
    candidates = [raw]
    if "," in raw:
        family_name, given_names = raw.split(",", 1)
        candidates.append(f"{given_names} {family_name}")
    return {
        normalized
        for candidate in candidates
        if (normalized := normalize_search_text(candidate))
    }


def _candidate_author_variants(value):
    candidates = value if isinstance(value, (list, tuple)) else [value]
    return set().union(*(_author_variants(candidate) for candidate in candidates))


def _candidate_year(result):
    value = result.get("first_publish_year") or result.get("release_date")
    match = re.search(r"\b(\d{4})\b", str(value or ""))
    return int(match.group(1)) if match else None


def _bookshelves(value, exclusive_shelf):
    shelves = [shelf.strip() for shelf in str(value or "").split(",") if shelf.strip()]
    return list(dict.fromkeys(shelf for shelf in shelves if shelf.casefold() != exclusive_shelf))


def _rating(value):
    if value in (None, ""):
        return None
    try:
        rating = Decimal(str(value))
    except (InvalidOperation, TypeError):
        return None
    if rating == 0:
        return None
    if not Decimal("0") < rating <= Decimal("5"):
        return None
    return rating * 2


def _positive_int(value):
    try:
        parsed = int(str(value))
    except (TypeError, ValueError):
        return None
    return parsed if parsed > 0 else None


def _bool(value):
    return str(value or "").strip().casefold() in {"1", "true", "yes", "y"}


def _date(value):
    if not value:
        return None
    try:
        parsed = datetime.strptime(str(value), "%Y/%m/%d")
    except ValueError:
        return None
    return parsed.replace(tzinfo=timezone.get_current_timezone())


def _date_text(value):
    return value.strftime("%Y/%m/%d") if value else ""


def _isbn(value, *, length):
    cleaned = ISBN_RE.sub("", str(value or "")).upper()
    if length == 13 and _valid_isbn13(cleaned):
        return cleaned
    if length == 10 and _valid_isbn10(cleaned):
        return cleaned
    return ""


def _valid_isbn13(value):
    if len(value) != 13 or not value.isdigit():
        return False
    total = sum((1 if index % 2 == 0 else 3) * int(digit) for index, digit in enumerate(value[:12]))
    return (10 - total % 10) % 10 == int(value[-1])


def _valid_isbn10(value):
    if len(value) != 10 or not value[:9].isdigit() or not (value[-1].isdigit() or value[-1] == "X"):
        return False
    total = sum((10 - index) * (10 if digit == "X" else int(digit)) for index, digit in enumerate(value))
    return total % 11 == 0


def _isbn10_to_isbn13(value):
    if not _valid_isbn10(value):
        return ""
    prefix = f"978{value[:9]}"
    total = sum((1 if index % 2 == 0 else 3) * int(digit) for index, digit in enumerate(prefix))
    return f"{prefix}{(10 - total % 10) % 10}"


def _isbn13_to_isbn10(value):
    if not _valid_isbn13(value) or not value.startswith("978"):
        return ""
    body = value[3:12]
    total = sum((10 - index) * int(digit) for index, digit in enumerate(body))
    check = (11 - total % 11) % 11
    suffix = "X" if check == 10 else str(check)
    return f"{body}{suffix}"

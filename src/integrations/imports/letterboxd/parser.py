import csv
import hashlib
import html
import io
import zipfile
from collections import Counter
from dataclasses import dataclass, field
from datetime import datetime
from decimal import Decimal, InvalidOperation
from pathlib import PurePosixPath

from django.utils import timezone
from django.utils.html import strip_tags

from integrations.imports.helpers import MediaImportError


STANDARD_FILES = {
    "diary.csv",
    "watched.csv",
    "watchlist.csv",
    "ratings.csv",
    "reviews.csv",
    "likes/films.csv",
}
# Links in these open one log or review; links everywhere else open the film.
ENTRY_LINK_FILES = {"diary.csv", "reviews.csv"}
SKIP_PREFIXES = ("deleted/", "orphaned/", "__MACOSX/")
SKIP_FILES = {"profile.csv", "comments.csv", "likes/lists.csv", "likes/reviews.csv"}
LIST_HEADER = ["Position", "Name", "Year", "URL", "Description"]
# The parts of an export holding one film per row, in the order they're read.
SECTIONS = ("diary", "watched", "watchlist", "ratings", "reviews", "likes")
# What the importer reads from a row, kept for a film the import couldn't find.
STORED_FIELDS = (
    "uri",
    "name",
    "year",
    "rating",
    "date",
    "rewatch",
    "tags",
    "review",
    "position",
    "source_id",
    "source_order",
    "entry_link",
)


@dataclass
class LetterboxdList:
    name: str
    description: str
    tags: list[str] = field(default_factory=list)
    rows: list[dict] = field(default_factory=list)


@dataclass
class LetterboxdExport:
    diary: list[dict] = field(default_factory=list)
    watched: list[dict] = field(default_factory=list)
    watchlist: list[dict] = field(default_factory=list)
    ratings: list[dict] = field(default_factory=list)
    reviews: list[dict] = field(default_factory=list)
    likes: list[dict] = field(default_factory=list)
    lists: list[LetterboxdList] = field(default_factory=list)

    def rows_with_uris(self):
        """Yield all rows that can resolve to a film."""
        yield from self.diary
        yield from self.watched
        yield from self.watchlist
        yield from self.ratings
        yield from self.reviews
        yield from self.likes
        for custom_list in self.lists:
            yield from custom_list.rows


def parse_export(file_or_bytes):
    """Parse a Letterboxd export zip."""
    payload = file_or_bytes.read() if hasattr(file_or_bytes, "read") else file_or_bytes
    export = LetterboxdExport()

    try:
        archive = zipfile.ZipFile(io.BytesIO(payload))
    except zipfile.BadZipFile as error:
        msg = "Invalid file format. Please upload a Letterboxd ZIP export."
        raise MediaImportError(msg) from error

    for member in archive.infolist():
        path = _clean_path(member.filename)
        if not path or member.is_dir() or _skip_path(path):
            continue
        if path in STANDARD_FILES:
            rows = [
                {**_normalize_row(row), "entry_link": path in ENTRY_LINK_FILES}
                for row in _read_dicts(archive, member)
            ]
            _add_source_identity(rows)
            setattr(export, _attr_for_path(path), rows)
        elif path.startswith("lists/") and path.endswith(".csv"):
            export.lists.append(_read_list(archive, member, path))

    return export


def stored_row(row):
    """Return a parsed row as JSON, for restored_row to read back."""
    stored = {key: row[key] for key in STORED_FIELDS if key in row}
    if stored.get("rating") is not None:
        stored["rating"] = str(stored["rating"])
    if stored.get("date") is not None:
        # The file's day, not a moment: wherever it's put back, it's that day there.
        stored["date"] = stored["date"].date().isoformat()
    return stored


def restored_row(stored):
    """Return a row stored by stored_row as the parser gave it."""
    row = dict(stored)
    if row.get("rating") is not None:
        row["rating"] = Decimal(row["rating"])
    if row.get("date"):
        # Midnight where it's put back, as the parser makes it. A row kept as a whole
        # moment starts with its day.
        row["date"] = _date(row["date"][:10])
    return row


def restored_export(stored):
    """Rebuild an export holding only one film's stored rows.

    ``stored`` holds each part's rows by name, and its lists as {name, description, tags, rows}.
    """
    export = LetterboxdExport(
        **{section: [restored_row(row) for row in stored.get(section, [])] for section in SECTIONS},
    )
    export.lists = [
        LetterboxdList(
            name=entry["name"],
            description=entry.get("description", ""),
            tags=list(entry.get("tags") or []),
            rows=[restored_row(row) for row in entry.get("rows", [])],
        )
        for entry in stored.get("lists", [])
    ]
    return export


def _clean_path(path):
    return str(PurePosixPath(path.replace("\\", "/")))


def _skip_path(path):
    return path in SKIP_FILES or path.startswith(SKIP_PREFIXES)


def _attr_for_path(path):
    return "likes" if path == "likes/films.csv" else path.removesuffix(".csv")


def _text(archive, member):
    return archive.read(member).decode("utf-8-sig")


def _read_dicts(archive, member):
    return list(csv.DictReader(io.StringIO(_text(archive, member))))


def _read_list(archive, member, path):
    rows = list(csv.reader(io.StringIO(_text(archive, member))))
    header_index = next(
        (
            index
            for index, row in enumerate(rows)
            if [cell.strip() for cell in row[: len(LIST_HEADER)]] == LIST_HEADER
        ),
        None,
    )
    if header_index is None:
        raise MediaImportError(f"{path}: Unsupported Letterboxd list CSV format.")

    metadata = _list_metadata(rows[:header_index])
    name = metadata.get("name") or _display_name_from_path(path)
    description = _plain_text(metadata.get("description", ""))
    tags = _tags(metadata.get("tags") or metadata.get("tag") or "")
    headers = rows[header_index]
    items = [_normalize_row(dict(zip(headers, row, strict=False))) for row in rows[header_index + 1 :] if row]
    return LetterboxdList(name=name, description=description, tags=tags, rows=items)


def _list_metadata(rows):
    """The list's name, tags and description from the lines above its films.

    Letterboxd writes a header row (Date,Name,Tags,URL,Description) over one row of values.
    One "Key,value" pair per row is also accepted.
    """
    rows = [row for row in rows if any(cell.strip() for cell in row)]
    for index, row in enumerate(rows[:-1]):
        keys = [cell.strip().lower() for cell in row]
        if "name" in keys and "url" in keys:
            return {key: value.strip() for key, value in zip(keys, rows[index + 1], strict=False) if key}
    return {row[0].strip().lower(): ",".join(row[1:]).strip() for row in rows if len(row) > 1 and row[0].strip()}


def _plain_text(value):
    """Letterboxd descriptions are HTML; lists show plain text."""
    return " ".join(html.unescape(strip_tags(value)).split())


def _display_name_from_path(path):
    return PurePosixPath(path).stem.replace("-", " ").replace("_", " ").title()


def _normalize_row(row):
    row = {key.strip(): (value or "").strip() for key, value in row.items() if key}
    row["uri"] = row.get("Letterboxd URI") or row.get("URL") or ""
    row["name"] = row.get("Name") or ""
    row["year"] = _int_or_none(row.get("Year"))
    row["rating"] = _rating(row.get("Rating"))
    row["date"] = _date(row.get("Watched Date") or row.get("Date"))
    rewatch = row.get("Rewatch")
    row["rewatch"] = None if rewatch == "" else rewatch == "Yes"
    row["tags"] = _tags(row.get("Tags", ""))
    row["review"] = row.get("Review", "")
    row["position"] = _int_or_none(row.get("Position"))
    return row


def _add_source_identity(rows):
    """Add stable per-record identity without treating a date as unique."""
    occurrences = Counter()
    for order, row in enumerate(rows):
        key = (row.get("uri"), row.get("date"))
        occurrence = occurrences[key]
        occurrences[key] += 1
        identity = f"{key[0]}|{key[1].date().isoformat() if key[1] else ''}|{occurrence}"
        row["source_id"] = hashlib.sha256(identity.encode()).hexdigest()
        row["source_order"] = order


def _tags(value):
    return [tag.strip() for tag in value.split(",") if tag.strip()]


def _int_or_none(value):
    try:
        return int(value) if value not in (None, "") else None
    except ValueError:
        return None


def _rating(value):
    if not value:
        return None
    try:
        rating = Decimal(value) * 2
    except (InvalidOperation, TypeError):
        return None
    return rating if Decimal("0") <= rating <= Decimal("10") else None


def _date(value):
    if not value:
        return None
    try:
        parsed = datetime.strptime(value, "%Y-%m-%d")
    except ValueError:
        return None
    return parsed.replace(tzinfo=timezone.get_current_timezone())

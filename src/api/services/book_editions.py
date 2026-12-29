"""The copy of a book one reader holds: its editions, its scan and its length.

docs/book-editions-contract.md. A pick is one reader's: it sets what their own pages are
out of and shows its cover to them, and never touches the Item everyone shares.
"""

import logging
import re

from django.core.exceptions import ValidationError
from django.db import transaction

from api.services import media as media_service
from app import book_tracking
from app.isbn import isbn_pair
from app.models import (
    BookEditionPreference,
    CustomPosterPreference,
    Item,
    MediaTypes,
    Sources,
)
from app.providers import hardcover, openlibrary
from app.providers import services as provider_services
from app.providers.search_rank import normalize_search_text
from app.utils.color import build_accent_palette, get_poster_accent_from_url

logger = logging.getLogger(__name__)

MAX_PAGES = 99_999
PROVIDERS = {Sources.HARDCOVER.value: hardcover, Sources.OPENLIBRARY.value: openlibrary}
# What a scan found (BE-005).
MATCHED = "matched"
OTHER_BOOK = "other_book"
NOT_FOUND = "not_found"


def preference_for(user, item):
    """Return this reader's copy of a book, or None."""
    if item is None or not user or not user.is_authenticated:
        return None
    return BookEditionPreference.objects.filter(user=user, item=item).first()


# The edition list


def editions(*, source, media_id, user):
    """Return a book's editions to pick from, and the copy this reader holds."""
    item = find_item(source, media_id)
    preference = preference_for(user, item)
    rows = _for_scanning(_hardcover_editions(source, media_id))
    if preference and preference.edition_id and not any(_is_picked(row, preference) for row in rows):
        # A scan can find an edition the list has merged or never had.
        rows.insert(0, _saved_edition(preference))
    return {
        "current": state(preference, item=item),
        "editions": [{**row, "is_selected": bool(preference and _is_picked(row, preference))} for row in rows],
    }


def _hardcover_editions(source, media_id):
    """Return Hardcover's editions of a book, by ISBN when it isn't Hardcover's own."""
    if source == Sources.HARDCOVER.value:
        return hardcover.book_editions(media_id)
    if source != Sources.OPENLIBRARY.value:
        return []
    metadata = provider_services.get_media_metadata(MediaTypes.BOOK.value, media_id, source)
    for isbn in ((metadata.get("details") or {}).get("isbn") or [])[:2]:
        if found := hardcover.edition_by_isbn(*isbn_pair(isbn)):
            return hardcover.book_editions(found[1]["media_id"])
    return []


def _for_scanning(rows):
    """Sort and trim editions for a quick look (BE-002).

    Hardcover sends the most read first, and that order stays, with the ones that say
    no length after the ones that do. Records that would read the same are one row, the
    most read, and a record that says nothing to tell it by is left out.
    """
    kept = {}
    for row in rows:
        key = tuple(
            normalize_search_text(row[name]) for name in ("edition_format", "pages", "publisher", "language")
        )
        if any(key[:3]):
            kept.setdefault(key, row)
    return sorted(kept.values(), key=lambda row: row["pages"] is None)


def _is_picked(row, preference):
    return (row["source"], row["id"]) == (preference.source, preference.edition_id)


def _saved_edition(preference):
    return {
        "source": preference.source,
        "id": preference.edition_id,
        "title": preference.item.title,
        "edition_format": preference.edition_format or None,
        "pages": preference.edition_pages,
        "isbn_13": preference.isbn_13 or None,
        "isbn_10": preference.isbn_10 or None,
        "publisher": preference.publisher or None,
        "release_date": preference.release_date or None,
        "image": preference.cover_url or None,
        "users_count": 0,
        "language": None,
    }


# The copy held


def state(preference, *, item=None, metadata=None):
    """Return the copy a reader holds, as a book's page and its editions show it.

    With none picked, it's the book's own format and length and `is_default` is true.
    """
    details = (metadata or {}).get("details") or {}
    default_pages = (item.total_pages if item else None) or details.get("number_of_pages") or None
    default_format = details.get("format") or details.get("physical_format")
    return {
        "is_default": preference is None,
        "source": (preference.source or None) if preference else None,
        "id": (preference.edition_id or None) if preference else None,
        "edition_format": (preference.edition_format or None)
        if preference
        else (default_format if default_format != "Unknown" else None),
        "publisher": (preference.publisher or None) if preference else None,
        "isbn_13": (preference.isbn_13 or None) if preference else None,
        "isbn_10": (preference.isbn_10 or None) if preference else None,
        "release_date": (preference.release_date or None) if preference else None,
        "image": (preference.cover_url or None) if preference else None,
        "edition_pages": preference.edition_pages if preference else None,
        "custom_pages": preference.custom_pages if preference else None,
        "total_pages": (preference.total_pages if preference else None) or default_pages,
        "default_pages": default_pages,
    }


def details_with_edition(details, edition):
    """Return a book page's details for the copy held (BE-001).

    `release_date` and `original_release_date` stay the book's: they give its year.
    """
    if edition["is_default"]:
        return details
    details = {**details, "number_of_pages": edition["total_pages"]}
    isbns = [isbn for isbn in (edition["isbn_13"], edition["isbn_10"]) if isbn]
    if edition["id"]:
        # Open Library's pages say physical_format.
        details["physical_format" if "physical_format" in details else "format"] = edition["edition_format"]
        details.update(
            publishers=[edition["publisher"]] if edition["publisher"] else None,
            publish_date=edition["release_date"],
        )
    if edition["id"] or isbns:
        details["isbn"] = isbns or None
    return details


def save(*, source, media_id, user, edition=None, isbn=None, custom_pages=None):
    """Hold this copy: an edition, a length typed for it, or both (BE-001).

    It replaces the copy held before, so what isn't sent is gone. An ISBN with no
    edition is a scanned book no provider knows, kept beside the length typed for it.
    """
    custom_pages = _checked_pages(custom_pages)
    fields = dict.fromkeys(
        ("source", "edition_id", "isbn_13", "isbn_10", "edition_format", "publisher", "release_date", "cover_url"),
        "",
    )
    fields["edition_pages"] = None
    if edition:
        fields.update(_edition_fields(_edition_from_provider(edition, source=source, media_id=media_id)))
    elif isbn:
        fields["isbn_13"], fields["isbn_10"] = _checked_isbn(isbn)
    if not edition and custom_pages is None:
        message = "Send an edition, custom_pages, or both."
        raise ValidationError(message)

    item = media_service._customizable_item(source=source, media_type=MediaTypes.BOOK.value, media_id=media_id)
    # Read before the transaction: it downloads the cover.
    accent = _cover_accent(user, item, fields["cover_url"])
    with transaction.atomic():
        preference, _created = BookEditionPreference.objects.update_or_create(
            user=user,
            item=item,
            defaults={**fields, "custom_pages": custom_pages},
        )
        _show_cover(user, item, fields["cover_url"], accent)
        book_tracking.fit_open_journey(user, item)
    return state(preference, item=item)


def clear(*, source, media_id, user):
    """Go back to the book's own length and cover."""
    item = find_item(source, media_id)
    preference = preference_for(user, item)
    if preference:
        with transaction.atomic():
            preference.delete()
            _show_cover(user, item, "", "")
            book_tracking.fit_open_journey(user, item)
    return state(None, item=item)


def find_item(source, media_id):
    """Return a book's Item, or None while nobody has saved it."""
    return Item.objects.filter(source=source, media_type=MediaTypes.BOOK.value, media_id=media_id).first()


def _checked_pages(value):
    if value in (None, ""):
        return None
    if isinstance(value, bool) or not re.fullmatch(r"\d{1,6}", str(value)) or not 1 <= int(value) <= MAX_PAGES:
        message = f"Pages must be a whole number from 1 to {MAX_PAGES}."
        raise ValidationError(message)
    return int(value)


def _checked_isbn(value):
    pair = isbn_pair(value)
    if not any(pair):
        message = "That isn't a book's ISBN."
        raise ValidationError(message)
    return pair


def _edition_from_provider(edition, *, source, media_id):
    """Return the edition a phone named, as its provider has it, never as sent."""
    if not isinstance(edition, dict):
        message = "edition must be an object with source and id."
        raise ValidationError(message)
    provider = PROVIDERS.get(edition.get("source"))
    edition_id = str(edition.get("id") or "")
    if provider is None or not re.fullmatch(r"\d+" if provider is hardcover else r"OL\d+M", edition_id):
        message = "Unknown edition."
        raise ValidationError(message)
    listed = []
    if provider is hardcover and source == Sources.HARDCOVER.value:
        # The sheet just read this list, so it's in the cache.
        listed = hardcover.book_editions(media_id)
    row = next((row for row in listed if row["id"] == edition_id), None) or provider.edition(edition_id)
    if row is None:
        message = "Unknown edition."
        raise ValidationError(message)
    return row


def _edition_fields(row):
    values = {
        "source": row["source"],
        "edition_id": row["id"],
        "isbn_13": row["isbn_13"],
        "isbn_10": row["isbn_10"],
        "edition_format": row["edition_format"],
        "publisher": row["publisher"],
        "release_date": row["release_date"],
        "cover_url": row["image"],
    }
    fields = {}
    for name, value in values.items():
        text = str(value or "")
        limit = BookEditionPreference._meta.get_field(name).max_length
        # Half a URL or ISBN is wrong, and half a publisher's name still says who.
        fields[name] = text if len(text) <= limit else (text[:limit] if name in ("edition_format", "publisher") else "")
    pages = row["pages"]
    return {**fields, "edition_pages": pages if pages and pages <= MAX_PAGES else None}


# Its cover


def _picked_artwork(user, item):
    """Return whether this reader picked a poster, which an edition never replaces."""
    return CustomPosterPreference.objects.filter(user=user, item=item, from_edition=False).exists()


def _cover_accent(user, item, cover_url):
    if not cover_url or _picked_artwork(user, item):
        return ""
    return build_accent_palette(get_poster_accent_from_url(cover_url))["accent"]


def _show_cover(user, item, cover_url, accent):
    """Show the held edition's cover, unless its reader picked a poster (BE-004)."""
    if _picked_artwork(user, item):
        return
    if cover_url and len(cover_url) <= CustomPosterPreference._meta.get_field("custom_image_url").max_length:
        CustomPosterPreference.objects.update_or_create(
            user=user,
            item=item,
            defaults={"custom_image_url": cover_url, "accent_color": accent, "from_edition": True},
        )
        return
    for poster in CustomPosterPreference.objects.filter(user=user, item=item, from_edition=True):
        poster.delete()


# The scan


def resolve_isbn(*, source, media_id, isbn):
    """Find a scanned ISBN: Hardcover first, then Open Library (BE-005)."""
    isbn_13, isbn_10 = _checked_isbn(isbn)
    result = {"isbn_13": isbn_13 or None, "isbn_10": isbn_10 or None, "edition": None, "book": None}
    failure = None
    found = None
    try:
        found = hardcover.edition_by_isbn(isbn_13, isbn_10)
    except provider_services.ProviderAPIError as error:
        logger.warning("Hardcover couldn't look up ISBN %s: %s", isbn_13, error)
        failure = error
    if found is None:
        try:
            edition = openlibrary.edition_by_isbn(isbn_13 or isbn_10)
        except provider_services.ProviderAPIError as error:
            raise failure or error from None
        if edition is None:
            if failure:
                # Hardcover may know it, so "not found" would be a guess.
                raise failure
            return {**result, "status": NOT_FOUND}
        found = edition, _open_library_book(edition)
    edition, book = found
    # The number scanned is the book's own, whatever the record says beside it.
    edition = {**edition, "isbn_13": isbn_13 or edition["isbn_13"], "isbn_10": isbn_10 or edition["isbn_10"]}
    matched = _is_this_book(edition, book, source=source, media_id=media_id)
    return {**result, "status": MATCHED if matched else OTHER_BOOK, "edition": edition, "book": book}


def _open_library_book(edition):
    """Name the book of an edition only Open Library knows."""
    return {
        "source": Sources.OPENLIBRARY.value,
        "media_id": edition["id"],
        "title": edition["title"],
        "author": None,
        "image": edition["image"],
    }


def _is_this_book(edition, book, *, source, media_id):
    """Return whether a scan is of the book whose page it was made on.

    By id, else by title: Hardcover holds some books twice, and Open Library has its own
    ids. A "(Movie Tie-In)" doesn't make it another book, and a subtitle might.
    """
    if (book["source"], book["media_id"]) == (source, str(media_id)):
        return True
    item = find_item(source, media_id)
    title = item.title if item else provider_services.get_media_metadata(MediaTypes.BOOK.value, media_id, source)["title"]
    return bool(_titles(title) & (_titles(edition["title"]) | _titles(book["title"])))


def _titles(value):
    raw = str(value or "")
    names = (raw, re.sub(r"\([^)]*\)", " ", raw))
    return {name for part in names if (name := normalize_search_text(part))}

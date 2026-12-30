"""One page count for a book: the length of the copy its middle reader holds.

Hardcover's own `pages` is its default cover edition's, which can be a rare printing
(Dune's 528-page hardcover has 80 readers; its 688, 704 and 896-page paperbacks have
thousands each). This works the length out from the editions people actually read. It is
the shared default everyone sees: a copy or length one reader picks for themselves is
theirs alone and never comes through here.
"""

import re

# What canonical_pages needs of each edition, to nest in a query on `books`. The most
# read come first, and a famous book has hundreds that nobody reads.
EDITIONS_FIELD = """
editions(
  where: {pages: {_gt: 0}},
  order_by: [{users_count: desc_nulls_last}, {id: asc}],
  limit: 100
) {
  title
  pages
  users_count
  edition_format
  isbn_13
  reading_format { format }
  language { language }
}
"""

# Lengths no single book has: Hardcover's typed-in junk runs from 1 to 99,998.
MIN_PAGES = 5
MAX_PAGES = 10_000
# An edition this many of the book's readers hold counts whatever its length is. One
# fewer hold must be near the typical length.
POPULAR_SHARE = 0.01
POPULAR_READERS = 3
NEAR_TYPICAL = (0.6, 1.6)

AUDIO = re.compile(r"\b(audio\w*|audible|cassette|cd|mp3)\b", re.IGNORECASE)
ENGLISH_ISBN = re.compile(r"978-?[01]")
# Another thing than the book, unless the book itself is called that.
OTHER_THING = re.compile(r"\bbox(ed)?[ -]?set\b|\bgraphic novel\b|\bvol(ume)?\b\.? *\d", re.IGNORECASE)


def canonical_pages(editions, *, title=""):
    """Return the reader-weighted median length of a book's editions, or None.

    English editions decide when there are any, since a translation runs longer or
    shorter. The answer is always a real edition's length, never an average.
    """
    readable = [edition for edition in editions or [] if _is_readable(edition, title)]
    rows = [edition for edition in readable if _is_english(edition)] or readable
    lengths = [(edition["pages"], edition.get("users_count") or 0) for edition in rows]
    if not any(readers for _, readers in lengths):
        # Nobody holds any, so each edition says as much as the next.
        lengths = [(pages, 1) for pages, _ in lengths]
    typical = _middle(lengths)
    if typical is None:
        return None
    popular = max(POPULAR_READERS, POPULAR_SHARE * sum(readers for _, readers in lengths))
    low, high = (typical * share for share in NEAR_TYPICAL)
    return _middle([(pages, readers) for pages, readers in lengths if readers >= popular or low <= pages <= high])


def _middle(lengths):
    """Return the length half the readers are at or under."""
    total = sum(readers for _, readers in lengths)
    passed = 0
    for pages, readers in sorted(lengths):
        passed += readers
        if readers and passed * 2 >= total:
            return pages
    return None


def _is_readable(edition, title):
    """Return whether this is a print or ebook copy of the book with a believable length."""
    pages = edition.get("pages")
    if not isinstance(pages, int) or not MIN_PAGES <= pages <= MAX_PAGES:
        return False
    if (edition.get("reading_format") or {}).get("format") == "Listened" or AUDIO.search(
        edition.get("edition_format") or "",
    ):
        return False
    return not OTHER_THING.search(edition.get("title") or "") or bool(OTHER_THING.search(title or ""))


def _is_english(edition):
    """Return whether an edition is in English; with no language, its ISBN says."""
    language = (edition.get("language") or {}).get("language")
    if language:
        return language == "English"
    isbn = edition.get("isbn_13")
    return not isbn or bool(ENGLISH_ISBN.match(isbn))

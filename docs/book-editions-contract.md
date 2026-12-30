# Book Editions Contract

Status: **built, waiting for its phone test**

Last reviewed: **2026-12-29**

A reader's copy is often not the one Spine knows: the airport paperback of *Dune Messiah* has
281 pages and Spine says 304. This contract lets a reader say which copy they hold. It builds on
the [Book Tracking Contract](book-tracking-contract.md) and the
[Stats Contract](stats-contract.md).

## BE-001: The copy you hold is yours alone

- One reader holds at most one copy of a book: an edition, a length typed for it, or both
  (`BookEditionPreference`).
- A typed length wins over the edition's, which wins over the book's own.
- The shared book never changes: its length, format, cover, ratings, reviews, lists and
  `original_release_date` are the same for everyone.
- Saving replaces the whole copy, so picking an edition drops a length typed for the last one.
- On the book's page, the length, format, publisher, publish date and ISBN are the copy's. The
  book's year stays the book's.

## BE-002: The editions to pick from

- Hardcover's editions, most read first; the ones with no length come last.
- Records that would read the same (format, pages, publisher and language) are one row. Records
  that say nothing to tell them by, and audiobooks, are left out.
- The edition held is always listed, on top when the list doesn't have it.

## BE-003: Reading

- Changing copies moves the read under way: a page typed stays that page, a percent typed stays
  that percent, and a page past the new copy's end keeps its percent.
- Changing copies is never activity.
- A logged read keeps the length it was logged with (STAT-201). A stopped read keeps its pages,
  and picking it up again opens at a place inside the copy held.

## BE-004: The edition's cover

- The last thing chosen shows, everywhere its reader sees the book: picking or scanning a new
  edition shows its cover, and picking a poster after that shows the poster.
- A poster changes only the cover. The edition, its format, ISBN and length stay.
- Choosing the edition already held again (or typing its length) never replaces a poster picked by
  hand.
- An edition's cover stands in front of an earlier poster, which is back when the edition goes or
  gives way to one with no cover.
- Resetting a poster goes back to the edition's cover, else the book's own.
- The poster picker always lists the cover shown, the edition's cover and the one a reset goes back
  to, and marks the one shown.
- An edition's cover is never anyone else's default, whoever picked it. A curator's pick stays
  everyone's default behind it.

## BE-005: Scanning

- An ISBN comes from the barcode or the printed number, in either form, with its check digit.
- Hardcover answers first, then Open Library. Google Books isn't asked: it refuses requests
  without a key.
- The answer is the edition of this book, another book's edition (named, and usable anyway), or
  not found. Not found is only said when both answered.
- A found edition with no length asks for it and keeps the edition. A book nobody lists can be
  kept with its ISBN and a typed length.

## BE-006: Scanning from Search

- With Books picked, Search's field has a scan button. It finds the ISBN as BE-005 does, holds that
  edition and opens its book, whether or not the edition has a length.
- An edition only Open Library has goes to Hardcover's book when the title and an author are the
  same, else to Open Library's.
- Scanning the copy already held changes nothing, so a typed length stays.
- When nobody lists the ISBN, nothing is saved and the scanner says so.

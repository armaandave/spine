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

- The edition's cover shows to its reader everywhere, unless they picked a poster by hand.
- It goes when the edition does, and it's never anyone else's default, whoever picked it.

## BE-005: Scanning

- An ISBN comes from the barcode or the printed number, in either form, with its check digit.
- Hardcover answers first, then Open Library. Google Books isn't asked: it refuses requests
  without a key.
- The answer is the edition of this book, another book's edition (named, and usable anyway), or
  not found. Not found is only said when both answered.
- A found edition with no length asks for it and keeps the edition. A book nobody lists can be
  kept with its ISBN and a typed length.

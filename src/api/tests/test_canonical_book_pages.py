"""A book's canonical length replaces the stored one, and every place follows it."""

from decimal import Decimal
from unittest.mock import PropertyMock, patch

from django.core.cache import cache

from api.serializers.common import progress_for_media
from api.services import activity_rows
from api.services.item_metadata import (
    CURRENT_METADATA_VERSION,
    fill_book_pages,
    store_item_metadata,
)
from api.tests.test_activity_calc_books import BOOK, BookCalcBase, d
from app import book_tracking
from app.mixins import collect_external_rating_item_ids
from app.models import Book, BookSession, MediaTypes
from social.models import ProgressChange


def canonical(pages):
    """Return a provider's record of a book with a canonical length."""
    return {
        "title": "Dune",
        "max_progress": pages,
        "canonical_pages": pages,
        "details": {"number_of_pages": pages},
    }


class CanonicalLengthTests(BookCalcBase):
    """What a new length does to the book and to each reader's read."""

    def dune(self, pages=528):
        return self.book("dune", pages=pages)

    def reading(self, item, value, kind="pages"):
        """Read to a place on one day; return the open journey."""
        self.begin(item, d(2026, 3, 1))
        self.save(item, value, d(2026, 3, 2), kind=kind)
        return BookSession.objects.get(related_book__item=item)

    def progress(self, item):
        payload = progress_for_media(Book.objects.select_related("item").get(user=self.owner, item=item))
        return payload["value"], payload["max"], payload.get("percentage_exact")

    # The stored length

    def test_a_refresh_replaces_the_length_the_default_edition_gave(self):
        item = self.dune()
        store_item_metadata(item, canonical(704))
        item.refresh_from_db()
        self.assertEqual(item.total_pages, 704)
        self.assertEqual(item.metadata_version, CURRENT_METADATA_VERSION[MediaTypes.BOOK.value])

    def test_one_editions_length_never_replaces_it(self):
        item = self.dune(704)
        fill_book_pages(item, 528)
        store_item_metadata(item, {"title": "Dune", "max_progress": 528, "details": {"number_of_pages": 528}})
        item.refresh_from_db()
        self.assertEqual(item.total_pages, 704)

    def test_a_blank_still_fills(self):
        item = self.dune(None)
        fill_book_pages(item, 528)
        item.refresh_from_db()
        self.assertEqual(item.total_pages, 528)

    # A read under way

    def test_a_typed_page_stays_and_its_percent_follows(self):
        item = self.dune()
        self.reading(item, 264)
        self.assertEqual(self.progress(item), (264, 528, 50.0))
        store_item_metadata(item, canonical(704))
        self.assertEqual(self.progress(item), (264, 704, 37.5))
        self.assertEqual(Book.objects.get(item=item).progress, 264)

    def test_a_typed_percent_stays_and_its_page_follows(self):
        item = self.dune()
        self.reading(item, 50, kind="percentage")
        store_item_metadata(item, canonical(704))
        self.assertEqual(self.progress(item), (352, 704, 50.0))
        self.assertEqual(Book.objects.get(item=item).progress, 352)

    def test_a_page_past_the_new_end_keeps_its_percent(self):
        item = self.dune(896)
        self.reading(item, 800)
        store_item_metadata(item, canonical(704))
        self.assertEqual(self.progress(item), (629, 704, 89.29))
        self.assertFalse(book_tracking.completion_required(Book.objects.get(item=item)))

    def test_a_days_percent_and_pages_agree_after_the_length_changes(self):
        """The "+4% (28 p.)" beside "528 pages" that started this."""
        item = self.dune()
        self.reading(item, 50, kind="percentage")
        store_item_metadata(item, canonical(704))
        self.save(item, 54, d(2026, 3, 3), kind="percentage")
        days = {row.day: (row.told, row.amount) for row in self.calc().rows if row.told}
        self.assertEqual(days, {d(2026, 3, 2): (50, 352), d(2026, 3, 3): (4, 28)})
        self.assertEqual(28, round(Decimal(704) * 4 / 100))

    def test_a_new_length_is_never_activity(self):
        item = self.dune()
        self.reading(item, 264)
        book_id = Book.objects.get(item=item).pk
        history = Book.history.filter(id=book_id).count()
        store_item_metadata(item, canonical(704))
        self.assertEqual(ProgressChange.objects.filter(item=item).count(), 2)
        self.assertEqual(Book.history.filter(id=book_id).count(), history)
        self.assertEqual(self.rows()[0], "2026-03-02 read 264")

    def test_a_stopped_read_opens_again_at_its_place_in_the_new_length(self):
        item = self.dune()
        self.reading(item, 50, kind="percentage")
        self.do(book_tracking.drop, item, d(2026, 3, 3))
        store_item_metadata(item, canonical(704))
        self.begin(item, d(2026, 3, 4))
        self.assertEqual(self.progress(item), (352, 704, 50.0))

    # A finished one

    def test_a_logged_read_keeps_the_length_it_was_logged_with(self):
        """STAT-201."""
        item = self.dune()
        self.reading(item, 264)
        self.finish(item, d(2026, 3, 3))
        self.assert_numbers(0, 528, 528)
        store_item_metadata(item, canonical(704))
        self.assert_numbers(0, 528, 528)
        self.assertEqual(self.progress(item), (528, 528, 100.0))
        # The website reads the row's own number against the book's length.
        self.assertEqual(Book.objects.get(item=item).progress, 704)

    def test_a_marked_read_counts_the_new_length(self):
        item = self.dune()
        self.do(book_tracking.mark_read, item, d(2026, 3, 3))
        store_item_metadata(item, canonical(704))
        self.assertEqual(self.progress(item), (704, 704, None))
        self.assertEqual(self.number(pile=True), 704)

    # A copy of their own

    def test_a_reader_with_a_length_of_their_own_keeps_their_place(self):
        """Book.total_pages is where a reader's own copy wins over the book's length."""
        item = self.dune()
        # A place whose percent ends in a half: 140 of 896 is 15.625%, which SQLite
        # saves as 15.62 and Postgres as 15.63.
        with patch.object(Book, "total_pages", new_callable=PropertyMock, return_value=896):
            session = self.reading(item, 140)
            for stored, length in (("15.62", 704), ("15.63", 705)):
                with self.subTest(stored=stored):
                    BookSession.objects.filter(pk=session.pk).update(percentage_read=Decimal(stored))
                    store_item_metadata(item, canonical(length))
                    self.assertEqual(self.progress(item), (140, 896, float(stored)))
        item.refresh_from_db()
        self.assertEqual(item.total_pages, 705)


class BookPageLengthTests(BookCalcBase):
    """The length a book's page shows."""

    def test_the_page_says_the_length_its_percents_are_out_of(self):
        """A page cached before the length changed still has the old one."""
        cache.clear()
        self.addCleanup(cache.clear)
        item = self.book("312460", pages=704)
        stale = {
            "media_id": item.media_id,
            "source": item.source,
            "media_type": BOOK,
            "title": "Dune",
            "image": "",
            "max_progress": 528,
            "details": {"number_of_pages": 528},
            "related": {},
        }
        with (
            patch("app.providers.services.get_media_metadata", return_value=stale),
            collect_external_rating_item_ids(),
        ):
            response = self.get_page(item)
        self.assertEqual(response["details"]["number_of_pages"], 704)

    def get_page(self, item):
        from api.services import media

        return media.media_detail(source=item.source, media_type=BOOK, media_id=item.media_id, user=self.owner)


class SavedPercentTests(BookCalcBase):
    """A save typed in percent keeps the percent, and its page follows the length."""

    def test_a_save_reads_as_it_was_written_while_the_length_is_the_same(self):
        saved = {"kind": "pages", "value": 28, "max": 704, "percentage_exact": 3.99}
        self.assertEqual(activity_rows._pages_of(saved, 704), 28)
        self.assertEqual(activity_rows._pages_of(saved, 528), 21)
        self.assertEqual(activity_rows._pages_of(saved, None), 28)

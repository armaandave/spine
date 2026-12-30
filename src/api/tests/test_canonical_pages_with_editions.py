"""A reader's own edition or page count wins for them when the book's length changes."""

from api.serializers.common import progress_for_media
from api.services.item_metadata import store_item_metadata
from api.tests.test_activity_calc_books import BookCalcBase, d
from api.tests.test_canonical_book_pages import canonical
from app import book_tracking
from app.models import Book, BookEditionPreference


class OwnCopyTests(BookCalcBase):
    """One reader holds a copy of their own; the other reads the book's."""

    def test_the_books_new_length_reaches_only_readers_without_a_copy(self):
        for name, copy, own in (
            ("edition", {"source": "hardcover", "edition_id": "1", "edition_pages": 896}, 896),
            ("typed", {"custom_pages": 281}, 281),
            ("both", {"edition_pages": 896, "custom_pages": 281}, 281),
            # The same length as the book's old one is still theirs.
            ("same", {"custom_pages": 528}, 528),
        ):
            for kind, value in (("pages", 140), ("percentage", 50), ("read", None)):
                with self.subTest(name=name, kind=kind):
                    item = self.book(f"{name}-{kind}", pages=528)
                    BookEditionPreference.objects.create(user=self.owner, item=item, **copy)
                    for user in (self.owner, self.follower):
                        with self.on(d(2026, 3, 1)):
                            if value is None:
                                book_tracking.complete(user, item, completion_date=d(2026, 3, 1))
                            else:
                                book_tracking.start(user, item)
                                book_tracking.update_progress(user, item, progress_type=kind, value=value)
                    before = self.state(self.owner, item)
                    self.assertEqual(before[0]["max"], own)
                    store_item_metadata(item, canonical(704))
                    self.assertEqual(self.state(self.owner, item), before)
                    self.assertEqual(self.state(self.follower, item)[0]["max"], 528 if value is None else 704)
                    self.assertEqual(BookEditionPreference.objects.get(item=item).total_pages, own)

    def state(self, user, item):
        book = Book.objects.select_related("item").get(user=user, item=item)
        return progress_for_media(book), book.progress

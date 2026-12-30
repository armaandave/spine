"""The length a book gets from the editions its readers hold (app.canonical_pages).

The numbers are Hardcover's own, read 2026-12-29.
"""

from unittest.mock import patch

from django.core.cache import cache
from django.test import SimpleTestCase

from app.canonical_pages import canonical_pages
from app.providers import hardcover


def edition(readers, pages, *, language="English", **fields):
    """Return an edition as Hardcover sends it: a print one in English unless told."""
    return {
        "title": fields.get("title", ""),
        "pages": pages,
        "users_count": readers,
        "edition_format": fields.get("edition_format", "Paperback"),
        "isbn_13": fields.get("isbn_13"),
        "reading_format": {"format": fields.get("reading_format", "Read")},
        "language": {"language": language} if language else None,
    }


# Its default cover edition is the 528-page hardcover.
DUNE = [
    edition(6218, 896, edition_format="Mass Market Paperback"),
    edition(4937, 688, edition_format=None),
    edition(4357, 704),
    edition(987, 565, edition_format="Leather Bound"),
    edition(827, 604),
    edition(307, 890, reading_format="Ebook", edition_format="Kindle"),
    edition(307, 577),
    edition(305, 784, language="Spanish; Castilian"),
    edition(253, 660, reading_format="Ebook", edition_format=None),
    edition(233, 704),
    edition(80, 528, edition_format="Hardcover"),
]
# Its default cover edition is the 368-page UK ebook.
TAIPEI_STORY = [
    edition(222, 288, edition_format="Hardcover"),
    edition(135, 288, reading_format="Ebook"),
    edition(120, 288, reading_format="Ebook"),
    edition(87, 368, reading_format="Ebook"),
    edition(2, 417, language="Spanish; Castilian"),
    edition(0, 304),
]


class CanonicalPagesTests(SimpleTestCase):
    def test_a_rare_default_edition_loses_to_the_ones_people_read(self):
        self.assertEqual(canonical_pages(DUNE), 704)
        self.assertEqual(canonical_pages(TAIPEI_STORY), 288)

    def test_a_popular_edition_counts_however_long_it_is(self):
        """A plain median of Dune's editions leaves its most read one out."""
        without = [row for row in DUNE if row["pages"] != 896]
        self.assertEqual(canonical_pages(without), 688)

    def test_junk_lengths_are_nobodys(self):
        junk = [edition(9000, 1), edition(9000, 99_998), edition(9000, None), edition(9000, 0)]
        self.assertEqual(canonical_pages([*TAIPEI_STORY, *junk]), 288)
        self.assertIsNone(canonical_pages(junk))

    def test_rare_editions_far_from_the_typical_length_are_left_out(self):
        near = [edition(1000, 300), edition(990, 320)]
        pamphlets = [edition(9, pages) for pages in (20, 25, 30, 35, 40)]
        self.assertEqual(canonical_pages(near), 300)
        # Counted, their 45 readers of thicker copies would move the middle to 320.
        thick = [edition(9, pages) for pages in (900, 910, 920, 930, 940)]
        self.assertEqual(canonical_pages([*near, *thick]), 300)
        self.assertEqual(canonical_pages([*near, *pamphlets]), 300)

    def test_audiobooks_and_box_sets_are_another_thing(self):
        others = [
            edition(900, 12, reading_format="Listened"),
            edition(900, 1019, edition_format="MP3 CD"),
            edition(900, 1866, title="The Lord of the Rings Boxed Set"),
            edition(900, 1400, title="Taipei Story, Vol. 3"),
        ]
        self.assertEqual(canonical_pages([*TAIPEI_STORY, *others]), 288)

    def test_a_book_that_is_itself_a_volume_keeps_its_editions(self):
        rows = [edition(40, 210, title="Overlord, Vol. 3")]
        self.assertEqual(canonical_pages(rows, title="Overlord, Vol. 3"), 210)

    def test_a_translation_decides_only_when_there_is_no_english_edition(self):
        polish = edition(500, 420, language="Polish")
        self.assertEqual(canonical_pages([polish, edition(10, 300)]), 300)
        self.assertEqual(canonical_pages([polish]), 420)
        # With no language, the ISBN says: 978-83 is Poland's.
        unnamed = edition(500, 420, language=None, isbn_13="9788308000000")
        self.assertEqual(canonical_pages([unnamed, edition(10, 300)]), 300)

    def test_a_book_nobody_holds_yet_gets_its_middle_edition(self):
        self.assertEqual(canonical_pages([edition(0, 304), edition(None, 288), edition(0, 336)]), 304)

    def test_no_editions_say_nothing(self):
        self.assertIsNone(canonical_pages(None))
        self.assertIsNone(canonical_pages([]))


class HardcoverPagesTests(SimpleTestCase):
    """Every way a length comes from Hardcover gives the canonical one."""

    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)

    def answer(self, data):
        patcher = patch("app.providers.hardcover.services.api_request", return_value={"data": data})
        self.addCleanup(patcher.stop)
        return patcher.start()

    def row(self, **fields):
        return {"id": 312460, "title": "Dune", "slug": "dune", "pages": 528, "editions": DUNE, **fields}

    def test_a_books_page(self):
        self.answer({"books_by_pk": self.row()})
        book = hardcover.book(312460)
        self.assertEqual(
            (book["max_progress"], book["canonical_pages"], book["details"]["number_of_pages"]),
            (704, 704, 704),
        )

    def test_with_no_editions_it_is_hardcovers_own_and_not_canonical(self):
        self.answer({"books_by_pk": self.row(editions=[])})
        book = hardcover.book(312460)
        self.assertEqual((book["max_progress"], book["details"]["number_of_pages"]), (528, 528))
        self.assertIsNone(book["canonical_pages"])

    def test_the_metadata_fills_batch(self):
        self.answer({"books": [self.row()]})
        book = hardcover.book_metadata_batch([312460])["312460"]
        self.assertEqual(
            (book["max_progress"], book["canonical_pages"], book["details"]["number_of_pages"]),
            (704, 704, 704),
        )

    def test_an_isbn_gives_the_books_length_not_that_editions(self):
        self.answer({"editions": [{"pages": 528, "book": self.row()}]})
        self.assertEqual(hardcover.lookup_book_by_isbn("9780441005901")["total_pages"], 704)

    def test_browsing(self):
        self.answer({"books": [self.row()], "books_aggregate": {"aggregate": {"count": 1}}})
        self.assertEqual(hardcover.discover()["results"][0]["pages"], 704)

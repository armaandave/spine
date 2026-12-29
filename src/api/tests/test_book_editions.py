"""The copy of a book a reader holds (docs/book-editions-contract.md)."""

from decimal import Decimal
from unittest.mock import MagicMock, patch
from uuid import uuid4

import requests
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.db import connection
from django.test import SimpleTestCase, TestCase
from django.test.utils import CaptureQueriesContext
from django.utils import timezone
from rest_framework.test import APIClient

from api.serializers.common import progress_for_media
from api.services import activity_rows
from app import book_tracking
from app.curation import curated_image_url
from app.isbn import isbn_pair
from app.models import (
    BasicMedia,
    Book,
    BookEditionPreference,
    CustomPosterPreference,
    DiaryEntry,
    Item,
    MediaTypes,
    Sources,
    Status,
)
from app.providers import hardcover, services

BASE = "/api/v1/media/hardcover/book/427393/"
AIRPORT_ISBN = "9780593548448"


def hardcover_row(edition_id, **changes):
    """Return an edition as Hardcover's API sends it."""
    return {
        "id": edition_id,
        "title": "Dune Messiah",
        "edition_format": "Paperback",
        "pages": 304,
        "isbn_10": "1473655323",
        "isbn_13": "9781473655324",
        "release_date": "2017-07-13",
        "users_count": 98,
        "cached_image": f"https://assets.hardcover.app/edition/{edition_id}.jpeg",
        "publisher": {"name": "Hodder Paperbacks"},
        "language": {"language": "English"},
        "reading_format": {"format": "Read"},
        **changes,
    }


HOLDER = hardcover_row(1)
ACE = hardcover_row(
    2,
    edition_format="Mass Market Paperback",
    pages=331,
    isbn_10="0441172695",
    isbn_13="9780441172696",
    release_date="1987-06-01",
    users_count=607,
    publisher={"name": "Ace"},
)
NO_LENGTH = hardcover_row(3, edition_format="", pages=None, users_count=2221, publisher={"name": "Penguin"})
BOOK = {
    "id": 427393,
    "canonical_id": None,
    "title": "Dune Messiah",
    "cached_image": "https://assets.hardcover.app/book.jpeg",
    "cached_contributors": "Frank Herbert",
}
METADATA = {
    "media_id": "427393",
    "media_type": "book",
    "source": "hardcover",
    "title": "Dune Messiah",
    "image": "https://assets.hardcover.app/book.jpeg",
    "max_progress": 304,
    "details": {
        "format": "Ebook",
        "number_of_pages": 304,
        "publish_date": "2008-02-05",
        "release_date": "2008-02-05",
        "original_release_date": "1969-07-01",
        "publishers": ["Penguin"],
        "isbn": ["9781101157879"],
    },
}


def http_error(status_code):
    """Return what a provider's failed request raises."""
    response = MagicMock(status_code=status_code, text="", headers={})
    response.json.return_value = {}
    return requests.HTTPError(response=response)


class Providers:
    """Answers for Hardcover and Open Library, by what a request asks."""

    def __init__(self):
        """Start with one book's editions and nothing by ISBN."""
        self.editions = [NO_LENGTH, ACE, HOLDER]
        self.by_isbn = {}
        self.open_library = {}
        self.asked = []

    def __call__(self, provider, _method, url, params=None, **_kwargs):
        self.asked.append(provider)
        if provider == "openlibrary":
            isbn = url.rsplit("/", 1)[1].removesuffix(".json")
            if isbn not in self.open_library:
                raise http_error(404)
            return self.open_library[isbn]
        if isinstance(self.by_isbn, Exception):
            raise self.by_isbn
        variables = params["variables"]
        if "isbns" in variables:
            found = [self.by_isbn[isbn] for isbn in variables["isbns"] if isbn in self.by_isbn]
            return {"data": {"editions": found[:1]}}
        if "id" in variables:
            return {"data": {"editions": [row for row in self.editions if row["id"] == variables["id"]]}}
        return {"data": {"editions": self.editions}}


class EditionTestCase(TestCase):
    """Two readers of one book, with the providers faked at the request."""

    def setUp(self):
        cache.clear()
        users = get_user_model().objects
        self.user = users.create_user(username="reader", password="strong-password-123")
        self.other = users.create_user(username="other", password="strong-password-123")
        self.item = Item.objects.create(
            source=Sources.HARDCOVER.value,
            media_type=MediaTypes.BOOK.value,
            media_id="427393",
            title="Dune Messiah",
            image="https://assets.hardcover.app/book.jpeg",
            total_pages=304,
        )
        self.client = APIClient()
        self.client.force_authenticate(self.user)
        self.providers = Providers()
        self.enterContext(patch("app.providers.services.api_request", self.providers))
        self.enterContext(patch("api.services.book_editions.get_poster_accent_from_url", return_value="#884422"))

    def put(self, expected=200, **data):
        response = self.client.put(f"{BASE}edition/", data, format="json")
        self.assertEqual(response.status_code, expected, response.data)
        return response.data

    def pick(self, edition_id, **data):
        return self.put(edition={"source": "hardcover", "id": str(edition_id)}, **data)

    def read_to(self, value, user=None, kind="pages"):
        return book_tracking.update_progress(user or self.user, self.item, progress_type=kind, value=value)

    def finish(self, user=None):
        return book_tracking.complete(
            user or self.user,
            self.item,
            completion_date=timezone.localdate(),
            mutation_id=uuid4(),
        )

    def progress(self, user=None):
        return progress_for_media(Book.objects.get(user=user or self.user, item=self.item))

    def pages_counted(self, user=None):
        calc = activity_rows.rows_for([user or self.user], user or self.user, types=["book"], piles=True)
        return sum(row.amount for row in calc.rows) + sum(pile.amount for pile in calc.piles)


class OwnLengthTests(EditionTestCase):
    """BE-001: a length is one reader's."""

    def test_a_length_is_one_readers_and_the_shared_book_never_changes(self):
        self.read_to(100)
        self.read_to(100, user=self.other)
        before = Item.objects.filter(pk=self.item.pk).values().get()

        self.put(custom_pages=281)

        self.assertEqual(self.progress()["max"], 281)
        self.assertEqual(self.progress(self.other)["max"], 304)
        self.assertEqual(Item.objects.filter(pk=self.item.pk).values().get(), before)

    def test_a_typed_length_wins_over_the_editions_and_a_new_edition_drops_it(self):
        self.assertEqual(self.pick(2, custom_pages=281)["total_pages"], 281)
        self.assertEqual(self.pick(2)["total_pages"], 331)

    def test_an_edition_with_no_length_leaves_the_books_own(self):
        picked = self.pick(3)

        self.assertIsNone(picked["edition_pages"])
        self.assertEqual(picked["total_pages"], 304)

    def test_clearing_goes_back_to_the_books_length(self):
        self.pick(2)

        response = self.client.delete(f"{BASE}edition/")

        self.assertTrue(response.data["is_default"])
        self.assertEqual(response.data["total_pages"], 304)
        self.assertFalse(BookEditionPreference.objects.exists())

    def test_lengths_that_are_no_length_are_refused(self):
        for pages in (0, -3, "281.5", "many", 100_000, True):
            with self.subTest(pages=pages):
                self.put(expected=400, custom_pages=pages)
        self.put(expected=400)

    def test_only_a_real_edition_is_saved_and_only_on_a_book(self):
        self.put(expected=400, edition={"source": "hardcover", "id": "999"})
        self.put(expected=400, edition={"source": "tmdb", "id": "1"})
        self.put(expected=400, edition={"source": "openlibrary", "id": "../search"})
        response = self.client.put("/api/v1/media/tmdb/movie/129/edition/", {"custom_pages": 9}, format="json")
        self.assertEqual(response.status_code, 404)

    def test_a_shelf_of_books_reads_every_length_in_one_query(self):
        for number in range(3):
            item = Item.objects.create(
                source=Sources.MANUAL.value,
                media_type=MediaTypes.BOOK.value,
                media_id=f"shelf-{number}",
                title=f"Book {number}",
                image="https://example.com/book.jpg",
                total_pages=100,
            )
            Book.objects.create(user=self.user, item=item, status=Status.PLANNING.value)
            BookEditionPreference.objects.create(user=self.user, item=item, custom_pages=200 + number)
        shelf = list(Book.objects.filter(user=self.user).select_related("item").order_by("id"))

        with CaptureQueriesContext(connection) as queries:
            BasicMedia.objects.annotate_max_progress(shelf, MediaTypes.BOOK.value)
            lengths = [book.total_pages for book in shelf]

        self.assertEqual(lengths, [200, 201, 202])
        self.assertEqual(len(queries), 1)


class ReadingTests(EditionTestCase):
    """BE-003: the read under way moves onto the copy held."""

    def test_a_page_typed_stays_that_page_of_the_new_copy(self):
        self.read_to(100)

        self.put(custom_pages=281)

        progress = self.progress()
        self.assertEqual((progress["value"], progress["max"]), (100, 281))
        self.assertAlmostEqual(progress["percentage_exact"], 35.59, places=2)

    def test_a_percent_typed_stays_that_percent(self):
        self.read_to(50, kind="percentage")

        self.put(custom_pages=200)

        progress = self.progress()
        self.assertEqual((progress["value"], progress["max"], progress["percentage_exact"]), (100, 200, 50))

    def test_a_page_past_the_new_copys_end_keeps_its_percent(self):
        self.read_to(290)

        self.put(custom_pages=281)

        progress = self.progress()
        self.assertEqual((progress["value"], progress["max"]), (268, 281))
        self.assertFalse(book_tracking.completion_required(Book.objects.get(user=self.user)))

    def test_the_next_saves_are_held_to_the_new_length_and_the_last_page_finishes(self):
        self.put(custom_pages=281)
        with self.assertRaisesMessage(Exception, "Page progress cannot exceed the book's total pages."):
            self.read_to(290)

        book = self.read_to(281)

        self.assertTrue(book_tracking.completion_required(book))
        _book, entry = self.finish()
        self.assertEqual((entry.progress_snapshot["value"], entry.progress_snapshot["max"]), (281, 281))
        self.assertEqual(self.pages_counted(), 281)

    def test_a_new_copy_is_not_reading(self):
        self.read_to(100)
        self.put(custom_pages=281)
        self.assertEqual(self.pages_counted(), 100)

    def test_a_stopped_read_keeps_its_page_and_a_pick_up_opens_inside_the_new_copy(self):
        self.read_to(290)
        book_tracking.drop(self.user, self.item)

        self.put(custom_pages=281)

        self.assertEqual((self.progress()["value"], self.progress()["max"]), (290, 290))
        book_tracking.start(self.user, self.item)
        self.assertEqual((self.progress()["value"], self.progress()["max"]), (268, 281))

    def test_a_mark_counts_the_copy_held(self):
        book_tracking.mark_read(self.user, self.item)
        book_tracking.mark_read(self.other, self.item)

        self.put(custom_pages=281)

        self.assertEqual(self.pages_counted(), 281)
        self.assertEqual(self.pages_counted(self.other), 304)


class PastReadTests(EditionTestCase):
    """BE-003, STAT-201: logged reads keep their length."""

    def test_a_logged_read_keeps_the_length_it_was_read_in(self):
        _book, entry = self.finish()
        DiaryEntry.objects.filter(pk=entry.pk).update(rating=Decimal(9), review="Better than the first.")
        logged = DiaryEntry.objects.filter(pk=entry.pk).values().get()

        self.pick(2, custom_pages=281)

        self.assertEqual(DiaryEntry.objects.filter(pk=entry.pk).values().get(), logged)
        self.assertEqual(logged["progress_snapshot"]["max"], 304)
        self.assertEqual((self.progress()["value"], self.progress()["max"]), (304, 304))
        self.assertEqual(self.pages_counted(), 304)

    def test_a_reread_is_in_the_new_length_beside_the_old_one(self):
        self.finish()
        self.put(custom_pages=281)

        book_tracking.start(self.user, self.item)
        self.finish()

        lengths = DiaryEntry.objects.order_by("id").values_list("progress_snapshot__max", flat=True)
        self.assertEqual(list(lengths), [304, 281])
        self.assertEqual(self.pages_counted(), 304 + 281)


class CoverTests(EditionTestCase):
    """BE-004: the held edition's cover."""

    cover = "https://assets.hardcover.app/edition/2.jpeg"
    own_pick = "https://example.com/my-pick.jpg"

    def poster(self):
        return CustomPosterPreference.objects.filter(user=self.user, item=self.item).first()

    def test_an_edition_shows_its_cover_until_its_cleared(self):
        self.pick(2)
        self.assertEqual(self.poster().custom_image_url, self.cover)

        self.client.delete(f"{BASE}edition/")
        self.assertIsNone(self.poster())

    def test_a_poster_picked_by_hand_wins_before_and_after(self):
        CustomPosterPreference.objects.create(user=self.user, item=self.item, custom_image_url=self.own_pick)

        self.pick(2)
        self.assertEqual(self.poster().custom_image_url, self.own_pick)

        self.client.delete(f"{BASE}edition/")
        self.assertEqual(self.poster().custom_image_url, self.own_pick)

    def test_picking_a_poster_over_an_editions_cover_keeps_it(self):
        self.pick(2)
        with patch("api.services.media.get_poster_accent_from_url", return_value="#112233"):
            self.client.put(f"{BASE}poster/", {"poster_url": self.own_pick}, format="json")

        self.pick(1)

        self.assertEqual(self.poster().custom_image_url, self.own_pick)

    def test_an_admins_copy_is_nobody_elses_cover(self):
        self.user.is_staff = True
        self.user.save()

        self.pick(2)

        self.item.refresh_from_db()
        self.assertEqual(self.item.image, "https://assets.hardcover.app/book.jpeg")
        self.assertIsNone(curated_image_url(CustomPosterPreference, self.item))


class EditionListTests(EditionTestCase):
    """BE-002: the editions to pick from."""

    def test_most_read_first_with_no_length_last_and_repeats_and_audio_out(self):
        self.providers.editions = [
            NO_LENGTH,
            ACE,
            HOLDER,
            hardcover_row(4, users_count=3),
            hardcover_row(5, edition_format="Audiobook", pages=None, reading_format={"format": "Listened"}),
            hardcover_row(6, edition_format="", pages=None, publisher=None),
        ]
        self.pick(1)

        data = self.client.get(f"{BASE}editions/").data

        self.assertEqual([row["id"] for row in data["editions"]], ["2", "1", "3"])
        self.assertEqual([row["is_selected"] for row in data["editions"]], [False, True, False])
        self.assertEqual(data["current"]["total_pages"], 304)

    def test_a_scanned_edition_the_list_left_out_is_on_top(self):
        self.providers.editions = [ACE, hardcover_row(1), hardcover_row(4, users_count=3)]
        self.pick(4)

        rows = self.client.get(f"{BASE}editions/").data["editions"]

        self.assertEqual([(row["id"], row["is_selected"]) for row in rows], [("4", True), ("2", False), ("1", False)])


class ScanTests(EditionTestCase):
    """BE-005: a scanned ISBN."""

    def scan(self, isbn, expected=200):
        response = self.client.get(f"{BASE}editions/isbn/{isbn}/")
        self.assertEqual(response.status_code, expected, response.data)
        return response.data

    def test_hardcover_answers_first_from_either_form_of_isbn(self):
        self.providers.by_isbn = {"9780441172696": {**ACE, "book": BOOK}}

        found = self.scan("0-441-17269-5")

        self.assertEqual((found["status"], found["edition"]["id"], found["edition"]["pages"]), ("matched", "2", 331))
        self.assertEqual(self.providers.asked, ["hardcover"])

    def test_open_library_answers_when_hardcover_doesnt_know_it(self):
        self.providers.open_library = {
            AIRPORT_ISBN: {
                "key": "/books/OL123M",
                "title": "Dune Messiah (Movie Tie-In)",
                "number_of_pages": 281,
                "physical_format": "Paperback",
                "publishers": ["Ace"],
                "covers": [-1, 42],
            },
            "OL123M": {"key": "/books/OL123M", "title": "Dune Messiah", "number_of_pages": 281},
        }

        found = self.scan(AIRPORT_ISBN)

        self.assertEqual(self.providers.asked, ["hardcover", "openlibrary"])
        self.assertEqual(found["status"], "matched")
        self.assertEqual((found["edition"]["source"], found["edition"]["pages"]), ("openlibrary", 281))
        self.assertEqual(found["edition"]["image"], "https://covers.openlibrary.org/b/id/42-L.jpg")
        self.assertEqual(self.put(edition=found["edition"])["total_pages"], 281)

    def test_open_library_answers_when_hardcover_is_down(self):
        self.providers.by_isbn = http_error(500)
        self.providers.open_library = {AIRPORT_ISBN: {"key": "/books/OL123M", "title": "Dune Messiah"}}

        self.assertEqual(self.scan(AIRPORT_ISBN)["edition"]["id"], "OL123M")

    def test_not_found_is_only_said_when_both_answered(self):
        found = self.scan(AIRPORT_ISBN)
        self.assertEqual((found["status"], found["edition"]), ("not_found", None))

        self.providers.by_isbn = http_error(500)
        self.scan(AIRPORT_ISBN, expected=503)

    def test_a_book_nobody_lists_is_kept_with_its_isbn_and_typed_length(self):
        saved = self.put(isbn=AIRPORT_ISBN, custom_pages=281)
        self.assertEqual((saved["isbn_13"], saved["total_pages"], saved["id"]), (AIRPORT_ISBN, 281, None))

    def test_another_book_is_named(self):
        children = {**BOOK, "id": 5, "title": "Children of Dune"}
        self.providers.by_isbn = {"9780441172696": {**ACE, "title": "Children of Dune", "book": children}}

        found = self.scan("9780441172696")

        self.assertEqual(found["status"], "other_book")
        self.assertEqual((found["book"]["media_id"], found["book"]["title"]), ("5", "Children of Dune"))

    def test_a_title_that_only_starts_the_same_is_another_book(self):
        prequel = {**BOOK, "id": 6, "title": "Dune Messiah: The Graphic Novel"}
        self.providers.by_isbn = {"9780441172696": {**ACE, "title": prequel["title"], "book": prequel}}
        self.assertEqual(self.scan("9780441172696")["status"], "other_book")

    def test_hardcovers_second_record_of_a_book_is_still_that_book(self):
        self.providers.by_isbn = {"9780441172696": {**ACE, "title": "Dune 2", "book": {**BOOK, "id": 9, "canonical_id": 427393}}}
        self.assertEqual(self.scan("9780441172696")["status"], "matched")

    def test_a_barcode_that_is_no_book_is_refused(self):
        self.scan("5012345678900", expected=400)
        self.scan("9780441172697", expected=400)


class BookPageTests(EditionTestCase):
    """The book page shows the copy held."""

    def page(self, user=None):
        self.client.force_authenticate(user or self.user)
        with patch("api.services.media.provider_services.get_media_metadata", return_value=METADATA):
            response = self.client.get(BASE)
        self.assertEqual(response.status_code, 200)
        return response.data

    def test_the_page_shows_the_copy_held_and_keeps_the_books_own_year(self):
        before = self.page()
        self.assertTrue(before["book_edition"]["is_default"])
        self.assertEqual((before["book_edition"]["edition_format"], before["book_edition"]["total_pages"]), ("Ebook", 304))

        self.pick(2, custom_pages=281)
        page = self.page()

        self.assertEqual(page["book_edition"]["total_pages"], 281)
        self.assertEqual(page["custom_poster_url"], "https://assets.hardcover.app/edition/2.jpeg")
        self.assertEqual(
            {key: page["details"][key] for key in ("format", "number_of_pages", "publishers", "publish_date", "isbn")},
            {
                "format": "Mass Market Paperback",
                "number_of_pages": 281,
                "publishers": ["Ace"],
                "publish_date": "1987-06-01",
                "isbn": ["9780441172696", "0441172695"],
            },
        )
        for key in ("release_date", "original_release_date"):
            self.assertEqual(page["details"][key], before["details"][key])
        self.assertEqual(page["release_date"], before["release_date"])

        others = self.page(self.other)
        self.assertEqual(others["details"], before["details"])
        self.assertIsNone(others["custom_poster_url"])


class ProviderTests(TestCase):
    """The providers' own answers."""

    def test_hardcovers_refusal_is_an_error_and_never_an_empty_list(self):
        cache.clear()
        with (
            patch("app.providers.services.api_request", return_value={"errors": [{"message": "no"}]}),
            self.assertRaises(services.ProviderAPIError),
        ):
            hardcover.book_editions("1")


class IsbnPairTests(SimpleTestCase):
    """Both forms of an ISBN."""

    def test_both_forms_come_from_either(self):
        self.assertEqual(isbn_pair("978-0-441-17269-6"), ("9780441172696", "0441172695"))
        self.assertEqual(isbn_pair("0441172695"), ("9780441172696", "0441172695"))
        self.assertEqual(isbn_pair("979-10-90636-07-1"), ("9791090636071", ""))
        self.assertEqual(isbn_pair("5012345678900"), ("", ""))

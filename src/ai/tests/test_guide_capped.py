"""With Hardcover capped or down, a book for the plane is still found, unasked."""

from datetime import UTC, datetime, timedelta
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import TestCase, override_settings

from ai.guide import bulk, picks
from ai.tests.test_guide_bulk import LOCAL, limited
from app.models import Book, Item, Sources, Status
from app.providers import quota, services
from app.tests.tv_fixtures import patch_now
from lists.models import CustomList, CustomListItem

NAMES = ["Open Short One", "Open Short Two", "Open Short Three"]
THE_PLANE = {"kinds": ["book"], "max_minutes": 300, "occasion": "the plane", "said": "a short book for the plane"}


@override_settings(CACHES=LOCAL)
class HardcoverCappedTests(TestCase):
    """Hardcover says "try again in 4537 seconds": what is theirs and else holds."""

    def setUp(self):
        cache.clear()
        quota.clear()
        self.addCleanup(cache.clear)
        self.addCleanup(quota.clear)
        self.enterContext(patch_now(datetime(2026, 12, 3, 18, 0, tzinfo=UTC)))
        self.user = get_user_model().objects.create_user(username="plane-user", password="strong-password-123")
        self.enterContext(patch.object(bulk, "configured", return_value=True))
        self.enterContext(patch.object(bulk, "_reading", {}))
        # The charts' lists and the pages are not asked of anyone: Hardcover is out.
        self.enterContext(patch("ai.guide.discover.rows", return_value=[]))
        self.asked = self.enterContext(patch("app.providers.hardcover.graphql_request", side_effect=limited()))
        self.enterContext(patch("ai.guide.named.ask", return_value={"book": NAMES}))
        # Open Library has the names, and a page for each with its pages.
        self.open_library = self.enterContext(patch("app.providers.openlibrary.search", side_effect=self.search_open_library))
        self.enterContext(patch("app.providers.services.get_media_metadata", return_value={"details": {"release_date": "2021-05-01", "number_of_pages": 120}}))

    @staticmethod
    def search_open_library(name, _page, **_options):
        """Return what Open Library gives for a book's name."""
        book = {"media_id": f"OL-{name}", "source": "openlibrary", "media_type": "book", "title": name, "image": "https://example.com/c.jpg"}
        return {"results": [{**book, "title": "Another Book"}, book]}

    def planned(self, title, pages):
        """Put a book with known pages on their planning."""
        item = Item.objects.create(
            source=Sources.HARDCOVER.value,
            media_type="book",
            media_id=str(900 + pages),
            title=title,
            image="https://example.com/cover.jpg",
            release_year=2022,
            total_pages=pages,
        )
        Book.objects.create(user=self.user, item=item, status=Status.PLANNING.value)
        return item

    def stored(self, title, pages, year):
        """Put a book with known pages in the database, on nobody's planning."""
        return Item.objects.create(
            source=Sources.HARDCOVER.value,
            media_type="book",
            media_id=str(5000 + pages + year),
            title=title,
            image="https://example.com/cover.jpg",
            release_year=year,
            total_pages=pages,
        )

    def cap(self):
        """Have Hardcover's cap known: it said to try again in 4537 seconds."""
        until = datetime.now(UTC) + timedelta(seconds=4537)
        services.redis_db.set(quota._key("blocked", "hardcover"), until.timestamp(), ex=4538)

    def hold(self):
        """Return the titles held for "a short book for the plane", in order."""
        return [pick.item.title for pick in picks.choose(self.user, None, **THE_PLANE)]

    def test_a_short_book_for_the_plane_still_holds_what_open_library_has_and_their_planning(self):
        self.planned("Slim Planned", 180)
        self.planned("Too Long Planned", 900)

        held = self.hold()

        # Named for the plane first, then their own planning; the long one is out.
        self.assertEqual(held, [*NAMES, "Slim Planned"])
        self.assertEqual(self.asked.call_count, 1, "Hardcover was asked once, said 429, and was left alone")
        self.assertEqual(self.open_library.call_count, len(NAMES))

    def test_with_the_cap_already_known_hardcover_is_not_asked_at_all(self):
        self.planned("Slim Planned", 180)
        self.cap()

        held = self.hold()

        self.assertEqual(held, [*NAMES, "Slim Planned"])
        self.asked.assert_not_called()

    def test_a_book_with_known_pages_in_the_database_is_held_with_nothing_asked_of_anyone(self):
        self.enterContext(patch("ai.guide.named.ask", return_value={}))
        for number, pages in enumerate((120, 140, 160, 800), 1):
            self.planned(f"Planned {number}", pages)

        held = self.hold()

        self.assertEqual(sorted(held), ["Planned 1", "Planned 2", "Planned 3"])
        self.asked.assert_not_called()

    def test_with_nothing_named_or_planned_the_newest_short_books_the_database_holds_are_held(self):
        self.enterContext(patch("ai.guide.named.ask", return_value={}))
        self.stored("Newest Slim", 96, 2026)
        self.stored("Last Year Slim", 180, 2025)
        self.stored("Four Years Slim", 120, 2022)
        self.stored("Doorstopper", 800, 2026)
        self.cap()

        held = self.hold()

        self.assertEqual(held, ["Newest Slim", "Last Year Slim", "Four Years Slim"])
        self.asked.assert_not_called()

    def test_a_stored_book_on_a_list_comes_before_one_of_this_year_that_is_on_none(self):
        self.enterContext(patch("ai.guide.named.ask", return_value={}))
        self.stored("Nobody Heard Of", 96, 2026)
        known = self.stored("On A List", 180, 2022)
        CustomListItem.objects.create(custom_list=CustomList.objects.create(owner=self.user, name="Short ones"), item=known, position=1)
        self.cap()

        self.assertEqual(self.hold()[0], "On A List")

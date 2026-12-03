"""A suggestion asks Hardcover and IGDB once for all its titles, never for each."""

import threading
from datetime import date
from time import monotonic
from types import SimpleNamespace
from unittest.mock import patch

import requests
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import TestCase, override_settings

from ai.guide import bulk, discover, picks
from app.models import Item
from app.providers import services

LOCAL = {"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache", "LOCATION": "guide-bulk-tests"}}


def limited(provider="hardcover"):
    """Return the error a provider's 429 makes."""
    response = SimpleNamespace(status_code=429, text="Too Many Requests", headers={})
    return services.ProviderAPIError(provider, requests.exceptions.HTTPError(response=response))


def book(media_id, pages=200, **fields):
    """Return a Hardcover book as the one query by id gives it."""
    return {"id": media_id, "title": f"Book {media_id}", "pages": pages, "release_year": 2020, "release_date": "2020-05-01", "users_count": 10, "cached_image": "https://example.com/c.jpg", "cached_featured_series": None, **fields}


def item_of(source, kind, media_id):
    """Return a title as the guide holds it, without storing it."""
    return Item(source=source, media_type=kind, media_id=str(media_id), title=f"{kind} {media_id}", image="x")


@override_settings(CACHES=LOCAL)
class BulkTestCase(TestCase):
    """Providers have their keys here, are never really asked; the cache is clean."""

    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)
        self.enterContext(patch.object(bulk, "configured", return_value=True))
        self.enterContext(patch.object(bulk, "_reading", {}))

    def wait(self, *items):
        """Wait for the reads started for these titles to end."""
        for item in items:
            future = bulk._reading.get((item.source, str(item.media_id)))
            if future is not None:
                future.result(timeout=5)


class OneRequestTests(BulkTestCase):
    """Every title looked at is read by one request of its provider."""

    def test_the_pages_of_many_books_come_in_one_hardcover_query_by_id(self):
        books = [item_of("hardcover", "book", number) for number in range(1, 9)]
        rows = [book(number, pages=100 * number) for number in range(1, 9)]
        with patch("app.providers.hardcover.graphql_request", return_value={"data": {"books": rows}}) as asked:
            bulk.prime(books)
            self.wait(*books)

        asked.assert_called_once()
        self.assertEqual(sorted(asked.call_args.args[1]["ids"]), list(range(1, 9)))
        self.assertEqual([bulk.page(item)["details"]["number_of_pages"] for item in books], [100 * number for number in range(1, 9)])

    def test_the_time_to_beat_of_many_games_comes_in_one_igdb_query_by_id(self):
        games = [item_of("igdb", "game", number) for number in range(1, 7)]
        beats = [{"game_id": number, "normally": number * 3600} for number in range(1, 6)]
        with patch("app.providers.igdb._api_headers", return_value={}), patch("app.providers.igdb._post_igdb", return_value=beats) as asked:
            bulk.prime(games)
            self.wait(*games)

        asked.assert_called_once()
        self.assertIn("where game_id = (1,2,3,4,5,6)", asked.call_args.args[1])
        self.assertEqual(bulk.page(games[2])["time_to_beat"], {"normally": 3 * 3600})
        self.assertIsNone(bulk.page(games[5])["time_to_beat"])

    def test_what_was_read_is_kept_and_never_asked_for_again(self):
        books = [item_of("hardcover", "book", number) for number in (1, 2)]
        with patch("app.providers.hardcover.graphql_request", return_value={"data": {"books": [book(1)]}}) as asked:
            bulk.prime(books)
            self.wait(*books)
            bulk.prime(books)
            self.wait(*books)

        asked.assert_called_once()
        self.assertIsNotNone(bulk.page(books[0]))
        # The one the provider has nothing of is remembered too.
        self.assertIsNone(bulk.page(books[1]))

    def test_the_names_the_model_gives_are_found_by_one_query_with_the_ids_asked_for(self):
        rows = [book(5, title="Short One", pages=120, users_count=5), book(6, title="Short One", pages=900, users_count=50), book(7, title="Other Name")]
        with patch("app.providers.hardcover.graphql_request", return_value={"data": {"books": rows}}) as asked:
            found = bulk.find("book", ["Short One", "Not Here"])

        asked.assert_called_once()
        self.assertEqual(asked.call_args.args[1]["titles"], ["Short One", "Not Here"])
        # Of two books of one name, the better known; a name nothing has is dropped.
        self.assertEqual([page["media_id"] for page in found], ["6"])

    def test_the_games_the_model_names_are_found_by_one_query_and_their_times_come_with_the_rest(self):
        found = [{"id": 90, "name": "Short Gem", "first_release_date": 1710000000, "cover": {"image_id": "x"}}]
        with (
            patch("app.providers.igdb._api_headers", return_value={}),
            patch("app.providers.igdb.get_image_url", return_value="https://example.com/c.jpg"),
            patch("app.providers.igdb._post_igdb", side_effect=[found, [{"game_id": 90, "normally": 4 * 3600}]]) as asked,
        ):
            named = bulk.find("game", ["Short Gem"])
            bulk.prime([item_of("igdb", "game", 90)])
            self.wait(item_of("igdb", "game", 90))

        self.assertEqual(asked.call_count, 2)
        self.assertEqual([page["title"] for page in named], ["Short Gem"])
        self.assertIsNone(named[0]["time_to_beat"])
        self.assertEqual(bulk.page(item_of("igdb", "game", 90))["time_to_beat"], {"normally": 4 * 3600})


class CapTests(BulkTestCase):
    """A suggestion makes few requests of a provider; one that says no is left alone."""

    def test_a_suggestion_asks_a_provider_twice_at_most(self):
        with patch("app.providers.hardcover.graphql_request", return_value={"data": {"books": []}}) as asked, bulk.suggestion():
            for number in (1, 2, 3, 4):
                bulk.prime([item_of("hardcover", "book", number)])
                self.wait(item_of("hardcover", "book", number))

        self.assertEqual(asked.call_count, bulk.MOST)

    def test_a_429_is_not_retried_and_the_provider_is_left_alone_for_a_while(self):
        seen = []

        def refuse(*_args, **options):
            seen.append((services._patience.get(), options))
            raise limited()

        books = [item_of("hardcover", "book", number) for number in (1, 2)]
        with patch("app.providers.hardcover.graphql_request", side_effect=refuse) as asked:
            bulk.prime(books[:1])
            self.wait(books[0])
            bulk.prime(books[1:])
            self.wait(books[1])

        # One request in all, in a block that waits out no rate limit; none after.
        self.assertEqual(asked.call_count, 1)
        self.assertEqual(seen, [(bulk.PATIENCE, {"retry_rate_limits": False})])
        self.assertTrue(bulk.cooling("hardcover"))

    def test_a_provider_that_was_not_given_its_keys_is_not_asked(self):
        with patch.object(bulk, "configured", return_value=False), patch("app.providers.hardcover.graphql_request") as asked:
            bulk.prime([item_of("hardcover", "book", 1)])

        asked.assert_not_called()

    def test_a_page_is_never_read_on_its_own(self):
        with patch("app.providers.hardcover.graphql_request") as asked:
            self.assertIsNone(bulk.page(item_of("hardcover", "book", 1), wait=0.1))

        asked.assert_not_called()


class BudgetTests(BulkTestCase):
    """A slow provider holds a suggestion no longer than its budget."""

    def test_a_page_that_is_late_is_waited_for_no_longer_than_asked(self):
        release = threading.Event()
        self.addCleanup(release.set)
        slow = item_of("hardcover", "book", 1)
        with patch("app.providers.hardcover.graphql_request", side_effect=lambda *_a, **_o: release.wait(5) and {"data": {"books": []}}):
            bulk.prime([slow])
            begun = monotonic()
            page = bulk.page(slow, wait=0.05)
            elapsed = monotonic() - begun
            release.set()
            self.wait(slow)

        self.assertIsNone(page)
        self.assertLess(elapsed, 1.0)

    def test_lengths_are_not_waited_for_past_the_suggestions_budget(self):
        release = threading.Event()
        self.addCleanup(release.set)
        user = get_user_model().objects.create_user(username="budget", password="strong-password-123")
        slow = Item.objects.create(source="hardcover", media_type="book", media_id="1", title="Slow Book", image="x", release_year=2025)
        with patch("app.providers.hardcover.graphql_request", side_effect=lambda *_a, **_o: release.wait(5) and {"data": {"books": []}}):
            chooser = picks.Chooser(user, None, kinds=["book"], max_minutes=300)
            chooser.lengths_by = monotonic() + 0.1
            begun = monotonic()
            kept = chooser.within({picks.WORLD: [picks.Pick(slow, picks.WORLD)]})
            elapsed = monotonic() - begun
            release.set()

        # No length by the time there was: not offered blind, and no more is waited.
        self.assertEqual(kept[picks.WORLD], [])
        self.assertLess(elapsed, 1.0)


class QuietTests(BulkTestCase):
    """Showing a title queues no job and makes no request of its own."""

    def test_storing_the_titles_offered_queues_no_ratings_job_and_keeps_a_books_pages(self):
        row = discover.Row("book", "hardcover", "77", "Short Book", "https://example.com/c.jpg", date(2024, 1, 1), (), 8.0, 100, 180)
        film = discover.Row("movie", "tmdb", "78", "A Film", "https://example.com/p.jpg", date(2024, 1, 1), (), 8.0, 100)
        with patch("app.tasks.enrich_external_ratings.delay") as queued, self.captureOnCommitCallbacks(execute=True):
            items = discover.items_for([row, film])

        queued.assert_not_called()
        self.assertEqual([(item.title, item.total_pages) for item in items], [("Short Book", 180), ("A Film", None)])
        self.assertEqual(Item.objects.get(media_id="77").total_pages, 180)

    def test_a_provider_that_says_429_to_a_list_is_left_alone_and_the_list_is_not_asked_again(self):
        with patch("app.providers.services.discover", side_effect=limited()) as asked:
            with self.assertRaises(services.ProviderAPIError):
                discover.provider_rows("book", "hardcover", None)
            self.assertEqual(discover.provider_rows("book", "hardcover", None), [])

        asked.assert_called_once()
        self.assertEqual(asked.call_args.kwargs, {"source": "hardcover", "genre": None, "page": 1})

    def test_a_list_of_books_carries_their_pages(self):
        body = {"results": [{"media_id": 5, "title": "Slim", "image": "https://example.com/c.jpg", "release_date": "2021", "ratings_count": 10, "rating": 4.0, "pages": 150}]}
        with patch("app.providers.services.discover", return_value=body):
            rows = discover.provider_rows("book", "hardcover", None)

        self.assertEqual([(row.title, row.pages) for row in rows], [("Slim", 150)])

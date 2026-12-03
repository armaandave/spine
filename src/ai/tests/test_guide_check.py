from unittest.mock import MagicMock, patch

from celery.app.task import Task
from django.test import RequestFactory

from ai import tools
from ai.guide import failures
from ai.models import Turn
from ai.tests.guide_support import calls, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from app.models import DiaryEntry, Item
from app.tests.tv_fixtures import ProviderDown

HEAT = "tmdb/movie/949"
DUNE = "hardcover/book/77"
DUNE_PAGE = {"title": "Dune", "image": "https://example.com/dune.jpg", "max_progress": 600, "total_pages": 600, "details": {"number_of_pages": 600}}


class SecondTapTests(GuideTestCase):
    """What can't be saved as it was shown waits for another tap."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch.object(Task, "apply_async", MagicMock()))

    def in_the_app(self, tool, **args):
        """Save something away from him, as the app would."""
        result, failed = tools.run(tool, args, user=self.user, request=RequestFactory().get("/"))
        self.assertFalse(failed, result)

    def reading_dune(self):
        """Make Dune a book with 600 pages whose page the provider sends."""
        Item.objects.create(source="hardcover", media_type="book", media_id="77", title="Dune", image="https://example.com/dune.jpg", total_pages=600)
        self.enterContext(patch("app.providers.services.get_media_metadata", return_value=DUNE_PAGE))

    def test_a_provider_that_fails_leaves_the_same_card_to_tap_again(self):
        turn = self.propose_log()

        with patch("app.providers.services.get_media_metadata", side_effect=ProviderDown()):
            down = self.tap(turn).json()["turn"]
        with patch("ai.guide.pages.read_ahead", lambda calls: calls[0]):
            slow = self.tap(turn).json()["turn"]
        self.assertFalse(DiaryEntry.objects.exists())
        saved = self.tap(turn).json()["turn"]

        for after in (down, slow):
            self.assertEqual((after["state"], after["line"]), (Turn.WAITING, failures.TAP_AGAIN))
            self.assertEqual((after["view"], after["replies"]), (turn["view"], turn["replies"]))
        self.assertEqual(saved["state"], Turn.SAVED)
        self.assertEqual(DiaryEntry.objects.count(), 1)

    def test_a_film_logged_in_the_app_since_the_card_is_said_before_it_is_logged_twice(self):
        self.movie("949", "Heat", year=1995)
        turn = turn_of(self.say("log heat 4.5", calls(tool_call("log", title=HEAT, stars=4.5))))
        Turn.objects.filter(pk=turn["id"]).update(after="first time? its a big one")
        self.in_the_app("log", title=HEAT, stars=4)

        again = self.tap(turn).json()["turn"]
        self.assertEqual(DiaryEntry.objects.count(), 1)
        saved = self.tap(turn).json()["turn"]

        self.assertEqual(again["state"], Turn.WAITING)
        self.assertEqual(again["line"], "you logged it today with a 4 already. another one?")
        self.assertIn({"text": "edit the old one"}, again["replies"])
        self.assertEqual(saved["state"], Turn.SAVED)
        self.assertNotEqual(saved["line"], "first time? its a big one")
        self.assertEqual(DiaryEntry.objects.count(), 2)

    def test_a_book_read_further_since_the_card_shows_where_it_is_now(self):
        self.reading_dune()
        self.in_the_app("update_progress", title=DUNE, pages=100)
        turn = turn_of(self.say("page 120", calls(tool_call("update_progress", title=DUNE, pages=120))))
        self.in_the_app("update_progress", title=DUNE, pages=300)

        again = self.tap(turn).json()["turn"]

        self.assertEqual(turn["view"]["posts"][0]["item"]["object"]["label"], "20 pages")
        self.assertEqual(again["view"]["title"]["badge"], "p. 120")
        self.assertEqual((again["state"], again["line"]), (Turn.WAITING, "wait, that changed. you're at 300/600 pages. page 120?"))

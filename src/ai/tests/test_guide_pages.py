import threading
from unittest.mock import patch

from django.core.cache import cache
from django.db import connection
from django.test import override_settings

from ai.guide import proposals
from ai.models import Turn
from ai.tests.guide_support import calls, last_result, tool_call, turn_of, words
from ai.tests.test_guide import ARRIVAL, GuideTestCase
from app.models import DiaryEntry
from app.providers import services
from app.tests.tv_fixtures import FakeTVProvider, make_show

ASK_PROVIDER = services.get_media_metadata
ZODIAC = "tmdb/movie/1949"


def film(media_id):
    """Return a film's page as TMDB sends it."""
    return {
        "id": media_id,
        "title": f"Film {media_id}",
        "poster_path": "/p.jpg",
        "overview": "",
        "genres": [],
        "vote_average": 8,
        "vote_count": 10,
        "release_date": "2016-11-11",
        "status": "Released",
        "runtime": 116,
        "production_companies": [],
        "production_countries": [],
        "spoken_languages": [],
        "credits": {"cast": [], "crew": []},
        "recommendations": {"results": []},
        "belongs_to_collection": {"id": 77, "name": "Films"},
    }


class PagesTests(GuideTestCase):
    """No provider is asked while a change holds a transaction open."""

    def setUp(self):
        super().setUp()
        # Where each request to a provider was made: inside a transaction, or not.
        self.depth, self.asked = len(connection.savepoint_ids), []

    def note(self, what):
        """Keep what a provider was asked, and whether a transaction was open."""
        self.asked.append((what, len(connection.savepoint_ids) > self.depth))

    @override_settings(CACHES={"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"}})
    def test_a_new_films_page_is_read_before_the_dry_run_and_before_the_check(self):
        def answer(_provider, _method, url, **_):
            self.note(url.rsplit("/", 1)[-1])
            return {"name": "Films", "parts": []} if "/collection/" in url else film(int(url.rsplit("/", 1)[-1]))

        cache.clear()
        with patch("app.providers.services.get_media_metadata", ASK_PROVIDER), patch("app.providers.services.api_request", answer):
            turn = turn_of(self.say("log arrival and zodiac", calls(tool_call("log", title=ARRIVAL), tool_call("log", title=ZODIAC))))
            proposed = sorted(self.asked)
            # The card waited longer than the pages are kept.
            cache.clear()
            saved = self.tap(turn).json()["turn"]

        self.assertEqual([turn["state"], saved["state"]], [Turn.WAITING, Turn.SAVED])
        self.assertEqual(proposed, [("1949", False), ("329865", False), ("77", False), ("77", False)])
        self.assertEqual(sorted(self.asked[len(proposed) :]), proposed)

    def test_which_episodes_a_show_has_is_read_before_the_dry_run(self):
        with FakeTVProvider() as fake:
            show = make_show(fake, seasons={1: 3})
            ask = services.get_media_metadata

            def noted(kind, *args, **kwargs):
                self.note(kind)
                return ask(kind, *args, **kwargs)

            with patch("app.providers.services.get_media_metadata", noted):
                turn = turn_of(self.say("watched the pilot", calls(tool_call("update_progress", title=f"tmdb/tv/{show.media_id}", season=1, episode=1))))

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(self.asked, [("tv", False), ("tv_with_seasons", False)])

    def test_a_page_that_doesnt_come_in_time_is_the_models_to_tell_and_nothing_runs(self):
        answered = threading.Event()
        self.addCleanup(answered.set)

        with patch("ai.guide.pages.PAGES_WAIT", 0.05), patch("app.providers.services.get_media_metadata", lambda *_, **__: answered.wait(5)):
            turn = turn_of(self.say("log arrival", calls(tool_call("log", title=ARRIVAL)), words("tmdb is slow"), lines=("cant reach it",)))

        self.assertEqual(last_result(self.script.rounds[1]), {"error": proposals.NO_PAGE})
        self.assertEqual(turn["state"], Turn.ANSWERED)
        self.assertFalse(DiaryEntry.objects.exists())

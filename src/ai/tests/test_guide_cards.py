from unittest.mock import MagicMock, patch

from celery.app.task import Task
from django.apps import apps
from django.test import RequestFactory

from ai.guide.scene import Scene
from ai.models import Turn
from ai.tests.guide_support import calls, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from app.models import Item, Status
from app.tests.tv_fixtures import FakeTVProvider, make_show


class StarsTests(GuideTestCase):
    """A card counts stars from 0.5 to 5 whatever the kind of title, before and after."""

    KINDS = (("tmdb", "movie"), ("tmdb", "tv"), ("mal", "anime"), ("mal", "manga"), ("comicvine", "comic"), ("hardcover", "book"))

    def setUp(self):
        super().setUp()
        self.enterContext(patch.object(Task, "apply_async", MagicMock()))

    def test_a_title_of_every_kind_shows_the_stars_they_gave_it(self):
        # Built as a turn builds it: after the request that chose the scale has ended.
        scene = Scene(self.user, RequestFactory().get("/"))
        for number, (source, kind) in enumerate(self.KINDS):
            item = Item.objects.create(source=source, media_type=kind, media_id=str(number), title=f"Some {kind}", image="")
            apps.get_model("app", kind).objects.create(user=self.user, item=item, status=Status.PLANNING.value, score=9)

            with self.subTest(kind=kind):
                self.assertEqual(scene.title_view(item)["title"]["stars"], "4.5")

    def test_a_log_of_a_show_waits_and_saves_with_the_same_stars(self):
        with FakeTVProvider() as fake:
            show = make_show(fake, seasons={1: 3})
            turn = turn_of(self.say("log it 4.5", calls(tool_call("log", title=f"tmdb/tv/{show.media_id}", stars=4.5))))
            saved = self.tap(turn).json()["turn"]

        self.assertEqual([turn["state"], saved["state"]], [Turn.WAITING, Turn.SAVED])
        self.assertEqual([one["view"]["posts"][0]["item"]["object"]["rating"] for one in (turn, saved)], ["4.5", "4.5"])

from unittest.mock import MagicMock, patch

from celery.app.task import Task
from django.test import RequestFactory

from ai import tools
from ai.tests.guide_support import calls, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from app.models import Item
from app.tests.tv_fixtures import FakeTVProvider, make_show

BATMAN = "comicvine/comic/42721"
DUNE = "hardcover/book/77"
HADES = "igdb/game/113112"
PAGES = {
    "comic": {"title": "Batman", "image": "https://example.com/batman.jpg", "max_progress": 52, "details": {}},
    "manga": {"title": "Berserk", "image": "https://example.com/berserk.jpg", "max_progress": 380, "details": {}},
    "book": {"title": "Dune", "image": "https://example.com/dune.jpg", "max_progress": 600, "total_pages": 600, "details": {"number_of_pages": 600}},
    "game": {"title": "Hades", "image": "https://example.com/hades.jpg", "max_progress": None, "details": {}},
}


class ThisChangeTests(GuideTestCase):
    """A card of progress says what this change adds, whatever the day comes to."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch.object(Task, "apply_async", MagicMock()))
        self.enterContext(patch("app.providers.services.get_media_metadata", side_effect=lambda kind, *_: PAGES[kind]))
        for title in (BATMAN, DUNE, HADES):
            source, kind, media_id = title.split("/")
            page = PAGES[kind]
            Item.objects.create(source=source, media_type=kind, media_id=media_id, title=page["title"], image=page["image"], total_pages=page.get("total_pages"))
        self.in_the_app("update_progress", title=BATMAN, chapter=5)
        self.in_the_app("update_progress", title=DUNE, pages=100)

    def in_the_app(self, tool, **args):
        """Save something away from him, as the app would."""
        result, failed = tools.run(tool, args, user=self.user, request=RequestFactory().get("/"))
        self.assertFalse(failed, result)

    def before_and_after(self, said, *changes):
        """Return what he holds for these changes: before the check, and once saved."""
        turn = turn_of(self.say(said, calls(*changes)))
        return turn["view"], self.tap(turn).json()["turn"]["view"]

    def test_two_more_on_a_day_they_read_are_two_and_where_that_takes_them(self):
        views = self.before_and_after(
            "two more batmans and im at 25% of dune",
            tool_call("update_progress", title=BATMAN, chapter=7),
            tool_call("update_progress", title=DUNE, percent=25),
        )

        for view in views:
            batman, dune = view["posts"]
            self.assertEqual(batman["item"]["object"]["label"], "2 issues")
            self.assertEqual({key: batman["standing"][key] for key in ("from", "to", "where")}, {"from": 5, "to": 7, "where": "issue 7"})
            # A book's percent has its pages beside it, also this change's own.
            self.assertEqual((dune["item"]["object"]["label"], dune["item"]["object"]["amount"]), ("8.33%", 50))
            self.assertEqual(dune["standing"], {"unit": "percent", "from": 17, "to": 25, "total": 100, "where": "total 25%"})

    def test_his_voice_is_told_which_title_was_saved_and_where_they_are_in_it(self):
        self.in_the_app("set_status", title=HADES, status="in_progress")
        Item.objects.filter(title="Dune").update(release_year=1965)
        for change, about in (
            (tool_call("update_progress", title=BATMAN, chapter=7), "batman is the comic, and they're 7 issues in now."),
            (tool_call("update_progress", title=DUNE, pages=120), "dune is the 1965 book, and they're 120 of 600 pages in now."),
            (tool_call("update_progress", title=DUNE, percent=25), "dune is the 1965 book, and they're 25% in now."),
            (tool_call("update_progress", title=HADES, hours=2), "hades is the game, and they're 2h in now."),
            (tool_call("set_status", title=BATMAN, status="paused"), "batman is the comic."),
        ):
            with self.subTest(about=about):
                self.say("two more batmans", calls(change))

                note = self.reaction.call_args.args[3]
                self.assertIn(about, note)
                self.assertIn("nothing is open: never ask which one it is", note)

    def test_he_says_the_place_they_said_and_where_they_were_when_it_is_back(self):
        self.in_the_app("set_status", title=HADES, status="in_progress")
        self.in_the_app("update_progress", title=HADES, hours=12)
        for title, place, line in (
            (BATMAN, {"chapter": 7}, "issue 7?"),
            (BATMAN, {"chapter": 3}, "you were on issue 5. back to issue 3?"),
            (DUNE, {"pages": 90}, "you were on 100. back to 90?"),
            # They read it in pages, and he says it in what they said.
            (DUNE, {"percent": 10}, "you were on 17%. back to 10%?"),
            (HADES, {"hours": 10.5}, "you were on 12 hours. back to 10.5 hours?"),
        ):
            with self.subTest(line=line):
                turn = turn_of(self.say("no, there", calls(tool_call("update_progress", title=title, **place))))
                self.assertEqual(turn["line"], line)

    def test_a_pause_on_a_day_they_read_says_only_that(self):
        for view in self.before_and_after("pause batman", tool_call("set_status", title=BATMAN, status="paused")):
            paused = view["posts"][0]["item"]["object"]
            self.assertEqual((paused["label"], paused["moves"]), (None, ["paused"]))

    def test_progress_that_goes_back_is_the_title_where_it_is_now(self):
        for view in self.before_and_after("no, page 90", tool_call("update_progress", title=DUNE, pages=90)):
            self.assertEqual((view["kind"], view["title"]["badge"]), ("title", "p. 90"))


class ShowStepsTests(GuideTestCase):
    """A show is counted by the season they are in, as the feed counts it."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch.object(Task, "apply_async", MagicMock()))

    def test_episodes_over_a_seasons_end_are_one_amount_in_the_new_season(self):
        with FakeTVProvider() as fake:
            show = f"tmdb/tv/{make_show(fake, seasons={1: 3, 2: 8}).media_id}"
            for number in (1, 2):
                tools.run("update_progress", {"title": show, "season": 1, "episode": number}, user=self.user, request=RequestFactory().get("/"))

            ticks = [tool_call("update_progress", title=show, season=season, episode=number) for season, number in ((1, 3), (2, 1))]
            (post,) = turn_of(self.say("two more", calls(*ticks)))["view"]["posts"]
            self.assertIn("show, and they're 1 of 8 episodes into season 2 now.", self.reaction.call_args.args[3])

        self.assertEqual((post["item"]["object"]["label"], post["item"]["object"]["place"]), ("2 episodes", {"season": 2, "episodes": 1}))
        self.assertEqual(post["standing"], {"unit": "episodes", "from": 0, "to": 1, "total": 8, "where": "1/8"})

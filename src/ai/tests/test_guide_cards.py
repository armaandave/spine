from datetime import date
from unittest.mock import MagicMock, patch

from celery.app.task import Task
from django.apps import apps
from django.test import RequestFactory, SimpleTestCase

from ai.guide import presets, proposals
from ai.guide.scene import Scene
from ai.models import Turn
from ai.tests.guide_support import Scripted, calls, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from ai.tests.test_guide_undo import ARRIVAL, HEAT, ZODIAC, UndoTestCase
from app.models import DiaryEntry, Item, Movie, Status
from app.tests.tv_fixtures import FakeTVProvider, make_show
from lists.models import CustomList


class StarsTests(GuideTestCase):
    """A card counts stars from 0.5 to 5, whatever the kind of title."""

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

    def test_a_log_of_an_episode_names_its_show(self):
        with FakeTVProvider() as fake:
            show = make_show(fake, seasons={1: 3}, title="Severance")
            turn = turn_of(self.say("watched s1e2", calls(tool_call("log", title=f"tmdb/tv/{show.media_id}", season=1, episode=2))))
            saved = self.tap(turn).json()["turn"]

        for media in (one["view"]["posts"][0]["item"]["media"] for one in (turn, saved)):
            self.assertEqual((media["ref"]["episode_number"], media["show_title"]), (2, "Severance"))


class EveryChangeShownTests(UndoTestCase):
    """The check saves every change of a turn, so every one of them is on the card."""

    def stars_on(self, view):
        """Return the stars on each poster of a grid, by title."""
        return {held["media"]["title"]: held["stars"] for held in view["titles"]}

    def test_more_logs_than_posts_are_a_grid_with_the_stars_each_gets(self):
        films = [self.movie(str(700 + number), f"Harry Potter {number}", year=2000 + number) for number in range(1, 9)]

        turn = self.propose("log all the harry potters, 5 each", *[tool_call("log", title=f"tmdb/movie/{film.media_id}", stars=5) for film in films])
        saved = self.tap(turn).json()["turn"]

        self.assertEqual(turn["line"], "all eight, 5 stars?")
        for view in (turn["view"], saved["view"]):
            self.assertEqual((self.stars_on(view), view["total"]), ({film.title: "5.0" for film in films}, 8))
        self.assertEqual(DiaryEntry.objects.count(), 8)

    def test_ratings_of_several_titles_are_a_grid_of_them_rated(self):
        turn = self.propose("heat 5 and zodiac 4", tool_call("rate", title=HEAT, stars=5), tool_call("rate", title=ZODIAC, stars=4))

        self.assertEqual(self.stars_on(turn["view"]), {"Heat": "5.0", "Zodiac": "4.0"})

    def test_what_one_card_cant_show_is_not_saved_by_its_check_and_comes_after(self):
        crime = CustomList.objects.create(owner=self.user, name="Crime")
        turn = self.propose(
            "log heat, put it on crime and give zodiac a 4",
            tool_call("log", title=HEAT),
            tool_call("add_to_list", list_id=crime.pk, title=HEAT),
            tool_call("rate", title=ZODIAC, stars=4),
        )
        self.assertTrue(turn["line"].endswith("? then the rest."), turn["line"])
        self.assertEqual([post["item"]["media"]["title"] for post in turn["view"]["posts"]], ["Heat"])

        seen = []
        for _ in range(3):
            turn = self.tap(turn).json()["turn"]
            seen.append((DiaryEntry.objects.count(), crime.items.count(), Movie.objects.filter(item=self.zodiac).count()))
            if presets.REST not in turn["replies"]:
                break
            # Asked for with no model: what is left is proposed as it was.
            turn = turn_of(self.send({"message": "and the rest"}, Scripted()))
            self.assertEqual(turn["state"], Turn.WAITING)

        self.assertEqual(seen, [(1, 0, 0), (1, 1, 0), (1, 1, 1)])

    def test_the_model_is_told_which_changes_the_check_wont_save(self):
        self.save("log heat and give zodiac a 4", tool_call("log", title=HEAT), tool_call("rate", title=ZODIAC, stars=4))

        logged, rated = self.results()

        self.assertTrue(logged["saved"])
        self.assertTrue(rated["later"])

    def test_episodes_ticked_together_are_one_post_from_where_they_began(self):
        with FakeTVProvider() as fake:
            show = f"tmdb/tv/{make_show(fake, seasons={1: 10}).media_id}"
            self.save("im up to episode 6", tool_call("update_progress", title=show, season=1, episode=6, catch_up=True))

            turn = self.propose("two more", *[tool_call("update_progress", title=show, season=1, episode=number) for number in (7, 8)])
            saved = self.tap(turn).json()["turn"]

        for view in (turn["view"], saved["view"]):
            (post,) = view["posts"]
            self.assertEqual(post["item"]["object"]["label"], "2 episodes")
            self.assertEqual({key: post["standing"][key] for key in ("from", "to", "total")}, {"from": 6, "to": 8, "total": 10})
        self.assertIn({"text": "and the next one"}, saved["replies"])

    def test_stars_and_a_heart_beside_a_log_are_that_logs(self):
        saved = self.save("log heat, 4.5 and a heart", tool_call("log", title=HEAT), tool_call("rate", title=HEAT, stars=4.5, heart=True))

        entry = DiaryEntry.objects.get()
        self.assertEqual((entry.rating, entry.liked), (9, True))
        self.assertEqual(saved["view"]["posts"][0]["item"]["object"]["rating"], "4.5")
        logged, rated = self.results()
        self.assertEqual(logged, rated)

    def test_a_season_is_rated_on_its_own_poster(self):
        with FakeTVProvider() as fake:
            show = make_show(fake, seasons={1: 3, 2: 3})
            turn = self.propose("season 2 was a 4", tool_call("rate", title=f"tmdb/tv/{show.media_id}", season=2, stars=4))

        held = turn["view"]["title"]
        self.assertEqual((held["media"]["ref"]["season_number"], held["stars"]), (2, "4.0"))

    def test_one_taken_back_for_another_is_named_since_the_card_is_the_other(self):
        self.save("log heat", tool_call("log", title=HEAT))
        first = self.results()[0]["change_id"]

        turn = self.propose("no, zodiac", tool_call("undo", change_id=first), tool_call("log", title=ZODIAC))
        self.tap(turn)

        self.assertEqual(turn["line"], "take heat (1995) back, this instead?")
        self.assertEqual([post["item"]["media"]["title"] for post in turn["view"]["posts"]], ["Zodiac"])
        self.assertEqual(DiaryEntry.objects.get().item, self.zodiac)


class SetsLineTests(SimpleTestCase):
    """His line says what is the same for every title on the card."""

    def line(self, *made):
        """Return his line for changes given as (tool, args)."""
        outcomes = [proposals.Outcome({"tool": tool, "args": args}, {}, failed=False) for tool, args in made]
        return presets.waiting_line(outcomes, date(2026, 12, 3), seed=1)

    def test_one_change_to_several_titles_is_said_for_all_of_them(self):
        moved = [("set_status", {"title": key, "status": "paused"}) for key in (HEAT, ZODIAC, ARRIVAL)]
        hearts = [("rate", {"title": key, "heart": True}) for key in (HEAT, ZODIAC)]
        days = [("log", {"title": HEAT, "date": "2026-12-03"}), ("log", {"title": ZODIAC, "date": "2026-12-01"})]

        self.assertIn(self.line(*moved), ("pause all three?", "take a break from all three?"))
        self.assertEqual(self.line(*hearts), "heart both?")
        self.assertEqual(self.line(*days), "both of them?", "each card has its own day")

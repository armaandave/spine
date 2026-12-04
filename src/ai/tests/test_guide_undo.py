import json
from datetime import timedelta
from unittest.mock import MagicMock, patch

from celery.app.task import Task
from django.test import RequestFactory

from ai import saves, tools
from ai.guide import presets
from ai.models import Turn
from ai.tests.guide_support import (
    Scripted,
    calls,
    last_result,
    tool_call,
    turn_of,
    words,
)
from ai.tests.test_guide import GuideTestCase
from ai.tests.test_guide_steps import PAGES
from app import user_calendar
from app.models import TV, Anime, DiaryEntry, Item, Season, Status
from app.tests.anime_fixtures import FakeAnimeProvider
from app.tests.anime_fixtures import make_item as make_anime
from app.tests.tv_fixtures import FakeTVProvider, make_show
from lists.models import CustomList, CustomListItem
from social.models import ProgressChange

HEAT, ZODIAC, ARRIVAL = "tmdb/movie/949", "tmdb/movie/1949", "tmdb/movie/329865"


class UndoTestCase(GuideTestCase):
    """Saves changes and takes them back, with three films to change."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch.object(Task, "apply_async", MagicMock()))
        self.heat = self.movie("949", "Heat", year=1995)
        self.zodiac = self.movie("1949", "Zodiac", year=2007)
        self.arrival = self.movie("329865", "Arrival", year=2016)

    def save(self, text, *tool_calls):
        """Ask for changes and tap the check; return the turn as it was saved."""
        turn = self.propose(text, *tool_calls)
        saved = self.tap(turn).json()["turn"]
        self.assertEqual(saved["state"], Turn.SAVED)
        return saved

    def propose(self, text, *tool_calls):
        """Ask for changes; return the turn that waits for the check."""
        turn = turn_of(self.say(text, calls(*tool_calls)))
        self.assertEqual(turn["state"], Turn.WAITING)
        return turn

    def results(self):
        """Return what the model reads back of each call the thread made, in order."""
        self.say("hm", words("ok"))
        sent = self.script.rounds[0]
        return [json.loads(message["content"]) for message in sent if message["role"] == "tool"]


class UndoneChangeTests(UndoTestCase):
    """A saved call is kept with the change it made, so undoing it finds that one."""

    def test_undoing_one_of_several_logs_shows_the_one_it_takes_back(self):
        self.save("log both", tool_call("log", title=HEAT), tool_call("log", title=ZODIAC))
        first = self.results()[0]["change_id"]

        turn = self.propose("undo heat", tool_call("undo", change_id=first))

        self.assertEqual(turn["view"]["title"]["media"]["ref"]["item_id"], self.heat.pk)
        self.tap(turn)
        self.assertEqual(DiaryEntry.objects.get().item, self.zodiac)

    def test_undoing_a_title_added_to_a_list_made_with_it_shows_that_list(self):
        self.save("a crime list with heat", tool_call("create_list", name="Crime"), tool_call("add_to_list", list_id="new", title=HEAT))
        added = self.results()[1]["change_id"]

        turn = self.propose("undo adding heat", tool_call("undo", change_id=added))

        self.assertEqual((turn["view"]["list"]["name"], turn["view"]["removed"]), ("Crime", [self.heat.pk]))
        self.tap(turn)
        self.assertFalse(CustomList.objects.get(name="Crime").items.exists())

    def test_undoing_a_new_list_shows_it_whole_until_the_check_and_nothing_after(self):
        self.save("make a crime list", tool_call("create_list", name="Crime"))
        crime = CustomList.objects.get(name="Crime")
        # Added in the app since: the undo takes these with the list, so they are shown.
        for item in (self.heat, self.zodiac):
            CustomListItem.objects.create(custom_list=crime, item=item)

        turn = self.propose("undo that", tool_call("undo"))

        self.assertEqual((turn["view"]["list"]["name"], turn["view"]["removed"]), ("Crime", [self.heat.pk, self.zodiac.pk]))
        saved = self.tap(turn).json()["turn"]
        self.assertEqual((saved["state"], saved["view"]), (Turn.SAVED, None))
        self.assertFalse(CustomList.objects.exists())

    def test_undo_that_takes_back_all_the_last_check_saved_with_no_model(self):
        with FakeTVProvider() as fake:
            show = f"tmdb/tv/{make_show(fake, seasons={1: 10}).media_id}"
            self.save("episode 1", tool_call("update_progress", title=show, season=1, episode=1))
            self.save("two more", *[tool_call("update_progress", title=show, season=1, episode=number) for number in (2, 3)])

            turn = turn_of(self.send({"message": "undo that"}, Scripted()))
            saved = self.tap(turn).json()["turn"]

        self.assertEqual((turn["state"], turn["line"]), (Turn.WAITING, "take both back?"))
        self.assertEqual([view["title"]["standing"]["to"] for view in (turn["view"], saved["view"])], [1, 1])
        self.assertEqual([result.get("undone") for result in self.results()], [None, True, True, None])


    def test_his_reaction_is_told_what_is_undone_and_never_that_it_is_saved(self):
        self.save("log heat", tool_call("log", title=HEAT))
        self.propose("no, zodiac", tool_call("undo"), tool_call("log", title=ZODIAC))
        self.assertTrue(self.reaction.call_args.args[3].startswith("Undone: Logged Heat. saved. Logged Zodiac."))

        turn = self.propose("just undo it", tool_call("undo"))
        self.assertTrue(self.reaction.call_args.args[3].startswith("Undone: Logged Heat."))
        self.assertNotIn("saved.", self.reaction.call_args.args[3])
        self.assertIn(self.tap(turn).json()["turn"]["line"], presets.UNDONE)


# Every unit progress is kept in: its kind of title, a place in one, and one further on.
UNITS = {
    "pages": ("book", {"pages": 50}, {"pages": 120}),
    "percent": ("book", {"percent": 10}, {"percent": 40}),
    "chapters": ("manga", {"chapter": 3}, {"chapter": 7}),
    "issues": ("comic", {"chapter": 5}, {"chapter": 7}),
    "hours": ("game", {"hours": 2}, {"hours": 5}),
    "a game's percent": ("game", {"percent": 10}, {"percent": 40}),
    "episodes": ("tv", {"season": 1, "episode": 1}, {"season": 1, "episode": 2}),
    "an anime's episodes": ("anime", {"episode": 1}, {"episode": 2}),
}
SOURCES = {"book": "hardcover", "manga": "mangaupdates", "comic": "comicvine", "game": "igdb"}


class UndoneProgressTests(UndoTestCase):
    """"Undo that" takes back what the last check saved, and nothing else of the day."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch("app.providers.services.get_media_metadata", side_effect=lambda kind, *_: PAGES[kind]))
        self.shows, self.animes = self.enterContext(FakeTVProvider()), self.enterContext(FakeAnimeProvider())

    def title(self, kind):
        """Return the id of a new title of this kind, which nobody has touched."""
        if kind == "tv":
            return f"tmdb/tv/{make_show(self.shows, seasons={1: 8, 2: 8}).media_id}"
        if kind == "anime":
            return tools.title_id(vars(make_anime(self.animes, total=12)))
        page, media_id = PAGES[kind], str(Item.objects.count() + 1)
        Item.objects.create(
            source=SOURCES[kind], media_type=kind, media_id=media_id, title=page["title"], image=page["image"], total_pages=page.get("total_pages")
        )
        return f"{SOURCES[kind]}/{kind}/{media_id}"

    def in_the_app(self, tool, **args):
        """Save something away from him, as the app would."""
        result, failed = tools.run(tool, args, user=self.user, request=RequestFactory().get("/"))
        self.assertFalse(failed, result)

    def standing(self, title):
        """Return what they see of a title: where they are in it, and its activity."""
        state = tools.tracking_state(tools.Context(user=self.user, request=RequestFactory().get("/")), tools.show_ref({"title": title}))
        rows = self.client.get("/api/v1/users/guide-user/activity/").json()["results"]
        about = [row for row in rows if (row["media"] or {}).get("ref", {}).get("media_id") == title.split("/")[2]]
        return tools.tracking_facts(state), [(row["consumed_at"], row["object"]["summary"], row["object"].get("moves")) for row in about]

    def undo_that(self):
        """Take the offer up, which asks no model, and tap the check."""
        turn = turn_of(self.send({"message": "undo that"}, Scripted()))
        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(self.tap(turn).json()["turn"]["state"], Turn.SAVED)

    def assert_goes_back(self, title, *tool_calls):
        """Save some changes to a title, and see "undo that" put it back as it was."""
        stood = self.standing(title)
        saved = self.save("episode 2", *tool_calls)
        self.assertIn("undo that", [reply["text"] for reply in saved["replies"]])
        self.assertNotEqual(self.standing(title), stood)
        self.undo_that()
        self.assertEqual(self.standing(title), stood)

    def test_more_on_a_day_they_read_goes_back_to_where_they_were_that_day(self):
        for unit, (kind, place, further) in UNITS.items():
            with self.subTest(unit):
                title = self.title(kind)
                self.in_the_app("set_status", title=title, status="in_progress")
                self.in_the_app("update_progress", title=title, **place)
                self.assert_goes_back(title, tool_call("update_progress", title=title, **further))

    def test_a_title_it_started_stands_where_it_stood_before(self):
        begin, drop = ("set_status", {"status": "in_progress"}), ("set_status", {"status": "dropped"})
        for unit in ("pages", "issues", "hours", "episodes", "an anime's episodes"):
            kind, place, further = UNITS[unit]
            for before, steps in {
                "nowhere": [],
                "on their planning": [("set_status", {"status": "planning"})],
                "on pause": [("set_status", {"status": "paused"})],
                "stopped": [begin, ("update_progress", place), drop],
            }.items():
                with self.subTest(unit, before=before):
                    title = self.title(kind)
                    for tool, args in steps:
                        self.in_the_app(tool, title=title, **args)
                    self.assert_goes_back(title, tool_call(begin[0], title=title, **begin[1]), tool_call("update_progress", title=title, **further))

    def test_a_correction_goes_back_on_a_day_with_no_row_of_its_own(self):
        title, yesterday = self.title("comic"), user_calendar.today(self.user) - timedelta(days=1)
        self.in_the_app("update_progress", title=title, chapter=5)
        ProgressChange.objects.update(saved_on=yesterday)

        self.assert_goes_back(title, tool_call("update_progress", title=title, chapter=3))

    def test_a_catch_up_goes_back_unless_it_is_too_long(self):
        for kind, episode in (("tv", {"season": 1, "episode": 6}), ("anime", {"episode": 6})):
            with self.subTest(kind):
                title = self.title(kind)
                self.in_the_app("set_status", title=title, status="planning")
                caught_up = tool_call("update_progress", title=title, catch_up=True, **episode)
                self.assert_goes_back(title, caught_up)
                with patch.object(saves, "MOST_EPISODES", 5):
                    saved = self.save("im on episode 6", caught_up)
                self.assertNotIn("undo that", [reply["text"] for reply in saved["replies"]])

    def test_what_they_saved_since_stays(self):
        title = self.title("comic")
        self.save("there", tool_call("update_progress", title=title, chapter=5))
        self.in_the_app("update_progress", title=title, chapter=7)
        stood = self.standing(title)

        turn = turn_of(self.send({"message": "undo that"}, Scripted(words("no"))))

        self.assertEqual((turn["state"], self.standing(title)), (Turn.ANSWERED, stood))
        self.assertIn("There's something newer on it.", last_result(self.script.rounds[0])["error"])

    def test_an_episode_they_unticked_or_are_watching_again_is_left_as_it_is(self):
        title = self.title("tv")
        stood = self.standing(title)
        self.save("im on episode 3", tool_call("update_progress", title=title, season=1, episode=3, catch_up=True))
        self.client.post(f"/api/v1/tracking/{title}/actions/untick/", {"season_number": 1, "episode_number": 3}, format="json")
        self.undo_that()
        self.assertEqual(self.standing(title), stood)

        self.save("i finished season 2 episode 8", tool_call("update_progress", title=title, season=2, episode=8, catch_up=True))
        self.client.post(f"/api/v1/tracking/{title}/actions/rewatch/", {}, format="json")
        stood = self.standing(title)
        turn = turn_of(self.send({"message": "undo that"}, Scripted(words("no"))))
        self.assertEqual((turn["state"], self.standing(title)), (Turn.ANSWERED, stood))

    def test_what_they_watched_before_episodes_were_kept_one_by_one_stays(self):
        def item(title):
            return Item.objects.get(media_type=title.split("/")[1], media_id=title.split("/")[2])

        show, anime = item(self.title("tv")), item(self.title("anime"))
        season = Item.objects.create(source=show.source, media_type="season", media_id=show.media_id, season_number=1, title=show.title)
        # As they were stored: a first season they finished, and a number of episodes.
        (tv,) = TV.objects.bulk_create([TV(user=self.user, item=show, status=Status.IN_PROGRESS.value, legacy_pending=True)])
        Season.objects.create(user=self.user, item=season, related_tv=tv, status=Status.COMPLETED.value)
        Anime.objects.bulk_create([Anime(user=self.user, item=anime, status=Status.IN_PROGRESS.value, progress=3)])

        for watched, count, episode in ((show, 8, {"season": 2, "episode": 1}), (anime, 3, {"episode": 4})):
            with self.subTest(watched.media_type):
                self.save("s2 episode 1 or episode 4", tool_call("update_progress", title=tools.title_id(vars(watched)), **episode))
                self.assertEqual(saves.viewings(self.user, watched).count(), count + 1)
                self.undo_that()
                self.assertEqual(saves.viewings(self.user, watched).count(), count)

    def test_a_show_it_moved_is_not_told_in_their_activity(self):
        title = self.title("tv")
        self.in_the_app("set_status", title=title, status="planning")

        self.assert_goes_back(title, tool_call("set_status", title=title, status="in_progress"))

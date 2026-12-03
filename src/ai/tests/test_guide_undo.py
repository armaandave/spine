import json
from unittest.mock import MagicMock, patch

from celery.app.task import Task

from ai.models import Turn
from ai.tests.guide_support import Scripted, calls, tool_call, turn_of, words
from ai.tests.test_guide import GuideTestCase
from app.models import DiaryEntry
from app.tests.tv_fixtures import FakeTVProvider, make_show
from lists.models import CustomList, CustomListItem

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

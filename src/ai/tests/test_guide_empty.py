from datetime import date
from unittest.mock import patch

from ai.guide import scene
from ai.models import Turn
from ai.tests.guide_support import calls, last_result, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from ai.tests.test_guide_counts import log
from app.models import DiaryEntry

TODAY = date(2026, 12, 3)


class EmptyViewTests(GuideTestCase):
    """Nothing to show is no view: never a grid of no titles."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch("app.user_calendar.today", return_value=TODAY))

    def read_and_hold(self, text, **arguments):
        """Read some days as the model does, then hold the read; return the turn."""
        read = tool_call("my_diary", **arguments)
        held = tool_call("answer", hold="titles", result="r1", heading="Last week", facts="nothing then.")
        return turn_of(self.say(text, calls(read), calls(held), lines=("nothing there.",)))

    def test_a_read_that_found_nothing_holds_nothing_and_still_leads_somewhere(self):
        log(self.user, "Heat", date(2026, 6, 1), 4, media_id=1)

        turn = self.read_and_hold("what did i watch in march", **{"from": "2026-03-01", "to": "2026-03-31"})

        self.assertIsNone(turn["view"])
        self.assertEqual(turn["state"], Turn.ANSWERED)
        self.assertEqual(len(turn["replies"]), 2)
        self.assertEqual(Turn.objects.get(pk=turn["id"]).held_ids, [])

    def test_the_rule_is_only_for_rows(self):
        self.assertTrue(scene.is_empty({"kind": "titles", "titles": []}))
        self.assertTrue(scene.is_empty({"kind": "suggest", "suggestions": []}))
        self.assertFalse(scene.is_empty({"kind": "titles", "titles": [{}]}))
        self.assertFalse(scene.is_empty({"kind": "list", "list": {"name": "Empty one"}}))
        self.assertFalse(scene.is_empty(None))


class LastWeekTests(GuideTestCase):
    """A loose week that is empty falls back on the last seven days, and says so."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch("app.user_calendar.today", return_value=TODAY))
        log(self.user, "Past Lives", date(2026, 12, 1), 4, media_id=1)
        log(self.user, "Arrival", date(2026, 11, 30), 4.5, media_id=2)

    def read(self, text, **arguments):
        """Ask for a stretch, then hold it; return the read's result and the turn."""
        read = tool_call("my_diary", **arguments)
        held = tool_call("answer", hold="titles", result="r1", heading="Last 7 days", facts="their week.")
        script = self.say(text, calls(read), calls(held), lines=("past lives on tuesday.",))
        return last_result(self.script.rounds[1]), turn_of(script)

    def test_an_empty_calendar_week_gives_the_last_seven_days_and_says_so(self):
        result, turn = self.read("what did i watch last week", **{"from": "2026-11-23", "to": "2026-11-29"})

        self.assertEqual(result["count"], 2)
        self.assertIn("nothing from 2026-11-23 to 2026-11-29", result["note"])
        self.assertIn("2026-11-27 to 2026-12-03", result["note"])
        self.assertEqual(turn["view"]["total"], 2)
        note = self.script.notes[0]
        self.assertIn("the days they asked about were empty: say so, then name the newest here, Past Lives, on Tuesday.", note)

    def test_a_week_with_something_in_it_is_left_alone(self):
        result, turn = self.read("what did i watch this week", **{"from": "2026-11-30", "to": "2026-12-03"})

        self.assertNotIn("note", result)
        self.assertEqual(turn["view"]["total"], 2)

    def test_the_model_is_told_which_days_the_weeks_are_and_its_own_days_are_read(self):
        log(self.user, "Heat", date(2026, 10, 9), 5, media_id=3)

        october, _ = self.read("was october better than last week", **{"from": "2026-10-01", "to": "2026-10-31"})
        everything, _ = self.read("remind me of my best films, i have time off this week")

        self.assertEqual([october["count"], everything["count"]], [1, 3])
        told = self.script.rounds[0][0]["content"][1]["text"]
        self.assertIn("This week is 2026-11-30 to 2026-12-03, and last week was 2026-11-23 to 2026-11-29.", told)

    def test_other_empty_stretches_are_not_widened(self):
        result, turn = self.read("what did i watch in october", **{"from": "2026-10-01", "to": "2026-10-31"})

        self.assertEqual(result["count"], 0)
        self.assertNotIn("note", result)
        self.assertIsNone(turn["view"])

    def test_with_the_last_seven_days_empty_too_it_is_nothing(self):
        DiaryEntry.objects.all().delete()
        log(self.user, "Heat", date(2026, 6, 1), 4, media_id=3)

        result, turn = self.read("what did i watch last week", **{"from": "2026-11-23", "to": "2026-11-29"})

        self.assertEqual(result["count"], 0)
        self.assertNotIn("note", result)
        self.assertIsNone(turn["view"])

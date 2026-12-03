"""His line under each suggested poster: one call, after the posters went out."""

import json
import re
import threading
from concurrent.futures import Future
from itertools import groupby
from time import monotonic
from unittest.mock import patch

from django.test import SimpleTestCase
from django.utils import timezone

from ai.guide import notes, scene, voice, why
from ai.model_api import ModelError
from ai.models import Turn
from ai.tests.guide_support import Cut, Scripted, calls, kinds_of, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from app.models import Status

HEAT = {"title": "Heat", "year": 1995, "overview": "A crew of thieves and the cop who hunts them."}
TENET = {"title": "Tenet", "year": 2020}
HEXED = {"title": "Hexed", "year": timezone.localdate().year}
DUNE = {"title": "Dune: Part Two", "year": 2024}
ROWS = [(HEAT, ""), (TENET, "big this week"), (HEXED, "")]


def a_line_for_all_but_the_second(messages):
    """Answer the voice's ask: a line for each title asked, in order, bar the second."""
    names = re.findall(r"^\d+\. (\w+)", messages[-1]["content"], re.MULTILINE)
    lines = [None if number == 1 else f"{name.lower()} gets under your skin" for number, name in enumerate(names)]
    return json.dumps({"lines": lines})


class SettleTests(SimpleTestCase):
    """A line is his, short and true as far as code can tell, or the poster has none."""

    def settle(self, text, media=DUNE, names=("Dune: Part Two", "Heat")):
        """Return what the line becomes under a title among others on screen."""
        return why.settle(text, media, list(names), voice.marks_in(""))

    def test_a_line_is_lowercase_and_unquoted_with_no_full_stop(self):
        self.assertEqual(self.settle('"Gon and Killua make the world feel huge."', HEAT), "gon and killua make the world feel huge")

    def test_a_number_the_title_has_is_his_to_say_and_any_other_is_not(self):
        fahrenheit = {"title": "Fahrenheit 451"}
        self.assertEqual(self.settle("fahrenheit 451 burns slow", fahrenheit, ["Fahrenheit 451"]), "fahrenheit 451 burns slow")
        for line in ("it runs 3 hours", "six seasons of it"):
            with self.subTest(line=line):
                self.assertIsNone(self.settle(line, HEAT))

    def test_a_line_that_is_too_long_stock_praise_or_about_the_task_has_no_poster(self):
        for line in (
            "this one is the kind of thing that stays with you for days",
            "an extraordinarily unbelievably overwhelmingly cinematic experience",
            "a great pick for tonight",
            "the notes say it is gripping",
        ):
            with self.subTest(line=line):
                self.assertIsNone(self.settle(line, HEAT))

    def test_nothing_to_say_is_none_and_so_is_the_title_said_back(self):
        for text in (None, "", "null", "None", "n/a", 5, ["a"], "dune: part two"):
            with self.subTest(text=text):
                self.assertIsNone(self.settle(text))

    def test_half_a_title_the_app_lights_whole_is_a_miss(self):
        self.assertIsNone(self.settle("dune hits different in a cinema"))
        self.assertEqual(self.settle("dune: part two hits different"), "dune: part two hits different")


class LinesInTests(SimpleTestCase):
    """What the voice answered is read as one line for each title, or none."""

    def test_the_json_is_found_wherever_it_sits_and_what_is_missing_is_none(self):
        text = 'sure.\n{"lines": ["a", null]}\nhope that helps'
        self.assertEqual(why.lines_in(text, 3), ["a", None, None])
        self.assertEqual(why.lines_in('{"lines": ["a", "b", "c"]}', 2), ["a", "b"])

    def test_an_answer_that_is_not_the_lines_is_none_for_every_title(self):
        for text in ("", None, "no json here", '{"lines": "a"}', '{"other": []}', '{"lines": ["a",'):
            with self.subTest(text=text):
                self.assertEqual(why.lines_in(text, 2), [None, None])


class LinesForTests(SimpleTestCase):
    """One call for the set: a line that fails leaves only its own poster bare."""

    def lines(self, answer, rows=ROWS):
        with patch("ai.guide.why.ask", return_value=json.dumps({"lines": answer})):
            return why.lines_for(rows, "what should i watch")

    def test_a_line_that_fails_leaves_only_its_own_poster_without_one(self):
        lines = self.lines(["the bank job is the least of it", "a great pick for tonight", "hexed is a quiet one"])

        self.assertEqual(lines, ["the bank job is the least of it", None, "hexed is a quiet one"])

    def test_one_line_for_two_titles_says_nothing_of_either(self):
        lines = self.lines(["it gets under your skin", "it gets under your skin", "hexed is a quiet one"])

        self.assertEqual(lines, [None, None, "hexed is a quiet one"])

    def test_a_call_that_breaks_leaves_every_poster_without_one(self):
        with (
            patch("ai.guide.why.ask", side_effect=RuntimeError("boom")),
            self.assertLogs("ai.guide.why", "ERROR"),
        ):
            self.assertEqual(why.lines_for(ROWS), [None, None, None])

    def test_a_voice_that_is_down_or_runs_out_of_room_writes_nothing(self):
        for step in (lambda _messages: ModelError("down"), lambda _messages: Cut('{"lines": ["a", "b", "c"]}')):
            with self.subTest(), patch("ai.model_api.stream", Scripted(whys=[step])):
                self.assertEqual(why.lines_for(ROWS), [None, None, None])

    def test_the_voice_is_told_each_title_with_its_notes_and_how_far_to_trust_itself(self):
        messages = why.messages_for(ROWS, "what should i watch")

        ask = messages[-1]["content"]
        self.assertTrue(ask.startswith("what should i watch\n"))
        self.assertIn(f"1. {notes.about_title(HEAT)}. {why.KNOWS}", ask)
        self.assertIn(f"2. {notes.about_title(TENET)}. {why.KNOWS}. app note, mostly not worth saying: big this week.", ask)
        self.assertIn(f"3. {notes.about_title(HEXED)}. {why.TOO_NEW}", ask)
        self.assertEqual(messages[0]["content"][0]["text"], voice.VOICE)


class ViewTests(SimpleTestCase):
    """The posters as they go out, and as they end up."""

    VIEW = {"kind": "suggest", "suggestions": [{"media": HEAT, "why": "big this week"}, {"media": TENET, "why": ""}]}

    def test_the_posters_go_out_without_a_line_and_the_view_is_left_as_it_was(self):
        bare = why.bare(self.VIEW)

        self.assertEqual([row["why"] for row in bare["suggestions"]], [None, None])
        self.assertEqual([row["media"] for row in bare["suggestions"]], [HEAT, TENET])
        self.assertEqual(self.VIEW["suggestions"][0]["why"], "big this week")

    def test_the_lines_that_came_are_in_the_view_in_order(self):
        later = Future()
        later.set_result(["a line", None])

        ended = why.end(later, self.VIEW)

        self.assertEqual([row["why"] for row in ended["suggestions"]], ["a line", None])
        self.assertTrue(why.written(ended))

    def test_lines_that_are_late_or_none_leave_the_posters_bare(self):
        late, none = Future(), Future()
        none.set_result([None, None])

        with patch("ai.guide.why.JOIN_WAIT", 0.01):
            for later in (late, none):
                ended = why.end(later, self.VIEW)
                self.assertEqual([row["why"] for row in ended["suggestions"]], [None, None])
                self.assertFalse(why.written(ended))


class SuggestTurnTests(GuideTestCase):
    """A suggestion's posters go out bare, then again with his line under each."""

    def planned(self):
        """Plan four films that came out before this year."""
        for name in ("Alpha", "Bravo", "Charlie", "Delta"):
            self.movie(name.lower(), name, year=timezone.now().year - 1, status=Status.PLANNING.value)

    def suggest(self, whys):
        """Ask for something to watch, the voice answering the lines with ``whys``."""
        return self.say("what should i watch tonight", calls(tool_call("suggest", to="watch")), lines=("try alpha",), whys=whys)

    def test_the_posters_go_out_bare_then_again_with_his_line_for_each(self):
        self.planned()

        events = self.suggest([a_line_for_all_but_the_second])

        order = [kind for kind, _ in groupby(kinds_of(events))]
        self.assertEqual([kind for kind in order if kind in ("view", "line", "turn_done")], ["view", "line", "view", "turn_done"])
        first, second = (event["view"] for event in events if event["type"] == "view")
        self.assertEqual({row["why"] for row in first["suggestions"]}, {None})
        # The same posters in the same order, and now his line under each but one.
        self.assertEqual([row["media"] for row in second["suggestions"]], [row["media"] for row in first["suggestions"]])
        found = [row["why"] for row in second["suggestions"]]
        self.assertIsNone(found[1])
        self.assertEqual(len([line for line in found if line]), len(found) - 1)
        self.assertTrue(all(line.endswith("gets under your skin") for line in found if line))
        # What the turn ends with, and what is saved, is the posters with their lines.
        self.assertEqual(turn_of(events)["view"], second)
        self.assertEqual(Turn.objects.get().view, second)

    def test_the_voice_is_still_told_the_reasons_the_posters_went_out_without(self):
        self.planned()
        real = scene.Scene.suggest_view

        def with_reasons(this, entries):
            return real(this, [(summary, "big this week") for summary, _ in entries])

        with patch.object(scene.Scene, "suggest_view", with_reasons):
            events = self.suggest([a_line_for_all_but_the_second])

        first = next(event["view"] for event in events if event["type"] == "view")
        self.assertEqual({row["why"] for row in first["suggestions"]}, {None})
        self.assertIn("why: big this week", self.script.notes[0])
        self.assertIn("big this week", self.script.asked[0])

    def test_a_call_that_fails_leaves_the_posters_as_they_went_out_and_the_turn_ends(self):
        self.planned()

        events = self.suggest([])

        self.assertEqual(kinds_of(events).count("view"), 1)
        self.assertEqual(kinds_of(events)[-1], "turn_done")
        self.assertEqual({row["why"] for row in turn_of(events)["view"]["suggestions"]}, {None})
        self.assertEqual({row["why"] for row in Turn.objects.get().view["suggestions"]}, {None})

    def test_a_call_that_is_late_is_not_waited_for(self):
        self.planned()
        release = threading.Event()
        self.addCleanup(release.set)

        def late(_messages):
            release.wait(5)
            return "{}"

        with patch("ai.guide.why.JOIN_WAIT", 0.05):
            started = monotonic()
            events = self.suggest([late])

        self.assertLess(monotonic() - started, 3)
        self.assertEqual(kinds_of(events).count("view"), 1)
        self.assertEqual(kinds_of(events)[-1], "turn_done")

    def test_a_turn_that_suggests_nothing_asks_for_no_lines(self):
        events = self.say(
            "hi",
            calls(tool_call("answer", hold="nothing", facts="they said hi")),
            lines=("hey",),
            whys=[a_line_for_all_but_the_second],
        )

        self.assertEqual(kinds_of(events).count("view"), 0)
        self.assertEqual(self.script.asked, [])

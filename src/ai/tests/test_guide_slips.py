import json
from datetime import date, timedelta
from unittest.mock import patch

from ai.model_api import Reply
from ai.models import Turn
from ai.tests.guide_support import Scripted, calls, tool_call, turn_of, words
from ai.tests.test_guide import GuideTestCase
from ai.tests.test_guide_sets import found
from app.models import DiaryEntry
from lists.models import CustomList

TODAY = date(2026, 12, 3)
HEAT, SINNERS = "tmdb/movie/949", "tmdb/movie/1233413"


class ModelSlipTests(GuideTestCase):
    """What the model writes a little wrong is read, or goes back with the reason."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch("app.user_calendar.today", return_value=TODAY))
        self.heat = self.movie("949", "Heat", year=1995)
        # Sinners is only known by searching: Spine has no page of it yet.
        rows = {"heat": found("Heat", "949", 1995), "sinners": found("Sinners", "1233413", 2025)}
        votes = {("tmdb", "movie", row["ref"]["media_id"]): 9000 for row in rows.values()}
        self.enterContext(patch("ai.guide.toolset.search_titles", side_effect=lambda _context, query, _kind, **_: ([rows[query.lower()]], [], votes)))

    def refused(self, number=1):
        """Return the reasons the model had read by its round ``number``, from 0."""
        told = [json.loads(message["content"]) for message in self.script.rounds[number] if message["role"] == "tool"]
        return [result["error"] for result in told if "error" in result]

    def test_two_films_named_plainly_last_weekend_are_one_question_with_both_posters(self):
        plain = calls(tool_call("log", title="heat"), tool_call("log", title="sinners"))
        search = calls(tool_call("search", query="heat", type="movie"), tool_call("search", query="sinners", type="movie"))

        turn = turn_of(self.say("watched heat and sinners last weekend", plain, search, plain, lines=("saturday or sunday?",)))

        self.assertIn('"heat" isn\'t a title id', self.refused()[0])
        self.assertEqual([held["media"]["title"] for held in turn["view"]["titles"]], ["Heat", "Sinners"])
        self.assertEqual([reply["text"] for reply in turn["replies"]], ["saturday", "sunday"])
        self.assertIn("Heat and Sinners last weekend", self.script.notes[0])

        waiting = turn_of(self.send({"message": "sunday"}, Scripted()))

        self.assertEqual(waiting["state"], Turn.WAITING)
        self.assertEqual([post["item"]["media"]["ref"]["media_id"] for post in waiting["view"]["posts"]], ["949", "1233413"])
        self.tap(waiting)
        self.assertEqual({entry.consumed_at.date() for entry in DiaryEntry.objects.all()}, {date(2026, 11, 29)})

    def test_a_name_the_search_found_is_that_title(self):
        turn = turn_of(self.say("log heat 4", calls(tool_call("search", query="heat")), calls(tool_call("log", title="Heat", stars=4))))

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(Turn.objects.get(pk=turn["id"]).calls[0]["args"]["title"], HEAT)

    def test_a_log_of_nothing_goes_back_to_the_model(self):
        self.say("watched it last weekend", calls(tool_call("log", stars=4)), words("watched what"))

        self.assertEqual(self.refused(), ["title is required."])

    def test_a_day_in_words_is_the_day_it_was_when_he_showed_it(self):
        turn = turn_of(self.say("saw heat yesterday", calls(tool_call("log", title=HEAT, date="yesterday"))))

        with patch("app.user_calendar.today", return_value=TODAY + timedelta(days=1)):
            self.tap(turn)

        self.assertEqual(DiaryEntry.objects.get().consumed_at.date(), TODAY - timedelta(days=1))

    def test_arguments_that_are_not_an_object_go_back_and_the_others_wait(self):
        odd = {"id": "call_odd", "type": "function", "function": {"name": "rate", "arguments": "[4]"}}
        both = lambda _messages: Reply(model="fake", tool_calls=[odd, tool_call("log", title=HEAT)])  # noqa: E731

        turn = turn_of(self.say("log heat and rate it 4", both, words("hm")))

        self.assertIn("a valid JSON object", self.refused()[0])
        self.assertIn("because rate failed", self.refused()[1])
        self.assertEqual(turn["state"], Turn.ANSWERED)

    def test_an_episode_with_no_season_goes_back_from_a_list_too(self):
        crime = CustomList.objects.create(owner=self.user, name="Crime")

        self.say("add episode 3 to crime", calls(tool_call("add_to_list", list_id=crime.pk, title="tmdb/tv/1396", episode=3)), words("which season"))

        self.assertIn("An episode needs its season too", self.refused()[0])

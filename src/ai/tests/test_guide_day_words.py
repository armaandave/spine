from datetime import UTC, date, datetime
from unittest.mock import MagicMock, patch

from celery.app.task import Task
from django.test import SimpleTestCase

from ai.guide import days, prefetch
from ai.models import Turn
from ai.tests.guide_support import Scripted, calls, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from app.models import DiaryEntry

# A thursday.
TODAY = date(2026, 12, 3)
HEAT = "tmdb/movie/949"
FRIDAY = "tmdb/movie/4488"


class AboutTheTitleTests(SimpleTestCase):
    """A day counts in the words about the title, and nowhere else in a message."""

    def phrase(self, said, name):
        """Return the words that point toward a day, if they do and name none."""
        found = days.vague(days.about(said, [name]), TODAY)
        return found and found.phrase

    def test_a_day_beside_the_title_or_alone_is_when_they_watched_it(self):
        for said, name in (
            ("watched heat last weekend", "Heat"),
            ("heat 4.5, last weekend", "Heat"),
            ("last weekend i saw heat with my mom. loved it", "Heat"),
            ("heat, 4 stars. saw it last weekend", "Heat"),
            ("watched arival last weekend", "Arrival"),
            ("dr. strangelove last weekend", "Dr. Strangelove"),
            ("mission: impossible last weekend, 4", "Mission: Impossible"),
            ("dune last weekend", "Dune: Part Two"),
        ):
            with self.subTest(said=said):
                self.assertEqual(self.phrase(said, name), "last weekend")

    def test_a_day_of_something_else_is_not(self):
        for said, name in (
            ("log heat 4.5 stars, it made me think of someone i knew years ago", "Heat"),
            ("log heat, better than anything i saw last year", "Heat"),
            ("log heat for the first time since last month", "Heat"),
            ("log heat. last week was awful", "Heat"),
            ("log last week tonight", "Last Week Tonight with John Oliver"),
            ("log heat on november 3, my first last year was better", "Heat"),
            ("watched heat in october 4 stars, on the 3rd", "Heat"),
        ):
            with self.subTest(said=said):
                self.assertIsNone(self.phrase(said, name))

    def test_a_title_named_for_a_day_names_none(self):
        self.assertIsNone(days.pointed(days.about("give friday the 13th 4 stars", ["Friday the 13th"]), TODAY))
        self.assertIsNone(days.pointed(days.about("heart friday 13th", ["Friday the 13th"]), TODAY))
        self.assertEqual(days.pointed(days.about("saw last night in soho last night", ["Last Night in Soho"]), TODAY), date(2026, 12, 2))

    def test_a_name_that_is_a_day_is_not_searched_for_half_of_it(self):
        self.assertIsNone(prefetch.plan("log last week tonight", TODAY))
        self.assertIsNone(prefetch.plan("log friday", TODAY), "a day alone is about what they were talking about")
        self.assertEqual(prefetch.plan("log last night in soho", TODAY).args, {"query": "last night in soho"})


class DayOfALogTests(GuideTestCase):
    """The day the model read stands, unless their words say it was a guess."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch.object(Task, "apply_async", MagicMock()))
        self.enterContext(patch("app.user_calendar.today", return_value=TODAY))
        self.movie("949", "Heat", year=1995)
        self.friday = self.movie("4488", "Friday the 13th", year=1980)

    def calls_after(self, said, *logs):
        """Say it while the model makes these logs; return the turn and their dates."""
        turn = turn_of(self.say(said, calls(*logs), lines=("which day?",)))
        kept = Turn.objects.get(pk=turn["id"])
        return turn, [call["args"].get("date") for call in kept.calls or kept.trace["day"]["calls"]]

    def test_a_date_these_words_cannot_mean_is_theirs(self):
        turn, dates = self.calls_after("watched heat the third of september with someone i met last month", tool_call("log", title=HEAT, date="2026-09-03"))

        self.assertEqual((turn["state"], dates), (Turn.WAITING, ["2026-09-03"]))

    def test_words_they_want_kept_as_a_review_do_not_ask(self):
        review = "saw it years ago and it holds up"

        turn, _ = self.calls_after(f"log heat, {review}", tool_call("log", title=HEAT, review=review))

        self.assertEqual(turn["state"], Turn.WAITING)

    def test_only_the_log_whose_day_is_open_waits_for_it(self):
        _, dates = self.calls_after(
            "heat on sept third of 2025 and friday the 13th last weekend",
            tool_call("log", title=HEAT, date="2025-09-03"),
            tool_call("log", title=FRIDAY),
        )
        self.assertEqual(dates, ["2025-09-03", None])

        answered = turn_of(self.send({"message": "sunday"}, Scripted()))

        self.assertEqual([call["args"]["date"] for call in Turn.objects.get(pk=answered["id"]).calls], ["2025-09-03", "2026-11-29"])

    def test_a_day_tapped_after_midnight_is_the_day_it_said(self):
        sunday, monday = date(2026, 12, 6), date(2026, 12, 7)
        with patch("app.user_calendar.today", return_value=sunday):
            asked, _ = self.calls_after("watched heat this weekend", tool_call("log", title=HEAT))
        self.assertEqual([reply["text"] for reply in asked["replies"]], ["yesterday", "today"])

        with patch("app.user_calendar.today", return_value=monday):
            turn = turn_of(self.send({"message": "yesterday"}, Scripted()))

        self.assertEqual(Turn.objects.get(pk=turn["id"]).calls[0]["args"]["date"], "2026-12-05")

    def test_a_title_named_for_a_day_is_edited_where_the_model_said(self):
        march = DiaryEntry.objects.create(user=self.user, item=self.friday, consumed_at=datetime(2026, 3, 2, tzinfo=UTC), rating=6)

        turn = turn_of(self.say("give friday the 13th 4 stars", calls(tool_call("edit_log", log_id=march.pk, stars=4))))

        self.assertEqual([call["tool"] for call in Turn.objects.get(pk=turn["id"]).calls], ["edit_log"])
        self.assertEqual([reply["text"] for reply in turn["replies"]], ["new log", "never mind"])

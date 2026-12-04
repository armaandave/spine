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
YESTERDAY, SATURDAY, SUNDAY = date(2026, 12, 2), date(2026, 11, 28), date(2026, 11, 29)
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


class OpenDayTests(SimpleTestCase):
    """A log's day is open when their words for its title only point toward one."""

    RINGS = "The Lord of the Rings: The Fellowship of the Ring"

    def left_open(self, said, name, *others, day=None):
        """Return the words that leave the day open, given the one the model chose."""
        found = days.left_open(said, [name], others, day, TODAY)
        return found and found.phrase

    def test_a_day_they_only_pointed_at_is_never_todays_or_the_models_guess(self):
        for said, name in (
            ("heat last weekend", "Heat"),
            ("death weekend last weekend, loved it", "Death Becomes Her"),
            ("lotr last weekend", self.RINGS),
            ("so last weekend me and jess finally put on lotr, 5 stars", self.RINGS),
            ("saw weekend last weekend", "Weekend"),
        ):
            for day in (None, TODAY, SATURDAY):
                with self.subTest(said=said, day=day):
                    self.assertEqual(self.left_open(said, name, day=day), "last weekend")

    def test_each_title_has_its_own_day(self):
        for said, name, other, day, phrase in (
            ("lotr last weekend, heat yesterday", self.RINGS, "Heat", None, "last weekend"),
            ("lotr last weekend, heat yesterday", "Heat", self.RINGS, YESTERDAY, None),
            ("saw heat today and sinners last weekend", "Heat", "Sinners", TODAY, None),
            ("saw heat today and sinners last weekend", "Sinners", "Heat", TODAY, "last weekend"),
            ("yesterday i saw heat and last weekend sinners", "Heat", "Sinners", YESTERDAY, None),
            ("yesterday i saw heat and last weekend sinners", "Sinners", "Heat", None, "last weekend"),
            ("heat 4, sinners 3.5, both last weekend", "Heat", "Sinners", None, "last weekend"),
            ("last weekend i saw heat and sinners", "Sinners", "Heat", None, "last weekend"),
        ):
            with self.subTest(said=said, name=name):
                self.assertEqual(self.left_open(said, name, other, day=day), phrase)

    def test_a_day_of_something_else_leaves_none_open(self):
        for said in ("log lotr. last week was awful", "log lotr today. my brother visited last weekend", "log lotr, better than anything i saw last year"):
            with self.subTest(said=said):
                self.assertIsNone(self.left_open(said, self.RINGS))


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

    def test_a_day_of_one_title_does_not_settle_anothers(self):
        _, dates = self.calls_after(
            "heat yesterday and the jason one last weekend",
            tool_call("log", title=HEAT, date="2026-12-02"),
            tool_call("log", title=FRIDAY),
        )

        self.assertEqual(dates, ["2026-12-02", None])

    def test_one_day_is_asked_at_a_time_and_the_other_is_the_last_it_could_be(self):
        turn, dates = self.calls_after(
            "heat last weekend and friday the 13th the other night",
            tool_call("log", title=HEAT),
            tool_call("log", title=FRIDAY, date="2026-12-03"),
        )

        self.assertEqual([reply["text"] for reply in turn["replies"]], ["saturday", "sunday"])
        self.assertEqual(dates, [None, "2026-12-01"])

    def test_the_day_they_gave_a_title_stands_until_something_comes_of_it(self):
        self.say("heat last weekend, the pacino one", calls(tool_call("answer", hold="nothing", facts="can't find it")))

        _, dates = self.calls_after("heat, from 1995", tool_call("log", title=HEAT))
        self.assertEqual(dates, [None], "it is asked")

        for said in ("just log heat", "idk, last weekend sometime"):
            turn, dates = self.calls_after(said, tool_call("log", title=HEAT))
            self.assertEqual((turn["state"], dates), (Turn.WAITING, ["2026-11-29"]), "it was asked already, and is never today")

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

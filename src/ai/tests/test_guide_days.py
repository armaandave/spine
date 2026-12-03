from datetime import date
from unittest.mock import patch

from django.test import SimpleTestCase

from ai.guide import days, prefetch
from ai.model_api import Reply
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
from app.models import DiaryEntry

# A thursday.
TODAY = date(2026, 12, 3)
SUNDAY = date(2026, 12, 6)
FILM = "tmdb/movie/8994"


def log_picked(messages):
    """Return the model step that logs the title their pick chose."""
    return Reply(model="fake", tool_calls=[tool_call("log", title=last_result(messages)["picked"]["title"])])


def offered(said, today=TODAY):
    """Return the days and the labels he offers for these words, or None."""
    found = days.vague(said, today)
    return None if found is None else (found.days, found.labels)


class VagueDaysTests(SimpleTestCase):
    """Words that only point toward a day are asked about, with the likeliest days."""

    def test_the_weekend_that_just_ended_is_two_days(self):
        self.assertEqual(offered("watched heat last weekend"), ([date(2026, 11, 28), date(2026, 11, 29)], ["saturday", "sunday"]))
        self.assertEqual(offered("saw it over the weekend"), ([date(2026, 11, 28), date(2026, 11, 29)], ["saturday", "sunday"]))

    def test_last_weekend_said_on_a_sunday_is_the_one_before_this_one(self):
        self.assertEqual(offered("watched heat last weekend", SUNDAY)[0], [date(2026, 11, 28), date(2026, 11, 29)])

    def test_this_weekend_is_only_asked_once_it_has_begun(self):
        self.assertIsNone(offered("watched heat this weekend"))
        self.assertEqual(offered("watched heat this weekend", SUNDAY), ([date(2026, 12, 5), SUNDAY], ["yesterday", "today"]))

    def test_the_other_night_and_a_few_days_ago_are_the_nights_before_last(self):
        expected = ([date(2026, 11, 29), date(2026, 11, 30), date(2026, 12, 1)], ["sunday", "monday", "tuesday"])

        self.assertEqual(offered("watched heat the other night"), expected)
        self.assertEqual(offered("watched heat a few days ago"), expected)
        self.assertEqual(offered("watched heat a couple of days ago"), expected)

    def test_earlier_this_week_is_the_days_of_this_week_so_far(self):
        self.assertEqual(offered("watched heat earlier this week"), ([date(2026, 11, 30), date(2026, 12, 1), date(2026, 12, 2)], ["monday", "tuesday", "yesterday"]))

    def test_last_week_is_its_friday_saturday_and_sunday(self):
        self.assertEqual(offered("watched heat last week"), ([date(2026, 11, 27), date(2026, 11, 28), date(2026, 11, 29)], ["friday", "saturday", "sunday"]))

    def test_a_week_ago_is_that_day_and_the_ones_either_side(self):
        self.assertEqual(offered("watched heat a week ago"), ([date(2026, 11, 25), date(2026, 11, 26), date(2026, 11, 27)], ["nov 25", "nov 26", "friday"]))

    def test_a_month_is_spread_across_it(self):
        self.assertEqual(offered("watched heat last month"), ([date(2026, 11, 5), date(2026, 11, 15), date(2026, 11, 25)], ["nov 5", "nov 15", "nov 25"]))
        self.assertEqual(offered("watched heat in october"), ([date(2026, 10, 5), date(2026, 10, 15), date(2026, 10, 25)], ["oct 5", "oct 15", "oct 25"]))
        self.assertEqual(offered("watched heat in oct")[0][0], date(2026, 10, 5))

    def test_a_month_that_has_not_come_this_year_is_last_years(self):
        self.assertEqual(offered("watched heat in june")[0][0], date(2026, 6, 5))
        self.assertEqual(offered("watched heat in june", date(2026, 3, 3))[0][0], date(2025, 6, 5))

    def test_a_holiday_is_its_days(self):
        expected = ([date(2026, 11, 26), date(2026, 11, 27), date(2026, 11, 28)], ["nov 26", "friday", "saturday"])

        self.assertEqual(offered("watched heat over thanksgiving"), expected)
        self.assertEqual(offered("watched heat over the break"), expected)
        self.assertEqual(offered("watched heat over christmas")[0], [date(2025, 12, 24), date(2025, 12, 25), date(2025, 12, 26)])

    def test_the_break_after_christmas_is_the_days_after_it(self):
        self.assertEqual(offered("watched heat over the break", date(2027, 1, 4))[0], [date(2026, 12, 26), date(2026, 12, 27), date(2026, 12, 28)])

    def test_a_year_is_three_days_in_it(self):
        self.assertEqual(offered("watched heat last year")[1], ["mar 15", "jul 15", "nov 15"])

    def test_a_day_they_name_is_never_asked(self):
        for said in ("yesterday", "last night", "on tuesday", "3 days ago", "two days ago", "on thanksgiving", "today", "the night before last"):
            with self.subTest(said=said):
                self.assertIsNone(days.vague(f"watched heat {said}", TODAY))

    def test_nothing_pointing_at_a_day_is_nothing(self):
        self.assertIsNone(days.vague("watched heat", TODAY))
        self.assertIsNone(days.vague("heat was great, 4 stars", TODAY))

    def test_a_day_named_with_a_vague_one_is_the_named_day(self):
        self.assertEqual(days.pointed("watched heat three days ago", TODAY), date(2026, 11, 30))
        self.assertEqual(days.pointed("watched heat on thanksgiving", TODAY), date(2026, 11, 26))
        self.assertEqual(days.pointed("watched heat the day before yesterday", TODAY), date(2026, 12, 1))
        self.assertIsNone(days.pointed("watched heat last weekend", TODAY))

    def test_the_vague_words_are_taken_out_of_what_they_said(self):
        rest, found = days.split_off("watched death becomes her last weekend", TODAY)

        self.assertEqual(rest, "watched death becomes her")
        self.assertEqual(found.phrase, "last weekend")
        self.assertEqual(days.split_off("watched heat", TODAY), ("watched heat", None))


class LooseWeekTests(SimpleTestCase):
    """A week said in a question about the diary is the days it stands for."""

    def stretch(self, said, today=TODAY):
        found = days.loose_week(said, today)
        return found and (found.first.isoformat(), found.last.isoformat(), found.loose)

    def test_last_week_is_monday_to_sunday_before_this_one(self):
        self.assertEqual(self.stretch("what did i watch last week"), ("2026-11-23", "2026-11-29", True))
        self.assertEqual(self.stretch("what did i watch last week", date(2026, 11, 30)), ("2026-11-23", "2026-11-29", True))
        self.assertEqual(self.stretch("what did i watch last week", date(2026, 12, 6)), ("2026-11-23", "2026-11-29", True))

    def test_this_week_is_monday_to_today(self):
        self.assertEqual(self.stretch("what did i play this week"), ("2026-11-30", "2026-12-03", True))
        self.assertEqual(self.stretch("what did i play this week", date(2026, 11, 30)), ("2026-11-30", "2026-11-30", True))

    def test_the_past_week_is_the_last_seven_days_and_is_not_loose(self):
        self.assertEqual(self.stretch("anything good the past week"), ("2026-11-27", "2026-12-03", False))

    def test_other_words_are_no_week(self):
        for said in ("what did i watch last weekend", "the last week of october", "last month", "what did i watch", "weekly"):
            with self.subTest(said=said):
                self.assertIsNone(self.stretch(said))


class AnsweredDayTests(SimpleTestCase):
    """What they tap or type for "which day?" is read as that day."""

    WEEKEND = [date(2026, 11, 28), date(2026, 11, 29)]

    def answer(self, said, shown=None):
        return days.answered(said, self.WEEKEND if shown is None else shown, TODAY)

    def test_the_name_on_a_reply_is_its_day(self):
        self.assertEqual(self.answer("saturday"), date(2026, 11, 28))
        self.assertEqual(self.answer("Sunday."), date(2026, 11, 29))

    def test_a_day_said_another_way_is_still_a_day(self):
        for said, expected in (
            ("the 28th", date(2026, 11, 28)),
            ("28", date(2026, 11, 28)),
            ("it was sunday", date(2026, 11, 29)),
            ("nov 29", date(2026, 11, 29)),
            ("november 28", date(2026, 11, 28)),
            ("11/29", date(2026, 11, 29)),
            ("yesterday", date(2026, 12, 2)),
            ("last night", date(2026, 12, 2)),
            ("tuesday", date(2026, 12, 1)),
            ("the 14th", date(2026, 11, 14)),
            ("oct 5", date(2026, 10, 5)),
            ("2 days ago", date(2026, 12, 1)),
        ):
            with self.subTest(said=said):
                self.assertEqual(self.answer(said), expected)

    def test_a_reply_for_an_older_day_is_that_day_not_the_latest_with_its_name(self):
        shown = [date(2026, 11, 5), date(2026, 11, 15), date(2026, 11, 25)]

        self.assertEqual(self.answer("nov 15", shown), date(2026, 11, 15))
        self.assertEqual(self.answer("the 15th", shown), date(2026, 11, 15))

    def test_anything_else_is_a_message_of_its_own(self):
        for said in ("never mind", "watched heat last night too", "also saturday please remind me", "what should i watch", "4 stars", ""):
            with self.subTest(said=said):
                self.assertIsNone(self.answer(said))

    def test_a_day_that_is_not_a_date_is_not_a_day(self):
        self.assertIsNone(self.answer("feb 30"))


class PlainMessageTests(SimpleTestCase):
    """A plain log is planned without the words that only point toward a day."""

    def test_the_title_is_searched_without_them(self):
        plan = prefetch.plan("watched death becomes her last weekend", TODAY)

        self.assertEqual(plan.args, {"query": "death becomes her"})
        self.assertIsNotNone(plan.log)

    def test_a_question_about_a_title_keeps_its_words(self):
        plan = prefetch.plan("did i watch heat last weekend", TODAY)

        self.assertEqual(plan.args, {"query": "heat last weekend"})


class WhichDayTests(GuideTestCase):
    """A day they only pointed at is asked, with the title in view, before any check."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch("app.user_calendar.today", return_value=TODAY))
        self.film = self.movie("8994", "Death Becomes Her", year=1992)

    def ask_the_day(self, text="watched death becomes her last weekend", **arguments):
        """Say it, with the model logging the film as it would; return the turn."""
        return turn_of(self.say(text, calls(tool_call("log", title=FILM, **arguments)), lines=("saturday or sunday?",)))

    def test_he_asks_which_day_and_holds_the_title(self):
        turn = self.ask_the_day()

        self.assertEqual(turn["state"], Turn.ANSWERED)
        self.assertEqual(turn["view"]["kind"], "title")
        self.assertEqual(turn["view"]["title"]["media"]["title"], "Death Becomes Her")
        self.assertEqual([reply["text"] for reply in turn["replies"]], ["saturday", "sunday"])
        self.assertEqual(turn["line"], "saturday or sunday?")
        self.assertFalse(DiaryEntry.objects.exists())

    def test_the_note_to_his_voice_says_what_he_needs_to_know(self):
        self.ask_the_day()

        note = self.script.notes[0]

        self.assertIn("Death Becomes Her last weekend", note)
        self.assertIn("saturday (November 28) or sunday (November 29)", note)

    def test_the_day_the_model_guessed_is_not_kept(self):
        turn = self.ask_the_day(date="2026-11-29")

        self.assertEqual([reply["text"] for reply in turn["replies"]], ["saturday", "sunday"])
        held = Turn.objects.get(pk=turn["id"]).trace["day"]
        self.assertNotIn("date", held["calls"][0]["args"])

    def test_the_day_they_tap_is_proposed_with_the_check_and_no_model_call(self):
        self.ask_the_day(stars=4)

        script = Scripted()
        turn = turn_of(self.send({"message": "saturday"}, script))

        self.assertEqual(script.rounds, [], "the model isn't asked: the day was all it needed")
        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["view"]["kind"], "posts")
        draft = turn["view"]["posts"][0]["item"]
        self.assertEqual(draft["media"]["title"], "Death Becomes Her")
        proposed = Turn.objects.get(pk=turn["id"]).calls[0]["args"]
        self.assertEqual((proposed["date"], proposed["stars"]), ("2026-11-28", 4))
        self.assertFalse(DiaryEntry.objects.exists())

    def test_the_check_after_the_day_saves_the_log_on_that_day(self):
        self.ask_the_day()
        waiting = turn_of(self.send({"message": "sunday"}, Scripted()))

        self.tap(waiting)

        entry = DiaryEntry.objects.get()
        self.assertEqual(entry.item_id, self.film.pk)
        self.assertEqual(entry.consumed_at.date(), date(2026, 11, 29))

    def test_a_day_typed_another_way_is_the_day(self):
        self.ask_the_day()

        turn = turn_of(self.send({"message": "the 28th"}, Scripted()))

        self.assertEqual(Turn.objects.get(pk=turn["id"]).calls[0]["args"]["date"], "2026-11-28")

    def test_words_that_are_not_a_day_go_to_the_model(self):
        self.ask_the_day()

        script = Scripted(words("fine"), lines=("fine",))
        turn = turn_of(self.send({"message": "actually never mind"}, script))

        self.assertEqual(len(script.rounds), 1)
        self.assertEqual(turn["state"], Turn.ANSWERED)

    def test_only_the_very_next_message_answers_the_question(self):
        self.ask_the_day()
        self.send({"message": "actually never mind"}, Scripted(words("fine"), lines=("fine",)))

        script = Scripted(words("which one?"), lines=("which one?",))
        turn_of(self.send({"message": "saturday"}, script))

        self.assertEqual(len(script.rounds), 1, "a later 'saturday' is a message of its own")

    def test_a_day_they_name_is_proposed_at_once(self):
        turn = self.ask_the_day(text="watched death becomes her last night", date="2026-12-02")

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(Turn.objects.get(pk=turn["id"]).calls[0]["args"]["date"], "2026-12-02")

    def test_a_pick_goes_on_with_the_day_they_first_pointed_at(self):
        self.movie("438631", "Dune", year=2021)
        self.movie("841", "Dune", year=1984)
        options = [{"title": "tmdb/movie/438631"}, {"title": "tmdb/movie/841"}]
        asked = turn_of(self.say("watched dune last weekend", calls(tool_call("ask", question="Which Dune?", options=options)), lines=("which one?",)))

        script = Scripted(log_picked, lines=("saturday or sunday?",))
        turn = turn_of(self.send({"turn": asked["id"], "pick": 1}, script))

        self.assertEqual(turn["state"], Turn.ANSWERED)
        self.assertEqual([reply["text"] for reply in turn["replies"]], ["saturday", "sunday"])
        self.assertEqual(turn["view"]["title"]["media"]["title"], "Dune")

    def test_a_change_that_is_not_a_log_is_not_asked_about(self):
        turn = turn_of(self.say("rate death becomes her 4 last weekend", calls(tool_call("rate", title=FILM, stars=4))))

        self.assertEqual(turn["state"], Turn.WAITING)

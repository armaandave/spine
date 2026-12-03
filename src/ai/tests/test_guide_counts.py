from datetime import UTC, date, datetime
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.test import SimpleTestCase, TestCase

from ai.guide import counts, facts, voice
from ai.model_api import Reply
from ai.models import Turn
from ai.tests.guide_support import calls, last_result, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from api.services import stats_scope
from app.models import DiaryEntry, Item, MediaTypes, Movie, Sources, Status

TODAY = date(2026, 12, 3)


def log(user, name, day, stars=None, *, media_id):
    """Make a film they finished on a day, with the stars they gave it (or none)."""
    item = Item.objects.filter(media_type=MediaTypes.MOVIE.value, title=name).first()
    if item is None:
        item = Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            media_id=str(media_id),
            title=name,
            release_year=2020,
        )
        Movie.objects.create(user=user, item=item, status=Status.COMPLETED.value)
    rating = None if stars is None else stars * 2
    when = datetime(day.year, day.month, day.day, 12, tzinfo=UTC)
    DiaryEntry.objects.create(user=user, item=item, consumed_at=when, rating=rating)
    return item


def make_year(user):
    """Give them 6 films this year (november the biggest) and 3 by now last year."""
    number = iter(range(1, 100))

    def film(name, day, stars=None):
        return log(user, name, day, stars, media_id=next(number))

    # November: three films, and Film A twice, once with five stars.
    film("Film A", date(2026, 11, 4), stars=5)
    film("Film A", date(2026, 11, 18), stars=4)
    film("Film B", date(2026, 11, 10), stars=3)
    film("Film C", date(2026, 11, 22))
    # The latest, and the rest of the year.
    film("Film D", date(2026, 12, 1))
    film("Film E", date(2026, 10, 5))
    film("Film F", date(2026, 3, 9))
    # Last year: three before this date, one after it.
    film("Film G", date(2025, 2, 1))
    film("Film H", date(2025, 6, 6))
    film("Film I", date(2025, 11, 30))
    film("Film J", date(2025, 12, 20))


def scope_of(user, start="2026-01-01", end="2026-12-03"):
    """Return the scope a count of their films in two days reads."""
    return stats_scope.build_scope(user, user, {"media_type": "movie", "start_date": start, "end_date": end})


class CountedFactsTests(TestCase):
    """A count's facts are read from the rows Stats counts, so each one is true."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="counts-user", password="strong-password-123")
        make_year(self.user)

    def read(self, start="2026-01-01", end="2026-12-03"):
        scope = scope_of(self.user, start, end)
        total = scope.titles.count()
        return counts.read(scope, total, date.fromisoformat(start), date.fromisoformat(end), TODAY)

    def test_the_year_so_far_says_its_biggest_month_pace_stars_latest_and_most_logged(self):
        counted = self.read()

        self.assertEqual(
            counted.notes,
            [
                "november was their biggest month, with 3.",
                "3 ahead of this date last year, when it was 3.",
                "1 of them got five stars.",
                "the latest was film d, earlier this week.",
                "they logged film a 2 times, more than anything else.",
            ],
        )

    def test_the_months_with_titles_are_counted_for_a_stretch_short_enough_to_read(self):
        counted = self.read()

        self.assertEqual(counted.by_month, {"2026-03": 1, "2026-10": 1, "2026-11": 3, "2026-12": 1})
        self.assertEqual((counted.months, counted.all_time), (4, False))

    def test_all_of_time_has_no_pace_and_is_marked(self):
        scope = stats_scope.build_scope(self.user, self.user, {"media_type": "movie", "start_date": "all", "end_date": "all"})
        counted = counts.read(scope, scope.titles.count(), None, None, TODAY)

        self.assertTrue(counted.all_time)
        self.assertFalse([note for note in counted.notes if "last year" in note])

    def test_a_stretch_that_is_not_this_year_so_far_has_no_pace(self):
        counted = self.read(start="2026-11-01", end="2026-11-30")

        self.assertFalse([note for note in counted.notes if "last year" in note])
        self.assertEqual(counted.by_month, {"2026-11": 3})

    def test_a_single_month_has_no_biggest_month(self):
        counted = self.read(start="2026-11-01", end="2026-11-30")

        self.assertFalse([note for note in counted.notes if "biggest month" in note])

    def test_a_year_with_nothing_to_compare_to_says_nothing_of_pace(self):
        scope = scope_of(self.user, "2026-01-01", "2026-12-03")
        # The same count a year earlier is of nothing.
        with patch("ai.guide.counts.titles_in", return_value=set()):
            counted = counts.read(scope, 7, date(2026, 1, 1), date(2026, 12, 3), TODAY)

        self.assertFalse([note for note in counted.notes if "last year" in note])

    def test_pace_says_ahead_behind_or_the_same(self):
        scope = scope_of(self.user)
        for before, said in (
            (3, "4 ahead of this date last year, when it was 3."),
            (9, "2 behind this date last year, when it was 9."),
            (7, "the same as at this date last year, 7."),
        ):
            with self.subTest(before=before), patch("ai.guide.counts.titles_in", return_value=set(range(before))):
                self.assertEqual(counts.pace(scope, 7, date(2026, 1, 1), TODAY, TODAY), [said])

    def test_a_title_logged_once_has_no_most_logged(self):
        scope = scope_of(self.user, start="2026-12-01", end="2026-12-03")

        self.assertEqual(counts.most_logged(scope), [])

    def test_a_year_back_survives_a_leap_day(self):
        self.assertEqual(counts.a_year_back(date(2028, 2, 29)), date(2027, 2, 28))
        self.assertEqual(counts.a_year_back(TODAY), date(2025, 12, 3))


class BiggestMonthTests(SimpleTestCase):
    """The biggest month is said only when true: months that tie are named together."""

    @staticmethod
    def months(*sizes):
        """Return the titles of the months of 2026 from march on, ``sizes`` in each."""
        return {(2026, 3 + number): set(range(number * 100, number * 100 + size)) for number, size in enumerate(sizes)}

    def test_one_month_ahead_of_the_rest_is_the_biggest(self):
        self.assertEqual(counts.biggest_month(self.months(2, 5, 3), TODAY), ["april was their biggest month, with 5."])

    def test_months_that_share_the_most_are_named_together(self):
        self.assertEqual(
            counts.biggest_month(self.months(4, 2, 4), TODAY),
            ["march and may tied for their biggest month, with 4 each."],
        )
        self.assertEqual(
            counts.biggest_month(self.months(4, 4, 4, 1), TODAY),
            ["march, april and may tied for their biggest month, with 4 each."],
        )

    def test_four_months_that_share_the_most_is_no_month_standing_out(self):
        self.assertEqual(counts.biggest_month(self.months(4, 4, 4, 4), TODAY), [])

    def test_a_month_of_another_year_says_its_year(self):
        months = {(2025, 3): {1, 2, 3}, (2026, 4): {4}}

        self.assertEqual(counts.biggest_month(months, TODAY), ["march 2025 was their biggest month, with 3."])

    def test_a_biggest_month_with_too_few_titles_or_nothing_to_compare_is_not_said(self):
        self.assertEqual(counts.biggest_month(self.months(2, 1), TODAY), [])
        self.assertEqual(counts.biggest_month(self.months(5), TODAY), [])


class SinceTests(SimpleTestCase):
    """How long ago something was, in the words the voice may say."""

    def test_the_words_by_how_long_ago(self):
        self.assertEqual(facts.since(TODAY, TODAY), "today")
        self.assertEqual(facts.since(date(2026, 12, 2), TODAY), "yesterday")
        self.assertEqual(facts.since(date(2026, 12, 1), TODAY), "earlier this week")
        self.assertEqual(facts.since(date(2026, 11, 20), TODAY), "a few weeks ago")
        self.assertEqual(facts.since(date(2026, 3, 9), TODAY), "in march")


class StockPraiseTests(SimpleTestCase):
    """A line that would be true of anybody is found, and its clause is cut."""

    BAD = (
        "thats a real watching habit",
        "great choice",
        "solid pick",
        "quite the list",
        "150 films this year, thats a real watching habit",
        "nice one",
        "good choice",
        "thats a lot of films",
        "you clearly love movies",
        "impressive",
        "great taste",
        "love that for you",
        "a solid list",
        "oh nice one, enjoy",
        "thats a lot of shows",
        "so many films",
        "keep it up",
        "solid year of watching",
        "good taste",
        "nice work",
        "what a lot of books",
    )
    GOOD = (
        "i wouldve followed maximus anywhere after that first battle",
        "the teacup scene still freaks me out",
        "150 films. november alone was 31",
        "watch heat yo, its been in your watchlist forever",
        "which one? guessing the book, since youve been reading it",
        "yeah fair that animation is so crazy",
        "oh youre in for it, dont look anything up",
        "finally, you think walt got what he deserved?",
        "5 stars is cool, but you only gave arrival 3 stars?? thats crazy",
        "i guess, but interstellar was mid too?",
        "lost in translation, it feels like 3am in a city you dont know",
        "yesterday, right?",
        "which dune?",
        "a lot of boss fights in that one",
        "150, and last year was 118 by now",
        "that one is good for a rainy night",
        "great scene in the middle though",
        "the good ending is worth the wait",
        "nice try margit",
    )

    def test_stock_praise_is_found(self):
        for line in self.BAD:
            with self.subTest(line=line):
                self.assertTrue(voice.generic(line))

    def test_a_line_with_something_of_its_own_is_never_found(self):
        for line in self.GOOD:
            with self.subTest(line=line):
                self.assertEqual(voice.generic(line), "")

    def test_only_the_clause_of_praise_is_cut(self):
        self.assertEqual(voice.without_generic("150 films this year, thats a real watching habit"), "150 films this year")
        self.assertEqual(voice.without_generic("thats a real watching habit. 150 films, november was 31"), "150 films, november was 31")
        self.assertEqual(voice.without_generic("great choice"), "")
        self.assertEqual(voice.without_generic("150 films. november alone was 31"), "150 films. november alone was 31")


class CountTurnTests(GuideTestCase):
    """A count turn hands the voice something true, and the replies lead on from it."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch("app.user_calendar.today", return_value=TODAY))
        make_year(self.user)

    def answer(self, *lines):
        """Ask how many films this year: the model shows the wall, the voice speaks."""
        return self.say(
            "how many films this year",
            calls(tool_call("count", type="movie", **{"from": "2026-01-01"})),
            lambda messages: Reply(
                model="fake",
                tool_calls=[tool_call("answer", hold="wall", result=last_result(messages)["result"], heading="films this year", facts="6 films")],
            ),
            lines=lines,
        )

    def test_the_voice_is_handed_the_true_things_and_the_replies_lead_somewhere(self):
        events = self.answer("6 films. november alone was 3")
        turn = turn_of(events)

        self.assertEqual(turn["state"], Turn.ANSWERED)
        self.assertEqual(turn["line"], "6 films. november alone was 3")
        self.assertIn("put one of these true things next to the number", self.script.notes[0])
        self.assertIn("november was their biggest month, with 3.", self.script.notes[0])
        self.assertIn("they logged film a 2 times", self.script.notes[0])
        texts = [reply["text"] for reply in turn["replies"]]
        self.assertEqual(texts, ["the best ones", "and shows?", "which month"])
        self.assertLessEqual(sum(len(text) for text in texts), 34)

    def test_a_stock_line_is_written_again_with_the_reason(self):
        events = self.answer("6 films this year, thats a real watching habit", "6 films. november alone was 3")
        turn = turn_of(events)

        self.assertEqual(turn["line"], "6 films. november alone was 3")
        self.assertEqual(len(self.script.notes), 2)
        self.assertIn("would be true of anybody", self.script.notes[1])

    def test_a_line_that_is_stock_twice_is_the_data_not_the_praise(self):
        events = self.answer("6 films this year, thats a real watching habit", "6 films, quite the list")
        turn = turn_of(events)

        self.assertEqual(turn["line"], "6 films this year")

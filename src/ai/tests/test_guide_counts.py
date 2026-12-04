from collections import defaultdict
from datetime import UTC, date, datetime
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.test import SimpleTestCase, TestCase

from ai.guide import counts, engine, facts, voice
from ai.model_api import Reply
from ai.models import Turn
from ai.tests.guide_support import calls, last_result, tool_call, turn_of, words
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
        self.assertEqual((counted.months, counted.by_year), (4, {}))

    def test_all_of_time_has_no_pace(self):
        scope = stats_scope.build_scope(self.user, self.user, {"media_type": "movie", "start_date": "all", "end_date": "all"})
        counted = counts.read(scope, scope.titles.count(), None, None, TODAY)

        self.assertFalse([note for note in counted.notes if "last year" in note])

    def test_a_stretch_of_more_than_a_year_is_counted_by_the_year_not_the_month(self):
        scope = stats_scope.build_scope(self.user, self.user, {"media_type": "movie", "start_date": "all", "end_date": "all"})

        with patch("ai.guide.counts.MAX_MONTHS", 3):
            counted = counts.read(scope, scope.titles.count(), None, None, TODAY)

        self.assertEqual((counted.by_month, counted.by_year), ({}, {"2025": 4, "2026": 6}))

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


class WhenFactsTests(SimpleTestCase):
    """"Which month" is told from the count's own months: every number is one to say."""

    def facts(self, by_month=None, by_year=None, kind="movie"):
        """Return the facts for what a count found, on a day in december."""
        return counts.when_facts({"by_month": by_month, "by_year": by_year}, TODAY, kind)

    def test_the_biggest_month_what_came_next_the_fewest_and_the_one_still_going(self):
        said = self.facts({"2026-09": 5, "2026-10": 12, "2026-11": 7, "2026-12": 2})

        self.assertEqual(
            said,
            "they asked which month had the most films. october had the most, with 12. "
            "november came next, with 7. september had the fewest, with 5. "
            "december is still going, with 2 so far.",
        )

    def test_months_that_tie_are_named_and_so_is_how_many_when_it_is_a_lot(self):
        three = self.facts({"2026-09": 5, "2026-10": 9, "2026-11": 9, "2026-12": 9})
        many = self.facts({f"2026-{month:02d}": 16 for month in range(1, 8)} | {"2026-08": 14})

        self.assertIn("october, november and december tied for the most, with 9 each.", three)
        self.assertIn("7 months tied for the most, with 16 each: january, february", many)
        self.assertIn("august had the fewest, with 14.", many)

    def test_a_month_with_nothing_in_it_is_not_there_so_the_fewest_is_not_named(self):
        said = self.facts({"2026-01": 5, "2026-03": 2, "2026-04": 9, "2026-05": 6})

        self.assertIn("april had the most, with 9.", said)
        self.assertNotIn("fewest", said)

    def test_a_month_of_another_year_says_its_year(self):
        said = self.facts({"2025-12": 2, "2026-01": 9, "2026-02": 3, "2026-03": 6}, kind="tv")

        self.assertIn("they asked which month had the most shows.", said)
        self.assertIn("december 2025 had the fewest, with 2.", said)

    def test_the_years_of_a_long_stretch_are_told_the_same_way(self):
        said = self.facts(by_year={"2023": 13, "2024": 10, "2025": 12, "2026": 150})

        self.assertEqual(
            said,
            "they asked which year had the most films. 2026 had the most, with 150. "
            "2023 came next, with 13. 2024 had the fewest, with 10. "
            "2026 is still going, with 150 so far.",
        )

    def test_one_month_is_all_of_it_and_no_count_is_nothing_to_tell(self):
        self.assertIn("all 4 were in march.", self.facts({"2026-03": 4}))
        self.assertIsNone(self.facts())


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

    def test_only_the_sentence_of_praise_is_dropped_and_none_is_cut(self):
        said, given = "how many films this year", ("150 films, november was their biggest month with 31",)

        self.assertEqual(voice.settle("thats a real watching habit. 150 films, november was 31", said, given), "150 films, november was 31")
        self.assertEqual(voice.settle("150 films. november alone was 31", said, given), "150 films. november alone was 31")
        self.assertEqual(voice.settle("great choice", said, given), "")
        # A sentence that has praise in it is never trimmed down to a piece of itself.
        self.assertEqual(voice.settle("150 films this year, thats a real watching habit", said, given), "")


class RightCountTests(GuideTestCase):
    """What the tool model counts for itself is never what he is told."""

    PLANNING = "Planning holds 15 titles: 9 films, 3 shows, 1 anime and 1 game. Pluribus and Andor are not started yet."

    def test_the_model_is_told_the_total_and_a_total_of_its_own_becomes_it(self):
        for number in range(1, 4):
            self.movie(str(number), f"Film {number}", status="Planning")
        seen = []

        def add_up(messages):
            seen.append(last_result(messages))
            return calls(tool_call("answer", hold="titles", heading="Planning", facts="Planning holds 4 titles. Film 1 has waited longest."))(messages)

        turn = turn_of(self.say("what's on my planning", calls(tool_call("my_library", status="planning")), add_up))

        self.assertEqual((seen[0]["how_many"], turn["view"]["total"]), (3, 3))
        self.assertTrue(self.script.notes[0].split("<app>")[1].startswith("3 titles in all. Film 1 has waited longest. showing"))

    def test_a_count_the_reads_dont_have_is_replaced_and_dropped_when_it_could_be_either(self):
        read = {"title": {14}, "movie": {9}, "tv": {3}, "log": {171}}
        for said, kept in (
            (self.PLANNING, "14 titles in all. Pluribus and Andor are not started yet."),
            ("Eleven films are waiting.", "9 films in all."),
            ("Five of them got five stars.", "14 titles in all."),
            ("They made 160 logs. It was a good year.", "171 logs in all. It was a good year."),
        ):
            self.assertEqual(counts.right(said, defaultdict(set, read)), kept)
        self.assertEqual(counts.right(self.PLANNING, defaultdict(set, read | {"title": {14, 5}})), "Pluribus and Andor are not started yet.")

    def test_what_is_right_or_counts_nothing_stays_as_it_was(self):
        read = {"title": {14}, "movie": {9}, "tv": {3}, "log": {171}, "part": {31, 25}}
        for said in (
            "14 titles: 9 finished films and three shows, across 171 logs.",
            "November alone was 31 films.",
            "Their 4 star films from this year, and the 5 star logs from today.",
            "Best of 2025 has 25 titles.",
            "The top 10 films and the first 12 titles.",
            "Heat has 2 hour films beside it, and one of them is the 2016 comic.",
            "They saw 2026 films like Sinners.",
        ):
            self.assertEqual(counts.right(said, defaultdict(set, read)), said)

    def test_with_nothing_counted_there_is_nothing_to_judge(self):
        self.assertEqual(counts.right(self.PLANNING, defaultdict(set)), self.PLANNING)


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

    def test_a_count_up_to_a_day_begins_at_their_first_title_and_days_the_wrong_way_round_count_too(self):
        counted = []

        def note(messages):
            counted.append(last_result(messages))
            return words("10")(messages)

        self.say("how many films by the end of last year", calls(tool_call("count", type="movie", to="2025-12-31")), note, words("10"))
        backwards = {"from": "2026-11-30", "to": "2026-11-01"}
        self.say("how many films in november", calls(tool_call("count", type="movie", **backwards)), note, words("10"))

        self.assertEqual([found.get("titles") for found in counted], [4, 3])

    def test_asking_the_same_thing_again_shows_it_again(self):
        first = turn_of(self.answer("6 films. november alone was 3"))

        def show_the_wall(messages):
            wall = tool_call("answer", hold="wall", result=last_result(messages)["result"], heading="films this year", facts="6 films")
            return Reply(model="fake", tool_calls=[wall])

        events = self.say(
            "how many films this year",
            words("still 6. you asked me that already"),
            calls(tool_call("count", type="movie", **{"from": "2026-01-01"})),
            show_the_wall,
            lines=("6 films. same as before",),
        )
        turn = turn_of(events)

        # The model answered from the thread; it was told once to call the tool.
        self.assertEqual(len(self.script.rounds), 3)
        self.assertEqual(self.script.rounds[1][-1], {"role": "user", "content": engine.CALL_AGAIN})
        self.assertEqual(turn["view"], first["view"])
        self.assertEqual(turn["line"], "6 films. same as before")

    def test_a_message_never_asked_before_is_answered_in_words_when_the_model_does(self):
        turn = turn_of(self.say("hello there", words("hey"), lines=("hey",)))

        self.assertEqual(len(self.script.rounds), 1)
        self.assertIsNone(turn["view"])

    def test_one_word_said_again_answers_him_and_asks_nothing(self):
        self.answer("6 films. november alone was 3")
        Turn.objects.update(said="yes")

        turn = turn_of(self.say("yes", words("good"), lines=("good",)))

        self.assertEqual(len(self.script.rounds), 1)
        self.assertIsNone(turn["view"])

    def test_which_month_is_told_from_the_months_without_asking_the_model(self):
        self.answer("6 films. november alone was 3")

        events = self.say("which month", lines=("november, 3 of them",))
        turn = turn_of(events)

        self.assertEqual((turn["state"], turn["line"], turn["view"]), (Turn.ANSWERED, "november, 3 of them", None))
        self.assertEqual([reply["text"] for reply in turn["replies"]], ["the best ones", "and shows?"])
        self.assertEqual(self.script.rounds, [], "the model wasn't asked")
        self.assertIn("they asked which month had the most films. november had the most, with 3.", self.script.notes[0])
        self.assertIn("december is still going, with 1 so far.", self.script.notes[0])
        self.assertNotIn("say the count", self.script.notes[0], "the line need not say the number")

    def test_which_year_is_told_from_the_years_of_a_stretch_longer_than_a_year(self):
        def show_the_wall(messages):
            wall = tool_call("answer", hold="wall", result=last_result(messages)["result"], heading="films", facts="10 films")
            return Reply(model="fake", tool_calls=[wall])

        with patch("ai.guide.counts.MAX_MONTHS", 3):
            first = turn_of(self.say("how many films have i seen", calls(tool_call("count", type="movie")), show_the_wall, lines=("10 films",)))
            events = self.say("which year", lines=("2026, by far",))

        self.assertEqual([reply["text"] for reply in first["replies"]], ["the best ones", "and shows?", "which year"])
        self.assertEqual(turn_of(events)["line"], "2026, by far")
        self.assertEqual(self.script.rounds, [])
        self.assertIn("they asked which year had the most films. 2026 had the most, with 6. 2025 came next, with 4.", self.script.notes[0])

    def test_it_is_the_same_when_typed_with_a_question_mark(self):
        self.answer("6 films. november alone was 3")

        turn = turn_of(self.say("Which month?", lines=("november, 3 of them",)))

        self.assertEqual(turn["line"], "november, 3 of them")
        self.assertEqual(self.script.rounds, [])

    def test_which_month_with_no_count_above_goes_to_the_model_as_any_message(self):
        turn = turn_of(self.say("which month", words("which month for what?"), lines=("which month for what?",)))

        self.assertEqual(turn["line"], "which month for what?")
        self.assertEqual(len(self.script.rounds), 1)

    def test_which_month_after_something_else_goes_to_the_model_too(self):
        self.answer("6 films. november alone was 3")
        self.say("hi there", words("hey"), lines=("hey",))

        self.say("which month", words("of what?"), lines=("of what?",))

        self.assertEqual(len(self.script.rounds), 1)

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

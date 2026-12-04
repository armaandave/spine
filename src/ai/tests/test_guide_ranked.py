from datetime import date
from unittest.mock import patch

from ai.guide import toolset
from ai.tests.guide_support import calls, last_result, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from ai.tests.test_guide_counts import log
from app.models import DiaryEntry

TODAY = date(2026, 12, 3)


class RankedCutTests(GuideTestCase):
    """The best, the worst and the favorites are a few titles, never the whole diary."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch("app.user_calendar.today", return_value=TODAY))
        self.number = iter(range(1, 1000))

    def films(self, stars, *, hearted=False):
        """Log a film for each number of stars; return the titles in the order made."""
        made = []
        for rating in stars:
            number = next(self.number)
            made.append(log(self.user, f"Film {number}", date(2026, 3, 1 + number % 27), rating, media_id=number))
        if hearted:
            DiaryEntry.objects.update(liked=True)
        return made

    def read_and_hold(self, text, heading="Best films this year", **arguments):
        """Ask for a ranked read, as the model does, then hold it; return the turn."""
        read = tool_call("my_diary", **{"from": "2026-01-01", "limit": 100, **arguments})
        held = tool_call("answer", hold="titles", result="r1", heading=heading, facts="their best.")
        return turn_of(self.say(text, calls(read), calls(held)))

    def test_the_best_is_four_stars_and_up_and_the_heading_says_so(self):
        self.films([5, 4.5, 4, 3.5, 3, 2, 1, 4.5, 5, 2.5])

        turn = self.read_and_hold("my best films this year", sort="stars")

        view = turn["view"]
        self.assertEqual(view["total"], 5)
        self.assertEqual(view["heading"], "Best films this year, 4 stars and up")
        self.assertEqual([held["stars"] for held in view["titles"]], ["5.0", "5.0", "4.5", "4.5", "4.0"])

    def test_a_heading_that_says_the_cut_itself_gets_it_no_second_time(self):
        self.films([5, 4.5, 4, 3])

        for heading in ("Best films, 4 stars and up", "Your 4 star and up films this year"):
            turn = self.read_and_hold("my best films this year", heading, sort="stars")

            self.assertEqual(turn["view"]["heading"], heading)

    def test_many_are_cut_to_the_top_forty(self):
        self.films([5] * 25 + [4.5] * 25 + [3] * 10)

        turn = self.read_and_hold("my best films this year", sort="stars")

        view = turn["view"]
        self.assertEqual(view["total"], toolset.MOST_RANKED)
        self.assertEqual(view["heading"], "Best films this year, top 40")

    def test_the_read_tells_the_model_what_was_kept_not_how_big_the_diary_is(self):
        self.films([5, 4, 3, 2, 1, 3])

        self.read_and_hold("my best films this year", sort="stars")

        result = last_result(self.script.rounds[1])
        self.assertEqual(result["count"], 2)
        self.assertEqual(result["kept"], "held 2 titles: 4 stars and up")

    def test_with_none_that_high_it_is_their_highest_few(self):
        self.films([3, 2.5, 3, 2, 1, 3.5, 1.5, 2, 3, 2.5, 3, 1, 2, 3, 2.5])

        turn = self.read_and_hold("my best films this year", sort="stars")

        self.assertEqual(turn["view"]["total"], toolset.FEW_RANKED)
        self.assertEqual(turn["view"]["heading"], "Best films this year, your highest rated")

    def test_the_worst_is_two_stars_and_under_fewest_first(self):
        self.films([5, 4, 2, 1, 1.5, 3, 0.5, 4.5])

        turn = self.read_and_hold("my worst films", sort="lowest")

        stars = [held["stars"] for held in turn["view"]["titles"]]
        self.assertEqual(stars, ["0.5", "1.0", "1.5", "2.0"])
        self.assertEqual(turn["view"]["heading"], "Best films this year, 2 stars and under")

    def test_favorites_are_the_hearted_ones_best_first(self):
        self.films([3, 5, 4, 2, 4.5], hearted=True)
        self.films([5, 5])

        turn = self.read_and_hold("my favourites", hearted=True, sort="stars")

        stars = [held["stars"] for held in turn["view"]["titles"]]
        self.assertEqual(stars, ["5.0", "4.5", "4.0", "3.0", "2.0"])
        self.assertEqual(turn["view"]["heading"], "Best films this year")

    def test_a_few_they_asked_for_is_that_many_with_no_star_line(self):
        self.films([5, 4.5, 4, 3.5, 3, 2, 1, 4.5, 5, 2.5, 3, 3])

        turn = self.read_and_hold("my top 10 films this year", sort="stars", limit=10)

        self.assertEqual(turn["view"]["total"], 10)
        self.assertEqual(turn["view"]["heading"], "Best films this year")

    def test_a_title_logged_twice_is_held_once(self):
        first, *_ = self.films([5, 4])
        log(self.user, first.title, date(2026, 5, 5), 4.5, media_id=int(first.media_id))

        turn = self.read_and_hold("my best films this year", sort="stars")

        self.assertEqual(turn["view"]["total"], 2)

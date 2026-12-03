from datetime import UTC, date, datetime
from decimal import Decimal
from zoneinfo import ZoneInfo

from django.contrib.auth import get_user_model
from django.test import TestCase

from ai.guide import facts
from app.models import (
    DiaryEntry,
    Item,
    ItemCredit,
    MediaSeries,
    MediaSeriesItem,
    MediaTypes,
    Movie,
    Sources,
    Status,
)

TODAY = date(2026, 12, 3)


def at(year, month, day):
    """Return noon UTC on a day."""
    return datetime(year, month, day, 12, tzinfo=UTC)


class FactsTestCase(TestCase):
    """Facts are worked out from a person's own rows, so each test builds a few."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="facts-user", password="strong-password-123")
        self.number = 0

    def movie(self, title, *, year=2020, status=None, added=None):
        """Make a movie, and track it with a status and the day it was added."""
        self.number += 1
        item = Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            media_id=str(self.number),
            title=title,
            image="https://example.com/poster.jpg",
            release_year=year,
        )
        if status:
            media = Movie.objects.create(user=self.user, item=item, status=status)
            if added:
                Movie.objects.filter(pk=media.pk).update(created_at=added)
        return item

    def log(self, item, when, stars=None):
        """Log a title on a day, rated in stars like the app (stored out of ten)."""
        rating = None if stars is None else Decimal(str(stars)) * 2
        return DiaryEntry.objects.create(user=self.user, item=item, consumed_at=when, rating=rating)


class SayingWhenTests(TestCase):
    """How long ago something was is said the way a friend would."""

    def test_days_become_a_few_plain_words(self):
        said = {
            "today": facts.when(at(2026, 12, 3), TODAY, UTC),
            "yesterday": facts.when(at(2026, 12, 2), TODAY, UTC),
            "week": facts.when(at(2026, 11, 30), TODAY, UTC),
            "weeks": facts.when(at(2026, 11, 14), TODAY, UTC),
            "month": facts.when(at(2026, 9, 14), TODAY, UTC),
            "year": facts.when(at(2025, 6, 14), TODAY, UTC),
        }

        self.assertEqual(
            said,
            {
                "today": "today",
                "yesterday": "yesterday",
                "week": "earlier this week",
                "weeks": "a few weeks ago",
                "month": "in september",
                "year": "in june 2025",
            },
        )

    def test_a_stored_rating_is_said_in_stars(self):
        self.assertEqual([facts.stars_of(Decimal("9.0")), facts.stars_of(Decimal("7.0")), facts.stars_of(Decimal("1.0"))], ["4.5", "3.5", "0.5"])
        self.assertEqual(facts.stars_of(Decimal("8.0")), "4")


class LogDayTests(FactsTestCase):
    """A log is on the day it says, wherever they are."""

    def test_a_log_is_on_its_own_day_in_new_york(self):
        zone = ZoneInfo("America/New_York")
        self.user.calendar_timezone = zone.key
        heat = self.movie("Heat", year=1995)
        # What a log with a day and no time is kept as.
        self.log(heat, datetime(2026, 12, 3, tzinfo=UTC))

        self.assertEqual(facts.about_logs(self.user, heat, TODAY, zone), ["they've logged it once before, most recently today."])
        self.assertEqual([facts.logged_since(self.user, date(2026, 12, day)).count() for day in (3, 4)], [1, 0])


class LogFactsTests(FactsTestCase):
    """A log about to be saved knows its history, its series and its rank."""

    def test_a_first_log_says_so_and_a_rewatch_says_how_long_ago(self):
        heat = self.movie("Heat", year=1995)

        first = facts.for_log(self.user, heat, None, TODAY, UTC)
        self.log(heat, at(2026, 8, 20))
        self.log(heat, at(2026, 10, 2))
        again = facts.for_log(self.user, heat, None, TODAY, UTC)

        self.assertEqual(first, ["it's the first time they've logged it."])
        self.assertEqual(again, ["they've logged it twice before, most recently in october."])

    def test_a_sequel_knows_what_they_gave_the_one_before_it(self):
        series = MediaSeries.objects.create(source="tmdb", series_id="1", media_type="movie", name="Dune")
        first, second = self.movie("Dune", year=2021), self.movie("Dune: Part Two", year=2024)
        MediaSeriesItem.objects.create(series=series, item=first, position=1)
        MediaSeriesItem.objects.create(series=series, item=second, position=2)
        self.log(first, at(2026, 3, 1), stars=4.5)

        found = facts.for_log(self.user, second, None, TODAY, UTC)

        self.assertIn("they gave dune (the one before it) 4.5 stars.", found)

    def test_a_new_rating_says_who_it_beats_on_a_top_list(self):
        for number in range(8):
            self.log(self.movie(f"Film {number}", year=2026), at(2026, 2, 1 + number), stars=1 + number / 2)
        new = self.movie("New", year=2026)

        top = facts.for_log(self.user, new, 5, TODAY, UTC)
        middle = facts.for_log(self.user, new, 3.0, TODAY, UTC)

        self.assertIn("that rating makes it their top rated of the films this year.", top)
        self.assertIn("that puts it above film 3 (2.5 stars) on their top rated films this year.", middle)

    def test_a_short_list_has_no_ranking_to_talk_about(self):
        for number in range(3):
            self.log(self.movie(f"Film {number}", year=2026), at(2026, 2, 1 + number), stars=3)

        self.assertEqual(facts.about_ranking(self.user, self.movie("New"), Decimal(9), TODAY), [])

    def test_a_log_with_no_title_has_no_facts(self):
        self.assertEqual(facts.for_log(self.user, None, 4, TODAY, UTC), [])


class TitleFactsTests(FactsTestCase):
    """What they asked about gets its history and its maker."""

    def test_a_title_says_how_often_they_logged_it_and_who_made_it(self):
        heat = self.movie("Heat", year=1995)
        self.log(heat, at(2026, 11, 30))
        ItemCredit.objects.create(item=heat, person_source="tmdb", person_id="1", name="Michael Mann", role="director")

        found = facts.for_title(self.user, heat, TODAY, UTC)

        self.assertEqual(found, ["they've logged it once before, most recently earlier this week.", "it's by michael mann."])


class GridFactsTests(FactsTestCase):
    """A grid or wall says what stands out in it: its oldest, its maker, how recent."""

    def test_the_title_that_waited_longest_is_named_with_when_it_was_added(self):
        old = self.movie("Cure", status=Status.PLANNING.value, added=at(2026, 4, 10))
        new = self.movie("Tenet", status=Status.PLANNING.value, added=at(2026, 11, 28))

        found = facts.about_shelf(self.user, [old, new], UTC, TODAY)

        self.assertEqual(found, ["cure has waited longest on their planning, since april."])

    def test_a_maker_is_named_when_they_made_three_and_a_fifth_of_it(self):
        films = [self.movie(f"Film {number}") for number in range(6)]
        for film in films[:3]:
            ItemCredit.objects.create(item=film, person_source="tmdb", person_id="7", name="Park Chan-wook", role="director")
        ItemCredit.objects.create(item=films[3], person_source="tmdb", person_id="8", name="Someone Else", role="director")

        self.assertEqual(facts.about_makers(films), ["3 of them are by park chan-wook."])
        self.assertEqual(facts.about_makers(films[:2]), [])
        self.assertEqual(facts.about_makers([*films, *[self.movie(f"More {number}") for number in range(20)]]), [])

    def test_how_many_were_logged_since_the_month_before_last_is_said_for_big_grids(self):
        films = [self.movie(f"Film {number}") for number in range(12)]
        for number, film in enumerate(films):
            self.log(film, at(2026, 10 + number % 2 if number < 4 else 3, 5))

        found = facts.about_recent(self.user, films, TODAY, total=len(films))

        self.assertEqual(found, ["4 of them since october."])
        self.assertEqual(facts.about_recent(self.user, films, TODAY, total=5), [])

    def test_at_most_a_few_facts_are_handed_over(self):
        films = [self.movie(f"Film {number}", status=Status.PLANNING.value, added=at(2026, 3, 1 + number)) for number in range(12)]
        for film in films[:6]:
            ItemCredit.objects.create(item=film, person_source="tmdb", person_id="7", name="Maker", role="director")
            self.log(film, at(2026, 11, 5))

        found = facts.for_titles(self.user, [film.pk for film in films], 12, TODAY, UTC)

        self.assertLessEqual(len(found), facts.MOST)
        self.assertEqual(len(found), 3)

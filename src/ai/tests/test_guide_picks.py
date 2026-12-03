from concurrent.futures import Future
from datetime import UTC, datetime, timedelta
from decimal import Decimal
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.db.models import Q
from django.test import SimpleTestCase, TestCase
from django.utils import timezone

from ai.guide import picks
from app import user_calendar
from app.models import (
    DiaryEntry,
    Item,
    ItemCredit,
    ItemFilterFacet,
    MediaSeries,
    MediaSeriesItem,
    MediaTypes,
    Movie,
    Sources,
    Status,
)
from app.tests.tv_fixtures import patch_now
from lists.featured import registry
from lists.models import CustomList, CustomListItem, FeaturedListSync, TrendingPick

NETFLIX = {"provider_id": 8, "provider_name": "Netflix", "display_priority": 3}


class PicksTestCase(TestCase):
    """Suggestions are worked out from a person's rows, so each test builds a few."""

    def setUp(self):
        # What is new is a matter of the day, and so of the year: these are one day's.
        self.enterContext(patch_now(datetime(2026, 12, 3, 18, 0, tzinfo=UTC)))
        self.user = get_user_model().objects.create_user(username="picks-user", password="strong-password-123")
        self.today = user_calendar.today(self.user)
        self.pages = {}
        self.number = 0
        self.enterContext(patch("app.providers.services.get_media_metadata", return_value={"max_progress": 1}))
        # No provider is asked: a title's page is only there when a test puts it there.
        self.enterContext(patch("ai.guide.picks.detail", side_effect=lambda item, _wait=0.0: self.pages.get(item.media_id)))
        self.enterContext(patch("ai.guide.bulk.prime"))
        self.by_name = self.enterContext(patch("ai.guide.bulk.find", return_value=[]))
        # Nor is one asked to fill in: these are about what their own rows give.
        self.asked = self.enterContext(patch("ai.guide.discover.rows", return_value=[]))
        self.enterContext(patch("ai.guide.discover.similar", return_value=[]))
        self.acclaimed = self.enterContext(patch("ai.guide.picks.Chooser.acclaimed", autospec=True, return_value=[]))

    def movie(self, title, *, days_ago=400, minutes=120, rating=7.5, status=None, added=None, year=None):
        """Make a movie out ``days_ago`` days ago; track it when given a status."""
        self.number += 1
        came = self.today - timedelta(days=days_ago)
        item = Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            media_id=str(self.number),
            title=title,
            image="https://example.com/poster.jpg",
            release_date=came,
            release_year=year or came.year,
            runtime_minutes=minutes,
            imdb_rating=Decimal(str(rating)) if rating else None,
        )
        if status:
            media = Movie.objects.create(user=self.user, item=item, status=status)
            if added is not None:
                Movie.objects.filter(pk=media.pk).update(created_at=timezone.now() - timedelta(days=added))
        return item

    def trend(self, item, rank):
        """Put a title on this week's list of everything."""
        TrendingPick.objects.create(day=self.today, list_key="all", rank=rank, item=item)

    def love(self, item, stars=4.5, days_ago=10):
        """Log a title with a high rating, some days back."""
        when = timezone.now() - timedelta(days=days_ago)
        DiaryEntry.objects.create(user=self.user, item=item, consumed_at=when, rating=Decimal(str(stars)) * 2)

    def choose(self, **asked):
        """Return the titles chosen for tonight, in the order they are offered."""
        chosen = picks.choose(self.user, None, kinds=asked.pop("kinds", ["movie"]), **asked)
        return [(pick.item.title, pick.source, pick.reasons[0]) for pick in chosen]

    def titles(self, **asked):
        """Return just the titles chosen."""
        return [title for title, _, _ in self.choose(**asked)]

    def sources_of(self, **asked):
        """Return just where each chosen title came from."""
        return [source for _, source, _ in self.choose(**asked)]


class YearTests(PicksTestCase):
    """Every title offered has a year."""

    def bare(self, title, **page):
        """Put a title on their planning whose record has no year, and its page."""
        item = self.movie(title, status=Status.PLANNING.value, added=60)
        Item.objects.filter(pk=item.pk).update(release_year=None, release_date=None)
        self.pages[item.media_id] = {"providers": {"US": {"flatrate": [NETFLIX]}}, "details": page}
        return item

    def planned(self, *names):
        """Put dated titles on their planning."""
        for name in names:
            self.movie(name, status=Status.PLANNING.value, added=60)

    def test_a_title_with_no_year_is_given_the_one_its_page_says_and_keeps_it(self):
        self.planned("Plan A", "Plan B", "Plan C")
        bare = self.bare("Plan D", release_date="2022-08-21")

        found = self.titles()

        self.assertIn("Plan D", found)
        bare.refresh_from_db()
        self.assertEqual(bare.release_year, 2022)

    def test_a_year_alone_on_a_page_is_enough(self):
        page = {"details": {"release_date": "July 29, 2014", "publish_date": "July 29, 2014"}}

        self.assertEqual(picks.year_of(page), 2014)
        self.assertIsNone(picks.year_of({"details": {}}))

    def test_a_title_no_page_can_date_is_left_out_while_the_others_are_enough(self):
        self.planned("Plan A", "Plan B", "Plan C")
        self.bare("Plan D", release_date="2022-08-21")
        with patch.object(picks, "year_of", return_value=None):
            found = self.titles()

        self.assertEqual(sorted(found), ["Plan A", "Plan B", "Plan C"])

    def test_a_title_no_page_can_date_stays_when_it_is_what_makes_the_set(self):
        self.planned("Plan A", "Plan B")
        self.bare("Plan C", release_date="2022-08-21")

        with patch.object(picks, "year_of", return_value=None):
            found = self.titles()

        self.assertEqual(len(found), 3)


class MixTests(PicksTestCase):
    """The first three: one from their planning, one like what they loved, one big."""

    def set_up_a_week(self):
        for number in range(3):
            self.movie(f"Shelf {number}", status=Status.PLANNING.value, added=40 + number * 90)
        heat = self.movie("Heat", year=1995, days_ago=11000)
        self.love(heat)
        heir = self.movie("Heat 2 Heirs", days_ago=300, rating=7.9)
        series = MediaSeries.objects.create(source="tmdb", series_id="1", media_type="movie", name="Heat")
        MediaSeriesItem.objects.create(series=series, item=heat, position=1)
        MediaSeriesItem.objects.create(series=series, item=heir, position=2)
        for rank, title in enumerate(("Big A", "Big B", "Big C"), 1):
            self.trend(self.movie(title, days_ago=200), rank)

    def test_the_first_three_are_one_of_each_kind(self):
        self.set_up_a_week()

        first_three = self.sources_of()[:3]

        self.assertEqual(sorted(first_three), sorted(picks.SOURCES))

    def test_each_reason_is_its_own_and_names_what_they_loved(self):
        self.set_up_a_week()
        filed = Item.objects.filter(Q(title__startswith="Shelf") | Q(title__startswith="Big")).order_by("pk")
        for item, name in zip(filed, ("Comedy", "Horror", "Thriller", "Action", "Western", "Romance"), strict=True):
            ItemFilterFacet.objects.create(item=item, facet_type=ItemFilterFacet.FacetType.GENRE, value=name)

        chosen = self.choose()
        reasons = [why for _, _, why in chosen]

        self.assertEqual(len(set(reasons)), len(reasons))
        self.assertTrue(any("heat" in why for _, source, why in chosen if source == picks.LOVED))
        self.assertLessEqual(len(chosen), picks.SUGGEST_MAX)

    def test_the_one_that_fits_tonight_best_leads_the_three(self):
        late = datetime(2026, 11, 30, 23, 0, tzinfo=UTC)
        self.movie("Long shelf", minutes=170, status=Status.PLANNING.value, added=90)
        for rank, (title, minutes) in enumerate((("Short big", 95), ("Long big", 175)), 1):
            item = self.movie(title, days_ago=400, minutes=minutes)
            # Its page says what it is about: true to say, so the fit can lead.
            self.pages[item.media_id] = {"synopsis": "A thief takes one last job.", "providers": {"US": {"flatrate": [NETFLIX]}}}
            self.trend(item, rank)
        heat = self.movie("Heat", year=1995, days_ago=11000)
        self.love(heat)
        series = MediaSeries.objects.create(source="tmdb", series_id="3", media_type="movie", name="Heat")
        MediaSeriesItem.objects.create(series=series, item=heat, position=1)
        MediaSeriesItem.objects.create(series=series, item=self.movie("Heat Next", days_ago=300, minutes=120), position=2)

        with patch("app.user_calendar.now", return_value=late):
            chosen = picks.choose(self.user, None, kinds=["movie"])

        self.assertEqual([pick.source for pick in chosen[:3]], [picks.WORLD, picks.LOVED, picks.SHELF])
        self.assertEqual(chosen[0].item.title, "Short big")

    def test_their_words_can_ask_for_just_one_kind_of_pick(self):
        self.set_up_a_week()

        self.assertEqual(set(self.sources_of(only=picks.SHELF)), {picks.SHELF})
        self.assertEqual(set(self.sources_of(only=picks.WORLD)), {picks.WORLD})
        self.assertEqual(self.titles(only=picks.LOVED), ["Heat 2 Heirs"])

    def test_a_title_in_two_places_is_offered_once_from_their_own_planning(self):
        both = self.movie("Both", status=Status.PLANNING.value, added=100)
        self.trend(both, 1)
        for number in range(3):
            self.movie(f"Shelf {number}", status=Status.PLANNING.value, added=30)

        self.assertEqual(self.titles().count("Both"), 1)
        self.assertEqual({title: source for title, source, _ in self.choose()}["Both"], picks.SHELF)

    def test_titles_they_have_seen_started_or_dropped_are_never_offered(self):
        for status in (Status.COMPLETED.value, Status.DROPPED.value, Status.IN_PROGRESS.value):
            self.trend(self.movie(f"Was {status}", status=status), 1 + len(Item.objects.all()))
        logged = self.movie("Logged")
        self.love(logged, stars=2)
        self.trend(logged, 20)
        for number in range(3):
            self.movie(f"Shelf {number}", status=Status.PLANNING.value)

        offered = self.titles()

        self.assertFalse({"Was Completed", "Was Dropped", "Was In progress", "Logged"} & set(offered))

    def test_what_was_offered_before_or_excluded_is_left_out(self):
        shelf = [self.movie(f"Shelf {number}", status=Status.PLANNING.value) for number in range(5)]

        again = self.titles(skip={shelf[0].pk, shelf[1].pk})

        self.assertFalse({"Shelf 0", "Shelf 1"} & set(again))
        self.assertEqual(len(again), 3)


class OutAndWatchableTests(PicksTestCase):
    """Only a title that is out, and can be watched at home or in cinemas, shows."""

    def test_a_film_that_is_not_out_yet_is_never_offered(self):
        for number in range(3):
            self.movie(f"Shelf {number}", status=Status.PLANNING.value)
        self.movie("Next month", days_ago=-30, status=Status.PLANNING.value)
        self.trend(self.movie("Coming soon", days_ago=-10), 1)

        offered = self.titles()

        self.assertFalse({"Next month", "Coming soon"} & set(offered))

    def test_a_this_year_title_with_no_date_waits_for_its_page_to_say_it_is_out(self):
        unknown = Item.objects.create(
            source=Sources.TMDB.value,
            media_type="movie",
            media_id="777",
            title="Unknown date",
            image="https://example.com/p.jpg",
            release_year=self.today.year,
        )
        self.trend(unknown, 1)
        for number in range(3):
            self.movie(f"Shelf {number}", status=Status.PLANNING.value)

        self.assertNotIn("Unknown date", self.titles(only=picks.WORLD))
        recent = (self.today - timedelta(days=100)).isoformat()
        self.pages["777"] = {"details": {"release_date": recent}, "providers": {"US": {"flatrate": [NETFLIX]}}}
        self.assertIn("Unknown date", self.titles(only=picks.WORLD))

    def test_a_new_film_with_nothing_to_stream_yet_is_said_to_be_in_cinemas(self):
        new = self.movie("Just out", days_ago=20)
        self.trend(new, 1)
        self.pages[new.media_id] = {"details": {"release_date": new.release_date.isoformat()}, "providers": {"US": {}}}

        found = [row for row in self.choose(only=picks.WORLD) if row[0] == "Just out"]

        self.assertEqual(found[0][2], "in cinemas now, and big this week")

    def test_a_new_film_is_offered_only_when_a_page_shows_it_is_playing_somewhere(self):
        self.trend(self.movie("Just out", days_ago=20), 1)

        self.assertEqual(self.titles(only=picks.WORLD), [])

    def test_a_film_on_a_service_names_it(self):
        streaming = self.movie("On a service", days_ago=300)
        self.trend(streaming, 1)
        self.pages[streaming.media_id] = {"details": {}, "providers": {"US": {"flatrate": [NETFLIX], "rent": [NETFLIX]}}}

        found = self.choose(only=picks.WORLD)

        self.assertEqual(found[0][2], "on netflix, and big this week")

    def test_an_old_film_with_no_page_is_assumed_to_be_at_home_and_a_young_one_is_not(self):
        self.trend(self.movie("Old enough", days_ago=400), 1)
        self.trend(self.movie("Too young", days_ago=100), 2)

        self.assertEqual(self.titles(only=picks.WORLD), ["Old enough"])


class SequelTests(PicksTestCase):
    """A sequel to something unseen is only offered from their own planning."""

    def make_series(self):
        first, second = self.movie("First", days_ago=900), self.movie("Second", days_ago=300)
        series = MediaSeries.objects.create(source="tmdb", series_id="9", media_type="movie", name="Saga")
        MediaSeriesItem.objects.create(series=series, item=first, position=1)
        MediaSeriesItem.objects.create(series=series, item=second, position=2)
        return first, second

    def test_a_sequel_to_something_unseen_is_left_out_of_what_everyone_is_on(self):
        _, second = self.make_series()
        self.trend(second, 1)

        self.assertEqual(self.titles(only=picks.WORLD), [])

    def test_a_sequel_to_something_they_have_seen_is_offered(self):
        first, second = self.make_series()
        self.love(first, stars=3)
        self.trend(second, 1)

        self.assertEqual(self.titles(only=picks.WORLD), ["Second"])

    def test_a_sequel_on_their_own_planning_is_offered(self):
        _, second = self.make_series()
        Movie.objects.create(user=self.user, item=second, status=Status.PLANNING.value)

        self.assertEqual(self.titles(only=picks.SHELF), ["Second"])

    def test_a_title_that_says_it_is_part_two_counts_when_nothing_is_known_of_its_series(self):
        self.trend(self.movie("Saga: Part Two", days_ago=300), 1)
        self.trend(self.movie("Saga 3", days_ago=300), 2)
        self.trend(self.movie("Standalone", days_ago=300), 3)

        self.assertEqual(self.titles(only=picks.WORLD), ["Standalone"])


class LovedTests(PicksTestCase):
    """What is like something they loved lately is named after it."""

    def test_the_next_in_a_series_names_the_one_they_gave_stars(self):
        first = self.movie("Dune", days_ago=900)
        second = self.movie("Dune: Part Two", days_ago=300)
        series = MediaSeries.objects.create(source="tmdb", series_id="2", media_type="movie", name="Dune")
        MediaSeriesItem.objects.create(series=series, item=first, position=1)
        MediaSeriesItem.objects.create(series=series, item=second, position=2)
        self.love(first, stars=4.5)

        self.assertEqual(self.choose(only=picks.LOVED), [("Dune: Part Two", picks.LOVED, "the next one after dune")])

    def test_another_by_the_same_director_is_like_it(self):
        heat = self.movie("Heat", year=1995, days_ago=11000)
        collateral = self.movie("Collateral", days_ago=2000, rating=7.5)
        for item in (heat, collateral):
            ItemCredit.objects.create(item=item, person_source="tmdb", person_id="1", name="Michael Mann", role="director")
        self.love(heat, stars=4.5)

        found = self.choose(only=picks.LOVED)

        self.assertEqual(found, [("Collateral", picks.LOVED, "heat, same director")])

    def test_what_the_provider_recommends_is_kept_when_it_is_good_and_new_to_them(self):
        heat = self.movie("Heat", year=1995, days_ago=11000)
        good = self.movie("Good rec", days_ago=1500, rating=7.8)
        poor = self.movie("Poor rec", days_ago=1500, rating=4.1)
        too_old = self.movie("Too old", days_ago=9000, rating=8.2)
        unrated = self.movie("Unrated rec", days_ago=1500, rating=None)
        buried = self.movie("Buried rec", days_ago=1500, rating=None)
        seen = self.movie("Seen rec", days_ago=1500, rating=8.0)
        self.love(seen, stars=3)
        order = (poor, good, unrated, too_old, seen, buried)
        recs = [{"media_id": item.media_id, "title": item.title, "release_date": item.release_date.isoformat()} for item in order]
        for item in order:
            self.pages[item.media_id] = {"details": {}}
        self.pages[heat.media_id] = {"related": {"recommendations": recs}}
        self.love(heat, stars=4.5)

        found = self.choose(only=picks.LOVED)

        self.assertEqual([title for title, _, _ in found], ["Good rec", "Unrated rec"])
        self.assertEqual(found[0][2], "you gave heat a 4.5")

    def test_another_edition_of_what_they_loved_is_not_like_it(self):
        sos = self.movie("SOS", days_ago=900)
        deluxe = self.movie("SOS Deluxe: LANA", days_ago=300, rating=8.0)
        for item in (sos, deluxe):
            ItemCredit.objects.create(item=item, person_source="tmdb", person_id="5", name="SZA", role="director")
        self.love(sos)

        self.assertEqual(self.titles(only=picks.LOVED), [])
        self.assertTrue(picks.same_work(sos, deluxe))
        self.assertFalse(picks.same_work(sos, self.movie("Collateral")))

    def test_only_what_they_loved_lately_counts(self):
        old = self.movie("Old love", days_ago=900)
        self.love(old, stars=5, days_ago=400)
        meh = self.movie("Meh", days_ago=900)
        self.love(meh, stars=3, days_ago=5)
        self.pages[old.media_id] = self.pages[meh.media_id] = {"related": {"recommendations": [{"media_id": "999", "release_date": "2000-01-01"}]}}

        self.assertEqual(picks.Chooser(self.user, None, kinds=["movie"]).loved_logs(), [])

    def test_a_title_they_name_is_all_the_picks_are_like(self):
        heat = self.movie("Heat", year=1995, days_ago=11000)
        rec = self.movie("Close", days_ago=1500, rating=7.9)
        self.pages[heat.media_id] = {"related": {"recommendations": [{"media_id": rec.media_id, "release_date": rec.release_date.isoformat()}]}}
        self.pages[rec.media_id] = {"details": {}}
        for number in range(3):
            self.movie(f"Shelf {number}", status=Status.PLANNING.value)

        found = self.choose(like=(heat, None))

        self.assertEqual(found, [("Close", picks.LOVED, "close to heat")])


class TonightTests(PicksTestCase):
    """Best fit for tonight comes first, and what is too long for them is left out."""

    def test_late_at_night_a_shorter_film_leads_and_on_a_weekend_a_longer_one(self):
        short = self.movie("Short", minutes=95, status=Status.PLANNING.value, added=40)
        long = self.movie("Long", minutes=165, status=Status.PLANNING.value, added=40)
        monday_late = datetime(2026, 11, 30, 23, 0, tzinfo=UTC)
        saturday_evening = datetime(2026, 11, 28, 19, 0, tzinfo=UTC)

        with patch("app.user_calendar.now", return_value=monday_late):
            late = picks.choose(self.user, None, kinds=["movie"], only=picks.SHELF)
        with patch("app.user_calendar.now", return_value=saturday_evening):
            weekend = picks.choose(self.user, None, kinds=["movie"], only=picks.SHELF)

        self.assertEqual([pick.item for pick in late][:1], [short])
        self.assertEqual([pick.item for pick in weekend][:1], [long])

    def test_a_length_they_asked_for_is_the_most_it_may_be(self):
        self.movie("Short", minutes=90, status=Status.PLANNING.value)
        self.movie("Long", minutes=170, status=Status.PLANNING.value)

        self.assertEqual(self.titles(max_minutes=100), ["Short"])

    def test_the_longest_waiting_title_says_since_when(self):
        self.movie("Old", status=Status.PLANNING.value, added=200, minutes=120)
        self.movie("Newer", status=Status.PLANNING.value, added=45, minutes=120)
        self.movie("Newest", status=Status.PLANNING.value, added=2, minutes=120)

        reasons = {title: why for title, _, why in self.choose()}

        self.assertTrue(reasons["Old"].startswith("waiting since "))
        for title in ("Newer", "Newest"):
            self.assertNotIn("planning", reasons[title], "nothing about the database")
            self.assertNotIn("added", reasons[title])
            self.assertNotIn("waiting", reasons[title], "a short wait isn't said")


class NewerTests(PicksTestCase):
    """Newer is the recommendation: nothing over about eight years old unless asked."""

    OLD = 365 * 12

    def test_the_next_in_a_series_and_a_recommendation_are_only_offered_when_new(self):
        matrix = self.movie("The Matrix", year=1999, days_ago=9000)
        reloaded = self.movie("The Matrix Reloaded", days_ago=self.OLD * 2)
        series = MediaSeries.objects.create(source="tmdb", series_id="4", media_type="movie", name="Matrix")
        MediaSeriesItem.objects.create(series=series, item=matrix, position=1)
        MediaSeriesItem.objects.create(series=series, item=reloaded, position=2)
        old_rec = self.movie("Nine years old", days_ago=365 * 9, rating=8.0)
        new_rec = self.movie("Seven years old", days_ago=365 * 7, rating=8.0)
        self.love(matrix, stars=4.5)
        self.pages[matrix.media_id] = {
            "related": {"recommendations": [{"media_id": item.media_id, "release_date": item.release_date.isoformat()} for item in (old_rec, new_rec)]},
        }
        for item in (old_rec, new_rec):
            self.pages[item.media_id] = {"details": {}}

        self.assertEqual(self.titles(only=picks.LOVED), ["Seven years old"])
        self.assertEqual(set(self.titles(only=picks.LOVED, classic=True)), {"Seven years old", "Nine years old", "The Matrix Reloaded"})

    def test_a_recommendation_with_no_year_on_its_record_is_dated_by_the_provider(self):
        matrix = self.movie("The Matrix", year=1999, days_ago=9000)
        self.love(matrix)
        old = self.movie("Undated old", days_ago=365 * 20, rating=8.0)
        new = self.movie("Undated new", days_ago=300, rating=8.0)
        undated = self.movie("Undated unknown", days_ago=300, rating=8.0)
        Item.objects.filter(pk__in=[old.pk, new.pk, undated.pk]).update(release_year=None, release_date=None)
        dated = {old.media_id: self.today - timedelta(days=365 * 20), new.media_id: self.today - timedelta(days=300)}
        rows = [{"media_id": media_id, "release_date": day.isoformat()} for media_id, day in dated.items()]
        self.pages[matrix.media_id] = {"related": {"recommendations": [*rows, {"media_id": undated.media_id}]}}
        for item in (old, new, undated):
            self.pages[item.media_id] = {"details": {}}

        self.assertEqual(self.titles(only=picks.LOVED), ["Undated new"])

    def test_a_named_period_offers_only_that_period(self):
        matrix = self.movie("The Matrix", year=1999, days_ago=9000)
        ninety_five = self.movie("Ninety five", year=1995, days_ago=11000, status=Status.PLANNING.value)
        recent = self.movie("Recent", days_ago=300, status=Status.PLANNING.value)
        self.love(matrix)

        self.assertEqual(self.titles(only=picks.SHELF, years=(1990, 1999)), ["Ninety five"])
        self.assertEqual(self.titles(only=picks.SHELF, years=(2020, None)), ["Recent"])
        self.assertEqual(ninety_five.release_year, 1995)
        self.assertEqual(recent.pk, Item.objects.get(title="Recent").pk)

    def test_one_older_title_from_their_planning_is_allowed_and_never_first(self):
        for number in range(3):
            self.movie(f"Old planned {number}", days_ago=self.OLD, status=Status.PLANNING.value, added=500 + number)
        for number in range(3):
            self.movie(f"New planned {number}", days_ago=300, status=Status.PLANNING.value, added=20 + number)

        titles = self.titles()

        self.assertEqual(sum(title.startswith("Old planned") for title in titles), 1)
        self.assertFalse(titles[0].startswith("Old planned"))

    def test_an_older_planning_title_with_nothing_else_is_second_when_there_is_a_second(self):
        self.movie("Old planned", days_ago=self.OLD, status=Status.PLANNING.value, added=500)
        self.trend(self.movie("Big", days_ago=200), 1)

        self.assertEqual(self.titles(), ["Big", "Old planned"])

    def test_asking_for_older_things_lets_their_planning_run_as_it_is(self):
        for number in range(3):
            self.movie(f"Old planned {number}", days_ago=self.OLD, status=Status.PLANNING.value, added=500 + number)

        self.assertEqual(len(self.titles(classic=True)), 3)
        self.assertEqual(len(self.titles()), 1)

    def test_a_title_everyone_is_on_is_left_out_when_it_is_poorly_rated(self):
        self.trend(self.movie("Poor", days_ago=200, rating=6.1), 1)
        self.trend(self.movie("Good", days_ago=200, rating=7.6), 2)
        self.trend(self.movie("Unrated near the top", days_ago=200, rating=None), 3)
        self.trend(self.movie("Unrated far down", days_ago=200, rating=None), 4)
        for rank in range(5, 9):
            self.trend(self.movie(f"Filler {rank}", days_ago=200, rating=7.1), rank)

        found = self.titles(only=picks.WORLD)

        self.assertNotIn("Poor", found)
        self.assertIn("Good", found)


class EarlierFilmTests(PicksTestCase):
    """A sequel is offered only when the film right before it is one they have seen."""

    def page_of(self, item, *entries):
        """Put a provider page that lists a collection's films, as the provider does."""
        self.pages[item.media_id] = {
            "details": {"series_id": 7, "release_date": item.release_date.isoformat()},
            "related": {"Saga": [{"media_id": other.media_id, "release_date": other.release_date.isoformat()} for other in entries]},
            "providers": {"US": {"flatrate": [NETFLIX]}},
        }

    def saga(self):
        films = [self.movie(f"Saga {number}", days_ago=1500 - number * 300, rating=7.5) for number in range(1, 4)]
        for film in films:
            self.page_of(film, *films)
        return films

    def test_the_first_of_four_is_not_enough_for_the_fourth(self):
        first, second, third = self.saga()
        fourth = self.movie("Saga 4", days_ago=200, rating=7.5)
        self.page_of(fourth, first, second, third, fourth)
        self.trend(fourth, 1)
        self.love(first, stars=3, days_ago=900)

        self.assertEqual(self.titles(only=picks.WORLD), [])

    def test_the_film_right_before_it_seen_is_enough(self):
        first, second, third = self.saga()
        fourth = self.movie("Saga 4", days_ago=200, rating=7.5)
        self.page_of(fourth, first, second, third, fourth)
        self.trend(fourth, 1)
        self.love(third, stars=3, days_ago=900)

        self.assertEqual(self.titles(only=picks.WORLD), ["Saga 4"])


class GreatsTests(PicksTestCase):
    """Asked for older things, they get the greats: titles on several featured lists."""

    def setUp(self):
        super().setUp()
        self.used = set()

    def featured(self, name, *items, kind="canon"):
        """Make a featured list of a kind (a real definition's key) of these titles."""
        key = next(definition.key for definition in registry.all_definitions() if definition.kind == kind and definition.key not in self.used)
        self.used.add(key)
        custom_list = CustomList.objects.create(owner=self.user, name=name)
        FeaturedListSync.objects.create(key=key, custom_list=custom_list)
        for number, item in enumerate(items, 1):
            CustomListItem.objects.create(custom_list=custom_list, item=item, position=number)
        return custom_list

    def set_up_the_greats(self):
        old = {
            "Nineties A": self.movie("Nineties A", year=1995, days_ago=11000),
            "Nineties B": self.movie("Nineties B", year=1997, days_ago=10000),
            "Nineties Once": self.movie("Nineties Once", year=1996, days_ago=10500),
            "Aughts": self.movie("Aughts", year=2005, days_ago=7000),
            "Seen": self.movie("Seen", year=1994, days_ago=11500, status=Status.COMPLETED.value),
        }
        self.featured("AFI's 100 Years...100 Movies (2007)", old["Nineties A"], old["Aughts"], old["Seen"])
        self.featured("1001 Movies You Must See Before You Die (2021 Edition)", old["Nineties A"], old["Nineties B"], old["Nineties Once"], old["Aughts"], old["Seen"])
        self.featured("BAFTA: Best Film", old["Nineties A"], old["Nineties B"], old["Aughts"], old["Seen"])
        return old

    def test_a_period_gets_its_greats_the_best_known_first(self):
        self.set_up_the_greats()

        found = self.choose(years=(1990, 1999))

        self.assertEqual([title for title, _, _ in found], ["Nineties A", "Nineties B"])

    def test_a_weekly_chart_does_not_make_a_title_great(self):
        found = self.movie("Charted", year=1996, days_ago=10500)
        self.featured("Streaming Charts", found, kind="chart")
        self.featured("Streaming Charts again", found, kind="chart")
        self.featured("The one canon list", found)

        self.assertEqual(self.titles(years=(1990, 1999)), [])

    def test_a_title_on_one_list_only_is_not_one_of_the_greats(self):
        self.set_up_the_greats()

        self.assertNotIn("Nineties Once", self.titles(years=(1990, 1999)))

    def test_a_title_they_have_seen_is_left_out(self):
        self.set_up_the_greats()

        self.assertNotIn("Seen", self.titles(classic=True))

    def test_asking_for_a_classic_has_no_period(self):
        self.set_up_the_greats()

        self.assertEqual(self.titles(classic=True), ["Nineties A", "Aughts", "Nineties B"])

    def test_the_reason_names_the_smallest_list_the_title_is_on(self):
        self.set_up_the_greats()

        first = self.choose(years=(1990, 1999))[0]

        self.assertEqual(first[2], "on AFI's 100 Years...100 Movies")

    def test_nothing_old_is_offered_unless_they_asked_for_it(self):
        self.set_up_the_greats()

        self.assertEqual(self.titles(), [])


class ReasonTests(PicksTestCase):
    """What is said under a poster is why this one for them, not about the data."""

    def genres(self, item, *names, language=None):
        """Give a title genres (and an original language), as a provider files them."""
        for name in names:
            ItemFilterFacet.objects.create(item=item, facet_type=ItemFilterFacet.FacetType.GENRE, value=name)
        if language:
            ItemFilterFacet.objects.create(item=item, facet_type=ItemFilterFacet.FacetType.ORIGINAL_LANGUAGE, value=language)

    def test_a_title_just_added_says_how_long_it_runs_and_how_it_feels(self):
        poor = self.movie("Cheap", status=Status.PLANNING.value, added=3, minutes=90)
        self.genres(poor, "Comedy", "Crime")

        self.assertEqual(self.choose(only=picks.SHELF), [("Cheap", picks.SHELF, "ninety minutes, funny and mean")])

    def test_how_long_it_runs_is_said_the_way_a_friend_would(self):
        said = {minutes: picks.length_words(minutes) for minutes in (3, 87, 90, 98, 105, 120, 130, 150, 170, 190)}

        self.assertEqual(
            said,
            {
                3: "five minutes",
                87: "eighty-five minutes",
                90: "ninety minutes",
                98: "a hundred minutes",
                105: "under two hours",
                120: "two hours",
                130: "over two hours",
                150: "two and a half hours",
                170: "close to three hours",
                190: "three hours",
            },
        )

    def test_a_long_wait_is_said_since_when_and_a_short_one_is_not(self):
        self.movie("Old", status=Status.PLANNING.value, added=200, minutes=100)
        self.movie("Fresh", status=Status.PLANNING.value, added=20, minutes=100)

        said = {title: why for title, _, why in self.choose(only=picks.SHELF)}

        self.assertTrue(said["Old"].startswith("waiting since "))
        self.assertNotIn("waiting", said["Fresh"])

    def test_one_with_nothing_true_to_say_has_no_reason_never_its_genre_and_year(self):
        film = self.movie("Plain", status=Status.PLANNING.value, added=20, minutes=None, year=2025)
        self.genres(film, "History", language="Korean")

        found = self.choose(only=picks.SHELF)

        self.assertEqual(found, [("Plain", picks.SHELF, "")])

    def test_a_set_says_each_kind_of_reason_once(self):
        for number, (days, name) in enumerate(((200, "A"), (150, "B"), (20, "C"))):
            film = self.movie(f"Shelf {name}", status=Status.PLANNING.value, added=days, minutes=95 + number)
            self.genres(film, "Thriller", "Crime")

        why = [why for _, _, why in self.choose(only=picks.SHELF)]

        self.assertEqual(len(set(why)), len(why))
        self.assertEqual(sum(text.startswith("waiting since") for text in why), 1, "only one says how long it waited")
        self.assertEqual(sum("minutes" in text for text in why), 1, "only one says its mood for tonight")

    def test_every_reason_fits_under_a_poster(self):
        long = self.movie("The Extraordinarily Long Title of a Film That Goes On", year=1995, days_ago=11000)
        self.love(long)
        heir = self.movie("The Extraordinarily Long Title of a Film That Goes On: Part Two", days_ago=300, rating=7.9)
        series = MediaSeries.objects.create(source="tmdb", series_id="7", media_type="movie", name="Long")
        MediaSeriesItem.objects.create(series=series, item=long, position=1)
        MediaSeriesItem.objects.create(series=series, item=heir, position=2)
        for number in range(4):
            self.movie(f"Shelf {number}", status=Status.PLANNING.value, added=20 + number * 100)

        why = [why for _, _, why in self.choose()]

        self.assertTrue(why)
        self.assertTrue(all(len(text) <= picks.REASON_WIDTH for text in why), why)


class WordsForReasonsTests(SimpleTestCase):
    """A name goes into a reason whole if it fits, or cut to its first part."""

    def test_a_name_that_fits_is_said_whole(self):
        self.assertEqual(picks.said("poor things", "{}, same director"), "poor things, same director")

    def test_a_long_name_is_cut_to_the_part_before_its_colon(self):
        self.assertEqual(picks.said("the lord of the rings: the two towers", "after {}"), "after the lord of the rings")

    def test_a_longer_way_of_saying_it_is_tried_first_and_a_shorter_one_after(self):
        self.assertEqual(picks.said("dune", "the next one after {}", "after {}"), "the next one after dune")
        self.assertEqual(picks.said("the lord of the rings: the return of the king", "the next one after {}", "after {}"), "after the lord of the rings")

    def test_a_name_that_fits_no_way_has_the_fallback_or_nothing(self):
        name = "the lord of the rings: the two towers"

        self.assertEqual(picks.said(name, "{}, same director", fallback="same director as one you loved"), "same director as one you loved")
        self.assertIsNone(picks.said(name, "{}, same director"))

    def test_numbers_are_said_in_words(self):
        self.assertEqual([picks.number_words(number) for number in (0, 9, 15, 20, 85, 99)], ["zero", "nine", "fifteen", "twenty", "eighty-five", "ninety-nine"])


class WarmedRowsTests(SimpleTestCase):
    """A set's pages are fetched ahead, the well-rated rows only."""

    @staticmethod
    def row(media_id, media_type="movie", source="tmdb"):
        """Return a search row as the app's search sends it."""
        return {"ref": {"source": source, "media_type": media_type, "media_id": media_id}}

    def test_only_the_rows_a_set_could_be_made_of_are_fetched(self):
        rows = [self.row("1"), self.row("2"), self.row("3"), self.row("4", "game", "igdb"), self.row("5", "tv")]
        votes = {
            ("tmdb", "movie", "1"): 30000,
            ("tmdb", "movie", "2"): 3500,
            ("tmdb", "movie", "3"): 98,
            ("igdb", "game", "4"): 30000,
            ("tmdb", "tv", "5"): 20000,
        }
        with patch("ai.guide.picks.detail_later") as later:
            picks.warm_rows(rows, votes)

        asked = [(call.args[0].media_type, call.args[0].media_id) for call in later.call_args_list]
        self.assertEqual(asked, [("movie", "1"), ("movie", "2"), ("tv", "5")], "a game's provider isn't asked, nor a row nobody rated")

    def test_rows_with_no_ratings_at_all_are_fetched_too(self):
        with patch("ai.guide.picks.detail_later") as later:
            picks.warm_rows([self.row("1"), self.row("2")], {})

        self.assertEqual(later.call_count, 2)

    def test_waiting_for_pages_ends_at_the_limit(self):
        never = Future()
        with patch("ai.guide.picks.wait_futures") as waited:
            picks.settle([never], wait=0.01)

        waited.assert_called_once_with([never], timeout=0.01)

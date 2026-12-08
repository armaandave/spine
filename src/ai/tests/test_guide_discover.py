from datetime import date, timedelta
from unittest.mock import patch

from django.test import SimpleTestCase, TestCase, override_settings

from ai.guide import discover, picks
from ai.tests.test_guide_picks import PicksTestCase
from app.models import Item, ItemFilterFacet, MediaTypes, Sources, Status
from lists.featured import registry
from lists.models import CustomList, CustomListItem, FeaturedListSync

TODAY = date(2026, 12, 3)
REAL_ACCLAIMED = picks.Chooser.acclaimed
# Titles with a number in them read as sequels, so these are named with letters.
LETTERS = "ABCDEFGH"
LOCAL_CACHE = {"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"}}


def row(title, number, *, kind="movie", day=date(2025, 5, 1), genres=("Drama",), score=7.8, votes=5000):
    """Return a title as a provider's discover found it."""
    return discover.Row(kind, "tmdb", str(number), title, "https://example.com/p.jpg", day, tuple(genres), score, votes)


class StageTests(SimpleTestCase):
    """The years widen before the list does; the feeling's tags go last."""

    def look(self, **asked):
        """Return each look's bar, and whether it keeps the feeling's tags."""
        return [(stage.bar, stage.mood) for stage in discover.stages(discover.Ask(**asked), TODAY)]

    def test_an_ordinary_ask_starts_recent_and_widens_to_any_year(self):
        stages = list(discover.stages(discover.Ask(), TODAY))

        self.assertEqual([stage.bar for stage in stages], ["recent", "older", "any"])
        self.assertEqual(stages[0].first, TODAY - timedelta(days=365 * 8))
        self.assertIsNone(stages[2].first)

    def test_a_feeling_has_one_last_look_without_its_tags(self):
        self.assertEqual(self.look(mood="sad")[-1], ("any", False))

    def test_what_just_came_out_looks_at_the_newest_first_and_then_further_back(self):
        stages = list(discover.stages(discover.Ask(new=True), TODAY))

        self.assertEqual([(stage.bar, stage.newest) for stage in stages], [("new", True)] * 2)
        self.assertEqual([(TODAY - stage.first).days for stage in stages], list(discover.NEW_DAYS))

    def test_a_period_they_named_is_the_only_look(self):
        stages = list(discover.stages(discover.Ask(years=(1990, 1999)), TODAY))

        self.assertEqual([(stage.first, stage.last) for stage in stages], [(date(1990, 1, 1), date(1999, 12, 31))])

    def test_classics_are_any_year_from_the_start(self):
        self.assertEqual(self.look(classic=True), [("any", True)])


class QueryTests(SimpleTestCase):
    """What TMDB is asked for."""

    def query(self, kind="movie", bar="recent", **asked):
        """Return the discover parameters for one look."""
        stage = discover.Stage(TODAY - timedelta(days=365), TODAY, bar, mood=asked.pop("tags", True), newest=bar == "new")
        return discover.tmdb_query(kind, discover.Ask(**asked), stage)

    def test_a_feeling_asks_for_its_genres_and_tags_and_not_for_its_opposites(self):
        query = self.query(mood="sad")

        self.assertEqual(query["with_genres"], discover.MOODS["sad"].film)
        self.assertEqual(query["with_keywords"], discover.MOODS["sad"].keywords)
        self.assertEqual(query["without_genres"], discover.MOODS["sad"].without)

    def test_the_last_look_leaves_the_tags_out_but_keeps_the_genres(self):
        query = self.query(mood="sad", tags=False)

        self.assertNotIn("with_keywords", query)
        self.assertIn("with_genres", query)

    def test_a_genre_they_named_beats_the_feelings_genres(self):
        query = self.query(genre="horror", mood="sad")

        self.assertEqual(query["with_genres"], discover.FILM_GENRES["horror"])

    def test_a_show_with_no_genre_of_its_kind_is_found_by_its_tag(self):
        query = self.query("tv", genre="horror")

        self.assertNotIn("with_genres", query)
        self.assertEqual(query["with_keywords"], discover.SHOW_KEYWORDS["horror"])

    def test_a_genre_neither_has_is_not_asked_for(self):
        self.assertIsNone(self.query(genre="made-up"))

    def test_a_length_their_region_and_a_family_rating_are_asked_for(self):
        query = self.query(mood="family", max_minutes=95, region="US")

        self.assertEqual(query["with_runtime.lte"], 95)
        self.assertEqual(query["watch_region"], "US")
        self.assertEqual(query["certification.lte"], "PG-13")

    def test_what_just_came_out_is_newest_first_and_not_held_to_a_region(self):
        query = self.query(bar="new", new=True, region="US")

        self.assertEqual(query["sort_by"], "primary_release_date.desc")
        self.assertNotIn("watch_region", query)
        self.assertEqual(query["primary_release_date.lte"], TODAY.isoformat())

    def test_a_show_is_dated_by_its_first_air_date(self):
        query = self.query("tv", bar="new", new=True)

        self.assertEqual(query["sort_by"], "first_air_date.desc")
        self.assertIn("first_air_date.gte", query)


@override_settings(CACHES=LOCAL_CACHE)
class RowsTests(SimpleTestCase):
    """What the providers send back, read once a day."""

    GENRES = {"genres": [{"id": 18, "name": "Drama"}, {"id": 10749, "name": "Romance"}]}

    def setUp(self):
        self.calls = []
        self.enterContext(patch("ai.guide.discover.services.api_request", side_effect=self.api))
        self.results = [
            {"id": 7, "title": "Past Lives", "poster_path": "/a.jpg", "release_date": "2023-06-02", "genre_ids": [18, 10749], "vote_average": 7.8, "vote_count": 3000},
            {"id": 8, "title": "No Poster", "poster_path": None, "release_date": "2024-01-01", "genre_ids": [18], "vote_average": 8, "vote_count": 900},
        ]

    def api(self, _provider, _method, url, **kwargs):
        """Answer as TMDB does, and remember what was asked."""
        self.calls.append(url)
        if url.endswith("/list"):
            return self.GENRES
        return {"results": self.results}

    def test_a_title_comes_with_its_genres_and_one_with_no_poster_is_left_out(self):
        found = discover.tmdb_rows("movie", discover.Ask(mood="sad"), next(discover.stages(discover.Ask(mood="sad"), TODAY)))

        self.assertEqual([(one.title, one.day, one.genres) for one in found], [("Past Lives", date(2023, 6, 2), ("Drama", "Romance"))])

    def test_the_same_ask_is_read_from_the_cache_the_second_time(self):
        ask = discover.Ask(mood="sad")
        stage = next(discover.stages(ask, TODAY))

        discover.tmdb_rows("movie", ask, stage)
        asked = len(self.calls)
        discover.tmdb_rows("movie", ask, stage)

        self.assertEqual(len(self.calls), asked)

    def test_the_kinds_take_turns_and_one_that_fails_has_none(self):
        ask = discover.Ask(kinds=("movie", "tv", "anime"))
        by_kind = {
            "movie": [row("Film A", 1), row("Film B", 2)],
            "tv": [row("Show A", 3, kind="tv")],
        }

        def read(kind, _ask, _stage, _page):
            if kind == "anime":
                raise RuntimeError("down")
            return by_kind[kind]

        with patch("ai.guide.discover.rows_of", side_effect=read):
            found = discover.rows(ask, next(discover.stages(ask, TODAY)))

        self.assertEqual([one.title for one in found], ["Film A", "Show A", "Film B"])

    def test_the_recommendations_leave_out_what_is_not_out_or_not_liked_enough(self):
        self.results = [
            {"id": 1, "title": "Good", "poster_path": "/a.jpg", "release_date": "2024-01-01", "genre_ids": [], "vote_average": 7.5, "vote_count": 2000},
            {"id": 2, "title": "Not out", "poster_path": "/a.jpg", "release_date": "2027-01-01", "genre_ids": [], "vote_average": 8, "vote_count": 2000},
            {"id": 3, "title": "Unloved", "poster_path": "/a.jpg", "release_date": "2024-01-01", "genre_ids": [], "vote_average": 4, "vote_count": 2000},
            {"id": 4, "title": "Few votes", "poster_path": "/a.jpg", "release_date": "2024-01-01", "genre_ids": [], "vote_average": 8, "vote_count": 5},
        ]

        found = discover.similar("movie", "329865", TODAY)

        self.assertEqual([one.title for one in found], ["Good"])


class ItemsTests(TestCase):
    """A title a provider found is stored once, with its genres."""

    def test_rows_become_items_with_their_genres_and_a_second_time_changes_nothing(self):
        found = [row("Past Lives", 7, genres=("Drama", "Romance")), row("Marty Supreme", 8)]

        first = discover.items_for(found)
        second = discover.items_for(found)

        self.assertEqual([item.pk for item in first], [item.pk for item in second])
        self.assertEqual(Item.objects.filter(source=Sources.TMDB.value, media_type=MediaTypes.MOVIE.value).count(), 2)
        genres = ItemFilterFacet.objects.filter(item=first[0], facet_type=ItemFilterFacet.FacetType.GENRE)
        self.assertEqual(sorted(genres.values_list("value", flat=True)), ["Drama", "Romance"])
        self.assertEqual(first[0].release_year, 2025)


class FeelingTests(PicksTestCase):
    """A feeling, a genre or what just came out is never empty-handed."""

    def sad(self, **asked):
        """Return the titles chosen for a good cry."""
        mood = discover.MOODS["sad"]
        return self.titles(mood="sad", genres=mood.names, avoid=mood.avoid, **asked)

    def test_a_feeling_is_filled_from_the_providers_in_their_order(self):
        self.asked.return_value = [row(f"Sad {LETTERS[number]}", 900 + number) for number in range(4)]

        self.assertEqual(self.sad(), ["Sad A", "Sad B", "Sad C", "Sad D"])

    def test_what_they_have_seen_or_were_shown_is_never_offered(self):
        seen = self.movie("Seen", status=Status.COMPLETED.value)
        shown = self.movie("Shown")
        self.asked.return_value = [row("Seen", seen.media_id), row("Shown", shown.media_id), row("Sad A", 901), row("Sad B", 902), row("Sad C", 903)]

        self.assertEqual(self.sad(skip={shown.pk}), ["Sad A", "Sad B", "Sad C"])

    def test_the_years_widen_until_there_are_enough_and_not_further(self):
        looks = {"recent": [row("Recent", 1)], "older": [row(f"Older {LETTERS[number]}", 10 + number) for number in range(4)], "any": [row("Old", 99)]}
        self.asked.side_effect = lambda _ask, stage, _pages: looks[stage.bar]

        self.assertEqual(self.sad(), ["Recent", "Older A", "Older B", "Older C", "Older D", "Old"])
        self.assertEqual(list(dict.fromkeys(call.args[1].bar for call in self.asked.call_args_list)), ["recent", "older", "any"])

        self.asked.reset_mock()
        looks["recent"] = [row(f"Recent {LETTERS[number]}", 20 + number) for number in range(6)]

        self.assertEqual(len(self.sad()), 6)
        self.assertEqual(len(self.asked.call_args_list), 1)

    def test_when_the_providers_have_too_few_the_greats_fill_in(self):
        self.asked.return_value = [row("Sad A", 901)]
        great = self.movie("Great", days_ago=2000)
        with patch("ai.guide.picks.Chooser.acclaimed", return_value=[picks.Pick(great, picks.WORLD, [], -2.0)]) as acclaimed:
            found = self.sad()

        self.assertEqual(found, ["Sad A", "Great"])
        self.assertEqual(acclaimed.call_args.args[0], picks.SUGGEST_MAX - 1)

    def test_a_planned_title_of_the_wrong_feeling_is_not_offered_for_it(self):
        comedy = self.movie("Funny", status=Status.PLANNING.value, added=60)
        ItemFilterFacet.objects.create(item=comedy, facet_type=ItemFilterFacet.FacetType.GENRE, value="Comedy")
        self.asked.return_value = [row(f"Sad {LETTERS[number]}", 900 + number) for number in range(3)]

        self.assertNotIn("Funny", self.sad())

    def plan(self, title, *genres):
        """Put a title on their planning with these genres."""
        item = self.movie(title, status=Status.PLANNING.value, added=60)
        for name in genres:
            ItemFilterFacet.objects.create(item=item, facet_type=ItemFilterFacet.FacetType.GENRE, value=name)
        return item

    def test_a_planned_title_is_offered_for_a_feeling_only_when_the_provider_says_it_fits(self):
        fits, loose = self.plan("Sentimental Value", "Drama"), self.plan("Marty Supreme", "Drama")
        self.asked.return_value = [row(f"Sad {LETTERS[number]}", 900 + number) for number in range(4)] + [row("Sentimental Value", fits.media_id)]

        mood = discover.MOODS["sad"]
        chosen = {title: source for title, source, _ in self.choose(mood="sad", genres=mood.names, avoid=mood.avoid)}

        self.assertEqual(chosen["Sentimental Value"], picks.SHELF)
        self.assertNotIn(loose.title, chosen)

    def test_with_the_providers_silent_a_planned_title_of_the_feelings_genres_still_counts(self):
        self.plan("Sentimental Value", "Drama")

        self.assertIn("Sentimental Value", self.sad())

    def test_a_genre_their_own_rows_lack_is_asked_of_the_providers(self):
        self.asked.return_value = [row(f"Scary {LETTERS[number]}", 900 + number, genres=("Horror",)) for number in range(3)]

        found = self.titles(genre="horror", genres=("Horror",))

        self.assertEqual(found, ["Scary A", "Scary B", "Scary C"])
        self.assertEqual(self.asked.call_args.args[0].genre, "horror")

    def test_what_just_came_out_is_the_providers_and_not_what_their_own_rows_say(self):
        self.movie("Old planned", status=Status.PLANNING.value, added=60, days_ago=3000)
        self.asked.return_value = [row(f"Fresh {LETTERS[number]}", 900 + number, day=TODAY - timedelta(days=20 * number)) for number in range(1, 4)]

        with patch("app.user_calendar.today", return_value=TODAY):
            found = self.titles(new=True)

        self.assertEqual(found, ["Fresh B", "Fresh C", "Fresh D"])

    def test_a_title_like_theirs_falls_back_on_the_providers_recommendations(self):
        arrival = self.movie("Arrival", year=2016, days_ago=3700)
        self.love(arrival)
        near = [row(f"Near {LETTERS[number]}", 900 + number) for number in range(3)]

        with patch("ai.guide.discover.similar", return_value=near):
            chosen = picks.choose(self.user, None, kinds=["movie"], like=(arrival, None))

        self.assertEqual([pick.item.title for pick in chosen], ["Near A", "Near B", "Near C"])
        self.assertTrue(all(pick.source == picks.LOVED for pick in chosen))

    def test_new_means_a_date_in_the_window_or_this_year_when_that_is_all_there_is(self):
        chooser = picks.Chooser(self.user, None, kinds=["movie"], new=True)
        today = chooser.today
        dated = self.movie("Dated", days_ago=30)
        old = self.movie("Old", days_ago=900)
        yearly = self.movie("Yearly", days_ago=900)
        Item.objects.filter(pk=yearly.pk).update(release_date=None, release_year=today.year)

        fits = {item.title: chooser.fresh_enough(Item.objects.get(pk=item.pk)) for item in (dated, old, yearly)}

        self.assertEqual(fits, {"Dated": True, "Old": False, "Yearly": True})


class NeverEmptyTests(PicksTestCase):
    """What to watch tonight is never empty, whatever they have seen or been shown."""

    def setUp(self):
        super().setUp()
        self.canon = iter([definition.key for definition in registry.all_definitions() if definition.kind == "canon"])

    def great(self, *items):
        """Put these titles on a featured list that says what is great."""
        key = next(self.canon)
        custom_list = CustomList.objects.create(owner=self.user, name=f"Great {key}")
        FeaturedListSync.objects.create(key=key, custom_list=custom_list)
        for place, item in enumerate(items, 1):
            CustomListItem.objects.create(custom_list=custom_list, item=item, position=place)

    def test_someone_who_has_seen_every_trending_title_still_gets_three(self):
        for rank in range(1, 6):
            self.trend(self.movie(f"Trending {LETTERS[rank - 1]}", days_ago=200, status=Status.COMPLETED.value), rank)
        self.asked.return_value = [row(f"Found {LETTERS[number]}", 900 + number) for number in range(1, 5)]

        found = self.titles()

        self.assertGreaterEqual(len(found), 3)
        self.assertFalse([title for title in found if title.startswith("Trending")])

    def test_with_a_provider_down_it_is_their_planning_then_the_well_loved_of_any_year(self):
        for rank in range(1, 4):
            self.trend(self.movie(f"Trending {LETTERS[rank - 1]}", days_ago=200, status=Status.COMPLETED.value), rank)
        self.movie("Planned", status=Status.PLANNING.value, added=90)
        self.great(*(self.movie(f"Loved {LETTERS[number]}", year=1990 + number, days_ago=9000 + number * 100) for number in range(5)))
        self.acclaimed.side_effect = REAL_ACCLAIMED

        found = self.titles()

        # Little is new, so the row is the three it never falls short of; old ones last.
        self.assertEqual(found[0], "Planned")
        self.assertEqual(len(found), 3)
        self.assertTrue(all(title.startswith("Loved") for title in found[1:]))

    def test_when_all_that_is_new_to_them_was_shown_it_comes_back_the_one_shown_longest_ago_first(self):
        shown = [self.movie(f"Big {LETTERS[rank - 1]}", days_ago=200) for rank in range(1, 5)]
        for rank, item in enumerate(shown, 1):
            self.trend(item, rank)
        latest_first = [shown[1].pk, shown[3].pk, shown[0].pk, shown[2].pk]

        found = self.titles(offered=latest_first)

        self.assertEqual(found, ["Big C", "Big A", "Big D", "Big B"])

    def test_what_is_new_still_comes_before_what_comes_back(self):
        items = [self.movie(f"Big {LETTERS[rank - 1]}", days_ago=200) for rank in range(1, 6)]
        for rank, item in enumerate(items, 1):
            self.trend(item, rank)

        found = self.titles(offered={item.pk for item in items[:4]})

        self.assertEqual(found[0], "Big E")
        self.assertEqual(sorted(found), [f"Big {LETTERS[rank - 1]}" for rank in range(1, 6)])

    def test_a_title_they_turned_down_never_comes_back(self):
        items = [self.movie(f"Big {LETTERS[rank - 1]}", days_ago=200) for rank in range(1, 5)]
        for rank, item in enumerate(items, 1):
            self.trend(item, rank)

        found = self.titles(skip={items[0].pk}, offered=[items[3].pk, items[2].pk, items[1].pk])

        self.assertEqual(found, ["Big B", "Big C", "Big D"])

    def test_every_kind_in_the_picker_holds_three(self):
        self.acclaimed.side_effect = REAL_ACCLAIMED
        for kind in picks.SUGGESTED_TYPES:
            self.great(*(Item.objects.create(source="tmdb", media_type=kind, media_id=f"{kind}{number}", title=f"{kind} {LETTERS[number]}", image="x", release_year=2000 + number) for number in range(4)))

        for kind in picks.SUGGESTED_TYPES:
            with self.subTest(kind):
                self.assertGreaterEqual(len(self.titles(kinds=[kind])), 3)

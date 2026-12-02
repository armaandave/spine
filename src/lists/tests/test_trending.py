from datetime import UTC, date, datetime
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import SimpleTestCase, TestCase

from app.models import Item, MediaTypes, Sources
from app.providers import quota
from lists import trending
from lists.featured.types import Entry
from lists.models import TrendingPick

SOURCES = {
    MediaTypes.MOVIE.value: Sources.TMDB.value,
    MediaTypes.TV.value: Sources.TMDB.value,
    MediaTypes.ANIME.value: Sources.MAL.value,
    MediaTypes.GAME.value: Sources.IGDB.value,
}
DAY = date(2026, 12, 2)


def make_item(media_type, media_id):
    return Item.objects.create(
        source=SOURCES[media_type],
        media_type=media_type,
        media_id=str(media_id),
        title=f"{media_type} {media_id}",
        image="https://example.com/p.jpg",
    )


def store(day, list_key, items):
    TrendingPick.objects.bulk_create(
        TrendingPick(day=day, list_key=list_key, rank=rank, item=item) for rank, item in enumerate(items, start=1)
    )


class PickTests(SimpleTestCase):
    def test_an_all_media_pick_takes_the_type_it_names(self):
        entry = trending.entry_from_pick("all", 1, {"title": "Grand Theft Auto VI", "type": "game", "year": 2026})
        self.assertEqual((entry.media_type, entry.year), (MediaTypes.GAME.value, 2026))
        self.assertEqual(trending.entry_from_pick("all", 2, {"title": "Man's Best Friend", "type": "album"}).media_type, "music")
        self.assertIsNone(trending.entry_from_pick("all", 3, {"title": "Serial", "type": "podcast"}))

    def test_a_myanimelist_link_counts_only_for_its_own_type(self):
        link = {"title": "Frieren", "link": "https://myanimelist.net/anime/52991/Sousou_no_Frieren"}
        self.assertEqual(trending.entry_from_pick("anime", 1, link).ids, {"mal": "52991"})
        self.assertEqual(trending.entry_from_pick("manga", 1, link).ids, {})

    def test_titles_agree_on_most_of_the_picks_words(self):
        self.assertTrue(trending.titles_agree("Frieren", "Frieren: Beyond Journey's End Season 2"))
        self.assertTrue(trending.titles_agree("Kaiju No. 8", "Kaiju No. 8"))
        self.assertFalse(trending.titles_agree("One Piece", "One Punch Man"))


class LinkCheckTests(SimpleTestCase):
    def check(self, title, metadata):
        entry = Entry(1, title, year=2026, media_type=MediaTypes.MANGA.value, ids={"mal": "126287"})
        with patch("app.providers.services.get_media_metadata", return_value=metadata):
            return trending._checked_link(entry)

    def test_a_link_naming_the_pick_is_kept_with_its_main_title_and_start_year(self):
        metadata = {
            "title": "Sousou no Frieren",
            "display_title": "Frieren: Beyond Journey's End",
            "details": {"start_date": "2020-04-28"},
        }
        entry = self.check("Frieren", metadata)
        self.assertEqual((entry.ids, entry.title, entry.year), ({"mal": "126287"}, "Sousou no Frieren", 2020))

    def test_a_link_naming_another_title_is_dropped_for_a_title_search(self):
        entry = self.check("One Piece", {"title": "One Punch Man", "display_title": ""})
        self.assertEqual((entry.ids, entry.title), ({}, "One Piece"))


class AnimeTitleTests(SimpleTestCase):
    def test_an_anime_named_by_either_title_becomes_its_myanimelist_entry(self):
        result = {
            "media_id": 59000,
            "source": "mal",
            "title": "Ao no Hako Season 2",
            "display_title": "Blue Box Season 2",
            "release_date": "2026-10-04",
        }
        with patch("app.providers.services.search", return_value={"results": [result]}):
            found = [
                trending._anime_by_title(Entry(1, title, year=2026, media_type="anime"))
                for title in ("Blue Box Season 2", "Ao no Hako Season 2", "Ranma1/2 Season 3")
            ]
        self.assertEqual((found[0].ids, found[0].title, found[0].year), ({"mal": "59000"}, "Ao no Hako Season 2", 2026))
        self.assertEqual(found[1].ids, {"mal": "59000"})
        self.assertEqual((found[2].ids, found[2].title), ({}, "Ranma1/2 Season 3"))


class MatchTests(TestCase):
    def setUp(self):
        cache.clear()

    def test_a_pick_found_by_title_search_becomes_an_item(self):
        result = {
            "media_id": "1100000",
            "source": "tmdb",
            "media_type": "movie",
            "title": "The Hunger Games: Sunrise on the Reaping",
            "image": "https://image.tmdb.org/t/p/w500/x.jpg",
            "release_date": "2026-11-20",
        }
        entry = Entry(1, "The Hunger Games: Sunrise on the Reaping", year=2026, media_type="movie")
        with patch("app.providers.services.search", return_value={"results": [result]}):
            items = trending.match_entries([entry])
        self.assertEqual((items[0].media_id, items[0].title), ("1100000", "The Hunger Games: Sunrise on the Reaping"))

    def test_a_myanimelist_call_that_must_wait_misses_its_pick_without_stopping_the_day(self):
        wait = quota.Deferred("mal", datetime(2026, 12, 3, tzinfo=UTC), "is out of today's budget")
        entry = Entry(1, "Frieren", year=2023, media_type="anime", ids={"mal": "52991"})
        with (
            patch("app.providers.services.get_media_metadata", side_effect=wait),
            patch("app.providers.services.search", side_effect=wait),
        ):
            self.assertEqual(trending.match_entries([entry]), {})


class ImportTests(TestCase):
    def setUp(self):
        self.items = {title: make_item(MediaTypes.MOVIE.value, index) for index, title in enumerate("ABCDE")}

    def import_day(self, day, lists):
        def by_title(entries):
            return {index: self.items[entry.title] for index, entry in enumerate(entries) if entry.title in self.items}

        with patch("lists.trending.match_entries", side_effect=by_title):
            return trending.import_day({"day": day.isoformat(), "lists": lists})

    def picks(self, day, list_key):
        return list(TrendingPick.objects.filter(day=day, list_key=list_key).order_by("rank").values_list("item__title", flat=True))

    def test_a_list_keeps_its_found_picks_in_order_once_each(self):
        self.import_day(DAY, {"movie": [{"title": "B"}, {"title": "Unknown"}, {"title": "A"}, {"title": "B"}, {"title": "C"}]})
        self.assertEqual(self.picks(DAY, "movie"), ["movie 1", "movie 0", "movie 2"])

    def test_a_list_finding_too_few_picks_keeps_its_previous_day(self):
        self.import_day(date(2026, 12, 1), {"movie": [{"title": "A"}, {"title": "B"}, {"title": "C"}]})
        outcome = self.import_day(DAY, {"movie": [{"title": "D"}, {"title": "Unknown"}]})
        self.assertIn("kept the previous list", outcome["movie"])
        self.assertEqual(self.picks(DAY, "movie"), [])
        self.assertEqual(len(self.picks(date(2026, 12, 1), "movie")), 3)

    def test_days_older_than_a_month_are_removed(self):
        store(date(2026, 10, 1), "movie", [self.items["A"]])
        self.import_day(DAY, {"movie": [{"title": "A"}, {"title": "B"}, {"title": "C"}]})
        self.assertFalse(TrendingPick.objects.filter(day=date(2026, 10, 1)).exists())


class ViewerTests(TestCase):
    def test_all_media_first_without_turned_off_types_then_each_type_in_turn(self):
        viewer = get_user_model().objects.create_user(username="viewer", password="x", game_enabled=False)
        movies = [make_item(MediaTypes.MOVIE.value, index) for index in range(4)]
        shows = [make_item(MediaTypes.TV.value, index) for index in range(2)]
        game = make_item(MediaTypes.GAME.value, 1)
        store(DAY, "all", [game, movies[0], shows[0]])
        store(date(2026, 11, 29), "movie", [movies[3]])
        store(date(2026, 11, 30), "movie", movies[:3])  # the movie list's newest day
        store(DAY, "tv", [shows[1]])
        store(DAY, "game", [game])
        items, day = trending.items_for(viewer, limit=5)
        self.assertEqual(items, [movies[0], shows[0], movies[1], shows[1], movies[2]])
        self.assertEqual(day, DAY)

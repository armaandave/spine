"""What they want it for comes before what is big this week."""

from datetime import date
from types import SimpleNamespace
from unittest.mock import patch

from django.test import SimpleTestCase

from ai.guide import named, picks
from ai.tests.test_guide_discover import LETTERS, row
from ai.tests.test_guide_named import row_of
from ai.tests.test_guide_picks import NETFLIX, PicksTestCase
from app.models import Item, MediaTypes, Sources

WEEKEND = 960


def album(title, media_id, year):
    """Return an album the model named and its provider has: (row, page)."""
    return row_of(title, media_id, source="musicbrainz", kind="music"), {"details": {"release_date": f"{year}-05-01"}}


def book(title, media_id, year):
    """Return a book the model named and its provider has: (row, page)."""
    return row_of(title, media_id, source="hardcover", kind="book"), {"details": {"release_date": f"{year}-05-01", "number_of_pages": 150}}


def film(title, media_id, year, *, streams=True):
    """Return a film the model named and the app's search has: (row, page)."""
    page = {"details": {"release_date": f"{year}-05-01"}, "providers": {"US": {"flatrate": [NETFLIX]} if streams else {}}}
    return row_of(title, media_id, source="tmdb", kind="movie"), page


class OccasionTestCase(PicksTestCase):
    """The model names what it names, the providers have it, the charts are a list."""

    def setUp(self):
        super().setUp()
        self.names = []
        self.candidates = self.enterContext(patch("ai.guide.named.candidates", side_effect=lambda *_asked: self.names))

    def chart(self, title, kind="music", source=Sources.MUSICBRAINZ.value):
        """Put a title that everyone is on this week on the list, as this year's."""
        self.number += 1
        item = Item.objects.create(
            source=source,
            media_type=kind,
            media_id=f"chart{self.number}",
            title=title,
            image="https://example.com/c.jpg",
            release_date=self.today,
            release_year=self.today.year,
        )
        self.trend(item, self.number)
        return item

    def offered(self, kind="music", **asked):
        """Return the titles offered for a kind, in the order offered."""
        return self.titles(kinds=[kind], **asked)


class NamedFirstTests(OccasionTestCase):
    """The titles the model names for what they said come first."""

    def test_an_album_for_cooking_is_the_models_names_and_not_the_chart(self):
        self.chart("Everyone's Album")
        self.names = [album("Kitchen Groove", "1", 2023), album("Sunday Sauce", "2", 2021), album("Low Heat", "3", 2024)]

        found = self.offered(occasion="cooking", said="an album for cooking")

        self.assertEqual(sorted(found), ["Kitchen Groove", "Low Heat", "Sunday Sauce"])

    def test_the_model_is_told_what_they_said_and_what_it_is_for(self):
        self.names = [album("Kitchen Groove", "1", 2023)]

        self.offered(occasion="cooking", said="an album for cooking")

        self.assertEqual(self.candidates.call_args.args[2:], ({"music": ""}, "an album for cooking", "cooking"))

    def test_a_feeling_is_what_it_is_for_in_its_own_words(self):
        self.names = [album("Kitchen Groove", "1", 2023)]

        self.offered(mood="sad", said="something sad")

        self.assertEqual(self.candidates.call_args.args[4], "a good cry")

    def test_what_just_came_out_and_a_bare_ask_are_the_charts_own_and_the_model_names_nothing(self):
        self.chart("Everyone's Album")

        self.offered(new=True, occasion="cooking")
        self.offered()

        self.candidates.assert_not_called()

    def test_the_charts_only_fill_what_is_left(self):
        self.chart("Everyone's Album")
        self.names = [album("Kitchen Groove", "1", 2023), album("Sunday Sauce", "2", 2021)]

        found = self.offered(occasion="cooking")

        # Two names and no chart: this week's lists are left out of an occasion's set.
        self.assertEqual(sorted(found), ["Kitchen Groove", "Sunday Sauce"])

    def test_three_named_for_a_feeling_are_the_whole_set(self):
        planned = Item.objects.create(source=Sources.MUSICBRAINZ.value, media_type="music", media_id="own", title="Their Own", image="x", release_year=2024)
        self.names = [album("Kitchen Groove", "1", 2023), album("Sunday Sauce", "2", 2021), album("Low Heat", "3", 2024)]

        with patch.object(picks.Chooser, "shelf", side_effect=lambda *_args: [picks.Pick(planned, picks.SHELF, [(picks.WAITING, "waiting since june")], 1.0)]):
            found = self.offered(mood="sad", said="something sad")

        self.assertEqual(sorted(found), ["Kitchen Groove", "Low Heat", "Sunday Sauce"])
        self.asked.assert_not_called()

    def test_with_nothing_named_in_time_it_is_what_everyone_is_on_and_not_what_nobody_knows(self):
        self.chart("Everyone's Album")

        self.assertEqual(self.offered(occasion="cooking"), ["Everyone's Album"])

    def test_the_names_come_before_what_they_loved_and_that_before_the_planning(self):
        liked = Item.objects.create(source=Sources.MUSICBRAINZ.value, media_type="music", media_id="loved", title="Their Favorite", image="x", release_year=2022)
        self.love(liked)
        self.names = [album("Kitchen Groove", "1", 2023)]
        follows = Item.objects.create(source=Sources.MUSICBRAINZ.value, media_type="music", media_id="next", title="Follows It", image="x", release_year=2024)

        with patch.object(picks.Chooser, "loved", side_effect=lambda *_args: [picks.Pick(follows, picks.LOVED, [(picks.NEXT, "the next one")], 1.0)]):
            found = self.offered(occasion="cooking")

        self.assertEqual(found[:2], ["Kitchen Groove", "Follows It"])


class NamedBeforeChartsTests(OccasionTestCase):
    """What the model named comes before every title of the charts, old or new."""

    def finds(self, count, *, genres=("Drama",)):
        """Have discover find recent albums, as it fills in a short row."""
        self.asked.return_value = [row(f"Find {LETTERS[number]}", 800 + number, kind="music", genres=genres) for number in range(count)]

    def test_an_old_title_the_model_named_still_comes_before_a_recent_one_of_the_charts(self):
        self.names = [album("Kitchen Groove", "1", 2023), album("Old Soul", "2", 1995)]
        self.finds(4, genres=("Jazz",))

        found = self.offered(occasion="cooking")

        self.assertEqual(found[:2], ["Kitchen Groove", "Old Soul"])

    def test_with_three_new_ones_named_the_older_ones_are_left_out(self):
        self.names = [album("Old Soul", "1", 1995), album("New A", "2", 2024), album("Older Still", "3", 1980), album("New B", "4", 2023), album("New C", "5", 2022)]

        found = self.offered(occasion="cooking")

        self.assertEqual(found, ["New A", "New B", "New C"])

    def test_with_fewer_than_three_new_ones_named_the_older_ones_are_named_too_before_anything_else(self):
        self.names = [album("New A", "1", 2024), album("Old Soul", "2", 1995), album("Older Still", "3", 1980)]
        self.finds(4, genres=("Jazz",))

        found = self.offered(occasion="cooking")

        self.assertEqual(found[:3], ["New A", "Old Soul", "Older Still"])

    def test_the_newest_of_the_named_come_first(self):
        self.names = [album("Middle Years", "1", 2018), album("Brand New", "2", 2026), album("Last Year", "3", 2025)]

        self.assertEqual(self.offered(occasion="cooking"), ["Brand New", "Last Year", "Middle Years"])


class WithAReasonTests(OccasionTestCase):
    """A chart title with nothing to say for it has no place: three good beat six."""

    def finds(self, *genres):
        """Have discover find recent albums of these genres, one each."""
        self.asked.return_value = [row(f"Find {LETTERS[number]}", 800 + number, kind="music", genres=(genre,) if genre else ()) for number, genre in enumerate(genres)]

    def test_a_title_of_the_charts_with_no_reason_is_left_out_while_three_remain(self):
        self.names = [album("Kitchen Groove", "1", 2023), album("Sunday Sauce", "2", 2021)]
        self.finds("Comedy", "", "Romance", "")

        found = self.offered(mood="sad")

        self.assertEqual(sorted(found), ["Find A", "Find C", "Kitchen Groove", "Sunday Sauce"])

    def test_a_title_with_no_reason_stays_when_without_it_there_are_not_three(self):
        self.names = [album("Kitchen Groove", "1", 2023)]
        self.finds("Comedy", "", "")

        found = self.offered(mood="sad")

        self.assertEqual(found, ["Kitchen Groove", "Find A", "Find B", "Find C"])

    def test_a_title_they_named_needs_no_reason(self):
        self.names = [album("Kitchen Groove", "1", 2023), album("Sunday Sauce", "2", 2021), album("Low Heat", "3", 2024)]
        self.finds("", "")

        found = self.offered(mood="sad")

        self.assertEqual(sorted(found), ["Kitchen Groove", "Low Heat", "Sunday Sauce"])


class TimeTests(OccasionTestCase):
    """Someone is waiting: the providers' lists are not looked at forever."""

    def test_three_named_for_exactly_this_are_enough_and_no_list_is_looked_at(self):
        self.names = [album("New A", "1", 2024), album("Old Soul", "2", 1995), album("Older Still", "3", 1980)]

        self.assertEqual(self.offered(occasion="cooking"), ["New A", "Old Soul", "Older Still"])
        self.asked.assert_not_called()

    def test_past_its_time_a_suggestion_takes_the_one_look_it_hasnt_had_and_no_more(self):
        with patch.object(picks, "LOOKS_BUDGET", -1):
            self.offered(occasion="cooking")
        late = self.asked.call_count
        self.asked.reset_mock()
        self.offered(occasion="cooking")

        self.assertEqual(late, 1)
        self.assertGreater(self.asked.call_count, 1)


class RecentFirstTests(OccasionTestCase):
    """At least half are recent, and recent ones come first, in every kind."""

    def test_recent_books_lead_and_the_classics_named_only_follow_them(self):
        self.names = [book("Old Classic", "1", 1952), book("Newish", "2", 2018), book("New One", "3", 2024), book("Another Old", "4", 1937)]

        found = self.offered("book", occasion="the plane", max_minutes=300)

        # Two new ones make no row: the older ones named are named too, after them.
        self.assertEqual(found[:2], ["New One", "Newish"])
        self.assertEqual(sorted(found[2:]), ["Another Old", "Old Classic"])

    def test_the_model_is_asked_for_titles_of_the_last_ten_years_first(self):
        with patch.object(named.model_api, "stream") as stream, patch.object(named.model_api, "warm_client"):
            named.ask({"book": "200 pages at most"}, "a short book for the plane", "the plane")

        body = stream.call_args.args[0][1]["content"]
        self.assertIn('"recent_since": 2016', body)
        self.assertIn("a short book for the plane", body)
        self.assertIn('"for": "the plane"', body)


class WatchableTests(OccasionTestCase):
    """A film or show the model names has to be out and to watch now."""

    def test_a_film_the_model_names_that_nothing_streams_is_left_out(self):
        self.names = [film("On Netflix", "1", 2025), film("Nowhere", "2", 2021, streams=False), film("Also There", "3", 2024), film("And This", "4", 2023)]

        found = self.offered("movie", occasion="with my mom")

        self.assertNotIn("Nowhere", found)
        self.assertEqual(sorted(found), ["Also There", "And This", "On Netflix"])


class SpeakableTests(SimpleTestCase):
    """The title he names first is one there is something real to say of."""

    chooser = SimpleNamespace(
        today=date(2026, 12, 3),
        age=lambda pick: picks.Chooser.age(SimpleNamespace(today=date(2026, 12, 3)), pick),
        page=lambda item: {"synopsis": "A thief takes one last job."} if item.title == "Told Of" else None,
    )

    @staticmethod
    def pick(title, year, source=picks.WORLD, reasons=(), *, named=False):
        item = Item(title=title, media_type=MediaTypes.MOVIE.value, release_year=year)
        return picks.Pick(item, source, list(reasons), named=named)

    def first(self, *found):
        return picks.speakable_first(self.chooser, list(found), tiered=True)[0].item.title

    def test_a_trending_title_is_not_first_when_another_of_its_age_has_more_to_say(self):
        trending = self.pick("Big This Week", 2026, reasons=[(picks.EVERYONE, "big this week")])
        theirs = self.pick("Their Own", 2026, picks.LOVED, [(picks.GAVE, "you gave it a 5")])

        self.assertEqual(self.first(trending, theirs), "Their Own")

    def test_a_trending_title_of_an_earlier_year_is_not_one_he_knows_for_that(self):
        trending = self.pick("Last Year's", 2025, reasons=[(picks.EVERYONE, "big this week")])
        theirs = self.pick("Their Own", 2026, picks.SHELF)

        self.assertEqual(self.first(trending, theirs), "Their Own")

    def test_a_trending_title_whose_page_says_what_it_is_about_is_one_he_can_talk_about(self):
        told = self.pick("Told Of", 2026, reasons=[(picks.EVERYONE, "big this week")])
        theirs = self.pick("Their Own", 2026, picks.LOVED)

        self.assertEqual(self.first(told, theirs), "Told Of")

    def test_a_title_the_model_named_and_a_great_one_are_things_to_say_something_of(self):
        trending = self.pick("Big This Week", 2026, reasons=[(picks.EVERYONE, "big this week")])
        great = self.pick("A Great", 2026, reasons=[(picks.GREAT, "on the oscars list")])
        chosen = self.pick("Chosen", 2026, named=True)

        self.assertEqual(self.first(trending, chosen), "Chosen")
        self.assertEqual(self.first(trending, great), "A Great")

    def test_with_nothing_to_say_of_any_of_its_age_a_title_of_the_middle_years_that_has_goes_first(self):
        trending = self.pick("Big This Week", 2026, reasons=[(picks.EVERYONE, "big this week")])
        also = self.pick("Big Too", 2025, reasons=[(picks.EVERYONE, "everyone's on it this week")])
        waiting = self.pick("Waiting Long", 2018, picks.SHELF, [(picks.WAITING, "waiting since june")])

        self.assertEqual(self.first(trending, also, waiting), "Waiting Long")

    def test_an_older_title_never_jumps_ahead_of_the_new_ones(self):
        trending = self.pick("Big This Week", 2026, reasons=[(picks.EVERYONE, "big this week")])
        classic = self.pick("A Classic", 1995, picks.LOVED)

        self.assertEqual(self.first(trending, classic), "Big This Week")

    def test_when_nothing_has_more_to_say_the_order_stays(self):
        one = self.pick("One", 2026, reasons=[(picks.EVERYONE, "big this week")])
        two = self.pick("Two", 2026)

        self.assertEqual(self.first(one, two), "One")

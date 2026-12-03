from datetime import date, timedelta
from decimal import Decimal

from django.contrib.auth import get_user_model
from django.test import TestCase

from ai.guide import history, picks
from ai.models import Chat, Turn
from ai.tests.test_guide_discover import LETTERS, REAL_ACCLAIMED, row
from ai.tests.test_guide_picks import PicksTestCase
from app.models import Anime, Item, Sources, Status
from lists.featured import registry
from lists.models import CustomList, CustomListItem, FeaturedListSync, TrendingPick

WATCH = ["movie", "tv", "anime"]
LEADS = picks.LEADING["watch"]


class MixedKindsTests(PicksTestCase):
    """With no kind picked a set is films and shows first, never all one kind."""

    def chart(self, kind, name, rank):
        """Put a recent, well rated title of a kind at a place on this week's chart."""
        item = Item.objects.create(
            source=Sources.TMDB.value,
            media_type=kind,
            media_id=f"{kind}-{name}",
            title=f"{kind.title()} {name}",
            image="https://example.com/poster.jpg",
            release_date=self.today - timedelta(days=200),
            release_year=(self.today - timedelta(days=200)).year,
            imdb_rating=Decimal("7.5"),
        )
        self.trend(item, rank)
        return item

    def kinds_of(self, **asked):
        """Return how many of each kind were offered."""
        found = {}
        for pick in picks.choose(self.user, None, kinds=asked.pop("kinds", WATCH), leading=asked.pop("leading", LEADS), **asked):
            found[pick.item.media_type] = found.get(pick.item.media_type, 0) + 1
        return found

    def test_anime_is_one_of_the_six_at_most(self):
        for rank, name in enumerate(LETTERS[:6], 1):
            self.chart("anime", name, rank)
        for rank, name in enumerate(LETTERS[:3], 7):
            self.chart("movie", name, rank)

        self.assertEqual(self.kinds_of(), {"anime": 1, "movie": 3})

    def test_one_kind_that_leads_holds_four_of_the_six_at_most(self):
        for rank, name in enumerate(LETTERS[:6], 1):
            self.chart("movie", name, rank)
        for rank, name in enumerate(LETTERS[:2], 7):
            self.chart("tv", name, rank)

        self.assertEqual(self.kinds_of(), {"movie": 4, "tv": 2})

    def test_the_kind_they_pick_is_all_of_it(self):
        for rank, name in enumerate(LETTERS[:6], 1):
            self.chart("anime", name, rank)
        self.chart("movie", "A", 7)

        self.assertEqual(self.kinds_of(kinds=["anime"]), {"anime": 6})

    def test_with_nothing_but_one_kind_left_it_is_offered_rather_than_nothing(self):
        for rank, name in enumerate(LETTERS[:4], 1):
            self.chart("anime", name, rank)

        self.assertEqual(self.kinds_of(), {"anime": 4})

    def test_what_was_shown_of_the_leading_kinds_comes_back_before_more_anime(self):
        shown = [self.chart(kind, name, rank) for rank, (kind, name) in enumerate((("movie", "A"), ("tv", "A"), ("movie", "B")), 1)]
        for rank, name in enumerate(LETTERS[:5], 4):
            self.chart("anime", name, rank)

        found = self.kinds_of(offered=[item.pk for item in shown])

        self.assertEqual(found, {"movie": 2, "tv": 1, "anime": 1})

    def test_without_a_leading_kind_no_kind_holds_more_than_three(self):
        for rank, name in enumerate(LETTERS[:5], 1):
            self.chart("movie", name, rank)
        for rank, name in enumerate(LETTERS[:3], 6):
            self.chart("anime", name, rank)

        self.assertEqual(self.kinds_of(leading=()), {"movie": 3, "anime": 3})


class YoungFirstTests(PicksTestCase):
    """Unless older things are asked for, a set is new: the first three are young."""

    def young(self, count, *, rank=1):
        """Make films from the last year or so, big this week."""
        items = [self.movie(f"Young {LETTERS[number]}", days_ago=200) for number in range(count)]
        for place, item in enumerate(items, rank):
            self.trend(item, place)
        return items

    def old_finds(self, count):
        """Have the providers' own finds be old films, as when little else is left."""
        self.asked.return_value = [row(f"Old {LETTERS[number]}", 900 + number, day=date(2001, 5, 1)) for number in range(count)]

    def test_asked_again_after_everything_new_was_shown_the_new_ones_come_back_before_any_old_one(self):
        shown = self.young(3)
        self.old_finds(5)

        found = self.titles(offered=[shown[2].pk, shown[0].pk, shown[1].pk])

        # The one shown longest ago first, and not one old title.
        self.assertEqual(found, ["Young B", "Young A", "Young C"])

    def test_at_most_one_old_title_in_a_row_and_it_is_last(self):
        self.young(2)
        self.old_finds(5)

        found = self.titles()

        self.assertEqual(found[:2], ["Young A", "Young B"])
        self.assertEqual(len(found), 3)
        self.assertTrue(found[2].startswith("Old"))

    def test_a_title_from_the_middle_years_comes_first_only_when_no_young_one_has_anything_to_say(self):
        self.young(3, rank=2)
        middle = self.movie("Middle", year=2018, status=Status.PLANNING.value, added=200)
        self.trend(middle, 1)

        found = self.titles()

        # Its own planning, waiting since the spring, is what he can speak of: the young
        # ones are only big this week. They follow it, and it is never after them again.
        self.assertEqual(found[0], "Middle")
        self.assertEqual(sorted(found[1:]), ["Young A", "Young B", "Young C"])

    def test_with_little_that_is_new_the_row_still_has_three(self):
        self.young(1)
        self.old_finds(5)

        found = self.titles()

        self.assertEqual(found[0], "Young A")
        self.assertEqual(len(found), 3)

    def test_older_things_asked_for_are_not_held_back(self):
        self.young(1)
        self.old_finds(5)

        found = self.titles(classic=True)

        self.assertGreater(len([title for title in found if title.startswith("Old")]), 1)


class LaterPartTests(PicksTestCase):
    """Never a season two, or a sequel of something they never started."""

    def found(self, *rows, **asked):
        """Return the titles the providers' own finds give for these rows."""
        self.asked.return_value = list(rows)
        return self.titles(kinds=["anime"], **asked)

    def test_a_title_that_says_it_is_a_later_season_is_not_found(self):
        found = self.found(
            row("Hit Show", 1, kind="anime"),
            row("Hit Show 2nd Season", 2, kind="anime"),
            row("Other Hit", 3, kind="anime"),
            row("Third Hit", 4, kind="anime"),
        )

        self.assertEqual(found, ["Hit Show", "Other Hit", "Third Hit"])

    def test_a_page_that_names_a_prequel_they_never_started_leaves_the_title_out(self):
        self.pages["5"] = {"related": {"relations": [{"relation": "Prequel", "source": "mal", "media_type": "anime", "media_id": 77}]}}
        rows = (row("Next Chapter", 5, kind="anime"), row("Hit Show", 1, kind="anime"), row("Other Hit", 3, kind="anime"), row("Third Hit", 4, kind="anime"))

        self.assertEqual(self.found(*rows), ["Hit Show", "Other Hit", "Third Hit"])

    def test_the_same_title_is_offered_once_they_have_started_its_prequel(self):
        self.pages["5"] = {"related": {"relations": [{"relation": "Prequel", "source": "mal", "media_type": "anime", "media_id": 77}]}}
        first = Item.objects.create(source=Sources.MAL.value, media_type="anime", media_id="77", title="First Chapter", image="x")
        Anime.objects.create(user=self.user, item=first, status=Status.IN_PROGRESS.value)
        rows = (row("Next Chapter", 5, kind="anime"), row("Hit Show", 1, kind="anime"), row("Other Hit", 3, kind="anime"))

        self.assertIn("Next Chapter", self.found(*rows))


class TiersTests(PicksTestCase):
    """New and recent first; then what was shown, the longest ago first; then older."""

    def setUp(self):
        super().setUp()
        self.acclaimed.side_effect = REAL_ACCLAIMED
        self.canon = iter([definition.key for definition in registry.all_definitions() if definition.kind == "canon"])

    def great(self, *items):
        """Put these titles on a featured list that says what is great."""
        custom_list = CustomList.objects.create(owner=self.user, name="Greats")
        FeaturedListSync.objects.create(key=next(self.canon), custom_list=custom_list)
        for place, item in enumerate(items, 1):
            CustomListItem.objects.create(custom_list=custom_list, item=item, position=place)

    def old(self, count):
        """Make older titles that are on a list of the greats."""
        self.great(*(self.movie(f"Old {LETTERS[number]}", year=1990 + number, days_ago=9000 + number * 100) for number in range(count)))

    def recent_shown(self, count):
        """Make recent titles on this week's chart, the first the biggest."""
        items = [self.movie(f"Big {LETTERS[number]}", days_ago=200) for number in range(count)]
        for rank, item in enumerate(items, 1):
            TrendingPick.objects.create(day=self.today, list_key="all", rank=rank, item=item)
        return items

    def test_older_titles_wait_while_enough_that_was_shown_and_is_recent_can_come_back(self):
        shown = self.recent_shown(4)
        self.old(5)

        found = self.titles(offered=[item.pk for item in reversed(shown)])

        self.assertEqual(found, [item.title for item in shown])

    def test_older_titles_follow_what_came_back_when_that_is_too_few(self):
        shown = self.recent_shown(2)
        self.old(5)

        found = self.titles(offered=[shown[0].pk, shown[1].pk])

        self.assertEqual(found[:2], [shown[1].title, shown[0].title])
        self.assertTrue(all(title.startswith("Old") for title in found[2:]))
        self.assertGreaterEqual(len(found), picks.SUGGEST_MIN)

    def test_what_is_recent_and_new_to_them_still_leads(self):
        shown = self.recent_shown(3)
        fresh = self.movie("Fresh", days_ago=190)
        TrendingPick.objects.create(day=self.today, list_key="all", rank=9, item=fresh)

        found = self.titles(offered=[item.pk for item in shown])

        self.assertEqual(found[0], "Fresh")
        self.assertEqual(sorted(found[1:]), sorted(item.title for item in shown))


class ShownOrderTests(TestCase):
    """The titles shown are remembered, the latest first, each once."""

    def test_the_latest_suggestion_is_first_and_a_title_shown_again_counts_once(self):
        user = get_user_model().objects.create_user(username="shown-order", password="strong-password-123")
        chat = Chat.objects.create(user=user, is_guide=True)
        for held in ([1, 2, 3], [4, 2, 5]):
            Turn.objects.create(chat=chat, state=Turn.SAVED, done=True, view={"kind": "suggest"}, held_ids=held)

        self.assertEqual(history.offered(chat), [4, 2, 5, 1, 3])

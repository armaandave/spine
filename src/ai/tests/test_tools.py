import json
from datetime import UTC, date, datetime
from decimal import Decimal
from unittest.mock import patch
from zoneinfo import ZoneInfo

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from ai import tools
from ai.models import McpToken
from app.models import DiaryEntry, Item, MediaLike, MediaTypes, Movie, Sources, Status
from lists.models import CustomListItem

URL = "/api/v1/mcp/"
MOVIE_METADATA = {"title": "Arrival", "image": "https://example.com/arrival.jpg"}


class ToolCallTests(TestCase):
    """Tools change and read the person's data through the app's own endpoints."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="tool-user", password="strong-password-123")
        _, self.key = McpToken.issue(self.user, "Claude")
        self.client = APIClient()

    def call(self, tool_name, /, **arguments):
        """Call a tool over MCP; return its parsed result and whether it failed."""
        answer = self.client.post(
            URL,
            {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool_name, "arguments": arguments}},
            format="json",
            HTTP_AUTHORIZATION=f"Bearer {self.key}",
        ).json()["result"]
        text = answer["content"][0]["text"]
        return (text if answer["isError"] else json.loads(text)), answer["isError"]

    def movie(self, media_id, title):
        return Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            media_id=media_id,
            title=title,
        )

    @patch("api.services.diary.provider_services.get_media_metadata", return_value=MOVIE_METADATA)
    def test_log_takes_stars_and_a_day_and_my_diary_reads_them_back(self, _metadata):
        logged, failed = self.call(
            "log",
            title="tmdb/movie/329865",
            date="2026-11-30",
            stars=4.5,
            heart=True,
            review="Heptapods.",
        )
        self.assertFalse(failed, logged)
        entry = DiaryEntry.objects.get(user=self.user)
        self.assertEqual(entry.rating, Decimal("9.0"))  # Stored doubled.
        self.assertTrue(MediaLike.objects.filter(user=self.user, item=entry.item).exists())

        diary, failed = self.call("my_diary", type="movie")
        self.assertFalse(failed, diary)
        self.assertEqual(
            {key: diary["logs"][0][key] for key in ("log_id", "id", "date", "stars", "hearted")},
            {"log_id": entry.id, "id": "tmdb/movie/329865", "date": "2026-11-30", "stars": 4.5, "hearted": True},
        )

    @patch("api.services.diary.provider_services.get_media_metadata", return_value=MOVIE_METADATA)
    def test_a_day_left_out_is_today_on_the_persons_calendar(self, _metadata):
        self.user.calendar_timezone = "Pacific/Kiritimati"  # UTC+14
        self.user.save(update_fields=["calendar_timezone"])
        with patch("django.utils.timezone.now", return_value=datetime(2026, 12, 1, 20, tzinfo=UTC)):
            _, failed = self.call("log", title="tmdb/movie/329865")
            diary, _ = self.call("my_diary")
        self.assertFalse(failed)
        self.assertEqual(diary["logs"][0]["date"], "2026-12-02")

    @patch("api.services.tracking.provider_services.get_media_metadata", return_value=MOVIE_METADATA)
    def test_set_status_moves_a_title(self, _metadata):
        state, failed = self.call("set_status", title="tmdb/movie/329865", status="planning")
        self.assertFalse(failed, state)
        self.assertEqual(Movie.objects.get(user=self.user).status, Status.PLANNING.value)

    # The reorder answer resolves the list's header backdrop, as it does for the app.
    @patch("api.serializers.common.resolved_item_backdrop_urls", return_value=(None, None))
    def test_list_tools_add_move_and_remove(self, _backdrops):
        made, failed = self.call("create_list", name="Top three", ranked=True)
        self.assertFalse(failed, made)
        list_id = made["list_id"]
        for media_id, title in (("1", "First"), ("2", "Second"), ("3", "Third")):
            self.movie(media_id, title)
            _, failed = self.call("add_to_list", list_id=list_id, title=f"tmdb/movie/{media_id}")
            self.assertFalse(failed)

        moved, failed = self.call("move_in_list", list_id=list_id, title="tmdb/movie/3", position=1)
        self.assertFalse(failed, moved)
        shown, _ = self.call("get_list", list_id=list_id)
        self.assertEqual([(row["position"], row["title"]) for row in shown["items"]], [(1, "Third"), (2, "First"), (3, "Second")])

        _, failed = self.call("remove_from_list", list_id=list_id, title="tmdb/movie/1")
        self.assertFalse(failed)
        shown, _ = self.call("get_list", list_id=list_id)
        self.assertEqual([row["title"] for row in shown["items"]], ["Third", "Second"])

    def test_a_failed_write_changes_nothing(self):
        made, _ = self.call("create_list", name="Unranked")
        self.movie("1", "First")
        # The add succeeds, then the move fails: an unranked list keeps no order.
        _, failed = self.call("add_to_list", list_id=made["list_id"], title="tmdb/movie/1", position=1)
        self.assertTrue(failed)
        self.assertFalse(CustomListItem.objects.filter(custom_list_id=made["list_id"]).exists())


class FakeContext:
    """Records what a tool sends instead of calling the API."""

    def __init__(self, user, today):
        """Act for ``user`` on a fixed today."""
        self.user = user
        self.sent = []
        self._today = today

    def send(self, method, path, data=None):
        self.sent.append((method, path, data))
        return {}

    def get(self, path, **params):
        return {}

    def today(self):
        return self._today


class TVProgressTests(TestCase):
    """A TV episode is ticked today, dated on an earlier day, or caught up to."""

    def test_each_kind_of_watch_takes_its_route(self):
        user = get_user_model().objects.create_user(username="tv-user", password="strong-password-123")
        user.calendar_timezone = "America/New_York"
        ref = {"source": "tmdb", "media_type": "tv", "media_id": "1399"}
        today = date(2026, 12, 1)
        numbers = {"season_number": 1, "episode_number": 3}
        args = {"season": 1, "episode": 3}

        context = FakeContext(user, today)
        tools.tv_progress(context, ref, args, today)
        tools.tv_progress(context, ref, {**args, "catch_up": True}, today)
        tools.tv_progress(context, ref, args, date(2026, 11, 28))
        noon = datetime(2026, 11, 28, 12, tzinfo=ZoneInfo("America/New_York")).isoformat()
        self.assertEqual(
            context.sent,
            [
                ("POST", "tracking/tmdb/tv/1399/actions/tick/", numbers),
                ("POST", "tracking/tmdb/tv/1399/actions/mark_up_to/", numbers),
                ("POST", "tracking/tmdb/tv/1399/seasons/1/episodes/3/watch/", {"watched_at": noon}),
            ],
        )


class BriefTests(TestCase):
    """A season or episode goes by its show's id, with its numbers beside it."""

    def test_season_and_episode_ids(self):
        season = tools.brief({"ref": {"source": "tmdb", "media_type": "season", "media_id": "1399", "season_number": 2}, "title": "Season 2"})
        episode = tools.brief(
            {"ref": {"source": "tmdb", "media_type": "episode", "media_id": "1399", "season_number": 2, "episode_number": 5}, "title": "The Ghost"},
        )
        self.assertEqual((season["id"], season["season"]), ("tmdb/tv/1399", 2))
        self.assertEqual((episode["id"], episode["season"], episode["episode"]), ("tmdb/tv/1399", 2, 5))

    def test_a_tv_log_names_its_show(self):
        media = {
            "ref": {"source": "trakt", "media_type": "episode", "media_id": "1399", "season_number": 2, "episode_number": 5},
            "title": "Game of Thrones",
            "show_title": "Game of Thrones",
            "episode_title": "The Ghost",
        }
        row = tools.brief(media)
        self.assertEqual((row["title"], row["episode_title"]), ("Game of Thrones", "The Ghost"))


class TrackingFactsTests(TestCase):
    """A show or anime partway through says which episode is next."""

    def test_next_episode(self):
        tv = tools.tracking_facts({"tv": {"up_next": {"season_number": 2, "episode_number": 8, "title": "Sweet Vitriol"}}})
        anime = tools.tracking_facts({"anime": {"up_next": {"episode_number": 13, "title": None}}})
        caught_up = tools.tracking_facts({"tv": {"up_next": None}})
        self.assertEqual(tv["next_episode"], {"season": 2, "episode": 8, "title": "Sweet Vitriol"})
        self.assertEqual(anime["next_episode"], {"episode": 13})
        self.assertNotIn("next_episode", caught_up)


class DayTextTests(TestCase):
    """A stored calendar day keeps its day; a moment lands on the person's calendar."""

    def test_calendar_day_and_moment(self):
        with timezone.override(ZoneInfo("America/New_York")):
            self.assertEqual(tools.day_text(datetime(2026, 12, 1, tzinfo=UTC)), "2026-12-01")
            self.assertEqual(tools.day_text("2026-12-02T03:30:00Z"), "2026-12-01")
            self.assertEqual(tools.day_text(date(2026, 12, 1)), "2026-12-01")

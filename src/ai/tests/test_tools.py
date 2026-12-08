import json
from datetime import UTC, date, datetime
from decimal import Decimal
from unittest.mock import patch
from zoneinfo import ZoneInfo

from django.contrib.auth import get_user_model
from django.test import RequestFactory, TestCase
from django.utils import timezone
from rest_framework.test import APIClient

from ai import tools
from ai.models import Change, Chat, McpToken
from app.models import DiaryEntry, Item, MediaLike, MediaTypes, Movie, Sources, Status
from lists.models import CustomList, CustomListItem
from social.models import ProgressChange

URL = "/api/v1/mcp/"
MOVIE_METADATA = {"title": "Arrival", "image": "https://example.com/arrival.jpg"}
ARRIVAL = "tmdb/movie/329865"


class McpTestCase(TestCase):
    """Calls tools over MCP as one person."""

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


class ToolCallTests(McpTestCase):
    """Tools change and read the person's data through the app's own endpoints."""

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

    @patch("api.services.tracking.provider_services.get_media_metadata", return_value=MOVIE_METADATA)
    def test_every_kind_gets_a_turn_in_a_short_library(self, _metadata):
        for media_id in ("1", "2"):
            self.movie(media_id, f"Movie {media_id}")
            self.call("set_status", title=f"tmdb/movie/{media_id}", status="planning")
        Item.objects.create(source=Sources.HARDCOVER.value, media_type=MediaTypes.BOOK.value, media_id="1", title="Dune")
        self.call("set_status", title="hardcover/book/1", status="planning")

        library, failed = self.call("my_library", limit=2)

        self.assertFalse(failed, library)
        self.assertEqual([row["type"] for row in library["titles"]], ["movie", "book"])

    def test_a_failed_write_changes_nothing(self):
        made, _ = self.call("create_list", name="Unranked")
        self.movie("1", "First")
        # The add succeeds, then the move fails: an unranked list keeps no order.
        _, failed = self.call("add_to_list", list_id=made["list_id"], title="tmdb/movie/1", position=1)
        self.assertTrue(failed)
        self.assertFalse(CustomListItem.objects.filter(custom_list_id=made["list_id"]).exists())


@patch("api.services.diary.provider_services.get_media_metadata", return_value=MOVIE_METADATA)
@patch("api.services.tracking.provider_services.get_media_metadata", return_value=MOVIE_METADATA)
# The reorder answer resolves the list's header backdrop, as it does for the app.
@patch("api.serializers.common.resolved_item_backdrop_urls", return_value=(None, None))
class UndoTests(McpTestCase):
    """Undo puts a change back as if it hadn't happened, or says why it can't."""

    def undo(self, change):
        _, failed = self.call("undo", change_id=change["change_id"])
        return not failed

    def test_a_planned_movies_log_goes_back_to_planning(self, *_):
        self.call("set_status", title=ARRIVAL, status="planning")
        logged, _ = self.call("log", title=ARRIVAL, stars=4, heart=True)

        self.assertTrue(self.undo(logged))

        movie = Movie.objects.get(user=self.user)
        self.assertEqual((movie.status, movie.score), (Status.PLANNING.value, None))
        self.assertFalse(DiaryEntry.objects.filter(user=self.user).exists())
        self.assertFalse(MediaLike.objects.filter(user=self.user).exists())

    def test_a_rewatch_log_gives_back_the_movies_own_stars_and_heart(self, *_):
        self.call("log", title=ARRIVAL, date="2026-11-01", stars=3)
        logged, _ = self.call("log", title=ARRIVAL, stars=5, heart=True, rewatch=True)
        self.assertEqual(Movie.objects.get(user=self.user).score, Decimal("10.0"))

        self.assertTrue(self.undo(logged))

        self.assertEqual(Movie.objects.get(user=self.user).score, Decimal("6.0"))
        self.assertEqual(DiaryEntry.objects.filter(user=self.user).count(), 1)
        self.assertFalse(MediaLike.objects.filter(user=self.user).exists())

    def test_a_status_move_goes_back(self, *_):
        added, _ = self.call("set_status", title=ARRIVAL, status="planning")
        self.assertTrue(self.undo(added))
        self.assertFalse(Movie.objects.filter(user=self.user).exists())

        self.call("set_status", title=ARRIVAL, status="planning")
        watched, _ = self.call("set_status", title=ARRIVAL, status="completed")
        self.assertTrue(self.undo(watched))
        self.assertEqual(Movie.objects.get(user=self.user).status, Status.PLANNING.value)

    def test_list_changes_go_back_in_place(self, *_):
        made, _ = self.call("create_list", name="Top two", ranked=True)
        for media_id, title in (("1", "First"), ("2", "Second"), ("3", "Third")):
            self.movie(media_id, title)
        for media_id in ("1", "2"):
            self.call("add_to_list", list_id=made["list_id"], title=f"tmdb/movie/{media_id}")

        removed, _ = self.call("remove_from_list", list_id=made["list_id"], title="tmdb/movie/1")
        added, _ = self.call("add_to_list", list_id=made["list_id"], title="tmdb/movie/3", position=1)
        self.assertTrue(self.undo(added))
        self.assertTrue(self.undo(removed))

        shown, _ = self.call("get_list", list_id=made["list_id"])
        self.assertEqual([row["title"] for row in shown["items"]], ["First", "Second"])

    def test_a_change_with_no_exact_way_back_stays(self, *_):
        # Stars on a title not watched yet also mark it watched.
        rated, _ = self.call("rate", title=ARRIVAL, stars=4)

        self.assertFalse(self.undo(rated))

        self.assertEqual(Movie.objects.get(user=self.user).status, Status.COMPLETED.value)

    def test_only_a_days_lone_progress_save_goes_back(self, *_):
        Item.objects.create(source=Sources.HARDCOVER.value, media_type=MediaTypes.BOOK.value, media_id="1", title="Dune")
        self.call("set_status", title="hardcover/book/1", status="in_progress")
        saved, _ = self.call("update_progress", title="hardcover/book/1", pages=50)
        self.assertTrue(self.undo(saved))
        self.assertFalse(ProgressChange.objects.filter(actor=self.user, current_progress__kind="pages").exists())

        first, _ = self.call("update_progress", title="hardcover/book/1", pages=50)
        second, _ = self.call("update_progress", title="hardcover/book/1", pages=80)
        # Taking back the day would take back both saves.
        self.assertFalse(self.undo(second))
        self.assertFalse(self.undo(first))

    def test_only_a_tick_that_recorded_a_viewing_is_unticked(self, *_):
        request = RequestFactory().post(URL)

        def undo_calls(changed):
            in_progress = {"tracking": {"status": "In progress"}}
            with patch("ai.api_calls.call", side_effect=[in_progress, {**in_progress, "changed": changed}]):
                saved, failed = tools.run("update_progress", {"title": "tmdb/tv/1399", "season": 1, "episode": 3}, user=self.user, request=request)
            self.assertFalse(failed, saved)
            return Change.objects.get(pk=saved["change_id"]).undo

        self.assertEqual([call["path"] for call in undo_calls(changed=True)], ["tracking/tmdb/tv/1399/actions/untick/"])
        # Watched already, the tick recorded nothing to take back.
        self.assertEqual(undo_calls(changed=False), [])

    def test_undo_reaches_only_changes_from_where_it_runs(self, *_):
        chat = Chat.objects.create(user=self.user)
        request = RequestFactory().post("/api/v1/ai/chat/")
        made, _ = tools.run("create_list", {"name": "Comfort"}, user=self.user, request=request, chat=chat)

        _, failed = self.call("undo")
        self.assertTrue(failed)
        _, failed = tools.run("undo", {}, user=self.user, request=request, chat=chat)
        self.assertFalse(failed)
        self.assertFalse(CustomList.objects.filter(pk=made["list_id"]).exists())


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
    """A TV episode is ticked today, or caught up to; an earlier day is a log's."""

    def test_each_kind_of_watch_takes_its_route(self):
        user = get_user_model().objects.create_user(username="tv-user", password="strong-password-123")
        ref = {"source": "tmdb", "media_type": "tv", "media_id": "1399"}
        today = date(2026, 12, 1)
        numbers = {"season_number": 1, "episode_number": 3}
        args = {"season": 1, "episode": 3}

        context = FakeContext(user, today)
        tools.tv_progress(context, ref, args, today)
        tools.tv_progress(context, ref, {**args, "catch_up": True}, today)
        # Spine dates a tick itself, so an earlier day can't be one.
        with self.assertRaises(tools.ToolError):
            tools.tv_progress(context, ref, args, date(2026, 11, 28))
        self.assertEqual(
            context.sent,
            [
                ("POST", "tracking/tmdb/tv/1399/actions/tick/", numbers),
                ("POST", "tracking/tmdb/tv/1399/actions/mark_up_to/", numbers),
            ],
        )


class ParseTitleTests(TestCase):
    """A title id is a source, a type and an id: nothing after the id."""

    def test_a_season_or_episode_in_the_id_is_sent_back_to_the_model_not_looked_up(self):
        self.assertEqual(tools.parse_title("tmdb/tv/1396"), ["tmdb", "tv", "1396"])
        for value in ("tmdb/tv/1396/season/1/episode/5", "tmdb/tv/1396/"):
            with self.subTest(value), self.assertRaisesMessage(tools.ToolError, "Give the id alone"):
                tools.parse_title(value)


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

"""A film, album or book log saves once per mutation ID, and all of it or none of it."""

from unittest.mock import patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.test import TestCase
from rest_framework import status
from rest_framework.test import APIClient

from api.tests.test_tv_tracking_api import TVAPITestCase
from app.models import (
    BookSession,
    DiaryEntry,
    DiaryMutation,
    Item,
    Movie,
    Music,
    Sources,
    TVMutation,
)
from social.models import Activity

SONG = {"kind": "song", "id": "rec-3", "title": "Track Three", "number": "3"}
REFS = {
    "movie": {"source": "tmdb", "media_type": "movie", "media_id": "603"},
    "music": {"source": "musicbrainz", "media_type": "music", "media_id": "album-1"},
    "book": {"source": "manual", "media_type": "book", "media_id": "book-1"},
}


class LogOnceTestCase(TestCase):
    """A signed-in person, and one title of each type."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="once", password="strong-password-123")
        self.client = APIClient(raise_request_exception=False)
        self.client.force_authenticate(self.user)
        Item.objects.create(
            source=Sources.MANUAL.value,
            media_type="book",
            media_id="book-1",
            title="Book",
            image="https://example.com/book.jpg",
            total_pages=300,
        )
        patcher = patch(
            "api.services.diary.provider_services.get_media_metadata",
            return_value={"title": "Title", "image": "https://example.com/cover.jpg", "max_progress": 1},
        )
        self.provider = patcher.start()
        self.addCleanup(patcher.stop)

    def log(self, media_type="movie", mutation_id=None, **body):
        payload = {"ref": REFS[media_type], "consumed_at": "2026-10-30", "auto_mark_consumed": True, **body}
        if mutation_id is not None:
            payload["mutation_id"] = str(mutation_id)
        return self.client.post("/api/v1/diary/", payload, format="json")

    def saved(self):
        """Return how much of a log each table holds."""
        tables = (DiaryEntry, Movie, Music, BookSession, Activity, DiaryMutation)
        return {table.__name__: table.objects.count() for table in tables}


class ReplayedLogTests(LogOnceTestCase):
    """The same save sent again, because its answer never arrived."""

    def test_a_replay_returns_the_first_log_and_saves_nothing_more(self):
        for media_type in REFS:
            with self.subTest(media_type=media_type):
                mutation_id = uuid4()
                first = self.log(media_type, mutation_id, rating="4", review="Great.")
                self.assertEqual(first.status_code, status.HTTP_201_CREATED, first.data)
                saved = self.saved()

                # Even with the title's provider down: there's nothing left to look up.
                self.provider.side_effect = RuntimeError("provider down")
                again = self.log(media_type, mutation_id, rating="4", review="Great.")
                self.provider.side_effect = None

                self.assertEqual(again.status_code, status.HTTP_201_CREATED, again.data)
                self.assertEqual(again.data["id"], first.data["id"])
                self.assertEqual(self.saved(), saved)

    def test_a_rewatch_has_its_own_id_and_is_its_own_log(self):
        for media_type in ("movie", "music"):
            with self.subTest(media_type=media_type):
                first = self.log(media_type, uuid4())
                rewatch = self.log(media_type, uuid4(), is_rewatch=True)

                self.assertEqual(rewatch.status_code, status.HTTP_201_CREATED, rewatch.data)
                self.assertNotEqual(rewatch.data["id"], first.data["id"])

    def test_installed_builds_that_send_no_id_save_every_log(self):
        self.log()
        self.log()

        self.assertEqual(DiaryEntry.objects.count(), 2)

    def test_a_changed_draft_is_refused_and_not_answered_with_the_old_log(self):
        mutation_id = uuid4()
        self.log(mutation_id=mutation_id, review="First thoughts.")
        saved = self.saved()

        changes = ({"review": "Second thoughts."}, {"review": "First thoughts.", "ref": {**REFS["movie"], "media_id": "604"}})
        for change in changes:
            with self.subTest(change=change):
                response = self.log(mutation_id=mutation_id, **change)

                self.assertEqual(response.status_code, status.HTTP_409_CONFLICT, response.data)
                self.assertEqual(response.data["error"]["code"], "mutation_reused")
        self.assertEqual(self.saved(), saved)
        self.assertEqual(DiaryEntry.objects.get().review, "First thoughts.")

    def test_a_replay_of_a_deleted_log_does_not_bring_it_back(self):
        mutation_id = uuid4()
        entry_id = self.log(mutation_id=mutation_id).data["id"]
        self.client.delete(f"/api/v1/diary/{entry_id}/")

        self.assertEqual(self.log(mutation_id=mutation_id).status_code, status.HTTP_404_NOT_FOUND)
        self.assertFalse(DiaryEntry.objects.exists())

    def test_two_people_can_send_the_same_id(self):
        mutation_id = uuid4()
        mine = self.log(mutation_id=mutation_id)
        self.client.force_authenticate(get_user_model().objects.create_user(username="other"))

        theirs = self.log(mutation_id=mutation_id)

        self.assertEqual(theirs.status_code, status.HTTP_201_CREATED, theirs.data)
        self.assertNotEqual(theirs.data["id"], mine.data["id"])

    def test_the_book_page_replays_and_refuses_changes_too(self):
        payload = {"completion_date": "2026-10-30", "mutation_id": str(uuid4()), "review": "Great."}
        url = "/api/v1/tracking/manual/book/book-1/complete/"
        first = self.client.post(url, payload, format="json")
        again = self.client.post(url, payload, format="json")
        changed = self.client.post(url, {**payload, "review": "Changed."}, format="json")

        self.assertEqual(first.status_code, again.status_code, again.data)
        self.assertEqual(again.data["diary_entry"]["id"], first.data["diary_entry"]["id"])
        self.assertEqual(changed.status_code, status.HTTP_409_CONFLICT, changed.data)
        self.assertEqual((DiaryEntry.objects.count(), BookSession.objects.count()), (1, 1))


class WholeLogTests(LogOnceTestCase):
    """A log, what it marks and its favorite save together."""

    def test_a_failure_part_way_saves_nothing_and_the_retry_saves_it_all(self):
        mutation_id = uuid4()
        before = self.saved()
        with patch("api.services.diary._save_favorite", side_effect=RuntimeError("database went away")):
            failed = self.log("music", mutation_id, favorite=SONG)

        self.assertEqual(failed.status_code, status.HTTP_500_INTERNAL_SERVER_ERROR)
        self.assertEqual(self.saved(), before)

        retried = self.log("music", mutation_id, favorite=SONG)
        self.assertEqual(retried.status_code, status.HTTP_201_CREATED, retried.data)
        self.assertEqual(retried.data["favorite"], SONG)
        self.assertEqual(DiaryEntry.objects.count(), 1)

    def test_an_edit_whose_favorite_fails_changes_nothing(self):
        path = f"/api/v1/diary/{self.log('music', uuid4(), review='Before.', favorite=SONG).data['id']}/"
        other = {**SONG, "id": "rec-7", "title": "Track Seven"}
        with patch("api.services.diary._save_favorite", side_effect=RuntimeError("database went away")):
            failed = self.client.patch(path, {"review": "After.", "rating": "4.5", "favorite": other}, format="json")

        self.assertEqual(failed.status_code, status.HTTP_500_INTERNAL_SERVER_ERROR)
        entry = DiaryEntry.objects.get()
        self.assertEqual((entry.review, entry.rating), ("Before.", None))
        self.assertEqual(self.client.get(path).data["favorite"], SONG)


class TVFavoriteTests(TVAPITestCase):
    """A TV log saves its favorite episode in the log itself, never one alone."""

    def test_a_replay_keeps_the_favorite_and_a_failed_log_leaves_nothing(self):
        show = self.make_show()
        favorite = {"kind": "episode", "season_number": 1, "episode_number": 4, "title": "Four"}
        mutation_id = str(uuid4())
        failure = patch("app.tv_tracking.DiaryEntry.objects.create", side_effect=RuntimeError("database went away"))
        with failure, self.assertRaises(RuntimeError):
            self.log(show, 1, favorite=favorite, mutation_id=mutation_id)
        self.assertFalse(DiaryEntry.objects.exists())
        self.assertFalse(TVMutation.objects.exists())

        first = self.log(show, 1, favorite=favorite, mutation_id=mutation_id)
        again = self.log(show, 1, favorite=favorite, mutation_id=mutation_id)

        self.assertEqual(first.status_code, status.HTTP_201_CREATED, first.data)
        self.assertEqual(again.data["id"], first.data["id"])
        self.assertEqual(DiaryEntry.objects.get().favorite["title"], "Four")

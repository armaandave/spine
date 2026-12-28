"""Import runs in the app: a queued import's run, history, titles to check, Replace."""

import json
from datetime import UTC, datetime, timedelta
from pathlib import Path
from unittest.mock import Mock, patch
from uuid import uuid4

import requests
from django.contrib.auth import get_user_model
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import TestCase
from django.utils import timezone
from django_celery_beat.models import CrontabSchedule, PeriodicTask
from django_celery_results.models import TaskResult
from rest_framework import status
from rest_framework.test import APIClient

from app import single_weight
from app.models import DiaryEntry, Item, MediaTypes, Movie, Sources
from integrations.models import ImportRun, ImportUnmatched, LetterboxdUriCache
from integrations.tests.imports.test_import_runs import letterboxd_run, looked_up_run
from lists.models import CustomList, CustomListItem

SUMMARY_KEYS = {
    "id",
    "source",
    "mode",
    "status",
    "created_at",
    "finished_at",
    "minutes",
    "total",
    "matched",
    "to_check",
    "counts",
    "posters",
    "message",
}
TOKEN = "ab" * 32


def file_names(urls):
    """Return each URL's last part: the picture's file name."""
    return [url.rsplit("/", 1)[-1] for url in urls]


class ImportRunApiTestCase(TestCase):
    """Two users, signed in as the first."""

    def setUp(self):
        User = get_user_model()
        self.me = User.objects.create_user(username="importer", password="password")
        self.other = User.objects.create_user(username="other", password="password")
        self.client = APIClient()
        self.client.force_authenticate(self.me)
        for target in ("app.services.update_daily_statistics.delay", "app.signals.update_daily_statistics.delay"):
            patcher = patch(target)
            patcher.start()
            self.addCleanup(patcher.stop)

    def film(self, media_id):
        return Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            media_id=media_id,
            title=f"Film {media_id}",
            image=f"https://image.tmdb.org/t/p/w500/{media_id}.jpg",
        )

    def log(self, item, import_source="", days_ago=0, user=None):
        return DiaryEntry.objects.create(
            user=user or self.me,
            item=item,
            consumed_at=timezone.now() - timedelta(days=days_ago),
            import_source=import_source,
        )


class QueuedImportTests(ImportRunApiTestCase):
    """The run a file import queued from the app keeps."""

    def test_a_queued_file_import_keeps_a_run_its_poll_shows(self):
        task = Mock()
        upload = SimpleUploadedFile("letterboxd.zip", b"PK", content_type="application/zip")

        with (
            patch.dict("api.views.imports.TASKS_BY_SOURCE", {"letterboxd": task}),
            patch.dict("api.services.imports.TASKS_BY_SOURCE", {"letterboxd": task}),
        ):
            response = self.client.post("/api/v1/imports/letterboxd/", {"mode": "new", "file": upload}, format="multipart")

        task_id = task.apply_async.call_args.kwargs["task_id"]
        self.assertEqual(response.data, {"task_id": task_id, "status": "queued"})
        run = ImportRun.objects.get(user=self.me)
        self.assertEqual((run.source, run.mode, run.status, run.task_id), ("letterboxd", "new", "queued", task_id))
        kwargs = task.apply_async.call_args.kwargs["kwargs"]
        self.addCleanup(Path(kwargs["file_path"]).unlink, missing_ok=True)
        # The import history finds a task's owner by "'user_id': N,": run_id goes last.
        self.assertEqual(list(kwargs), ["file_path", "user_id", "mode", "run_id"])
        self.assertEqual(kwargs["run_id"], run.pk)

        TaskResult.objects.create(
            task_id=task_id,
            task_name="Import from Letterboxd",
            task_kwargs=f"{{'file_path': '/tmp/x.zip', 'user_id': {self.me.id}, 'mode': 'new', 'run_id': {run.pk}}}",
            status="STARTED",
        )
        poll = self.client.get(f"/api/v1/imports/tasks/{task_id}/")

        self.assertEqual(poll.status_code, status.HTTP_200_OK)
        summary = poll.data["run"]
        self.assertEqual(set(summary), SUMMARY_KEYS)
        self.assertEqual((summary["id"], summary["status"], summary["source"]), (run.pk, "queued", "letterboxd"))
        self.assertEqual((summary["total"], summary["matched"], summary["counts"], summary["posters"]), (None, 0, {}, []))

    def test_the_live_activity_token_is_kept_on_the_tasks_run(self):
        run = ImportRun.objects.create(user=self.me, source="letterboxd", mode="new", task_id="letterboxd-task")

        response = self.client.post(
            "/api/v1/imports/tasks/letterboxd-task/live-activity/",
            {"token": TOKEN, "environment": "production", "bundle_id": "com.armaan.Spine"},
            format="json",
        )

        self.assertEqual(response.status_code, status.HTTP_204_NO_CONTENT)
        run.refresh_from_db()
        self.assertEqual(
            (run.live_activity_token, run.live_activity_environment, run.live_activity_bundle_id),
            (TOKEN, "production", "com.armaan.Spine"),
        )



class ImportOnceTests(ImportRunApiTestCase):
    """The same file sent again, because its answer never arrived."""

    def setUp(self):
        super().setUp()
        self.client.raise_request_exception = False
        self.task = Mock()
        self.task.name = "Import from GoodReads"
        for target in ("api.views.imports.TASKS_BY_SOURCE", "api.services.imports.TASKS_BY_SOURCE"):
            patcher = patch.dict(target, {"goodreads": self.task})
            patcher.start()
            self.addCleanup(patcher.stop)

    def send(self, upload_id=None, payload=b"Title\nBook", mode="new", **extra):
        data = {"mode": mode, "file": SimpleUploadedFile("export.csv", payload, content_type="text/csv"), **extra}
        if upload_id is not None:
            data["upload_id"] = str(upload_id)
        response = self.client.post("/api/v1/imports/goodreads/", data, format="multipart")
        for path in ImportRun.objects.values_list("file_path", flat=True):
            self.addCleanup(Path(path).unlink, missing_ok=True)
        return response

    def test_a_replay_returns_the_first_import_and_queues_nothing(self):
        upload_id = uuid4()
        first = self.send(upload_id)
        again = self.send(upload_id)

        self.assertEqual(first.status_code, status.HTTP_202_ACCEPTED, first.data)
        self.assertEqual((again.status_code, again.data), (first.status_code, first.data))
        self.assertEqual(ImportRun.objects.count(), 1)
        self.task.apply_async.assert_called_once()

        # Nor once it has ended.
        ImportRun.objects.update(status=ImportRun.Status.SUCCEEDED, finished_at=timezone.now())
        self.assertEqual(self.send(upload_id).data, first.data)
        self.task.apply_async.assert_called_once()

    def test_a_new_id_or_none_is_a_new_import(self):
        for upload_id in (uuid4(), uuid4(), None, None):
            self.send(upload_id)

        self.assertEqual(ImportRun.objects.count(), 4)
        self.assertEqual(self.task.apply_async.call_count, 4)

    def test_a_changed_file_mode_or_answer_is_refused(self):
        upload_id = uuid4()
        self.send(upload_id)

        for change in (
            {"payload": b"Title\nOther"},
            {"mode": "overwrite"},
            {"shelf_statuses": json.dumps({"owned": "Completed"})},
        ):
            with self.subTest(change=change):
                response = self.send(upload_id, **change)
                self.assertEqual(response.status_code, status.HTTP_409_CONFLICT, response.data)
                self.assertEqual(response.data["error"]["code"], "mutation_reused")
        self.task.apply_async.assert_called_once()

    def test_an_import_the_queue_never_confirmed_is_handed_over_again_as_the_same_task(self):
        upload_id = uuid4()
        self.task.apply_async.side_effect = ConnectionError("queue down")
        self.assertEqual(self.send(upload_id).status_code, status.HTTP_500_INTERNAL_SERVER_ERROR)
        run = ImportRun.objects.get()
        self.assertEqual((run.status, run.dispatched_at), (ImportRun.Status.QUEUED, None))
        self.assertEqual(Path(run.file_path).read_bytes(), b"Title\nBook")

        self.task.apply_async.side_effect = None
        retried = self.send(upload_id)

        self.assertEqual(retried.data, {"task_id": run.task_id, "status": "queued"})
        first, second = self.task.apply_async.call_args_list
        self.assertEqual(first, second)
        run.refresh_from_db()
        self.assertIsNotNone(run.dispatched_at)

    def test_an_import_without_an_id_leaves_nothing_when_the_queue_is_down(self):
        self.task.apply_async.side_effect = ConnectionError("queue down")

        self.send()

        self.assertFalse(ImportRun.objects.exists())
        self.assertFalse(Path(self.task.apply_async.call_args.kwargs["kwargs"]["file_path"]).exists())

    def test_a_finished_run_reads_as_finished_whatever_its_task_says(self):
        self.send(uuid4())
        run = ImportRun.objects.get()
        path = f"/api/v1/imports/tasks/{run.task_id}/"
        self.assertEqual(self.client.get(path).data["status"], "PENDING")

        ImportRun.objects.update(status=ImportRun.Status.SUCCEEDED, message="Imported 1 Book.", finished_at=timezone.now())
        TaskResult.objects.create(task_id=run.task_id, status="FAILURE", result='{"exc_type": "OSError"}')

        poll = self.client.get(path).data
        self.assertEqual((poll["status"], poll["result"]), ("SUCCESS", "Imported 1 Book."))


class UnmatchedTests(ImportRunApiTestCase):
    """A finished Letterboxd run's title to check, put on the film chosen for it."""

    def setUp(self):
        super().setUp()
        self.run = letterboxd_run(self.me)
        self.lost = self.run.unmatched.get()
        made_by = patch("api.services.media.tmdb.made_by", return_value=["Ruth Director"])
        made_by.start()
        self.addCleanup(made_by.stop)

    def choose(self, media_id, media_type="movie", *, source="tmdb", metadata=None, **headers):
        """Choose a title for Lost Film.

        ``metadata`` is what the provider answers, or an error it raises.
        """
        if metadata is None:
            metadata = {
                "title": f"Film {media_id}",
                "image": f"https://image.tmdb.org/t/p/w500/{media_id}.jpg",
                "max_progress": 1,
                "details": {"release_date": "1971-05-01"},
            }
        answer = {"side_effect": metadata} if isinstance(metadata, Exception) else {"return_value": metadata}
        with patch("app.providers.services.get_media_metadata", **answer):
            return self.client.post(
                f"/api/v1/imports/unmatched/{self.lost.pk}/resolve/",
                {"media_type": media_type, "source": source, "media_id": media_id},
                format="json",
                **headers,
            )

    def counts_added(self, summary):
        return {key: summary["counts"].get(key, 0) - self.run.counts.get(key, 0) for key in self.lost.carries}

    def test_a_finished_runs_detail_lists_its_titles_to_check(self):
        detail = self.client.get(f"/api/v1/imports/runs/{self.run.pk}/").data

        self.assertEqual(set(detail), SUMMARY_KEYS | {"unmatched", "notes"})
        self.assertEqual((detail["status"], detail["total"], detail["matched"], detail["to_check"]), ("succeeded", 3, 2, 1))
        self.assertEqual(
            detail["unmatched"],
            [
                {
                    "id": self.lost.pk,
                    "title": "Lost Film",
                    "year": 1971,
                    "author": "",
                    "media_type": "movie",
                    "carries": {"diary": 1, "ratings": 1, "movie": 1, "list_items": 1},
                    "can_resolve": True,
                    "resolved": None,
                },
            ],
        )
        self.assertEqual(detail["notes"], [])
        self.assertEqual(detail["message"], self.run.message)
        self.assertEqual(file_names(detail["posters"]), ["101.jpg", "202.jpg"])

    def test_choosing_the_film_puts_what_the_file_had_on_it(self):
        response = self.choose("909")

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        film = Item.objects.get(source="tmdb", media_type="movie", media_id="909")
        log = DiaryEntry.objects.get(user=self.me, item=film)
        self.assertEqual((log.import_source, log.rating), ("letterboxd", 7))
        self.assertEqual(timezone.localtime(log.consumed_at).date().isoformat(), "2024-02-03")
        self.assertEqual(Movie.objects.get(user=self.me, item=film).score, 7)
        self.assertTrue(CustomListItem.objects.filter(custom_list__name="Favorites", item=film).exists())
        # The chosen film as a search result shows it, with who made it.
        resolved = response.data["unmatched"]["resolved"]
        self.assertEqual(
            (resolved["ref"]["item_id"], resolved["title"], resolved["year"], resolved["made_by"]),
            (film.id, "Film 909", 1971, ["Ruth Director"]),
        )
        summary = response.data["run"]
        self.assertEqual((summary["matched"], summary["to_check"]), (3, 0))
        self.assertEqual(self.counts_added(summary), self.lost.carries)

    def test_choosing_another_film_takes_the_first_choice_back(self):
        self.choose("909")

        response = self.choose("910")

        first = Item.objects.get(media_id="909")
        self.assertFalse(DiaryEntry.objects.filter(user=self.me, item=first).exists())
        self.assertFalse(Movie.objects.filter(user=self.me, item=first).exists())
        self.assertFalse(CustomListItem.objects.filter(item=first).exists())
        second = Item.objects.get(media_id="910")
        self.assertEqual(DiaryEntry.objects.filter(user=self.me, item=second, import_source="letterboxd").count(), 1)
        self.assertEqual(response.data["unmatched"]["resolved"]["ref"]["media_id"], "910")
        summary = response.data["run"]
        self.assertEqual((summary["matched"], summary["to_check"]), (3, 0))
        self.assertEqual(self.counts_added(summary), self.lost.carries)

    def test_your_own_rating_stays_when_another_film_is_chosen(self):
        film = self.film("909")
        single_weight.set_rating(self.me, film, 8)
        self.choose("909")
        # Add new only: the log takes the file's rating, the title keeps yours.
        self.assertEqual(DiaryEntry.objects.get(user=self.me, item=film).rating, 7)
        self.assertEqual(Movie.objects.get(user=self.me, item=film).score, 8)

        self.choose("910")

        self.assertEqual(Movie.objects.get(user=self.me, item=film).score, 8)

    def test_the_chosen_film_is_found_by_its_owners_next_import(self):
        self.choose("909")

        run = looked_up_run(self.me)

        self.assertEqual((run.matched, run.unmatched.count()), (3, 0))
        self.assertEqual(DiaryEntry.objects.filter(user=self.me, item__media_id="909").count(), 1)
        # Only theirs: nothing anyone else's import reads remembers it.
        self.assertFalse(LetterboxdUriCache.objects.filter(uri__startswith="https://boxd.it/lost").exists())

    def test_another_users_import_is_not_decided_by_the_choice(self):
        self.choose("909")

        run = looked_up_run(self.other)

        self.assertEqual(run.unmatched.get().title, "Lost Film")
        self.assertFalse(DiaryEntry.objects.filter(user=self.other, item__media_id="909").exists())

    def test_the_log_lands_on_the_files_day_where_the_film_is_chosen(self):
        # Imported on the server's clock, chosen on a phone further west.
        with timezone.override("America/New_York"):
            self.lost = looked_up_run(self.me).unmatched.get()

        self.choose("909", HTTP_X_SPINE_TIMEZONE="America/Los_Angeles")

        log = DiaryEntry.objects.get(user=self.me, item__media_id="909")
        self.assertEqual(log.consumed_at.date().isoformat(), "2024-02-03")

    def test_a_film_goes_on_its_list_after_the_list_is_renamed(self):
        favorites = CustomList.objects.get(owner=self.me, name="Favorites")
        CustomList.objects.filter(pk=favorites.pk).update(name="Best Ever")

        response = self.choose("909")

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertEqual(list(CustomList.objects.filter(owner=self.me, items__media_id="909")), [favorites])

    def test_a_title_of_another_kind_is_refused(self):
        response = self.choose("909", media_type="book")

        self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)
        self.assertIn("media_type", response.data["error"]["fields"])
        self.assertFalse(Item.objects.filter(media_id="909").exists())

    def test_only_a_title_from_search_can_be_chosen(self):
        response = self.choose("909", source=Sources.MANUAL.value)

        self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)
        self.assertIn("source", response.data["error"]["fields"])
        self.assertFalse(Item.objects.filter(media_id="909").exists())

    def test_a_provider_that_cant_be_reached_is_refused_cleanly(self):
        response = self.choose("909", metadata=requests.ConnectionError("unreachable"))

        self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)
        self.lost.refresh_from_db()
        self.assertIsNone(self.lost.resolved_at)

    def test_a_chosen_title_known_by_its_year_alone_gives_it_as_text(self):
        Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            media_id="909",
            title="Film 909",
            release_year=1971,
        )

        response = self.choose("909", metadata={})

        resolved = response.data["unmatched"]["resolved"]
        self.assertEqual((resolved["subtitle"], resolved["year"]), ("1971", 1971))


class RunHistoryTests(ImportRunApiTestCase):
    """Runs, sources and Replace's preview, each only the user's own."""

    def test_only_your_own_runs_show(self):
        mine = ImportRun.objects.create(user=self.me, source="letterboxd", mode="new", task_id="mine")
        theirs = ImportRun.objects.create(user=self.other, source="storygraph", mode="new", task_id="theirs")
        their_title = ImportUnmatched.objects.create(run=theirs, position=0, title="Theirs", media_type="book")

        runs = self.client.get("/api/v1/imports/runs/").data["results"]
        self.assertEqual([run["id"] for run in runs], [mine.pk])
        self.assertEqual(self.client.get("/api/v1/imports/runs/?source=storygraph").data["results"], [])
        self.assertEqual(self.client.get(f"/api/v1/imports/runs/{theirs.pk}/").status_code, status.HTTP_404_NOT_FOUND)
        sources = self.client.get("/api/v1/imports/sources/").data["sources"]
        self.assertEqual(
            [(source["source"], source["last_run"] and source["last_run"]["id"]) for source in sources],
            [("letterboxd", mine.pk), ("mal_export", None), ("storygraph", None), ("goodreads", None), ("margins", None)],
        )
        resolve = self.client.post(
            f"/api/v1/imports/unmatched/{their_title.pk}/resolve/",
            {"media_type": "book", "source": "hardcover", "media_id": "1"},
            format="json",
        )
        self.assertEqual(resolve.status_code, status.HTTP_404_NOT_FOUND)
        live = self.client.post(
            "/api/v1/imports/tasks/theirs/live-activity/",
            {"token": TOKEN, "environment": "sandbox", "bundle_id": "com.armaan.Spine.dev"},
            format="json",
        )
        self.assertEqual(live.status_code, status.HTTP_404_NOT_FOUND)

    def test_a_sources_newest_run_comes_first(self):
        older = ImportRun.objects.create(user=self.me, source="letterboxd", mode="new", task_id="older")
        newer = ImportRun.objects.create(user=self.me, source="letterboxd", mode="new", task_id="newer")
        ImportRun.objects.filter(pk=older.pk).update(created_at=timezone.now() - timedelta(days=1))

        runs = self.client.get("/api/v1/imports/runs/?source=letterboxd").data["results"]
        sources = {source["source"]: source for source in self.client.get("/api/v1/imports/sources/").data["sources"]}

        self.assertEqual([run["id"] for run in runs], [newer.pk, older.pk])
        self.assertEqual(sources["letterboxd"]["last_run"]["id"], newer.pk)

    def test_what_earlier_imports_brought_in_comes_from_their_logs(self):
        newer, older, logged_here = self.film("1"), self.film("2"), self.film("3")
        stamps = {
            self.log(older, "letterboxd").pk: datetime(2025, 5, 1, 9, 0, tzinfo=UTC),
            self.log(newer, "letterboxd").pk: datetime(2025, 5, 2, 12, 30, 15, 500, tzinfo=UTC),
        }
        for log_id, stamp in stamps.items():
            DiaryEntry.objects.filter(pk=log_id).update(created_at=stamp)
        self.log(logged_here)
        self.log(logged_here, "letterboxd", user=self.other)

        sources = {source["source"]: source for source in self.client.get("/api/v1/imports/sources/").data["sources"]}

        earlier = sources["letterboxd"]["earlier"]
        self.assertEqual((earlier["titles"], earlier["date"]), (2, "2025-05-02T12:30:15Z"))
        self.assertEqual(file_names(earlier["posters"]), ["1.jpg", "2.jpg"])
        self.assertEqual([sources[source]["earlier"] for source in ("mal_export", "storygraph", "goodreads", "margins")], [None] * 4)

    def test_replace_preview_counts_what_came_from_letterboxd(self):
        imported, mixed, own = self.film("1"), self.film("2"), self.film("3")
        self.log(imported, "letterboxd", days_ago=3)
        self.log(mixed, "letterboxd", days_ago=2)
        self.log(mixed, days_ago=1)
        self.log(own)
        CustomList.objects.create(owner=self.me, name="From Letterboxd", import_source="letterboxd")
        CustomList.objects.create(owner=self.me, name="Mine")

        preview = self.client.get("/api/v1/imports/letterboxd/replace-preview/").data

        self.assertEqual((preview["scope"], preview["titles"], preview["lists"]), ("imported", 2, 1))
        # Most recently logged first; a film goes if all its logs came from Letterboxd.
        self.assertEqual(
            [(file_names([poster["url"]])[0], poster["removed"]) for poster in preview["posters"]],
            [("3.jpg", False), ("2.jpg", False), ("1.jpg", True)],
        )


class ImportOwnershipTests(TestCase):
    """A task or schedule is its user's: not one whose user id only starts the same."""

    def test_a_lookalike_users_task_and_schedule_are_not_mine(self):
        User = get_user_model()
        me = User.objects.create_user(username="me", password="password")
        lookalike = User.objects.create_user(id=int(f"{me.id}2"), username="lookalike", password="password")
        TaskResult.objects.create(
            task_id="their-task",
            task_name="Import from MyAnimeList export",
            task_kwargs=f"{{'file_path': '/tmp/x.xml', 'user_id': {lookalike.id}, 'mode': 'new'}}",
            status="SUCCESS",
            result='"Imported 1 anime."',
        )
        schedule = PeriodicTask.objects.create(
            name="Their import",
            task="Import from Trakt",
            crontab=CrontabSchedule.objects.create(minute="0", hour="4"),
            kwargs=json.dumps({"username": "them", "user_id": lookalike.id, "mode": "new"}),
        )
        client = APIClient()
        client.force_authenticate(me)

        self.assertEqual(client.get("/api/v1/imports/tasks/their-task/").status_code, status.HTTP_404_NOT_FOUND)
        client.delete(f"/api/v1/imports/schedules/{schedule.pk}/")
        self.assertTrue(PeriodicTask.objects.filter(pk=schedule.pk).exists())

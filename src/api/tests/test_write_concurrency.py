"""The same write sent twice at once, and two editors changing one list at once.

SQLite has no row locks and one writer at a time, so these run on Postgres: CI's
Database checks, or a throwaway local cluster.
"""

import threading
from pathlib import Path
from unittest.mock import Mock, patch
from uuid import uuid4

from django.contrib.auth import get_user_model
from django.core.files.uploadedfile import SimpleUploadedFile
from django.db import connection
from django.test import TransactionTestCase, skipUnlessDBFeature
from django.utils import timezone
from rest_framework.test import APIClient

from app.models import DiaryEntry, Item, MediaTypes, Movie, Sources
from integrations.models import ImportRun
from lists.models import CustomList, CustomListItem
from social.models import Comment, Notification


@skipUnlessDBFeature("has_select_for_update")
class WritesAtOnceTests(TransactionTestCase):
    """Each request runs on its own connection, all released together."""

    def setUp(self):
        User = get_user_model()
        self.owner = User.objects.create_user(username="owner", password="strong-password-123")
        self.helper = User.objects.create_user(username="helper", password="strong-password-123")
        for target in (
            "app.models.Item.fetch_releases",
            "app.services.update_daily_statistics.delay",
            "app.signals.update_daily_statistics.delay",
            "app.signals.enrich_external_ratings.delay",
        ):
            patcher = patch(target)
            patcher.start()
            self.addCleanup(patcher.stop)
        patcher = patch(
            "app.providers.services.get_media_metadata",
            return_value={"title": "Film", "image": "https://example.com/film.jpg", "max_progress": 1},
        )
        patcher.start()
        self.addCleanup(patcher.stop)
        self.films = [self.film(number) for number in range(1, 9)]

    def film(self, number):
        return Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            media_id=str(number),
            title=f"Film {number}",
            image="https://example.com/film.jpg",
        )

    def ref(self, item):
        return {"source": item.source, "media_type": item.media_type, "media_id": item.media_id}

    def at_once(self, *requests):
        """Send (user, method, path, body, format) requests together; return them."""
        ready = threading.Barrier(len(requests))
        responses = [None] * len(requests)

        def send(index, user, method, path, body, body_format):
            client = APIClient(raise_request_exception=False)
            client.force_authenticate(user)
            try:
                ready.wait(timeout=20)
                responses[index] = getattr(client, method)(path, body, format=body_format)
            finally:
                connection.close()

        threads = [threading.Thread(target=send, args=(index, *request)) for index, request in enumerate(requests)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(timeout=60)
        self.assertNotIn(None, responses)
        return responses

    def test_one_log_sent_twice_at_once_saves_once(self):
        body = {
            "ref": self.ref(self.films[0]),
            "consumed_at": "2026-10-30",
            "auto_mark_consumed": True,
            "mutation_id": str(uuid4()),
        }
        request = (self.owner, "post", "/api/v1/diary/", body, "json")

        responses = self.at_once(*[request] * 4)

        self.assertEqual([response.status_code for response in responses], [201] * 4)
        self.assertEqual({response.data["id"] for response in responses}, {DiaryEntry.objects.get().id})
        self.assertEqual(Movie.objects.count(), 1)

    def test_one_comment_sent_twice_at_once_posts_once(self):
        entry = DiaryEntry.objects.create(user=self.owner, item=self.films[0], consumed_at=timezone.now())
        body = {"body": "Finally!", "mutation_id": str(uuid4())}
        request = (self.helper, "post", f"/api/v1/diary/{entry.id}/comments/", body, "json")

        responses = self.at_once(*[request] * 4)

        self.assertEqual([response.status_code for response in responses], [201] * 4)
        self.assertEqual({response.data["id"] for response in responses}, {Comment.objects.get().id})
        self.assertEqual(Notification.objects.filter(kind="comment").count(), 1)

    def test_one_import_sent_twice_at_once_keeps_one_run_and_one_task(self):
        upload_id, task = str(uuid4()), Mock()
        requests = [
            (
                self.owner,
                "post",
                "/api/v1/imports/goodreads/",
                {
                    "mode": "new",
                    "upload_id": upload_id,
                    "file": SimpleUploadedFile("export.csv", b"Title\nBook", content_type="text/csv"),
                },
                "multipart",
            )
            for _ in range(4)
        ]
        with patch.dict("api.services.imports.TASKS_BY_SOURCE", {"goodreads": task}):
            responses = self.at_once(*requests)

        run = ImportRun.objects.get()
        self.addCleanup(Path(run.file_path).unlink, missing_ok=True)
        self.assertEqual([response.status_code for response in responses], [202] * 4)
        # A send that lands before the first hand-over is confirmed may hand it over
        # again: always the same task, which the worker takes once.
        self.assertEqual({call.kwargs["task_id"] for call in task.apply_async.call_args_list}, {run.task_id})
        self.assertEqual({response.data["task_id"] for response in responses}, {run.task_id})

    def test_two_editors_of_a_ranked_list_leave_its_places_whole(self):
        custom_list = CustomList.objects.create(owner=self.owner, name="Films", is_ranked=True)
        custom_list.collaborators.add(self.helper)
        held, added = self.films[:4], self.films[4:]
        for position, item in enumerate(held, start=1):
            CustomListItem.objects.create(custom_list=custom_list, item=item, position=position)
        base = f"/api/v1/lists/{custom_list.id}/items/"
        order = {"item_ids": [item.id for item in reversed(held)]}

        responses = self.at_once(
            *[(self.helper, "post", base, {"ref": self.ref(item)}, "json") for item in added],
            (self.owner, "delete", f"{base}{held[0].id}/", None, "json"),
            (self.owner, "delete", f"{base}{held[1].id}/", None, "json"),
            (self.owner, "patch", f"{base}reorder/", order, "json"),
        )

        *others, reorder = [response.status_code for response in responses]
        self.assertEqual(others, [201] * 4 + [204] * 2)
        # The order was right only if it got in first.
        self.assertIn(reorder, (200, 400))
        positions = CustomListItem.objects.filter(custom_list=custom_list).values_list("position", flat=True)
        self.assertEqual(sorted(positions), [1, 2, 3, 4, 5, 6])

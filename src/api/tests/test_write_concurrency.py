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

    def held_at_its_write(self, write, first, second):
        """Stop the first request just before `write`, send the second, return both."""
        writing, second_done = threading.Event(), threading.Event()
        responses = [None, None]
        real_write = getattr(CustomListItem.objects, write)

        def held_write(*args, **kwargs):
            if not writing.is_set():
                writing.set()
                # The second can't finish while the first has the list: this runs out.
                second_done.wait(timeout=3)
            return real_write(*args, **kwargs)

        def send(index, user, method, path, body):
            client = APIClient(raise_request_exception=False)
            client.force_authenticate(user)
            try:
                responses[index] = getattr(client, method)(path, body, format="json")
            finally:
                connection.close()

        with patch.object(CustomListItem.objects, write, held_write):
            threads = [threading.Thread(target=send, args=(index, *request)) for index, request in enumerate((first, second))]
            threads[0].start()
            self.assertTrue(writing.wait(timeout=20))
            threads[1].start()
            threads[1].join(timeout=60)
            second_done.set()
            threads[0].join(timeout=60)
        self.assertNotIn(None, responses)
        return responses

    def ranked_list(self, films):
        custom_list = CustomList.objects.create(owner=self.owner, name="Films", is_ranked=True)
        custom_list.collaborators.add(self.helper)
        for position, item in enumerate(films, start=1):
            CustomListItem.objects.create(custom_list=custom_list, item=item, position=position)
        return custom_list, f"/api/v1/lists/{custom_list.id}/items/"

    def places(self, custom_list):
        rows = CustomListItem.objects.filter(custom_list=custom_list).order_by("position")
        return list(rows.values_list("item__title", "position"))

    def test_two_editors_adding_at_once_take_different_places(self):
        custom_list, items = self.ranked_list(self.films[:2])

        responses = self.held_at_its_write(
            "get_or_create",
            (self.owner, "post", items, {"ref": self.ref(self.films[2])}),
            (self.helper, "post", items, {"ref": self.ref(self.films[3])}),
        )

        self.assertEqual([response.status_code for response in responses], [201, 201])
        self.assertEqual(self.places(custom_list), [("Film 1", 1), ("Film 2", 2), ("Film 3", 3), ("Film 4", 4)])

    def test_a_removal_during_a_reorder_leaves_no_gap(self):
        custom_list, items = self.ranked_list(self.films[:4])
        order = {"item_ids": [item.id for item in reversed(self.films[:4])]}

        responses = self.held_at_its_write(
            "bulk_update",
            (self.owner, "patch", f"{items}reorder/", order),
            (self.helper, "delete", f"{items}{self.films[2].id}/", None),
        )

        self.assertEqual([response.status_code for response in responses], [200, 204])
        self.assertEqual(self.places(custom_list), [("Film 4", 1), ("Film 2", 2), ("Film 1", 3)])

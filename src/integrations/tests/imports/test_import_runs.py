"""Import runs: what a running import shows, what it couldn't find, and its pushes."""

import itertools
import json
import os
import tempfile
from contextlib import ExitStack
from pathlib import Path
from unittest.mock import patch

import httpx
from django.contrib.auth import get_user_model
from django.test import TestCase, override_settings

from api.tests.test_social_v1 import PUSH_KEY
from app.models import Book, DiaryEntry, Item, MediaTypes, Sources
from integrations import import_resolve, import_runs, tasks
from integrations.imports.helpers import MediaImportError
from integrations.models import ImportRun, ImportUnmatched
from integrations.tests.imports.test_letterboxd import export_zip
from social import push

STORYGRAPH = Path(__file__).resolve().parent.parent / "fixtures" / "storygraph" / "minimal.csv"
TOKEN = "ab" * 32
BUNDLE = "com.armaan.Spine.dev"

# Three films: two the lookups find, and one they don't, logged, rated, watched and listed.
FILMS = {
    "diary.csv": (
        "Date,Name,Year,Letterboxd URI,Rating,Rewatch,Tags,Watched Date\n"
        "2024-01-02,Film One,1999,https://boxd.it/one-log,4,No,,2024-01-02\n"
        "2024-02-03,Lost Film,1971,https://boxd.it/lost-log,3.5,No,,2024-02-03\n"
    ),
    "watched.csv": (
        "Date,Name,Year,Letterboxd URI\n"
        "2024-01-02,Film One,1999,https://boxd.it/one\n"
        "2024-02-03,Lost Film,1971,https://boxd.it/lost\n"
        "2024-03-04,Film Two,2004,https://boxd.it/two\n"
    ),
    "ratings.csv": "Date,Name,Year,Letterboxd URI,Rating\n2024-02-03,Lost Film,1971,https://boxd.it/lost,3.5\n",
    "lists/favorites.csv": (
        "Letterboxd list export v7\n"
        "Date,Name,Tags,URL,Description\n"
        "2024-03-02,Favorites,,https://boxd.it/list,\n"
        "\n"
        "Position,Name,Year,URL,Description\n"
        "1,Lost Film,1971,https://boxd.it/lost,\n"
        "2,Film One,1999,https://boxd.it/one,\n"
    ),
}
FOUND = {"https://boxd.it/one": "101", "https://boxd.it/two": "202"}


def tmdb_movie(tmdb_id):
    return {"title": f"Film {tmdb_id}", "image": f"https://image.tmdb.org/t/p/w500/{tmdb_id}.jpg"}


class FilmLookups:
    """Finds films one link at a time, as Letterboxd's resolver does, noting what a poll sees."""

    on_resolved = None

    def __init__(self, ids=FOUND):
        self.ids = ids
        self.polls = []

    def resolve_rows(self, rows):
        resolved = {}
        for uri, tmdb_id in self.ids.items():
            resolved[uri] = {"tmdb_id": tmdb_id, "confidence": "scrape"}
            self.on_resolved(uri, resolved[uri])
            self.polls.append(ImportRun.objects.values("total", "matched", "posters").get())
        return resolved


class BookLookups:
    """Finds every StoryGraph book but Rich Book."""

    on_resolved = None

    def resolve_rows(self, rows):
        resolved = {}
        for row in rows:
            if row.title != "Rich Book":
                resolved[row.index] = {
                    "media_id": f"90{row.index}",
                    "source": Sources.HARDCOVER.value,
                    "title": row.title,
                    "image": f"https://example.com/{row.index}.jpg",
                }
                self.on_resolved(row, resolved[row.index])
        return resolved


def queued_run(user, source):
    return ImportRun.objects.create(user=user, source=source, mode="new", task_id=f"{source}-task")


def run_task(task, run, payload, suffix, *patches):
    """Run an import task on its run as the worker does, from a temp file it deletes."""
    fd, path = tempfile.mkstemp(suffix=suffix)
    with os.fdopen(fd, "wb") as file:
        file.write(payload)
    with ExitStack() as stack:
        for patcher in (
            patch("integrations.tasks.events.tasks.reload_calendar"),
            patch("integrations.tasks.sweep_item_metadata"),
            patch("app.services.update_daily_statistics.delay"),
            patch("app.signals.update_daily_statistics.delay"),
            patch("social.push.notify"),
            *patches,
        ):
            stack.enter_context(patcher)
        task(path, run.user_id, run.mode, run_id=run.pk)
    run.refresh_from_db()
    return run


def letterboxd_run(user, lookups=None):
    """Import FILMS on a run of the user's, finding the films in FOUND."""
    return run_task(
        tasks.import_letterboxd,
        queued_run(user, "letterboxd"),
        export_zip(FILMS),
        ".zip",
        patch("integrations.imports.letterboxd.importer.LetterboxdResolver", return_value=lookups or FilmLookups()),
        patch("integrations.imports.letterboxd.importer.tmdb.movie", side_effect=tmdb_movie),
        patch("app.models.providers.services.get_media_metadata", return_value={"max_progress": 1}),
    )


def storygraph_run(user, payload):
    return run_task(
        tasks.import_storygraph,
        queued_run(user, "storygraph"),
        payload,
        ".csv",
        patch("integrations.imports.storygraph.importer.StoryGraphResolver", return_value=BookLookups()),
        patch("app.models.providers.services.get_media_metadata", return_value={"max_progress": 321}),
    )


class ImportRunTests(TestCase):
    """A run's progress while its import runs, and what it keeps once it's done."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="importer", password="password")

    def test_a_running_import_shows_each_film_as_it_is_found(self):
        lookups = FilmLookups()
        # Far enough apart that every film found is written.
        with patch("integrations.import_runs._now", side_effect=itertools.count(step=10)):
            run = letterboxd_run(self.user, lookups)

        # The file's films are counted before any lookup, and each found one shows with its poster.
        self.assertEqual([(poll["total"], poll["matched"]) for poll in lookups.polls], [(3, 1), (3, 2)])
        self.assertEqual(
            lookups.polls[-1]["posters"],
            [
                ["tmdb", "movie", "101", "https://image.tmdb.org/t/p/w500/101.jpg"],
                ["tmdb", "movie", "202", "https://image.tmdb.org/t/p/w500/202.jpg"],
            ],
        )
        self.assertEqual((run.status, run.total, run.matched), (ImportRun.Status.SUCCEEDED, 3, 2))
        self.assertIsNotNone(run.finished_at)

    def test_a_film_the_lookups_missed_is_kept_with_everything_the_file_had(self):
        run = letterboxd_run(self.user)

        lost = run.unmatched.get()
        self.assertEqual((lost.title, lost.year, lost.author, lost.media_type), ("Lost Film", 1971, "", "movie"))
        self.assertEqual(lost.carries, {"diary": 1, "ratings": 1, "movie": 1, "list_items": 1})
        self.assertEqual(sorted(lost.file_data), ["diary", "lists", "ratings", "watched"])
        self.assertEqual(lost.file_data["lists"][0]["name"], "Favorites")
        self.assertTrue(lost.can_resolve)
        # It's a title to check, not a note, and the import's message says it as before.
        self.assertEqual(run.notes, [])
        self.assertIn("Lost Film: Couldn't resolve Letterboxd film to TMDB", run.message)

    def test_a_book_the_lookups_missed_is_kept_with_its_row(self):
        odd_row = b"Odd Book,Author Six,,9780439023499,Hardcover,shelved,2025/01/11,,,0,,,,,,,,,,,No\n"

        run = storygraph_run(self.user, STORYGRAPH.read_bytes() + odd_row)

        rich = run.unmatched.get()
        self.assertEqual((rich.title, rich.author, rich.media_type), ("Rich Book", "Author One", "book"))
        self.assertEqual(rich.carries, {"book": 1, "diary": 2, "ratings": 1, "reviews": 1})
        self.assertEqual(rich.file_data["raw"]["Title"], "Rich Book")
        self.assertEqual((run.total, run.matched), (5, 4))
        # A row the import skipped stays a note.
        self.assertEqual(run.notes, ["Odd Book: Unknown StoryGraph status 'shelved'"])
        self.assertIn("Rich Book: Couldn't resolve StoryGraph book", run.message)

    def test_a_missed_book_goes_on_the_chosen_one_as_its_row_says(self):
        run = storygraph_run(self.user, STORYGRAPH.read_bytes())
        entry = run.unmatched.get()
        chosen = Item.objects.create(
            source=Sources.HARDCOVER.value,
            media_type=MediaTypes.BOOK.value,
            media_id="777",
            title="The Rich Book",
        )

        with (
            patch("app.models.providers.services.get_media_metadata", return_value={"max_progress": 321}),
            patch("app.services.update_daily_statistics.delay"),
            patch("app.signals.update_daily_statistics.delay"),
        ):
            import_resolve.resolve(entry, chosen, {"media_id": "777", "title": "The Rich Book"}, self.user)

        self.assertEqual(Book.objects.get(user=self.user, item=chosen).score, 9)
        self.assertEqual(DiaryEntry.objects.filter(user=self.user, item=chosen).count(), 2)
        entry.refresh_from_db()
        self.assertEqual(entry.resolved_counts, {"book": 1, "diary": 2, "ratings": 1, "reviews": 1})
        run.refresh_from_db()
        self.assertEqual(run.matched, 5)

    def test_a_failed_import_keeps_the_error_for_the_app(self):
        run = queued_run(self.user, "letterboxd")

        with self.assertRaises(MediaImportError):
            run_task(tasks.import_letterboxd, run, b"not a zip", ".zip")

        run.refresh_from_db()
        self.assertEqual(run.status, ImportRun.Status.FAILED)
        self.assertEqual(run.message, "Invalid file format. Please upload a Letterboxd ZIP export.")
        self.assertIsNotNone(run.finished_at)

    def test_the_finished_push_says_what_came_in_and_opens_the_run(self):
        run = ImportRun.objects.create(user=self.user, source="letterboxd", mode="new", status="succeeded", matched=657)
        for position in range(2):
            ImportUnmatched.objects.create(run=run, position=position, title=f"Lost {position}", media_type="movie")

        with patch("social.push.notify") as notify:
            import_runs.push_finished(run.pk)

        notify.assert_called_once_with(
            self.user,
            "Your Letterboxd import is done: 657 films came in, 2 to check.",
            {"kind": "import", "id": run.pk},
        )
        self.assertEqual(
            [
                import_runs.finished_text(ImportRun(source="storygraph", status="succeeded", matched=1)),
                import_runs.finished_text(ImportRun(source="mal_export", status="succeeded", matched=3)),
                import_runs.finished_text(ImportRun(source="margins", status="failed")),
            ],
            [
                "Your StoryGraph import is done: 1 book came in.",
                "Your MyAnimeList import is done: 3 titles came in.",
                "Your Margins import didn't finish. Open Spine to see why.",
            ],
        )


@override_settings(**PUSH_KEY)
class LiveActivityTests(TestCase):
    """The run moves its Live Activity along from inside the import."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="importer", password="password")
        self.run = ImportRun.objects.create(
            user=self.user,
            source="letterboxd",
            mode="new",
            task_id="letterboxd-task",
            live_activity_token=TOKEN,
            live_activity_environment="sandbox",
            live_activity_bundle_id=BUNDLE,
        )
        push._token = None
        self.requests = []
        self.answer = httpx.Response(200)
        self.clock = 0

    def apple(self):
        def handler(request):
            self.requests.append(request)
            return self.answer

        return patch.object(push, "_client", lambda: httpx.Client(transport=httpx.MockTransport(handler)))

    def found(self, progress, *media_ids, at):
        self.clock = at
        for media_id in media_ids:
            progress.found("tmdb", "movie", media_id)

    def test_updates_at_most_every_20_seconds_then_ends(self):
        with self.apple(), patch("integrations.import_runs._now", lambda: self.clock), patch("social.push.notify"):
            with import_runs.track(self.run.pk, self.user.pk) as progress:
                progress.start(10)
                self.found(progress, "1", at=0)
                self.found(progress, "2", at=5)
                self.found(progress, "3", "4", "5", at=30)
                self.found(progress, "6", "7", at=600)
                progress.finish({"movie": 7}, None, "Imported 7 movies.")

        self.assertEqual(len(self.requests), 4)
        update, end = self.requests[2], self.requests[3]
        self.assertEqual(str(update.url), f"https://api.sandbox.push.apple.com/3/device/{TOKEN}")
        self.assertEqual(update.headers["apns-push-type"], "liveactivity")
        self.assertEqual(update.headers["apns-topic"], f"{BUNDLE}.push-type.liveactivity")
        self.assertEqual(update.headers["apns-priority"], "5")
        aps = json.loads(update.content)["aps"]
        self.assertEqual(aps["event"], "update")
        self.assertIsInstance(aps["timestamp"], int)
        # Six of ten in ten minutes: about seven more.
        self.assertEqual(aps["content-state"], {"matched": 6, "total": 10, "minutesLeft": 7, "phase": "running"})
        self.assertEqual(
            [json.loads(request.content)["aps"]["content-state"]["matched"] for request in self.requests[:2]],
            [1, 3],
        )
        self.assertEqual(end.headers["apns-priority"], "10")
        aps = json.loads(end.content)["aps"]
        self.assertEqual(aps["event"], "end")
        self.assertEqual(aps["dismissal-date"], aps["timestamp"] + import_runs.LIVE_ACTIVITY_DISMISSAL)
        self.assertEqual(aps["content-state"], {"matched": 7, "total": 7, "minutesLeft": None, "phase": "done"})

    def test_a_token_apple_calls_dead_is_dropped(self):
        self.answer = httpx.Response(410, json={"reason": "Unregistered"})

        with self.apple(), patch("social.push.notify"):
            with import_runs.track(self.run.pk, self.user.pk) as progress:
                progress.start(2)
                progress.found("tmdb", "movie", "1")
                progress.finish({}, None, "")

        self.run.refresh_from_db()
        self.assertEqual(self.run.live_activity_token, "")
        # Nothing more goes to it, not even the end.
        self.assertEqual(len(self.requests), 1)

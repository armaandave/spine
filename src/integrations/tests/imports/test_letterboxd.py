import io
import zipfile
from datetime import timedelta
from importlib import import_module
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

import requests
from django.apps import apps as django_apps
from django.contrib.auth import get_user_model
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import TestCase
from django.utils import timezone
from django_celery_results.models import TaskResult
from rest_framework import status
from rest_framework.test import APIClient

from app import single_weight
from app.models import DiaryEntry, Item, MediaLike, MediaTypes, Movie, Sources, Status
from app.providers.services import ProviderAPIError
from integrations.imports.helpers import MediaImportError
from integrations.imports.letterboxd.importer import LetterboxdImporter
from integrations.imports.letterboxd.parser import parse_export
from integrations.imports.letterboxd.resolver import LetterboxdResolver
from integrations.models import LetterboxdUriCache
from integrations.tasks import format_import_message
from lists.models import CustomList, CustomListItem
from social.models import Activity

FIXTURE = Path(__file__).resolve().parent.parent / "fixtures" / "letterboxd" / "minimal.zip"


class FakeResolver:
    """Test resolver keyed by the synthetic fixture URIs."""

    IDS = {
        "https://boxd.it/film-one-watched": "101",
        "https://boxd.it/film-two": "202",
        "https://boxd.it/film-three": "303",
    }

    def resolve_rows(self, rows):
        return {
            uri: {"tmdb_id": tmdb_id, "confidence": "scrape"}
            for uri, tmdb_id in self.IDS.items()
        }


def tmdb_movie(tmdb_id):
    return {
        "101": {"title": "Film One", "image": "https://example.com/film-one.jpg"},
        "202": {"title": "Film Two", "image": "https://example.com/film-two.jpg"},
        "303": {"title": "Film Three", "image": "https://example.com/film-three.jpg"},
    }[str(tmdb_id)]


def export_zip(files):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for name, content in files.items():
            archive.writestr(name, content)
    return buffer.getvalue()


def blocked_page():
    response = requests.Response()
    response.status_code = 403
    return response


def film_page(tmdb_id):
    return SimpleNamespace(text=f'<body data-tmdb-id="{tmdb_id}"></body>', raise_for_status=lambda: None)


def tmdb_results(*results):
    return patch(
        "integrations.imports.letterboxd.resolver.tmdb.search",
        return_value={"results": list(results)},
    )


class ImportLetterboxdTests(TestCase):
    """Test Letterboxd ZIP imports."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(
            username="letterboxd",
            password="password",
        )

    def _import(self, mode="new"):
        with FIXTURE.open("rb") as file:
            return self._import_bytes(file.read(), mode=mode)

    def _import_bytes(self, payload, mode="new", resolver=None):
        with patch("integrations.imports.letterboxd.importer.tmdb.movie", side_effect=tmdb_movie):
            with patch("app.models.providers.services.get_media_metadata", return_value={"max_progress": 1}):
                with patch("app.services.update_daily_statistics.delay"):
                    with patch("app.signals.update_daily_statistics.delay"):
                        return LetterboxdImporter(
                            payload,
                            self.user,
                            mode,
                            resolver=resolver or FakeResolver(),
                        ).import_data()

    def test_import_survives_letterboxd_blocking_the_server(self):
        payload = export_zip(
            {
                "diary.csv": (
                    "Date,Name,Year,Letterboxd URI,Rating,Rewatch,Tags,Watched Date\n"
                    "2024-01-02,Film One,1999,https://boxd.it/film-one-log,4,No,,2024-01-02\n"
                ),
                "watched.csv": (
                    "Date,Name,Year,Letterboxd URI\n"
                    "2024-01-02,Film One,1999,https://boxd.it/film-one\n"
                ),
            },
        )
        resolver = LetterboxdResolver()
        match = {"media_id": 101, "title": "Film One", "release_date": "1999-03-01"}

        with patch.object(resolver.session, "get", return_value=blocked_page()) as get_mock, tmdb_results(match):
            self._import_bytes(payload, resolver=resolver)

        entry = DiaryEntry.objects.get(user=self.user)
        self.assertEqual(entry.item.media_id, "101")
        # The log and film links are one film, so the film's link is the only page asked for.
        self.assertEqual([call.args[0] for call in get_mock.call_args_list], ["https://boxd.it/film-one"])

    def test_replacing_keeps_everything_when_most_films_cannot_be_looked_up(self):
        self._import()
        entries = DiaryEntry.objects.filter(user=self.user).count()
        self.assertGreater(entries, 0)
        lists = CustomList.objects.filter(owner=self.user).count()

        with FIXTURE.open("rb") as file:
            payload = file.read()
        with self.assertRaisesMessage(MediaImportError, "nothing was replaced"):
            self._import_bytes(payload, mode="overwrite", resolver=SimpleNamespace(resolve_rows=lambda rows: {}))

        self.assertEqual(DiaryEntry.objects.filter(user=self.user).count(), entries)
        self.assertEqual(CustomList.objects.filter(owner=self.user).count(), lists)

    def test_replacing_with_a_zip_that_isnt_an_export_keeps_everything(self):
        self._import()
        entries = DiaryEntry.objects.filter(user=self.user).count()
        lists = CustomList.objects.filter(owner=self.user).count()

        for files in ({"photos.txt": "Not films"}, {"watched.csv": "Date,Name,Year,Letterboxd URI\n"}):
            with self.subTest(files=files), self.assertRaises(MediaImportError):
                self._import_bytes(export_zip(files), mode="overwrite")

        self.assertEqual(DiaryEntry.objects.filter(user=self.user).count(), entries)
        self.assertEqual(CustomList.objects.filter(owner=self.user).count(), lists)

    def test_parse_zip_and_list_csv(self):
        with FIXTURE.open("rb") as file:
            export = parse_export(file.read())

        self.assertEqual(len(export.diary), 1)
        self.assertEqual(len(export.watched), 2)
        self.assertEqual(export.diary[0]["rating"], 9)
        self.assertEqual(export.diary[0]["rewatch"], True)
        self.assertEqual(export.diary[0]["tags"], ["classic", "noir"])
        self.assertEqual(export.lists[0].name, "Favorites")
        self.assertEqual([row["position"] for row in export.lists[0].rows], [1, 2])

    def test_full_import(self):
        counts, warnings = self._import()

        self.assertIsNone(warnings)
        self.assertEqual(counts[MediaTypes.MOVIE.value], 2)
        self.assertEqual(counts["diary"], 1)
        self.assertEqual(Movie.objects.count(), 3)

        film_one = Movie.objects.get(item__media_id="101")
        self.assertEqual(film_one.status, Status.COMPLETED.value)
        self.assertEqual(film_one.progress, 1)
        self.assertEqual(film_one.score, 9)

        entry = DiaryEntry.objects.get(item=film_one.item)
        self.assertEqual(DiaryEntry.objects.filter(item=film_one.item).count(), 1)
        self.assertEqual(entry.review, "Great review.")
        self.assertEqual(entry.rating, 9)
        self.assertEqual(entry.is_rewatch, True)
        self.assertEqual(sorted(tag.name for tag in entry.tags.all()), ["classic", "noir"])

        film_two = Movie.objects.get(item__media_id="202")
        self.assertEqual(film_two.status, Status.COMPLETED.value)
        self.assertEqual(film_two.score, 7)
        self.assertTrue(film_two.liked)
        self.assertTrue(MediaLike.objects.filter(user=self.user, item=film_two.item).exists())

        film_three = Movie.objects.get(item__media_id="303")
        self.assertEqual(film_three.status, Status.PLANNING.value)

        custom_list = CustomList.objects.get(name="Favorites")
        list_items = list(CustomListItem.objects.filter(custom_list=custom_list))
        self.assertEqual([item.position for item in list_items], [1, 2])
        self.assertEqual([item.item.media_id for item in list_items], ["101", "202"])

    def test_list_name_falls_back_to_readable_filename(self):
        payload = export_zip(
            {
                "lists/hidden-gems.csv": (
                    "Tags,underseen, favorites\n"
                    "\n"
                    "Position,Name,Year,URL,Description\n"
                    "1,Film One,1999,https://boxd.it/film-one-watched,Top pick\n"
                ),
            },
        )

        export = parse_export(payload)

        self.assertEqual(export.lists[0].name, "Hidden Gems")
        self.assertEqual(export.lists[0].tags, ["underseen", "favorites"])

    def test_reads_real_letterboxd_list_header(self):
        # Letterboxd's own layout: a header row over one row of values, and HTML descriptions.
        payload = export_zip(
            {
                "lists/quintessential-america.csv": (
                    "Letterboxd list export v7\n"
                    "Date,Name,Tags,URL,Description\n"
                    '2024-03-02,Quintessential Americana,"top2024, yearly_ranking",https://boxd.it/tw0eI,'
                    "Movies <b>watched</b> in 2024 that were <strong> released</strong> in 2024 &amp; loved.\n"
                    "\n"
                    "Position,Name,Year,URL,Description\n"
                    "1,Film One,1999,https://boxd.it/film-one-watched,Top pick\n"
                ),
            },
        )

        export = parse_export(payload)

        custom_list = export.lists[0]
        self.assertEqual(custom_list.name, "Quintessential Americana")
        self.assertEqual(custom_list.tags, ["top2024", "yearly_ranking"])
        self.assertEqual(custom_list.description, "Movies watched in 2024 that were released in 2024 & loved.")
        self.assertEqual([row["position"] for row in custom_list.rows], [1])

    def test_imports_list_tags(self):
        payload = export_zip(
            {
                "lists/tagged-list.csv": (
                    "Name,Tagged List\n"
                    "Tags,underseen, favorites\n"
                    "\n"
                    "Position,Name,Year,URL,Description\n"
                    "1,Film One,1999,https://boxd.it/film-one-watched,Top pick\n"
                ),
            },
        )

        self._import_bytes(payload)

        custom_list = CustomList.objects.get(name="Tagged List")
        self.assertEqual(custom_list.tags, ["underseen", "favorites"])

    def test_overwrite_deletes_only_letterboxd_data(self):
        manual_list = CustomList.objects.create(owner=self.user, name="Manual")
        old_letterboxd_list = CustomList.objects.create(
            owner=self.user,
            name="Old Letterboxd",
            import_source="letterboxd",
        )
        item = Item.objects.create(
            media_id="999",
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            title="Old Movie",
            image="https://example.com/old.jpg",
        )
        Movie.objects.create(user=self.user, item=item, status=Status.PLANNING.value)
        MediaLike.objects.create(user=self.user, item=item)
        with patch("app.signals.update_daily_statistics.delay"):
            entry = DiaryEntry.objects.create(user=self.user, item=item, consumed_at=timezone.now())
            Activity.objects.create(
                actor=self.user,
                verb="diary_created",
                target_type="diary",
                target_id=entry.id,
                item=item,
            )
            tv_item = Item.objects.create(
                media_id="tv-999",
                source=Sources.TMDB.value,
                media_type=MediaTypes.TV.value,
                title="Old TV",
                image="https://example.com/tv.jpg",
            )
            tv_entry = DiaryEntry.objects.create(user=self.user, item=tv_item, consumed_at=timezone.now())
            Activity.objects.create(
                actor=self.user,
                verb="diary_created",
                target_type="diary",
                target_id=tv_entry.id,
                item=tv_item,
            )

        self._import(mode="overwrite")

        self.assertTrue(CustomList.objects.filter(id=manual_list.id).exists())
        self.assertFalse(CustomList.objects.filter(id=old_letterboxd_list.id).exists())
        self.assertTrue(Movie.objects.filter(item=item).exists())
        self.assertTrue(DiaryEntry.objects.filter(item=item).exists())
        self.assertTrue(Activity.objects.filter(target_id=entry.id, target_type="diary").exists())
        self.assertTrue(Activity.objects.filter(target_id=tv_entry.id, target_type="diary").exists())
        self.assertTrue(MediaLike.objects.filter(item=item).exists())
        self.assertTrue(DiaryEntry.objects.filter(id=tv_entry.id).exists())

    def test_new_mode_skips_duplicate_diary_and_list_items(self):
        self._import()
        counts, _ = self._import()

        self.assertEqual(DiaryEntry.objects.filter(item__media_id="101").count(), 1)
        self.assertEqual(CustomListItem.objects.count(), 2)
        self.assertEqual(counts.get("likes", 0), 0)

    def test_import_keeps_multiple_diary_logs_for_same_movie(self):
        payload = export_zip(
            {
                "diary.csv": (
                    "Date,Name,Year,Letterboxd URI,Rating,Rewatch,Tags,Watched Date\n"
                    "2024-01-02,Film One,1999,https://boxd.it/film-one-watched,4,No,,2024-01-02\n"
                    "2025-02-06,Film One,1999,https://boxd.it/film-one-watched,5,Yes,,2025-02-06\n"
                ),
            },
        )

        self._import_bytes(payload)

        entries = DiaryEntry.objects.filter(item__media_id="101").order_by("consumed_at")
        self.assertEqual(entries.count(), 2)
        self.assertEqual([entry.consumed_at.date().isoformat() for entry in entries], ["2024-01-02", "2025-02-06"])
        self.assertEqual(Movie.objects.get(item__media_id="101").end_date.date().isoformat(), "2025-02-06")

    def test_a_blank_rewatch_is_a_no_even_over_a_mark(self):
        """Decision 57: only a real Yes adds a watch, however the film was marked first."""
        diary = (
            "Date,Name,Year,Letterboxd URI,Rating,Rewatch,Tags,Watched Date\n"
            "2024-01-02,Film One,1999,https://boxd.it/film-one-watched,4,,,2024-01-02\n"
        )
        watched = "Date,Name,Year,Letterboxd URI\n2024-01-02,Film One,1999,https://boxd.it/film-one-watched\n"
        # An earlier file marked it, so the old derivation read the blank as a rewatch.
        self._import_bytes(export_zip({"watched.csv": watched}))
        self.assertTrue(Movie.objects.get(user=self.user).direct_consumption)
        self._import_bytes(export_zip({"diary.csv": diary, "watched.csv": watched}))
        self.assertEqual(list(DiaryEntry.objects.values_list("is_rewatch", flat=True)), [False])

    def test_a_diary_yes_with_a_blank_review_row_stays_a_rewatch(self):
        payload = export_zip(
            {
                "diary.csv": (
                    "Date,Name,Year,Letterboxd URI,Rating,Rewatch,Tags,Watched Date\n"
                    "2024-01-02,Film One,1999,https://boxd.it/film-one-watched,4,Yes,,2024-01-02\n"
                ),
                "reviews.csv": (
                    "Date,Name,Year,Letterboxd URI,Rating,Rewatch,Review,Tags,Watched Date\n"
                    "2024-01-02,Film One,1999,https://boxd.it/film-one-watched,4,,Great,,2024-01-02\n"
                ),
            },
        )
        self._import_bytes(payload)
        self.assertEqual(list(DiaryEntry.objects.values_list("is_rewatch", "review")), [(True, "Great")])

    def test_liked_film_logs_keep_their_heart(self):
        payload = export_zip(
            {
                "diary.csv": (
                    "Date,Name,Year,Letterboxd URI,Rating,Rewatch,Tags,Watched Date\n"
                    "2024-01-02,Film One,1999,https://boxd.it/film-one-watched,4,No,,2024-01-02\n"
                    "2025-02-06,Film One,1999,https://boxd.it/film-one-watched,5,Yes,,2025-02-06\n"
                    "2025-02-07,Film Two,2000,https://boxd.it/film-two,3,No,,2025-02-07\n"
                ),
                "likes/films.csv": (
                    "Date,Name,Year,Letterboxd URI\n"
                    "2025-02-06,Film One,1999,https://boxd.it/film-one-watched\n"
                ),
            },
        )

        counts, _ = self._import_bytes(payload)

        film_one_logs = DiaryEntry.objects.filter(item__media_id="101")
        self.assertEqual([entry.liked for entry in film_one_logs], [True, True])
        self.assertFalse(DiaryEntry.objects.get(item__media_id="202").liked)
        self.assertTrue(MediaLike.objects.filter(user=self.user, item__media_id="101").exists())
        self.assertFalse(MediaLike.objects.filter(user=self.user, item__media_id="202").exists())
        self.assertEqual(counts["likes"], 1)

    def test_migration_hearts_existing_logs_of_liked_films(self):
        migration = import_module("app.migrations.0082_heart_liked_letterboxd_logs")
        film_one, film_two = (
            Item.objects.create(
                media_id=media_id,
                source=Sources.TMDB.value,
                media_type=MediaTypes.MOVIE.value,
                title=media_id,
                image="https://example.com/poster.jpg",
            )
            for media_id in ("101", "202")
        )
        MediaLike.objects.create(user=self.user, item=film_one)
        with patch("app.signals.update_daily_statistics.delay"):
            imported = DiaryEntry.objects.create(
                user=self.user,
                item=film_one,
                consumed_at=timezone.now(),
                import_source="letterboxd",
            )
            logged_here = DiaryEntry.objects.create(user=self.user, item=film_one, consumed_at=timezone.now())
            not_liked = DiaryEntry.objects.create(
                user=self.user,
                item=film_two,
                consumed_at=timezone.now(),
                import_source="letterboxd",
            )

        migration.heart_liked_letterboxd_logs(django_apps, None)

        imported.refresh_from_db()
        logged_here.refresh_from_db()
        not_liked.refresh_from_db()
        self.assertTrue(imported.liked)
        self.assertFalse(logged_here.liked)
        self.assertFalse(not_liked.liked)

    def test_likes_upgrade_watchlist_to_direct_completed_tracking(self):
        payload = export_zip(
            {
                "watchlist.csv": (
                    "Date,Name,Year,Letterboxd URI\n"
                    "2024-01-05,Film Three,2001,https://boxd.it/film-three\n"
                ),
                "likes/films.csv": (
                    "Date,Name,Year,Letterboxd URI\n"
                    "2024-01-08,Film Three,2001,https://boxd.it/film-three\n"
                ),
            },
        )

        self._import_bytes(payload)

        film_three = Movie.objects.get(item__media_id="303")
        self.assertEqual(film_three.status, Status.COMPLETED.value)
        self.assertTrue(film_three.direct_consumption)
        self.assertTrue(film_three.liked)
        self.assertTrue(MediaLike.objects.filter(user=self.user, item=film_three.item).exists())

    def test_likes_import_creates_direct_tracking_row(self):
        payload = export_zip(
            {
                "likes/films.csv": (
                    "Date,Name,Year,Letterboxd URI\n"
                    "2024-01-08,Film Two,2000,https://boxd.it/film-two\n"
                ),
            },
        )

        counts, _ = self._import_bytes(payload)

        item = Item.objects.get(media_id="202")
        self.assertEqual(counts["likes"], 1)
        self.assertTrue(MediaLike.objects.filter(user=self.user, item=item).exists())
        tracking = Movie.objects.get(user=self.user, item=item)
        self.assertTrue(tracking.direct_consumption)
        self.assertIsNone(tracking.end_date)

    def test_rating_uses_name_year_fallback_and_single_existing_diary(self):
        payload = export_zip(
            {
                "diary.csv": (
                    "Date,Name,Year,Letterboxd URI,Rating,Rewatch,Tags,Watched Date\n"
                    "2024-01-02,Film One,1999,https://boxd.it/film-one-diary,,No,,2024-01-01\n"
                ),
                "watched.csv": (
                    "Date,Name,Year,Letterboxd URI\n"
                    "2024-01-03,Film One,1999,https://boxd.it/film-one-watched\n"
                ),
                "ratings.csv": (
                    "Date,Name,Year,Letterboxd URI,Rating\n"
                    "2024-02-02,Film One,1999,https://boxd.it/film-one-diary,4\n"
                ),
            },
        )

        self._import_bytes(payload)

        entry = DiaryEntry.objects.get(item__media_id="101")
        self.assertIsNone(entry.rating)
        tracking = Movie.objects.get(item__media_id="101")
        self.assertEqual(tracking.score, 8)
        self.assertIsNone(tracking.rating_source_id)

    def _rated_export(self, log_rating, title_rating):
        return export_zip(
            {
                "watched.csv": (
                    "Date,Name,Year,Letterboxd URI\n"
                    "2024-01-03,Film One,1999,https://boxd.it/film-one-watched\n"
                ),
                "diary.csv": (
                    "Date,Name,Year,Letterboxd URI,Rating,Rewatch,Tags,Watched Date\n"
                    f"2024-01-02,Film One,1999,https://boxd.it/film-one-diary,{log_rating},No,,2024-01-01\n"
                ),
                "ratings.csv": (
                    "Date,Name,Year,Letterboxd URI,Rating\n"
                    f"2024-02-02,Film One,1999,https://boxd.it/film-one-diary,{title_rating}\n"
                ),
            },
        )

    def test_matching_rating_stays_linked_to_its_log(self):
        self._import_bytes(self._rated_export("4", "4"))

        entry = DiaryEntry.objects.get(item__media_id="101")
        self.assertEqual(Movie.objects.get(item__media_id="101").rating_source_id, entry.id)
        single_weight.update_log(entry, {"rating": 6})
        self.assertEqual(Movie.objects.get(item__media_id="101").score, 6)

    def test_add_new_only_keeps_an_existing_rating(self):
        self._import_bytes(self._rated_export("4", "4"))
        item = Item.objects.get(media_id="101")
        single_weight.set_rating(self.user, item, 3)

        self._import_bytes(self._rated_export("4", "5"))

        self.assertEqual(Movie.objects.get(item=item).score, 3)

    def test_api_surfaces_imported_letterboxd_data(self):
        self._import()
        client = APIClient()
        client.force_authenticate(self.user)

        tracking = client.get("/api/v1/tracking/?media_type=movie")
        diary = client.get("/api/v1/diary/")
        liked = client.get("/api/v1/me/liked-media/")
        profile = client.get("/api/v1/me/")
        lists = client.get("/api/v1/lists/")

        self.assertEqual(tracking.data["count"], 3)
        self.assertEqual(diary.data["count"], 1)
        self.assertEqual(liked.data["count"], 1)
        self.assertEqual(profile.data["counts"]["diary_entries"], 1)
        self.assertEqual(profile.data["counts"]["liked_items"], 1)
        self.assertEqual(profile.data["counts"]["lists"], CustomList.objects.filter(owner=self.user).count())
        self.assertEqual(lists.data["count"], 1)

    def test_diary_api_returns_all_entries_for_import_scale(self):
        item = Item.objects.create(
            media_id="bulk",
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            title="Bulk",
            image="https://example.com/bulk.jpg",
        )
        now = timezone.now()
        with patch("app.signals.update_daily_statistics.delay"):
            DiaryEntry.objects.bulk_create(
                [
                    DiaryEntry(user=self.user, item=item, consumed_at=now + timedelta(days=index))
                    for index in range(101)
                ],
            )
        client = APIClient()
        client.force_authenticate(self.user)

        response = client.get("/api/v1/diary/")
        entries = list(response.data["results"])
        while response.data["next"]:
            response = client.get(response.data["next"])
            entries.extend(response.data["results"])

        self.assertEqual(response.data["count"], 101)
        self.assertEqual(len(entries), 101)

    def test_import_message_formats_letterboxd_counts(self):
        message = format_import_message(
            {
                "movie": 2,
                "diary": 1,
                "watchlist": 3,
                "list_items": 4,
                "likes": 1,
            },
        )

        self.assertEqual(
            message,
            "Imported 2 Movies, 1 diary entry, 3 watchlist items, 4 list items and 1 like.",
        )


class LetterboxdResolverTests(TestCase):
    """Test URI resolution cascade."""

    def test_cache_hit_skips_http(self):
        LetterboxdUriCache.objects.create(uri="https://boxd.it/cache", tmdb_id="10")
        resolver = LetterboxdResolver()

        with patch.object(resolver.session, "get") as get_mock:
            resolved = resolver.resolve_many(["https://boxd.it/cache"])

        self.assertEqual(resolved["https://boxd.it/cache"]["tmdb_id"], "10")
        get_mock.assert_not_called()

    def test_scrape_tmdb_id(self):
        resolver = LetterboxdResolver()
        html = '<a class="micro-button" data-track-action="TMDB" href="https://www.themoviedb.org/movie/42">TMDB</a>'

        with patch.object(
            resolver.session,
            "get",
            return_value=SimpleNamespace(text=html, raise_for_status=lambda: None),
        ):
            resolved = resolver.resolve_many(["https://boxd.it/scrape"])

        self.assertEqual(resolved["https://boxd.it/scrape"]["tmdb_id"], "42")
        self.assertEqual(resolved["https://boxd.it/scrape"]["confidence"], "scrape")

    def test_imdb_fallback(self):
        resolver = LetterboxdResolver()
        html = '<a href="https://www.imdb.com/title/tt1234567/">IMDb</a>'

        with patch.object(
            resolver.session,
            "get",
            return_value=SimpleNamespace(text=html, raise_for_status=lambda: None),
        ):
            with patch(
                "integrations.imports.letterboxd.resolver.tmdb.find",
                return_value={"movie_results": [{"id": 77}]},
            ):
                resolved = resolver.resolve_many(["https://boxd.it/imdb"])

        self.assertEqual(resolved["https://boxd.it/imdb"]["tmdb_id"], "77")
        self.assertEqual(resolved["https://boxd.it/imdb"]["imdb_id"], "tt1234567")

    def test_search_fallback_matches_year(self):
        resolver = LetterboxdResolver()

        with patch.object(
            resolver.session,
            "get",
            return_value=SimpleNamespace(text="<html></html>", raise_for_status=lambda: None),
        ):
            with patch(
                "integrations.imports.letterboxd.resolver.tmdb.search",
                return_value={"results": [{"media_id": "88", "title": "Search Film", "release_date": "1999-03-01"}]},
            ):
                resolved = resolver.resolve_many(
                    ["https://boxd.it/search"],
                    [{"uri": "https://boxd.it/search", "name": "Search Film", "year": 1999}],
                )

        self.assertEqual(resolved["https://boxd.it/search"]["tmdb_id"], "88")
        self.assertEqual(resolved["https://boxd.it/search"]["confidence"], "search")

    def _resolve_blocked(self, name="Fight Club", year=1999):
        resolver = LetterboxdResolver()
        with patch.object(resolver.session, "get", return_value=blocked_page()):
            return resolver.resolve_many(
                ["https://boxd.it/blocked"],
                [{"uri": "https://boxd.it/blocked", "name": name, "year": year}],
            ).get("https://boxd.it/blocked")

    def test_blocked_page_falls_back_to_search(self):
        with tmdb_results({"media_id": 550, "title": "Fight Club", "release_date": "1999-10-15"}):
            result = self._resolve_blocked()

        self.assertEqual(result, {"tmdb_id": "550", "confidence": "search"})

    def test_unreachable_page_falls_back_to_search(self):
        resolver = LetterboxdResolver()
        with patch.object(resolver.session, "get", side_effect=requests.ConnectionError):
            with tmdb_results({"media_id": 550, "title": "Fight Club", "release_date": "1999-10-15"}):
                resolved = resolver.resolve_many(
                    ["https://boxd.it/down"],
                    [{"uri": "https://boxd.it/down", "name": "Fight Club", "year": 1999}],
                )

        self.assertEqual(resolved["https://boxd.it/down"]["tmdb_id"], "550")

    def test_search_skips_results_with_another_title(self):
        with tmdb_results(
            {"media_id": 1, "title": "Fight Club: Members Only", "release_date": "1999-01-01"},
            {"media_id": 550, "title": "Fight Club", "release_date": "1999-10-15"},
        ):
            self.assertEqual(self._resolve_blocked()["tmdb_id"], "550")

    def test_search_without_a_matching_title_leaves_the_film_unresolved(self):
        with tmdb_results({"media_id": 1, "title": "Fight Club: Members Only", "release_date": "1999-01-01"}):
            self.assertIsNone(self._resolve_blocked())

    def test_search_without_a_matching_year_leaves_the_film_unresolved(self):
        with tmdb_results({"media_id": 2, "title": "Fight Club", "release_date": "2010-01-01"}):
            self.assertIsNone(self._resolve_blocked())

    def test_search_ignores_case_accents_and_punctuation(self):
        with tmdb_results({"media_id": 3, "title": "WALL·E", "release_date": "2008-06-22"}):
            self.assertEqual(self._resolve_blocked("Wall-E", 2008)["tmdb_id"], "3")
        with tmdb_results({"media_id": 4, "title": "Amélie", "release_date": "2001-04-25"}):
            self.assertEqual(self._resolve_blocked("Amelie", 2001)["tmdb_id"], "4")

    def test_search_keeps_titles_made_only_of_symbols_apart(self):
        with tmdb_results({"media_id": 5, "title": "$", "release_date": "1971-12-15"}):
            self.assertIsNone(self._resolve_blocked("?", 1971))
            self.assertEqual(self._resolve_blocked("$", 1971)["tmdb_id"], "5")

    def test_search_match_is_not_cached(self):
        with tmdb_results({"media_id": 550, "title": "Fight Club", "release_date": "1999-10-15"}):
            self._resolve_blocked()

        self.assertFalse(LetterboxdUriCache.objects.exists())

    def test_tmdb_error_during_search_only_loses_that_film(self):
        with patch(
            "integrations.imports.letterboxd.resolver.tmdb.search",
            side_effect=ProviderAPIError("tmdb", Exception("down")),
        ):
            self.assertIsNone(self._resolve_blocked())

    def test_film_is_looked_up_once_for_all_of_its_links(self):
        resolver = LetterboxdResolver()
        film = {"name": "Fight Club", "year": 1999}
        rows = [
            {**film, "uri": "https://boxd.it/log-one", "entry_link": True},
            {**film, "uri": "https://boxd.it/log-two", "entry_link": True},
            {**film, "uri": "https://boxd.it/review", "entry_link": True},
            {**film, "uri": "https://boxd.it/film", "entry_link": False},
            {**film, "uri": "https://boxd.it/film", "entry_link": False},
        ]

        with patch.object(resolver.session, "get", return_value=film_page(550)) as get_mock:
            resolved = resolver.resolve_rows(rows)

        self.assertEqual([call.args[0] for call in get_mock.call_args_list], ["https://boxd.it/film"])
        self.assertEqual(
            {uri: result["tmdb_id"] for uri, result in resolved.items()},
            {uri: "550" for uri in {row["uri"] for row in rows}},
        )

    def test_film_with_only_log_links_is_looked_up_once(self):
        resolver = LetterboxdResolver()
        film = {"name": "Fight Club", "year": 1999, "entry_link": True}
        rows = [{**film, "uri": "https://boxd.it/log-one"}, {**film, "uri": "https://boxd.it/log-two"}]

        with patch.object(resolver.session, "get", return_value=film_page(550)) as get_mock:
            resolved = resolver.resolve_rows(rows)

        self.assertEqual(get_mock.call_count, 1)
        self.assertEqual(set(resolved), {"https://boxd.it/log-one", "https://boxd.it/log-two"})

    def test_films_with_the_same_name_and_year_keep_their_own_lookups(self):
        resolver = LetterboxdResolver()
        film = {"name": "Twin", "year": 2020}
        rows = [
            {**film, "uri": "https://boxd.it/twin-a", "entry_link": False},
            {**film, "uri": "https://boxd.it/twin-b", "entry_link": False},
            {**film, "uri": "https://boxd.it/twin-log", "entry_link": True},
        ]
        pages = {
            "https://boxd.it/twin-a": film_page(1),
            "https://boxd.it/twin-b": film_page(2),
            "https://boxd.it/twin-log": film_page(2),
        }

        with patch.object(resolver.session, "get", side_effect=lambda uri, **_: pages[uri]):
            resolved = resolver.resolve_rows(rows)

        self.assertEqual(
            {uri: result["tmdb_id"] for uri, result in resolved.items()},
            {"https://boxd.it/twin-a": "1", "https://boxd.it/twin-b": "2", "https://boxd.it/twin-log": "2"},
        )

    def test_cached_link_answers_for_the_whole_film(self):
        LetterboxdUriCache.objects.create(uri="https://boxd.it/log", tmdb_id="550")
        resolver = LetterboxdResolver()
        film = {"name": "Fight Club", "year": 1999}
        rows = [
            {**film, "uri": "https://boxd.it/log", "entry_link": True},
            {**film, "uri": "https://boxd.it/film", "entry_link": False},
        ]

        with patch.object(resolver.session, "get") as get_mock:
            resolved = resolver.resolve_rows(rows)

        get_mock.assert_not_called()
        self.assertEqual(resolved["https://boxd.it/film"]["tmdb_id"], "550")

    def test_old_search_guess_in_the_cache_gets_replaced_by_the_film_page(self):
        LetterboxdUriCache.objects.create(uri="https://boxd.it/log", tmdb_id="9", confidence="search")
        resolver = LetterboxdResolver()
        film = {"name": "Fight Club", "year": 1999}
        rows = [
            {**film, "uri": "https://boxd.it/log", "entry_link": True},
            {**film, "uri": "https://boxd.it/film", "entry_link": False},
        ]

        with patch.object(resolver.session, "get", return_value=film_page(550)):
            resolved = resolver.resolve_rows(rows)

        self.assertEqual(resolved["https://boxd.it/log"]["tmdb_id"], "550")
        self.assertEqual(resolved["https://boxd.it/film"]["tmdb_id"], "550")

    def test_a_failed_link_tries_another_link_to_the_same_film(self):
        resolver = LetterboxdResolver()
        film = {"name": "Fight Club", "year": 1999}
        rows = [
            {**film, "uri": "https://boxd.it/film", "entry_link": False},
            {**film, "uri": "https://boxd.it/log-one", "entry_link": True},
            {**film, "uri": "https://boxd.it/log-two", "entry_link": True},
        ]

        def fake_get(uri, **kwargs):
            if uri == "https://boxd.it/film":
                raise requests.ConnectionError
            return film_page(550)

        with patch.object(resolver.session, "get", side_effect=fake_get) as get_mock, tmdb_results():
            resolved = resolver.resolve_rows(rows)

        self.assertEqual(get_mock.call_count, 2, "the film's link, then one spare")
        self.assertEqual({result["tmdb_id"] for result in resolved.values()}, {"550"})
        self.assertEqual(len(resolved), 3)

    def test_parser_marks_only_diary_and_review_links_as_log_links(self):
        header = "Date,Name,Year,Letterboxd URI\n"
        row = "2024-01-02,Film One,1999,https://boxd.it/x\n"
        export = parse_export(
            export_zip(
                {
                    "diary.csv": header + row,
                    "reviews.csv": header + row,
                    "watched.csv": header + row,
                    "ratings.csv": header + row,
                    "watchlist.csv": header + row,
                    "likes/films.csv": header + row,
                },
            ),
        )

        self.assertTrue(export.diary[0]["entry_link"])
        self.assertTrue(export.reviews[0]["entry_link"])
        self.assertFalse(export.watched[0]["entry_link"])
        self.assertFalse(export.ratings[0]["entry_link"])
        self.assertFalse(export.watchlist[0]["entry_link"])
        self.assertFalse(export.likes[0]["entry_link"])

    def test_user_diary_redirect_canonicalized(self):
        resolver = LetterboxdResolver()
        user_page = SimpleNamespace(
            text="<html></html>",
            url="https://letterboxd.com/armaandave/film/star-wars/",
            raise_for_status=lambda: None,
        )
        film_page = SimpleNamespace(
            text='<body data-tmdb-id="1893"></body>',
            url="https://letterboxd.com/film/star-wars/",
            raise_for_status=lambda: None,
        )

        def fake_get(url, **kwargs):
            if "armaandave/film/" in url:
                return user_page
            if "letterboxd.com/film/" in url:
                return film_page
            return user_page

        with patch.object(resolver.session, "get", side_effect=fake_get):
            resolved = resolver.resolve_many(["https://boxd.it/diary-link"])

        self.assertEqual(resolved["https://boxd.it/diary-link"]["tmdb_id"], "1893")
        self.assertEqual(resolved["https://boxd.it/diary-link"]["confidence"], "scrape")


class LetterboxdApiTests(TestCase):
    """Test mobile API import queueing."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="api", password="password")
        self.client = APIClient()
        self.client.force_authenticate(self.user)

    def test_post_returns_task_and_poll_returns_status(self):
        task = Mock()
        task_map = {"letterboxd": task}

        with FIXTURE.open("rb") as file:
            upload = SimpleUploadedFile(
                "letterboxd.zip",
                file.read(),
                content_type="application/zip",
            )

        with patch.dict("api.views.imports.TASKS_BY_SOURCE", task_map, clear=True):
            with patch.dict("api.services.imports.TASKS_BY_SOURCE", task_map, clear=True):
                response = self.client.post(
                    "/api/v1/imports/letterboxd/",
                    {"mode": "new", "file": upload},
                    format="multipart",
                )

        self.assertEqual(response.status_code, status.HTTP_202_ACCEPTED)
        task_id = response.data["task_id"]
        self.assertEqual(task.apply_async.call_args.kwargs["task_id"], task_id)
        self.assertIsInstance(task.apply_async.call_args.kwargs["kwargs"]["file_path"], str)

        TaskResult.objects.create(
            task_id=task_id,
            task_name="Import from Letterboxd",
            task_kwargs=f"{{'file_path': '/tmp/letterboxd.zip', 'user_id': {self.user.id}, 'mode': 'new'}}",
            status="SUCCESS",
            result="Imported 1 Movie.",
        )

        poll = self.client.get(f"/api/v1/imports/tasks/{task_id}/")

        self.assertEqual(poll.status_code, status.HTTP_200_OK)
        self.assertEqual(poll.data["status"], "SUCCESS")

from datetime import UTC, datetime

from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.test import TestCase
from django.urls import reverse

from api.views.public_totals import COUNTED_KEY
from app.models import DiaryEntry, Item, MediaTypes, Sources

URL = reverse("api-public-totals")


class PublicTotalsTests(TestCase):
    """The website's totals: everyone's hours and pages added up, and nothing else."""

    def setUp(self):
        cache.clear()
        self.addCleanup(cache.clear)
        self.film = self.item(MediaTypes.MOVIE.value, Sources.TMDB.value, runtime_minutes=90)
        self.book = self.item(MediaTypes.BOOK.value, Sources.HARDCOVER.value, total_pages=300)
        self.reader = self.person("reader")
        self.log(self.reader, self.film)
        self.log(self.reader, self.book)
        self.log(self.person("viewer"), self.film)

    def item(self, media_type, source, **kwargs):
        return Item.objects.create(
            media_id="1",
            source=source,
            media_type=media_type,
            title="A title",
            image="https://example.com/poster.jpg",
            **kwargs,
        )

    def person(self, username):
        return get_user_model().objects.create_user(username=username, password="strong-password-123")

    def log(self, user, item):
        DiaryEntry.objects.create(user=user, item=item, consumed_at=datetime(2026, 3, 1, 12, tzinfo=UTC))

    def test_adds_up_everyone_who_has_logged_something(self):
        self.person("just_joined")
        self.log(self.person("appreview"), self.film)

        response = self.client.get(URL)

        # Three numbers and no more: anyone on the internet can read this.
        self.assertEqual(response.json(), {"hours": 3, "pages": 300, "people": 2})

    def test_recounts_only_when_due(self):
        self.client.get(URL)
        self.log(self.person("newcomer"), self.film)

        self.assertEqual(self.client.get(URL).json()["people"], 2)
        cache.delete(COUNTED_KEY)
        self.assertEqual(self.client.get(URL).json()["people"], 3)

    def test_any_website_can_read_it_but_never_with_a_sign_in(self):
        response = self.client.get(URL, headers={"origin": "https://example.com"})

        self.assertEqual(response.headers["Access-Control-Allow-Origin"], "*")
        self.assertNotIn("Access-Control-Allow-Credentials", response.headers)

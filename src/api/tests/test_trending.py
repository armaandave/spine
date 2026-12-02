from datetime import date

from django.contrib.auth import get_user_model
from django.test import TestCase
from django.urls import reverse
from rest_framework.test import APIClient

from app.models import Item, MediaTypes, Sources
from lists.models import TrendingPick


class TrendingViewTests(TestCase):
    """GET /trending/."""

    def setUp(self):
        self.client = APIClient()
        self.url = reverse("api-trending")

    def test_requires_sign_in(self):
        self.assertEqual(self.client.get(self.url).status_code, 401)

    def test_returns_the_day_and_media_summaries(self):
        self.client.force_authenticate(get_user_model().objects.create_user(username="viewer", password="x"))
        self.assertEqual(self.client.get(self.url).json(), {"day": None, "results": []})
        item = Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            media_id="1",
            title="Wicked: For Good",
            image="https://example.com/p.jpg",
        )
        TrendingPick.objects.create(day=date(2026, 12, 2), list_key="all", rank=1, item=item)
        data = self.client.get(self.url).json()
        self.assertEqual(data["day"], "2026-12-02")
        self.assertEqual(
            [(result["ref"]["item_id"], result["title"]) for result in data["results"]],
            [(item.id, "Wicked: For Good")],
        )

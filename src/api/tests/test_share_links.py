"""Share links (api.services.sharing): addresses, who they open for, and their cards."""

import io
import shutil
import tempfile
from datetime import UTC, datetime, timedelta

from django.contrib.auth import get_user_model
from django.core.files.uploadedfile import SimpleUploadedFile
from django.test import TestCase, override_settings
from PIL import Image
from rest_framework import status
from rest_framework.test import APIClient

from app.models import DiaryEntry, Item, MediaTypes, Sources
from social.models import Follow, FollowStatus, ShareLink

MEDIA = tempfile.mkdtemp()


def card():
    """Return a tiny JPEG, as the app sends a link card."""
    data = io.BytesIO()
    Image.new("RGB", (12, 6), (200, 80, 40)).save(data, "JPEG")
    return SimpleUploadedFile("card.jpg", data.getvalue(), content_type="image/jpeg")


@override_settings(MEDIA_ROOT=MEDIA, SHARE_BASE_URL="https://share.test")
class ShareLinkTests(TestCase):
    """An owner, saiuri, and a viewer, armaan, who doesn't follow her."""

    @classmethod
    def tearDownClass(cls):
        super().tearDownClass()
        shutil.rmtree(MEDIA, ignore_errors=True)

    def setUp(self):
        user_model = get_user_model()
        self.owner = user_model.objects.create_user(username="saiuri", password="pw-123456789")
        self.viewer = user_model.objects.create_user(username="armaan", password="pw-123456789")
        self.client = APIClient()

    def item(self, media_type=MediaTypes.ANIME.value, title="Frieren", copy=1, **fields):
        return Item.objects.create(
            source=Sources.MANUAL.value,
            media_type=media_type,
            media_id=f"{media_type}-{title}-{fields.get('season_number')}-{copy}",
            title=title,
            image="https://example.com/poster.jpg",
            **fields,
        )

    def log(self, item, **fields):
        return DiaryEntry.objects.create(
            user=self.owner,
            item=item,
            consumed_at=datetime(2026, 10, 1, 12, tzinfo=UTC),
            **fields,
        )

    def share(self, entry, viewer=None, picture=None):
        self.client.force_authenticate(viewer or self.owner)
        data = {"picture": picture} if picture else {}
        return self.client.post(f"/api/v1/diary/{entry.id}/share/", data, format="multipart")

    def resolve(self, url, viewer=None):
        self.client.force_authenticate(viewer or self.viewer)
        return self.client.get("/api/v1/share/resolve/", {"url": url})

    def page(self, url):
        self.client.force_authenticate(None)
        return self.client.get(url.removeprefix("https://share.test"))

    def test_a_link_is_readable_and_a_second_log_of_a_title_gets_a_number(self):
        first = self.share(self.log(self.item(title="Dune: Part Two")))
        second = self.share(self.log(self.item(title="Dune: Part Two", copy=2)))
        season = self.log(self.item(MediaTypes.SEASON.value, title="Severance", season_number=2))

        self.assertEqual(first.data["url"], "https://share.test/@saiuri/anime/dune-part-two")
        self.assertEqual(second.data["url"], "https://share.test/@saiuri/anime/dune-part-two-2")
        self.assertEqual(self.share(season).data["url"], "https://share.test/@saiuri/show/severance-season-2")
        self.assertEqual(first.data["title"], "Dune: Part Two · saiuri's log")

    def test_only_a_public_log_opens_without_its_key(self):
        entry = self.log(self.item(), visibility="private")
        url = self.share(entry).data["url"]
        path, key = url.split("?s=")

        self.assertEqual(self.page(url).status_code, status.HTTP_200_OK)
        self.assertEqual(self.page(path).status_code, status.HTTP_404_NOT_FOUND)
        entry.visibility = "public"
        entry.save()
        self.assertEqual(self.page(path).status_code, status.HTTP_200_OK)
        self.owner.profile_private = True
        self.owner.save()
        self.assertEqual(self.page(path).status_code, status.HTTP_404_NOT_FOUND)
        self.assertEqual(self.page(f"{path}?s={key}").status_code, status.HTTP_200_OK)

    def test_a_card_shows_until_the_log_changes(self):
        entry = self.log(self.item())
        url = self.share(entry, picture=card()).data["url"]
        self.assertContains(self.page(url), "/@saiuri/anime/frieren/card.jpg")

        DiaryEntry.objects.filter(id=entry.id).update(updated_at=entry.updated_at + timedelta(seconds=5))
        stale = self.page(url)
        self.assertNotContains(stale, "card.jpg")
        self.assertContains(stale, "https://example.com/poster.jpg")

    def test_the_app_opens_a_log_it_may_see_else_the_card_a_link_opens(self):
        public = self.log(self.item())
        hidden = self.log(self.item(title="Hidden"), visibility="followers")
        public_url = self.share(public).data["url"]
        hidden_url = self.share(hidden, picture=card()).data["url"]

        self.assertEqual(self.resolve(public_url).data, {"entry_id": public.id, "can_view": True})
        shown = self.resolve(hidden_url).data
        self.assertFalse(shown["can_view"])
        self.assertEqual(shown["user"]["username"], "saiuri")
        self.assertIn("card.jpg", shown["picture_url"])
        self.assertEqual(self.resolve(hidden_url.split("?")[0]).status_code, status.HTTP_404_NOT_FOUND)
        Follow.objects.create(from_user=self.viewer, to_user=self.owner, status=FollowStatus.ACCEPTED)
        self.assertTrue(self.resolve(hidden_url.split("?")[0]).data["can_view"])

    def test_only_the_owners_app_sets_what_a_link_shows(self):
        entry = self.log(self.item())
        self.share(entry, self.viewer, picture=card())
        self.assertFalse(ShareLink.objects.get().picture)

        self.share(entry, picture=card())
        self.assertTrue(ShareLink.objects.get().picture)

    def test_a_season_page_names_its_show(self):
        Item.objects.create(
            source=Sources.MANUAL.value,
            media_type=MediaTypes.TV.value,
            media_id="severance",
            title="Severance",
        )
        season = Item.objects.create(
            source=Sources.MANUAL.value,
            media_type=MediaTypes.SEASON.value,
            media_id="severance",
            season_number=2,
            title="Season 2",
        )
        url = self.share(self.log(season)).data["url"]

        self.assertTrue(url.endswith("/@saiuri/show/severance-season-2"))
        self.assertContains(self.page(url), "Severance, Season 2 · saiuri&#x27;s log")

    def test_others_share_only_public_logs_of_public_accounts(self):
        Follow.objects.create(from_user=self.viewer, to_user=self.owner, status=FollowStatus.ACCEPTED)
        followers_only = self.log(self.item(), visibility="followers")

        self.assertEqual(self.share(followers_only, self.viewer).status_code, status.HTTP_404_NOT_FOUND)
        self.assertEqual(self.share(followers_only).status_code, status.HTTP_200_OK)

    def test_a_deleted_log_keeps_its_link_without_its_card(self):
        entry = self.log(self.item())
        url = self.share(entry, picture=card()).data["url"]
        picture = ShareLink.objects.get().picture
        self.assertTrue(picture.storage.exists(picture.name))

        entry.delete()
        self.assertEqual(self.page(url).status_code, status.HTTP_410_GONE)
        self.assertEqual(self.resolve(url).status_code, status.HTTP_410_GONE)
        self.assertFalse(picture.storage.exists(picture.name))

    def test_the_log_page_says_its_link_once_shared(self):
        entry = self.log(self.item())
        self.client.force_authenticate(self.owner)
        self.assertIsNone(self.client.get(f"/api/v1/diary/{entry.id}/").data["share_url"])

        url = self.share(entry).data["url"]
        self.client.force_authenticate(self.owner)
        self.assertEqual(self.client.get(f"/api/v1/diary/{entry.id}/").data["share_url"], url)
        # An edit's answer says it too, so the app sends a new card.
        edited = self.client.patch(f"/api/v1/diary/{entry.id}/", {"review": "Better on a rewatch."}, format="json")
        self.assertEqual(edited.data["share_url"], url)

    def test_iphones_learn_spine_opens_share_links(self):
        self.client.force_authenticate(None)
        response = self.client.get("/.well-known/apple-app-site-association")

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        details = response.json()["applinks"]["details"][0]
        self.assertEqual(details["appIDs"], ["9996G8V95S.com.armaan.Spine"])
        self.assertEqual(details["components"][-1]["/"], "/@*")


@override_settings(MEDIA_ROOT=MEDIA, SHARE_BASE_URL="https://share.test")
class ProfileShareTests(TestCase):
    """Profile links, /@<user>: saiuri's profile, shared by her or by armaan."""

    def setUp(self):
        user_model = get_user_model()
        self.owner = user_model.objects.create_user(username="saiuri", password="pw-123456789")
        self.viewer = user_model.objects.create_user(username="armaan", password="pw-123456789")
        self.client = APIClient()

    def share(self, viewer=None, picture=None):
        self.client.force_authenticate(viewer or self.owner)
        data = {"picture": picture} if picture else {}
        return self.client.post("/api/v1/users/saiuri/share/", data, format="multipart")

    def page(self, url):
        self.client.force_authenticate(None)
        return self.client.get(url.removeprefix("https://share.test"))

    def make_private(self):
        self.owner.profile_private = True
        self.owner.save(update_fields=["profile_private"])

    def test_anyone_shares_a_public_profile_and_a_private_one_only_its_owner(self):
        self.assertEqual(self.share(self.viewer).data["url"], "https://share.test/@saiuri")

        self.make_private()
        Follow.objects.create(from_user=self.viewer, to_user=self.owner, status=FollowStatus.ACCEPTED)
        self.assertEqual(self.share(self.viewer).status_code, status.HTTP_404_NOT_FOUND)
        url = self.share().data["url"]
        self.assertIn("/@saiuri?s=", url)
        self.assertEqual(self.page(url).status_code, status.HTTP_200_OK)
        self.assertEqual(self.page(url.split("?")[0]).status_code, status.HTTP_404_NOT_FOUND)

    def test_only_the_owners_card_shows_until_the_profile_changes(self):
        url = self.share(self.viewer, picture=card()).data["url"]
        self.assertNotContains(self.page(url), "card.jpg")

        self.share(picture=card())
        self.assertContains(self.page(url), "/@saiuri/card.jpg")
        self.owner.display_name = "Saiuri Chan"
        self.owner.save(update_fields=["display_name"])
        self.assertNotContains(self.page(url), "card.jpg")

    def test_the_app_opens_the_profile_a_link_names(self):
        url = self.share().data["url"]
        self.client.force_authenticate(self.viewer)
        resolved = self.client.get("/api/v1/share/resolve/", {"url": url})

        self.assertEqual(resolved.data, {"profile": "saiuri"})

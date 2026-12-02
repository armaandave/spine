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
from lists.models import CustomList, CustomListItem
from social.models import (
    Block,
    Follow,
    FollowStatus,
    ProfileShare,
    ShareLink,
    TitleShare,
)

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

    def test_a_deleted_account_takes_its_card_with_it(self):
        self.share(picture=card())
        picture = ProfileShare.objects.get().picture

        self.owner.delete()

        self.assertFalse(picture.storage.exists(picture.name))

    def test_opening_a_profile_that_was_never_shared_saves_nothing(self):
        self.make_private()

        self.assertEqual(self.page("/@saiuri").status_code, status.HTTP_404_NOT_FOUND)
        self.assertFalse(ProfileShare.objects.exists())

    def test_the_app_opens_the_profile_a_link_names(self):
        url = self.share().data["url"]
        self.client.force_authenticate(self.viewer)
        resolved = self.client.get("/api/v1/share/resolve/", {"url": url})

        self.assertEqual(resolved.data, {"profile": "saiuri"})


@override_settings(MEDIA_ROOT=MEDIA, SHARE_BASE_URL="https://share.test")
class TitleShareTests(TestCase):
    """Title links, /<kind>/<slug>: shared by any signed-in user."""

    def setUp(self):
        user_model = get_user_model()
        self.sharer = user_model.objects.create_user(username="saiuri", password="pw-123456789")
        self.other = user_model.objects.create_user(username="armaan", password="pw-123456789")
        self.client = APIClient()

    def item(self, media_type=MediaTypes.MOVIE.value, title="Dune", media_id=None, **fields):
        return Item.objects.create(
            source=Sources.MANUAL.value,
            media_type=media_type,
            media_id=media_id or title.lower(),
            title=title,
            image="https://example.com/poster.jpg",
            **fields,
        )

    def share(self, item, viewer=None, picture=None, **numbers):
        self.client.force_authenticate(viewer or self.sharer)
        data = {**numbers, **({"picture": picture} if picture else {})}
        path = f"/api/v1/media/{item.source}/{item.media_type}/{item.media_id}/share/"
        return self.client.post(path, data, format="multipart" if picture else "json")

    def test_a_title_keeps_its_readable_address_and_a_namesake_takes_its_year(self):
        first = self.item(title="Dune", media_id="1", release_year=1984)
        second = self.item(title="Dune", media_id="2", release_year=2021)
        third = self.item(title="Dune", media_id="3", release_year=2021)

        url = self.share(first).data["url"]
        self.assertEqual(url, "https://share.test/film/dune")
        self.assertEqual(self.share(first, self.other).data["url"], url)
        self.assertEqual(self.share(second).data["url"], "https://share.test/film/dune-2021")
        self.assertEqual(self.share(third).data["url"], "https://share.test/film/dune-2")
        self.assertEqual(self.share(first).data["title"], "Dune on Spine")

    def test_a_season_and_an_episode_name_their_show(self):
        self.item(MediaTypes.TV.value, title="Severance", media_id="sev")
        season = self.item(MediaTypes.SEASON.value, title="Season 2", media_id="sev", season_number=2)
        episode = self.item(
            MediaTypes.EPISODE.value,
            title="Hello",
            media_id="sev",
            season_number=2,
            episode_number=3,
        )

        # Numbers come in the JSON body, or the form beside a picture.
        shared = self.share(season, season_number=2)
        self.assertEqual(shared.data["url"], "https://share.test/show/severance-season-2")
        self.assertEqual(shared.data["title"], "Severance, Season 2 on Spine")
        episode_url = self.share(episode, picture=card(), season_number=2, episode_number=3).data["url"]
        self.assertEqual(episode_url, "https://share.test/show/severance-s2e3")
        self.assertEqual(self.share(episode).status_code, status.HTTP_404_NOT_FOUND)
        self.assertEqual(self.share(episode, season_number=2).status_code, status.HTTP_404_NOT_FOUND)

    def test_any_sharers_card_is_kept_and_the_latest_wins(self):
        item = self.item()
        self.share(item, picture=card())
        first = TitleShare.objects.get().picture.name
        self.share(item, self.other, picture=card())

        link = TitleShare.objects.get()
        self.assertEqual(link.picture_by, self.other)
        self.assertNotEqual(link.picture.name, first)
        self.assertFalse(link.picture.storage.exists(first))
        self.assertEqual(self.share(item, picture=SimpleUploadedFile("x.jpg", b"no")).status_code, 400)

    def test_the_page_is_public_with_the_card_else_the_poster_and_the_app_opens_it(self):
        item = self.item()
        url = self.share(item).data["url"].removeprefix("https://share.test")
        self.client.force_authenticate(None)

        page = self.client.get(url)
        self.assertEqual(page.status_code, status.HTTP_200_OK)
        self.assertEqual(page["Cache-Control"], "public, max-age=300")
        self.assertContains(page, "https://example.com/poster.jpg")
        self.assertContains(page, "Dune on Spine")
        self.assertEqual(self.client.get(f"{url}/card.jpg").status_code, status.HTTP_404_NOT_FOUND)
        self.assertEqual(self.client.get("/film/nothing-here").status_code, status.HTTP_404_NOT_FOUND)

        self.share(item, picture=card())
        self.client.force_authenticate(None)
        self.assertContains(self.client.get(url), f"{url}/card.jpg")
        self.assertEqual(self.client.get(f"{url}/card.jpg")["Content-Type"], "image/jpeg")

        self.client.force_authenticate(self.other)
        resolved = self.client.get("/api/v1/share/resolve/", {"url": f"https://share.test{url}"})
        self.assertEqual(
            resolved.data["media"],
            {
                "source": "manual",
                "media_type": "movie",
                "media_id": "dune",
                "season_number": None,
                "episode_number": None,
                "item_id": item.id,
            },
        )

    def test_iphones_open_title_links_but_not_their_cards(self):
        self.client.force_authenticate(None)
        rules = self.client.get("/.well-known/apple-app-site-association").json()
        components = rules["applinks"]["details"][0]["components"]
        paths = [component["/"] for component in components]

        self.assertLess(paths.index("/film/*/card.jpg"), paths.index("/film/*"))
        self.assertTrue(next(c for c in components if c["/"] == "/film/*/card.jpg")["exclude"])
        self.assertIn("/@*", paths)
        self.assertIn("/@*/*/*/card.jpg", paths)


@override_settings(MEDIA_ROOT=MEDIA, SHARE_BASE_URL="https://share.test")
class ListShareTests(TestCase):
    """List links, /@<owner>/list/<slug>: saiuri's lists, seen by armaan."""

    def setUp(self):
        user_model = get_user_model()
        self.owner = user_model.objects.create_user(username="saiuri", password="pw-123456789")
        self.viewer = user_model.objects.create_user(username="armaan", password="pw-123456789")
        self.client = APIClient()

    def make(self, name="Best of 2025", visibility="public", slug=""):
        return CustomList.objects.create(
            owner=self.owner,
            name=name,
            visibility=visibility,
            slug=slug,
        )

    def share(self, custom_list, viewer=None, picture=None):
        self.client.force_authenticate(viewer or self.owner)
        data = {"picture": picture} if picture else {}
        return self.client.post(f"/api/v1/lists/{custom_list.id}/share/", data, format="multipart")

    def resolve(self, url, viewer=None):
        self.client.force_authenticate(viewer or self.viewer)
        return self.client.get("/api/v1/share/resolve/", {"url": url})

    def page(self, url):
        self.client.force_authenticate(None)
        return self.client.get(url.removeprefix("https://share.test"))

    def test_the_address_comes_from_the_name_once_and_survives_a_rename(self):
        custom_list = self.make()
        first = self.share(custom_list)
        self.assertEqual(first.data["url"], "https://share.test/@saiuri/list/best-of-2025")
        self.assertEqual(first.data["title"], "Best of 2025 · saiuri's list")

        custom_list.name = "Best of the year"
        custom_list.save()
        self.assertEqual(self.share(custom_list).data["url"], first.data["url"])
        self.assertEqual(self.share(self.make(slug="again")).data["url"], "https://share.test/@saiuri/list/best-of-2025-2")

    def test_others_share_only_a_public_list_on_a_public_account_and_the_rest_carry_a_key(self):
        public = self.make()
        unlisted = self.make("Unlisted", "unlisted")

        self.assertEqual(self.share(public, self.viewer).status_code, status.HTTP_200_OK)
        self.assertEqual(self.share(unlisted, self.viewer).status_code, status.HTTP_404_NOT_FOUND)
        self.assertIn("?s=", self.share(unlisted).data["url"])
        self.assertNotIn("?s=", self.share(public).data["url"])

        self.owner.profile_private = True
        self.owner.save()
        self.assertEqual(self.share(public, self.viewer).status_code, status.HTTP_404_NOT_FOUND)
        self.assertIn("?s=", self.share(public).data["url"])
        Block.objects.create(blocker=self.owner, blocked=self.viewer)
        self.owner.profile_private = False
        self.owner.save()
        self.assertEqual(self.share(public, self.viewer).status_code, status.HTTP_404_NOT_FOUND)

    def test_the_page_opens_for_public_by_key_otherwise_and_says_when_deleted(self):
        public = self.make()
        unlisted = self.make("Unlisted", "unlisted")
        public_url = self.share(public).data["url"]
        unlisted_url = self.share(unlisted).data["url"]
        path = unlisted_url.split("?")[0]

        self.assertContains(self.page(public_url), "Best of 2025 · saiuri&#x27;s list")
        self.assertEqual(self.page(path).status_code, status.HTTP_404_NOT_FOUND)
        self.assertEqual(self.page(unlisted_url).status_code, status.HTTP_200_OK)
        public.delete()
        gone = self.page(public_url)
        self.assertEqual(gone.status_code, status.HTTP_410_GONE)
        self.assertContains(gone, "This list was deleted.", status_code=410)

    def test_only_the_owners_card_shows_until_the_list_changes(self):
        custom_list = self.make()
        url = self.share(custom_list, self.viewer, picture=card()).data["url"]
        self.assertFalse(ShareLink.objects.get().picture)

        self.share(custom_list, picture=card())
        picture = ShareLink.objects.get().picture
        self.assertContains(self.page(url), "/@saiuri/list/best-of-2025/card.jpg")
        self.assertTrue(picture.storage.exists(picture.name))

        CustomList.objects.filter(id=custom_list.id).update(
            updated_at=custom_list.updated_at + timedelta(seconds=5),
        )
        self.assertNotContains(self.page(url), "card.jpg")
        custom_list.delete()
        self.assertFalse(picture.storage.exists(picture.name))

    def test_a_stale_card_gives_way_to_the_first_titles_poster(self):
        custom_list = self.make()
        item = Item.objects.create(
            source=Sources.MANUAL.value,
            media_type=MediaTypes.MOVIE.value,
            media_id="dune",
            title="Dune",
            image="https://example.com/first.jpg",
        )
        CustomListItem.objects.create(custom_list=custom_list, item=item)
        url = self.share(custom_list).data["url"]

        self.assertContains(self.page(url), "https://example.com/first.jpg")

    def test_the_app_opens_a_list_it_may_see_else_the_card_a_key_link_opens(self):
        public = self.make()
        unlisted = self.make("Unlisted", "unlisted")
        private = self.make("Mine", "private")
        public_url = self.share(public).data["url"]
        unlisted_url = self.share(unlisted, picture=card()).data["url"]
        private_url = self.share(private, picture=card()).data["url"]

        self.assertEqual(self.resolve(public_url).data, {"list_id": public.id, "can_view": True})
        self.assertTrue(self.resolve(unlisted_url).data["can_view"])
        shown = self.resolve(private_url).data
        self.assertFalse(shown["can_view"])
        self.assertEqual(shown["title"], "Mine")
        self.assertEqual(shown["user"]["username"], "saiuri")
        self.assertIn("card.jpg", shown["picture_url"])
        self.assertEqual(self.resolve(private_url.split("?")[0]).status_code, status.HTTP_404_NOT_FOUND)
        self.assertEqual(self.resolve(private_url, self.owner).data["list_id"], private.id)
        Block.objects.create(blocker=self.owner, blocked=self.viewer)
        self.assertEqual(self.resolve(public_url).status_code, status.HTTP_404_NOT_FOUND)
        public.delete()
        self.assertEqual(self.resolve(public_url, self.owner).status_code, status.HTTP_410_GONE)

    def test_the_list_says_whether_the_viewer_may_share_it(self):
        custom_list = self.make()
        self.client.force_authenticate(self.viewer)
        self.assertTrue(self.client.get(f"/api/v1/lists/{custom_list.id}/").data["can_share"])
        custom_list.visibility = "unlisted"
        custom_list.save()
        self.assertFalse(self.client.get(f"/api/v1/lists/{custom_list.id}/").data["can_share"])
        self.client.force_authenticate(self.owner)
        self.assertTrue(self.client.get(f"/api/v1/lists/{custom_list.id}/").data["can_share"])

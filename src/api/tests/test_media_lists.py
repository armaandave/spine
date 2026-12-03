"""The lists a title is in, at the bottom of its page."""

from datetime import UTC, datetime, timedelta

from django.contrib.auth import get_user_model
from django.db import connection
from django.test import TestCase, override_settings
from django.test.utils import CaptureQueriesContext
from rest_framework import status
from rest_framework.test import APIClient

from api.views.lists import _lists_visible_to
from api.views.media_lists import community_lists
from app.models import Item, MediaTypes, Sources
from lists.featured import registry
from lists.models import CustomList, CustomListItem, FeaturedListSync
from lists.tests.featured.helpers import make_definition
from social.models import Block, Follow, FollowStatus

PUBLIC = CustomList.Visibility.PUBLIC
UNLISTED = CustomList.Visibility.UNLISTED
PRIVATE = CustomList.Visibility.PRIVATE
NOTHING = {"count": 0, "results": []}


class MediaListsTestCase(TestCase):
    """A title, a viewer, and lists to put the title in."""

    def setUp(self):
        self.definitions = []
        self.spine = self.user("Spine")
        self.viewer = self.user("viewer")
        self.client = APIClient()
        self.client.force_authenticate(self.viewer)
        self.title = self.film("title")

    def user(self, username, **fields):
        return get_user_model().objects.create_user(username=username, **fields)

    def friend(self, username, **fields):
        person = self.user(username, **fields)
        Follow.objects.create(from_user=self.viewer, to_user=person, status=FollowStatus.ACCEPTED)
        return person

    def film(self, media_id, **fields):
        return Item.objects.create(
            source=Sources.TMDB.value,
            media_type=fields.pop("media_type", MediaTypes.MOVIE.value),
            media_id=media_id,
            title=media_id,
            image="https://image.tmdb.org/t/p/w500/poster.jpg",
            **fields,
        )

    def films(self, count, prefix="other"):
        return [self.film(f"{prefix}-{index}") for index in range(1, count + 1)]

    def fill(self, custom_list, items, **fields):
        """Put ``items`` in a list in order; a field may be a value or one per item."""
        CustomListItem.objects.bulk_create(
            CustomListItem(
                custom_list=custom_list,
                item=item,
                **{
                    "position": index + 1,
                    **{name: value[index] if isinstance(value, list) else value for name, value in fields.items()},
                },
            )
            for index, item in enumerate(items)
        )
        return custom_list

    def community(self, name, items, owner, *, updated=None, visibility=PUBLIC, **fields):
        custom_list = CustomList.objects.create(owner=owner, name=name, visibility=visibility, **fields)
        if updated:
            CustomList.objects.filter(pk=custom_list.pk).update(updated_at=datetime(2026, updated, 1, tzinfo=UTC))
        return self.fill(custom_list, items)

    def featured(self, name, items, *, rows=None, edition="", entry_count=0, resolved_count=0, **definition):
        """Feature a list, with its definition and its sync."""
        key = definition.pop("key", f"list-{len(self.definitions)}")
        position = 101 + len(self.definitions)
        ranked = definition.pop("is_ranked", True)
        self.definitions.append(
            make_definition(key=key, name=name, position=position, is_ranked=ranked, **definition),
        )
        custom_list = CustomList.objects.create(
            owner=self.spine,
            name=name,
            visibility=PUBLIC,
            is_ranked=ranked,
            is_featured=True,
            featured_position=position,
        )
        FeaturedListSync.objects.create(
            key=key,
            custom_list=custom_list,
            edition=edition,
            entry_count=entry_count,
            resolved_count=resolved_count,
        )
        return self.fill(custom_list, items, **(rows or {}))

    def get(self, item=None, **params):
        item = item or self.title
        with registry.override_definitions(self.definitions):
            response = self.client.get(
                f"/api/v1/media/{item.source}/{item.media_type}/{item.media_id}/lists/",
                params,
            )
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        return response.data

    def names(self, group, item=None):
        return [row["name"] for row in self.get(item)[group]["results"]]

    def only(self, group):
        data = self.get()[group]
        self.assertEqual(data["count"], 1)
        return data["results"][0]


class MediaListsTests(MediaListsTestCase):
    """What both groups share: the titles around this one, and the request itself."""

    def test_requires_sign_in(self):
        response = APIClient().get("/api/v1/media/tmdb/movie/title/lists/")
        self.assertEqual(response.status_code, status.HTTP_401_UNAUTHORIZED)

    def test_a_title_in_no_lists_has_none(self):
        self.community("Elsewhere", self.films(2), self.viewer)
        self.assertEqual(self.get(), {"featured": NOTHING, "community": NOTHING})
        response = self.client.get("/api/v1/media/tmdb/movie/never-added/lists/")
        self.assertEqual(response.data, {"featured": NOTHING, "community": NOTHING})

    def test_a_row_shows_the_seven_titles_around_this_one(self):
        others = self.films(9)
        # Where the title stands, the first title shown, and where it is in what shows.
        for stands, first, index in ((1, 1, 0), (3, 1, 2), (5, 2, 3), (9, 4, 5), (10, 4, 6)):
            items = [*others[: stands - 1], self.title, *others[stands - 1 :]]
            custom_list = self.community("Ten films", items, self.viewer)
            row = self.only("community")
            self.assertEqual(
                [item["title"] for item in row["items"]],
                [item.title for item in items[first - 1 : first + 6]],
            )
            self.assertEqual((row["index"], row["before"], row["items_count"]), (index, first - 1, 10))
            custom_list.delete()

    def test_a_short_list_shows_all_of_itself(self):
        self.community("Three films", [*self.films(2), self.title], self.viewer)
        row = self.only("community")
        self.assertEqual([item["title"] for item in row["items"]], ["other-1", "other-2", "title"])
        self.assertEqual((row["index"], row["before"], row["items_count"]), (2, 0, 3))

    def test_a_season_has_its_own_lists(self):
        show = self.film("show", media_type=MediaTypes.TV.value)
        season = self.film("show", media_type=MediaTypes.SEASON.value, season_number=2)
        self.community("Shows", [show], self.viewer)
        self.community("Seasons", [season], self.viewer)
        self.assertEqual(self.names("community", show), ["Shows"])
        rows = self.get(season, season_number=2)["community"]["results"]
        self.assertEqual([row["name"] for row in rows], ["Seasons"])

    @override_settings(MUSIC_ENABLED=False)
    def test_hidden_media_types_are_not_counted_or_shown(self):
        album = self.film("album", media_type=MediaTypes.MUSIC.value)
        self.community("Mixed", [album, self.title], self.viewer)
        row = self.only("community")
        self.assertEqual([item["title"] for item in row["items"]], ["title"])
        self.assertEqual((row["index"], row["items_count"], row["media_types"]), (0, 1, ["movie"]))

    def test_queries_do_not_grow_with_the_lists(self):
        def queries():
            with CaptureQueriesContext(connection) as captured:
                self.get()
            return len(captured)

        def add(prefix):
            self.featured(f"{prefix} chart", [self.title, *self.films(3, f"{prefix}-chart")])
            self.featured(
                f"{prefix} prize",
                [*self.films(3, f"{prefix}-prize"), self.title],
                rows={"fact": "2020"},
                kind="award",
                is_ranked=False,
            )
            self.community(f"{prefix} list", [self.title, *self.films(3, f"{prefix}-list")], self.friend(prefix))

        add("first")
        baseline = queries()
        for prefix in ("second", "third", "fourth"):
            add(prefix)
        self.assertEqual(queries(), baseline)


class FeaturedHoldingTests(MediaListsTestCase):
    """The featured lists a title is in: its place or win, and their order."""

    def test_a_ranked_list_gives_its_place(self):
        others = self.films(4)
        self.featured(
            "Letterboxd's Top 500 Films",
            [*others[:2], self.title, *others[2:]],
            # One film of the source's isn't in Spine: the list still goes down to 6.
            rows={"position": [1, 2, 3, 4, 6]},
            kind="community",
            source_name="Letterboxd",
        )
        row = self.only("featured")
        self.assertEqual((row["place"], row["places"], row["items_count"]), (3, 6, 5))
        self.assertEqual((row["won"], row["year_won"]), (False, None))
        # The icon says Letterboxd, so the row's name doesn't.
        self.assertEqual(row["name"], "Top 500 Films")
        self.assertEqual(row["featured"]["name"], "Letterboxd's Top 500 Films")
        self.assertEqual(row["featured"]["source"]["short_name"], "Letterboxd")

    def test_tied_titles_share_their_place(self):
        others = self.films(3)
        self.featured("Poll", [*others, self.title], rows={"shown_rank": [None, None, 3, 3]}, kind="canon")
        self.assertEqual(self.only("featured")["place"], 3)

    def test_criterions_spine_numbers_are_not_places(self):
        self.featured("The Criterion Collection", [self.title], key="criterion-collection", kind="curator")
        row = self.only("featured")
        self.assertEqual((row["place"], row["places"]), (None, None))

    def test_an_award_list_gives_the_newest_win(self):
        others = self.films(2)
        prize = self.featured(
            "Emmy Award for Outstanding Drama Series",
            [others[0], self.title, others[1]],
            rows={"position": [1, 2, 4], "fact": ["2024", "2023", "2021"]},
            kind="award",
            is_ranked=False,
        )
        CustomListItem.objects.create(custom_list=prize, item=self.title, occurrence=1, position=5, fact="2020")
        row = self.only("featured")
        self.assertEqual((row["won"], row["year_won"], row["place"]), (True, "2023", None))
        self.assertEqual((row["index"], row["items_count"]), (1, 4))
        self.assertEqual([item["title"] for item in row["items"]], ["other-1", "title", "other-2", "title"])

    def test_one_year_of_winners_gives_its_own_year(self):
        self.featured("The Steam Awards 2024", [self.title], edition="2024", kind="award", is_ranked=False)
        row = self.only("featured")
        self.assertEqual((row["won"], row["year_won"]), (True, "2024"))

    def test_a_ceremonys_nominee_has_not_won(self):
        starts_at = datetime(2026, 11, 10, tzinfo=UTC)
        window = registry.LiveWindow(starts_at=starts_at, ends_at=starts_at + timedelta(hours=3))
        winner, nominee = self.films(2)
        self.featured(
            "Booker Prize 2026",
            [winner, nominee],
            rows={"mark": ["won", ""]},
            edition="2026",
            kind="award",
            is_ranked=False,
            live_windows=(window,),
        )
        won, not_won = (self.get(item)["featured"]["results"][0] for item in (winner, nominee))
        self.assertEqual((won["won"], won["year_won"]), (True, "2026"))
        self.assertEqual((not_won["won"], not_won["year_won"]), (False, None))

    def test_wins_come_first_then_the_best_places_then_lists_without_places(self):
        others = self.films(3)
        self.featured("No places", [self.title], kind="canon", is_ranked=False)
        self.featured("Second of four", [others[0], self.title, *others[1:]])
        self.featured("First of two", [self.title, others[0]])
        self.featured("First of four", [self.title, *others])
        self.featured("Prize", [self.title], rows={"fact": "2020"}, kind="award", is_ranked=False)
        self.assertEqual(
            self.names("featured"),
            ["Prize", "First of four", "First of two", "Second of four", "No places"],
        )

    def test_lists_search_does_not_show_are_left_out(self):
        self.featured("Shown", [self.title])
        self.featured("Mostly missing", [self.title], entry_count=10, resolved_count=1)
        hidden = self.featured("Not public yet", [self.title])
        CustomList.objects.filter(pk=hidden.pk).update(visibility=PRIVATE)
        unfeatured = self.featured("Not featured yet", [self.title])
        CustomList.objects.filter(pk=unfeatured.pk).update(is_featured=False)
        self.featured("Retired", [self.title])
        self.definitions.pop()
        self.assertEqual(self.names("featured"), ["Shown"])
        self.assertEqual(self.get()["community"], NOTHING)


class CommunityHoldingTests(MediaListsTestCase):
    """Everyone's lists a title is in: whose the viewer sees, and in what order."""

    def test_a_row_names_its_owner(self):
        maya = self.friend("maya", display_name="Maya")
        self.community("Class war at the movies", [self.title], maya)
        row = self.only("community")
        self.assertEqual(row["name"], "Class war at the movies")
        self.assertEqual((row["owner"]["id"], row["owner"]["display_name"]), (maya.id, "Maya"))

    def test_a_numbered_list_gives_where_the_title_stands(self):
        others = self.films(3)
        self.community("Plain", [*others, self.title], self.viewer, updated=2)
        self.community("Numbered", [*others, self.title], self.viewer, is_ranked=True, updated=1)
        plain, numbered = self.get()["community"]["results"]
        self.assertEqual((plain["place"], plain["places"]), (None, None))
        self.assertEqual((numbered["place"], numbered["places"]), (4, 4))

    def test_friends_come_first_and_your_own_last(self):
        stranger, maya, theo = self.user("stranger"), self.friend("maya"), self.friend("theo")
        self.community("Yours", [self.title], self.viewer, updated=9)
        self.community("A stranger's", [self.title], stranger, updated=8)
        self.community("Maya's older", [self.title], maya, updated=1)
        self.community("Theo's", [self.title], theo, updated=2)
        self.community("Maya's newer", [self.title], maya, updated=3)
        self.assertEqual(
            self.names("community"),
            ["Maya's newer", "Theo's", "Maya's older", "A stranger's", "Yours"],
        )

    def test_whose_lists_show_follows_the_rule_for_one_owner(self):
        owners = {
            "you": self.viewer,
            "anyone": self.user("anyone"),
            "friend": self.friend("friend"),
            "private": self.user("private", profile_private=True),
            "private friend": self.friend("private-friend", profile_private=True),
            "private asked": self.user("private-asked", profile_private=True),
            "blocks you": self.friend("blocks-you"),
            "you block": self.friend("you-block"),
        }
        Follow.objects.create(
            from_user=self.viewer,
            to_user=owners["private asked"],
            status=FollowStatus.PENDING,
        )
        Block.objects.create(blocker=owners["blocks you"], blocked=self.viewer)
        Block.objects.create(blocker=self.viewer, blocked=owners["you block"])
        for owner in owners.values():
            for visibility in (PUBLIC, UNLISTED, PRIVATE):
                self.community(visibility, [self.title], owner, visibility=visibility)
            shared = self.community("shared", [self.title], owner, visibility=PRIVATE)
            shared.collaborators.add(self.viewer)

        seen = {
            name: set(community_lists(self.viewer).filter(owner=owner).values_list("name", flat=True))
            for name, owner in owners.items()
        }
        self.assertEqual(
            seen,
            {
                name: set(_lists_visible_to(self.viewer, owner).values_list("name", flat=True))
                for name, owner in owners.items()
            },
        )
        self.assertEqual(
            seen,
            {
                "you": {"public", "unlisted", "private", "shared"},
                "anyone": {"public", "shared"},
                "friend": {"public", "shared"},
                "private": {"shared"},
                "private friend": {"public", "shared"},
                "private asked": {"shared"},
                "blocks you": set(),
                "you block": set(),
            },
        )
        self.assertEqual(self.get()["community"]["count"], sum(len(names) for names in seen.values()))

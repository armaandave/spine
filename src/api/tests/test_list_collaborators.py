"""Who may read and change a list others help edit, and how its order holds up."""

from django.contrib.auth import get_user_model
from django.db import connection
from django.test import Client, TestCase
from django.test.utils import CaptureQueriesContext
from django.urls import reverse
from rest_framework import status
from rest_framework.test import APIClient

from app.models import Item, MediaTypes, Sources
from lists.models import CustomList, CustomListItem, PersonListItem
from social.models import Block

FORBIDDEN = {status.HTTP_403_FORBIDDEN, status.HTTP_404_NOT_FOUND}


class CollaboratorTestCase(TestCase):
    """An owner's ranked media list and people list, each with a collaborator."""

    def setUp(self):
        User = get_user_model()
        self.owner = User.objects.create_user(username="owner", password="strong-password-123")
        self.helper = User.objects.create_user(username="helper", password="strong-password-123")
        self.friend = User.objects.create_user(username="friend", password="strong-password-123")
        self.films = CustomList.objects.create(owner=self.owner, name="Films", is_ranked=True, visibility="private")
        self.people = CustomList.objects.create(
            owner=self.owner, name="People", list_type=CustomList.ListType.PEOPLE, visibility="private",
        )
        for custom_list in (self.films, self.people):
            custom_list.collaborators.add(self.helper)
        self.items = [self.film(number) for number in range(1, 4)]
        for position, item in enumerate(self.items, start=1):
            CustomListItem.objects.create(custom_list=self.films, item=item, position=position)
        self.person = PersonListItem.objects.create(
            custom_list=self.people, source=Sources.TMDB.value, person_id="819", name="Edward Norton",
        )
        self.client = APIClient()
        self.client.force_authenticate(self.helper)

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

    def order(self):
        rows = CustomListItem.objects.filter(custom_list=self.films).order_by("position")
        return [(row.position, row.item_id) for row in rows]


class BlockedCollaboratorTests(CollaboratorTestCase):
    """A block, either way, ends the help: nothing can be read or changed."""

    def requests(self):
        films, people = f"/api/v1/lists/{self.films.id}/", f"/api/v1/lists/{self.people.id}/"
        reorder = {"item_ids": [item.id for item in reversed(self.items)]}
        return [
            ("get", films, None),
            ("get", f"{films}items/", None),
            ("get", people, None),
            ("get", f"{people}people/", None),
            ("get", f"{films}comments/", None),
            ("patch", films, {"name": "Taken over"}),
            ("post", f"{films}items/", {"ref": self.ref(self.film(9))}),
            ("delete", f"{films}items/{self.items[0].id}/", None),
            ("patch", f"{films}items/reorder/", reorder),
            ("patch", people, {"name": "Taken over"}),
            ("post", f"{people}people/", {"ref": {"source": "tmdb", "id": "819"}}),
            ("delete", f"{people}people/{self.person.id}/", None),
            ("patch", f"{people}people/reorder/", {"entry_ids": [self.person.id]}),
        ]

    def test_every_list_route_refuses_across_a_block(self):
        before = self.order()
        requests = self.requests()
        for blocker, blocked in ((self.owner, self.helper), (self.helper, self.owner)):
            block = Block.objects.create(blocker=blocker, blocked=blocked)
            for method, path, body in requests:
                with self.subTest(blocker=blocker.username, method=method, path=path):
                    response = getattr(self.client, method)(path, body, format="json")
                    self.assertIn(response.status_code, FORBIDDEN, response.data)
            block.delete()
        self.films.refresh_from_db()
        self.people.refresh_from_db()
        self.assertEqual((self.films.name, self.people.name), ("Films", "People"))
        self.assertEqual(self.order(), before)
        self.assertTrue(PersonListItem.objects.filter(pk=self.person.pk).exists())

    def test_a_blocked_collaborators_lists_leave_out_the_owners(self):
        mine = CustomList.objects.create(owner=self.helper, name="Mine")
        path = "/api/v1/lists/?list_type=all"
        self.assertEqual(len(self.client.get(path).data["results"]), 3)

        Block.objects.create(blocker=self.owner, blocked=self.helper)

        self.assertEqual([entry["id"] for entry in self.client.get(path).data["results"]], [mine.id])

    def test_the_web_toggle_and_edit_refuse_across_a_block(self):
        web = Client()
        web.force_login(self.helper)
        Block.objects.create(blocker=self.owner, blocked=self.helper)

        toggle = web.post(reverse("list_item_toggle"), {"item_id": self.items[0].id, "custom_list_id": self.films.id})
        web.post(reverse("list_edit"), {"list_id": self.films.id, "name": "Taken over"})

        self.assertEqual(toggle.status_code, status.HTTP_404_NOT_FOUND)
        self.films.refresh_from_db()
        self.assertEqual(self.films.name, "Films")
        self.assertEqual(self.films.items.count(), 3)


class CollaboratorMembershipTests(CollaboratorTestCase):
    """Only the owner chooses who helps."""

    def names(self):
        return sorted(self.films.collaborators.values_list("username", flat=True))

    def test_a_collaborator_cannot_replace_the_collaborators(self):
        path = f"/api/v1/lists/{self.films.id}/"
        for usernames in ([], ["friend"], ["helper", "friend"]):
            with self.subTest(usernames=usernames):
                body = {"name": "New name", "collaborator_usernames": usernames}
                self.assertEqual(self.client.patch(path, body, format="json").status_code, status.HTTP_403_FORBIDDEN)
        self.films.refresh_from_db()
        self.assertEqual((self.films.name, self.names()), ("Films", ["helper"]))

        # The rest of the list is still theirs to edit.
        self.assertEqual(self.client.patch(path, {"name": "New name"}, format="json").status_code, status.HTTP_200_OK)

        self.client.force_authenticate(self.owner)
        self.client.patch(path, {"collaborator_usernames": ["friend"]}, format="json")
        self.assertEqual(self.names(), ["friend"])

    def test_a_collaborators_web_edit_leaves_the_collaborators_alone(self):
        web = Client()
        web.force_login(self.helper)

        web.post(reverse("list_edit"), {"list_id": self.films.id, "name": "New name", "collaborators": [self.friend.id]})

        self.films.refresh_from_db()
        self.assertEqual((self.films.name, self.names()), ("New name", ["helper"]))


class RankedOrderTests(CollaboratorTestCase):
    """Writes to a ranked list take turns, so its places stay 1, 2, 3."""

    def test_places_stay_whole_through_an_add_a_removal_and_a_reorder(self):
        base = f"/api/v1/lists/{self.films.id}/items/"
        added = self.film(9)
        self.client.post(base, {"ref": self.ref(added)}, format="json")
        self.client.delete(f"{base}{self.items[0].id}/")
        ids = [added.id, self.items[2].id, self.items[1].id]

        response = self.client.patch(f"{base}reorder/", {"item_ids": ids}, format="json")

        self.assertEqual(response.status_code, status.HTTP_200_OK, response.data)
        self.assertEqual(self.order(), list(enumerate(ids, start=1)))

    def test_an_order_from_before_anothers_change_is_refused_whole(self):
        path = f"/api/v1/lists/{self.films.id}/items/reorder/"
        ids = [item.id for item in reversed(self.items)]
        before = self.order()
        for stale in (ids[:-1], [*ids, self.film(9).id], [ids[0], ids[0], ids[1]]):
            with self.subTest(item_ids=stale):
                response = self.client.patch(path, {"item_ids": stale}, format="json")
                self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)
        self.assertEqual(self.order(), before)

    def test_each_write_takes_the_lists_lock_before_it_reads_the_order(self):
        # SQLite has no row locks, so this checks the order of the reads: the list's own
        # row is read again inside the transaction, before any place in it.
        base = f"/api/v1/lists/{self.films.id}/items/"
        writes = (
            ("post", base, {"ref": self.ref(self.film(9))}),
            ("delete", f"{base}{self.items[0].id}/", None),
            ("patch", f"{base}reorder/", {"item_ids": []}),
        )
        for method, path, body in writes:
            with self.subTest(method=method, path=path), CaptureQueriesContext(connection) as queries:
                getattr(self.client, method)(path, body, format="json")
            statements = [query["sql"] for query in queries]
            start = next(i for i, sql in enumerate(statements) if sql.startswith("SAVEPOINT"))
            self.assertIn('FROM "lists_customlist" WHERE', statements[start + 1])

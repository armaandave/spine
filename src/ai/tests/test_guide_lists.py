from django.contrib.auth import get_user_model

from ai.tests.guide_support import calls, last_result, tool_call, words
from ai.tests.test_guide import GuideTestCase
from lists.models import CustomList


class ListsTests(GuideTestCase):
    """What he says of their lists is what the app says of them."""

    def test_he_counts_their_lists_as_their_profile_does(self):
        friend = get_user_model().objects.create_user(username="friend", password="strong-password-123")
        for name in ("Crime", "Rainy days"):
            CustomList.objects.create(owner=self.user, name=name)
        CustomList.objects.create(owner=self.user, name="Directors", list_type=CustomList.ListType.PEOPLE)
        CustomList.objects.create(owner=friend, name="Ours").collaborators.add(self.user)
        seen = []

        self.say("how many lists do i have", calls(tool_call("my_lists")), lambda messages: seen.append(last_result(messages)) or words("three")(messages))

        profile = self.client.get(f"/api/v1/users/{self.user.username}/").json()
        self.assertEqual((seen[0]["how_many"], profile["counts"]["lists"]), (3, 3))
        self.assertEqual({row["name"] for row in seen[0]["lists"]}, {"Crime", "Rainy days", "Ours"})
        self.assertEqual(seen[0]["people_lists"], [{"name": "Directors", "people": 0}])

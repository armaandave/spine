from django.contrib.auth import get_user_model

from ai.models import Turn
from ai.tests.guide_support import calls, last_result, tool_call, turn_of, words
from ai.tests.test_guide import GuideTestCase
from app.models import Status
from lists.models import CustomList

HEAT = "tmdb/movie/949"


class ListsTests(GuideTestCase):
    """What he says of their lists is what the app says of them."""

    def setUp(self):
        super().setUp()
        self.friend = get_user_model().objects.create_user(username="friend", password="strong-password-123")

    def test_he_says_how_many_lists_they_have_as_their_profile_does_and_never_the_models_count(self):
        crime, _ = (CustomList.objects.create(owner=self.user, name=name) for name in ("Crime", "Rainy days"))
        crime.items.add(self.movie("949", "Heat"))
        CustomList.objects.create(owner=self.user, name="Directors", list_type=CustomList.ListType.PEOPLE)
        CustomList.objects.create(owner=self.friend, name="Ours").collaborators.add(self.user)
        profile = self.client.get(f"/api/v1/users/{self.user.username}/").json()
        self.assertEqual(profile["counts"]["lists"], 3)

        for asked in ("how many lists do i have", "What lists do I have?", "my lists", "so what's on my lists"):
            turn = turn_of(self.say(asked, lines=("two lists, crime is the big one", "two lists of yours")))

            with self.subTest(asked=asked):
                self.assertEqual(self.script.rounds, [], "the model isn't asked")
                self.assertEqual(turn["line"], "3 lists")
                self.assertEqual((turn["view"]["kind"], turn["view"]["list"]["name"]), ("list", "Crime"))
                self.assertIn("3, in your line. the biggest first: Crime (1 titles), Ours (0 titles), Rainy days (0 titles), Directors (0 people).", self.script.notes[0])

    def test_a_question_about_some_of_their_lists_is_for_the_model(self):
        CustomList.objects.create(owner=self.user, name="Crime")

        for asked in ("how many lists is heat on", "which lists have heat", "add heat to my lists"):
            self.say(asked, words("none"), words("none"))

            self.assertTrue(self.script.rounds, asked)

    def test_the_model_is_told_which_of_the_lists_they_can_change_a_message_names(self):
        ours = CustomList.objects.create(owner=self.friend, name="Rainy Days!", is_ranked=True)
        ours.collaborators.add(self.user)
        CustomList.objects.create(owner=self.friend, name="Rainy")
        CustomList.objects.create(owner=self.user, name="Sunny days")

        self.say("put heat on rainy days", words("ok"))

        told = self.script.rounds[0][0]["content"][1]["text"]
        self.assertIn(f"Lists of theirs this message may name: Rainy Days! (list_id {ours.pk}, ranked).", told)

    def test_another_persons_list_says_nothing_of_what_is_on_it(self):
        secret = CustomList.objects.create(owner=self.friend, name="Secret", visibility=CustomList.Visibility.PRIVATE)
        secret.items.add(self.movie("949", "Heat"))
        self.movie("1", "Arrival")
        heard = []

        for title in (HEAT, "tmdb/movie/1"):
            self.say("add it", calls(tool_call("add_to_list", title=title, list_id=secret.pk)), lambda messages: heard.append(last_result(messages)) or words("no")(messages))

        self.assertEqual(heard[0], heard[1])


class PlaceOnAListTests(GuideTestCase):
    """A number beside a list's name is a place on it, never stars."""

    def setUp(self):
        super().setUp()
        self.rainy = CustomList.objects.create(owner=self.user, name="Rainy days")
        self.rainy.items.add(self.movie("949", "Heat", year=1995, status=Status.COMPLETED.value))

    def test_a_place_on_a_list_that_has_none_is_said_not_rated(self):
        seen = []

        def say_so(messages):
            seen.append(last_result(messages)["error"])
            return calls(tool_call("answer", hold="list", list_id=self.rainy.pk, facts="it has no order", replies=["heat to 1 star", "move heat up", "add zodiac"]))(messages)

        turn = turn_of(self.say("move heat to 1 on rainy days", calls(tool_call("rate", title=HEAT, stars=1)), say_so))

        self.assertIn(f"1 is a place on their list Rainy days (list_id {self.rainy.pk}), not stars", seen[0])
        self.assertEqual((turn["state"], turn["view"]["kind"]), (Turn.ANSWERED, "list"))
        self.assertEqual(turn["replies"], [{"text": "add zodiac"}], "nor do his replies rate it, or move it where nothing has a place")

    def test_stars_in_a_message_that_names_a_list_are_stars(self):
        rated = calls(tool_call("rate", title=HEAT, stars=1), tool_call("remove_from_list", title=HEAT, list_id=self.rainy.pk))

        turn = turn_of(self.say("heat is a 1, take it off rainy days", rated))

        self.assertEqual(turn["state"], Turn.WAITING)

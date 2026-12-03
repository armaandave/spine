from ai.models import Turn
from ai.tests.guide_support import calls, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from api.views.lists import LIST_PREVIEW_ITEM_LIMIT
from lists.models import CustomList, CustomListItem


class RemovedTitlesTests(GuideTestCase):
    """A change that takes titles off a list leaves them on its card until the check."""

    def make_list(self, count, *, ranked=False, name="Favorites"):
        """Make a list of ``count`` films at positions 1 to ``count``; return both."""
        custom_list = CustomList.objects.create(owner=self.user, name=name, is_ranked=ranked)
        films = [self.movie(str(100 + number), f"Film {number}", year=2020) for number in range(1, count + 1)]
        for number, film in enumerate(films, 1):
            CustomListItem.objects.create(custom_list=custom_list, item=film, position=number)
        return custom_list, films

    def ask_to_take_off(self, custom_list, film):
        """Ask him to take a film off a list; return the turn he leaves waiting."""
        call = tool_call("remove_from_list", list_id=custom_list.pk, title=f"tmdb/movie/{film.media_id}")
        turn = turn_of(self.say(f"take {film.title} off {custom_list.name}", calls(call)))
        self.assertEqual(turn["state"], Turn.WAITING)
        return turn

    @staticmethod
    def ids(turn):
        """Return the item ids of a list card's rows, in the order it draws them."""
        return [row["ref"]["item_id"] for row in turn["view"]["list"]["preview_items"]]

    def test_the_title_stays_on_the_card_marked_removed_until_the_check(self):
        custom_list, films = self.make_list(4)

        turn = self.ask_to_take_off(custom_list, films[1])

        self.assertEqual(turn["view"]["kind"], "list")
        self.assertEqual(turn["view"]["removed"], [films[1].pk])
        self.assertEqual(turn["view"]["ringed"], [])
        self.assertEqual(self.ids(turn), [film.pk for film in films], "the list as it stands now")
        self.assertEqual(custom_list.items.count(), 4, "nothing is taken off before the check")

    def test_after_the_check_the_list_comes_without_it(self):
        custom_list, films = self.make_list(4)
        turn = self.ask_to_take_off(custom_list, films[1])

        saved = self.tap(turn).json()["turn"]

        self.assertEqual(saved["view"]["removed"], [])
        self.assertEqual(self.ids(saved), [films[0].pk, films[2].pk, films[3].pk])
        self.assertEqual(custom_list.items.count(), 3)

    def test_a_title_far_down_a_long_list_is_among_the_first_rows(self):
        custom_list, films = self.make_list(LIST_PREVIEW_ITEM_LIMIT + 8)
        far = films[-3]

        turn = self.ask_to_take_off(custom_list, far)

        shown = self.ids(turn)
        self.assertEqual(len(shown), LIST_PREVIEW_ITEM_LIMIT)
        self.assertIn(far.pk, shown)
        self.assertEqual(turn["view"]["removed"], [far.pk])
        self.assertEqual(shown, sorted(shown), "the rows keep their order")

    def test_a_ranked_list_keeps_its_numbers_as_they_are_until_the_check(self):
        custom_list, films = self.make_list(5, ranked=True)

        turn = self.ask_to_take_off(custom_list, films[1])

        rows = turn["view"]["list"]["preview_items"]
        self.assertEqual([(row["ref"]["item_id"], row["position"]) for row in rows], [(film.pk, number) for number, film in enumerate(films, 1)])
        saved = self.tap(turn).json()["turn"]
        numbers = [(row["ref"]["item_id"], row["position"]) for row in saved["view"]["list"]["preview_items"]]
        self.assertEqual(numbers, [(film.pk, number) for number, film in enumerate([films[0], *films[2:]], 1)])

    def test_two_titles_taken_off_a_ranked_list_both_stay_where_they_are(self):
        custom_list, films = self.make_list(6, ranked=True)
        take = calls(
            tool_call("remove_from_list", list_id=custom_list.pk, title=f"tmdb/movie/{films[1].media_id}"),
            tool_call("remove_from_list", list_id=custom_list.pk, title=f"tmdb/movie/{films[2].media_id}"),
        )

        turn = turn_of(self.say("take film 2 and film 3 off favorites", take))

        self.assertEqual(sorted(turn["view"]["removed"]), sorted([films[1].pk, films[2].pk]))
        rows = turn["view"]["list"]["preview_items"]
        self.assertEqual([(row["ref"]["item_id"], row["position"]) for row in rows], [(film.pk, number) for number, film in enumerate(films, 1)])

    def test_taking_one_off_and_adding_another_marks_each_its_own_way(self):
        custom_list, films = self.make_list(3)
        new = self.movie("999", "Newcomer", year=2024)
        both = calls(
            tool_call("remove_from_list", list_id=custom_list.pk, title=f"tmdb/movie/{films[0].media_id}"),
            tool_call("add_to_list", list_id=custom_list.pk, title="tmdb/movie/999"),
        )

        turn = turn_of(self.say("swap film 1 for newcomer on favorites", both))

        self.assertEqual((turn["view"]["removed"], turn["view"]["ringed"]), ([films[0].pk], [new.pk]))
        self.assertEqual(set(self.ids(turn)), {film.pk for film in films} | {new.pk})

    def test_a_change_that_takes_nothing_off_names_nothing_removed(self):
        custom_list, _ = self.make_list(2)
        new = self.movie("999", "Newcomer", year=2024)

        turn = turn_of(self.say("add newcomer to favorites", calls(tool_call("add_to_list", list_id=custom_list.pk, title="tmdb/movie/999"))))

        self.assertEqual((turn["view"]["removed"], turn["view"]["ringed"]), ([], [new.pk]))

    def test_undoing_an_add_takes_the_title_off_and_marks_it_removed(self):
        custom_list, _ = self.make_list(2)
        new = self.movie("999", "Newcomer", year=2024)
        added = turn_of(self.say("add newcomer to favorites", calls(tool_call("add_to_list", list_id=custom_list.pk, title="tmdb/movie/999"))))
        self.tap(added)

        turn = turn_of(self.say("undo that", calls(tool_call("undo"))))

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual((turn["view"]["removed"], turn["view"]["ringed"]), ([new.pk], []))
        self.assertIn(new.pk, self.ids(turn))
        self.assertTrue(custom_list.items.filter(pk=new.pk).exists(), "nothing is taken off before the check")
        saved = self.tap(turn).json()["turn"]
        self.assertEqual(saved["view"]["removed"], [])
        self.assertFalse(custom_list.items.filter(pk=new.pk).exists())

    def test_undoing_a_removal_rings_the_title_that_comes_back(self):
        custom_list, films = self.make_list(3)
        self.tap(self.ask_to_take_off(custom_list, films[1]))

        turn = turn_of(self.say("undo that", calls(tool_call("undo"))))

        self.assertEqual((turn["view"]["removed"], turn["view"]["ringed"]), ([], [films[1].pk]))
        self.assertIn(films[1].pk, self.ids(turn))

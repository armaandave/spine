from concurrent.futures import Future
from datetime import date, timedelta
from unittest.mock import patch

from django.test import SimpleTestCase

from ai.guide import fame, toolset
from ai.models import Turn
from ai.tests.guide_support import Scripted, calls, last_result, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from app.models import Item
from lists.models import CustomList

TODAY = date(2026, 12, 3)
DUNE_1984, DUNE_2021, PART_TWO, PART_THREE = "tmdb/movie/841", "tmdb/movie/438631", "tmdb/movie/693134", "tmdb/movie/1170608"
SEARCH_DUNE = calls(tool_call("search", query="dune", type="movie"))


def found(title, media_id, year, released=None):
    """Return a search row as the app's search sends it."""
    return {
        "title": title,
        "year": year,
        "release_date": released or f"{year}-06-01",
        "ref": {"source": "tmdb", "media_type": "movie", "media_id": media_id},
        "user_state": {},
    }


class SetTests(GuideTestCase):
    """A set they name whole is changed together: never a question to tap several."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch("app.user_calendar.today", return_value=TODAY))
        for media_id, title, year in (("841", "Dune", 1984), ("438631", "Dune", 2021), ("693134", "Dune: Part Two", 2024)):
            self.movie(media_id, title, year=year)
        coming = self.movie("1170608", "Dune: Part Three", year=2026)
        coming.release_date = date(2026, 12, 15)
        coming.save()
        self.coming = found("Dune: Part Three", "1170608", 2026, released="2026-12-15")
        rows = [found("Dune", "438631", 2021), found("Dune", "841", 1984), found("Dune: Part Two", "693134", 2024), self.coming]
        votes = {("tmdb", "movie", row["ref"]["media_id"]): 9000 for row in rows}
        self.enterContext(patch("ai.guide.toolset.search_titles", return_value=(rows, [], votes)))

    @staticmethod
    def logs(*titles):
        """Return the model's move that logs each title at five stars."""
        return calls(*(tool_call("log", title=title, stars=5) for title in titles))

    def test_every_title_of_a_set_waits_together_and_the_line_says_the_stars(self):
        turn = turn_of(self.say("log all the dune movies, 5 stars each", SEARCH_DUNE, self.logs(DUNE_1984, DUNE_2021, PART_TWO)))

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["view"]["kind"], "posts")
        self.assertEqual(len(turn["view"]["posts"]), 3)
        self.assertEqual(turn["line"], "all three, 5 stars?")
        self.assertIn({"text": "never mind", "drop": True}, turn["replies"])

    def test_the_search_says_which_titles_are_not_out_yet(self):
        self.say("log all the dune movies, 5 stars each", SEARCH_DUNE, calls(tool_call("answer", hold="nothing", facts="x")))

        results = last_result(self.script.rounds[1])["results"]
        self.assertEqual([row["id"] for row in results if row.get("unreleased")], [PART_THREE])

    def test_a_title_that_is_not_out_yet_is_refused_and_left_out(self):
        turn = turn_of(
            self.say(
                "log all the dune movies, 5 stars each",
                SEARCH_DUNE,
                self.logs(DUNE_1984, DUNE_2021, PART_TWO, PART_THREE),
                self.logs(DUNE_1984, DUNE_2021, PART_TWO),
            ),
        )

        self.assertIn("Dune: Part Three isn't out until December 15", str(last_result(self.script.rounds[2])))
        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["line"], "all three, 5 stars?")

    def test_a_film_out_in_two_days_can_be_logged_but_is_no_part_of_a_set(self):
        soon = TODAY + timedelta(days=2)
        Item.objects.filter(media_id="1170608").update(release_date=soon)
        self.coming["release_date"] = soon.isoformat()

        turn = turn_of(self.say("log dune part three, 5 stars", SEARCH_DUNE, self.logs(PART_THREE)))
        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertNotIn("unreleased", str(last_result(self.script.rounds[1])))

        self.say("log all the dune movies, 5 stars each", SEARCH_DUNE, calls(tool_call("answer", hold="nothing", facts="x")))
        results = last_result(self.script.rounds[1])["results"]
        self.assertEqual([row["id"] for row in results if row.get("unreleased")], [PART_THREE])

    def test_a_question_that_asks_them_to_tap_several_is_refused_for_a_set(self):
        options = [{"title": DUNE_1984}, {"title": DUNE_2021}, {"title": PART_TWO}]
        turn = turn_of(
            self.say(
                "log all the dune movies, 5 stars each",
                SEARCH_DUNE,
                calls(tool_call("ask", question="Which Dune movies?", options=options)),
                self.logs(DUNE_1984, DUNE_2021, PART_TWO),
            ),
        )

        self.assertIn("They named a whole set", str(last_result(self.script.rounds[2])))
        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["view"]["kind"], "posts")

    def test_a_set_searched_whole_has_its_pages_fetched_while_he_writes_the_changes(self):
        done = Future()
        done.set_result(None)
        with patch("ai.guide.picks.detail_later", return_value=done) as fetched:
            turn = turn_of(
                self.say(
                    "log all the dune movies, 5 stars each",
                    calls(tool_call("search", query="dune", type="movie", whole_set=True)),
                    self.logs(DUNE_1984, DUNE_2021, PART_TWO),
                ),
            )

        asked = sorted(call.args[0].media_id for call in fetched.call_args_list)
        self.assertEqual(asked, ["1170608", "438631", "693134", "841"])
        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertFalse(toolset.search_titles.call_args.kwargs["names"], "a set's makers are not looked up: they would queue ahead")

    def test_a_search_that_is_not_for_a_set_fetches_nothing_and_names_the_makers(self):
        with patch("ai.guide.picks.detail_later") as fetched:
            self.say("log dune", SEARCH_DUNE, calls(tool_call("answer", hold="nothing", facts="x")))

        fetched.assert_not_called()
        self.assertTrue(toolset.search_titles.call_args.kwargs["names"])

    def test_two_titles_of_one_name_are_no_guess_when_they_said_both(self):
        turn = turn_of(self.say("log both dunes, 5 stars each", SEARCH_DUNE, self.logs(DUNE_1984, DUNE_2021)))

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["line"], "both, 5 stars?")

    def test_without_a_set_two_titles_of_one_name_are_still_a_question(self):
        options = [{"title": DUNE_2021}, {"title": DUNE_1984}]
        turn = turn_of(
            self.say(
                "log dune 5 stars",
                SEARCH_DUNE,
                self.logs(DUNE_2021),
                calls(tool_call("ask", question="Which Dune?", options=options)),
            ),
        )

        self.assertIn("shares its name", str(last_result(self.script.rounds[2])))
        self.assertEqual(turn["view"]["kind"], "choice")


    def test_typing_past_an_open_question_is_no_leave_to_guess(self):
        others = [self.movie("949", "Heat"), self.movie("1949", "Zodiac")]
        options = [{"title": f"tmdb/movie/{film.media_id}"} for film in others]
        self.say("log that crime one", calls(tool_call("ask", question="Which one?", options=options)))

        self.say("log dune 5 stars", SEARCH_DUNE, self.logs(DUNE_2021), calls(tool_call("answer", hold="nothing", facts="x")))

        self.assertIn("shares its name", str(last_result(self.script.rounds[2])))

    def test_both_or_every_said_of_something_else_names_no_set(self):
        options = [{"title": DUNE_2021}, {"title": DUNE_1984}]
        turn = turn_of(
            self.say(
                "log dune 5 stars, both my kids loved it and i cry every time",
                SEARCH_DUNE,
                self.logs(DUNE_2021),
                calls(tool_call("ask", question="Which Dune?", options=options)),
            ),
        )

        self.assertIn("shares its name", str(last_result(self.script.rounds[2])))
        self.assertEqual(turn["view"]["kind"], "choice")

    def test_a_set_the_model_searched_whole_is_no_question_whatever_they_call_it(self):
        options = [{"title": DUNE_1984}, {"title": DUNE_2021}]
        turn = turn_of(
            self.say(
                "log the lynch and villeneuve pair, 5 stars",
                calls(tool_call("search", query="dune", type="movie", whole_set=True)),
                calls(tool_call("ask", question="Which Dune?", options=options)),
                self.logs(DUNE_1984, DUNE_2021),
            ),
        )

        self.assertIn("They named a whole set", str(last_result(self.script.rounds[2])))
        self.assertEqual(turn["state"], Turn.WAITING)


class NamesThemAllTests(SimpleTestCase):
    """A set is every title of a name, so its words stand beside that name."""

    def test_the_words_that_name_every_title_of_a_name(self):
        for said, name in (
            ("log all the dune movies, 5 stars each", "dune"),
            ("log both dunes", "dune"),
            ("heart both dune films", "Dune"),
            ("give all 8 harry potters a 4", "harry potter"),
            ("every batman movie is a 5", "batman"),
            ("log all the matrix movies", "The Matrix"),
            ("seen both versions of little women", "little women"),
            ("all three parts of dune 5 stars", "dune"),
            ("the lord of the rings movies, 5 each", "lord of the rings"),
            ("log the before trilogy", "before"),
        ):
            with self.subTest(said=said):
                self.assertTrue(fame.names_them_all(name, said))

    def test_one_title_beside_the_same_words_is_not_a_set(self):
        for said, name in (
            ("log dune, both my kids loved it", "dune"),
            ("dune 4 stars, i cry every time", "dune"),
            ("log dune and arrival, 5 stars each", "dune"),
            ("watched all of the bear last night", "the bear"),
            ("saw dune with the whole family", "dune"),
            ("dune is one of my favorite movies", "dune"),
        ):
            with self.subTest(said=said):
                self.assertFalse(fame.names_them_all(name, said))


class WhichListTests(GuideTestCase):
    """Which list holds the title they are adding: the title stays in his hands."""

    def setUp(self):
        super().setUp()
        names = ("Comfort shows", "On repeat", "Directors I'd follow anywhere", "Best of 2025")
        self.lists = {name: CustomList.objects.create(owner=self.user, name=name) for name in names}
        self.movie("666277", "Past Lives", year=2023)
        rows = [found("Past Lives", "666277", 2023)]
        self.enterContext(patch("ai.guide.toolset.search_titles", return_value=(rows, [], {("tmdb", "movie", "666277"): 9000})))

    def ask_which(self, said, *names):
        """Say it, and have the model ask which of these lists; return the turn."""
        options = [{"list_id": self.lists[name].pk} for name in names]
        search = calls(tool_call("search", query="past lives", type="movie"))
        return turn_of(self.say(said, search, calls(tool_call("ask", question="Which list?", options=options))))

    def test_the_title_is_held_while_he_asks_and_a_list_they_dont_have_can_be_made(self):
        turn = self.ask_which("add past lives to my comfort movies list", "Comfort shows", "On repeat", "Best of 2025")

        self.assertEqual(turn["view"]["kind"], "title")
        self.assertEqual(turn["view"]["title"]["media"]["title"], "Past Lives")
        self.assertEqual([reply["text"] for reply in turn["replies"]], ["Comfort shows", "On repeat", toolset.NEW_LIST])
        self.assertEqual([reply["pick"] for reply in turn["replies"]], [0, 1, 2])

    def test_a_pick_of_the_new_list_tells_the_model_its_name(self):
        turn = self.ask_which("add past lives to my comfort movies list", "Comfort shows", "On repeat", "Best of 2025")
        make = calls(tool_call("create_list", name="Comfort Movies"), tool_call("add_to_list", list_id="new", title="tmdb/movie/666277"))

        done = turn_of(self.send({"turn": turn["id"], "pick": 2}, Scripted(make, lines=("new list?",))))

        self.assertEqual(last_result(self.script.rounds[0]), {"picked": {"new_list": "Comfort Movies"}})
        self.assertEqual(done["state"], Turn.WAITING)
        self.assertEqual(done["view"]["kind"], "list")

    def test_a_list_they_have_is_not_offered_again_as_new(self):
        turn = self.ask_which("add past lives to my comfort shows list", "Comfort shows", "On repeat")

        self.assertEqual([reply["text"] for reply in turn["replies"]], ["Comfort shows", "On repeat"])

    def test_a_name_too_long_for_a_chip_is_left_out_never_cut(self):
        turn = self.ask_which("add past lives to a list", "Directors I'd follow anywhere", "On repeat", "Best of 2025")

        self.assertEqual([reply["text"] for reply in turn["replies"]], ["On repeat", "Best of 2025"])
        self.assertEqual([reply["pick"] for reply in turn["replies"]], [0, 1])

    def test_with_no_name_that_fits_he_still_asks_with_the_title_in_hand(self):
        turn = self.ask_which("add past lives to a list", "Directors I'd follow anywhere", "Directors I'd follow anywhere")

        self.assertEqual(turn["replies"], [])
        self.assertEqual(turn["view"]["kind"], "title")


class NamedListTests(GuideTestCase):
    """The list their words put a title on."""

    def test_the_list_their_words_name(self):
        for said, name in (
            ("add past lives to my comfort movies list", "comfort movies"),
            ("put heat on the horror list", "horror"),
            ("add it to a list", ""),
            ("add arrival to my list", ""),
            ("add arrival to my Best of 2025 list please", "Best of 2025"),
        ):
            with self.subTest(said=said):
                self.assertEqual(toolset.named_list(said), name)

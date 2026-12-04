from datetime import date
from unittest.mock import patch

from django.test import SimpleTestCase

from ai.guide import prefetch, typed
from ai.models import Turn
from ai.tests.guide_support import Scripted, calls, last_result, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from ai.tests.test_guide_sets import found

# A thursday.
TODAY = date(2026, 12, 3)
HIS_WORDS = "death weekend last weekend, loved it"
BECOMES_HER, BY_THE_LAKE, LONG_WEEKEND = "tmdb/movie/9374", "tmdb/movie/40343", "tmdb/movie/22824"


class NameTests(SimpleTestCase):
    """A title is theirs by its name, a part of it, its letters, or a slip in it."""

    @staticmethod
    def is_another(said, title, makers=""):
        """Return whether a title is another than the name they typed."""
        name = typed.name_of(said, [title], makers)
        return name is not None and name.is_another and not name.is_entry and not typed.is_whole(said, [title])

    def test_a_title_with_half_of_their_words_is_another_one(self):
        for said, title in (
            (HIS_WORDS, "Death Becomes Her"),
            ("so me and jess watched death weekend last weekend and loved it", "Death Becomes Her"),
            ("heat yesterday and death weekend on sunday", "Death Becomes Her"),
            ("saw the wild thing today", "The Wild Robot"),
            ("log the shawshank escape", "The Shawshank Redemption"),
        ):
            with self.subTest(said=said):
                self.assertTrue(self.is_another(said, title))

    def test_a_title_they_named_in_their_own_way_is_theirs(self):
        for said, title in (
            ("watched death last weekend", "Death Becomes Her"),
            ("watched grand budapest so good", "The Grand Budapest Hotel"),
            ("watched the grand budepest", "The Grand Budapest Hotel"),
            ("played zelda botw", "The Legend of Zelda: Breath of the Wild"),
            ("log lotr", "The Lord of the Rings: The Fellowship of the Ring"),
            ("watched spiderman no way home", "Spider-Man: No Way Home"),
            ("log ocean's 11", "Ocean's Eleven"),
            ("watched marvel civil war", "Captain America: Civil War"),
            ("watched breaking bad with mom", "Breaking Bad"),
            ("watched heat brilliant", "Heat"),
            ("watched dark waters and dark", "Dark"),
            ("log harry potter 3", "Harry Potter and the Prisoner of Azkaban"),
            ("watched the new jurassic park", "Jurassic World Rebirth"),
            ("watched jurassic park four", "Jurassic World"),
            ("give it 4 stars", "Death Becomes Her"),
        ):
            with self.subTest(said=said):
                self.assertFalse(self.is_another(said, title))
        self.assertFalse(self.is_another("watched lynch dune", "Dune Messiah", "David Lynch"))


class PlainWordsTests(SimpleTestCase):
    """A title with its day and how they felt about it is a log, searched as typed."""

    def test_it_is_searched_by_their_own_words(self):
        for said, query, log in (
            (HIS_WORDS, "death weekend", {"again": True, "heart": True}),
            ("watched death weekend last weekend and loved it!", "death weekend", {"again": False, "heart": True}),
            ("heat last night 4.5 stars", None, None),
            ("heat 4.5 last night", "heat", {"again": True, "stars": 4.5, "yesterday": True}),
            ("heat yesterday, hated it", "heat", {"again": True, "yesterday": True}),
        ):
            with self.subTest(said=said):
                plan = prefetch.plan(said, TODAY)
                self.assertEqual(plan and (plan.args["query"], plan.log), query and (query, log))

    def test_words_that_are_no_log_are_the_models(self):
        for said in ("death weekend", "death weekend last weekend", "loved it", "what was heat last weekend, loved it", "add heat last weekend, loved it"):
            with self.subTest(said=said):
                self.assertIsNone(prefetch.plan(said, TODAY))


class TheirWordsTests(GuideTestCase):
    """The exact words they typed decide the title, and with none he offers a choice."""

    prefetching = True
    LAKE = found("The House by the Lake", "40343", 1976)
    HER = found("Death Becomes Her", "9374", 1992)
    LONG = found("Long Weekend", "22824", 1978)

    def setUp(self):
        super().setUp()
        self.enterContext(patch("app.user_calendar.today", return_value=TODAY))
        for row in (self.LAKE, self.HER, self.LONG):
            self.movie(row["ref"]["media_id"], row["title"], year=row["year"])
        self.enterContext(patch("ai.guide.toolset.media_service.with_made_by", side_effect=lambda rows, **_: rows))
        originals = {("tmdb", "movie", "40343"): "Death Weekend"}
        self.enterContext(patch("ai.guide.toolset.media_service.candidate_originals", return_value=originals))

    def finds(self, **results):
        """Have a search find these rows for each query ("death_weekend")."""

        def first_list(_context, query, _kinds):
            rows = results.get(query.replace(" ", "_"), [])
            return {"results": rows, "completed_media_types": ["movie"], "unavailable_media_types": [], "pending_media_types": []}

        return self.enterContext(patch("ai.guide.toolset.first_list", side_effect=first_list))

    def test_his_own_example_is_that_film_on_a_day_he_asks_for(self):
        self.finds(death_weekend=[self.LAKE, self.LONG])

        asked = turn_of(self.say(HIS_WORDS, lines=("saturday or sunday?",)))

        self.assertEqual(self.script.rounds, [], "their own words settle it: the model isn't asked")
        self.assertEqual(asked["view"]["title"]["media"]["title"], "The House by the Lake")
        self.assertEqual([reply["text"] for reply in asked["replies"]], ["saturday", "sunday"])
        self.assertIn('The House by the Lake (they call it "Death Weekend")', self.script.notes[0])

        turn = turn_of(self.send({"message": "saturday"}, Scripted()))

        call = Turn.objects.get(pk=turn["id"]).calls[0]
        self.assertEqual((turn["state"], call["args"]), (Turn.WAITING, {"title": BY_THE_LAKE, "heart": True, "date": "2026-11-28"}))

    def test_a_title_that_lacks_their_words_loses_to_the_one_called_that(self):
        self.finds(death_weekend=[self.HER, self.LAKE])
        wrong, right = (calls(tool_call("log", title=title, date="2026-11-28")) for title in (BECOMES_HER, BY_THE_LAKE))

        turn = turn_of(self.say("me and jess watched death weekend on saturday", calls(tool_call("search", query="death weekend")), wrong, right))

        self.assertIn(f'{BY_THE_LAKE} is called exactly "death weekend"', last_result(self.script.rounds[2])["error"])
        self.assertEqual((turn["state"], turn["view"]["posts"][0]["item"]["media"]["title"]), (Turn.WAITING, "The House by the Lake"))

    def test_their_own_words_are_searched_when_the_model_looked_for_another_title(self):
        self.finds(death_weekend=[self.HER, self.LAKE], death_becomes_her=[self.HER])
        wrong = calls(tool_call("log", title=BECOMES_HER, date="2026-11-28"))

        turn = turn_of(self.say("me and jess watched death weekend on saturday", calls(tool_call("search", query="death becomes her")), wrong, wrong))

        self.assertEqual([row["id"] for row in last_result(self.script.rounds[2])["results"]], [BECOMES_HER, BY_THE_LAKE])
        # The model kept to its own: then they pick, and the one called that is there.
        self.assertEqual({choice["media"]["title"] for choice in turn["view"]["choices"]}, {"Death Becomes Her", "The House by the Lake"})

    def test_with_nothing_called_that_he_offers_the_nearest_and_never_one_of_them(self):
        self.finds(death_weekend=[self.LONG])

        asked = turn_of(self.say(HIS_WORDS, calls(tool_call("log", title=BECOMES_HER, heart=True)), lines=("which one?",)))

        self.assertEqual({choice["media"]["title"] for choice in asked["view"]["choices"]}, {"Death Becomes Her", "Long Weekend"})
        self.assertIn('nothing is called "death weekend"', self.script.notes[0])

        pick = next(choice["pick"] for choice in asked["view"]["choices"] if choice["media"]["title"] == "Long Weekend")
        picked = calls(tool_call("log", title=LONG_WEEKEND, heart=True))
        turn = turn_of(self.send({"turn": asked["id"], "pick": pick}, Scripted(picked, lines=("saturday or sunday?",))))

        self.assertEqual([reply["text"] for reply in turn["replies"]], ["saturday", "sunday"])

    def test_with_nothing_near_he_says_he_cannot_find_it(self):
        self.finds()

        turn = turn_of(self.say(HIS_WORDS, calls(tool_call("log", title=BECOMES_HER)), lines=("cant find death weekend. who's in it?",)))

        self.assertEqual((turn["state"], turn["view"]), (Turn.ANSWERED, None))
        self.assertIn("you can't find anything called that", self.script.notes[0])

    def test_one_option_of_a_question_is_joined_by_the_nearest(self):
        self.finds(death_weekend=[self.HER, self.LONG])

        turn = turn_of(self.say("log death weekend", calls(tool_call("ask", question="Which?", options=[{"title": LONG_WEEKEND}]))))

        self.assertEqual({choice["media"]["title"] for choice in turn["view"]["choices"]}, {"Death Becomes Her", "Long Weekend"})

    def test_a_word_of_the_name_they_typed_is_not_held_as_a_title(self):
        self.finds(death_weekend=[found("Weekend", "79120", 2011)])

        turn = turn_of(self.say("log death weekend", calls(tool_call("answer", hold="nothing", facts="can't find it"))))

        self.assertIsNone(turn["view"])

from unittest.mock import patch

from django.test import SimpleTestCase

from ai.guide import verbs
from ai.models import Turn
from ai.tests.guide_support import calls, last_result, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from ai.tests.test_guide_sets import found
from app.models import Game, Item, MediaTypes, Sources, Status

SEEN = ("movie", "tv", "anime")
READ = ("book", "manga", "comic")
STRANDING, BECOMES_HER, PROOF = "igdb/game/19560", "tmdb/movie/9374", "tmdb/movie/1991"


class WatchedTests(GuideTestCase):
    """Nobody watches a game: their verb holds every step to the kinds it fits."""

    prefetching = True

    def setUp(self):
        super().setUp()
        self.movie("9374", "Death Becomes Her", year=1992)
        self.movie("1991", "Death Proof", year=2007)
        game = Item.objects.create(
            source=Sources.IGDB.value,
            media_type=MediaTypes.GAME.value,
            media_id="19560",
            title="Death Stranding",
            image="https://example.com/poster.jpg",
        )
        Game.objects.create(user=self.user, item=game, status=Status.IN_PROGRESS.value)
        rows = {
            "results": [found("Death Becomes Her", "9374", 1992), found("Death Proof", "1991", 2007)],
            "completed_media_types": ["movie", "tv", "anime"],
            "unavailable_media_types": [],
            "pending_media_types": [],
        }
        self.searched = self.enterContext(patch("ai.guide.toolset.first_list", return_value=rows))
        self.enterContext(patch("ai.guide.toolset.media_service.with_made_by", side_effect=lambda rows, **_: rows))

    def test_what_they_watched_is_never_the_game_they_are_playing(self):
        options = [{"title": key} for key in (STRANDING, BECOMES_HER, PROOF)]
        turn = turn_of(
            self.say(
                "watched death last weekend",
                calls(tool_call("log", title=STRANDING)),
                calls(tool_call("search", query="death stranding", type="game")),
                calls(tool_call("answer", hold="title", title=STRANDING, facts="they're playing it")),
                calls(tool_call("ask", question="Which one?", options=options)),
            ),
        )

        self.assertEqual({frozenset(call.args[2]) for call in self.searched.call_args_list}, {frozenset(SEEN)})
        found_, refused, again, held = [last_result(sent) for sent in self.script.rounds]
        for search in (found_, again):
            self.assertIn('They said "watched", so only movie, tv or anime was searched.', search["only"])
        for result in (refused, held):
            self.assertIn('They said "watched", so it is a movie, tv or anime, and Death Stranding is a game.', result["error"])
        self.assertEqual(turn["state"], Turn.ANSWERED)
        self.assertEqual([choice["media"]["title"] for choice in turn["view"]["choices"]], ["Death Becomes Her", "Death Proof"])

    def test_a_kind_they_picked_says_more_than_their_verb(self):
        turn = turn_of(self.say("watched death stranding today", calls(tool_call("log", title=STRANDING)), media_type="game"))

        self.assertEqual(turn["state"], Turn.WAITING)


class VerbTests(SimpleTestCase):
    """A verb says which kinds a title can be, for the title it is about."""

    def test_the_title_right_after_a_verb_is_of_a_kind_it_fits(self):
        for said, name, kinds in (
            ("watched death last weekend", "Death Stranding", SEEN),
            ("just saw the first two episodes of lost, so good", "Lost", SEEN),
            ("started watching the show severance", "Severance", SEEN),
            ("watched heat and sinners last weekend", "Sinners", SEEN),
            ("im reading one piece", "One Piece", READ),
            ("read 40 pages of dune", "Dune", READ),
            ("been playing a lot of hades lately", "Hades", ("game",)),
            ("heard brat today", "BRAT", ("music",)),
            ("listened to project hail mary", "Project Hail Mary", ("book", "music")),
            ("watched and read dune", "Dune", (*SEEN, *READ)),
            ("played the last of us, now watching it", "The Last of Us", (*SEEN, "game")),
            ("read the dune books", "Dune", READ),
            ("read dune. the film was better", "Dune", (*READ, "movie")),
        ):
            with self.subTest(said=said):
                self.assertEqual(set(verbs.limit(said, name).kinds), set(kinds))

    def test_a_verb_about_something_else_says_nothing_of_a_title(self):
        for said, name in (
            ("log dune 4.5", "Dune"),
            ("watched heat, add hades to my planning", "Hades"),
            ("watched heat and finished hades", "Hades"),
            ("watched a video about elden ring", "Elden Ring"),
            ("saw the trailer for gta 6", "Grand Theft Auto VI: GTA 6"),
            ("heard good things about severance", "Severance"),
            ("heard severance is great", "Severance"),
            ("heard dune part 3 comes out soon", "Dune: Part Three"),
            ("saw silksong on sale, put it on my planning", "Hollow Knight: Silksong"),
            ("saw the play hamilton", "Hamilton"),
            ("mark dune as read", "Dune"),
            ("watched it last night", "Hades"),
            ("watched the new one last night", "The New World"),
        ):
            with self.subTest(said=said):
                self.assertIsNone(verbs.limit(said, name))

    def test_a_suggestion_is_of_the_kind_their_words_name(self):
        for said, kinds, held in (
            ("a short book for the plane", READ, ["book"]),
            ("a movie or a show with my mom", SEEN, ["movie", "tv"]),
            ("something to read on the plane", READ, list(READ)),
            ("just finished a book, what should i watch", SEEN, list(SEEN)),
        ):
            with self.subTest(said=said):
                self.assertEqual(verbs.kinds_said(said, kinds), held)

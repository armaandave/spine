from datetime import date

from django.core.cache import cache
from django.test import SimpleTestCase, TestCase

from ai import model_api
from ai.guide import fame, presets, proposals, voice
from ai.tools import title_id
from api.services import media as media_service

TODAY = date(2026, 12, 3)


def row(title, kind, media_id, year, *, source="tmdb", state=None):
    """Return a search row as the app's search sends it."""
    return {
        "title": title,
        "year": year,
        "ref": {"source": source, "media_type": kind, "media_id": media_id},
        "user_state": state or {},
    }


def votes_of(*found):
    """Return the providers' rating counts by (source, kind, id) from pairs."""
    return {(r["ref"]["source"], r["ref"]["media_type"], r["ref"]["media_id"]): count for r, count in found}


def clear_ones(query, found, *, complete=True, originals=None):
    """Return the ids the code calls clear for a search of (row, rating count) pairs."""
    rows = [pair[0] for pair in found]
    signals = fame.assess(query, rows, votes_of(*found), complete=complete, originals=originals)
    return {key for key, signal in signals.items() if signal.clear}


class DominantMatchTests(SimpleTestCase):
    """A name with a winner is proposed, and a name with two famous owners is asked."""

    def test_the_only_title_of_that_name_is_the_one(self):
        arrival = row("Arrival", "movie", "329865", 2016)
        sequel = row("Arrival 2", "movie", "9", 2030)

        self.assertEqual(clear_ones("arrival", [(arrival, 18000), (sequel, 50)]), {"tmdb/movie/329865"})

    def test_a_title_ten_times_as_well_known_as_its_namesakes_is_the_one(self):
        whiplash = row("Whiplash", "movie", "244786", 2014)
        old = row("Whiplash", "movie", "11", 1974)
        other = row("Whiplash", "movie", "12", 2013)

        found = [(whiplash, 15000), (old, 7), (other, 40)]

        self.assertEqual(clear_ones("whiplash", found), {"tmdb/movie/244786"})

    def test_a_name_with_two_famous_owners_is_asked(self):
        dune_2021 = row("Dune", "movie", "438631", 2021)
        dune_1984 = row("Dune", "movie", "841", 1984)
        book = row("Dune", "book", "dune", 1965, source="hardcover")

        self.assertEqual(clear_ones("dune", [(dune_2021, 12000), (dune_1984, 2900), (book, 9000)]), set())

    def test_remakes_and_namesakes_nobody_can_rank_are_asked(self):
        for query, found in {
            "little women": [(row("Little Women", "movie", "1", 2019), 7000), (row("Little Women", "movie", "2", 1994), 1500)],
            "the office": [(row("The Office", "tv", "2316", 2005), 3500), (row("The Office", "tv", "2996", 2001), 700)],
            "suspiria": [(row("Suspiria", "movie", "1", 1977), 3000), (row("Suspiria", "movie", "2", 2018), 3500)],
        }.items():
            with self.subTest(query):
                self.assertEqual(clear_ones(query, found), set())

    def test_a_title_that_is_not_well_known_is_not_called_the_one(self):
        small = row("Heat", "movie", "1", 1995)
        smaller = row("Heat", "movie", "2", 2010)

        self.assertEqual(clear_ones("heat", [(small, 40), (smaller, 2)]), set())

    def test_a_namesake_they_already_track_means_asking(self):
        whiplash = row("Whiplash", "movie", "244786", 2014)
        mine = row("Whiplash", "movie", "11", 1974, state={"status": "Planning"})

        self.assertEqual(clear_ones("whiplash", [(whiplash, 15000), (mine, 7)]), set())

    def test_a_kind_that_has_not_answered_leaves_the_question_open(self):
        whiplash = row("Whiplash", "movie", "244786", 2014)

        self.assertEqual(clear_ones("whiplash", [(whiplash, 15000)], complete=False), set())

    def test_the_one_they_have_that_is_by_far_the_best_known_is_the_one(self):
        heat = row("Heat", "movie", "949", 1995, state={"status": "Completed", "is_tracked": True})
        manga = row("Heat", "manga", "77", 2008, source="mal")
        short = row("The Heat", "movie", "5", 2013)
        found = [(heat, 8000), (manga, 60), (short, 900)]

        self.assertEqual(clear_ones("heat", found), {"tmdb/movie/949"})
        self.assertEqual(clear_ones("heat", found, complete=False), {"tmdb/movie/949"})

    def test_one_they_have_that_is_not_by_far_the_best_known_stays_a_question(self):
        dune_2021 = row("Dune", "movie", "438631", 2021, state={"status": "Completed"})
        book = row("Dune", "book", "dune", 1965, source="hardcover")

        self.assertEqual(clear_ones("dune", [(dune_2021, 12000), (book, 9000)]), set())
        self.assertEqual(clear_ones("dune", [(dune_2021, 12000), (book, 9000)], complete=False), set())

    def test_a_title_they_have_alone_of_its_name_is_the_one_though_a_kind_is_missing(self):
        mine = row("Heat", "movie", "949", 1995, state={"status": "Planning"})

        self.assertEqual(clear_ones("heat", [(mine, 8000)], complete=False), {"tmdb/movie/949"})

    def test_a_name_that_is_not_what_they_typed_is_never_the_one(self):
        part_two = row("Dune: Part Two", "movie", "693134", 2024)

        self.assertEqual(clear_ones("dune", [(part_two, 9000)]), set())

    def test_a_title_made_under_that_name_is_the_one_unless_a_better_known_one_has_it(self):
        lake = row("The House by the Lake", "movie", "40343", 1976)
        shown_so = row("Death Weekend", "movie", "7", 2014)
        originals = {"tmdb/movie/40343": "Death Weekend"}

        self.assertEqual(clear_ones("death weekend", [(lake, 48)], originals=originals), {"tmdb/movie/40343"})
        self.assertEqual(clear_ones("death weekend", [(lake, 48), (shown_so, 60)], originals=originals), {"tmdb/movie/7"})
        self.assertEqual(clear_ones("death weekend", [(lake, 48), (shown_so, 40)], originals=originals), set())

    def test_the_same_name_counts_but_only_for_what_they_typed(self):
        dune_2021 = row("Dune", "movie", "438631", 2021)
        dune_1984 = row("Dune", "movie", "841", 1984)
        part_two = row("Dune: Part Two", "movie", "693134", 2024)
        found = [dune_2021, dune_1984, part_two]

        signals = fame.assess("dune", found, {}, complete=True)

        self.assertEqual(signals["tmdb/movie/438631"].same, 2)
        self.assertEqual(signals["tmdb/movie/693134"].same, 1)


class ChoiceOrderTests(SimpleTestCase):
    """A question lists the likeliest first, and leaves out what nobody has heard of."""

    def setUp(self):
        self.rows = {}
        self.signals = {}

    def option(self, title, year, *, fame_of, standing=3, tracked=False, **extra):
        """Add a title to the search and return it as an option names it."""
        found = row("Dune", "movie", title, year, **extra)
        key = title_id(found["ref"])
        self.rows[key] = found
        self.signals[key] = fame.Signal(fame=fame_of, same=5, tracked=tracked, standing=standing)
        return {"title": key}

    def arranged(self, options, text="log dune"):
        """Return the ids of the options as a question would list them."""
        return [option["title"] for option in fame.arrange(options, self.rows, self.signals, text)]

    def test_in_the_middle_of_it_then_planned_then_logged_then_the_better_known(self):
        known = self.option("known", 2021, fame_of=20)
        logged = self.option("logged", 1984, fame_of=5, standing=2, tracked=True)
        planned = self.option("planned", 2000, fame_of=1, standing=1, tracked=True)
        reading = self.option("reading", 1965, fame_of=1, standing=0, tracked=True)

        self.assertEqual(
            self.arranged([known, logged, planned, reading]),
            ["tmdb/movie/reading", "tmdb/movie/planned", "tmdb/movie/logged", "tmdb/movie/known"],
        )

    def test_an_obscure_title_is_left_out_unless_their_words_point_at_it(self):
        big = self.option("big", 2021, fame_of=20)
        medium = self.option("medium", 1984, fame_of=4)
        tiny = self.option("tiny", 1989, fame_of=0.01)

        self.assertEqual(self.arranged([big, medium, tiny]), ["tmdb/movie/big", "tmdb/movie/medium"])
        self.assertEqual(
            self.arranged([big, medium, tiny], "log the 1989 dune"),
            ["tmdb/movie/big", "tmdb/movie/medium", "tmdb/movie/tiny"],
        )
        self.assertEqual(
            self.arranged([big, medium, tiny], "no a different one"),
            ["tmdb/movie/big", "tmdb/movie/medium", "tmdb/movie/tiny"],
        )

    def test_two_choices_always_remain(self):
        big = self.option("big", 2021, fame_of=20)
        tiny = self.option("tiny", 1989, fame_of=0.01)
        tinier = self.option("tinier", 1990, fame_of=0.0)

        self.assertEqual(self.arranged([tinier, big, tiny]), ["tmdb/movie/big", "tmdb/movie/tiny"])

    def test_four_choices_at_most_unless_more_are_known_then_six(self):
        few = [self.option(f"f{number}", 2000 + number, fame_of=1 + number) for number in range(5)]
        many = [self.option(f"m{number}", 2000 + number, fame_of=3 + number) for number in range(8)]

        self.assertEqual(len(self.arranged(few[:4])), 4)
        self.assertEqual(len(self.arranged(many)), 6)
        unknown = [self.option("t", 1999, fame_of=0.01), self.option("u", 1998, fame_of=0.0)]
        self.assertEqual(len(self.arranged([*few[:3], *unknown])), 3)

    def test_an_option_the_search_did_not_find_stays_where_it_was_put(self):
        known = self.option("known", 2021, fame_of=20)
        stranger = {"title": "tmdb/movie/never-searched"}

        self.assertEqual(self.arranged([stranger, known]), ["tmdb/movie/known", "tmdb/movie/never-searched"])

    def test_their_words_point_at_a_title_by_its_year_or_its_maker(self):
        film = {"year": 1984, "made_by": [{"name": "David Lynch"}]}

        self.assertTrue(fame.points_at(film, "log the 1984 one"))
        self.assertTrue(fame.points_at(film, "the david lynch one"))
        self.assertFalse(fame.points_at(film, "log dune"))
        self.assertFalse(fame.points_at({"release_date": "2021-10-22"}, "the 1984 one"))
        self.assertTrue(fame.points_at({"release_date": "2021-10-22"}, "the 2021 one"))


class CandidatesTests(TestCase):
    """What a provider says of a title is read back from the search it just ran."""

    def setUp(self):
        self.addCleanup(cache.clear)

    @staticmethod
    def found(query, *results):
        """Cache these films as what a search's provider sent."""
        key = media_service._search_cache_key(
            media_type="movie",
            source=media_service.default_source_for("movie"),
            query=query,
            page=1,
            preserve_ranking_fields=True,
        )
        cache.set(key, {"results": [{"source": "tmdb", "media_type": "movie", **result} for result in results]})

    def test_votes_come_from_the_cached_candidates_of_each_kind(self):
        self.found("whiplash", {"media_id": 244786, "vote_count": 15000, "popularity": 40}, {"media_id": 11, "title": "Whiplash"})

        votes = media_service.candidate_votes(media_types=["movie", "game"], query="whiplash")

        self.assertEqual(votes, {("tmdb", "movie", "244786"): 15000, ("tmdb", "movie", "11"): None})

    def test_an_original_name_is_told_when_the_app_shows_another(self):
        self.found(
            "death weekend",
            {"media_id": 40343, "title": "The House by the Lake", "original_title": "Death Weekend"},
            {"media_id": 11, "title": "Whiplash", "original_title": "Whiplash"},
            {"media_id": 12, "title": "Heat", "original_title": None},
        )

        originals = media_service.candidate_originals(media_types=["movie", "game"], query="death weekend")

        self.assertEqual(originals, {("tmdb", "movie", "40343"): "Death Weekend"})


class AnotherOneTests(SimpleTestCase):
    """A title picked for them can be swapped, and the card says so."""

    @staticmethod
    def logged():
        """Return what a dry-run log of a title did."""
        return proposals.Outcome({"tool": "log", "args": {"title": "tmdb/movie/244786", "date": "2026-12-03"}}, {}, failed=False)

    def test_a_chosen_title_offers_a_different_one_first(self):
        replies = presets.waiting_replies([self.logged()], "log whiplash", TODAY, others=3)

        self.assertEqual(replies, [presets.DIFFERENT_ONE, presets.NEVER_MIND])

    def test_a_title_with_no_namesakes_offers_none(self):
        replies = presets.waiting_replies([self.logged()], "log whiplash", TODAY, others=0)

        self.assertEqual(replies, [presets.NEVER_MIND])


class LineCheckTests(SimpleTestCase):
    """What the voice writes is cleaned, and a number it was never given is caught."""

    def test_a_glitch_before_the_first_word_and_a_stray_tag_are_cut(self):
        self.assertEqual(voice.clean("œyeah that ending"), "yeah that ending")
        self.assertEqual(voice.clean("yeah fair</reply>"), "yeah fair")
        self.assertEqual(voice.clean("<reply>yeah fair</reply>"), "yeah fair")
        self.assertEqual(voice.clean("\u200bfair"), "fair")

    def test_a_label_before_the_first_word_is_cut(self):
        self.assertEqual(voice.clean("reply: ripley going back for newt"), "ripley going back for newt")
        self.assertEqual(voice.clean("Reply which season? episode 9 hits"), "which season? episode 9 hits")
        self.assertEqual(voice.clean("replying late, sorry"), "replying late, sorry")

    def test_the_start_of_a_streamed_line_is_held_until_it_is_clear(self):
        def shown(*pieces):
            gate = voice.Gate(lambda _line: "")
            return "".join(gate.feed(piece) for piece in pieces) + gate.finish()

        self.assertEqual(shown("rep", "ly", ":", " ripley", " going back"), "ripley going back")
        self.assertEqual(shown("<", "reply", ">", "which", " season?"), "which season?")
        self.assertEqual(shown("which", " season", "?"), "which season?")
        self.assertEqual(shown("today", "?"), "today?")
        self.assertEqual(shown("\u0153yeah", " fair that"), "yeah fair that")

    def test_the_odd_marks_before_a_reaction_are_cut(self):
        reply = model_api.Reply(model="voice", text="\u03b2\u0153\u201c \u201cWuthering Heights\u201d already? season 1 is almost over")

        line = voice.reaction(reply, "log it", ("saved.",), ("\u201cWuthering Heights\u201d",))

        self.assertEqual(line, "\u201cwuthering heights\u201d already? season 1 is almost over")

    def test_numbers_are_read_as_digits_and_as_words(self):
        self.assertEqual(voice.numbers_in("150 films, and 41 of them since october"), {"150", "41"})
        self.assertEqual(voice.numbers_in("sixteen deep, three by one director"), {"16", "3", "1"})
        self.assertEqual(voice.numbers_in("a 4.5 for it"), {"4.5"})

    def test_a_day_the_notes_gave_with_a_zero_is_the_same_number(self):
        note = "the next episode airs 2026-12-09."

        self.assertEqual(voice.invented_numbers("december 9th, so a long wait", note), [])
        self.assertEqual(voice.invented_numbers("december 10th, so a long wait", note), ["10"])
        self.assertEqual(voice.invented_numbers("a 0.5 for it", "they gave it 0.5"), [])

    def test_a_voice_that_stopped_mid_word_leaves_no_line_of_the_last_piece(self):
        gate = voice.Gate(lambda _line: "")
        gate.feed("december 9th, so a long wait. you")
        gate.finish(cut=True)

        self.assertEqual(gate.written(), "december 9th, so a long wait.")

        whole = voice.Gate(lambda _line: "")
        whole.feed("a line with no stop")
        whole.finish(cut=False)

        self.assertEqual(whole.written(), "a line with no stop")

    def test_a_last_cut_back_line_never_half_names_a_title_on_screen(self):
        names = ["Dune: Part Two", "Sinners"]

        self.assertEqual(voice.settle("dune part two and sinners, you keep coming back to them", "my favourite films", (), names), "")
        self.assertEqual(voice.settle("dune: part two and sinners, you keep coming back to them", "my favourite films", (), names), "dune: part two and sinners, you keep coming back to them")

    def test_a_number_the_notes_never_gave_is_invented(self):
        note = "saved. they gave heat 4.5 stars. it's their 3rd log of it."

        self.assertEqual(voice.invented_numbers("you gave heat 4.5, nice", note), [])
        self.assertEqual(voice.invented_numbers("heat runs 170 minutes", note), ["170"])
        self.assertEqual(voice.invented_numbers("one of the best, two scenes", note), [])
        self.assertEqual(voice.invented_numbers("you said 170 earlier", note, "log heat 170"), [])

    def test_an_invented_number_is_named_the_way_the_line_wrote_it(self):
        line = "six months tied at 16, then 170 came after six"

        self.assertEqual(voice.written_as(line, ["6", "170"]), ["six", "170"])
        self.assertEqual(voice.written_as(line, ["16"]), ["16"])
        self.assertEqual(voice.written_as("nothing here", ["6"]), [])

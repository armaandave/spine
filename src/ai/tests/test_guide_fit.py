import re
from datetime import date

from django.contrib.auth import get_user_model
from django.test import SimpleTestCase, TestCase

from ai.guide import (
    engine,
    failures,
    notes,
    opening,
    prefetch,
    presets,
    proposals,
    replies,
    toolset,
    voice,
)
from ai.guide.counts import Counted
from app.models import Item, MediaTypes, Sources

KINDS = ("movie", "tv", "anime", "book", "manga", "comic", "game", "music")
STATUSES = (None, "Planning", "In progress", "Completed", "Paused", "Dropped")
TITLES = ("Heat", "Severance", "Everything Everywhere All at Once", "The Last of Us Part II", "The Bear", "Dune: Part Two")


def assert_row(test, texts):
    """Check that these replies fit three in a row on a 375 pt phone."""
    test.assertLessEqual(len(texts), replies.MAX_REPLIES, texts)
    test.assertLessEqual(sum(len(text) for text in texts), replies.MAX_TOTAL, texts)
    for text in texts:
        test.assertLessEqual(len(text), replies.MAX_LENGTH, text)


class ReplyFitTests(SimpleTestCase):
    """Three replies sit in one row, so each is short and the three together are too."""

    def test_a_reply_that_is_too_long_is_dropped_not_squeezed(self):
        self.assertEqual(replies.clean(["what should i watch tonight", "pick me something", "pick for me"]), ["pick for me"])

    def test_three_replies_together_fit_in_thirty_four_characters_or_two_are_sent(self):
        self.assertEqual(
            replies.fit_texts(["something short", "something chill", "something light"]),
            ["something short", "something chill"],
        )
        self.assertEqual(
            replies.fit_texts(["something short", "something chill", "hidden gem"]),
            ["something short", "something chill"],
        )
        self.assertEqual(
            replies.fit_texts(["something short", "make me laugh", "co-op"]),
            ["something short", "make me laugh", "co-op"],
        )
        # The overflows the app showed: neither row fits three any more.
        self.assertEqual(replies.fit_texts(["one more episode", "pick for me", "films this year"]), ["one more episode", "pick for me"])
        self.assertEqual(replies.fit_texts(["shorter ones", "funnier ones", "more like the bear"]), ["shorter ones", "funnier ones"])

    def test_a_long_title_is_said_the_way_a_person_would_or_left_out(self):
        said = {
            title: replies.more_like({"title": title})
            for title in ("Heat", "Arrival", "Severance", "The Bear", "The Last of Us", "Dune: Part Two", "Everything Everywhere All at Once")
        }

        self.assertEqual(
            said,
            {
                "Heat": "more like heat",
                "Arrival": "like arrival",
                "Severance": "like severance",
                "The Bear": "like the bear",
                "The Last of Us": "more like it",
                "Dune: Part Two": "more like dune",
                "Everything Everywhere All at Once": "more like it",
            },
        )

    def test_a_pick_is_never_dropped_and_its_label_is_cut_to_one_chip(self):
        chips = [
            {"text": "season 1 episode 12 finale part one", "pick": 0},
            {"text": "s2 e1", "pick": 1},
            {"text": "log it again"},
        ]

        fitted = replies.fit(chips)

        self.assertEqual([chip["text"] for chip in fitted], ["season 1 episode", "s2 e1", "log it again"])
        assert_row(self, [chip["text"] for chip in fitted])
        self.assertEqual([chip.get("pick") for chip in fitted], [0, 1, None])

    def test_picks_too_wide_together_are_shortened_together_to_fit_the_row(self):
        names = ["Anime and manga to start with", "Best of 2025", "Books that rewired me"]

        texts = [chip["text"] for chip in replies.fit([{"text": name, "pick": number} for number, name in enumerate(names)])]

        self.assertEqual(texts, ["Anime", "Best of 2025", "Books that"])
        assert_row(self, texts)

    def test_a_name_cut_to_a_chip_never_ends_on_a_word_that_needs_the_next(self):
        names = ["Games of a lifetime", "Anime and manga to start with", "Books that rewired me", "Comfort shows"]

        self.assertEqual([replies.tighten(name) for name in names], ["Games", "Anime and manga", "Books that", "Comfort shows"])

    def test_a_never_mind_stays_when_the_others_give_way(self):
        chips = [{"text": "a reply that is far too long"}, {"text": "yesterday"}, {"text": "never mind", "drop": True}]

        self.assertEqual([chip["text"] for chip in replies.fit(chips)], ["yesterday", "never mind"])

    def test_the_opening_gives_way_to_a_long_show_name_and_keeps_a_short_one(self):
        slots = [["pick for me", "pick one"], ["films this year", "whats planned", "my planning"]]

        long_show = replies.choose([["one more severance", "one more episode", "next episode"], *slots])
        short_show = replies.choose([["one more ozark"], *slots])

        self.assertEqual(long_show, ["next episode", "pick for me", "my planning"])
        self.assertEqual(short_show, ["one more ozark", "pick one", "my planning"])
        for texts in (long_show, short_show):
            assert_row(self, texts)

    def test_every_steering_bucket_fits_in_a_row(self):
        for hour in range(24):
            for kind in (*KINDS, None):
                with self.subTest(hour=hour, kind=kind):
                    assert_row(self, [chip["text"] for chip in replies.bucket(kind, hour)])

    def test_every_answer_reply_fits_in_a_row(self):
        for kind in KINDS:
            for status in STATUSES:
                for title in TITLES:
                    media = {"title": title, "ref": {"media_type": kind}, "user_state": {"status": status} if status else {}}
                    held = {"media": media}
                    views = [
                        {"kind": "title", "title": held},
                        {"kind": "titles", "dense": False, "titles": [held]},
                        {"kind": "titles", "dense": True, "titles": [held]},
                        {"kind": "suggest", "suggestions": [{"media": media, "why": "x"}]},
                    ]
                    for view in views:
                        with self.subTest(kind=kind, status=status, title=title, view=view["kind"]):
                            assert_row(self, [chip["text"] for chip in replies.fallback(view)])

    def test_every_reply_after_a_save_fits_in_a_row(self):
        for kind in KINDS:
            for status in STATUSES:
                for title in TITLES:
                    media = {"title": title, "ref": {"media_type": kind}, "user_state": {"status": status} if status else {}}
                    for tool in ("log", "edit_log", "rate", "update_progress", "set_status", "create_list"):
                        outcome = proposals.Outcome(
                            {"tool": tool, "args": {"status": status or "completed", "stars": 4}},
                            {},
                            failed=False,
                        )
                        with self.subTest(kind=kind, tool=tool, title=title):
                            assert_row(self, [chip["text"] for chip in presets.saved_replies([outcome], media)])

    def test_every_reply_after_a_count_fits_in_a_row(self):
        for kind in KINDS:
            held = {"media": {"ref": {"media_type": kind}}}
            for counted in (None, Counted(months=1), Counted(months=11), Counted(months=40, by_year={"2025": 4, "2026": 6})):
                with self.subTest(kind=kind, counted=counted):
                    assert_row(self, [chip["text"] for chip in replies.fallback({"kind": "titles", "dense": True, "titles": [held]}, counted)])

    def test_the_words_that_stand_for_what_next_fit_one_chip(self):
        for texts in (replies.WHAT_NEXT.values(), replies.OTHER_COUNTED.values()):
            for text in texts:
                self.assertLessEqual(len(text), replies.MAX_LENGTH, text)

    def test_waiting_replies_fit_with_every_extra_offered(self):
        log = proposals.Outcome({"tool": "log", "args": {"title": "x", "date": "2026-12-05"}, "assumed": ["date"]}, {}, failed=False)

        texts = [chip["text"] for chip in presets.waiting_replies([log], "log it for the weekend", date(2026, 12, 7), others=2)]

        assert_row(self, texts)
        self.assertEqual(texts[-1], "never mind")


class OpeningRepliesTests(TestCase):
    """The opening's replies are about what they're in, and fit in a row."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="opening-user", password="strong-password-123", ai_enabled=True)
        self.number = 0

    def show(self, title):
        """Make a show they might be in the middle of."""
        self.number += 1
        return Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.TV.value,
            media_id=str(self.number),
            title=title,
            image="https://example.com/poster.jpg",
        )

    def texts(self, items):
        """Return the texts of the opening's replies."""
        return [chip["text"] for chip in opening.replies_for(self.user, items, hour=21, today=date(2026, 12, 3))]

    def test_a_show_they_are_in_is_one_more_of_it_when_the_name_fits(self):
        found = self.texts([self.show("Ozark")])

        self.assertEqual(found, ["one more ozark", "pick one", "my planning"])
        assert_row(self, found)

    def test_a_name_with_an_article_is_not_said_and_a_long_one_gives_way(self):
        self.assertEqual(self.texts([self.show("Severance")]), ["next episode", "pick for me", "my planning"])
        self.assertEqual(self.texts([self.show("The Bear")])[0], "next episode")
        self.assertEqual(self.texts([self.show("The Last of Us Part II")])[0], "next episode")

    def test_with_nothing_in_progress_it_asks_for_a_pick_and_what_is_planned(self):
        self.assertEqual(self.texts([]), ["pick for me", "whats planned"])


class FailureWordsTests(SimpleTestCase):
    """Every failure is him texting: lowercase, in his own voice, with a way forward."""

    THIRD_PERSON = re.compile(
        r"\b(the ai|the server|the system|the app|they|their|user|error|invalid|failed|failure|unable|please|request|exception)\b",
    )

    def test_each_failure_is_lowercase_first_person_and_fits_two_lines(self):
        for text in failures.ALL:
            with self.subTest(text):
                self.assertEqual(text, text.lower())
                self.assertIsNone(self.THIRD_PERSON.search(text))
                self.assertLessEqual(voice.lines_in(text), voice.SHORT_LINES)
                # Each says what to do next, except the one that has nothing to do.
                self.assertTrue(text.endswith("?") or text == failures.SETTLED)

    def test_each_failure_is_written_once(self):
        self.assertEqual(len(set(failures.ALL)), len(failures.ALL))

    def test_the_stand_ins_when_his_words_cant_be_written_are_short_and_lowercase(self):
        for text in engine.STAND_INS.values():
            with self.subTest(text):
                self.assertEqual(text, text.lower())
                self.assertLessEqual(len(text), voice.LINE_WIDTH)

    def test_a_grid_that_cant_be_introduced_says_what_it_is_and_how_many(self):
        def grid(total, heading, *, dense=False):
            return {"kind": "titles", "total": total, "heading": heading, "dense": dense}

        self.assertEqual(voice.grid_stand_in(grid(7, "Last week")), "last week, 7 in all")
        self.assertEqual(voice.grid_stand_in(grid(12, None)), "12 titles")
        self.assertEqual(voice.grid_stand_in(grid(30, "Everything you finished in 2026")), "30 in all")
        self.assertEqual(voice.grid_stand_in(grid(150, "Films in 2026", dense=True)), "")
        self.assertEqual(voice.grid_stand_in(grid(1, "Last week")), "")

    def test_the_model_failing_is_lost_thoughts_and_a_server_with_no_model_is_not_set_up(self):
        from ai import model_api  # noqa: PLC0415

        self.assertEqual(failures.for_model(model_api.ModelError(model_api.NO_ANSWER)), failures.LOST)
        self.assertEqual(failures.for_model(model_api.ModelError(model_api.NOT_SET_UP)), failures.NOT_SET_UP)

    def test_notes_about_what_went_wrong_are_in_his_voice_too(self):
        self.assertIn(presets.CANT_SAVE, failures.ALL)
        self.assertIn(proposals.NOTHING_WAITING, failures.ALL)


class LineBoxTests(SimpleTestCase):
    """His line fits the dialogue box: two lines, a third for a take, more for words."""

    def test_a_line_is_measured_the_way_the_box_wraps_it(self):
        self.assertEqual(voice.lines_in("yeah fair"), 1)
        self.assertEqual(voice.lines_in("watch heat yo, its been in your watchlist forever"), 2)
        self.assertEqual(voice.lines_in("a" * 70), 3)
        self.assertEqual(voice.lines_in(f"{'a' * 20} {'b' * 20}"), 2)

    def test_two_lines_for_most_a_third_for_a_take_and_more_for_words(self):
        said = {
            text: voice.lines_allowed(text)
            for text in (
                "log heat 4.5",
                "what should i watch",
                "should i watch dune",
                "is severance worth it",
                "why did i rate dune so low",
                "explain the ending of arrival",
                "tell me about severance",
                "summarize the plot of dune",
            )
        }

        self.assertEqual(
            said,
            {
                "log heat 4.5": 2,
                "what should i watch": 2,
                "should i watch dune": 3,
                "is severance worth it": 3,
                "why did i rate dune so low": 3,
                "explain the ending of arrival": 3,
                "tell me about severance": 9,
                "summarize the plot of dune": 9,
            },
        )

    def test_a_line_that_is_too_long_says_so_and_a_long_answer_wants_short_sentences(self):
        long_line = "it is a slow burn that rewards patience and the last act pays off everything it set up before"
        run_on = f"{'word ' * 25}ends here. short one."

        self.assertIn("too long", voice.too_long(long_line, "log heat"))
        self.assertIn(f"{len(long_line)} characters", voice.too_long(long_line, "log heat"))
        self.assertEqual(voice.too_long("yeah fair that animation is so crazy", "log heat"), "")
        self.assertEqual(voice.too_long(long_line, "what is it about"), "")
        self.assertIn("shorter sentences", voice.too_long(run_on, "what is it about"))

    def test_a_line_too_long_is_cut_to_whole_sentences_that_fit(self):
        line = "i loved the first half. the second half drags a lot. the ending saves it though."

        self.assertEqual(voice.trim_to_fit(line, "log heat"), "i loved the first half. the second half drags a lot.")
        self.assertEqual(voice.trim_to_fit(line, "is it worth it"), line)

    def test_a_sentence_too_long_for_the_box_is_never_cut_down_to_fit(self):
        line = "watch heat yo, its such a classic and its been in your watchlist forever and ever"

        self.assertEqual(voice.trim_to_fit(line, "log heat"), "")

    def test_the_first_whole_sentence_is_the_line_when_the_next_does_not_fit(self):
        line = "i made it to the end. 100 films finished this year, and november was the biggest month of all of them."

        self.assertEqual(voice.trim_to_fit(line, "everything i finished this year"), "i made it to the end.")

    def test_a_line_that_talks_about_his_own_slip_is_dropped_whole_and_nothing_is_cut(self):
        said = "everything i finished this year"
        raw = "i made up parasite's 2 stars, my bad. 100 films finished this year, and november was the biggest month."

        given = ("they finished 100 films this year. november was the biggest month, with 31.",)

        # The sentence about his own slip goes and the whole one after it is the line,
        # never "i made up parasite's 2 stars, my bad. 100".
        self.assertEqual(voice.settle(raw, said, given), "100 films finished this year, and november was the biggest month.")
        # With nothing whole that fits, nothing is left and the stand-in line is said.
        too_long = "i made up parasite's 2 stars, my bad. 100 films finished this year and november was the biggest month of them all."
        self.assertEqual(voice.settle(too_long, said, given), "")
        self.assertEqual(voice.settle("i made up parasite's 2 stars, my bad. november was the biggest, 31.", said, given), "november was the biggest, 31.")
        for slip in ("i made that up, sorry", "i misspoke there", "my earlier line was wrong", "scratch that, it was a 4"):
            with self.subTest(slip=slip):
                self.assertTrue(voice.about_the_task(slip))
        self.assertEqual(voice.about_the_task("oh shoot my bad, its fixed now", "bro thats the wrong movie"), "")

    def test_a_voice_cut_off_leaves_its_unfinished_sentence_unsaid(self):
        gate = voice.Gate(lambda _line: "")
        shown = gate.feed("heat is a classic. the second half dr")

        self.assertEqual(shown + gate.finish(cut=True), "heat is a classic.")
        whole = voice.Gate(lambda _line: "")
        shown = whole.feed("heat is a classic. the second half drags")

        self.assertEqual(shown + whole.finish(), "heat is a classic. the second half drags")

    def test_a_title_half_named_is_found_and_a_whole_one_is_not(self):
        names = ["Dune: Part Two", "The Bear", "Heat"]

        self.assertEqual(voice.misnamed("dune 2 is nuts", names), "Dune: Part Two")
        self.assertEqual(voice.misnamed("dune: part two is nuts", names), "")
        self.assertEqual(voice.misnamed("the bear is so good", names), "")
        self.assertEqual(voice.misnamed("heat is a classic", names), "")

    def test_a_name_too_long_to_say_whole_may_be_said_short(self):
        self.assertEqual(voice.misnamed("i love spider-man", ["Spider-Man: Into the Spider-Verse"]), "")
        self.assertEqual(voice.misnamed("lion king ii is up there", ["The Lion King II: Simba's Pride"]), "")

    def test_a_half_that_is_the_whole_name_of_another_title_on_screen_is_that_title(self):
        names = ["Dune", "Dune: Part Two"]

        self.assertEqual(voice.misnamed("dune is better", names), "")
        self.assertEqual(voice.misnamed("dune is better", ["Dune: Part Two"]), "Dune: Part Two")

    def test_the_notes_give_the_names_on_screen_as_written(self):
        view = {"kind": "suggest", "suggestions": [{"media": {"title": "Dune: Part Two"}}, {"media": {"title": "Heat", "display_title": "Heat"}}]}

        self.assertEqual(notes.names_on(view), ["Dune: Part Two", "Heat"])
        self.assertEqual(notes.names_on({"kind": "list", "list": {"name": "x"}}), [])


class PrefetchPlanTests(SimpleTestCase):
    """Only a whole, plain message has its first step done in code."""

    def planned(self, text):
        """Return what would be done first for a message: (tool, arguments) or None."""
        found = prefetch.plan(text)
        return None if found is None else (found.tool, found.args)

    def test_a_log_a_question_and_a_shelf_move_search_their_title_first(self):
        self.assertEqual(self.planned("log whiplash 4.5"), ("search", {"query": "whiplash"}))
        self.assertEqual(self.planned("log the batman 4"), ("search", {"query": "the batman"}))
        self.assertEqual(self.planned("log arrival yesterday"), ("search", {"query": "arrival"}))
        self.assertEqual(self.planned("log blade runner 2049 4"), ("search", {"query": "blade runner 2049"}))
        self.assertEqual(self.planned("just finished aftersun"), ("search", {"query": "aftersun"}))
        self.assertEqual(self.planned("have i seen cure?"), ("search", {"query": "cure"}))
        self.assertEqual(self.planned("what did i give heat"), ("search", {"query": "heat"}))
        self.assertEqual(self.planned("put hades on pause"), ("search", {"query": "hades"}))
        self.assertEqual(self.planned("drop elden ring"), ("search", {"query": "elden ring"}))
        self.assertEqual(self.planned("add heat to my watchlist"), ("search", {"query": "heat"}))

    def test_a_plain_log_keeps_what_it_asks_for_and_only_a_watched_film_is_one(self):
        self.assertEqual(prefetch.plan("log whiplash 4.5 yesterday").log, {"again": True, "stars": 4.5, "yesterday": True})
        self.assertEqual(prefetch.plan("watched heat a heart").log, {"again": False, "heart": True})
        self.assertEqual(prefetch.plan("log toy story 3").log, {"again": True, "stars": 3.0, "number": "3"})
        self.assertNotIn("number", prefetch.plan("log toy story 3 stars").log)
        self.assertEqual(prefetch.plan("log heat last night").log, {"again": True, "yesterday": True})
        for text in ("rate heat 4", "played elden ring", "have i seen heat", "drop heat"):
            with self.subTest(text):
                self.assertIsNone(prefetch.plan(text).log)

    def test_a_plain_have_i_seen_and_what_did_i_give_are_reads(self):
        self.assertEqual(prefetch.plan("have i seen cure?").read, "seen")
        self.assertEqual(prefetch.plan("what did i give heat").read, "gave")
        self.assertIsNone(prefetch.plan("log heat 4").read)
        self.assertIsNone(prefetch.plan("drop heat").read)

    def test_a_plain_ask_for_something_to_do_is_a_suggestion_in_code(self):
        self.assertEqual(self.planned("what should i watch tonight"), ("suggest", {"to": "watch"}))
        self.assertEqual(self.planned("what should i read"), ("suggest", {"to": "read"}))
        self.assertEqual(self.planned("play something"), ("suggest", {"to": "play"}))
        self.assertEqual(self.planned("im bored"), ("suggest", {}))

    def test_anything_with_more_in_it_is_left_to_the_model(self):
        for text in (
            "log dune and heat",
            "log heat, then arrival",
            "log the show severance",
            "add heat to my best of the 90s list",
            "something scary to watch",
            "hi there",
            "",
            "log " + "a" * 90,
        ):
            with self.subTest(text):
                self.assertIsNone(self.planned(text))


class EpisodeGuessTests(SimpleTestCase):
    """An episode they didn't name is a question; one their words give is not."""

    def refused(self, said, **args):
        """Return whether a change with these arguments is refused for their words."""
        return toolset.refuse_episode_guess(said, args) is not None

    def test_a_show_with_no_episode_in_their_words_is_refused(self):
        self.assertTrue(self.refused("i watched breaking bad last night", season=1, episode=5))
        self.assertTrue(self.refused("watched severance", season=2, episode=3))

    def test_their_words_giving_the_episode_let_it_through(self):
        for said in ("ep 6 andor", "watched the next one", "severance s2e3", "episode five", "the finale", "again"):
            with self.subTest(said):
                self.assertFalse(self.refused(said, season=2, episode=3))

    def test_a_whole_season_or_a_film_is_never_refused(self):
        self.assertFalse(self.refused("watched severance season 2", season=2))
        self.assertFalse(self.refused("watched heat"))

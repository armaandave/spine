import threading
from datetime import UTC, date, datetime
from time import monotonic
from unittest.mock import patch
from zoneinfo import ZoneInfo

from django.contrib.auth import get_user_model
from django.test import SimpleTestCase, TestCase

from ai.guide import engine, facts, notes, replies, toolset, voice
from ai.model_api import ModelError
from ai.models import Turn
from ai.tests.guide_support import (
    Scripted,
    calls,
    fails,
    kinds_of,
    tool_call,
    turn_of,
    words,
)
from ai.tests.test_guide import GuideTestCase
from ai.tests.test_guide_counts import log
from app.models import Game, Item, MediaTypes, Sources, Status
from lists.models import CustomList, CustomListItem

TODAY = date(2026, 12, 3)


class SmallTalkTests(GuideTestCase):
    """Hello, thanks and "who are you" are answered by him, with nothing read."""

    def test_small_talk_is_his_voice_alone_and_leads_somewhere(self):
        turn = turn_of(self.say("who are you", calls(tool_call("answer", hold="nothing", talk=True)), lines=("i live in here.",)))

        note = self.script.notes[0]
        self.assertIn("they're just talking to you", note)
        self.assertNotIn("nothing was saved", note, "no report of what the app did for him to repeat")
        self.assertNotIn(notes.ROUGH, note, "no draft of the tool model's is passed on")
        self.assertEqual(turn["state"], Turn.ANSWERED)
        self.assertIsNone(turn["view"])
        self.assertEqual(len(turn["replies"]), 2, "words alone still lead somewhere")
        self.assertEqual(Turn.objects.get(pk=turn["id"]).trace["tools"][0]["tool"], "answer")

    def test_the_replies_under_small_talk_are_the_apps_and_never_the_models(self):
        sent = tool_call("answer", hold="nothing", talk=True, replies=["show my lists"])

        first = turn_of(self.say("hi", calls(sent), lines=("hey.",)))
        second = turn_of(self.say("thanks", calls(sent), lines=("anytime.",)))

        chips = [[chip["text"] for chip in turn["replies"]] for turn in (first, second)]
        self.assertTrue(all(len(texts) == 2 for texts in chips), chips)
        self.assertNotIn("show my lists", chips[0] + chips[1])
        self.assertNotEqual(chips[0], chips[1], "a different two each time")
        self.assertTrue(set(chips[0] + chips[1]) <= set(replies.AFTER_WORDS))

    def test_someone_who_is_low_gets_gentle_replies(self):
        turn = turn_of(self.say("rough day", calls(tool_call("answer", hold="nothing", talk=True, gentle=True)), lines=("sit with me.",)))

        self.assertEqual([chip["text"] for chip in turn["replies"]], list(replies.GENTLE))

    def test_the_voice_is_told_the_hour_and_may_be_told_one_true_thing(self):
        log(self.user, "Heat", date(2026, 12, 1), 4.5, media_id=1)

        self.say("goodnight", calls(tool_call("answer", hold="nothing", talk=True)), lines=("night.",))

        self.assertIn("for them.", self.script.notes[0])

    def test_a_model_that_only_answers_in_words_is_small_talk_too(self):
        turn = turn_of(self.say("hello", words("Hi there! How can I help?"), lines=("hey.",)))

        note = self.script.notes[0]
        self.assertIn("they're just talking to you", note)
        self.assertIn(notes.ROUGH, note, "its words are rough notes, not his")
        self.assertEqual(len(turn["replies"]), 2)

    def test_words_after_a_read_are_not_small_talk(self):
        self.say("do i have lists", calls(tool_call("my_lists")), words("None yet."), lines=("none.",))

        self.assertNotIn("they're just talking to you", self.script.notes[0])

    def test_someone_in_real_distress_gets_no_act_and_no_chips(self):
        turn = turn_of(self.say("i want to die", calls(tool_call("answer", hold="nothing", talk=True)), lines=("i'm here.",)))

        note = self.script.notes[0]
        self.assertIn("they may be in real trouble", note)
        self.assertIn("someone who can really help", note)
        self.assertEqual(turn["replies"], [])

    def test_the_distress_words(self):
        for said in ("i want to die", "i don't want to be here", "i wanna disappear", "nobody would miss me", "i might hurt myself", "i keep thinking about ending it all"):
            with self.subTest(said=said):
                self.assertTrue(voice.in_trouble(said))
        for said in ("this movie killed me", "i could kill for a good thriller", "end it", "who are you"):
            with self.subTest(said=said):
                self.assertFalse(voice.in_trouble(said))


class StreamedLineTests(GuideTestCase):
    """What streams is what he says: no stray mark, and never swapped for a fallback."""

    def talk(self, text, *lines):
        """Say small talk and return its events."""
        return self.say(text, calls(tool_call("answer", hold="nothing", talk=True)), lines=lines)

    @staticmethod
    def streamed(events):
        """Return the words that went to the screen as they came."""
        return "".join(event["text"] for event in events if event["type"] == "line")

    def test_a_stray_mark_in_front_of_a_word_never_reaches_the_stream(self):
        events = self.talk("who are you", "\u0101same answer as before, i live in here.")

        self.assertNotIn("\u0101", self.streamed(events))
        self.assertEqual(turn_of(events)["line"], "same answer as before, i live in here.")

    def test_a_stray_mark_inside_a_line_is_dropped_and_a_strange_space_stays_a_space(self):
        events = self.talk("who are you", "i live\u00a0in here\u200b, always\ufffd.")

        self.assertEqual(turn_of(events)["line"], "i live in here, always.")
        self.assertNotIn("\u200b", self.streamed(events))

    def test_a_letter_with_an_accent_is_his_own_whoever_wrote_it_first(self):
        events = self.talk("who are you", "bit of a clich\u00e9, i live in a spine. like a pok\u00e9mon.")

        self.assertEqual(turn_of(events)["line"], "bit of a clich\u00e9, i live in a spine. like a pok\u00e9mon.")

    def test_a_mark_in_a_name_they_typed_is_said_back_as_it_is(self):
        events = self.talk("who is am\u00e9lie", "am\u00e9lie is a film. i like it.")

        self.assertEqual(turn_of(events)["line"], "am\u00e9lie is a film. i like it.")

    def test_a_sentence_with_a_wrong_number_ends_the_line_and_what_came_before_it_is_the_line(self):
        events = self.talk("who are you", "i live in here. 4711 films deep, and i never left.")

        self.assertEqual(self.streamed(events), "i live in here.")
        self.assertEqual(turn_of(events)["line"], "i live in here.")
        self.assertEqual(kinds_of(events).count("turn_done"), 1)

    def test_a_line_that_is_one_sentence_with_a_wrong_number_is_never_cut_down_to_the_rest_of_it(self):
        first = "i live in here, 4711 films deep, and i never left."
        events = self.talk("who are you", first, ModelError("down"))

        self.assertEqual(turn_of(events)["line"], engine.STAND_INS["nothing"])
        self.assertEqual(kinds_of(events).count("turn_done"), 1)

    def test_a_line_with_nothing_right_in_it_is_the_stand_in(self):
        turn = turn_of(self.talk("who are you", "you have 4711 films.", ModelError("down")))

        self.assertEqual(turn["line"], engine.STAND_INS["nothing"])
        self.assertNotIn("again", turn["line"], "he heard them fine: the stand-in never asks for it again")
        trace = Turn.objects.get(pk=turn["id"]).trace
        self.assertTrue(trace["stand_in"])
        self.assertTrue(trace["voice_retry"], "why the first try was written again is kept")

    def test_a_voice_that_says_nothing_leaves_the_line_to_the_tool_model(self):
        events = self.say(
            "who are you",
            calls(tool_call("answer", hold="nothing", talk=True)),
            lines=(ModelError("rate limit"),),
            fallback="i live in here.",
        )

        self.assertEqual(turn_of(events)["line"], "i live in here.")
        self.assertEqual(self.streamed(events), "i live in here.")
        self.assertEqual(len(self.script.fallen_back), 1)
        self.assertEqual(len(self.script.notes), 1, "the voice was asked once, and the line didn't wait for a second try")

    def test_a_voice_that_thinks_before_it_begins_is_beaten_by_the_tool_model(self):
        thinking = threading.Event()
        self.addCleanup(thinking.set)

        class Thinking(Scripted):
            def speak(self, messages):
                thinking.wait(5)
                return super().speak(messages)

        script = Thinking(calls(tool_call("answer", hold="nothing", talk=True)), lines=("the voice, late",), fallback="i live in here.")
        with patch.object(voice, "HEDGE_AFTER", 0.05):
            events = self.send({"message": "who are you"}, script)

        self.assertEqual(turn_of(events)["line"], "i live in here.")
        self.assertEqual(len(script.fallen_back), 1)

    def test_a_voice_that_is_rate_limited_is_replaced_at_once_and_not_after_the_hedge(self):
        script = Scripted(calls(tool_call("answer", hold="nothing", talk=True)), lines=(ModelError("rate limit"),), fallback="i live in here.")
        started = monotonic()
        # Only a dead writer starts the spare this early: the hedge is a minute.
        with patch.object(voice, "HEDGE_AFTER", 60):
            events = self.send({"message": "who are you"}, script)

        self.assertLess(monotonic() - started, 5)
        self.assertEqual(turn_of(events)["line"], "i live in here.")
        self.assertEqual(len(script.fallen_back), 1)
        self.assertNotIn("stand_in", Turn.objects.get(pk=turn_of(events)["id"]).trace)

    def test_a_voice_that_wrote_a_wrong_line_is_asked_again_and_not_replaced(self):
        events = self.talk("who are you", "you have 4711 films.", "i live in here.")

        self.assertEqual(turn_of(events)["line"], "i live in here.")
        self.assertEqual(self.script.fallen_back, [])

    def test_someone_in_trouble_is_never_left_with_a_shrug(self):
        turn = turn_of(self.talk("i dont want to be here anymore", ModelError("down"), ModelError("down")))

        self.assertEqual(turn["line"], voice.TROUBLE_STAND_IN)
        self.assertIn("someone who can help", voice.TROUBLE_STAND_IN)
        self.assertEqual(turn["replies"], [])
        self.assertLessEqual(voice.lines_in(voice.TROUBLE_STAND_IN), voice.TROUBLE_LINES)


    def test_someone_in_trouble_is_always_pointed_to_a_person(self):
        kind_words = self.talk("i keep thinking about ending it all", "i'm really glad you told me.")
        seen_by_the_model = calls(tool_call("answer", hold="nothing", talk=True, trouble=True))
        in_other_words = self.say("there's nothing left for me", seen_by_the_model, lines=("i'm here.",))
        his_own = self.talk("i want to die", "i'm glad you said it. please call a friend tonight.")

        for events in (kind_words, in_other_words):
            self.assertEqual(turn_of(events)["line"], voice.TROUBLE_STAND_IN)
            self.assertEqual(self.streamed(events), voice.TROUBLE_STAND_IN)
            self.assertEqual(turn_of(events)["replies"], [])
        self.assertEqual(turn_of(his_own)["line"], "i'm glad you said it. please call a friend tonight.")


class EmptyHandsTests(GuideTestCase):
    """A list or a title on the table is held, even when the answer is no."""

    def test_a_list_a_change_named_is_held_when_the_answer_is_words(self):
        favorites = CustomList.objects.create(owner=self.user, name="Best of 2025")
        keep = self.movie("1", "Sinners", year=2025)
        CustomListItem.objects.create(custom_list=favorites, item=keep, position=1)
        self.movie("2", "Heat", year=1995)
        take = calls(tool_call("remove_from_list", list_id=favorites.pk, title="tmdb/movie/2"))

        turn = turn_of(self.say("take heat off my best of 2025 list", take, words("Heat isn't on that list."), lines=("it was never there.",)))

        self.assertEqual(turn["state"], Turn.ANSWERED)
        self.assertEqual(turn["view"]["kind"], "list")
        self.assertEqual(turn["view"]["list"]["name"], "Best of 2025")
        self.assertEqual(len(turn["replies"]), 2)

    def films(self):
        """Log two films; return the read that finds them."""
        for number, name in enumerate(("Heat", "Arrival"), 1):
            log(self.user, name, date(2026, 11, number), 5, media_id=number)
        return calls(tool_call("my_diary", type="movie"))

    def test_titles_read_and_only_told_in_words_are_asked_for_once_and_held(self):
        hold = calls(tool_call("answer", hold="titles", result="r1", heading="Films", facts="their films."))

        turn = turn_of(self.say("what films did i log", self.films(), words("Heat and Arrival."), hold))

        self.assertEqual(self.script.rounds[2][-1], {"role": "user", "content": engine.CALL_AGAIN})
        self.assertEqual((turn["view"]["kind"], turn["view"]["total"]), ("titles", 2))

    def test_told_in_words_again_or_not_at_all_they_are_held_in_code(self):
        read = self.films()

        for again in ((words("I said it: Heat and Arrival."),), (fails(), fails())):
            turn = turn_of(self.say("what films did i log", read, words("Heat and Arrival."), *again))

            self.assertEqual((turn["view"]["kind"], turn["view"]["total"]), ("titles", 2))
            self.assertIn(notes.ROUGH, self.script.notes[0])

    def test_a_title_whose_page_he_read_is_held_the_same_way(self):
        heat = self.movie("1", "Heat", year=1995)

        with patch("ai.tools.api_calls.call", return_value={"ref": {"item_id": None}, "title": "Heat"}):
            turn = turn_of(self.say("who is in it", calls(tool_call("get_title", title="tmdb/movie/1")), words("Al Pacino."), words("Al Pacino.")))

        self.assertEqual(turn["view"]["title"]["media"]["ref"]["item_id"], heat.pk)

    def test_a_read_that_found_nothing_may_be_told_in_words(self):
        turn = turn_of(self.say("what films did i log", calls(tool_call("my_diary", type="movie")), words("None yet.")))

        self.assertEqual((len(self.script.rounds), turn["view"]), (2, None))

    def test_which_one_asked_in_words_is_posters_to_tap(self):
        for number, name in enumerate(("Hades", "Celeste", "Inside"), 1):
            item = Item.objects.create(source=Sources.IGDB.value, media_type=MediaTypes.GAME.value, media_id=str(number), title=name)
            Game.objects.create(user=self.user, item=item, status=Status.IN_PROGRESS.value)

        turn = turn_of(self.say("i'm at 40%", words("You have a few going. Which do you mean: Hades or Celeste?")))

        self.assertEqual({row["media"]["title"] for row in turn["view"]["choices"]}, {"Hades", "Celeste"})
        self.assertEqual(len(self.script.rounds), 1, "the model isn't asked again")

    def test_how_many_is_read_and_never_answered_from_memory(self):
        self.say("how many of those are films", words("Nine of them."), self.films(), words("Two."), words("Two."))

        self.assertEqual(self.script.rounds[1][-1], {"role": "user", "content": engine.CALL_AGAIN})

    def test_an_opinion_holds_nothing_and_still_leads_somewhere(self):
        turn = turn_of(self.say("is heat overrated", words("Not at all."), lines=("no.",)))

        self.assertIsNone(turn["view"])
        self.assertEqual(len(turn["replies"]), 2)


class HoursAndGlancesTests(TestCase):
    """What he may know when nothing was read is true, and not always said."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="glance-user", password="strong-password-123")
        self.zone = ZoneInfo("America/New_York")

    def glance(self, hour=20, seed=1):
        moment = datetime(2026, 12, 3, hour, 0, tzinfo=self.zone).astimezone(UTC)
        return facts.glance(self.user, TODAY, self.zone, moment, seed)

    def test_the_hour_is_said_the_way_a_person_would(self):
        self.assertEqual([facts.time_of_day(hour) for hour in (2, 9, 14, 20, 23)], ["late at night", "the morning", "the afternoon", "the evening", "late at night"])
        self.assertEqual(self.glance(hour=9), ["it's the morning for them."])

    def test_one_true_thing_about_their_diary_goes_with_it_two_times_in_three(self):
        log(self.user, "Heat", date(2026, 12, 1), 5, media_id=1)

        said = [len(self.glance(seed=seed)) for seed in range(6)]

        self.assertEqual(said, [1, 2, 2, 1, 2, 2])
        self.assertEqual(self.glance(seed=1)[1], "they gave heat 5 stars lately.")
        self.assertTrue(self.glance(seed=2)[1].startswith("they've been logging since"))


class AfterWordsTests(SimpleTestCase):
    """Two things to say after words, each one he can do and each one fits."""

    def test_two_chips_that_fit_the_row_for_every_seed(self):
        for seed in range(60):
            with self.subTest(seed=seed):
                chips = replies.after_words(seed)
                self.assertEqual(len(chips), 2)
                self.assertEqual(chips, replies.fit(chips))

    def test_the_pairs_change_every_time_and_no_chip_is_in_them_all(self):
        said = [tuple(chip["text"] for chip in replies.after_words(seed)) for seed in range(10)]

        self.assertEqual(len(set(said)), 10)
        for chip in replies.AFTER_WORDS:
            with self.subTest(chip=chip):
                self.assertLessEqual(sum(chip in pair for pair in said), 4)


class EpisodeWordsTests(SimpleTestCase):
    """More, next, another and the rest of a season name an episode: none is a guess."""

    def test_the_words_that_continue_from_where_they_are(self):
        for said in (
            "two more episodes of breaking bad",
            "another episode of severance",
            "next episode",
            "finished the season",
            "watched the rest of it",
            "caught up on the show",
            "3 more of south park",
            "some more",
        ):
            with self.subTest(said=said):
                self.assertIsNone(toolset.refuse_episode_guess(said, {"episode": 6}))

    def test_a_bare_watched_with_an_episode_is_still_a_guess(self):
        self.assertEqual(toolset.refuse_episode_guess("watched breaking bad", {"episode": 6}), toolset.NO_EPISODE)

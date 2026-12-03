from datetime import UTC, date, datetime
from zoneinfo import ZoneInfo

from django.contrib.auth import get_user_model
from django.test import SimpleTestCase, TestCase

from ai.guide import facts, notes, replies, toolset, voice
from ai.models import Turn
from ai.tests.guide_support import calls, tool_call, turn_of, words
from ai.tests.test_guide import GuideTestCase
from ai.tests.test_guide_counts import log
from lists.models import CustomList, CustomListItem

TODAY = date(2026, 12, 3)


class SmallTalkTests(GuideTestCase):
    """Hello, thanks and "who are you" are answered by him, with nothing read."""

    def test_small_talk_is_his_voice_alone_and_leads_somewhere(self):
        turn = turn_of(self.say("who are you", calls(tool_call("answer", hold="nothing", talk=True)), lines=("i live in here.",)))

        note = self.script.notes[0]
        self.assertIn("they're just talking to you", note)
        self.assertIn("nothing was saved or changed", note)
        self.assertNotIn(notes.ROUGH, note, "no draft of the tool model's is passed on")
        self.assertEqual(turn["state"], Turn.ANSWERED)
        self.assertIsNone(turn["view"])
        self.assertEqual(len(turn["replies"]), 2, "words alone still lead somewhere")
        self.assertEqual(Turn.objects.get(pk=turn["id"]).trace["tools"][0]["tool"], "answer")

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
        for said in ("i want to die", "i don't want to be here", "i wanna disappear", "nobody would miss me", "i might hurt myself"):
            with self.subTest(said=said):
                self.assertTrue(voice.in_trouble(said))
        for said in ("this movie killed me", "i could kill for a good thriller", "end it", "who are you"):
            with self.subTest(said=said):
                self.assertFalse(voice.in_trouble(said))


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
        for seed in range(12):
            with self.subTest(seed=seed):
                chips = replies.after_words(seed)
                self.assertEqual(len(chips), 2)
                self.assertEqual(chips, replies.fit(chips))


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

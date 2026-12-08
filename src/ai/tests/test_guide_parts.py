import json
import time
from datetime import date, timedelta
from unittest.mock import patch

from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.cache import cache
from django.db import IntegrityError, transaction
from django.test import RequestFactory, TestCase, override_settings

from ai.guide import (
    engine,
    history,
    notes,
    opening,
    presets,
    proposals,
    replies,
    steer,
    toolset,
    voice,
)
from ai.guide.counts import Counted
from ai.guide.scene import Scene, choice_label, choice_labels, progress_of, stars_text
from ai.model_api import ModelError, Reply
from ai.models import Change, Chat, Turn
from app import mixins
from app.models import Item, ItemCredit, MediaTypes, Sources

TODAY = date(2026, 12, 3)


def outcome(tool, *, assumed=False, **args):
    """Return what a call did, as the dry run keeps it."""
    call = {"tool": tool, "args": args, **({"assumed": ["date"]} if assumed else {})}
    return proposals.Outcome(call, {}, failed=False)


class RepliesTests(TestCase):
    """A reply is one to four lowercase words the app can really do."""

    def test_each_option_is_checked(self):
        options = [
            "Thanks!",
            "Log It.",
            "log it again",
            "ok",
            "where to stream",
            "one two three four five",
            "supercalifragilistic",
            "Like heat",
            "More like this",
            "Show my stats",
        ]

        self.assertEqual(replies.clean(options), ["log it", "like heat"])

    def test_at_most_three_are_kept(self):
        self.assertEqual(replies.clean(["one", "two", "three", "four"]), ["one", "two", "three"])

    def test_nothing_fit_to_show_is_an_empty_list(self):
        self.assertEqual([replies.clean(None), replies.clean("log it"), replies.clean([7, ""])], [[], [], []])

    def test_another_kind_of_title_is_never_offered_under_a_chosen_kind(self):
        self.assertEqual(replies.clean(["watch it", "play it", "read it"], media_type="game"), ["play it"])
        self.assertEqual(replies.clean(["watch it", "play it"], media_type=None), ["watch it", "play it"])

    def test_the_bucket_for_a_suggestion_follows_the_hour_and_the_kind(self):
        night = replies.bucket("movie", 22)
        morning = replies.bucket(None, 9)

        self.assertEqual([reply["text"] for reply in night], ["scare me", "short ones", "new stuff"])
        self.assertEqual([reply["text"] for reply in morning], ["something light", "a movie", "a show"])

    def test_the_hour_belongs_to_one_part_of_the_day(self):
        parts = {hour: replies.part_of_day(hour) for hour in (0, 4, 5, 10, 11, 16, 17, 20, 21, 23)}

        self.assertEqual(
            parts,
            {0: "night", 4: "night", 5: "morning", 10: "morning", 11: "day", 16: "day", 17: "evening", 20: "evening", 21: "night", 23: "night"},
        )

    def test_a_title_card_is_followed_by_what_they_would_say_about_that_title(self):
        def texts(view):
            return [reply["text"] for reply in replies.fallback(view)]

        def card(kind, status, title="Heat"):
            media = {"title": title, "ref": {"media_type": kind}, "user_state": {"status": status}}
            return {"kind": "title", "title": {"media": media}}

        new = {"kind": "title", "title": {"media": {"title": "Dune: Part Two", "user_state": None}}}

        self.assertEqual(texts(card("movie", "Completed")), ["log it again", "more like heat"])
        self.assertEqual(texts(new), ["plan it", "log it", "more like dune"])
        self.assertEqual(texts(card("movie", "Planning")), ["log it", "more like heat"])
        self.assertEqual(texts(card("game", "Planning", "Elden Ring")), ["start it", "like elden ring"])
        self.assertEqual(texts(card("tv", "In progress")), ["watched one more", "pause it"])
        self.assertEqual(texts(card("book", "In progress")), ["finished it", "pause it"])
        self.assertEqual(texts(card("tv", "Paused")), ["pick it back up", "drop it"])
        self.assertEqual(texts(card("movie", "Dropped")), ["pick it back up", "more like heat"])
        self.assertEqual(texts(card("movie", "Completed", "Everything Everywhere All at Once"))[1], "more like it")

    def test_a_grid_or_wall_is_followed_by_what_fits_what_it_holds(self):
        def grid(kind, status, *, dense=False):
            held = {"media": {"ref": {"media_type": kind}, "user_state": {"status": status}}}
            return {"kind": "titles", "dense": dense, "titles": [held]}

        def texts(view):
            return [reply["text"] for reply in replies.fallback(view)]

        self.assertEqual(texts(grid("movie", "Planning")), ["pick one for me", "the short ones"])
        self.assertEqual(texts(grid("book", "Planning")), ["pick one for me"])
        self.assertEqual(texts(grid("tv", "In progress")), ["closest to done"])
        self.assertEqual(texts(grid("game", "Dropped")), ["pick one back up"])
        self.assertEqual(texts(grid("movie", "Completed")), ["which did i love", "my favorites"])
        self.assertEqual(texts(grid("movie", "Completed", dense=True)), ["and shows?"])
        self.assertEqual(texts(grid("book", "Completed", dense=True)), ["and films?"])
        mixed = {"kind": "titles", "dense": True, "titles": [grid("movie", "Completed")["titles"][0], grid("tv", "Completed")["titles"][0]]}
        self.assertEqual(texts(mixed), ["just films"])

    def test_a_count_is_followed_by_what_leads_somewhere_from_it(self):
        def wall(kind):
            held = {"media": {"ref": {"media_type": kind}, "user_state": {"status": "Completed"}}}
            return {"kind": "titles", "dense": True, "titles": [held]}

        def texts(kind, counted):
            return [reply["text"] for reply in replies.fallback(wall(kind), counted)]

        this_year = Counted(months=11)
        self.assertEqual(texts("movie", this_year), ["the best ones", "and shows?", "which month"])
        self.assertEqual(texts("tv", this_year), ["the best ones", "and films?", "which month"])
        self.assertEqual(texts("movie", Counted(months=1)), ["the best ones", "and shows?"])
        self.assertEqual(texts("movie", Counted(months=40, by_year={"2025": 4, "2026": 6})), ["the best ones", "and shows?", "which year"])

    def test_no_reply_points_at_nothing_or_at_a_menu(self):
        for text in ("more like this", "like that", "show my stats", "my stats", "stats", "this one", "that one"):
            self.assertEqual(replies.clean([text]), [], text)

    def test_a_reply_is_what_they_say_to_him_never_what_he_asks_them(self):
        for text in ("want to talk", "want me to pick", "do you want one", "would you like that", "shall i pick", "how about a film", "need a pick", "let me know"):
            self.assertEqual(replies.clean([text]), [], text)
        self.assertEqual(replies.clean(["talk to me", "pick for me"]), ["talk to me", "pick for me"])

    def test_suggestions_and_lists_are_followed_in_their_words_too(self):
        def suggestions(*kinds):
            return {"kind": "suggest", "suggestions": [{"media": {"title": "Heat", "ref": {"media_type": kind}}} for kind in kinds]}

        def texts(view):
            return [reply["text"] for reply in replies.fallback(view)]

        self.assertEqual(texts(suggestions("movie", "movie")), ["shorter ones", "more like heat"])
        self.assertEqual(texts(suggestions("movie", "tv")), ["a movie", "a show", "shorter ones"])
        self.assertEqual(texts(suggestions("book")), ["different ones", "more like heat"])
        self.assertEqual(texts({"kind": "list"}), ["add something", "take one off"])
        self.assertEqual([texts({"kind": "posts"}), texts({"kind": "choice"}), texts(None)], [[], [], []])

    def test_nothing_they_would_tap_is_a_menu_item(self):
        for text in ("my lists", "add to a list", "last year", "add titles", "top rated", "something new"):
            self.assertEqual(replies.clean([text]), [], text)

    def test_what_follows_a_save_is_about_the_title_that_was_saved(self):
        heat = {"title": "Heat", "ref": {"media_type": "movie"}}
        severance = {"title": "Severance", "ref": {"media_type": "tv"}}

        def texts(outcomes, media):
            return [reply["text"] for reply in presets.saved_replies(outcomes, media)]

        self.assertEqual(texts([outcome("log", stars=4.5)], heat), ["undo that", "more like heat"])
        self.assertEqual(texts([outcome("log")], heat), ["undo that", "rate it", "more like heat"])
        self.assertEqual(texts([outcome("update_progress", episode=4)], severance), ["undo that", "and the next one"])
        self.assertEqual(texts([outcome("update_progress", pages=250)], {"ref": {"media_type": "book"}}), ["undo that", "finished it"])
        self.assertEqual(texts([outcome("set_status", status="dropped")], severance), ["undo that", "pick for me"])
        self.assertEqual(texts([outcome("create_list", name="Comfort")], None), ["undo that", "add something"])
        self.assertEqual(texts([outcome("log"), outcome("log")], heat), ["undo that"])


FAST_MODEL = "fake/fast"


@override_settings(AI_FAST_MODEL=FAST_MODEL)
class SteerTests(TestCase):
    """Steering replies are at hand at once; a small model improves them in time."""

    def test_only_a_message_that_asks_for_a_suggestion_is_steered(self):
        messages = {
            "what should i watch": "suggest",
            "anything like severance": "similar",
            "something shorter": "tweak",
            "log dune 4.5": "log",
            "im on ep 6 of andor": "progress",
            "put heat on my best of the 90s list": "list",
            "drop the bachelor": "shelf",
            "how many films did i see": "count",
            "what did i watch last week": "my_titles",
            "i hated the notebook": "words",
            "more like heat": "suggest",
            "do you like horror movies": "words",
            "i like the way it ends": "words",
        }

        self.assertEqual({message: steer.kind_of(message) for message in messages}, messages)
        self.assertIsNone(steer.start("log dune 4.5", None, 12))
        self.assertIsNone(steer.start("i hated the notebook", None, 12))

    def test_a_plain_ask_has_its_bucket_due_at_once_and_asks_no_model(self):
        with patch("ai.model_api.stream", side_effect=AssertionError("a plain ask called the model")):
            quick = steer.start("what should i watch tonight", "movie", 22)

        self.assertEqual([reply["text"] for reply in quick.due()], ["scare me", "short ones", "new stuff"])
        self.assertIsNone(quick.due(), "replies are never shown twice")

    @override_settings(AI_FAST_MODEL="")
    def test_with_no_small_model_the_bucket_is_due_at_once_for_every_ask(self):
        quick = steer.start("anything like severance", "tv", 22)

        self.assertIsNotNone(quick.due())

    def test_the_small_models_replies_are_used_when_they_come_in_time(self):
        seen = {}

        def fast(messages, tools, **extra):
            seen.update(extra, messages=messages)
            return Reply(model="fake", text=json.dumps({"kind": "suggest", "options": ["Darker", "funnier", "newer"]}))
            yield

        with patch("ai.model_api.stream", fast):
            quick = steer.start("anything like severance", "tv", 22, "what should i watch / try this")
            quick.future.result(timeout=5)
            due = quick.due()

        self.assertEqual([reply["text"] for reply in due], ["darker", "funnier", "newer"])
        self.assertEqual(seen["model"], FAST_MODEL)
        self.assertEqual(seen["response_format"], {"type": "json_object"})
        self.assertEqual(seen["provider"]["order"], ["groq", "cerebras"])
        self.assertTrue(seen["provider"]["zdr"])
        self.assertFalse(seen["provider"]["allow_fallbacks"])
        self.assertIn("media: tv | time: night | last: what should i watch / try this | message: anything like severance", seen["messages"][1]["content"])

    def test_the_bucket_is_shown_when_the_small_model_is_late(self):
        def slow(messages, tools, **extra):
            time.sleep(0.6)
            return Reply(model="fake", text=json.dumps({"kind": "suggest", "options": ["darker", "funnier"]}))
            yield

        with patch("ai.model_api.stream", slow), patch.object(steer, "DEADLINE", 0.25):
            quick = steer.start("anything like severance", "tv", 22)
            self.assertIsNone(quick.due(), "the bucket is held back while the model has time")
            time.sleep(0.3)
            due = quick.due()
            quick.future.result(timeout=5)

        self.assertEqual([reply["text"] for reply in due], ["scare me", "short ones", "new stuff"])
        self.assertIsNone(quick.due(), "its late replies never swap under a finger")

    def test_unfit_replies_from_the_small_model_fall_back_to_the_bucket(self):
        for body in ('{"kind": "log", "options": ["5 stars", "4 stars"]}', '{"kind": "suggest", "options": ["thanks", "ok"]}', "not json"):

            def fast(messages, tools, *, body=body, **extra):
                return Reply(model="fake", text=body)
                yield

            with patch("ai.model_api.stream", fast):
                quick = steer.start("anything like severance", "tv", 22)
                quick.future.result(timeout=5)
                due = quick.due()
            self.assertEqual([reply["text"] for reply in due], ["scare me", "short ones", "new stuff"], body)

    def test_a_failing_small_model_falls_back_to_the_bucket(self):
        def down(messages, tools, **extra):
            raise ModelError("down")
            yield

        with patch("ai.model_api.stream", down):
            quick = steer.start("anything like severance", "tv", 22)
            quick.future.result(timeout=5)

        self.assertEqual(len(quick.due()), 3)


class PresetsTests(TestCase):
    """His line while a change waits is picked from what the app knows."""

    def test_a_day_is_said_like_a_friend_would(self):
        said = {gap: presets.day_words(TODAY - timedelta(days=gap), TODAY) for gap in (0, 1, 3, 6, 7, 24)}

        self.assertEqual(said, {0: "today", 1: "yesterday", 3: "monday", 6: "friday", 7: "nov 26", 24: "nov 9"})

    def test_a_log_asks_about_its_day_and_never_reads_the_card_back(self):
        assumed = presets.log_line([outcome("log", assumed=True, date="2026-12-03")], TODAY, seed=1)
        yesterday = presets.log_line([outcome("log", date="2026-12-02")], TODAY, seed=1)
        several = presets.log_line([outcome("log", date="2026-12-02"), outcome("log", date="2026-12-02")], TODAY, seed=1)

        self.assertIn("today", assumed)
        self.assertTrue(yesterday.startswith("yesterday"))
        self.assertRegex(several, "both|two of them")

    def test_logs_that_wait_together_say_the_stars_they_share(self):
        def logs(count, day="2026-12-03", **args):
            return presets.log_line([outcome("log", date=day, **args) for _ in range(count)], TODAY, seed=1)

        self.assertEqual(logs(3, stars=5), "all three, 5 stars?")
        self.assertEqual(logs(3, day="2026-12-02", stars=4.5), "all three, 4.5 stars, yesterday?")
        self.assertEqual(logs(12, stars=5), "all 12, 5 stars?")
        self.assertIn(logs(3), ("all three, today?", "three of them, today?"))
        mixed = presets.log_line([outcome("log", date="2026-12-03", stars=5), outcome("log", date="2026-12-03", stars=4)], TODAY, seed=1)
        self.assertRegex(mixed, "both|two of them")
        self.assertNotIn("stars", mixed)

    def test_a_line_is_the_same_for_the_same_turn_and_varies_across_turns(self):
        first = [presets.pick(presets.SAVED, seed) for seed in range(40)]

        self.assertEqual(first, [presets.pick(presets.SAVED, seed) for seed in range(40)])
        self.assertEqual(set(first), set(presets.SAVED))

    def test_the_line_at_the_check_is_true_of_what_it_did(self):
        def lines(*outcomes):
            return {presets.saved_line(outcomes, seed) for seed in range(40)}

        log, undo, off = outcome("log"), outcome("undo"), outcome("remove_from_list")

        self.assertEqual(lines(log, log), set(presets.LOGGED))
        self.assertEqual(lines(undo), set(presets.UNDONE))
        for taken_off in (off, outcome("set_status", status="dropped"), outcome("rate", stars=0), outcome("rate", heart=False)):
            self.assertEqual(lines(taken_off), set(presets.TAKEN_OFF))
        for kept in ([undo, log], [outcome("rate", stars=4)], [outcome("set_status", status="paused")], [outcome("update_progress", pages=40)]):
            self.assertEqual(lines(*kept), set(presets.KEPT))

    def test_each_change_has_a_short_question_of_its_own(self):
        lines = {
            "set_status": presets.waiting_line([outcome("set_status", status="dropped", title="x")], TODAY, 1),
            "update_progress": presets.waiting_line([outcome("update_progress", episode=4)], TODAY, 1),
            "page": presets.waiting_line([outcome("update_progress", pages=250)], TODAY, 1),
            "percent": presets.waiting_line([outcome("update_progress", percent=70.0)], TODAY, 1),
            "stars": presets.waiting_line([outcome("rate", stars=4.5)], TODAY, 1),
            "both": presets.waiting_line([outcome("rate", stars=4, heart=True)], TODAY, 1),
            "heart": presets.waiting_line([outcome("rate", heart=True)], TODAY, 1),
            "new list": presets.waiting_line([outcome("create_list", name="Comfort")], TODAY, 1),
            "first": presets.waiting_line([outcome("move_in_list", position=1, list_id=1)], TODAY, 1),
        }

        self.assertIn(lines["set_status"], ("drop it?", "done with it?"))
        self.assertIn(lines["update_progress"], ("episode 4?", "episode 4, right?"))
        self.assertEqual(
            [lines[key] for key in ("page", "percent", "stars", "both", "heart", "new list")],
            ["page 250?", "70%?", "4.5 stars?", "4 stars and a heart?", "heart it?", "new list, comfort?"],
        )
        self.assertEqual(lines["first"], "put it at 1?")

    def test_a_log_with_an_assumed_day_offers_yesterday_and_every_change_offers_never_mind(self):
        assumed = presets.waiting_replies([outcome("log", assumed=True, date="2026-12-03")], "log arrival", TODAY)
        explicit = presets.waiting_replies([outcome("log", date="2026-12-01")], "log arrival on monday", TODAY)
        status = presets.waiting_replies([outcome("set_status", status="paused", title="x")], "pause it", TODAY)

        self.assertEqual(assumed, [{"text": "yesterday"}, presets.NEVER_MIND])
        self.assertEqual(explicit, [presets.NEVER_MIND])
        self.assertEqual(status, [presets.NEVER_MIND])

    def test_a_weekend_log_offers_the_other_day_of_it(self):
        saturday = presets.waiting_replies([outcome("log", date="2026-11-28")], "watched it this weekend", TODAY)
        sunday = presets.waiting_replies([outcome("log", date="2026-11-29")], "watched it this weekend", TODAY)

        self.assertEqual(saturday[0], {"text": "sunday"})
        self.assertEqual(sunday[0], {"text": "saturday"})

    def test_after_a_save_undo_comes_first_only_when_it_can_be_put_back(self):
        puttable = presets.saved_replies([outcome("log", date="2026-12-03")])
        stuck = proposals.Outcome({"tool": "rate", "args": {}}, {}, failed=False, undoable=False)

        self.assertEqual(puttable[0], presets.UNDO)
        self.assertLessEqual(len(puttable), replies.MAX_REPLIES)
        self.assertNotIn(presets.UNDO, presets.saved_replies([stuck]))
        self.assertEqual(presets.saved_replies([]), [])


class VoiceTests(TestCase):
    """His words are written lowercase and plain, from the notes the app gives."""

    def test_a_line_loses_markdown_dashes_and_capitals(self):
        self.assertEqual(voice.clean('"Heat — so *tense*!"\n'), "heat, so tense!")
        self.assertEqual(voice.clean(None), "")
        self.assertEqual(voice.clean_piece("**Oh** "), "oh ")

    def test_a_quote_left_open_is_dropped_and_a_pair_stays(self):
        self.assertEqual(voice.clean('omg come here. wuthering heights" is so tender'), "omg come here. wuthering heights is so tender")
        self.assertEqual(voice.clean('he said "no" twice'), 'he said "no" twice')

    def test_a_title_a_provider_wrapped_in_quotes_is_given_to_him_without_them(self):
        self.assertEqual(notes.title_of({"title": "\u201cWuthering Heights\u201d"}), "Wuthering Heights")
        self.assertEqual(notes.title_of({"title": '"Weird Al" Yankovic'}), '"Weird Al" Yankovic')
        self.assertEqual(notes.title_of({"title": "Heat"}), "Heat")

    def test_the_voice_reads_its_rules_once_from_the_cache_then_the_talk_then_the_notes(self):
        messages = voice.messages_for([("hi", "hey"), ("log dune", "which one?")], "the 2021 one", "saved.")

        system = messages[0]
        self.assertEqual(system["role"], "system")
        self.assertEqual(system["content"][0]["cache_control"], {"type": "ephemeral"})
        self.assertEqual([message["role"] for message in messages[1:]], ["user", "assistant", "user", "assistant", "user"])
        self.assertEqual(messages[-1]["content"], "the 2021 one\n<app>saved.</app>")


class SyncThread:
    """Runs a thread's work at once, where the test is, so its writes can be read."""

    def __init__(self, target, *, daemon):
        """Keep what to run."""
        self.target = target
        self.daemon = daemon

    def start(self):
        """Run it."""
        self.target()


class ReactionTests(TestCase):
    """His reaction to a save is written beside the card and kept on the turn."""

    def setUp(self):
        user = get_user_model().objects.create_user(username="reaction-user", password="strong-password-123")
        self.chat = Chat.objects.create(user=user, is_guide=True)
        self.enterContext(patch("ai.guide.voice.threading.Thread", SyncThread))
        self.enterContext(patch("ai.guide.voice.connection"))

    def write(self, turn, text, note="saved. logged heat.", finish="stop", names=()):
        """Write the reaction to a turn, the model saying ``text``."""
        with patch("ai.guide.voice.write_line", return_value=Reply(model="fake", text=text, finish=finish)):
            voice.after_in_background(turn.pk, [], "log heat", note, names)
        turn.refresh_from_db()
        return turn

    def test_a_title_alone_or_a_label_is_not_a_reaction_and_the_stand_in_stays(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.SAVED, line=presets.SAVED[0])

        alone = self.write(turn, "Heat.", names=["Heat"])
        self.assertEqual((alone.after, alone.line), ("", presets.SAVED[0]))

        labelled = self.write(turn, "thinking: which heat is this, the film or the song?", names=["Heat"])
        self.assertEqual((labelled.after, labelled.line), ("", presets.SAVED[0]))

    def test_a_reaction_after_a_title_alone_keeps_its_own_words(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.SAVED, line=presets.SAVED[0])

        written = self.write(turn, "Heat. the diner scene still gets me", names=["Heat"])

        self.assertEqual((written.after, written.line), ("the diner scene still gets me", "the diner scene still gets me"))

    def test_one_that_asks_about_the_save_is_written_once_more_or_not_said(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.SAVED, line=presets.SAVED[0])
        asking = "which batman? either way, dark knight is the one to beat"
        notes_given = []

        def writes(*lines):
            replies = iter(lines)
            return lambda _recent, _said, note: notes_given.append(note) or Reply(model="fake", text=next(replies), finish="stop")

        with patch("ai.guide.voice.write_line", side_effect=writes(asking, "log it?")):
            voice.after_in_background(turn.pk, [], "two more batmans", "saved.", ["Batman"])
        turn.refresh_from_db()
        self.assertEqual((turn.after, turn.line), ("", presets.SAVED[0]))

        with patch("ai.guide.voice.write_line", side_effect=writes(asking, "bane breaks everyone in the end")):
            voice.after_in_background(turn.pk, [], "two more batmans", "saved.", ["Batman"])
        turn.refresh_from_db()
        self.assertEqual((turn.after, turn.line), ("bane breaks everyone in the end", "bane breaks everyone in the end"))
        self.assertEqual(notes_given, ["saved.", f"saved.{voice.REACT}"] * 2)

    def test_a_reaction_never_asks_which_one_or_whether_to_save_it_but_may_ask_about_the_story(self):
        for line, kept in (
            ("wait, which batman", False),
            ("the comic or one of the films?", False),
            ("you mean the tom king run? it gets dark", False),
            ("want me to log it?", False),
            ("nice. add it to your diary?", False),
            ("today, right?", False),
            ("finally, you think walt got what he deserved?", True),
            ("the ending, which still hurts, hits harder the second time", True),
            ("you mean to tell me that took two days?", True),
            ("was it better than the book?", True),
        ):
            with self.subTest(line=line):
                turn = Turn.objects.create(chat=self.chat, state=Turn.WAITING)
                self.assertEqual(self.write(turn, line).after, line if kept else "")

    def test_it_is_kept_on_a_turn_that_waits(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.WAITING)

        self.assertEqual(self.write(turn, "Oh that one hurts").after, "oh that one hurts")

    def test_it_replaces_the_stand_in_when_the_tap_came_first(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.SAVED, line=presets.SAVED[0])

        written = self.write(turn, "oh that one hurts")

        self.assertEqual((written.after, written.line), ("oh that one hurts", "oh that one hurts"))

    def test_it_leaves_a_line_that_was_already_his_reaction_alone(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.SAVED, line="fair")

        written = self.write(turn, "oh that one hurts")

        self.assertEqual((written.after, written.line), ("oh that one hurts", "fair"))

    def test_one_that_talks_about_his_own_slip_leaves_the_stand_in(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.SAVED, line=presets.SAVED[0])

        written = self.write(turn, "i made up parasite's 2 stars, my bad.")

        self.assertEqual((written.after, written.line), ("", presets.SAVED[0]))

    def test_the_sentence_about_his_slip_goes_and_the_whole_one_after_it_stays(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.SAVED, line=presets.SAVED[0])

        written = self.write(turn, "i made up parasite's 2 stars, my bad. heat holds up")

        self.assertEqual((written.after, written.line), ("heat holds up", "heat holds up"))

    def test_one_the_voice_was_cut_off_in_is_never_kept(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.SAVED, line=presets.SAVED[0])

        written = self.write(turn, "oh that one hurts. the second ha", finish="length")

        self.assertEqual((written.after, written.line), ("", presets.SAVED[0]))

    def test_one_too_long_for_the_box_is_its_first_whole_sentences_never_a_cut(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.SAVED, line=presets.SAVED[0])

        written = self.write(turn, "oh that one hurts. the second half drags a lot but the ending makes up for every slow minute before it")

        self.assertEqual(written.after, "oh that one hurts.")

    def test_its_words_are_not_written_to_the_logs(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.WAITING)

        with self.assertNoLogs("ai.guide.voice", "INFO"):
            self.write(turn, "oh that one hurts")

    def test_it_is_thrown_away_for_a_turn_that_was_dropped(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.DROPPED)

        self.assertEqual(self.write(turn, "oh that one hurts").after, "")

    def test_it_is_thrown_away_when_it_says_a_number_the_notes_never_gave(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.WAITING)

        self.assertEqual(self.write(turn, "heat runs 170 minutes").after, "")

    def test_it_is_cut_to_the_sentences_the_dialogue_box_holds(self):
        turn = Turn.objects.create(chat=self.chat, state=Turn.WAITING)
        long = "oh that one hurts. you rewatched it twice. nobody sleeps after that diner scene."

        self.assertEqual(self.write(turn, long).after, "oh that one hurts. you rewatched it twice.")


class OpeningTests(TestCase):
    """The opening line fits the moment: how long they were away, what they just did."""

    def line(self, *, hour=12, away=timedelta(hours=5), finished=None, in_progress=False):
        return opening.line_for(hour=hour, away=away, finished=finished, in_progress=in_progress, seed="s")

    def test_the_first_visit_and_a_long_absence(self):
        self.assertIn(self.line(away=None), opening.FIRST_LINES)
        self.assertIn(self.line(away=timedelta(days=9)), opening.AWAY_LINES)

    def test_what_they_just_finished_is_named(self):
        self.assertIn("dune", self.line(finished="dune"))

    def test_late_at_night_evening_and_coming_back_to_something(self):
        self.assertIn(self.line(hour=23), opening.LATE_LINES)
        self.assertIn(self.line(hour=2), opening.LATE_LINES)
        self.assertIn(self.line(hour=19), opening.EVENING_LINES)
        self.assertIn(self.line(hour=9, in_progress=True), opening.RETURN_LINES)

    def test_a_quick_return_says_so(self):
        self.assertEqual(self.line(away=timedelta(hours=1)), "back already? what'd you get to")

    def test_a_title_is_said_the_short_way(self):
        self.assertEqual(opening.short_name("Dune: Part Two"), "dune")
        self.assertEqual(opening.short_name("Heat (1995)"), "heat")
        self.assertEqual(opening.short_name("A Very Long Title That Goes On And On Forever"), "a very long title that goes")


class NotesTests(TestCase):
    """What the voice is told holds facts it can lean on, no guesses."""

    def test_a_long_list_of_names_says_how_many_more(self):
        self.assertEqual(notes.named(["a", "b"]), "a, b")
        self.assertEqual(notes.named(list("abcdefg")), "a, b, c, d, e and 2 more")

    def test_an_answer_says_what_is_on_screen_next_to_its_facts(self):
        card = {"kind": "title", "title": {"media": {"title": "Arrival", "year": 2016, "overview": "A linguist meets aliens."}}}
        wall = {"kind": "titles", "dense": True, "total": 44, "titles": [{"media": {"title": "Heat"}}]}

        note = notes.answer_note(toolset.Finish(kind="title", view=card, facts="they saw it."))

        self.assertTrue(note.startswith("they saw it. showing the card for Arrival."))
        self.assertIn("Arrival (2016). overview: A linguist meets aliens.", note)
        self.assertIn("the wall of every title: Heat (44 in all)", notes.answer_note(toolset.Finish(kind="wall", view=wall, facts="44.")))
        self.assertIn("say the count, 44, in your line", notes.answer_note(toolset.Finish(kind="wall", view=wall, facts="44.")))
        self.assertTrue(notes.answer_note(toolset.Finish(kind="nothing", facts="they are welcome.")).startswith(f"{notes.ROUGH} they are welcome."))

    def test_every_note_holds_the_guard_and_the_facts_to_pick_from(self):
        note = notes.answer_note(toolset.Finish(kind="nothing", facts="hi."), ["cure has waited longest."])

        self.assertIn("pick one at most and only if it fits: cure has waited longest.", note)
        self.assertTrue(note.endswith(notes.GUARD))
        self.assertNotIn("pick one", notes.answer_note(toolset.Finish(kind="nothing", facts="hi.")))

    def test_a_long_overview_is_cut_at_a_sentence(self):
        first = "A linguist is hired to talk to visitors who have landed across the world, and she has to learn their language in one day. "
        text = first + "word " * 60

        self.assertEqual(notes.overview_of({"overview": text}), first.strip())
        self.assertTrue(notes.overview_of({"overview": "word " * 80}).endswith("..."))
        self.assertEqual(notes.overview_of({"overview": "Short."}), "Short.")

    def test_a_count_line_comes_from_the_data(self):
        self.assertEqual(notes.count_line(150, "Films in 2026"), "150 films in 2026")
        self.assertEqual(notes.count_line(3, ""), "3")

    def test_suggestions_come_with_their_reasons(self):
        view = {"suggestions": [{"media": {"title": "Heat", "year": 1995}, "why": "big this week"}, {"media": {"title": "Tenet"}, "why": "on your planning for a while"}]}

        note = notes.suggest_note(toolset.Finish(kind="suggest", view=view, facts="a thriller."))

        self.assertIn("a thriller. showing these as posters to tap, best first: Heat (1995). why: big this week | Tenet. why: on your planning for a while.", note)
        self.assertIn("name Heat, the first one, as the one for tonight and say why it is special. name no other.", note)
        self.assertIn("you know Heat well", note)

    def test_a_suggestion_with_no_reason_has_none_in_the_notes(self):
        view = {"suggestions": [{"media": {"title": "Heat", "year": 1995}, "why": ""}, {"media": {"title": "Tenet"}, "why": "big this week"}]}

        note = notes.suggest_note(toolset.Finish(kind="suggest", view=view, facts="a thriller."))

        self.assertIn("best first: Heat (1995). | Tenet. why: big this week.", note)

    def test_he_knows_what_came_out_before_this_year_and_is_told_which_it_is(self):
        today = date(2026, 12, 3)
        old, new = {"title": "Sinners", "year": 2025}, {"title": "Hexed", "release_date": "2026-03-01"}

        self.assertTrue(notes.knows(old, today))
        self.assertFalse(notes.knows(new, today))
        self.assertFalse(notes.knows({"title": "No year"}, today))
        self.assertIn("you know Sinners well", notes.guard_for(old, today))
        self.assertIn("Hexed is too new for you to know well", notes.guard_for(new, today))
        self.assertNotIn("last year", notes.guard_for(old, today))

    def test_a_suggestion_is_guarded_by_how_well_he_knows_the_first_pick(self):
        view = {"suggestions": [{"media": {"title": "Heat", "year": 1995}, "why": "big this week"}, {"media": {"title": "Hexed", "year": 2026}, "why": ""}]}

        note = notes.suggest_note(toolset.Finish(kind="suggest", view=view))

        self.assertTrue(note.endswith(notes.guard_for({"title": "Heat", "year": 1995})))

    def test_an_opinion_asks_for_his_own_take_and_never_their_numbers(self):
        card = {"kind": "title", "title": {"media": {"title": "Sinners", "year": 2025, "overview": "Twin brothers open a juke joint.", "user_state": {"status": "Completed"}}}}

        note = notes.answer_note(toolset.Finish(kind="title", view=card, opinion=True), ["they gave it 4.5 stars.", "they logged it twice."])

        self.assertIn("they asked what he thinks of Sinners (2025)", note)
        self.assertIn("your own take on the title itself", note)
        self.assertIn("never about their numbers", note)
        self.assertNotIn("4.5", note)
        self.assertNotIn("pick one at most", note)
        self.assertIn("showing the card for Sinners", note)
        self.assertIn("don't give away anything past what they've finished", note)

    def test_a_title_answer_about_them_is_not_an_opinion(self):
        card = {"kind": "title", "title": {"media": {"title": "Sinners", "year": 2025}}}

        note = notes.answer_note(toolset.Finish(kind="title", view=card, facts="they gave it 4.5."), ["they logged it twice."])

        self.assertNotIn("your own take", note)
        self.assertIn("they logged it twice.", note)

    def test_a_question_says_nothing_is_saved_yet(self):
        planned = {"title": "Dune", "user_state": {"status": "Planning"}}
        view = {
            "kind": "choice",
            "choices": [{"media": planned, "label": "2021 \u00b7 Movie"}, {"media": {"title": "Dune"}, "label": "1984 \u00b7 Movie"}],
        }

        note = notes.choice_note(toolset.Finish(kind="ask", view=view))

        self.assertTrue(note.startswith("not saved yet"))
        self.assertIn("Dune (2021 \u00b7 Movie, on their planning), Dune (1984 \u00b7 Movie)", note)

    def test_a_question_in_words_says_what_stays_on_screen(self):
        card = {"kind": "title", "title": {"media": {"title": "Severance"}}}
        finish = toolset.Finish(kind="ask", view=card, facts="Which episode?", replies=[{"text": "S2 E8", "pick": 0}, {"text": "S2 E7", "pick": 1}])

        self.assertTrue(
            notes.choice_note(finish).startswith(
                "not saved yet. Which episode? the choices, as words they can tap: S2 E8, S2 E7. showing the card for Severance.",
            ),
        )

    def test_a_save_says_what_was_saved(self):
        done = proposals.Outcome({"tool": "log", "args": {}}, {}, failed=False, summary="Logged Arrival.")

        note = notes.saved_note([done], ["it's a rewatch."])

        self.assertTrue(note.startswith("saved. Logged Arrival."))
        self.assertIn("it's a rewatch.", note)


class ProgressStandingTests(TestCase):
    """A title in the middle of says how far along it is, in the unit its bar draws."""

    def test_a_show_reads_its_next_episode(self):
        state = {"status": "In progress", "tv": {"watched_count": 3, "aired_count": 10, "up_next": {"season_number": 2, "episode_number": 4}}}

        standing, badge = progress_of("tv", state)

        self.assertEqual(standing, {"unit": "episodes", "from": 3, "to": 3, "total": 10, "where": None})
        self.assertEqual(badge, "S2 E4")

    def test_an_anime_reads_its_episode_alone(self):
        state = {"status": "In progress", "anime": {"watched_count": 12, "aired_count": 24, "up_next": {"episode_number": 13}}}

        self.assertEqual(progress_of("anime", state)[1], "E13")

    def test_a_book_reads_its_page_and_a_game_its_percent(self):
        book = {"status": "In progress", "book": {"current_journey": {"progress": {"unit": "page", "value": 250, "max": 600}}}}
        game = {"status": "In progress", "game": {"current_playthrough": {"percentage": 38}}}

        self.assertEqual(progress_of("book", book), ({"unit": "pages", "from": 250, "to": 250, "total": 600, "where": None}, "p. 250"))
        self.assertEqual(progress_of("game", game), ({"unit": "percent", "from": 38, "to": 38, "total": 100, "where": None}, "38%"))

    def test_a_title_not_in_the_middle_has_no_badge_for_its_status(self):
        self.assertEqual(progress_of("movie", {"status": "Planning"}), (None, None))
        self.assertEqual(progress_of("movie", {"status": "Paused"}), (None, None))
        self.assertEqual(progress_of("movie", {"status": "Completed"}), (None, None))
        self.assertEqual(progress_of("movie", {}), (None, None))

    def test_stars_are_sent_as_text_and_none_is_none(self):
        self.assertEqual([stars_text(4), stars_text("4.5"), stars_text(0), stars_text(None)], ["4.0", "4.5", None, None])

    def test_a_choice_is_told_apart_by_its_year_and_kind(self):
        self.assertEqual(choice_label({"ref": {"media_type": "movie"}, "year": 2021}), "2021 · Movie")
        self.assertEqual(choice_label({"ref": {"media_type": "tv"}, "release_date": "1984-12-14"}), "1984 · Show")
        self.assertEqual(choice_label({"ref": {"media_type": "game"}}), "Game")

    def test_choices_of_one_year_and_kind_are_told_apart_by_what_else_is_known(self):
        reading = {"status": "In progress", "series": {"current_journey": {"progress": {"unit": "issue", "value": 5, "max": 52}}}}
        comics = [{"ref": {"media_type": "comic"}, "user_state": state} for state in (reading, {"status": "Planning"}, None)]
        pinocchios = [{"ref": {"media_type": "movie"}, "year": 2022, "made_by": [name]} for name in ("Guillermo del Toro", "Robert Zemeckis")]

        self.assertEqual(choice_labels(comics), ["Iss. 5", "Planning", "Comic"])
        self.assertEqual(choice_labels(pinocchios), ["2022 · Guillermo del Toro", "2022 · Robert Zemeckis"])
        self.assertEqual(choice_labels([pinocchios[0], comics[0]]), ["2022 · Movie", "Comic"])


class SceneTests(TestCase):
    """A grid shows its first titles; the rest wait behind it, in the same order."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="scene-user", password="strong-password-123")
        self.scene = Scene(self.user, RequestFactory().get("/"))
        self.makers = self.enterContext(patch("api.services.media.tmdb.made_by", return_value=[]))
        self.items = [
            Item.objects.create(
                source=Sources.TMDB.value,
                media_type=MediaTypes.MOVIE.value,
                media_id=str(number),
                title=f"Movie {number}",
                image="https://example.com/poster.jpg",
            )
            for number in range(30)
        ]

    def test_a_grid_sends_the_first_24_and_how_many_there_are(self):
        ids = [item.pk for item in self.items]

        view = self.scene.titles_view(ids, heading="Planning")

        self.assertEqual((view["total"], len(view["titles"]), view["dense"]), (30, 24, False))
        self.assertEqual([row["media"]["ref"]["item_id"] for row in view["titles"]], ids[:24])

    def test_a_wall_shows_titles_with_a_poster_before_ones_without(self):
        ids = [item.pk for item in self.items]
        Item.objects.filter(pk__in=ids[:2]).update(image=settings.IMG_NONE)

        view = self.scene.titles_view(ids, dense=True)

        self.assertEqual([row["media"]["ref"]["item_id"] for row in view["titles"]], ids[2:26])

    def test_a_title_a_log_showed_with_its_stars_keeps_them(self):
        item = self.items[0]

        view = self.scene.titles_view([item.pk], stars={item.pk: "4.5"})

        self.assertEqual(view["titles"][0]["stars"], "4.5")

    def test_a_title_that_is_gone_is_left_out_not_an_error(self):
        view = self.scene.titles_view([self.items[0].pk, 999_999])

        self.assertEqual(len(view["titles"]), 1)

    def test_a_held_title_has_the_shape_the_app_decodes(self):
        held = self.scene.title_view(self.items[0])["title"]

        self.assertEqual(set(held), {"media", "stars", "liked", "times", "badge", "standing"})

    def test_two_to_six_choices_are_numbered_from_zero(self):
        summaries = [self.scene.summaries([item])[item.pk] for item in self.items[:2]]

        view = self.scene.choice_view(summaries)

        self.assertEqual([choice["pick"] for choice in view["choices"]], [0, 1])
        self.assertEqual(set(view["choices"][0]), {"pick", "media", "label"})

    def test_choices_of_one_year_and_kind_carry_who_made_them(self):
        cache.clear()
        self.makers.side_effect = lambda _, media_id, **__: {"0": ["Guillermo del Toro"], "1": ["Robert Zemeckis"]}[media_id]
        books = [Item.objects.create(source=Sources.HARDCOVER.value, media_type=MediaTypes.BOOK.value, media_id=str(number), title="Emma", image="x") for number in (1, 2)]
        for book, name in zip(books, ("Jane Austen", "Alexander McCall Smith"), strict=True):
            ItemCredit.objects.create(item=book, person_source=Sources.HARDCOVER.value, person_id=name, name=name, role=ItemCredit.Role.AUTHOR)

        for items, makers in ((self.items[:2], ["Guillermo del Toro", "Robert Zemeckis"]), (books, ["Jane Austen", "Alexander McCall Smith"])):
            view = self.scene.choice_view([self.scene.summaries([item])[item.pk] for item in items])

            self.assertEqual([choice["media"]["made_by"] for choice in view["choices"]], [[name] for name in makers])
            self.assertEqual([choice["label"] for choice in view["choices"]], makers)

    def test_suggestions_carry_their_reason(self):
        summary = self.scene.summaries([self.items[0]])[self.items[0].pk]

        view = self.scene.suggest_view([(summary, "big this week")])

        self.assertEqual(view["suggestions"], [{"media": summary, "why": "big this week"}])


class ProposalTests(TestCase):
    """What the check will run is fixed when the card is shown."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="plan-user", password="strong-password-123")

    def test_a_log_with_no_day_is_pinned_to_today_and_says_so(self):
        with patch("ai.guide.proposals.user_calendar.today", return_value=TODAY):
            calls = proposals.normalize(
                [{"tool": "log", "args": {"title": "tmdb/movie/1"}, "id": "c1"}, {"tool": "log", "args": {"title": "tmdb/movie/2", "date": "2026-11-30"}}],
                self.user,
            )

        self.assertEqual(calls[0]["args"]["date"], "2026-12-03")
        self.assertEqual(calls[0]["assumed"], ["date"])
        self.assertEqual(calls[0]["id"], "c1")
        self.assertEqual(calls[1]["args"]["date"], "2026-11-30")
        self.assertNotIn("assumed", calls[1])

    def test_an_undo_with_no_change_is_one_of_each_the_last_check_saved(self):
        chat, other = Chat.objects.create(user=self.user, is_guide=True), Chat.objects.create(user=self.user)
        first, last, taken_back = (Turn.objects.create(chat=chat) for _ in range(3))
        made = [Change.objects.create(user=self.user, chat=chat, turn=turn, tool="log", summary="x") for turn in (first, last, last, taken_back)]
        Change.objects.filter(pk=made[3].pk).update(undone_at=made[3].created_at)
        # An agent's change, or one from the app's other chat, is never this chat's.
        Change.objects.create(user=self.user, chat=other, tool="log", summary="x")

        calls = proposals.normalize([{"tool": "undo", "args": {}}], self.user, chat=chat)

        self.assertEqual([call["args"]["change_id"] for call in calls], [made[2].pk, made[1].pk])

    def test_the_writes_are_the_tools_that_change_something(self):
        self.assertTrue({"log", "rate", "set_status", "update_progress", "create_list", "add_to_list", "undo"} <= proposals.WRITES)
        self.assertFalse({"my_library", "my_diary", "get_title", "my_lists"} & proposals.WRITES)


class DryRunGuardTests(TestCase):
    """A dry run is rolled back, so nothing that leaves the transaction runs."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="dry-user", password="strong-password-123")

    def test_a_dry_run_queues_no_calendar_reload(self):
        item = Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            media_id="1",
            title="Arrival",
            image="https://example.com/arrival.jpg",
        )

        with patch("events.tasks.reload_calendar") as reload, mixins.dry_run():
            item.fetch_releases(delay=False)
        reload.assert_not_called()
        with patch("events.tasks.reload_calendar") as reload:
            item.fetch_releases(delay=False)
        reload.assert_called_once()

    def test_the_flag_is_off_again_after_the_dry_run(self):
        with mixins.dry_run():
            self.assertTrue(mixins.in_dry_run())

        self.assertFalse(mixins.in_dry_run())


class ChatTests(TestCase):
    """A person has one guide chat, for good."""

    def setUp(self):
        self.user = get_user_model().objects.create_user(username="chat-user", password="strong-password-123")

    def test_the_same_chat_comes_back_every_time(self):
        first = engine.guide_chat(self.user)

        self.assertEqual(engine.guide_chat(self.user), first)
        self.assertEqual(Chat.objects.filter(user=self.user, is_guide=True).count(), 1)

    def test_a_second_guide_chat_is_refused_by_the_database(self):
        engine.guide_chat(self.user)

        with self.assertRaises(IntegrityError), transaction.atomic():
            Chat.objects.create(user=self.user, is_guide=True)

    def test_the_apps_other_chats_are_not_the_guide(self):
        Chat.objects.create(user=self.user)
        Chat.objects.create(user=self.user)

        self.assertEqual(engine.guide_chat(self.user).is_guide, True)

    def test_a_pick_is_labelled_by_the_option_it_took(self):
        chat = engine.guide_chat(self.user)
        words = Turn.objects.create(chat=chat, replies=[{"text": "S1 E4", "pick": 0}, {"text": "S2 E1", "pick": 1}], done=True)

        self.assertEqual(history.pick_label(words, 1), "S2 E1")
        self.assertEqual(history.pick_label(words, 5), "")

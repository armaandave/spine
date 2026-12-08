from datetime import UTC, date, datetime
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.test import SimpleTestCase, TestCase

from ai.api_calls import ApiError
from ai.guide import days, presets, proposals, voice, was
from ai.guide.was import Was
from ai.models import Turn
from ai.tests.guide_support import calls, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from app.models import DiaryEntry, Item, MediaTypes, Sources, Status

TODAY = date(2026, 12, 3)
LIFE = "tmdb/movie/7"


def outcome(tool, was=None, **args):
    """Return what a call did, with what it found there before it ran."""
    return proposals.Outcome({"tool": tool, "args": args}, {}, failed=False, was=was)


class DaysTests(SimpleTestCase):
    """The day their words point at is read from the words alone."""

    def test_the_days_they_can_name(self):
        said = {
            text: days.pointed(text, TODAY)
            for text in ("gave it a 4 last night", "yesterday", "watched it today", "tonight", "on tuesday", "on wednesday", "gave it a 4")
        }

        self.assertEqual(
            said,
            {
                "gave it a 4 last night": date(2026, 12, 2),
                "yesterday": date(2026, 12, 2),
                "watched it today": TODAY,
                "tonight": TODAY,
                "on tuesday": date(2026, 12, 1),
                "on wednesday": date(2026, 12, 2),
                "gave it a 4": None,
            },
        )

    def test_a_weekday_said_on_that_weekday_is_last_weeks(self):
        self.assertEqual(days.pointed("on thursday", TODAY), date(2026, 11, 26))


class LineBeforeTheCheckTests(SimpleTestCase):
    """A change to something that is there says what it was."""

    def line(self, *outcomes, said=""):
        return presets.waiting_line(list(outcomes), TODAY, seed=1, said=said)

    def test_an_edit_names_the_log_and_what_changes(self):
        tuesday = Was(day=date(2026, 12, 1), stars=4.0)

        self.assertEqual(self.line(outcome("edit_log", tuesday, log_id=1, stars=4.5)), "you logged it tuesday with a 4. make it a 4.5?")
        self.assertEqual(self.line(outcome("edit_log", tuesday, log_id=1, stars=0)), "you logged it tuesday with a 4. take the stars off?")
        self.assertEqual(self.line(outcome("edit_log", tuesday, log_id=1, heart=True)), "you logged it tuesday with a 4. add a heart?")
        self.assertEqual(self.line(outcome("edit_log", tuesday, log_id=1, date="2026-12-02")), "you logged it tuesday with a 4. move it to yesterday?")
        self.assertEqual(
            self.line(outcome("edit_log", tuesday, log_id=1, stars=5, heart=True)),
            "you logged it tuesday with a 4. make it a 5 and add a heart?",
        )

    def test_an_edit_of_a_log_with_no_stars_only_names_the_day(self):
        self.assertEqual(self.line(outcome("edit_log", Was(day=TODAY), log_id=1, stars=3.5)), "you logged it today. make it a 3.5?")

    def test_an_edit_that_changes_nothing_says_so(self):
        same = outcome("edit_log", Was(day=date(2026, 12, 1), stars=4.0, hearted=True), log_id=1, stars=4, heart=True)

        self.assertEqual(self.line(same), "you logged it tuesday with a 4, already like that. keep it?")

    def test_an_edit_of_more_than_the_words_here_is_just_a_change(self):
        review = outcome("edit_log", Was(day=date(2026, 12, 1), stars=4.0), log_id=1, review="slow but worth it")

        self.assertEqual(self.line(review), "you logged it tuesday with a 4. change it?")

    def test_an_edit_too_long_for_two_lines_still_says_the_log_that_is_there(self):
        saturday = Was(day=date(2026, 11, 28), stars=4.5)
        fits = self.line(outcome("edit_log", saturday, log_id=1, stars=0))
        two_changes = self.line(outcome("edit_log", saturday, log_id=1, stars=0, heart=True))
        three_changes = self.line(outcome("edit_log", saturday, log_id=1, stars=0, heart=True, date="2026-11-30"))

        self.assertEqual(fits, "you logged it saturday with a 4.5. take the stars off?")
        self.assertEqual(two_changes, "you logged it saturday with a 4.5. change it?")
        self.assertEqual(three_changes, "you logged it saturday with a 4.5. change it?")

    def test_an_edit_with_nothing_found_there_is_the_plain_line(self):
        self.assertIn(self.line(outcome("edit_log", None, log_id=1, stars=4.5)), presets.FIXED_LINES["edit_log"])

    def test_a_new_log_of_a_title_they_have_logged_says_so(self):
        again = outcome("log", Was(day=date(2026, 12, 1), stars=4.0, logs=1), title=LIFE, date="2026-12-02", stars=4.5)
        today = outcome("log", Was(day=TODAY, stars=4.0, logs=1), title=LIFE, date="2026-12-03")

        self.assertEqual(self.line(again), "you logged it tuesday with a 4. another, yesterday?")
        self.assertEqual(self.line(today), "you logged it today with a 4 already. another one?")
        # Said to be another time, it is the plain question about the day.
        self.assertIn(self.line(again, said="watched past lives again yesterday"), ("yesterday?", "yesterday, right?"))

    def test_a_card_that_replaces_another_says_what_changed_not_what_is_saved(self):
        seen = Was(day=date(2026, 12, 1), stars=3.0, logs=1)

        def new(**args):
            return outcome("log", seen, title=LIFE, **{"date": "2026-12-03", **args})

        def line(card, **then):
            before = [{"tool": "log", "args": {"title": LIFE, "date": "2026-12-03", **then}}]
            return presets.waiting_line([card], TODAY, seed=1, before=before)

        self.assertEqual(line(new(stars=4)), "4 stars?")
        self.assertEqual(line(new(stars=4, heart=True), stars=4), "now with a heart?")
        self.assertEqual(line(new(stars=4, heart=True)), "4 stars and a heart?")
        self.assertEqual(line(new(stars=5), stars=4), "make it a 5?")
        self.assertEqual(line(new(stars=5, heart=True), stars=4), "make it a 5 with a heart?")
        self.assertEqual(line(new(stars=4, date="2026-12-02"), stars=4), "yesterday?")
        self.assertEqual(line(new(stars=1)), "1 star?")

    def test_a_card_that_changes_nothing_or_is_not_the_same_log_is_the_plain_line(self):
        seen = Was(day=date(2026, 12, 1), stars=3.0, logs=1)
        card = outcome("log", seen, title=LIFE, date="2026-12-03", stars=4)
        plain = "you logged it tuesday with a 3. another, today?"

        def log(title=LIFE, **args):
            return {"tool": "log", "args": {"title": title, "date": "2026-12-03", **args}}

        def line(*before):
            return presets.waiting_line([card], TODAY, seed=1, before=list(before))

        self.assertEqual(line(), plain)
        self.assertEqual(line(log(stars=4)), plain)
        self.assertEqual(line(log(title="tmdb/movie/8")), plain)
        self.assertEqual(line({"tool": "rate", "args": {"title": LIFE}}), plain)
        self.assertEqual(line(log(), log()), plain)

    def test_a_rating_a_status_and_progress_say_what_they_were(self):
        rate = outcome("rate", Was(stars=4.0, status="Completed"), title=LIFE, stars=4.5)
        heart = outcome("rate", Was(stars=4.0), title=LIFE, heart=True)
        paused = outcome("set_status", Was(status="Paused"), title=LIFE, status="in_progress")
        same = outcome("set_status", Was(status="Paused"), title=LIFE, status="paused")
        episode = outcome("update_progress", Was(progress="3/10 episodes"), title=LIFE, episode=4)
        later = outcome("update_progress", Was(progress="3/10 episodes"), title=LIFE, season=2, episode=4)
        move = outcome("move_in_list", Was(place=4), list_id=1, title=LIFE, position=1)

        self.assertEqual(self.line(rate), "you gave it a 4. make it a 4.5?")
        self.assertEqual(self.line(heart), "heart it?")
        self.assertIn(self.line(paused), ("you paused it. start it?", "you paused it. so you're on it now?"))
        self.assertIn(self.line(same), ("pause it?", "take a break from it?"))
        self.assertIn(self.line(episode), ("episode 4?", "episode 4, right?"))
        self.assertIn(self.line(later), ("s2 e4?", "s2 e4, right?"))
        self.assertEqual(self.line(move), "it's number 4 now. put it at 1?")

    def test_several_episodes_ticked_together_say_how_many_and_where_they_reach(self):
        show = "tmdb/tv/1396"
        ticks = [outcome("update_progress", title=show, season=1, episode=number) for number in (5, 6)]
        across = [outcome("update_progress", title=show, season=1, episode=7), outcome("update_progress", title=show, season=2, episode=1)]
        three = [outcome("update_progress", title=show, season=2, episode=number) for number in (1, 2, 3)]

        self.assertEqual(self.line(*ticks), "two more, up to 6?")
        self.assertEqual(self.line(*across), "two more, up to s2 e1?")
        self.assertEqual(self.line(*three), "three more, up to s2 e3?")

    def test_several_issues_or_chapters_ticked_together_say_how_many_and_where_they_reach(self):
        issues = [outcome("update_progress", title="comicvine/comic/4050", chapter=number) for number in (8, 9)]
        chapters = [outcome("update_progress", title="mal/manga/2", chapter=number) for number in (11, 12, 13)]

        self.assertEqual(self.line(*issues), "two more, up to issue 9?")
        self.assertEqual(self.line(*chapters), "three more, up to chapter 13?")

    def test_changes_that_are_not_ticks_of_one_title_are_the_batch_line(self):
        other = outcome("update_progress", title="tmdb/tv/60059", season=1, episode=2)
        ticks = outcome("update_progress", title="tmdb/tv/1396", season=1, episode=5)
        catch_up = outcome("update_progress", title="tmdb/tv/1396", season=1, episode=6, catch_up=True)

        for several in ((ticks, other), (ticks, catch_up), (ticks, outcome("rate", title="tmdb/tv/1396", stars=4))):
            with self.subTest(several=[call.tool for call in several]):
                self.assertIn(self.line(*several), presets.BATCH_LINES)

    def test_catching_up_in_a_later_season_names_the_season(self):
        self.assertEqual(self.line(outcome("update_progress", title=LIFE, season=2, episode=13, catch_up=True)), "everything up to season 2, episode 13?")
        self.assertEqual(self.line(outcome("update_progress", title=LIFE, season=1, episode=6, catch_up=True)), "everything up to episode 6?")

    def test_a_change_to_nothing_that_was_there_is_the_plain_question(self):
        self.assertEqual(self.line(outcome("rate", None, title=LIFE, stars=4.5)), "4.5 stars?")
        self.assertEqual(self.line(outcome("rate", Was(stars=None, status="Planning"), title=LIFE, stars=4.5)), "4.5 stars?")

    def test_every_line_fits_the_dialogue_box(self):
        found_before = (
            Was(day=date(2026, 11, 3), stars=4.5, hearted=True, logs=3),
            Was(day=TODAY, logs=1),
            Was(status="In progress", progress="120/300 pages"),
        )
        changes = ({"stars": 3.5}, {"stars": 0}, {"heart": False}, {"date": "2026-12-02", "stars": 5, "heart": True}, {"rewatch": True})
        for before in found_before:
            for change in changes:
                for tool in ("edit_log", "log", "rate", "set_status", "update_progress"):
                    args = {"title": LIFE, "log_id": 1, "date": "2026-12-02", "status": "dropped", "episode": 4, **change}
                    with self.subTest(was=before, args=args, tool=tool):
                        self.assertLessEqual(voice.lines_in(self.line(outcome(tool, before, **args))), voice.SHORT_LINES)


class OtherReadingRepliesTests(SimpleTestCase):
    """The other way their words may be read is the first reply."""

    def texts(self, found, said):
        return [reply["text"] for reply in presets.waiting_replies([found], said, TODAY)]

    def test_an_edit_offers_a_new_log_on_the_day_they_named(self):
        edit = outcome("edit_log", Was(day=date(2026, 12, 1), stars=4.0), log_id=1, stars=4.5)

        # "new log, last night" is 19 characters: a chip is 16 at most.
        self.assertEqual(self.texts(edit, "gave it a 4.5 last night"), ["log last night", "never mind"])
        self.assertEqual(self.texts(edit, "make it 4.5"), ["new log", "never mind"])
        self.assertEqual(self.texts(edit, "gave it a 4.5 on wednesday"), ["log wednesday", "never mind"])

    def test_a_new_log_of_a_title_they_have_logged_offers_the_old_one(self):
        new = outcome("log", Was(day=date(2026, 12, 1), stars=4.0, logs=1), title=LIFE, date="2026-12-02", stars=4.5)

        self.assertEqual(self.texts(new, "log past lives 4.5 yesterday"), ["edit the old one", "never mind"])
        self.assertEqual(self.texts(new, "watched past lives again yesterday"), ["never mind"])

    def test_the_other_reading_comes_before_a_different_one(self):
        new = outcome("log", Was(day=date(2026, 12, 1), stars=4.0, logs=1), title=LIFE, date="2026-12-02", stars=4.5)
        replies = [reply["text"] for reply in presets.waiting_replies([new], "log past lives 4.5 yesterday", TODAY, others=2)]

        self.assertEqual(replies, ["edit the old one", "never mind"], "both don't fit in 34 characters")

    def test_a_log_with_an_assumed_day_offers_the_old_one_and_yesterday_as_far_as_they_fit(self):
        new = proposals.Outcome(
            {"tool": "log", "args": {"title": LIFE, "date": "2026-12-03"}, "assumed": ["date"]},
            {},
            failed=False,
            was=Was(day=date(2026, 12, 1), logs=2),
        )

        found = self.texts(new, "log past lives")

        self.assertEqual(found, ["edit the old one", "never mind"], "yesterday does not fit beside it in 34 characters")


class DayDecidesTests(GuideTestCase):
    """The day in their words decides between changing a log and making a new one."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch("app.user_calendar.today", return_value=TODAY))
        self.life = self.movie("7", "Past Lives", year=2023, status=Status.COMPLETED.value)
        # Tuesday, with a 4.
        self.tuesday = DiaryEntry.objects.create(user=self.user, item=self.life, consumed_at=datetime(2026, 12, 1, 12, tzinfo=UTC), rating=8)

    def normalized(self, tool, said, **args):
        """Return the one call the check would run for a call the model made."""
        return proposals.normalize([{"tool": tool, "args": args, "id": "c1"}], self.user, said)[0]

    def test_a_day_with_no_log_makes_an_edit_a_new_log(self):
        call = self.normalized("edit_log", "gave past lives a 4.5 last night", log_id=self.tuesday.pk, stars=4.5)

        self.assertEqual(call["tool"], "log")
        self.assertEqual(call["args"], {"title": LIFE, "date": "2026-12-02", "rewatch": True, "stars": 4.5})

    def test_a_day_that_has_the_log_keeps_the_edit_and_a_day_less_message_keeps_it_too(self):
        on_the_day = self.normalized("edit_log", "gave past lives a 4.5 on tuesday", log_id=self.tuesday.pk, stars=4.5)
        no_day = self.normalized("edit_log", "make it a 4.5", log_id=self.tuesday.pk, stars=4.5)

        self.assertEqual((on_the_day["tool"], no_day["tool"]), ("edit_log", "edit_log"))

    def test_words_that_name_the_log_or_move_its_day_keep_the_edit(self):
        named = self.normalized("edit_log", "change my past lives log to 4.5 last night", log_id=self.tuesday.pk, stars=4.5)
        moved = self.normalized("edit_log", "move it to last night", log_id=self.tuesday.pk, date="2026-12-02")

        self.assertEqual((named["tool"], moved["tool"]), ("edit_log", "edit_log"))

    def test_a_log_on_a_day_that_already_has_one_is_an_edit_of_it(self):
        call = self.normalized("log", "log past lives 4.5 on tuesday", title=LIFE, date="2026-12-01", stars=4.5)

        self.assertEqual((call["tool"], call["args"]), ("edit_log", {"log_id": self.tuesday.pk, "stars": 4.5}))

    def test_another_time_or_nothing_to_change_stays_a_new_log(self):
        again = self.normalized("log", "watched past lives again on tuesday", title=LIFE, date="2026-12-01", stars=4.5)
        bare = self.normalized("log", "log past lives on tuesday", title=LIFE, date="2026-12-01")

        self.assertEqual((again["tool"], bare["tool"]), ("log", "log"))

    def test_a_show_is_never_turned_into_a_log_of_the_whole_show(self):
        show = Item.objects.create(source=Sources.TMDB.value, media_type=MediaTypes.TV.value, media_id="55", title="A Show")
        entry = DiaryEntry.objects.create(user=self.user, item=show, consumed_at=datetime(2026, 12, 1, 12, tzinfo=UTC), rating=6)

        call = self.normalized("edit_log", "gave it a 3 last night", log_id=entry.pk, stars=3)

        self.assertEqual(call["tool"], "edit_log")

    def test_the_line_and_replies_for_an_edit_name_what_is_there(self):
        events = self.say("make it a 4.5", calls(tool_call("edit_log", log_id=self.tuesday.pk, stars=4.5)))
        turn = turn_of(events)

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["line"], "you logged it tuesday with a 4. make it a 4.5?")
        self.assertEqual([reply["text"] for reply in turn["replies"]], ["new log", "never mind"])

    def test_gave_it_a_rating_last_night_is_a_new_log_with_the_old_one_offered(self):
        events = self.say("gave past lives a 4.5 last night", calls(tool_call("edit_log", log_id=self.tuesday.pk, stars=4.5)))
        turn = turn_of(events)

        self.assertEqual(turn["line"], "you logged it tuesday with a 4. another, yesterday?")
        self.assertEqual([reply["text"] for reply in turn["replies"]], ["edit the old one", "never mind"])
        self.assertEqual(turn["view"]["kind"], "posts")
        self.assertEqual(DiaryEntry.objects.filter(user=self.user).count(), 1, "nothing is saved before the check")
        self.tap(turn)
        saved = DiaryEntry.objects.filter(user=self.user).order_by("-consumed_at").first()
        self.assertEqual((DiaryEntry.objects.count(), saved.consumed_at.date(), saved.is_rewatch), (2, date(2026, 12, 2), True))


class CorrectionTests(GuideTestCase):
    """A card they fix by talking again says what they just changed."""

    def setUp(self):
        super().setUp()
        self.enterContext(patch("app.user_calendar.today", return_value=TODAY))
        life = self.movie("7", "Past Lives", year=2023, status=Status.COMPLETED.value)
        # Tuesday, with a 3.
        DiaryEntry.objects.create(user=self.user, item=life, consumed_at=datetime(2026, 12, 1, 12, tzinfo=UTC), rating=6)

    def log(self, text, **args):
        """Say a message that makes the model log Past Lives; return the card's line."""
        return turn_of(self.say(text, calls(tool_call("log", title=LIFE, **args))))["line"]

    def test_each_fix_says_what_changed_and_never_the_log_that_is_saved(self):
        first = self.log("log past lives")
        stars = self.log("4 stars", stars=4)
        heart = self.log("and i loved it", stars=4, heart=True)

        self.assertEqual(first, "you logged it tuesday with a 3. another, today?")
        self.assertEqual((stars, heart), ("4 stars?", "now with a heart?"))
        # His reaction is told which titles are on the card, so it can't be only a name.
        self.assertEqual(self.reaction.call_args.args[4], ["Past Lives"])

    def test_a_new_star_count_after_stars_and_a_heart_is_the_line_not_the_same_one_again(self):
        first = self.log("log past lives 4.5 and a heart", stars=4.5, heart=True)
        actually = self.log("actually 4 stars", stars=4, heart=True)
        without = self.log("actually 3.5 stars", stars=3.5)

        self.assertEqual(first, "you logged it tuesday with a 3. another, today?")
        self.assertEqual((actually, without), ("make it a 4?", "make it a 3.5?"))

    def test_a_card_they_tapped_never_mind_on_is_not_the_one_that_is_fixed(self):
        card = turn_of(self.say("log past lives 4 stars", calls(tool_call("log", title=LIFE, stars=4))))
        self.tap(card, yes=False)

        self.assertEqual(self.log("log past lives 4 stars", stars=4), card["line"])

    def test_a_message_after_a_save_starts_from_the_plain_line(self):
        card = turn_of(self.say("log past lives 4 stars", calls(tool_call("log", title=LIFE, stars=4))))
        self.tap(card)

        line = self.log("log past lives 4 stars and a heart", stars=4, heart=True)

        self.assertEqual(line, "you logged it today with a 4 already. another one?")


class NothingThereTests(TestCase):
    """A log that is gone, or a call that can't be read, finds nothing there."""

    def test_nothing_found_there_is_none(self):
        user = get_user_model().objects.create_user(username="was-user", password="strong-password-123")

        self.assertIsNone(was.read({"tool": "edit_log", "args": {"log_id": 999}}, user, None, None))
        self.assertIsNone(was.read({"tool": "edit_log", "args": {"log_id": "nope"}}, user, None, None))
        self.assertIsNone(was.read({"tool": "log", "args": {"title": "not a title id"}}, user, None, None))
        self.assertIsNone(was.read({"tool": "create_list", "args": {"name": "x"}}, user, None, None))

    def test_a_title_id_with_a_season_in_it_finds_nothing_instead_of_failing_the_turn(self):
        user = get_user_model().objects.create_user(username="was-user", password="strong-password-123")
        call = {"tool": "update_progress", "args": {"title": "tmdb/tv/1396/season/1/episode/5"}}

        self.assertIsNone(was.read(call, user, None, None))

    def test_an_api_that_says_no_finds_nothing_too(self):
        user = get_user_model().objects.create_user(username="was-user", password="strong-password-123")
        call = {"tool": "update_progress", "args": {"title": "tmdb/tv/1396"}}

        with patch("ai.tools.tracking_state", side_effect=ApiError(404, "No such title.")):
            self.assertIsNone(was.read(call, user, None, None))

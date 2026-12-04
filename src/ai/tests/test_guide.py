import json
from datetime import date, timedelta
from types import SimpleNamespace
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.test import TestCase, override_settings
from django.utils import timezone
from rest_framework import status
from rest_framework.test import APIClient

from ai.guide import (
    discover,
    engine,
    failures,
    history,
    opening,
    picks,
    presets,
    toolset,
)
from ai.model_api import ModelError, NoModelError, Reply
from ai.models import Change, Chat, ChatMessage, Turn
from ai.tests.guide_support import (
    Scripted,
    calls,
    events_of,
    fails,
    kinds_of,
    last_result,
    tool_call,
    turn_of,
    words,
)
from app import user_calendar
from app.models import (
    Book,
    DiaryEntry,
    Game,
    Item,
    MediaTypes,
    Movie,
    Sources,
    Status,
)
from lists.models import CustomList, CustomListItem

URL = "/api/v1/ai/guide/"
ARRIVAL = "tmdb/movie/329865"
MOVIE_METADATA = {"title": "Arrival", "image": "https://example.com/arrival.jpg"}


@override_settings(AI_FAST_MODEL="")
class GuideTestCase(TestCase):
    """Talks to the guide over HTTP as someone who turned AI on, the model scripted."""

    # Whether the first search of a plain message runs in code, as it does for real.
    prefetching = False

    def setUp(self):
        self.user = get_user_model().objects.create_user(
            username="guide-user",
            password="strong-password-123",
            ai_enabled=True,
        )
        self.client = APIClient()
        self.client.force_authenticate(self.user)
        for target in ("diary", "tracking"):
            metadata = patch(f"api.services.{target}.provider_services.get_media_metadata", return_value=MOVIE_METADATA)
            self.enterContext(metadata)
        # A list's card resolves its header backdrop, as it does for the app.
        self.enterContext(patch("api.serializers.common.resolved_item_backdrop_urls", return_value=(None, None)))
        # His reaction to a save is written beside the turn: these tests say it by hand.
        self.reaction = self.enterContext(patch("ai.guide.voice.after_in_background"))
        self.enterContext(patch("ai.guide.proposals.REACTION_WAIT", 0))
        # No provider page is fetched: a suggestion works from the rows a test makes.
        self.enterContext(patch("ai.guide.picks.detail", return_value=None))
        # Nor is a provider asked to fill in: a suggestion is only what a test made.
        self.enterContext(patch("ai.guide.discover.rows", return_value=[]))
        self.enterContext(patch("ai.guide.discover.similar", return_value=[]))
        self.enterContext(patch("ai.guide.engine.RETRY_AFTER", 0))
        if not self.prefetching:
            self.enterContext(patch("ai.guide.prefetch.plan", return_value=None))
        self.script = None

    def movie(self, media_id, title, *, year=None, status=None):
        """Make a movie, and track it for the person when it has a status."""
        item = Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.MOVIE.value,
            media_id=media_id,
            title=title,
            image="https://example.com/poster.jpg",
            release_year=year,
            release_date=date(year, 6, 1) if year else None,
        )
        if status:
            Movie.objects.create(user=self.user, item=item, status=status)
        return item

    def send(self, body, script):
        """Post to the guide with the model scripted; return the events it streamed."""
        self.script = script
        with patch("ai.model_api.stream", script):
            return events_of(self.client.post(URL, body, format="json"))

    def say(self, text, *steps, lines=("hm",), whys=(), fallback=None, **body):
        """Send a message; ``steps`` are the tool model's moves, ``lines`` his words.

        ``whys`` is what the voice answers for the lines under suggestions (it is down
        with none), and ``fallback`` the line the tool model writes when it is down.
        """
        return self.send({"message": text, **body}, Scripted(*steps, lines=lines, whys=whys, fallback=fallback))

    def tap(self, turn, *, yes=True):
        """Tap the green check (or its never mind) on a turn; return the response."""
        return self.client.post(f"{URL}turns/{turn['id']}/check/", {"yes": yes}, format="json")

    def propose_log(self, text="log arrival 4.5", **arguments):
        """Ask him to log Arrival; return the turn he leaves waiting."""
        turn = turn_of(self.say(text, calls(tool_call("log", title=ARRIVAL, stars=4.5, **arguments))))
        self.assertEqual(turn["state"], Turn.WAITING)
        return turn


class ChangeTests(GuideTestCase):
    """A change is a card, saved by the green check once and by nothing else."""

    def test_a_log_waits_for_the_check_and_saves_nothing_before_it(self):
        events = self.say("log arrival 4.5", calls(tool_call("log", title=ARRIVAL, stars=4.5)))
        turn = turn_of(events)

        self.assertEqual(kinds_of(events), ["turn", "view", "replies", "line", "turn_done"])
        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["view"]["kind"], "posts")
        draft = turn["view"]["posts"][0]["item"]
        # A card that isn't saved has a negative id and no moment it was made.
        self.assertLess(draft["id"], 0)
        self.assertIsNone(draft["created_at"])
        self.assertIn("today", turn["line"])
        self.assertIn({"text": "never mind", "drop": True}, turn["replies"])
        self.assertEqual(self.script.notes, [], "the line while a change waits is picked, not written")
        self.reaction.assert_called_once()
        self.assertEqual(
            [DiaryEntry.objects.count(), Movie.objects.count(), Item.objects.count(), Change.objects.count()],
            [0, 0, 0, 0],
        )

    def test_the_check_saves_once_and_a_second_tap_saves_nothing(self):
        turn = self.propose_log()

        saved = self.tap(turn)
        again = self.tap(turn)

        self.assertEqual(saved.status_code, status.HTTP_200_OK)
        self.assertEqual(saved.json()["turn"]["state"], Turn.SAVED)
        self.assertEqual(saved.json()["turn"]["view"]["posts"][0]["item"]["id"], DiaryEntry.objects.get().pk)
        self.assertIn(saved.json()["turn"]["line"], presets.SAVED)
        self.assertEqual(Change.objects.get().turn_id, turn["id"])
        self.assertEqual(again.status_code, status.HTTP_409_CONFLICT)
        self.assertEqual(again.json()["turn"]["state"], Turn.SAVED)
        self.assertEqual(DiaryEntry.objects.count(), 1)

    def test_his_reaction_is_said_when_it_is_ready_by_the_check(self):
        turn = self.propose_log()
        Turn.objects.filter(pk=turn["id"]).update(after="oh that one hurts")

        saved = self.tap(turn).json()["turn"]

        self.assertEqual(saved["line"], "oh that one hurts")

    def test_a_tap_that_comes_before_his_reaction_waits_for_it(self):
        turn = self.propose_log()
        self.assertTrue(Turn.objects.get(pk=turn["id"]).trace["reaction_at"])

        def lands(_seconds):
            Turn.objects.filter(pk=turn["id"]).update(after="oh that one hurts")

        with patch("ai.guide.proposals.REACTION_WAIT", 2), patch("ai.guide.proposals.sleep", lands):
            saved = self.tap(turn).json()["turn"]

        self.assertEqual(saved["line"], "oh that one hurts")

    def test_a_reaction_that_never_lands_leaves_the_stand_in(self):
        turn = self.propose_log()

        with patch("ai.guide.proposals.REACTION_WAIT", 0.1):
            saved = self.tap(turn).json()["turn"]

        self.assertIn(saved["line"], presets.SAVED)

    def test_never_mind_drops_the_change_and_saves_nothing(self):
        turn = self.propose_log()

        dropped = self.tap(turn, yes=False)
        late = self.tap(turn)

        self.assertEqual(dropped.json()["turn"]["state"], Turn.DROPPED)
        self.assertIn(dropped.json()["turn"]["line"], presets.DROPPED)
        self.assertEqual(dropped.json()["turn"]["replies"], [])
        self.assertEqual(late.status_code, status.HTTP_409_CONFLICT)
        self.assertFalse(DiaryEntry.objects.exists())

    def test_a_new_message_drops_the_change_still_waiting(self):
        turn = self.propose_log()

        self.say("actually, never mind", words("no worries"))

        self.assertEqual(Turn.objects.get(pk=turn["id"]).state, Turn.DROPPED)
        self.assertEqual(self.tap(turn).status_code, status.HTTP_409_CONFLICT)
        self.assertFalse(DiaryEntry.objects.exists())

    def test_two_changes_save_together_or_not_at_all(self):
        heat = self.movie("949", "Heat", year=1995)
        old = DiaryEntry.objects.create(user=self.user, item=heat, consumed_at=timezone.now(), rating=6)
        both = calls(tool_call("log", title=ARRIVAL), tool_call("edit_log", log_id=old.pk, stars=4))
        turn = turn_of(self.say("log arrival and make heat a 4", both))
        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertIn(turn["line"], presets.BATCH_LINES)
        # The world changes between the card and the check.
        old.delete()

        response = self.tap(turn)
        self.say("why not", words("the log is gone"))

        self.assertEqual(response.json()["turn"]["state"], Turn.DROPPED)
        self.assertEqual(response.json()["turn"]["line"], failures.CANT_SAVE)
        self.assertFalse(DiaryEntry.objects.exists())
        read_back = [message["content"] for message in self.script.rounds[0] if message.get("role") == "tool"]
        self.assertIn("The check failed and nothing was saved", read_back[0])

    def test_a_new_list_with_titles_is_one_proposal_and_one_tap(self):
        item = self.movie("329865", "Arrival", year=2016)
        make = calls(
            tool_call("create_list", name="Rainy days"),
            tool_call("add_to_list", list_id="new", title=ARRIVAL),
        )

        turn = turn_of(self.say("make a list called rainy days with arrival", make))

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["view"]["kind"], "list")
        self.assertEqual(turn["view"]["ringed"], [item.pk], "the title just added is ringed")
        self.assertFalse(CustomList.objects.exists(), "nothing is made before the check")
        self.tap(turn)
        made = CustomList.objects.get(name="Rainy days")
        self.assertEqual([row.pk for row in made.items.all()], [item.pk])

    def test_adding_a_title_already_on_the_list_is_refused_and_says_to_remove_it(self):
        item = self.movie("329865", "Arrival", year=2016)
        favorites = CustomList.objects.create(owner=self.user, name="Favorites")
        CustomListItem.objects.create(custom_list=favorites, item=item)

        events = self.say(
            "take arrival off favorites",
            calls(tool_call("add_to_list", list_id=favorites.pk, title=ARRIVAL)),
            calls(tool_call("remove_from_list", list_id=favorites.pk, title=ARRIVAL)),
        )

        self.assertIn("call remove_from_list", str(last_result(self.script.rounds[1])))
        self.assertEqual(turn_of(events)["state"], Turn.WAITING)
        self.assertEqual(Turn.objects.get(pk=turn_of(events)["id"]).calls[0]["tool"], "remove_from_list")

    def test_a_new_list_named_in_quotes_is_still_the_new_list(self):
        item = self.movie("329865", "Arrival", year=2016)
        make = calls(
            tool_call("create_list", name="Rainy days"),
            tool_call("add_to_list", list_id='"new"', title=ARRIVAL),
        )

        turn = turn_of(self.say("make a list called rainy days with arrival", make))

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["view"]["ringed"], [item.pk])

    def test_a_question_about_lists_offers_the_three_likeliest_as_words_to_tap(self):
        lists = [CustomList.objects.create(owner=self.user, name=name) for name in ("Best of 2025", "On repeat", "Comfort shows", "Games of a lifetime", "Horror")]
        options = [{"list_id": custom.pk} for custom in lists]

        turn = turn_of(self.say("add arrival to my list", calls(tool_call("ask", question="Which list?", options=options))))

        self.assertEqual([reply["text"] for reply in turn["replies"]], ["Best of 2025", "On repeat", "Comfort shows"])
        self.assertEqual([reply["pick"] for reply in turn["replies"]], [0, 1, 2])

    def test_a_change_made_in_the_round_of_its_reads_waits_for_what_they_found(self):
        read_and_log = calls(tool_call("my_library", status="planning"), tool_call("log", title=ARRIVAL, stars=4.5))

        events = self.say(
            "log arrival 4.5",
            read_and_log,
            calls(tool_call("log", title=ARRIVAL, stars=4.5)),
        )

        self.assertEqual(turn_of(events)["state"], Turn.WAITING)
        self.assertEqual(len(self.script.rounds), 2, "the change came a round later, once the read was seen")
        results = [message["content"] for message in self.script.rounds[1] if message.get("role") == "tool"]
        self.assertTrue(any("you read in this same round" in result for result in results))
        self.assertFalse(DiaryEntry.objects.exists())

    def test_a_change_that_fails_is_never_shown(self):
        events = self.say(
            "log it",
            calls(tool_call("log", title="not a title")),
            words("which one?"),
        )

        self.assertEqual(turn_of(events)["state"], Turn.ANSWERED)
        self.assertIn("error", str(last_result(self.script.rounds[1])).lower())

    def test_words_alone_never_let_him_claim_a_change(self):
        events = self.say("give it 4 stars", words("Done! I've given it 4 stars."))

        note = Turn.objects.get(pk=turn_of(events)["id"]).trace["voice_notes"][0]
        self.assertIn("nothing was saved or changed", note)
        self.assertFalse(DiaryEntry.objects.exists())

    def test_undo_is_proposed_and_taken_back_by_the_check(self):
        first = self.propose_log()
        self.tap(first)

        turn = turn_of(self.say("undo that", calls(tool_call("undo"))))

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["view"]["kind"], "title")
        self.assertEqual(DiaryEntry.objects.count(), 1, "nothing is taken back before the check")
        saved = self.tap(turn).json()["turn"]
        self.assertFalse(DiaryEntry.objects.exists())
        self.assertIsNotNone(Change.objects.get(turn_id=first["id"]).undone_at)
        self.assertEqual(saved["replies"], [], "taking back a change doesn't offer to take it back")


class TypeLockTests(GuideTestCase):
    """The kind of title they chose holds every search and write to that kind."""

    def test_a_title_of_another_kind_cannot_be_logged(self):
        events = self.say(
            "log arrival",
            calls(tool_call("log", title=ARRIVAL)),
            words("that one isn't a game"),
            media_type="game",
        )

        self.assertIn("They chose game", str(last_result(self.script.rounds[1])))
        self.assertEqual(turn_of(events)["state"], Turn.ANSWERED)
        self.assertEqual(turn_of(events)["media_type"], "game")
        self.assertFalse(DiaryEntry.objects.exists())

    def test_all_means_every_kind(self):
        turn = turn_of(self.say("hi", words("hey"), media_type="all"))

        self.assertIsNone(turn["media_type"])

    def test_a_kind_that_does_not_exist_is_refused(self):
        response = self.client.post(URL, {"message": "hi", "media_type": "podcast"}, format="json")

        self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)


class AnswerTests(GuideTestCase):
    """An answer holds titles read from the database; his line is written from facts."""

    def test_a_title_is_held_as_the_card_with_the_persons_own_standing(self):
        item = self.movie("329865", "Arrival", year=2016, status=Status.COMPLETED.value)
        events = self.say(
            "have i seen arrival",
            calls(tool_call("answer", hold="title", title=ARRIVAL, facts="they finished it")),
            lines=("yep, you did",),
        )
        turn = turn_of(events)

        self.assertEqual(kinds_of(events), ["turn", "view", "replies", "line", "turn_done"])
        self.assertEqual(turn["state"], Turn.ANSWERED)
        self.assertEqual(turn["view"]["kind"], "title")
        self.assertEqual(turn["view"]["title"]["media"]["ref"]["item_id"], item.pk)
        self.assertEqual(turn["line"], "yep, you did")
        self.assertIn("they finished it", self.script.notes[0])
        self.assertIn("the card for Arrival", self.script.notes[0])

    def test_an_opinion_holds_the_card_with_no_facts_and_his_voice_gives_his_take(self):
        self.movie("329865", "Arrival", year=2016, status=Status.COMPLETED.value)

        events = self.say(
            "what did you think of arrival",
            calls(tool_call("answer", hold="title", title=ARRIVAL, opinion=True)),
            lines=("the ending wrecked me",),
        )
        turn = turn_of(events)

        self.assertEqual(turn["view"]["kind"], "title")
        self.assertEqual(turn["line"], "the ending wrecked me")
        self.assertIn("your own take on the title itself", self.script.notes[0])
        self.assertNotIn("pick one at most", self.script.notes[0])

    def test_an_opinion_with_nothing_held_still_needs_its_facts(self):
        events = self.say(
            "what did you think of it",
            calls(tool_call("answer", hold="nothing", opinion=True)),
            calls(tool_call("answer", hold="nothing", facts="he can't say without a title")),
            lines=("which one?",),
        )

        self.assertIn("facts is required", str(last_result(self.script.rounds[1])))
        self.assertEqual(turn_of(events)["state"], Turn.ANSWERED)

    def test_a_label_in_front_of_his_line_is_never_shown(self):
        self.movie("329865", "Arrival", year=2016, status=Status.COMPLETED.value)

        events = self.say(
            "have i seen arrival",
            calls(tool_call("answer", hold="title", title=ARRIVAL, facts="they finished it")),
            lines=("reply: yep you did",),
        )

        shown = "".join(event["text"] for event in events if event["type"] == "line")
        self.assertEqual(shown.strip(), "yep you did")
        self.assertEqual(turn_of(events)["line"], "yep you did")

    def test_his_replies_are_checked_and_the_table_fills_in_when_none_are_fit(self):
        self.movie("329865", "Arrival", year=2016, status=Status.COMPLETED.value)
        offered = self.say(
            "have i seen arrival",
            calls(tool_call("answer", hold="title", title=ARRIVAL, facts="x", replies=["Thanks!", "log it again", "log it again"])),
        )
        none_fit = self.say(
            "have i seen arrival",
            calls(tool_call("answer", hold="title", title=ARRIVAL, facts="x", replies=["thanks"])),
        )

        self.assertEqual(turn_of(offered)["replies"], [{"text": "log it again"}])
        self.assertEqual(turn_of(none_fit)["replies"], [{"text": "log it again"}, {"text": "like arrival"}])

    def test_a_grid_is_what_the_read_found_and_the_rest_pages_behind_it(self):
        for number in range(30):
            self.movie(str(number), f"Movie {number}", year=2020, status=Status.PLANNING.value)
        events = self.say(
            "whats on my planning",
            calls(tool_call("my_library", status="planning")),
            lambda messages: Reply(
                model="fake",
                tool_calls=[tool_call("answer", hold="titles", result=last_result(messages)["result"], heading="Planning", facts="30")],
            ),
        )
        turn = turn_of(events)

        view = turn["view"]
        self.assertEqual((view["kind"], view["total"], len(view["titles"]), view["heading"]), ("titles", 30, 24, "Planning"))
        self.assertFalse(view["dense"])
        with patch("ai.guide.scene.PAGE_SIZE", 20):
            first = self.client.get(f"{URL}turns/{turn['id']}/titles/").json()
            second = self.client.get(f"{URL}turns/{turn['id']}/titles/?page=2").json()
        self.assertEqual((first["count"], first["next"], len(first["results"])), (30, 2, 20))
        self.assertEqual((second["next"], len(second["results"])), (None, 10))
        self.assertEqual(
            [row["media"]["ref"]["item_id"] for row in first["results"]],
            [row["media"]["ref"]["item_id"] for row in view["titles"][:20]],
        )

    def test_the_voice_failing_leaves_a_short_stand_in(self):
        self.movie("329865", "Arrival", year=2016, status=Status.COMPLETED.value)
        events = self.say(
            "have i seen arrival",
            calls(tool_call("answer", hold="title", title=ARRIVAL, facts="x")),
            lines=(ModelError("down"), ModelError("down")),
        )

        self.assertEqual(turn_of(events)["line"], engine.STAND_INS["answer"])

    def test_the_voice_failing_over_a_grid_says_what_it_is_from_the_data(self):
        for number in range(30):
            self.movie(str(number), f"Movie {number}", year=2020, status=Status.PLANNING.value)
        events = self.say(
            "whats on my planning",
            calls(tool_call("my_library", status="planning")),
            lambda messages: Reply(
                model="fake",
                tool_calls=[tool_call("answer", hold="titles", result=last_result(messages)["result"], heading="Planning", facts="30")],
            ),
            lines=(ModelError("down"), ModelError("down")),
        )

        self.assertEqual(turn_of(events)["line"], "planning, 30 in all")

    def test_an_empty_line_is_written_once_more(self):
        self.movie("329865", "Arrival", year=2016, status=Status.COMPLETED.value)
        events = self.say(
            "have i seen arrival",
            calls(tool_call("answer", hold="title", title=ARRIVAL, facts="they saw it once")),
            lines=("", "yes, once"),
        )

        self.assertEqual(turn_of(events)["line"], "yes, once")
        self.assertEqual(len(self.script.notes), 2)

    def test_a_number_the_notes_never_gave_is_written_out(self):
        self.movie("329865", "Arrival", year=2016, status=Status.COMPLETED.value)
        events = self.say(
            "have i seen arrival",
            calls(tool_call("answer", hold="title", title=ARRIVAL, facts="they saw it once")),
            lines=("you saw it 14 times", "once, and you liked it"),
        )

        self.assertEqual(turn_of(events)["line"], "once, and you liked it")
        self.assertIn("which you don't know", self.script.notes[1])
        self.assertIn("14", self.script.notes[1])

    def test_a_wall_line_says_its_count_or_the_data_does(self):
        for number in range(3):
            item = self.movie(str(number), f"Film {number}", year=2026, status=Status.COMPLETED.value)
            DiaryEntry.objects.create(user=self.user, item=item, consumed_at=timezone.now())
        events = self.say(
            "how many films this year",
            calls(tool_call("count", type="movie", **{"from": f"{timezone.now().year}-01-01"})),
            lambda messages: Reply(
                model="fake",
                tool_calls=[tool_call("answer", hold="wall", result=last_result(messages)["result"], heading="Films this year", facts="3 films")],
            ),
            lines=("a lot of films", "still no number"),
        )

        self.assertEqual(turn_of(events)["line"], "3 films this year")
        shown = [event["text"] for event in events if event["type"] == "line"]
        self.assertEqual(shown, ["3 films this year"], "a wall's line shows whole, once it is right")
        self.assertIn("say the number 3", self.script.notes[1])

    def test_the_tool_model_failing_twice_ends_the_turn_and_leaves_nothing_behind(self):
        events = self.say("hi", fails("The AI didn't answer."), fails("The AI didn't answer."))

        self.assertEqual(kinds_of(events), ["turn", "error"])
        self.assertFalse(Turn.objects.exists())

    def test_the_tool_model_turning_one_ask_down_is_asked_once_more(self):
        events = self.say(
            "hi",
            fails("The AI didn't answer."),
            calls(tool_call("answer", hold="nothing", facts="they said hi")),
            lines=("hey",),
        )

        self.assertEqual(turn_of(events)["line"], "hey")
        self.assertEqual(len(self.script.rounds), 2, "the same ask went twice")


class SuggestTests(GuideTestCase):
    """Suggestions come from their planning and what is big, never what they saw."""

    def test_a_plain_ask_shows_steering_replies_at_once_then_suggestions(self):
        year = timezone.now().year - 1  # Out, whatever day it is.
        for number in range(4):
            self.movie(f"p{number}", f"Planned {number}", year=year, status=Status.PLANNING.value)
        self.movie("seen", "Seen", year=year, status=Status.COMPLETED.value)

        events = self.say(
            "what should i watch tonight",
            calls(tool_call("suggest", to="watch", facts="something to watch tonight", replies=["shorter ones", "scare me"])),
            lines=("try the first",),
        )
        turn = turn_of(events)

        self.assertEqual(kinds_of(events)[:3], ["turn", "replies", "view"])
        self.assertTrue(events[1]["steer"])
        self.assertEqual(len(events[1]["replies"]), 3)
        self.assertEqual(turn["view"]["kind"], "suggest")
        shown = {row["media"]["title"] for row in turn["view"]["suggestions"]}
        self.assertEqual(shown, {f"Planned {number}" for number in range(4)})
        # With little true to say of them, each poster still has a line, none the same.
        lines = [row["why"] for row in turn["view"]["suggestions"]]
        self.assertTrue(all(lines))
        self.assertEqual(len(set(lines)), len(lines))
        # What steered while he thought stays under the suggestions: nothing swaps.
        self.assertEqual(turn["replies"], events[1]["replies"])
        # All that is new to them was shown, so those come round again, and he is told.
        again = turn_of(self.say("something else", calls(tool_call("suggest", to="watch")), lines=("these again",)))
        self.assertEqual(again["view"]["kind"], "suggest")
        self.assertEqual({row["media"]["title"] for row in again["view"]["suggestions"]}, shown)
        self.assertIn("never call any of these new", self.script.notes[0])
        self.assertNotIn("nothing new", self.script.notes[0])

    def test_what_is_new_is_shown_before_what_was_shown_and_never_empty(self):
        year = timezone.now().year - 1  # Out, whatever day it is.
        names = {f"Planned {chr(65 + number)}" for number in range(6)}
        for number, name in enumerate(sorted(names)):
            self.movie(f"p{number}", name, year=year, status=Status.PLANNING.value)

        first = turn_of(self.say("what should i watch", calls(tool_call("suggest", to="watch")), lines=("try the first",)))
        second = turn_of(self.say("something else", calls(tool_call("suggest", to="watch")), lines=("two more",)))

        shown = [[row["media"]["title"] for row in turn["view"]["suggestions"]] for turn in (first, second)]
        self.assertEqual([len(titles) for titles in shown], [picks.ONE_KIND_MAX] * 2)
        self.assertEqual(set(shown[1][:2]), names - set(shown[0]))
        self.assertIn("never call any of these new", self.script.notes[0])

    def test_what_to_watch_leaves_out_games_and_what_to_play_leaves_out_films(self):
        year = timezone.now().year - 1  # Out, whatever day it is.
        for number in range(3):
            self.movie(f"f{number}", f"Film {number}", year=year, status=Status.PLANNING.value)
            game = Item.objects.create(
                source=Sources.IGDB.value,
                media_type=MediaTypes.GAME.value,
                media_id=str(number),
                title=f"Game {number}",
                image="https://example.com/game.jpg",
                release_year=year,
                release_date=date(year, 1, 5),
            )
            Game.objects.create(user=self.user, item=game, status=Status.PLANNING.value)

        def shown(to):
            turn = turn_of(self.say(f"what should i {to}", calls(tool_call("suggest", to=to))))
            return {row["media"]["title"] for row in turn["view"]["suggestions"]}

        self.assertEqual(shown("watch"), {"Film 0", "Film 1", "Film 2"})
        self.assertEqual(shown("play"), {"Game 0", "Game 1", "Game 2"})

    def test_a_feeling_a_genre_or_new_things_are_to_watch_unless_they_say_otherwise(self):
        asked = (
            ({"mood": "sad"}, ["movie", "tv", "anime"]),
            ({"genre": "horror"}, ["movie", "tv", "anime"]),
            ({"new": True}, ["movie", "tv", "anime"]),
            ({"genre": "horror", "to": "read"}, ["book", "manga", "comic"]),
            ({"mood": "sad", "type": "tv"}, ["tv"]),
            ({}, list(picks.SUGGESTED_TYPES)),
        )
        for args, kinds in asked:
            with self.subTest(args), patch("ai.guide.picks.choose", return_value=[]) as choose:
                self.say("something", calls(tool_call("suggest", **args)), words("nothing"), lines=("hm",))

                self.assertEqual(choose.call_args.kwargs["kinds"], kinds)

    def test_a_feeling_is_asked_for_by_its_genres_and_what_does_not_fit_it_is_left_out(self):
        with patch("ai.guide.picks.choose", return_value=[]) as choose:
            self.say("i want to cry", calls(tool_call("suggest", mood="sad", new=True)), words("nothing"), lines=("hm",))

        asked = choose.call_args.kwargs
        self.assertEqual((asked["mood"], asked["new"]), ("sad", True))
        self.assertEqual(asked["genres"], discover.MOODS["sad"].names)
        self.assertEqual(asked["avoid"], discover.MOODS["sad"].avoid)

    def test_a_feeling_the_app_has_no_word_for_is_refused_with_the_ones_it_has(self):
        self.say("i'm angry", calls(tool_call("suggest", mood="angry")), words("nothing"), lines=("hm",))

        self.assertIn("mood must be one of: sad, feel_good, family, mind_bending", str(last_result(self.script.rounds[1])))

    def test_a_message_that_asks_nothing_gets_no_steering_replies(self):
        events = self.say("log arrival 4.5", calls(tool_call("log", title=ARRIVAL, stars=4.5)))

        self.assertEqual([event for event in events if event.get("steer") is True], [])


class DominantMatchTests(GuideTestCase):
    """The code, not the model, decides when a name has a winner to propose."""

    def search_finds(self, *found):
        """Make the search find these (title, id, year, ratings) as movies."""
        rows = [
            {"title": title, "year": year, "ref": {"source": "tmdb", "media_type": "movie", "media_id": media_id}, "user_state": {}}
            for title, media_id, year, _ in found
        ]
        votes = {("tmdb", "movie", media_id): count for _, media_id, _, count in found}
        return patch("ai.guide.toolset.search_titles", return_value=(rows, [], votes))

    @staticmethod
    def log_the_clear_one(messages):
        """Log the title the search marked clear, as the model is told to."""
        clear = [row["id"] for row in last_result(messages)["results"] if row.get("clear")]
        return Reply(model="fake", tool_calls=[tool_call("log", title=clear[0])])

    def test_a_title_far_better_known_than_its_namesakes_is_proposed_with_a_way_out(self):
        with self.search_finds(("Whiplash", "244786", 2014, 15000), ("Whiplash", "11", 1974, 7)):
            events = self.say("log whiplash", calls(tool_call("search", query="whiplash")), self.log_the_clear_one)
        turn = turn_of(events)

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["replies"][0], presets.DIFFERENT_ONE)
        self.assertEqual(turn["view"]["posts"][0]["item"]["media"]["ref"]["media_id"], "244786")

    def test_a_question_about_the_title_marked_clear_is_refused_and_it_is_proposed_instead(self):
        options = [{"title": "tmdb/movie/244786"}, {"title": "tmdb/movie/11"}]
        with self.search_finds(("Whiplash", "244786", 2014, 15000), ("Whiplash", "11", 1974, 7)):
            events = self.say(
                "log whiplash",
                calls(tool_call("search", query="whiplash")),
                calls(tool_call("ask", question="Which Whiplash?", options=options)),
                calls(tool_call("log", title="tmdb/movie/244786")),
            )

        self.assertIn("marked clear", str(last_result(self.script.rounds[2])))
        self.assertEqual(turn_of(events)["state"], Turn.WAITING)
        self.assertEqual(turn_of(events)["view"]["posts"][0]["item"]["media"]["ref"]["media_id"], "244786")

    def test_their_words_asking_for_another_let_the_question_through(self):
        options = [{"title": "tmdb/movie/244786"}, {"title": "tmdb/movie/11"}]
        with self.search_finds(("Whiplash", "244786", 2014, 15000), ("Whiplash", "11", 1974, 7)):
            events = self.say(
                "nah the other whiplash",
                calls(tool_call("search", query="whiplash")),
                calls(tool_call("ask", question="Which Whiplash?", options=options)),
            )

        self.assertEqual(turn_of(events)["view"]["kind"], "choice")

    def test_the_only_title_of_a_name_is_proposed_with_no_different_one_to_offer(self):
        with self.search_finds(("Arrival", "329865", 2016, 18000), ("Arrival 2", "9", 2030, 50)):
            events = self.say("log arrival", calls(tool_call("search", query="arrival")), self.log_the_clear_one)

        self.assertNotIn(presets.DIFFERENT_ONE, turn_of(events)["replies"])

    def test_a_name_with_two_famous_owners_is_never_marked_clear(self):
        with self.search_finds(("Dune", "438631", 2021, 12000), ("Dune", "841", 1984, 2900)):
            events = self.say("log dune", calls(tool_call("search", query="dune")), words("which one?"))

        results = last_result(self.script.rounds[1])["results"]
        self.assertEqual([row.get("clear") for row in results], [None, None])
        self.assertEqual(turn_of(events)["state"], Turn.ANSWERED)

    def test_a_question_leaves_out_the_namesake_nobody_has_heard_of(self):
        found = (("Dune", "438631", 2021, 12000), ("Dune", "841", 1984, 2900), ("Dune", "5", 1989, 9))
        options = [{"title": f"tmdb/movie/{media_id}"} for _, media_id, _, _ in found]
        with self.search_finds(*found):
            events = self.say("log dune", calls(tool_call("search", query="dune")), calls(tool_call("ask", question="Which Dune?", options=options)))

        labels = [choice["label"] for choice in turn_of(events)["view"]["choices"]]
        self.assertEqual(labels, ["2021 · Movie", "1984 · Movie"])

    def test_a_pick_is_a_place_in_the_posters_shown_not_in_what_the_model_wrote(self):
        found = (("Dune", "5", 1989, 9), ("Dune", "841", 1984, 2900), ("Dune", "438631", 2021, 12000))
        written = [{"title": f"tmdb/movie/{media_id}"} for _, media_id, _, _ in found]
        with self.search_finds(*found):
            asked = turn_of(self.say("log dune", calls(tool_call("search", query="dune")), calls(tool_call("ask", question="Which Dune?", options=written))))
            picked = turn_of(self.send({"turn": asked["id"], "pick": 0}, Scripted(calls(tool_call("log", title="tmdb/movie/438631")))))

        shown = [choice["media"]["ref"]["media_id"] for choice in asked["view"]["choices"]]
        self.assertEqual(shown, ["438631", "841"], "the famous one first, the unknown one left out")
        answer = json.loads([message for message in self.script.rounds[0] if message.get("role") == "tool"][-1]["content"])
        self.assertEqual(answer, {"picked": {"title": "tmdb/movie/438631"}}, "the first poster is the first pick")
        self.assertEqual(picked["state"], Turn.WAITING)

    def test_their_own_words_bring_the_obscure_one_back(self):
        found = (("Dune", "438631", 2021, 12000), ("Dune", "841", 1984, 2900), ("Dune", "5", 1989, 9))
        options = [{"title": f"tmdb/movie/{media_id}"} for _, media_id, _, _ in found]
        with self.search_finds(*found):
            events = self.say("log the 1989 dune", calls(tool_call("search", query="dune")), calls(tool_call("ask", question="Which Dune?", options=options)))

        labels = [choice["label"] for choice in turn_of(events)["view"]["choices"]]
        self.assertEqual(labels, ["2021 · Movie", "1984 · Movie", "1989 · Movie"])

    def test_a_change_to_one_of_two_famous_namesakes_is_a_question_first(self):
        options = [{"title": "tmdb/movie/438631"}, {"title": "tmdb/movie/841"}]
        with self.search_finds(("Dune", "438631", 2021, 12000), ("Dune", "841", 1984, 2900)):
            events = self.say(
                "log dune",
                calls(tool_call("search", query="dune")),
                calls(tool_call("log", title="tmdb/movie/438631")),
                calls(tool_call("ask", question="Which Dune?", options=options)),
            )

        self.assertIn("Call ask", str(last_result(self.script.rounds[2])))
        self.assertEqual(turn_of(events)["view"]["kind"], "choice")
        self.assertFalse(DiaryEntry.objects.exists())

    def test_their_words_pointing_at_one_namesake_let_the_change_through(self):
        new = {"title": "Dune", "year": 2021, "made_by": ["Denis Villeneuve"], "user_state": {}}
        old = {"title": "Dune", "year": 1984, "made_by": ["David Lynch"], "user_state": {}}
        rows = [
            {**new, "ref": {"source": "tmdb", "media_type": "movie", "media_id": "438631"}},
            {**old, "ref": {"source": "tmdb", "media_type": "movie", "media_id": "841"}},
        ]
        votes = {("tmdb", "movie", "438631"): 12000, ("tmdb", "movie", "841"): 2900}
        for text in ("log the 2021 dune", "log the dune film", "log dune by denis villeneuve", "nah the other dune"):
            with self.subTest(text), patch("ai.guide.toolset.search_titles", return_value=(rows, [], votes)):
                events = self.say(text, calls(tool_call("search", query="dune")), calls(tool_call("log", title="tmdb/movie/438631")))

                self.assertEqual(turn_of(events)["state"], Turn.WAITING)

    def test_an_episode_they_did_not_name_is_asked_about_first(self):
        Item.objects.create(source=Sources.TMDB.value, media_type=MediaTypes.TV.value, media_id="95396", title="Severance", image="https://example.com/s.jpg")
        options = [{"title": "tmdb/tv/95396", "season": 2, "episode": episode} for episode in (8, 7)]
        events = self.say(
            "i watched severance last night",
            calls(tool_call("log", title="tmdb/tv/95396", season=2, episode=8)),
            calls(tool_call("ask", question="Which episode?", options=options)),
            lines=("which one?",),
        )

        self.assertIn("didn't say which episode", str(last_result(self.script.rounds[1])))
        self.assertEqual(turn_of(events)["state"], Turn.ANSWERED)
        self.assertFalse(DiaryEntry.objects.exists())

    def test_a_question_about_lists_has_only_lists_in_it(self):
        mixed = [{"title": ARRIVAL}, {"list_id": 1}, {"list_id": 2}]
        self.say("add arrival to my list", calls(tool_call("ask", question="Which list?", options=mixed)), words("which list?"))

        self.assertIn("every option is a list_id", str(last_result(self.script.rounds[1])))

    def test_a_pick_between_namesakes_is_not_a_guess(self):
        options = [{"title": "tmdb/movie/438631"}, {"title": "tmdb/movie/841"}]
        with self.search_finds(("Dune", "438631", 2021, 12000), ("Dune", "841", 1984, 2900)):
            asked = turn_of(self.say("log dune", calls(tool_call("search", query="dune")), calls(tool_call("ask", question="Which Dune?", options=options))))
            picked = turn_of(self.send({"turn": asked["id"], "pick": 1}, Scripted(calls(tool_call("search", query="dune")), calls(tool_call("log", title="tmdb/movie/841")))))

        self.assertEqual(picked["state"], Turn.WAITING)

    def test_a_title_he_just_showed_is_not_a_guess(self):
        found = (("Dune", "438631", 2021, 12000), ("Dune", "841", 1984, 2900))
        with self.search_finds(*found):
            self.say("nah the other dune", calls(tool_call("log", title="tmdb/movie/438631")))
            events = self.say(
                "make it yesterday",
                calls(tool_call("search", query="dune")),
                calls(tool_call("log", title="tmdb/movie/438631", date="2026-01-01")),
            )

        self.assertEqual(turn_of(events)["state"], Turn.WAITING)
        self.assertNotIn("Call ask", str(self.script.rounds[-1]))


class SearchRetryTests(GuideTestCase):
    """A kind that fails outright when it is the one searched is asked once more."""

    @staticmethod
    def answered(*, unavailable=()):
        """Return the first list of a search of movies, with these kinds unanswered."""
        return {
            "results": [],
            "completed_media_types": [] if unavailable else ["movie"],
            "unavailable_media_types": list(unavailable),
            "pending_media_types": [],
        }

    def search(self, steps):
        """Search movies for a title with the providers answering with these lists."""
        context = SimpleNamespace(user=self.user, request=None)
        with patch("ai.guide.toolset.first_list", side_effect=steps) as first, patch("ai.guide.toolset.sleep") as slept:
            _, not_searched, _ = toolset.search_titles(context, "scarface", "movie")
        return first.call_count, slept.call_count, not_searched

    def test_a_failure_that_clears_on_the_second_ask_gives_the_answer(self):
        asked, waited, not_searched = self.search([self.answered(unavailable=["movie"]), self.answered()])

        self.assertEqual((asked, waited, not_searched), (2, 1, []))

    def test_a_failure_that_stays_is_asked_twice_and_no_more_then_said(self):
        asked, waited, not_searched = self.search([self.answered(unavailable=["movie"])] * 3)

        self.assertEqual((asked, waited, not_searched), (2, 1, ["movie"]))

    def test_a_failure_that_took_long_was_a_timeout_and_is_not_asked_again(self):
        context = SimpleNamespace(user=self.user, request=None)
        with (
            patch("ai.guide.toolset.first_list", return_value=self.answered(unavailable=["movie"])) as first,
            patch("ai.guide.toolset.monotonic", side_effect=[0.0, 8.0]),
        ):
            toolset.search_titles(context, "scarface", "movie")

        self.assertEqual(first.call_count, 1)

    def test_a_search_of_every_kind_is_not_asked_again(self):
        context = SimpleNamespace(user=self.user, request=None)
        with patch("ai.guide.toolset.first_list", return_value=self.answered(unavailable=["movie"])) as first:
            toolset.search_titles(context, "scarface", None)

        self.assertEqual(first.call_count, 1)


class PrefetchTests(GuideTestCase):
    """A plain message has its first search run in code: the model starts a step on."""

    prefetching = True

    def found(self, *rows):
        """Return the search result patch for films given as (id, title, state)."""
        results = [
            {"title": title, "year": 2014, "ref": {"source": "tmdb", "media_type": "movie", "media_id": media_id}, "user_state": state}
            for media_id, title, state in rows
        ]
        votes = {("tmdb", "movie", media_id): 15000 for media_id, _, _ in rows}
        return patch("ai.guide.toolset.search_titles", return_value=(results, [], votes))

    def logged_call(self, turn):
        """Return the arguments of the log a turn proposed."""
        return Turn.objects.get(pk=turn["id"]).calls[0]["args"]

    def test_a_plain_message_starts_the_model_with_the_search_already_done(self):
        with self.found(("244786", "Whiplash", {})):
            events = self.say("rate whiplash 4.5", calls(tool_call("rate", title="tmdb/movie/244786", stars=4.5)))
        turn = turn_of(events)

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(len(self.script.rounds), 1, "one model round, not two")
        asked, answered = self.script.rounds[0][-2:]
        self.assertEqual(asked["tool_calls"][0]["function"]["name"], "search")
        self.assertEqual(json.loads(asked["tool_calls"][0]["function"]["arguments"]), {"query": "whiplash"})
        self.assertTrue(last_result([answered])["results"][0]["clear"])
        self.assertEqual(Turn.objects.get(pk=turn["id"]).trace["first"], "search")
        kept = list(ChatMessage.objects.filter(turn_id=turn["id"]).values_list("data__role", flat=True))
        self.assertEqual(kept, ["user", "assistant", "tool", "assistant", "tool"], "what was done in code reads back whole")

    def test_a_plain_log_of_the_clear_film_is_proposed_in_code_with_no_model(self):
        with self.found(("244786", "Whiplash", {})):
            events = self.say("log whiplash 4.5 yesterday")
        turn = turn_of(events)

        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(self.script.rounds, [], "the tool model was never asked")
        args = self.logged_call(turn)
        self.assertEqual((args["title"], args["stars"]), ("tmdb/movie/244786", 4.5))
        self.assertEqual(args["date"], (user_calendar.today(self.user) - timedelta(days=1)).isoformat())
        self.assertNotIn("rewatch", args)
        self.assertEqual(Turn.objects.get(pk=turn["id"]).trace["at_once"], "log")
        kept = list(ChatMessage.objects.filter(turn_id=turn["id"]).values_list("data__role", flat=True))
        self.assertEqual(kept, ["user", "assistant", "tool", "assistant", "tool"], "it reads back whole")

    def test_a_film_they_have_seen_is_a_rewatch_when_they_say_they_watched_it(self):
        with self.found(("244786", "Whiplash", {"diary_count": 1, "is_tracked": True})):
            turn = turn_of(self.say("watched whiplash a heart"))

        self.assertEqual(turn["state"], Turn.WAITING)
        args = self.logged_call(turn)
        self.assertEqual((args["heart"], args["rewatch"]), (True, True))

    def test_a_plain_have_i_seen_of_the_clear_title_is_answered_in_code(self):
        seen = {"diary_count": 2, "status": "Completed", "is_tracked": True, "rating": "4.5", "diary_consumed_at": "2026-05-07"}
        with self.found(("244786", "Whiplash", seen)):
            turn = turn_of(self.say("have i seen whiplash", lines=("yep, twice",)))

        self.assertEqual((turn["state"], turn["view"]["kind"], turn["line"]), (Turn.ANSWERED, "title", "yep, twice"))
        self.assertEqual(self.script.rounds, [], "the tool model was never asked")
        self.assertIn("in their diary with 2 logs, the last on 2026-05-07; they gave it 4.5 stars", self.script.notes[0])
        self.assertEqual(Turn.objects.get(pk=turn["id"]).trace["at_once"], "answer")

        with self.found(("244786", "Whiplash", {})):
            self.say("what did i give whiplash", lines=("nothing yet",))
        self.assertIn("They asked what they gave it. Whiplash (2014) is not in their library or diary", self.script.notes[0])

    def test_the_model_reads_what_code_could_get_wrong(self):
        seen = {"diary_count": 1, "is_tracked": True}
        cases = {
            "log whiplash 4.5": [("244786", "Whiplash", seen)],
            "rate whiplash 4.5": [("244786", "Whiplash", {})],
            "log toy story 3": [("862", "Toy Story", {}), ("10193", "Toy Story 3", {})],
            "log dune": [("438631", "Dune", {}), ("841", "Dune", {})],
            "have i seen dune": [("438631", "Dune", {}), ("841", "Dune", {})],
        }
        for text, rows in cases.items():
            with self.subTest(text), self.found(*rows):
                self.say(text, words("ok"))
                self.assertEqual(len(self.script.rounds), 1, "the tool model was asked")

    def test_a_message_that_is_not_one_plain_title_is_left_to_the_model(self):
        for text in ("log dune and heat", "log the show severance", "log heat, then arrival", "hi there"):
            with self.subTest(text):
                self.say(text, words("ok"))
                self.assertEqual(self.script.rounds[0][-1]["role"], "user", "no search was done for it")

    def test_a_plain_ask_for_a_suggestion_needs_no_model_before_the_posters(self):
        year = timezone.now().year - 1  # Out, whatever day it is.
        for number in range(4):
            self.movie(f"p{number}", f"Planned {number}", year=year, status=Status.PLANNING.value)

        events = self.say("what should i watch tonight", lines=("try the first",))
        turn = turn_of(events)

        self.assertEqual(kinds_of(events)[:3], ["turn", "replies", "view"])
        self.assertTrue(events[1]["steer"])
        self.assertEqual(turn["view"]["kind"], "suggest")
        self.assertEqual(turn["line"], "try the first")
        self.assertEqual(self.script.rounds, [], "the tool model was never asked")
        self.assertIn("they asked what to watch", self.script.notes[0])
        self.assertEqual(Turn.objects.get(pk=turn["id"]).trace["first"], "suggest")

    def test_when_nothing_fits_the_model_takes_over_and_says_so(self):
        events = self.say(
            "what should i watch tonight",
            calls(tool_call("suggest", to="watch")),
            words("nothing new right now"),
            lines=("nothing new, sorry",),
        )

        self.assertEqual(turn_of(events)["state"], Turn.ANSWERED)
        self.assertIsNone(turn_of(events)["view"])
        self.assertEqual(len(self.script.rounds), 2)


def asked_call_id(turn):
    """Return the id of the question the turn asked."""
    row = ChatMessage.objects.filter(turn_id=turn["id"], data__role="assistant").get()
    return row.data["tool_calls"][0]["id"]


class QuestionTests(GuideTestCase):
    """A question waits for their pick, and a pick goes on from where he asked."""

    def ask_which_dune(self):
        self.movie("438631", "Dune", year=2021)
        self.movie("841", "Dune", year=1984)
        options = [{"title": "tmdb/movie/438631"}, {"title": "tmdb/movie/841"}]
        return turn_of(self.say("log dune", calls(tool_call("ask", question="Which Dune?", options=options)), lines=("which one?",)))

    def test_titles_to_pick_from_are_posters_numbered_from_zero(self):
        turn = self.ask_which_dune()

        self.assertEqual(turn["state"], Turn.ANSWERED)
        self.assertEqual([choice["pick"] for choice in turn["view"]["choices"]], [0, 1])
        self.assertEqual([choice["label"] for choice in turn["view"]["choices"]], ["2021 · Movie", "1984 · Movie"])

    def test_episodes_are_asked_in_words_beside_the_title_card(self):
        Item.objects.create(
            source=Sources.TMDB.value,
            media_type=MediaTypes.TV.value,
            media_id="95396",
            title="Severance",
            image="https://example.com/severance.jpg",
        )
        options = [{"title": "tmdb/tv/95396", "season": 2, "episode": episode} for episode in (8, 7)]

        turn = turn_of(self.say("log severance", calls(tool_call("ask", question="Which episode?", options=options)), lines=("which?",)))
        told = self.script.notes[0]
        picked = turn_of(self.send({"turn": turn["id"], "pick": 1}, Scripted(words("ok"), lines=("ok",))))

        self.assertEqual(turn["view"]["kind"], "title")
        self.assertEqual(turn["replies"], [{"text": "S2 E8", "pick": 0}, {"text": "S2 E7", "pick": 1}])
        self.assertIn("showing the card for Severance", told)
        self.assertEqual(picked["said"], "S2 E7")

    def test_a_pick_that_is_not_an_option_is_refused(self):
        asked = self.ask_which_dune()

        events = self.send({"turn": asked["id"], "pick": 5}, Scripted())

        self.assertEqual(events, [{"type": "error", "message": history.NOT_AN_OPTION}])

    def test_the_pick_answers_the_question_and_the_turn_goes_on(self):
        asked = self.ask_which_dune()

        def log_the_pick(messages):
            return Reply(model="fake", tool_calls=[tool_call("log", title=last_result(messages)["picked"]["title"])])

        events = self.send({"turn": asked["id"], "pick": 1}, Scripted(log_the_pick))
        turn = turn_of(events)

        self.assertEqual(turn["said"], "Dune (1984)")
        self.assertEqual(turn["state"], Turn.WAITING)
        self.assertEqual(turn["view"]["posts"][0]["item"]["media"]["title"], "Dune")
        self.assertFalse(DiaryEntry.objects.exists())

    def test_the_question_stays_open_when_the_turn_that_takes_the_pick_fails(self):
        asked = self.ask_which_dune()

        failed = self.send({"turn": asked["id"], "pick": 0}, Scripted(fails(), fails()))
        retried = self.send({"turn": asked["id"], "pick": 0}, Scripted(words("ok"), lines=("ok",)))

        self.assertEqual(kinds_of(failed), ["turn", "error"])
        self.assertEqual(turn_of(retried)["said"], "Dune (2021)")

    def test_a_pick_with_no_question_waiting_is_refused(self):
        turn = turn_of(self.say("hi", words("hey")))

        events = self.send({"turn": turn["id"], "pick": 0}, Scripted())

        self.assertEqual(events, [{"type": "error", "message": history.NO_QUESTION}])

    def test_words_instead_of_a_pick_close_the_question(self):
        asked = self.ask_which_dune()

        self.say("the 2021 one", words("ok"))

        closing = ChatMessage.objects.filter(chat__is_guide=True, data__role="tool").last().data
        self.assertEqual(closing["tool_call_id"], asked_call_id(asked))


class ThreadTests(GuideTestCase):
    """The thread reads back as it happened, with what became of each change."""

    def test_the_thread_is_newest_turns_oldest_first_and_pages_back(self):
        chat = Chat.objects.create(user=self.user, is_guide=True)
        for number in range(25):
            Turn.objects.create(chat=chat, said=f"message {number}", line="ok", done=True)
        Turn.objects.create(chat=chat, said="cut short", done=False)

        page = self.client.get(URL).json()
        older = self.client.get(f"{URL}?before={page['turns'][0]['id']}").json()

        self.assertEqual([turn["said"] for turn in page["turns"]], [f"message {number}" for number in range(5, 25)])
        self.assertTrue(page["has_more"])
        self.assertEqual([turn["said"] for turn in older["turns"]], [f"message {number}" for number in range(5)])
        self.assertFalse(older["has_more"])
        self.assertIsNone(older["opening"])

    def test_a_saved_change_is_read_back_with_its_change_id_and_a_dropped_one_as_dropped(self):
        saved = self.propose_log()
        self.tap(saved)
        dropped = self.propose_log(text="log it again")
        self.tap(dropped, yes=False)

        self.say("thanks", words("sure"))

        results = [
            message["content"]
            for message in self.script.rounds[0]
            if message.get("role") == "tool" and ('"saved"' in message["content"] or '"dropped"' in message["content"])
        ]
        change = Change.objects.get()
        self.assertIn(f'"change_id": {change.pk}', results[0])
        self.assertIn('"saved": true', results[0])
        self.assertIn('"dropped": true', results[1])

    def test_an_earlier_read_is_read_back_as_a_note_so_the_model_reads_again(self):
        self.movie("p1", "Planned", year=2020, status=Status.PLANNING.value)
        read = calls(tool_call("my_library", status="planning"))
        self.say("whats on my planning", read, calls(tool_call("answer", hold="titles", heading="Planning", facts="one title")))

        self.say("and now", words("sure"))

        sent = self.script.rounds[0]
        results = [message["content"] for message in sent if message.get("role") == "tool"]
        self.assertEqual(len(results), 2, "the read and the answer both stay in the thread")
        self.assertIn("Read in an earlier message", results[0])
        self.assertNotIn("Planned", results[0])
        arguments = [call["function"]["arguments"] for message in sent for call in message.get("tool_calls") or []]
        self.assertFalse(any("one title" in text for text in arguments), "the facts of an answer are not read back")
        self.assertTrue(any('"heading": "Planning"' in text for text in arguments), "what he held stays")

    def test_what_a_question_turn_read_is_kept_for_the_pick_that_answers_it(self):
        self.movie("1", "First", year=2000)
        self.movie("2", "Second", year=2001)
        options = [{"title": "tmdb/movie/1"}, {"title": "tmdb/movie/2"}]
        with patch("ai.guide.toolset.search_titles", return_value=([], [], {})):
            question = turn_of(
                self.say(
                    "make a list of first and second",
                    calls(tool_call("search", query="second")),
                    calls(tool_call("ask", question="Which first?", options=options)),
                ),
            )
            self.send({"turn": question["id"], "pick": 0}, Scripted(words("ok")))

        sent = [message["content"] for message in self.script.rounds[0] if message.get("role") == "tool"]
        self.assertTrue(any('"results"' in text for text in sent), "the search is still there for the pick")
        self.assertFalse(any("Read in an earlier message" in text for text in sent))

    def test_his_last_answer_names_what_it_and_that_mean(self):
        self.say("log arrival 4.5", calls(tool_call("log", title=ARRIVAL, stars=4.5)))
        self.say("give it 5", words("ok"))
        system = self.script.rounds[0][0]["content"][1]["text"]

        self.assertIn(f"His last answer showed Arrival ({ARRIVAL})", system)

        self.say("and now", words("ok"))
        self.assertNotIn("His last answer showed", self.script.rounds[0][0]["content"][1]["text"], "nothing held, nothing named")

    def test_a_turn_that_never_finished_is_not_read_back(self):
        chat = Chat.objects.create(user=self.user, is_guide=True)
        Turn.objects.create(chat=chat, said="cut short", line="hm", done=False)

        self.say("hi", words("hey"))

        sent = [message.get("content") for message in self.script.rounds[0] if message.get("role") in ("user", "assistant")]
        self.assertEqual(sent, ["hi"])


class OpeningTests(GuideTestCase):
    """The opening is made from data with no model, and fits the moment."""

    def test_the_opening_needs_no_model_and_is_turn_zero(self):
        with patch("ai.model_api.stream", side_effect=AssertionError("the opening called the model")):
            page = self.client.get(URL).json()

        first = page["opening"]
        self.assertEqual(page["turns"], [])
        self.assertFalse(page["has_more"])
        self.assertEqual((first["id"], first["state"], first["created_at"]), (0, Turn.ANSWERED, None))
        self.assertIn(first["line"], opening.FIRST_LINES)
        self.assertLessEqual(len(first["replies"]), 3)
        self.assertIsNone(first["view"])

    def test_what_they_are_in_the_middle_of_is_held(self):
        item = Item.objects.create(
            source=Sources.HARDCOVER.value,
            media_type=MediaTypes.BOOK.value,
            media_id="1",
            title="Dune",
            image="https://example.com/dune.jpg",
        )
        Book.objects.create(user=self.user, item=item, status=Status.IN_PROGRESS.value)

        first = self.client.get(URL).json()["opening"]

        self.assertEqual(first["view"]["kind"], "titles")
        self.assertEqual([row["media"]["title"] for row in first["view"]["titles"]], ["Dune"])


class EndpointTests(GuideTestCase):
    """Only people who turned AI on reach the guide, and what is sent is checked."""

    def test_ai_must_be_on(self):
        self.user.ai_enabled = False
        self.user.save(update_fields=["ai_enabled"])
        turn = Turn.objects.create(chat=Chat.objects.create(user=self.user, is_guide=True), said="x", done=True)

        responses = [
            self.client.get(URL),
            self.client.post(URL, {"message": "hi"}, format="json"),
            self.client.post(f"{URL}turns/{turn.pk}/check/", {"yes": True}, format="json"),
            self.client.get(f"{URL}turns/{turn.pk}/titles/"),
        ]

        self.assertEqual({response.status_code for response in responses}, {status.HTTP_403_FORBIDDEN})

    def test_what_is_sent_is_checked(self):
        turn = turn_of(self.say("hi", words("hey")))
        bad = [
            self.client.post(URL, {}, format="json"),
            self.client.post(URL, {"message": "x" * 4001}, format="json"),
            self.client.post(URL, {"pick": 0}, format="json"),
            self.client.post(URL, {"turn": True, "pick": 0}, format="json"),
            self.client.post(f"{URL}turns/{turn['id']}/check/", {"yes": "yes"}, format="json"),
            self.client.get(f"{URL}?before=soon"),
            self.client.get(f"{URL}turns/{turn['id']}/titles/?page=0"),
        ]

        self.assertEqual({response.status_code for response in bad}, {status.HTTP_400_BAD_REQUEST})

    def test_someone_elses_turn_is_not_found(self):
        other = get_user_model().objects.create_user(username="other-user", password="strong-password-123", ai_enabled=True)
        theirs = Turn.objects.create(chat=Chat.objects.create(user=other, is_guide=True), said="x", done=True)

        responses = [
            self.client.post(f"{URL}turns/{theirs.pk}/check/", {"yes": True}, format="json"),
            self.client.get(f"{URL}turns/{theirs.pk}/titles/"),
        ]

        self.assertEqual({response.status_code for response in responses}, {status.HTTP_404_NOT_FOUND})

    def test_the_stream_is_not_held_back(self):
        with patch("ai.model_api.stream", Scripted(words("hey"))):
            response = self.client.post(URL, {"message": "hi"}, format="json")
            events_of(response)

        self.assertEqual(response["Content-Type"], "text/event-stream")
        self.assertEqual(response["X-Accel-Buffering"], "no")


class TitlesPageTests(GuideTestCase):
    """The page behind a grid's "+N": the next page or null, a year on each title."""

    def test_a_page_sends_the_next_page_number_or_null_and_a_year_for_every_title(self):
        for number in range(7):
            self.movie(str(number), f"Movie {number}", year=2020 + number % 3 if number != 4 else None, status=Status.PLANNING.value)
        events = self.say(
            "whats on my planning",
            calls(tool_call("my_library", status="planning")),
            lambda messages: Reply(
                model="fake",
                tool_calls=[tool_call("answer", hold="titles", result=last_result(messages)["result"], heading="Planning", facts="7")],
            ),
        )
        turn = turn_of(events)

        with patch("ai.guide.scene.PAGE_SIZE", 3):
            pages = [self.client.get(f"{URL}turns/{turn['id']}/titles/?page={page}").json() for page in (1, 2, 3)]

        self.assertEqual([page["next"] for page in pages], [2, 3, None])
        self.assertEqual([page["count"] for page in pages], [7, 7, 7])
        rows = [row for page in pages for row in page["results"]]
        self.assertEqual(len(rows), 7)
        for row in rows:
            self.assertIn("year", row["media"])
        self.assertEqual(sorted(str(row["media"]["year"]) for row in rows).count("None"), 1, "a title with no year sends null")
        self.assertTrue(all(isinstance(row["media"]["year"], int) for row in rows if row["media"]["year"] is not None))
        for row in turn["view"]["titles"]:
            self.assertIn("year", row["media"], "the grid itself carries it too")


class FailureWordsTests(GuideTestCase):
    """Whatever goes wrong reaches the app in his words, from his list of failures."""

    def test_a_server_with_no_model_and_a_model_that_goes_quiet_are_two_different_failures(self):
        quiet = self.say("hi", fails("The AI didn't answer."), fails("The AI didn't answer. Try again in a moment."))
        unset = self.say("hi", lambda _messages: NoModelError("AI isn't set up on this server."))

        self.assertEqual(quiet[-1], {"type": "error", "message": failures.LOST})
        self.assertEqual(unset[-1], {"type": "error", "message": failures.NO_MODEL})

    def test_a_turn_that_never_ends_is_tangled_and_a_crash_is_lost_thoughts(self):
        read = calls(tool_call("my_library", status="planning"))
        with patch("ai.guide.engine.MAX_ROUNDS", 2):
            stuck = self.say("hi", read, read)
        crashed = self.say("hi", lambda _messages: ValueError("boom"))
        with patch("ai.guide.voice.stream_line", side_effect=ValueError("boom")):
            speechless = self.say("hi", words("hey"))

        self.assertEqual(stuck[-1], {"type": "error", "message": failures.TANGLED})
        self.assertEqual([crashed[-1], speechless[-1]], [{"type": "error", "message": failures.LOST}] * 2)
        self.assertFalse(Turn.objects.exists(), "a turn that broke leaves nothing behind")

    def test_what_the_app_gets_wrong_comes_back_in_his_words(self):
        turn = turn_of(self.say("hi", words("hey")))
        got = {
            "message": self.client.post(URL, {"message": ""}, format="json"),
            "kind": self.client.post(URL, {"message": "hi", "media_type": "podcast"}, format="json"),
            "pick": self.client.post(URL, {"pick": "x", "turn": turn["id"]}, format="json"),
            "before": self.client.get(f"{URL}?before=soon"),
            "check": self.client.post(f"{URL}turns/{turn['id']}/check/", {"yes": "maybe"}, format="json"),
            "page": self.client.get(f"{URL}turns/{turn['id']}/titles/?page=0"),
            # A digit that is no number: "²".
            "before ²": self.client.get(URL, {"before": "²"}),
            "page ²": self.client.get(f"{URL}turns/{turn['id']}/titles/", {"page": "²"}),
            "settled": self.client.post(f"{URL}turns/{turn['id']}/check/", {"yes": True}, format="json"),
            "missing": self.client.post(f"{URL}turns/999999/check/", {"yes": True}, format="json"),
            "gone": self.client.get(f"{URL}turns/999999/titles/"),
        }
        words_of = {
            "message": got["message"].json()["message"][0],
            "kind": got["kind"].json()["media_type"][0],
            "pick": got["pick"].json()["pick"][0],
            "before": got["before"].json()["before"][0],
            "check": got["check"].json()["yes"][0],
            "page": got["page"].json()["page"][0],
            "before ²": got["before ²"].json()["before"][0],
            "page ²": got["page ²"].json()["page"][0],
            "settled": got["settled"].json()["detail"],
            "missing": got["missing"].json()["detail"],
            "gone": got["gone"].json()["detail"],
        }

        self.assertEqual(
            words_of,
            {
                "message": failures.BAD_MESSAGE,
                "kind": failures.BAD_KIND,
                "pick": failures.BAD_PICK,
                "before": failures.BAD_PAGE,
                "check": failures.BAD_CHECK,
                "page": failures.BAD_PAGE,
                "before ²": failures.BAD_PAGE,
                "page ²": failures.BAD_PAGE,
                "settled": failures.SETTLED,
                "missing": failures.NOT_FOUND,
                "gone": failures.NOT_FOUND,
            },
        )
        self.assertEqual(got["settled"].status_code, status.HTTP_409_CONFLICT)

    def test_what_no_database_takes_is_left_out_of_their_words(self):
        # A NUL, and half an emoji, as a keyboard can cut one in two.
        body = json.dumps({"message": "hi\0 there \ud83d", "greeting": "yo\0 \ud83d"})
        script = Scripted(words("hey"), lines=("hey",))
        with patch("ai.model_api.stream", script):
            turn = turn_of(events_of(self.client.post(URL, body, content_type="application/json")))

        self.assertEqual(turn["said"], "hi there")
        self.assertIn('He opened this visit with: "yo"', str(script.rounds[0]))

    def test_someone_with_ai_off_is_told_in_his_words_on_every_door(self):
        self.user.ai_enabled = False
        answers = [
            self.client.get(URL),
            self.client.post(URL, {"message": "hi"}, format="json"),
            self.client.post(f"{URL}turns/1/check/", {"yes": True}, format="json"),
            self.client.get(f"{URL}turns/1/titles/"),
        ]

        for answer in answers:
            self.assertEqual(answer.status_code, status.HTTP_403_FORBIDDEN)
            self.assertEqual(answer.json(), {"detail": failures.SWITCHED_OFF})

    def test_a_check_that_cannot_save_says_so_and_saves_nothing(self):
        turn = self.propose_log()
        with patch("ai.guide.thread.proposals.confirm", side_effect=RuntimeError("db gone")):
            response = self.tap(turn)

        self.assertEqual(response.status_code, status.HTTP_500_INTERNAL_SERVER_ERROR)
        self.assertEqual(response.json(), {"detail": failures.CANT_SAVE})
        self.assertFalse(DiaryEntry.objects.exists())


class LineBoxTests(GuideTestCase):
    """His line is held to its box: too long is written again, then cut to what fits."""

    def setUp(self):
        """Give them Arrival, finished."""
        super().setUp()
        self.movie("329865", "Arrival", year=2016, status=Status.COMPLETED.value)

    def answer(self, said, *lines):
        """Ask for Arrival's card and have the voice say these lines in turn."""
        return self.say(
            said,
            calls(tool_call("answer", hold="title", title=ARRIVAL, facts="they finished it")),
            lines=lines,
        )

    def test_a_line_past_two_lines_is_written_again_with_how_long_it_may_be(self):
        first = "yes you finished it and it really is such a patient film about time and grief and the choices we make"
        events = self.answer("have i seen arrival", first, "yes, a patient one")

        self.assertEqual(turn_of(events)["line"], "yes, a patient one")
        self.assertIn("too long", self.script.notes[1])
        self.assertIn(f'you wrote: "{first}"', self.script.notes[1], "the second try is shown its own words")
        self.assertIn("two short lines", self.script.notes[0], "the first ask already says how long")
        self.assertNotIn("you wrote", self.script.notes[0])

    def test_a_line_still_too_long_is_cut_to_whole_sentences(self):
        events = self.answer(
            "have i seen arrival",
            "yes you did. it is a patient film about time and grief and the choices we make anyway.",
            "yes you did. it is a patient film about time and grief and the choices we make anyway.",
        )

        self.assertEqual(turn_of(events)["line"], "yes you did.")

    def test_a_take_gets_three_lines_and_words_get_more(self):
        line = "it is a slow burn that rewards patience and the last act pays off everything it set up"
        take = self.answer("is arrival worth it", line)
        take_notes = list(self.script.notes)
        long = self.answer("tell me about arrival", line)

        self.assertEqual(turn_of(take)["line"], line)
        self.assertEqual(turn_of(long)["line"], line)
        self.assertEqual(len(take_notes), 1, "no second try was needed")
        self.assertEqual(len(self.script.notes), 1)
        self.assertIn("two short sentences, 90 characters", take_notes[0])
        self.assertIn("four short sentences", self.script.notes[0])

    def test_a_title_on_screen_is_named_as_written_or_he_is_asked_again(self):
        item = self.movie("693134", "Dune: Part Two", year=2024, status=Status.COMPLETED.value)
        events = self.say(
            "have i seen dune 2",
            calls(tool_call("answer", hold="title", title=f"tmdb/movie/{item.media_id}", facts="they finished it")),
            lines=("dune 2 is wild", "dune: part two is wild"),
        )

        self.assertEqual(turn_of(events)["line"], "dune: part two is wild")
        self.assertIn("name Dune: Part Two as written", self.script.notes[1])

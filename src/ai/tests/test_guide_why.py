"""His line under each suggested poster: a true one for each at once, his own after."""

import json
import re
import threading
from concurrent.futures import Future
from itertools import groupby
from time import monotonic
from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.test import SimpleTestCase
from django.utils import timezone

from ai.guide import notes, picks, voice, why
from ai.model_api import ModelError
from ai.models import Turn
from ai.tests.guide_support import Cut, Scripted, calls, kinds_of, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase
from app.models import ItemCredit, Movie, Status
from social.models import Follow, FollowStatus

HEAT = {"title": "Heat", "year": 1995, "overview": "A crew of thieves and the cop who hunts them."}
TENET = {"title": "Tenet", "year": 2020}
HEXED = {"title": "Hexed", "year": timezone.localdate().year}
DUNE = {"title": "Dune: Part Two", "year": 2024}
ROWS = [(HEAT, []), (TENET, ["big this week"]), (HEXED, [])]


def a_line_for_all_but_the_second(messages):
    """Answer the voice's ask: a line for each title asked, in order, bar the second."""
    names = re.findall(r"^\d+\. (\w+)", messages[-1]["content"], re.MULTILINE)
    lines = [None if number == 1 else f"{name.lower()} gets under your skin" for number, name in enumerate(names)]
    return json.dumps({"lines": lines})


def lines_of(view):
    """Return the line under each poster of a view of suggestions."""
    return [row["why"] for row in view["suggestions"]]


class SettleTests(SimpleTestCase):
    """A line is his, short and true as far as code can tell, or it is not used."""

    def settle(self, text, media=DUNE, names=("Dune: Part Two", "Heat")):
        """Return what the line becomes under a title among others on screen."""
        return why.settle(text, media, list(names), voice.marks_in(""))

    def test_a_line_is_lowercase_and_unquoted_with_no_full_stop(self):
        self.assertEqual(self.settle('"Gon and Killua make the world feel huge."', HEAT), "gon and killua make the world feel huge")

    def test_a_number_the_title_has_is_his_to_say_and_any_other_is_not(self):
        fahrenheit = {"title": "Fahrenheit 451"}
        self.assertEqual(self.settle("fahrenheit 451 burns slow", fahrenheit, ["Fahrenheit 451"]), "fahrenheit 451 burns slow")
        for line in ("it runs 3 hours", "six seasons of it"):
            with self.subTest(line=line):
                self.assertIsNone(self.settle(line, HEAT))

    def test_a_line_that_is_too_long_stock_praise_or_about_the_task_is_not_used(self):
        for line in (
            "this one is the kind of thing that stays with you for days",
            "an extraordinarily unbelievably overwhelmingly cinematic experience",
            "a great pick for tonight",
            "the notes say it is gripping",
        ):
            with self.subTest(line=line):
                self.assertIsNone(self.settle(line, HEAT))

    def test_nothing_to_say_is_none_and_so_is_the_title_said_back(self):
        for text in (None, "", "null", "None", "n/a", 5, ["a"], "dune: part two"):
            with self.subTest(text=text):
                self.assertIsNone(self.settle(text))

    def test_half_a_title_the_app_lights_whole_is_a_miss(self):
        self.assertIsNone(self.settle("dune hits different in a cinema"))
        self.assertEqual(self.settle("dune: part two hits different"), "dune: part two hits different")

    def test_a_line_that_says_the_name_of_another_poster_is_that_posters_and_not_used(self):
        names = ("Drome", "The Night Eaters, Book 1: She Eats the Night", "Close", "Dune", "Dune: Part Two")

        for line, title, used in (
            ("the night eaters feel like a strange old fairy tale", "Drome", False),
            ("the night eaters feel like a strange old fairy tale", "The Night Eaters, Book 1: She Eats the Night", True),
            ("drome is slow and strange", "Drome", True),
            ("close to arrival, and just as quiet", "Drome", True),
            ("dune: part two hits different", "Dune", True),
            ("dune hits different in the dark", "Dune: Part Two", True),
        ):
            with self.subTest(line=line, title=title):
                found = why.settle(line, {"title": title}, list(names), voice.marks_in(""))
                self.assertEqual(found is not None, used)

    def test_his_honest_own_words_for_a_title_he_cannot_speak_of_are_lines_too(self):
        for line in why.OWN:
            with self.subTest(line=line):
                self.assertEqual(self.settle(line, HEXED), line)
                self.assertLessEqual(len(line), 40)


class LinesInTests(SimpleTestCase):
    """What the voice answered is read as one line for each title, or none."""

    def test_the_json_is_found_wherever_it_sits_and_what_is_missing_is_none(self):
        text = 'sure.\n{"lines": ["a", null]}\nhope that helps'
        self.assertEqual(why.lines_in(text, 3), ["a", None, None])
        self.assertEqual(why.lines_in('{"lines": ["a", "b", "c"]}', 2), ["a", "b"])

    def test_a_marker_that_came_wrapped_in_a_string_is_still_the_marker_and_other_json_is_no_line(self):
        wrapped = '{"honest": "no read on it. you go first"}'
        text = json.dumps({"lines": [wrapped, '{"honest": 5}', "{oops", "fine"]})

        lines = why.lines_in(text, 4)

        self.assertEqual(lines, ["no read on it. you go first", {"honest": 5}, None, "fine"])
        self.assertIsInstance(lines[0], why.Honest)

    def test_a_line_he_marks_honest_is_known_as_that(self):
        lines = why.lines_in('{"lines": ["a", {"honest": "too new for me. you go first"}, {"other": 1}]}', 3)

        self.assertEqual(lines, ["a", "too new for me. you go first", {"other": 1}])
        self.assertNotIsInstance(lines[0], why.Honest)
        self.assertIsInstance(lines[1], why.Honest)

    def test_an_answer_that_is_not_the_lines_is_none_for_every_title(self):
        for text in ("", None, "no json here", '{"lines": "a"}', '{"other": []}', '{"lines": ["a",'):
            with self.subTest(text=text):
                self.assertEqual(why.lines_in(text, 2), [None, None])


class LinesForTests(SimpleTestCase):
    """One call for the set: a line that fails is none, and the poster keeps its own."""

    def lines(self, answer, rows=ROWS):
        with patch("ai.guide.why.ask", return_value=json.dumps({"lines": answer})):
            return why.lines_for(rows, "what should i watch")

    def test_a_line_that_fails_leaves_only_its_own_poster_without_one(self):
        lines = self.lines(["the bank job is the least of it", "a great pick for tonight", "hexed is a quiet one"])

        self.assertEqual(lines, ["the bank job is the least of it", None, "hexed is a quiet one"])

    def test_an_honest_line_is_fine_for_a_title_he_cannot_speak_of_but_never_for_the_first(self):
        honest = {"honest": "too new for me. you go first"}

        lines = self.lines([honest, honest, {"honest": "no read on this one"}])

        self.assertEqual(lines, [None, "too new for me. you go first", "no read on this one"])

    def test_a_call_that_breaks_gives_no_lines(self):
        with (
            patch("ai.guide.why.ask", side_effect=RuntimeError("boom")),
            self.assertLogs("ai.guide.why", "ERROR"),
        ):
            self.assertEqual(why.lines_for(ROWS), [None, None, None])

    def test_a_voice_that_is_down_or_runs_out_of_room_writes_nothing_and_the_tool_model_is_not_asked(self):
        for step in (lambda _messages: ModelError("down"), lambda _messages: Cut('{"lines": ["a", "b", "c"]}')):
            with self.subTest():
                script = Scripted(whys=[step])
                with patch("ai.model_api.stream", script):
                    self.assertEqual(why.lines_for(ROWS), [None, None, None])
                self.assertEqual(len(script.asked), 1)
                self.assertEqual(script.fallen_back, [])

    def test_the_voice_is_told_each_title_with_its_facts_and_how_far_to_trust_itself(self):
        rows = [(HEAT, []), (TENET, ["big this week", "directed by christopher nolan"]), (HEXED, [])]

        messages = why.messages_for(rows, "what should i watch")

        ask = messages[-1]["content"]
        self.assertTrue(ask.startswith("what should i watch\n"))
        self.assertIn(f"1. {notes.about_title(HEAT)}. {why.KNOWS}.\n", ask)
        self.assertIn(f"2. {notes.about_title(TENET)}. {why.KNOWS}. facts, the first is why it was picked: big this week; directed by christopher nolan.", ask)
        self.assertIn(f"3. {notes.about_title(HEXED)}. {why.TOO_NEW}.", ask)
        self.assertEqual(messages[0]["content"][0]["text"], voice.VOICE)


class FirstLinesTests(SimpleTestCase):
    """Every poster goes out with a line of its own: never none, never two alike."""

    def view(self, *medias):
        """Return a view of suggestions for these titles."""
        return {"kind": "suggest", "suggestions": [{"media": media, "why": ""} for media in medias]}

    def test_a_poster_says_the_first_true_thing_the_app_has_of_its_title(self):
        view = self.view(HEAT, TENET)

        sent = why.first_lines(view, [["the biggest one this week", "directed by michael mann"], ["directed by christopher nolan"]])

        self.assertEqual(lines_of(sent), ["the biggest one this week", "directed by christopher nolan"])
        self.assertEqual([row["media"] for row in sent["suggestions"]], [HEAT, TENET])
        self.assertEqual(lines_of(view), ["", ""])

    def test_a_title_with_nothing_true_to_say_of_it_says_so_honestly_and_never_as_another_does(self):
        view = self.view(HEAT, HEXED, {**HEXED, "title": "Haunt"}, {**HEXED, "title": "Hollow"})

        sent = why.first_lines(view, [["directed by michael mann"], [], [], []])

        lines = lines_of(sent)
        self.assertEqual(len(set(lines)), 4)
        self.assertEqual(lines[0], "directed by michael mann")
        self.assertTrue(set(lines[1:]) <= set(why.OWN))

    def test_a_title_he_knows_says_its_year_before_anything_else_he_has_not_got(self):
        view = self.view(HEAT, HEXED)

        sent = why.first_lines(view, [[], []])

        self.assertEqual(lines_of(sent)[0], "from 1995")
        self.assertIn(lines_of(sent)[1], why.OWN)

    def test_known_titles_of_one_year_say_it_in_a_different_way_beside_each_other(self):
        sent = why.first_lines(self.view(HEAT, {**HEAT, "title": "Ronin"}, {**HEAT, "title": "Casino"}), [[], [], []])

        self.assertEqual(lines_of(sent), ["from 1995", "a 1995 one", "out in 1995"])

    def test_the_first_poster_is_the_one_he_names_so_it_says_its_year_not_that_it_is_new(self):
        sent = why.first_lines(self.view(HEXED, HEAT), [[], []])

        self.assertEqual(lines_of(sent)[0], f"from {HEXED['year']}")

    def test_what_two_titles_have_to_say_alike_is_said_once(self):
        view = self.view(HEAT, TENET, HEXED)

        sent = why.first_lines(view, [["big this week"], ["big this week"], ["big this week"]])

        lines = lines_of(sent)
        self.assertEqual(lines[0], "big this week")
        self.assertEqual(len(set(lines)), 3)
        self.assertTrue(all(lines))

    def test_without_facts_given_the_reason_the_row_has_is_what_it_says(self):
        view = {"kind": "suggest", "suggestions": [{"media": HEAT, "why": "waiting since march"}, {"media": TENET, "why": ""}]}

        self.assertEqual(lines_of(why.first_lines(view)), ["waiting since march", "from 2020"])


class ViewTests(SimpleTestCase):
    """The posters as they go out, and as they end up."""

    VIEW = {"kind": "suggest", "suggestions": [{"media": HEAT, "why": "big this week"}, {"media": TENET, "why": "from 2020"}]}

    def end(self, lines):
        """Return the view after a call that wrote these lines (or none) came in."""
        later = Future()
        later.set_result(lines)
        return why.end(later, self.VIEW)

    def test_the_lines_that_came_replace_the_ones_the_posters_went_out_with(self):
        ended = self.end(["a line", "another line"])

        self.assertEqual(lines_of(ended), ["a line", "another line"])
        self.assertEqual(lines_of(self.VIEW), ["big this week", "from 2020"])

    def test_a_title_he_wrote_no_line_for_keeps_the_one_it_went_out_with(self):
        self.assertEqual(lines_of(self.end(["a line", None])), ["a line", "from 2020"])
        self.assertEqual(lines_of(self.end([None, None])), ["big this week", "from 2020"])
        self.assertEqual(lines_of(self.end([])), ["big this week", "from 2020"])

    def test_a_line_that_says_what_another_poster_says_is_not_used(self):
        self.assertEqual(lines_of(self.end(["same words", "same words"])), ["same words", "from 2020"])
        self.assertEqual(lines_of(self.end(["from 2020", None])), ["big this week", "from 2020"])

    def test_lines_that_are_late_leave_the_posters_as_they_went_out(self):
        late = Future()

        with patch("ai.guide.why.JOIN_WAIT", 0.01):
            ended = why.end(late, self.VIEW)

        self.assertEqual(ended, self.VIEW)


class FactsTests(GuideTestCase):
    """What is true of a title, read from the database: nothing asked of a provider."""

    def pick(self, title, *, year=2019, reasons=(), also=(), because="", source=picks.WORLD, **fields):
        """Return a pick of a new movie with its reasons: ``also`` as (kind, words)."""
        item = self.movie(f"id-{title}", title, year=year)
        for name, value in fields.items():
            setattr(item, name, value)
        item.save()
        return picks.Pick(item, source, list(reasons), also=list(also), because=because)

    def test_its_reasons_come_first_then_who_made_it_and_how_long_it_is(self):
        pick = self.pick("Midsommar", reasons=["the biggest one this week"], also=[(picks.WAITING, "waiting since may")], runtime_minutes=148)
        ItemCredit.objects.create(item=pick.item, person_source="tmdb", person_id="1", name="Ari Aster", role="director")

        found = why.facts_of(self.user, [pick])

        self.assertEqual(found, [["the biggest one this week", "waiting since may", "directed by ari aster", f"runs {picks.length_words(148)}"]])

    def test_a_mood_that_fits_any_title_is_never_a_fact(self):
        mood = self.pick("Serious", reasons=["serious"], because=picks.MOOD, also=[(picks.EVERYONE, "big this week")])
        other = self.pick("Grim", reasons=["on netflix"], also=[(picks.MOOD, "ninety minutes, grim")])

        self.assertEqual(why.facts_of(self.user, [mood, other]), [["big this week"], ["on netflix"]])

    def test_a_title_on_their_planning_says_so_when_nothing_else_is_known(self):
        planned = self.pick("Planned", source=picks.SHELF)

        self.assertEqual(why.facts_of(self.user, [planned]), [["on your planning"]])

    def test_what_a_page_says_of_who_made_a_title_is_a_fact(self):
        album, comic = self.pick("Album"), self.pick("Comic")
        album.item.media_type, comic.item.media_type = "music", "comic"
        pages = {album.item.pk: {"details": {"artist": "KATSEYE"}}, comic.item.pk: {"details": {"publisher": "Marvel"}}}

        with patch("ai.guide.picks.detail", side_effect=lambda item, *_wait: pages[item.pk]):
            found = why.facts_of(self.user, [album, comic])

        self.assertEqual(found, [["by katseye"], ["from marvel"]])

    def test_a_title_with_nothing_known_has_none(self):
        pick = self.pick("Hexed", reasons=[""])

        self.assertEqual(why.facts_of(self.user, [pick]), [[]])

    def test_who_made_a_book_or_an_album_is_by_them(self):
        book = self.pick("A Book")
        book.item.media_type = "book"
        book.item.total_pages = 180
        book.item.save()
        ItemCredit.objects.create(item=book.item, person_source="hardcover", person_id="9", name="Some Author", role="author")

        found = why.facts_of(self.user, [book])

        self.assertEqual(found, [["by some author", f"{picks.span_words(270)} to read"]])

    def test_the_people_they_follow_who_have_it_are_named_and_no_one_else(self):
        friend = self.friend("Laila Khan")
        stranger = self.friend("Nobody", follow=False)
        liked, unliked = self.pick("Liked"), self.pick("Unliked")
        for person in (friend, stranger):
            Movie.objects.create(user=person, item=liked.item, status=Status.COMPLETED.value)

        found = why.facts_of(self.user, [liked, unliked])

        self.assertEqual(found, [["laila has it"], []])

    def test_two_friends_and_more_than_two_are_said_without_a_number(self):
        title = self.pick("Popular")
        for name in ("Laila", "Sam", "Noor"):
            Movie.objects.create(user=self.friend(name), item=title.item, status=Status.COMPLETED.value)

        (said,) = why.facts_of(self.user, [title])[0]
        self.assertRegex(said, r"^(laila|sam|noor), (laila|sam|noor) and others have it$")

    def friend(self, name, *, follow=True):
        """Return a new person, followed by the user unless said otherwise."""
        person = get_user_model().objects.create_user(username=name.split()[0].lower(), display_name=name, password="strong-password-123")
        if follow:
            Follow.objects.create(from_user=self.user, to_user=person, status=FollowStatus.ACCEPTED)
        return person

    def test_facts_that_cannot_be_read_leave_the_title_with_its_reasons_only(self):
        pick = self.pick("Midsommar", reasons=["on your planning"])

        with patch("ai.guide.why.friends_of", side_effect=RuntimeError("boom")), self.assertLogs("ai.guide.why", "ERROR"):
            found = why.facts_of(self.user, [pick])

        self.assertEqual(found, [["on your planning"]])


class SuggestTurnTests(GuideTestCase):
    """A suggestion's posters go out with a line each, then again with his own."""

    def planned(self):
        """Plan four films that came out before this year."""
        for name in ("Alpha", "Bravo", "Charlie", "Delta"):
            self.movie(name.lower(), name, year=timezone.now().year - 1, status=Status.PLANNING.value)

    def suggest(self, whys):
        """Ask for something to watch, the voice answering the lines with ``whys``."""
        return self.say("what should i watch tonight", calls(tool_call("suggest", to="watch")), lines=("try alpha",), whys=whys)

    def test_the_posters_go_out_with_a_line_each_then_again_with_his_own(self):
        self.planned()

        events = self.suggest([a_line_for_all_but_the_second])

        order = [kind for kind, _ in groupby(kinds_of(events))]
        self.assertEqual([kind for kind in order if kind in ("view", "line", "turn_done")], ["view", "line", "view", "turn_done"])
        first, second = (event["view"] for event in events if event["type"] == "view")
        self.assertTrue(all(lines_of(first)), "a title went out with no line")
        self.assertEqual(len(set(lines_of(first))), len(lines_of(first)))
        # The same posters in the same order, and now his line under each but one.
        self.assertEqual([row["media"] for row in second["suggestions"]], [row["media"] for row in first["suggestions"]])
        found = lines_of(second)
        self.assertEqual(found[1], lines_of(first)[1])
        self.assertTrue(all(line.endswith("gets under your skin") for number, line in enumerate(found) if number != 1))
        # What the turn ends with, and what is saved, is the posters with their lines.
        self.assertEqual(turn_of(events)["view"], second)
        self.assertEqual(Turn.objects.get().view, second)

    def test_the_voice_is_told_the_reasons_and_what_else_is_true_of_each_title(self):
        self.planned()
        ItemCredit.objects.create(
            item=self.movie("ceu", "Echo", year=timezone.now().year - 1, status=Status.PLANNING.value),
            person_source="tmdb",
            person_id="3",
            name="Some Director",
            role="director",
        )

        events = self.suggest([a_line_for_all_but_the_second])

        first = next(event["view"] for event in events if event["type"] == "view")
        self.assertTrue(all(lines_of(first)))
        self.assertIn("directed by some director", self.script.asked[0])
        self.assertIn("facts, the first is why it was picked", self.script.asked[0])

    def test_a_call_that_fails_leaves_the_posters_as_they_went_out_and_the_turn_ends(self):
        self.planned()

        events = self.suggest([])

        self.assertEqual(kinds_of(events).count("view"), 1)
        self.assertEqual(kinds_of(events)[-1], "turn_done")
        for view in (turn_of(events)["view"], Turn.objects.get().view):
            self.assertTrue(all(lines_of(view)), "a title was left with no line")

    def test_a_call_that_is_late_is_not_waited_for(self):
        self.planned()
        release = threading.Event()
        self.addCleanup(release.set)

        def late(_messages):
            release.wait(5)
            return "{}"

        with patch("ai.guide.why.JOIN_WAIT", 0.05):
            started = monotonic()
            events = self.suggest([late])

        self.assertLess(monotonic() - started, 3)
        self.assertEqual(kinds_of(events).count("view"), 1)
        self.assertEqual(kinds_of(events)[-1], "turn_done")
        self.assertTrue(all(lines_of(turn_of(events)["view"])))

    def test_a_turn_that_suggests_nothing_asks_for_no_lines(self):
        events = self.say(
            "hi",
            calls(tool_call("answer", hold="nothing", facts="they said hi")),
            lines=("hey",),
            whys=[a_line_for_all_but_the_second],
        )

        self.assertEqual(kinds_of(events).count("view"), 0)
        self.assertEqual(self.script.asked, [])


class PageFactsTests(SimpleTestCase):
    """Who made a title, as its provider's page says it: in a line's own words."""

    def test_each_kind_says_its_maker_the_way_it_is_said(self):
        for kind, details, said in (
            ("movie", {"director": "Jared Bush"}, "directed by jared bush"),
            ("tv", {"creators": [{"name": "Vince Gilligan", "id": 1}]}, "created by vince gilligan"),
            ("music", {"artist": "KATSEYE"}, "by katseye"),
            ("book", {"authors": [{"name": "Some Author"}]}, "by some author"),
            ("manga", {"authors": ["MORI Moyori", "MORI Moyori"]}, "by mori moyori"),
            ("anime", {"studios": ["Shaft"]}, "from shaft"),
            ("comic", {"publisher": "Marvel"}, "from marvel"),
        ):
            with self.subTest(kind=kind):
                self.assertEqual(why.page_facts(kind, {"details": details}), [said])

    def test_a_page_that_says_nothing_of_it_or_a_name_too_long_for_a_line_says_nothing(self):
        for kind, page in (("movie", None), ("movie", {}), ("movie", {"details": {"director": "  "}}), ("game", {"details": {}}), ("comic", {"details": {"publisher": "A Publisher With A Very Long Name Indeed"}})):
            with self.subTest(kind=kind, page=page):
                self.assertEqual(why.page_facts(kind, page), [])

    def test_the_page_that_comes_while_his_line_is_written_adds_who_made_the_title(self):
        media = {"title": "Wild", "year": 2026, "ref": {"source": "musicbrainz", "media_type": "music", "media_id": "7"}}
        page = {"details": {"artist": "KATSEYE"}}

        with patch("ai.guide.picks.detail", return_value=page):
            told = why.told([(media, ["big this week"])])

        self.assertEqual(told, [(media, ["big this week", "by katseye"])])

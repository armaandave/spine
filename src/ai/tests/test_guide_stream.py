import re
from itertools import chain

from django.test import SimpleTestCase

from ai.guide import engine, failures, opening, presets, voice
from ai.guide.engine import Exchange
from ai.guide.was import Was
from ai.tests.guide_support import Cut, calls, tool_call, turn_of
from ai.tests.test_guide import GuideTestCase


def vetted(line, given=("the notes say 4 stars",), said="never mind"):
    """Return what the engine's check says about a line, as the gate runs it."""
    return Exchange.problem_with(line, None, given, said, ())


def number_in(line):
    """Say what is wrong with a line that has a number in it."""
    return "number" if "4711" in line else ""


def run(*pieces, vet=None):
    """Feed the pieces to a gate; return what went out at each step and the gate.

    By default nothing is wrong with any line.
    """
    gate = voice.Gate(vet or (lambda _line: ""))
    out = [gate.feed(piece) for piece in pieces]
    out.append(gate.finish())
    return out, gate


class GateTests(SimpleTestCase):
    """A sentence goes out only once it is whole and the line so far is right."""

    def test_nothing_goes_out_until_a_sentence_is_whole(self):
        out, gate = run("nothing moved", " yet.", " walt", " stays put")

        self.assertEqual(out, ["", "", "nothing moved yet.", "", " walt stays put"])
        self.assertEqual(gate.line, "nothing moved yet. walt stays put")

    def test_a_sentence_that_fails_ends_the_line_where_it_stood(self):
        out, gate = run("nothing moved. you have 4711 films. and more", vet=number_in)

        self.assertEqual("".join(out), "nothing moved.")
        self.assertEqual((gate.line, gate.problem, gate.done), ("nothing moved.", "number", True))

    def test_a_first_sentence_that_fails_sends_nothing(self):
        out, gate = run("you have 4711 films. nothing moved.", vet=number_in)

        self.assertEqual("".join(out), "")
        self.assertEqual((gate.line, gate.problem), ("", "number"))

    def test_a_dot_inside_a_name_or_a_number_ends_no_sentence(self):
        out, gate = run("perfect for coyote vs.", " acme, with wile e. coyote and dr. strange. you", " gave it 3.5 stars")

        self.assertEqual(out[0], "")
        self.assertEqual(gate.line, "perfect for coyote vs. acme, with wile e. coyote and dr. strange. you gave it 3.5 stars")
        self.assertEqual(voice.settle("coyote vs. acme it is. you gave it 3.5 stars", "coyote", ("3.5 stars",)), "coyote vs. acme it is. you gave it 3.5 stars")

    def test_a_false_start_before_a_blank_line_is_no_line(self):
        out, gate = run("no\n\nnothing moved yet. walt stays put")

        self.assertEqual("".join(out), "")
        self.assertIn("start with the line itself", gate.problem)

    def test_a_name_on_a_line_of_its_own_is_not_glued_to_the_sentence_under_it(self):
        out, gate = run("avatar\n14 things waiting. the bear has waited longest.")

        self.assertEqual("".join(out), "")
        self.assertEqual(gate.line, "")
        self.assertIn("start with the line itself", gate.problem)

    def test_two_whole_lines_are_two_sentences_of_one_line(self):
        _, gate = run("the bear has waited longest\nsince december, they say.")

        self.assertEqual(gate.line, "the bear has waited longest since december, they say.")

    def test_thinking_out_loud_never_goes_out(self):
        out, gate = run("no\n\nwait, send just the text.\n\nnothing moved. walt stays put", vet=vetted)

        self.assertEqual("".join(out), "")
        self.assertTrue(gate.problem)
        self.assertEqual(gate.line, "")

    def test_a_word_alone_waits_for_the_sentence_after_it(self):
        out, _ = run("ok. ", "nothing moved.")

        self.assertEqual(out, ["", "", "ok. nothing moved."])
        self.assertEqual(run("ok.")[1].line, "ok.")

    def test_a_tag_ends_the_line(self):
        out, gate = run("<reply>nothing moved. walt", " stays put</reply>")

        self.assertEqual("".join(out), "nothing moved. walt stays put")
        self.assertTrue(gate.done)

    def test_the_words_that_went_out_are_the_line_cleaned_the_same(self):
        out, gate = run("Heat \u2014 so *tense*! ", "a (rewatch) then.")

        self.assertEqual("".join(out), gate.line)
        self.assertEqual(gate.line, "heat, so tense! a (rewatch) then.")

    def test_what_the_voice_wrote_is_kept_for_a_last_cut(self):
        _, gate = run("you have 4711 films. nothing moved.", vet=number_in)

        self.assertEqual(gate.written(), "you have 4711 films. nothing moved.")


class TaskTalkTests(SimpleTestCase):
    """Words about the task are never his line, unless they are the person's own."""

    def test_the_words_a_model_thinks_out_loud_in(self):
        for line in (
            "wait, send just the text.",
            "here is the line itself",
            "per the notes, 4 stars",
            "the user wants a reply",
            "thinking: i only know what the note says, so keep it light.",
        ):
            with self.subTest(line=line):
                self.assertTrue(voice.about_the_task(line))

    def test_a_number_set_right_against_another_is_him_arguing_with_his_notes(self):
        argued = "dune part two and sinners on top. heat says 5 though, not 4"

        self.assertTrue(voice.about_the_task(argued))
        self.assertTrue(voice.about_the_task("nine, not seven, my bad"))
        self.assertEqual(voice.settle(argued, "my best films", ("heat has 5, from 4 stars up",)), "dune part two and sinners on top.")
        self.assertEqual(voice.about_the_task("5, not 4, it's fixed now", said="i gave it 5, not 4"), "")

    def test_a_friends_words_are_not(self):
        for line in ("it's about one man, not one city", "wait, 3 stars for arrival??", "nothing moved. walt stays put", "send me the text when you finish it"):
            with self.subTest(line=line):
                self.assertEqual(voice.about_the_task(line), "")

    def test_their_own_words_are_theirs_to_say_back(self):
        self.assertEqual(voice.about_the_task("the notes are a mess", said="my notes are a mess, the notes"), "")


class ShapeOfALineTests(SimpleTestCase):
    """A label in front of a line, and a title with nothing said of it, are no line."""

    GIVEN = ("they said log dune: the 2026 movie, the 2003 album", "log dune")
    ZELDA = "The Legend of Zelda: Breath of the Wild"

    def test_a_label_and_a_colon_in_front_of_a_line_is_thinking_out_loud(self):
        for line in (
            "thinking: is this the 2026 movie or the 2003 album?",
            "note: they mean the film",
            "my take: heat holds up",
            "ok. step 1: ask which one",
        ):
            with self.subTest(line=line):
                self.assertTrue(voice.labelled(line, "log dune"))
                self.assertIn("not a label", vetted(line, self.GIVEN, "log dune"))

    def test_a_colon_inside_a_title_or_in_their_own_words_is_not_a_label(self):
        names = ["Dune: Part Two", self.ZELDA]

        self.assertEqual(voice.labelled("dune: part two on top, easily", "log dune", *names), "")
        self.assertEqual(voice.labelled("the legend of zelda: breath of the wild is huge", "", *names), "")
        self.assertEqual(voice.labelled("star wars: a new hope", "is star wars: a new hope worth it"), "")
        self.assertEqual(voice.labelled("thinking: it holds up", "my thinking: it holds up"), "")
        self.assertEqual(voice.labelled("be there by 9:30, it's long", ""), "")
        self.assertEqual(Exchange.problem_with("dune: part two on top, easily", None, self.GIVEN, "log dune", names), "")

    def test_a_title_alone_is_no_line(self):
        names = ["Heat", self.ZELDA]

        for line in ("the legend of zelda: breath of the wild.", "Heat!", "breath of the wild", "the legend of zelda"):
            with self.subTest(line=line):
                self.assertTrue(voice.only_the_name(line, names))
        for line in ("heat holds up", "the legend of zelda: breath of the wild, i get it", "dune", "heat. that diner scene"):
            with self.subTest(line=line):
                self.assertEqual(voice.only_the_name(line, names), "")

    def test_the_engine_says_why_a_title_alone_is_no_line(self):
        problem = Exchange.problem_with("the legend of zelda: breath of the wild.", None, ("saved.",), "add zelda", [self.ZELDA])

        self.assertEqual(problem, f"say what you felt about {self.ZELDA}, not only its name")

    def test_the_last_resort_drops_a_label_and_a_bare_title_and_keeps_what_is_left(self):
        names = [self.ZELDA]

        self.assertEqual(voice.settle("thinking: which one? it holds up.", "log dune", self.GIVEN), "it holds up.")
        self.assertEqual(
            voice.settle("the legend of zelda: breath of the wild. that first jump off the plateau", "add zelda", ("saved.",), names),
            "that first jump off the plateau",
        )
        self.assertEqual(voice.settle("the legend of zelda: breath of the wild.", "add zelda", ("saved.",), names), "")


class ApostropheTests(SimpleTestCase):
    """His apostrophes stay: the model's are never stripped, and code's are there."""

    # Contractions with no apostrophe ("its" is a possessive too, so it isn't one).
    MISSING = re.compile(
        r"\b(?:dont|cant|wont|thats|youre|youve|youll|youd|ive|didnt|isnt|wasnt|doesnt|havent|arent|whats|theres|theyre|wouldve|im|id)\b"
    )

    def test_a_line_keeps_every_apostrophe_the_model_wrote(self):
        gate = voice.Gate(lambda _line: "", voice.marks_in("log dune"))
        out = [gate.feed(piece) for piece in ("it's a lot. don't ", "you're wrong, kerouac's ", "road is i'd say better")]
        out.append(gate.finish())

        self.assertEqual("".join(out).replace("  ", " "), "it's a lot. don't you're wrong, kerouac's road is i'd say better")
        self.assertEqual(voice.clean("It's a lot. Don't, kerouac's"), "it's a lot. don't, kerouac's")
        self.assertEqual(voice.clean_piece("DON'T"), "don't")

    def test_the_stand_in_after_a_save_is_never_a_receipt(self):
        self.assertFalse({"done", "saved", "got it"} & {line.rstrip(".") for line in presets.SAVED})

    def test_every_line_the_voice_is_taught_and_every_line_code_says_has_its_apostrophes(self):
        taught = re.findall(r"<(?:reply|bad|why)>(.*?)</(?:reply|bad|why)>", voice.VOICE, re.DOTALL)
        said = [*presets.SAVED, *presets.DROPPED, *presets.STATUS_WAS.values(), *engine.STAND_INS.values(), voice.TROUBLE_STAND_IN]
        said += [presets.move_line({"position": 1}, Was(place=4)), *failures.ALL]
        said += [*opening.FIRST_LINES, *opening.AWAY_LINES, *opening.LATE_LINES, *opening.EVENING_LINES, *opening.RETURN_LINES, *opening.DONE_LINES]
        said += [line for lines in opening.KIND_LINES.values() for line in chain(*lines)]

        for line in [*taught, *said]:
            with self.subTest(line=line):
                self.assertIsNone(self.MISSING.search(line.lower()))


class StreamedWordsTests(GuideTestCase):
    """What he streams is what he says, word for word."""

    @staticmethod
    def streamed(events):
        """Return the words that went to the screen as they came."""
        return "".join(event["text"] for event in events if event["type"] == "line")

    def talk(self, *lines):
        """Say small talk with the voice's lines; return the events."""
        return self.say("never mind", calls(tool_call("answer", hold="nothing", talk=True)), lines=lines)

    def test_a_voice_cut_off_mid_sentence_never_shows_the_half_sentence(self):
        events = self.talk(Cut("nothing moved. walt stays put. i made up parasi"))

        turn = turn_of(events)
        self.assertEqual(turn["line"], "nothing moved. walt stays put.")
        self.assertEqual(self.streamed(events), turn["line"])

    def test_a_line_about_his_own_slip_is_never_streamed(self):
        events = self.talk("i made up parasite's 2 stars, my bad. nothing moved.", "nothing moved. walt stays put")

        turn = turn_of(events)
        self.assertEqual(turn["line"], "nothing moved. walt stays put")
        self.assertEqual(self.streamed(events), turn["line"])

    def test_thinking_out_loud_is_never_streamed_and_the_second_try_is_the_line(self):
        events = self.talk("no\n\nwait, send just the text.\n\nnothing moved. walt stays right where he is", "nothing moved. walt stays put")

        self.assertEqual(self.streamed(events), "nothing moved. walt stays put")
        self.assertEqual(turn_of(events)["line"], "nothing moved. walt stays put")
        self.assertNotIn("wait", self.streamed(events))
        self.assertIn("start with the line itself", self.script.notes[1])

    def test_words_about_the_task_are_never_streamed_either(self):
        events = self.talk("wait, send just the text. nothing moved. walt stays put", "nothing moved. walt stays put")

        self.assertEqual(self.streamed(events), "nothing moved. walt stays put")
        self.assertIn("write only what you would text them", self.script.notes[1])

    def test_a_label_in_front_of_the_line_is_never_streamed_and_the_second_try_is_the_line(self):
        events = self.talk("thinking: is this the movie or the album? nothing moved.", "nothing moved. walt stays put")

        self.assertEqual(self.streamed(events), "nothing moved. walt stays put")
        self.assertNotIn("thinking", self.streamed(events))
        self.assertIn("not a label", self.script.notes[1])

    def test_a_sentence_gone_wrong_in_the_middle_leaves_what_stood_alone(self):
        events = self.talk("nothing moved yet. you have 4711 films, which is a lot.")

        self.assertEqual(self.streamed(events), "nothing moved yet.")
        self.assertEqual(turn_of(events)["line"], "nothing moved yet.")
        self.assertEqual(len(self.script.notes), 1, "what stood alone is kept, never written again")

    def test_a_line_too_long_for_its_box_streams_only_the_sentences_that_fit(self):
        events = self.talk("walt stays put. he never left that house again. not once, not for anything at all.")

        self.assertEqual(self.streamed(events), turn_of(events)["line"])
        self.assertEqual(len(self.script.notes), 1)

from django.test import SimpleTestCase

from ai.guide import voice
from ai.guide.engine import Exchange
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

    def test_a_false_start_before_a_blank_line_is_no_line(self):
        out, gate = run("no\n\nnothing moved yet. walt stays put")

        self.assertEqual("".join(out), "")
        self.assertIn("start with the line itself", gate.problem)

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

    def test_a_friends_words_are_not(self):
        for line in ("wait, 3 stars for arrival??", "nothing moved. walt stays put", "send me the text when you finish it"):
            with self.subTest(line=line):
                self.assertEqual(voice.about_the_task(line), "")

    def test_their_own_words_are_theirs_to_say_back(self):
        self.assertEqual(voice.about_the_task("the notes are a mess", said="my notes are a mess, the notes"), "")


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

    def test_a_sentence_gone_wrong_in_the_middle_leaves_what_stood_alone(self):
        events = self.talk("nothing moved yet. you have 4711 films, which is a lot.")

        self.assertEqual(self.streamed(events), "nothing moved yet.")
        self.assertEqual(turn_of(events)["line"], "nothing moved yet.")
        self.assertEqual(len(self.script.notes), 1, "what stood alone is kept, never written again")

    def test_a_line_too_long_for_its_box_streams_only_the_sentences_that_fit(self):
        events = self.talk("walt stays put. he never left that house again. not once, not for anything at all.")

        self.assertEqual(self.streamed(events), turn_of(events)["line"])
        self.assertEqual(len(self.script.notes), 1)

from unittest.mock import patch

from django.test import RequestFactory

from ai.guide import engine, failures
from ai.models import ChatMessage, Turn
from ai.tests.guide_support import Scripted, calls, tool_call, turn_of, words
from ai.tests.test_guide import ARRIVAL, URL, GuideTestCase
from ai.tests.test_guide_thread import loose_ends

NEW_DUNE, OLD_DUNE = "tmdb/movie/438631", "tmdb/movie/841"


class CutOffTests(GuideTestCase):
    """What was on screen stands when the phone drops, and only the newest turn ends."""

    def begin(self, **said):
        """Return the events of a turn, to be read one at a time."""
        return engine.converse(self.user, RequestFactory().post(URL), **said)

    def ask_which_dune(self):
        """Have him ask which Dune; return the turn."""
        self.movie("438631", "Dune", year=2021)
        self.movie("841", "Dune", year=1984)
        options = [{"title": NEW_DUNE}, {"title": OLD_DUNE}]
        return turn_of(self.say("log dune", calls(tool_call("ask", question="Which Dune?", options=options))))

    def sent(self):
        """Return the thread as the model last read it, without the rules."""
        return [message for message in self.script.rounds[-1] if message["role"] != "system"]

    def test_what_he_was_holding_is_kept_when_the_phone_drops(self):
        self.movie("329865", "Arrival", year=2016)
        for call in (tool_call("answer", hold="title", title=ARRIVAL, facts="not yet"), tool_call("log", title=ARRIVAL)):
            with patch("ai.model_api.stream", Scripted(calls(call), lines=["not yet."])):
                events = self.begin(text="arrival")
                while next(events)["type"] != "view":
                    pass
                events.close()

        answered, waiting = self.client.get(URL).json()["turns"]
        self.assertEqual((answered["state"], answered["view"]["kind"], answered["line"]), (Turn.ANSWERED, "title", engine.STAND_INS["answer"]))
        self.assertEqual(self.tap(waiting).json()["turn"]["state"], Turn.SAVED)

    def test_a_message_typed_while_a_pick_is_being_answered_takes_its_place(self):
        asked = self.ask_which_dune()
        picked = self.begin(asked=asked["id"], pick=0)
        next(picked)

        self.say("wait, the old one", words("sure"))

        self.assertEqual(loose_ends(self.sent()), [])
        self.assertEqual(list(picked), [{"type": "error", "message": failures.LOST}])

    def test_two_answers_to_one_question_still_read_back_as_a_chat(self):
        asked = self.ask_which_dune()
        self.send({"turn": asked["id"], "pick": 0}, Scripted(words("sure"), lines=["ok"]))
        answer = ChatMessage.objects.get(data__role="tool", turn__pk__gt=asked["id"])
        ChatMessage.objects.create(chat=answer.chat, turn=Turn.objects.create(chat=answer.chat, said="Dune (1984)", line="ok", done=True), data=answer.data)

        self.say("hey", words("hey"))

        self.assertEqual(loose_ends(self.sent()), [])
        self.assertIn({"role": "user", "content": "Dune (1984)"}, self.sent())

    def test_an_answer_that_a_newer_message_overtook_is_never_shown(self):
        def overtaken(*_, **__):
            Turn.objects.create(chat=Turn.objects.get().chat, said="never mind that")
            return "notes"

        with patch("ai.guide.engine.notes.answer_note", overtaken):
            events = self.say("hi", words("hey"))

        self.assertEqual([event["type"] for event in events], ["turn", "error"])
        self.assertEqual(Turn.objects.get().said, "never mind that")
